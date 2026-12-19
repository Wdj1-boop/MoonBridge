import { ApiError, assert, id, json, now, text } from '../../common/utils.mjs';

const publicUser = row => ({ id: row.id, username: row.username, displayName: row.display_name, departmentId: row.department_id, role: row.role, active: Boolean(row.active), authEpoch: row.auth_epoch });
const ROLE_PROTECTED = ['role-system-admin', 'role-department-manager'];

export class IamService {
  constructor(store, access) { this.store = store; this.access = access; }
  async audit(actorId, targetType, targetId, before, after, departmentId = null, requestId = null) {
    await this.store.insert('permission_change_audits', { id: id('iamau'), tenant_id: 'default', actor_id: actorId, target_type: targetType,
      target_id: targetId, department_id: departmentId, before_json: JSON.stringify(before ?? {}), after_json: JSON.stringify(after ?? {}), request_id: requestId ?? id('req'), created_at: now() });
  }
  async publicRole(row) {
    const permissions = await this.store.all('SELECT * FROM role_permissions WHERE role_id=? ORDER BY permission_code', [row.id]);
    return { id: row.id, code: row.code, name: row.name, description: row.description, level: row.level, parentRoleId: row.parent_role_id,
      builtIn: Boolean(row.built_in), status: row.status, permissionVersion: row.permission_version,
      permissions: permissions.map(item => ({ code: item.permission_code, effect: item.effect, constraints: json(item.constraints_json, {}) })), updatedAt: row.updated_at };
  }
  async listRoles(user) {
    if (await this.access.systemAdmin(user)) return Promise.all((await this.store.all('SELECT * FROM roles ORDER BY level, code')).map(row => this.publicRole(row)));
    const access = await this.access.access(user); const allowed = new Set();
    for (const departmentId of access.departmentIds) { const delegation = await this.access.delegation(user.id, departmentId); for (const roleId of json(delegation?.policy?.allowed_role_ids_json, [])) allowed.add(roleId); }
    assert(allowed.size, 403, 'ACCESS_DENIED', '没有可委派角色');
    const rows = await this.store.all("SELECT * FROM roles WHERE status='active' ORDER BY level, code"); return Promise.all(rows.filter(row => allowed.has(row.id)).map(row => this.publicRole(row)));
  }
  validateHierarchy(parentRoleId, ownId = null) {
    return async () => {
      const seen = new Set(ownId ? [ownId] : []); let current = parentRoleId; let depth = 0;
      while (current) {
        assert(!seen.has(current), 409, 'ROLE_HIERARCHY_CYCLE', '角色继承存在循环');
        assert(depth < 3, 409, 'ROLE_HIERARCHY_DEPTH', '角色继承最多支持 3 层'); seen.add(current); depth++;
        const parent = await this.store.get('SELECT * FROM roles WHERE id=?', [current]); assert(parent, 400, 'ROLE_PARENT_NOT_FOUND', '父角色不存在'); current = parent.parent_role_id;
      }
    };
  }
  async validatePermissions(items) {
    const valid = new Set((await this.store.all('SELECT code FROM permission_definitions')).map(row => row.code));
    for (const item of items ?? []) { assert(valid.has(item.code), 400, 'PERMISSION_NOT_FOUND', `权限项不存在：${item.code}`); assert(['allow', 'deny'].includes(item.effect ?? 'allow'), 400, 'PERMISSION_EFFECT_INVALID', '权限决策无效'); }
  }
  async createRole(user, input) {
    await this.access.require(user, 'iam.role.manage'); assert(text(input.name, 190), 400, 'SCHEMA_INVALID', '角色名称不能为空');
    const code = text(input.code, 128); assert(/^[a-z][a-z0-9_:-]{2,127}$/.test(code), 400, 'ROLE_CODE_INVALID', '角色编码格式不正确');
    assert(!await this.store.get('SELECT id FROM roles WHERE code=?', [code]), 409, 'ROLE_EXISTS', '角色编码已存在');
    await this.validatePermissions(input.permissions); await (await this.validateHierarchy(input.parentRoleId || null))();
    const timestamp = now(); const roleId = id('role');
    await this.store.transaction(async () => {
      await this.store.insert('roles', { id: roleId, tenant_id: 'default', code, name: text(input.name, 190), description: text(input.description, 2000),
        level: Number(input.level) || 30, parent_role_id: input.parentRoleId || null, built_in: 0, status: input.status === 'draft' ? 'draft' : 'active',
        permission_version: 1, created_by: user.id, created_at: timestamp, updated_at: timestamp });
      for (const permission of input.permissions ?? []) await this.store.insert('role_permissions', { id: id('rp'), tenant_id: 'default', role_id: roleId,
        permission_code: permission.code, effect: permission.effect ?? 'allow', constraints_json: JSON.stringify(permission.constraints ?? {}), created_at: timestamp, updated_at: timestamp });
    });
    this.access.invalidate(); await this.audit(user.id, 'role', roleId, null, input); return this.publicRole(await this.store.get('SELECT * FROM roles WHERE id=?', [roleId]));
  }
  async updateRole(user, roleId, input) {
    await this.access.require(user, 'iam.role.manage'); const current = await this.store.get('SELECT * FROM roles WHERE id=?', [roleId]); assert(current, 404, 'ROLE_NOT_FOUND', '角色不存在');
    assert(!current.built_in || roleId === 'role-department-member' || roleId === 'role-auditor', 409, 'ROLE_PROTECTED', '该系统角色不可修改');
    assert(!input.expectedVersion || Number(input.expectedVersion) === Number(current.permission_version), 409, 'ROLE_VERSION_CONFLICT', '角色已被其他管理员修改，请刷新后重试');
    if (ROLE_PROTECTED.includes(roleId)) { assert(input.permissions === undefined && input.parentRoleId === undefined && input.level === undefined, 409, 'ROLE_PROTECTED', '系统管理角色不可修改权限、层级或继承'); }
    await this.validatePermissions(input.permissions); if (input.parentRoleId !== undefined) await (await this.validateHierarchy(input.parentRoleId || null, roleId))();
    const timestamp = now(); const version = Number(current.permission_version) + 1;
    await this.store.transaction(async () => {
      await this.store.update('roles', roleId, { name: text(input.name ?? current.name, 190), description: text(input.description ?? current.description, 2000),
        level: input.level === undefined ? current.level : Number(input.level), parent_role_id: input.parentRoleId === undefined ? current.parent_role_id : input.parentRoleId || null,
        status: input.status ?? current.status, permission_version: version, updated_at: timestamp });
      if (input.permissions) {
        await this.store.execute('DELETE FROM role_permissions WHERE role_id=?', [roleId]);
        for (const permission of input.permissions) await this.store.insert('role_permissions', { id: id('rp'), tenant_id: 'default', role_id: roleId,
          permission_code: permission.code, effect: permission.effect ?? 'allow', constraints_json: JSON.stringify(permission.constraints ?? {}), created_at: timestamp, updated_at: timestamp });
      }
    });
    this.access.invalidate(); await this.audit(user.id, 'role', roleId, current, input); return this.publicRole(await this.store.get('SELECT * FROM roles WHERE id=?', [roleId]));
  }
  async deprecateRole(user, roleId) {
    await this.access.require(user, 'iam.role.manage'); const current = await this.store.get('SELECT * FROM roles WHERE id=?', [roleId]); assert(current, 404, 'ROLE_NOT_FOUND', '角色不存在');
    assert(!current.built_in, 409, 'ROLE_PROTECTED', '内置角色不能删除，可按权限调整'); await this.store.update('roles', roleId, { status: 'deprecated', updated_at: now() });
    this.access.invalidate(); await this.audit(user.id, 'role', roleId, current, { status: 'deprecated' }); return { deleted: true, mode: 'deprecated' };
  }
  async listUsers(user) {
    if (await this.access.systemAdmin(user)) return (await this.store.users()).map(publicUser);
    const access = await this.access.access(user); assert(access.departmentIds.length, 403, 'ACCESS_DENIED', '无权查看用户');
    const managers = await this.store.all('SELECT user_id FROM department_managers'); const managerIds = new Set(managers.map(row => row.user_id));
    return (await this.store.users()).filter(row => access.departmentIds.includes(row.department_id) && row.id !== user.id && row.role !== 'admin' && !managerIds.has(row.id)).map(publicUser);
  }
  async userRoles(user, targetUserId) {
    if (!await this.access.systemAdmin(user)) { const target = await this.store.user(targetUserId); assert(target, 404, 'USER_NOT_FOUND', '用户不存在'); await this.access.require(user, 'iam.user.read', { departmentId: target.department_id }); }
    const rows = await this.store.all('SELECT * FROM user_role_assignments WHERE user_id=? ORDER BY created_at DESC', [targetUserId]);
    return Promise.all(rows.map(async row => ({ id: row.id, role: await this.publicRole(await this.store.get('SELECT * FROM roles WHERE id=?', [row.role_id])), scopeType: row.scope_type,
      scopeId: row.scope_id, validFrom: row.valid_from, expiresAt: row.expires_at, assignedBy: row.assigned_by, rolePermissionVersion: row.role_permission_version })));
  }
  async delegatedTarget(actor, targetUserId, roleId = null, scope = null) {
    if (await this.access.systemAdmin(actor)) return;
    const target = await this.store.user(targetUserId); assert(target, 404, 'USER_NOT_FOUND', '用户不存在');
    assert(target.id !== actor.id, 403, 'SELF_ESCALATION_DENIED', '不能修改自己的权限');
    assert(target.role !== 'admin', 403, 'TARGET_PROTECTED', '不能修改系统管理员');
    assert(!await this.store.get('SELECT id FROM department_managers WHERE user_id=?', [targetUserId]), 403, 'TARGET_PROTECTED', '不能修改其他部门负责人');
    await this.access.require(actor, 'iam.user.assign_role', { departmentId: target.department_id });
    const delegation = await this.access.delegation(actor.id, target.department_id); assert(delegation?.policy, 403, 'DEPARTMENT_SCOPE_DENIED', '不是该部门负责人');
    if (roleId) {
      assert(!ROLE_PROTECTED.includes(roleId), 403, 'ROLE_NOT_DELEGABLE', '不能委派系统管理角色');
      const allowedRoles = json(delegation.policy.allowed_role_ids_json, []); assert(allowedRoles.includes(roleId), 403, 'ROLE_NOT_DELEGABLE', '该角色不在可委派范围');
      const role = await this.store.get('SELECT * FROM roles WHERE id=? AND status=\'active\'', [roleId]); assert(role, 404, 'ROLE_NOT_FOUND', '角色不存在或已停用');
      assert(role.level <= delegation.policy.max_role_level, 403, 'ROLE_LEVEL_EXCEEDED', '角色层级超过委派上限');
      const rolePermissions = [...(await this.access.rolePermissions(roleId)).keys()]; const allowedCodes = new Set(json(delegation.policy.allowed_permission_codes_json, []));
      const actorCodes = new Set((await this.access.access(actor)).permissions);
      assert(rolePermissions.every(code => allowedCodes.has(code) && actorCodes.has(code)), 403, 'DELEGATION_PERMISSION_EXCEEDED', '不能授予超出自己或委派策略的权限');
    }
    if (scope) { assert(scope.type === 'department' && scope.id === target.department_id && delegation.policy.max_scope === 'department', 403, 'SCOPE_EXCEEDED', '授权范围不能超过本部门'); }
    return { target, delegation };
  }
  async assignRole(actor, targetUserId, input) {
    const target = await this.store.user(targetUserId); assert(target, 404, 'USER_NOT_FOUND', '用户不存在');
    await this.delegatedTarget(actor, targetUserId, input.roleId, { type: input.scopeType, id: input.scopeId });
    const role = await this.store.get('SELECT * FROM roles WHERE id=?', [input.roleId]); assert(role, 404, 'ROLE_NOT_FOUND', '角色不存在');
    const timestamp = now(); const assignmentId = id('ura');
    await this.store.insert('user_role_assignments', { id: assignmentId, tenant_id: 'default', user_id: targetUserId, role_id: input.roleId,
      scope_type: input.scopeType, scope_id: input.scopeId, valid_from: input.validFrom ?? timestamp, expires_at: input.expiresAt || null,
      assigned_by: actor.id, role_permission_version: role.permission_version, created_at: timestamp, updated_at: timestamp });
    await this.store.execute('UPDATE users SET auth_epoch=auth_epoch+1 WHERE id=?', [targetUserId]); this.access.invalidate();
    await this.audit(actor.id, 'user_role', targetUserId, null, input, target.department_id);
    return { id: assignmentId, userId: targetUserId, roleId: input.roleId, scopeType: input.scopeType, scopeId: input.scopeId, expiresAt: input.expiresAt };
  }
  async revokeRole(actor, assignmentId) {
    const assignment = await this.store.get('SELECT * FROM user_role_assignments WHERE id=?', [assignmentId]); assert(assignment, 404, 'ASSIGNMENT_NOT_FOUND', '授权记录不存在');
    if (await this.access.systemAdmin(actor) && assignment.role_id === 'role-system-admin') {
      const count = Number((await this.store.get("SELECT COUNT(*) AS count FROM user_role_assignments WHERE role_id='role-system-admin' AND expires_at IS NULL")).count);
      assert(count > 1, 409, 'LAST_ADMIN_REQUIRED', '不能移除最后一名系统管理员');
    }
    await this.delegatedTarget(actor, assignment.user_id, assignment.role_id, { type: assignment.scope_type, id: assignment.scope_id });
    await this.store.execute('DELETE FROM user_role_assignments WHERE id=?', [assignmentId]);
    await this.store.execute('UPDATE users SET auth_epoch=auth_epoch+1 WHERE id=?', [assignment.user_id]); this.access.invalidate();
    const target = await this.store.user(assignment.user_id); await this.audit(actor.id, 'user_role', assignment.user_id, assignment, null, target.department_id);
    return { deleted: true };
  }
  async assignManager(actor, input) {
    await this.access.require(actor, 'iam.department.manage'); const target = await this.store.user(input.userId); assert(target, 404, 'USER_NOT_FOUND', '用户不存在');
    assert(await this.store.department(input.departmentId), 400, 'DEPARTMENT_NOT_FOUND', '部门不存在');
    assert(await this.store.get('SELECT id FROM delegation_policies WHERE id=?', [input.delegationPolicyId]), 400, 'DELEGATION_NOT_FOUND', '委派策略不存在');
    const timestamp = now(); const managerId = id('manager');
    await this.store.insert('department_managers', { id: managerId, tenant_id: 'default', department_id: input.departmentId, user_id: input.userId,
      delegation_policy_id: input.delegationPolicyId, assigned_by: actor.id, created_at: timestamp, updated_at: timestamp });
    this.access.invalidate(); await this.audit(actor.id, 'department_manager', managerId, null, input, input.departmentId); return { id: managerId };
  }
  async changes(actor) { if (!await this.access.systemAdmin(actor)) return []; return this.store.all('SELECT * FROM permission_change_audits ORDER BY created_at DESC LIMIT 100'); }
}
