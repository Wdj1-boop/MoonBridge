import { assert, id, json, now, publicUser, safeJson, text } from '../../common/utils.mjs';

const ORG_TYPES = ['group', 'company', 'department', 'team'];
const SCOPES = ['own', 'department', 'department_tree', 'tenant', 'custom'];
const nextExpiry = rows => rows.reduce((earliest, row) => row.expires_at && Date.parse(row.expires_at) > Date.now() ? Math.min(earliest, Date.parse(row.expires_at)) : earliest, Number.POSITIVE_INFINITY);
const active = (row, timestamp = Date.now()) => !row.revoked_at && Date.parse(row.valid_from ?? row.created_at ?? 0) <= timestamp && (!row.expires_at || Date.parse(row.expires_at) > timestamp) && (!row.status || row.status === 'active');

export class IndustrialIamService {
  constructor(store, access, permissions, legacyIam = null) { this.store = store; this.access = access; this.permissions = permissions; this.legacyIam = legacyIam; this.assignmentCache = new Map(); this.ruleCache = new Map(); }
  async init() {
    for (const department of await this.store.departments()) {
      await this.store.execute('UPDATE departments SET org_type=?, code=COALESCE(code,id), status=COALESCE(status,\'active\'), version=COALESCE(version,1), updated_at=COALESCE(updated_at,created_at) WHERE id=?', [department.id === 'dept-root' ? 'group' : 'department', department.id]);
    }
    await this.rebuildClosure();
    for (const user of await this.store.users()) {
      const existing = await this.store.get('SELECT id FROM user_org_assignments WHERE user_id=? AND is_primary=1 AND revoked_at IS NULL', [user.id]);
      if (!existing) await this.store.insert('user_org_assignments', { id: id('uorg'), tenant_id: 'default', user_id: user.id, department_id: user.department_id, position_id: null, is_primary: 1, valid_from: user.created_at, expires_at: null, assigned_by: 'system', created_at: now(), revoked_at: null }, true);
    }
  }
  invalidate() { this.assignmentCache.clear(); this.ruleCache.clear(); this.access.invalidate(); this.permissions.invalidate(); }
  async rebuildClosure() {
    const departments = await this.store.departments(); const byId = new Map(departments.map(item => [item.id, item]));
    await this.store.transaction(async () => {
      await this.store.execute('DELETE FROM org_closure WHERE tenant_id=?', ['default']);
      for (const department of departments) {
        const ancestors = []; const seen = new Set(); let current = department; let depth = 0;
        while (current && !seen.has(current.id)) {
          seen.add(current.id); ancestors.push({ id: current.id, depth }); current = byId.get(current.parent_id); depth += 1;
        }
        assert(!current, 409, 'ORG_CYCLE_DETECTED', '组织层级存在循环引用');
        const path = ancestors.reverse().map(item => item.id).join('/');
        const depthValue = ancestors.length - 1;
        await this.store.execute('UPDATE departments SET path=?, depth=?, code=COALESCE(code,id) WHERE id=?', [path, depthValue, department.id]);
        for (const ancestor of ancestors) await this.store.insert('org_closure', { tenant_id: 'default', ancestor_id: ancestor.id, descendant_id: department.id, depth: ancestor.depth }, true);
      }
    });
  }
  async delegated(actor, targetUserId, roleId, scope) { if (await this.access.systemAdmin(actor)) return; assert(this.legacyIam, 403, 'DELEGATION_REQUIRED', '当前身份没有组织授权范围'); return this.legacyIam.delegatedTarget(actor, targetUserId, roleId, scope); }
  async orgs() { return this.store.all("SELECT * FROM departments WHERE status!='deleted' ORDER BY path, id"); }
  async createOrg(actor, input) {
    const orgType = input.orgType ?? 'team'; assert(ORG_TYPES.includes(orgType), 400, 'ORG_TYPE_INVALID', '组织类型仅支持 group/company/department/team');
    const parent = input.parentId ? await this.store.department(input.parentId) : null;
    assert(input.parentId ? parent : orgType === 'group', 400, 'ORG_PARENT_INVALID', '上级组织不存在');
    const orgId = input.id ?? id('org'); const timestamp = now();
    await this.store.insert('departments', { id: orgId, tenant_id: 'default', name: text(input.name, 190), parent_id: input.parentId ?? null,
      org_type: orgType, code: text(input.code ?? orgId, 128), status: 'active', path: null, depth: 0, version: 1, created_at: timestamp, updated_at: timestamp });
    await this.rebuildClosure(); this.invalidate(); await this.audit(actor.id, 'org.create', orgId, null, input); return this.store.department(orgId);
  }
  async updateOrg(actor, orgId, input) {
    const org = await this.store.department(orgId); assert(org, 404, 'ORG_NOT_FOUND', '组织不存在');
    assert(Number(input.expectedVersion) === Number(org.version), 409, 'ORG_VERSION_CONFLICT', '组织已被其他人修改，请刷新后重试');
    const orgType = input.orgType ?? org.org_type; assert(ORG_TYPES.includes(orgType), 400, 'ORG_TYPE_INVALID', '组织类型仅支持 group/company/department/team');
    const name = text(input.name ?? org.name, 190); assert(name, 400, 'ORG_NAME_REQUIRED', '组织名称不能为空');
    const parentId = input.parentId === undefined ? org.parent_id : input.parentId;
    const parent = parentId ? await this.store.department(parentId) : null;
    assert(parentId ? parent : orgType === 'group', 400, 'ORG_PARENT_INVALID', '上级组织不存在');
    if (parentId) {
      const descendants = await this.store.all('SELECT descendant_id FROM org_closure WHERE ancestor_id=?', [orgId]);
      assert(!descendants.some(item => item.descendant_id === parentId), 409, 'ORG_CYCLE_DETECTED', '不能把组织移动到自己的下级节点');
    }
    await this.store.transaction(async () => {
      const result = await this.store.execute('UPDATE departments SET name=?, org_type=?, parent_id=?, version=version+1, updated_at=? WHERE id=? AND version=?', [name, orgType, parentId ?? null, now(), orgId, org.version]);
      assert(this.store.affected(result) === 1, 409, 'ORG_VERSION_CONFLICT', '组织已被其他人修改，请刷新后重试');
      await this.rebuildClosure();
    });
    this.invalidate(); await this.audit(actor.id, 'org.update', orgId, org, { name, orgType, parentId }); return this.store.department(orgId);
  }
  async moveOrg(actor, orgId, input) {
    const org = await this.store.department(orgId); assert(org, 404, 'ORG_NOT_FOUND', '组织不存在');
    assert(Number(input.expectedVersion) === Number(org.version), 409, 'ORG_VERSION_CONFLICT', '组织已被其他人修改，请刷新后重试');
    const parent = input.parentId ? await this.store.department(input.parentId) : null;
    assert(input.parentId ? parent : org.org_type === 'group', 400, 'ORG_PARENT_INVALID', '上级组织不存在');
    if (input.parentId) {
      const descendants = await this.store.all('SELECT descendant_id FROM org_closure WHERE ancestor_id=?', [orgId]);
      assert(!descendants.some(item => item.descendant_id === input.parentId), 409, 'ORG_CYCLE_DETECTED', '不能把组织移动到自己的下级节点');
    }
    await this.store.transaction(async () => {
      const result = await this.store.execute('UPDATE departments SET parent_id=?, version=version+1, updated_at=? WHERE id=? AND version=?', [input.parentId ?? null, now(), orgId, org.version]);
      assert(this.store.affected(result) === 1, 409, 'ORG_VERSION_CONFLICT', '组织已被其他人修改，请刷新后重试');
      await this.rebuildClosure();
    });
    this.invalidate(); await this.audit(actor.id, 'org.move', orgId, org, input); return this.store.department(orgId);
  }
  async positions() { return this.store.all('SELECT * FROM positions ORDER BY department_id, code'); }
  async createPosition(actor, input) {
    await this.delegated(actor, actor.id, null, { type: 'department', id: input.departmentId });
    assert(await this.store.department(input.departmentId), 400, 'ORG_NOT_FOUND', '岗位所属组织不存在');
    const positionId = input.id ?? id('pos'); const timestamp = now();
    await this.store.insert('positions', { id: positionId, tenant_id: 'default', code: text(input.code, 128), name: text(input.name, 190), department_id: input.departmentId, status: 'active', created_at: timestamp, updated_at: timestamp });
    await this.audit(actor.id, 'position.create', positionId, null, input); return this.store.get('SELECT * FROM positions WHERE id=?', [positionId]);
  }
  async bindPositionRole(actor, input) {
    const position = await this.store.get('SELECT * FROM positions WHERE id=? AND status=\'active\'', [input.positionId]);
    assert(position, 400, 'POSITION_NOT_FOUND', '岗位不存在');
    await this.delegated(actor, actor.id, input.roleId, { type: 'department', id: position.department_id });
    assert(await this.access.role(input.roleId), 400, 'ROLE_NOT_FOUND', '角色不存在');
    const existing = await this.store.get('SELECT * FROM position_roles WHERE position_id=? AND role_id=?', [input.positionId, input.roleId]);
    if (existing) {
      await this.store.update('position_roles', existing.id, { valid_from: input.validFrom ?? existing.valid_from, expires_at: input.expiresAt ?? existing.expires_at });
    } else {
      await this.store.insert('position_roles', { id: id('prole'), tenant_id: 'default', position_id: input.positionId, role_id: input.roleId,
        valid_from: input.validFrom ?? now(), expires_at: input.expiresAt ?? null, created_by: actor.id, created_at: now() });
    }
    this.invalidate(); return { bound: true, updated: Boolean(existing) };
  }
  async orgAssignments(userId = null) { return userId ? this.store.all('SELECT * FROM user_org_assignments WHERE user_id=? ORDER BY is_primary DESC, created_at', [userId]) : this.store.all('SELECT * FROM user_org_assignments ORDER BY user_id, is_primary DESC, created_at'); }
  async assignOrg(actor, input) {
    const user = await this.store.user(input.userId); assert(user, 404, 'USER_NOT_FOUND', '用户不存在');
    await this.delegated(actor, input.userId, null, { type: 'department', id: input.departmentId });
    assert(await this.store.department(input.departmentId), 400, 'ORG_NOT_FOUND', '任职组织不存在');
    if (input.positionId) assert(await this.store.get('SELECT id FROM positions WHERE id=? AND department_id=? AND status=\'active\'', [input.positionId, input.departmentId]), 400, 'POSITION_ORG_MISMATCH', '岗位与任职组织不匹配');
    const validFrom = input.validFrom ?? now(); const expiresAt = input.expiresAt ?? null;
    assert(!expiresAt || Date.parse(expiresAt) > Date.parse(validFrom), 400, 'GRANT_PERIOD_INVALID', '到期时间必须晚于生效时间');
    const assignmentId = id('uorg');
    await this.store.transaction(async () => {
      if (input.isPrimary) {
        await this.store.execute('UPDATE user_org_assignments SET is_primary=0 WHERE user_id=? AND revoked_at IS NULL', [input.userId]);
        await this.store.execute('UPDATE users SET department_id=? WHERE id=?', [input.departmentId, input.userId]);
      }
      await this.store.insert('user_org_assignments', { id: assignmentId, tenant_id: 'default', user_id: input.userId, department_id: input.departmentId,
        position_id: input.positionId ?? null, is_primary: input.isPrimary ? 1 : 0, valid_from: validFrom, expires_at: expiresAt,
        assigned_by: actor.id, created_at: now(), revoked_at: null });
      await this.store.execute('UPDATE users SET auth_epoch=auth_epoch+1 WHERE id=?', [input.userId]);
    });
    this.invalidate(); await this.audit(actor.id, 'org.assign', assignmentId, null, input); return { id: assignmentId };
  }
  async revokeOrgAssignment(actor, assignmentId) {
    const assignment = await this.store.get('SELECT * FROM user_org_assignments WHERE id=? AND revoked_at IS NULL', [assignmentId]);
    assert(assignment, 404, 'ORG_ASSIGNMENT_NOT_FOUND', '任职关系不存在');
    const remaining = await this.store.all('SELECT * FROM user_org_assignments WHERE user_id=? AND id!=? AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at>?)', [assignment.user_id, assignmentId, now()]);
    assert(!assignment.is_primary || remaining.length, 409, 'PRIMARY_ORG_REQUIRED', '主任职撤销前必须先指定其他主任职');
    await this.store.transaction(async () => {
      await this.store.execute('UPDATE user_org_assignments SET revoked_at=?, is_primary=0 WHERE id=?', [now(), assignmentId]);
      await this.store.execute('UPDATE users SET auth_epoch=auth_epoch+1 WHERE id=?', [assignment.user_id]);
    });
    this.invalidate(); await this.audit(actor.id, 'org.revoke', assignment.user_id, assignment, null); return { revoked: true };
  }
  async roleAssignments(userId) {
    const cacheKey = `${userId}:${this.access.version}`;
    const cached = this.assignmentCache.get(cacheKey); if (cached && cached.expiresAt > Date.now()) return cached.value;
    const direct = await this.store.all('SELECT * FROM user_role_assignments WHERE user_id=? AND tenant_id=?', [userId, 'default']);
    const memberships = (await this.store.all('SELECT * FROM user_org_assignments WHERE user_id=? AND revoked_at IS NULL', [userId])).filter(item => active(item) && item.position_id);
    const output = [...direct]; const positionIds = [...new Set(memberships.map(item => item.position_id))];
    const bindings = positionIds.length ? (await this.store.all(`SELECT * FROM position_roles WHERE position_id IN (${positionIds.map(() => '?').join(',')})`, positionIds)).filter(item => active(item)) : [];
    const byPosition = new Map(positionIds.map(positionId => [positionId, bindings.filter(item => item.position_id === positionId)]));
    for (const membership of memberships) {
      for (const binding of byPosition.get(membership.position_id) ?? []) output.push({ id: binding.id, tenant_id: 'default', user_id: userId, role_id: binding.role_id,
        scope_type: 'department', scope_id: membership.department_id, valid_from: binding.valid_from, expires_at: binding.expires_at,
        assigned_by: binding.created_by, source: 'position', position_id: membership.position_id });
    }
    this.assignmentCache.set(cacheKey, { value: output, expiresAt: nextExpiry([...output, ...memberships]) }); return output;
  }

  async interfaceRules(userId, interfaceCode) {
    const cacheKey = `${userId}:${interfaceCode}:${this.access.version}`;
    const cached = this.ruleCache.get(cacheKey); if (cached && cached.expiresAt > Date.now()) return cached.value;
    const assignments = (await this.roleAssignments(userId)).filter(item => active(item));
    const roleIds = [...new Set(assignments.map(item => item.role_id))];
    const grants = roleIds.length ? (await this.store.all(`SELECT * FROM role_interface_grants WHERE interface_code=? AND role_id IN (${roleIds.map(() => '?').join(',')})`, [interfaceCode, ...roleIds])).filter(item => active(item)) : [];
    const byRole = new Map(roleIds.map(roleId => [roleId, grants.filter(item => item.role_id === roleId)])); const rules = [];
    for (const assignment of assignments) {
      for (const grant of byRole.get(assignment.role_id) ?? []) {
        let custom = json(grant.custom_scope_json, null);
        if (!custom && ['department', 'department_tree'].includes(grant.record_scope)) custom = { departmentIds: [assignment.scope_id], includeDescendants: grant.record_scope === 'department_tree' };
        rules.push({ ...grant, subject_type: 'role', subject_id: grant.role_id, custom_scope_json: custom ? safeJson(custom) : null });
      }
    }
    this.ruleCache.set(cacheKey, { value: rules, expiresAt: nextExpiry([...assignments, ...grants]) }); return rules;
  }

  async roleSensitive(roleId) {
    const permissions = await this.access.rolePermissions(roleId);
    for (const [code, grant] of permissions) {
      if (grant.effect !== 'allow') continue;
      const definition = await this.store.get('SELECT risk_level FROM permission_definitions WHERE code=?', [code]);
      if (definition?.risk_level === 'R3' || ['iam.permission.assign', 'operation.approve', 'business.record.delete'].includes(code)) return true;
    }
    const grants = await this.store.all('SELECT * FROM role_interface_grants WHERE role_id=?', [roleId]);
    for (const grant of grants) { const iface = await this.store.interfaceByCode(grant.interface_code); if (['R2', 'R3'].includes(iface?.risk)) return true; }
    return false;
  }
  async validateSod(userId, candidateRoleId) {
    const rules = await this.store.all('SELECT * FROM iam_sod_rules WHERE enabled=1');
    if (!rules.length) return;
    const user = publicUser(await this.store.user(userId)); const current = new Set((await this.access.access(user)).permissions);
    for (const item of await this.permissions.effective(user)) if (item.effect === 'allow') current.add(item.interfaceCode);
    for (const [code, grant] of await this.access.rolePermissions(candidateRoleId)) if (grant.effect === 'allow') current.add(code);
    for (const grant of await this.store.all('SELECT * FROM role_interface_grants WHERE role_id=?', [candidateRoleId])) if (grant.effect === 'allow') current.add(grant.interface_code);
    for (const rule of rules) assert(!(current.has(rule.left_permission_code) && current.has(rule.right_permission_code)), 409, 'SOD_CONFLICT', `职责分离冲突：${rule.name}`, { rule: rule.code });
  }
  async batchGrant(actor, input) {
    assert(Array.isArray(input.userIds) && input.userIds.length && input.userIds.length <= 100, 400, 'BATCH_SIZE_INVALID', '批量授权每次支持 1–100 人');
    const role = await this.access.role(input.roleId); assert(role && role.status === 'active', 400, 'ROLE_NOT_FOUND', '角色不存在或已停用');
    assert(['own', 'department', 'department_tree', 'tenant'].includes(input.scopeType), 400, 'SCOPE_INVALID', '角色任职范围无效');
    if (['department', 'department_tree'].includes(input.scopeType)) assert(await this.store.department(input.scopeId), 400, 'ORG_NOT_FOUND', '授权组织不存在');
    for (const userId of input.userIds) {
      const target = await this.store.user(userId); assert(target, 404, 'USER_NOT_FOUND', `用户不存在：${userId}`);
      const scope = input.scopeType === 'own' ? { type: 'department', id: target.department_id } : { type: input.scopeType === 'department_tree' ? 'department' : input.scopeType, id: input.scopeId };
      await this.delegated(actor, userId, input.roleId, scope); await this.validateSod(userId, input.roleId);
    }
    const validFrom = input.validFrom ?? now(); const expiresAt = input.expiresAt ?? null;
    assert(!expiresAt || Date.parse(expiresAt) > Date.parse(validFrom), 400, 'GRANT_PERIOD_INVALID', '到期时间必须晚于生效时间');
    const sensitive = input.requireApproval || await this.roleSensitive(input.roleId);
    const payload = { userIds: input.userIds, roleId: input.roleId, scopeType: input.scopeType, scopeId: input.scopeId ?? null, validFrom, expiresAt };
    if (sensitive) return this.createRequest(actor, 'batch_role_grant', payload, input.reason, 'R3');
    await this.applyBatchGrant(actor.id, payload); return { status: 'APPLIED', count: input.userIds.length };
  }
  async applyBatchGrant(actorId, payload) {
    const role = await this.access.role(payload.roleId);
    await this.store.transaction(async () => {
      for (const userId of payload.userIds) {
        await this.store.insert('user_role_assignments', { id: id('ura'), tenant_id: 'default', user_id: userId, role_id: payload.roleId,
          scope_type: payload.scopeType, scope_id: payload.scopeId, valid_from: payload.validFrom, expires_at: payload.expiresAt,
          assigned_by: actorId, role_permission_version: role.permission_version, created_at: now(), updated_at: now() });
        await this.store.execute('UPDATE users SET auth_epoch=auth_epoch+1 WHERE id=?', [userId]);
      }
    });
    this.invalidate();
  }
  async grantInterface(actor, input) {
    assert(await this.access.role(input.roleId), 400, 'ROLE_NOT_FOUND', '角色不存在');
    const iface = await this.store.interfaceByCode(input.interfaceCode); assert(iface, 404, 'INTERFACE_NOT_FOUND', '接口不存在');
    if (input.recordScope === 'tenant' && !await this.access.systemAdmin(actor)) throw Object.assign(new Error('仅系统管理员可授予租户级数据权限'), { status: 403, code: 'SCOPE_EXCEEDED' });
    const customDepartments = input.customScope?.departmentIds ?? [];
    for (const departmentId of customDepartments) await this.delegated(actor, actor.id, input.roleId, { type: 'department', id: departmentId });
    await this.delegated(actor, actor.id, input.roleId, { type: 'department', id: customDepartments[0] ?? actor.departmentId });
    assert(['allow', 'deny'].includes(input.effect), 400, 'EFFECT_INVALID', '权限效果仅支持 allow/deny');
    assert(SCOPES.includes(input.recordScope), 400, 'SCOPE_INVALID', '数据范围无效');
    const payload = { roleId: input.roleId, interfaceCode: input.interfaceCode, effect: input.effect, recordScope: input.recordScope,
      fields: Array.isArray(input.fields) ? input.fields : [], customScope: input.customScope ?? null,
      validFrom: input.validFrom ?? now(), expiresAt: input.expiresAt ?? null };
    if (['R2', 'R3'].includes(iface.risk) || input.requireApproval) return this.createRequest(actor, 'role_interface_grant', payload, input.reason, iface.risk);
    await this.applyInterfaceGrant(actor.id, payload); return { status: 'APPLIED' };
  }
  async applyInterfaceGrant(actorId, payload) {
    const timestamp = now();
    await this.store.upsert('role_interface_grants', { id: `${payload.roleId}:${payload.interfaceCode}`, tenant_id: 'default', role_id: payload.roleId,
      interface_code: payload.interfaceCode, effect: payload.effect, record_scope: payload.recordScope, fields_json: safeJson(payload.fields),
      custom_scope_json: payload.customScope ? safeJson(payload.customScope) : null, valid_from: payload.validFrom, expires_at: payload.expiresAt,
      status: 'active', created_by: actorId, created_at: timestamp, updated_at: timestamp });
    this.invalidate();
  }
  async createRequest(actor, type, payload, reason, riskLevel) {
    const requestId = id('iamreq');
    await this.store.insert('iam_change_requests', { id: requestId, tenant_id: 'default', request_type: type, payload_json: safeJson(payload),
      reason: text(reason, 1000) || '权限变更申请', risk_level: riskLevel ?? 'R2', status: 'PENDING', requested_by: actor.id,
      reviewed_by: null, review_comment: null, created_at: now(), reviewed_at: null });
    return { status: 'PENDING', id: requestId };
  }
  async requests() { return this.store.all('SELECT * FROM iam_change_requests ORDER BY created_at DESC'); }
  async approveRequest(actor, requestId, input) {
    assert(await this.access.systemAdmin(actor), 403, 'ADMIN_REQUIRED', '敏感权限变更需要系统管理员审批');
    const request = await this.store.get('SELECT * FROM iam_change_requests WHERE id=?', [requestId]); assert(request, 404, 'REQUEST_NOT_FOUND', '变更申请不存在');
    assert(request.status === 'PENDING', 409, 'REQUEST_ALREADY_REVIEWED', '申请已处理');
    assert(request.requested_by !== actor.id, 403, 'SELF_APPROVAL_DENIED', '权限变更申请人与审批人必须分离');
    const decision = input.decision ?? 'approve'; assert(['approve', 'reject'].includes(decision), 400, 'DECISION_INVALID', '审批决定无效');
    const payload = json(request.payload_json, {});
    if (decision === 'approve') {
      if (request.request_type === 'batch_role_grant') await this.applyBatchGrant(actor.id, payload);
      else if (request.request_type === 'role_interface_grant') await this.applyInterfaceGrant(actor.id, payload);
      else assert(false, 400, 'REQUEST_TYPE_INVALID', '不支持的申请类型');
    }
    await this.store.execute('UPDATE iam_change_requests SET status=?, reviewed_by=?, review_comment=?, reviewed_at=? WHERE id=? AND status=\'PENDING\'', [decision === 'approve' ? 'APPROVED' : 'REJECTED', actor.id, text(input.comment, 1000), now(), requestId]);
    await this.audit(actor.id, `iam.${decision}`, requestId, request, payload); return { status: decision === 'approve' ? 'APPROVED' : 'REJECTED' };
  }
  async sodRules() { return this.store.all('SELECT * FROM iam_sod_rules ORDER BY code'); }
  async addSodRule(actor, input) {
    assert(input.leftPermissionCode !== input.rightPermissionCode, 400, 'SOD_RULE_INVALID', '互斥权限不能相同');
    await this.store.insert('iam_sod_rules', { id: id('sod'), tenant_id: 'default', code: text(input.code, 128), name: text(input.name, 190),
      left_permission_code: input.leftPermissionCode, right_permission_code: input.rightPermissionCode, enabled: 1, created_by: actor.id, created_at: now() });
    return { created: true };
  }
  async effective(userId) {
    const raw = await this.store.user(userId); assert(raw, 404, 'USER_NOT_FOUND', '用户不存在'); const user = publicUser(raw);
    return { user, access: await this.access.access(user), assignments: await this.roleAssignments(userId), orgAssignments: await this.orgAssignments(userId), interfaces: await this.permissions.effective(user) };
  }
  async audit(actorId, action, targetId, before, after) {
    await this.store.audit({ requestId: id('req'), actorId, interfaceCode: 'iam.industrial', action, resourceId: targetId, decision: 'ALLOW', reason: 'IAM_INDUSTRIAL_CHANGE', details: { before, after } });
  }
}
