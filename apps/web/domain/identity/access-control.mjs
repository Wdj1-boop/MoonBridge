import { ApiError, assert, id, json, now } from '../../common/utils.mjs';

const P = (code, name, domain, resource, action, menu = null, risk = 'R1') => ({ code, name, domain, resource, action, menuCode: menu, riskLevel: risk });
export const PERMISSION_DEFINITIONS = [
  P('workspace.overview.read', '查看概览', 'workspace', 'overview', 'read', 'overview'),
  P('business.record.read', '读取业务信息', 'business', 'record', 'read', 'business'),
  P('business.record.create', '新增业务信息', 'business', 'record', 'create', 'business'),
  P('business.record.update', '修改业务信息', 'business', 'record', 'update', 'business'),
  P('business.record.delete', '删除业务信息', 'business', 'record', 'delete', 'business', 'R2'),
  P('knowledge.base.read', '读取知识库', 'knowledge', 'base', 'read', 'knowledge'),
  P('knowledge.base.manage', '管理知识库', 'knowledge', 'base', 'manage', 'knowledge', 'R2'),
  P('knowledge.document.read', '读取知识文档', 'knowledge', 'document', 'read', 'knowledge'),
  P('knowledge.document.ingest', '导入知识文档', 'knowledge', 'document', 'ingest', 'knowledge', 'R2'),
  P('knowledge.search.execute', '执行知识检索', 'knowledge', 'search', 'execute', 'knowledge'),
  P('chat.session.read', '读取 AI 会话', 'chat', 'session', 'read', 'chat'),
  P('chat.session.create', '创建 AI 会话', 'chat', 'session', 'create', 'chat'),
  P('chat.session.delete', '删除 AI 会话', 'chat', 'session', 'delete', 'chat', 'R2'),
  P('chat.memory.manage', '管理会话记忆', 'chat', 'memory', 'manage', 'chat'),
  P('agent.read', '读取 Agent', 'agent', 'registry', 'read', 'agents'),
  P('agent.manage', '管理 Agent', 'agent', 'registry', 'manage', 'agents', 'R2'),
  P('agent.invoke', '调用 Agent', 'agent', 'registry', 'invoke', 'agents'),
  P('agent.assign_permission', '配置 Agent 权限', 'agent', 'registry', 'assign_permission', 'agents', 'R2'),
  P('tool.read', '读取工具池', 'tool', 'registry', 'read', 'tools'),
  P('tool.create', '登记工具', 'tool', 'registry', 'create', 'tools', 'R2'),
  P('tool.execute', '执行工具', 'tool', 'registry', 'execute', 'tools'),
  P('tool.approve', '审批工具', 'tool', 'registry', 'approve', 'tools', 'R3'),
  P('tool.manage', '管理工具版本', 'tool', 'registry', 'manage', 'tools', 'R2'),
  P('model.provider.read', '读取模型配置', 'model', 'provider', 'read', 'models'),
  P('model.provider.manage', '管理模型配置', 'model', 'provider', 'manage', 'models', 'R3'),
  P('interface.read', '读取接口', 'legacy', 'interface', 'read', 'interfaces'),
  P('interface.manage', '管理接口', 'legacy', 'interface', 'manage', 'interfaces', 'R3'),
  P('integration.read', '查看集成任务与证据', 'integration', 'run', 'read', 'integration'),
  P('integration.run', '执行跨系统集成任务', 'integration', 'run', 'execute', 'integration', 'R2'),
  P('integration.credential.manage', '管理本人服务凭证', 'integration', 'credential', 'manage', 'integration', 'R2'),
  P('middleware.read', '读取中间件', 'infrastructure', 'middleware', 'read', 'middleware'),
  P('middleware.manage', '管理中间件', 'infrastructure', 'middleware', 'manage', 'middleware', 'R3'),
  P('base_data.read', '读取基础信息', 'system', 'base_data', 'read', 'baseData'),
  P('base_data.manage', '管理基础信息', 'system', 'base_data', 'manage', 'baseData', 'R2'),
  P('iam.role.read', '读取角色', 'iam', 'role', 'read', 'iam'),
  P('iam.role.manage', '管理角色', 'iam', 'role', 'manage', 'iam', 'R3'),
  P('iam.user.read', '读取用户', 'iam', 'user', 'read', 'iam'),
  P('iam.user.update', '修改用户', 'iam', 'user', 'update', 'iam', 'R2'),
  P('iam.user.assign_role', '分配用户角色', 'iam', 'user', 'assign_role', 'iam', 'R3'),
  P('iam.department.manage', '管理部门', 'iam', 'department', 'manage', 'iam', 'R3'),
  P('iam.permission.read', '读取接口权限', 'iam', 'permission', 'read', 'permissions'),
  P('iam.permission.assign', '分配接口权限', 'iam', 'permission', 'assign', 'permissions', 'R3'),
  P('iam.permission.delete', '删除接口权限', 'iam', 'permission', 'delete', 'permissions', 'R3'),
  P('audit.read', '读取审计', 'audit', 'event', 'read', 'audit'),
  P('operation.read', '查看写操作与审批证据', 'operation', 'operation', 'read', 'operations'),
  P('operation.dry_run', '执行写操作预检', 'operation', 'operation', 'dry_run', 'operations', 'R2'),
  P('operation.approve', '审批高风险写操作', 'operation', 'operation', 'approve', 'operations', 'R3'),
  P('operation.commit', '提交已审批写操作', 'operation', 'operation', 'commit', 'operations', 'R2'),
  P('operation.reconcile', '执行只读写操作对账', 'operation', 'operation', 'reconcile', 'operations', 'R2'),
  P('operation.compensate', '创建补偿写操作', 'operation', 'operation', 'compensate', 'operations', 'R2'),
  P('guide.read', '读取接入指南', 'workspace', 'guide', 'read', 'guide'),
];
const BUSINESS = ['workspace.overview.read', 'business.record.read', 'business.record.create', 'business.record.update', 'business.record.delete', 'knowledge.base.read', 'knowledge.document.read', 'knowledge.search.execute', 'chat.session.read', 'chat.session.create', 'chat.memory.manage', 'agent.read', 'agent.invoke', 'tool.read', 'tool.execute', 'iam.permission.read', 'audit.read', 'guide.read', 'base_data.read', 'integration.read', 'integration.run', 'integration.credential.manage', 'operation.read', 'operation.dry_run', 'operation.commit', 'operation.reconcile', 'operation.compensate'];
const MANAGER = [...BUSINESS, 'knowledge.base.manage', 'knowledge.document.ingest', 'chat.session.delete', 'iam.role.read', 'iam.user.read', 'iam.user.update', 'iam.user.assign_role', 'iam.permission.read', 'iam.permission.assign', 'iam.permission.delete', 'operation.approve'];
const AUDITOR = ['workspace.overview.read', 'business.record.read', 'knowledge.base.read', 'knowledge.document.read', 'knowledge.search.execute', 'chat.session.read', 'agent.read', 'tool.read', 'model.provider.read', 'interface.read', 'middleware.read', 'base_data.read', 'iam.permission.read', 'audit.read', 'operation.read', 'guide.read'];
const scopeRank = { own: 0, project: 1, department: 2, department_tree: 3, tenant: 4 };
const nextExpiry = rows => rows.reduce((earliest, row) => row.expires_at && Date.parse(row.expires_at) > Date.now() ? Math.min(earliest, Date.parse(row.expires_at)) : earliest, Number.POSITIVE_INFINITY);

export class AccessControlService {
  constructor(store) { this.store = store; this.cache = new Map(); this.roleCache = new Map(); this.version = 1; }
  async init() {
    const timestamp = now();
    for (const permission of PERMISSION_DEFINITIONS) await this.store.insert('permission_definitions', { code: permission.code, tenant_id: 'default', name: permission.name,
      domain: permission.domain, resource: permission.resource, action: permission.action, risk_level: permission.riskLevel,
      supported_scopes_json: JSON.stringify(['own', 'project', 'department', 'department_tree', 'tenant']), delegable_by_json: JSON.stringify(['system_admin']), menu_code: permission.menuCode, built_in: 1 }, true);
    const roles = [
      { id: 'role-system-admin', code: 'system_admin', name: '系统管理员', level: 0, permissions: PERMISSION_DEFINITIONS.map(item => item.code) },
      { id: 'role-department-manager', code: 'department_manager', name: '部门负责人', level: 20, permissions: MANAGER },
      { id: 'role-department-member', code: 'department_member', name: '部门成员', level: 40, permissions: [...BUSINESS.filter(code => code !== 'business.record.delete'), 'chat.session.delete'] },
      { id: 'role-auditor', code: 'auditor', name: '审计查看员', level: 50, permissions: AUDITOR },
    ];
    for (const role of roles) {
      await this.store.insert('roles', { id: role.id, tenant_id: 'default', code: role.code, name: role.name, description: role.name, level: role.level,
        parent_role_id: null, built_in: 1, status: 'active', permission_version: 1, created_by: 'user-admin', created_at: timestamp, updated_at: timestamp }, true);
      for (const code of role.permissions) await this.store.insert('role_permissions', { id: `${role.id}:${code}`, tenant_id: 'default', role_id: role.id,
        permission_code: code, effect: 'allow', constraints_json: '{}', created_at: timestamp, updated_at: timestamp }, true);
    }
    await this.store.insert('user_role_assignments', { id: 'ura-admin-system', tenant_id: 'default', user_id: 'user-admin', role_id: 'role-system-admin', scope_type: 'tenant', scope_id: 'default', valid_from: timestamp, expires_at: null, assigned_by: 'user-admin', role_permission_version: 1, created_at: timestamp, updated_at: timestamp }, true);
    await this.store.insert('user_role_assignments', { id: 'ura-sales-manager', tenant_id: 'default', user_id: 'user-sales', role_id: 'role-department-manager', scope_type: 'department', scope_id: 'dept-sales', valid_from: timestamp, expires_at: null, assigned_by: 'user-admin', role_permission_version: 1, created_at: timestamp, updated_at: timestamp }, true);
    if (await this.store.user('user-sales-member')) await this.store.insert('user_role_assignments', { id: 'ura-sales-member', tenant_id: 'default', user_id: 'user-sales-member', role_id: 'role-department-member', scope_type: 'department', scope_id: 'dept-sales', valid_from: timestamp, expires_at: null, assigned_by: 'user-admin', role_permission_version: 1, created_at: timestamp, updated_at: timestamp }, true);
    await this.store.insert('user_role_assignments', { id: 'ura-finance-member', tenant_id: 'default', user_id: 'user-finance', role_id: 'role-department-member', scope_type: 'department', scope_id: 'dept-finance', valid_from: timestamp, expires_at: null, assigned_by: 'user-admin', role_permission_version: 1, created_at: timestamp, updated_at: timestamp }, true);
    await this.store.insert('delegation_policies', { id: 'delegation-sales-default', tenant_id: 'default', name: '客户运营部委派策略',
      allowed_role_ids_json: JSON.stringify(['role-department-member']), allowed_permission_codes_json: JSON.stringify(MANAGER), max_scope: 'department', max_role_level: 50,
      created_by: 'user-admin', created_at: timestamp, updated_at: timestamp }, true);
    await this.store.insert('department_managers', { id: 'manager-sales', tenant_id: 'default', department_id: 'dept-sales', user_id: 'user-sales',
      delegation_policy_id: 'delegation-sales-default', assigned_by: 'user-admin', created_at: timestamp, updated_at: timestamp }, true);
  }
  invalidate() { this.version++; this.cache.clear(); this.roleCache.clear(); }
  isAdmin(user) { return user.role === 'admin'; }
  async systemAdmin(user) { if (this.isAdmin(user)) return true; return (await this.assignments(user.id)).some(item => item.role_id === 'role-system-admin' && item.scope_type === 'tenant' && Date.parse(item.valid_from) <= Date.now() && (!item.expires_at || Date.parse(item.expires_at) > Date.now())); }
  async role(roleId) { return this.store.get('SELECT * FROM roles WHERE id=? AND tenant_id=?', [roleId, 'default']); }
  async rolePermissions(roleId, seen = new Set()) {
    if (seen.has(roleId) || seen.size > 3) return new Map();
    if (!seen.size && this.roleCache.has(roleId)) return this.roleCache.get(roleId);
    const role = await this.role(roleId); if (!role || role.status !== 'active') return new Map();
    const next = new Set(seen); next.add(roleId); const result = role.parent_role_id ? await this.rolePermissions(role.parent_role_id, next) : new Map();
    for (const row of await this.store.all('SELECT * FROM role_permissions WHERE role_id=?', [roleId])) result.set(row.permission_code, { effect: row.effect, constraints: json(row.constraints_json, {}), roleId, depth: next.size - 1 });
    if (!seen.size) this.roleCache.set(roleId, result);
    return result;
  }

  async assignments(userId) { return this.industrial ? this.industrial.roleAssignments(userId) : this.store.all('SELECT * FROM user_role_assignments WHERE user_id=? AND tenant_id=?', [userId, 'default']); }
  async access(user) {
    const key = `${user.id}:${this.version}`; const cached = this.cache.get(key); if (cached && cached.expiresAt > Date.now()) return cached.value;
    const assignments = (await this.assignments(user.id)).filter(item => Date.parse(item.valid_from) <= Date.now() && (!item.expires_at || Date.parse(item.expires_at) > Date.now()));
    const roles = []; for (const assignment of assignments) { const role = await this.role(assignment.role_id); if (role) roles.push({ ...role, assignment }); }
    const roleMaps = await Promise.all(roles.map(role => this.rolePermissions(role.id)));
    const deniedCodes = new Set(roleMaps.flatMap(map => [...map.entries()].filter(([, value]) => value.effect === 'deny').map(([code]) => code)));
    const permissionCodes = this.isAdmin(user) ? PERMISSION_DEFINITIONS.map(item => item.code) : [...new Set(roleMaps.flatMap(map => [...map.entries()].filter(([code, value]) => value.effect === 'allow' && !deniedCodes.has(code)).map(([code]) => code)))];
    const visibleMenus = []; for (const code of permissionCodes) { const definition = PERMISSION_DEFINITIONS.find(item => item.code === code); if (definition?.menuCode && !visibleMenus.includes(definition.menuCode)) visibleMenus.push(definition.menuCode); }
    const managers = await this.store.all('SELECT * FROM department_managers WHERE user_id=?', [user.id]);
    const result = { roles: roles.map(role => ({ id: role.id, code: role.code, name: role.name, level: role.level, scopeType: role.assignment.scope_type, scopeId: role.assignment.scope_id })),
      permissions: permissionCodes, visibleMenus, departmentIds: managers.map(row => row.department_id), isDepartmentManager: managers.length > 0 };
    this.cache.set(key, { value: result, expiresAt: nextExpiry(assignments) }); return result;
  }
  async children(departmentId) {
    const departments = await this.store.departments(); const result = new Set([departmentId]); let changed = true;
    while (changed) { changed = false; for (const department of departments) if (department.parent_id && result.has(department.parent_id) && !result.has(department.id)) { result.add(department.id); changed = true; } }
    return [...result];
  }
  covers(scope, target = {}) {
    if (!target.departmentId && !target.projectId && !target.ownerUserId && !target.targetUserId) return true;
    if (scope.type === 'tenant') return true;
    if (scope.type === 'own') return (target.ownerUserId ?? target.targetUserId) === target.actorId;
    if (scope.type === 'department') return target.departmentId === scope.id;
    if (scope.type === 'project') return target.projectId === scope.id;
    return false;
  }
  async authorize(user, permissionCode, target = {}) {
    if (this.isAdmin(user)) return { allowed: true, reason: 'SYSTEM_ADMIN' };
    const candidates = []; const assignments = (await this.assignments(user.id)).filter(item => Date.parse(item.valid_from) <= Date.now() && (!item.expires_at || Date.parse(item.expires_at) > Date.now()));
    for (const assignment of assignments) {
      const permissions = await this.rolePermissions(assignment.role_id); const permission = permissions.get(permissionCode); if (!permission) continue;
      const scope = { type: assignment.scope_type, id: assignment.scope_id };
      let covered = this.covers(scope, { ...target, actorId: user.id });
      if (!covered && assignment.scope_type === 'department_tree' && target.departmentId) covered = (await this.children(assignment.scope_id)).includes(target.departmentId);
      if (covered) candidates.push({ ...permission, scope, assignment });
    }
    if (!candidates.length) return { allowed: false, reason: 'NO_ALLOW_RULE' };
    if (candidates.some(candidate => candidate.effect === 'deny')) return { allowed: false, reason: 'EXPLICIT_DENY' };
    candidates.sort((a, b) => scopeRank[a.scope.type] - scopeRank[b.scope.type] || a.depth - b.depth);
    const best = candidates[0]; const same = candidates.filter(item => scopeRank[item.scope.type] === scopeRank[best.scope.type] && item.depth === best.depth);
    const denied = same.find(item => item.effect === 'deny'); if (denied) return { allowed: false, reason: 'EXPLICIT_DENY', rule: denied };
    return { allowed: true, reason: 'ROLE_ALLOWED', rule: best };
  }
  async require(user, permissionCode, target = {}) { const decision = await this.authorize(user, permissionCode, target); if (!decision.allowed) throw new ApiError(403, 'ACCESS_DENIED', `无权执行 ${permissionCode}`, { reason: decision.reason }); return decision; }
  async departmentScope(user, permissionCode) {
    if (this.isAdmin(user)) return { type: 'tenant' };
    const assignments = await this.assignments(user.id); const departments = new Set(); let own = false;
    for (const assignment of assignments) {
      const permissions = await this.rolePermissions(assignment.role_id); if (!permissions.has(permissionCode)) continue;
      if (assignment.scope_type === 'tenant') return { type: 'tenant' };
      if (assignment.scope_type === 'department') departments.add(assignment.scope_id);
      if (assignment.scope_type === 'department_tree') for (const id of await this.children(assignment.scope_id)) departments.add(id);
      if (assignment.scope_type === 'own') own = true;
    }
    if (departments.size) return { type: 'departments', ids: [...departments] };
    return own ? { type: 'own' } : { type: 'none' };
  }
  async delegation(userId, departmentId) {
    const manager = await this.store.get('SELECT * FROM department_managers WHERE user_id=? AND department_id=?', [userId, departmentId]);
    if (!manager) return null; const policy = await this.store.get('SELECT * FROM delegation_policies WHERE id=?', [manager.delegation_policy_id]);
    return { manager, policy };
  }
}
