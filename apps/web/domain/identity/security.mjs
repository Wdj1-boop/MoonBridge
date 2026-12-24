import { randomBytes } from 'node:crypto';
import { OidcService } from './oidc-service.mjs';
import { ApiError, assert, json, publicPermission, publicUser, sha256, verifyPassword } from '../../common/utils.mjs';

const scopeRank = { own: 0, department: 1, department_tree: 2, tenant: 3, custom: 4 };
const tenantOf = value => value?.tenant_id ?? value?.tenantId ?? 'default';
const ruleFields = rule => json(rule.fields_json ?? rule.fields, []);

// An empty field list means unrestricted. Rules for one subject are unioned,
// while user, Agent and interface projections are intersected.
export function intersectFieldRestrictions(first = [], second = []) {
  if (!first.length) return [...new Set(second)];
  if (!second.length) return [...new Set(first)];
  const allowed = new Set(second);
  return [...new Set(first.filter(field => allowed.has(field)))];
}

// Empty lists mean unrestricted. Non-empty restrictions intersect; if the
// intersection of non-empty restrictions is empty the request must be denied
// rather than silently treated as unrestricted.
export function effectiveFieldRestrictions(...sets) {
  const restricted = sets.filter(set => Array.isArray(set) && set.length);
  if (!restricted.length) return { allowed: true, fields: [] };
  let fields = [...new Set(restricted[0])];
  for (const set of restricted.slice(1)) {
    const allowed = new Set(set);
    fields = fields.filter(field => allowed.has(field));
  }
  return fields.length ? { allowed: true, fields } : { allowed: false, fields: [] };
}

export class AuthService {
  assertTenant(user) { assert(this.config.tenantMode !== 'single' || user.tenant_id === (this.config.tenantId ?? 'default'), 401, 'TENANT_SCOPE_DENIED', '身份不属于当前部署支持的租户'); }
  constructor(store, cache, config) { this.store = store; this.cache = cache; this.config = config; this.oidc = config.oidc?.enabled ? new OidcService(config.oidc) : null; }
  async login(username, password, demo = false) {
    assert(!demo || this.config.demoMode, 403, 'DEMO_MODE_DISABLED', '演示免密登录已关闭');
    const user = await this.store.userByName(String(username ?? '').trim());
    assert(user && Boolean(user.active), 401, 'AUTH_INVALID', '用户名或密码错误');
    this.assertTenant(user);
    if (!demo) assert(password && verifyPassword(password, user.password_hash), 401, 'AUTH_INVALID', '用户名或密码错误');
    const token = randomBytes(32).toString('base64url');
    const tokenHash = sha256(token);
    const expiresAt = new Date(Date.now() + this.config.sessionTtlSeconds * 1000).toISOString();
    await this.store.createSession(tokenHash, user.id, user.auth_epoch, expiresAt);
    await this.cache.set(`session:${tokenHash}`, { userId: user.id, authEpoch: user.auth_epoch, expiresAt }, this.config.sessionTtlSeconds);
    return { token, expiresAt, user: publicUser(user), demoMode: demo };
  }
  async me(token) {
    assert(token, 401, 'AUTH_REQUIRED', '请先登录');
    if (this.oidc && token.split('.').length === 3) {
      const identity = await this.oidc.verify(token); const row = await this.store.userByName(identity.username);
      assert(row && Boolean(row.active), 401, 'AUTH_INVALID', 'OIDC 用户未登记或已停用');
      this.assertTenant(row);
      assert(!identity.tenantId || identity.tenantId === row.tenant_id, 401, 'TENANT_SCOPE_DENIED', 'OIDC 租户与用户不匹配');
      assert(identity.authEpoch == null || Number(identity.authEpoch) === Number(row.auth_epoch), 401, 'AUTH_REVOKED', 'OIDC 身份版本已失效');
      return publicUser(row);
    }
    const tokenHash = sha256(token);
    let session = await this.cache.get(`session:${tokenHash}`);
    if (!session) {
      const row = await this.store.session(tokenHash);
      if (row) session = { userId: row.user_id, authEpoch: row.auth_epoch, expiresAt: row.expires_at };
    }
    assert(session && Date.parse(session.expiresAt) > Date.now(), 401, 'AUTH_EXPIRED', '登录已过期，请重新登录');
    const user = await this.store.user(session.userId);
    assert(user && Boolean(user.active) && Number(user.auth_epoch) === Number(session.authEpoch), 401, 'AUTH_REVOKED', '身份已撤销，请重新登录');
    this.assertTenant(user);
    return publicUser(user);
  }
  async logout(token) {
    if (!token) return;
    const tokenHash = sha256(token);
    await this.store.removeSession(tokenHash);
    await this.cache.del(`session:${tokenHash}`);
  }
}

export class PermissionService {
  constructor(store) { this.store = store; this.departmentsCache = null; }
  invalidate() { this.departmentsCache = null; }
  async departments() {
    if (!this.departmentsCache) this.departmentsCache = await this.store.departments();
    return this.departmentsCache;
  }
  async departmentAndParents(departmentId) {
    const departments = await this.departments();
    const result = []; const seen = new Set(); let current = departmentId;
    while (current && !seen.has(current)) {
      seen.add(current); result.push(current);
      current = departments.find(item => item.id === current)?.parent_id;
    }
    return result;
  }
  async departmentAndChildren(departmentId) {
    const departments = await this.departments();
    const result = new Set([departmentId]); let changed = true;
    while (changed) {
      changed = false;
      for (const item of departments) if (item.parent_id && result.has(item.parent_id) && !result.has(item.id)) { result.add(item.id); changed = true; }
    }
    return [...result];
  }
  async subjectDecision(subjectType, subject, interfaceCode) {
    const all = [...await this.store.permissions(), ...(subjectType === 'user' && this.industrial ? await this.industrial.interfaceRules(subject.id, interfaceCode) : [])];
    const tenantId = tenantOf(subject);
    let subjectIds = [subject.id];
    if (subjectType === 'user') subjectIds = [subject.id, ...(await this.departmentAndParents(subject.departmentId))];
    const directRules = all.filter(rule => rule.subject_type !== 'role' && tenantOf(rule) === tenantId && rule.interface_code === interfaceCode && rule.subject_id && subjectIds.includes(rule.subject_id) && (
      rule.subject_id === subject.id ? rule.subject_type === subjectType : rule.subject_type === 'department'
    ));
    const roleRules = all.filter(rule => rule.subject_type === 'role' && tenantOf(rule) === tenantId && rule.interface_code === interfaceCode);
    const rules = [...directRules, ...roleRules];
    const denies = rules.filter(rule => rule.effect === 'deny');
    if (denies.length) return { allowed: false, reason: 'EXPLICIT_DENY', rules: denies.map(publicPermission), scope: 'own', fields: [] };
    const allows = rules.filter(rule => rule.effect === 'allow');
    if (!allows.length) return { allowed: false, reason: 'NO_ALLOW_RULE', rules: [], scope: 'own', fields: [] };
    if (allows.some(rule => scopeRank[rule.record_scope] === undefined)) return { allowed: false, reason: 'INVALID_RECORD_SCOPE', rules: [], scope: 'own', fields: [] };
    const scope = allows.reduce((widest, rule) => scopeRank[rule.record_scope] > scopeRank[widest] ? rule.record_scope : widest, 'own');
    // Allow rules are additive: one unrestricted rule grants all fields.
    const fields = allows.some(rule => ruleFields(rule).length === 0)
      ? []
      : [...new Set(allows.flatMap(rule => ruleFields(rule)))];
    return { allowed: true, reason: 'ALLOW', rules: allows.map(publicPermission), scope, fields, grants: allows.map(rule => ({ scope: rule.record_scope, customScope: json(rule.custom_scope_json, null) })) };
  }
  async baseCheck(user, interfaceCode, agent = null) {
    if (user.active === false) return { allowed: false, reason: 'USER_DISABLED', interfaceCode, userDecision: null, agentDecision: null };
    const iface = await this.store.interfaceByCode(interfaceCode);
    assert(iface, 404, 'INTERFACE_NOT_FOUND', `接口未注册：${interfaceCode}`);
    if (tenantOf(user) !== tenantOf(iface)) return { allowed: false, reason: 'TENANT_SCOPE_DENIED', detail: '人员与接口不属于同一租户', interfaceCode, userDecision: null, agentDecision: null };
    assert(Boolean(iface.enabled), 403, 'INTERFACE_DISABLED', `接口已停用：${interfaceCode}`);
    const userDecision = user.role === 'admin'
      ? { allowed: true, reason: 'TENANT_ADMIN', scope: 'tenant', fields: [], rules: [] }
      : await this.subjectDecision('user', user, interfaceCode);
    if (!userDecision.allowed) return { allowed: false, reason: 'USER_PERMISSION_DENIED', detail: userDecision.reason, interfaceCode, userDecision, agentDecision: null };
    let agentDecision = null;
    if (agent) {
      if (tenantOf(user) !== tenantOf(agent)) return { allowed: false, reason: 'AGENT_TENANT_DENIED', detail: '人员与 Agent 不属于同一租户', interfaceCode, userDecision, agentDecision: null };
      assert(agent.status === 'active', 403, 'AGENT_DISABLED', `Agent 已停用：${agent.name}`);
      agentDecision = await this.subjectDecision('agent', agent, interfaceCode);
      if (!agentDecision.allowed) return { allowed: false, reason: 'AGENT_PERMISSION_DENIED', detail: agentDecision.reason, interfaceCode, userDecision, agentDecision };
    }
    const scopes = [userDecision.scope, ...(agentDecision ? [agentDecision.scope] : [])];
    const scope = scopes.reduce((narrowest, value) => scopeRank[value] < scopeRank[narrowest] ? value : narrowest, 'tenant');
    const fieldDecision = effectiveFieldRestrictions(userDecision.fields, agentDecision?.fields ?? []);
    const fields = fieldDecision.fields;
    if (!fieldDecision.allowed) {
      return { allowed: false, reason: 'FIELD_PERMISSION_DENIED', detail: '人员与 Agent 没有共同的字段权限', interfaceCode, userDecision, agentDecision, fields };
    }
    return { allowed: true, reason: 'ALLOW', interfaceCode, interface: iface, scope, userDecision, agentDecision, fields };
  }
  async checkRecord(user, interfaceCode, record, agent = null, base = null) {
    const decision = base ?? await this.baseCheck(user, interfaceCode, agent);
    if (!decision.allowed) return decision;
    if (tenantOf(record) !== tenantOf(user)) return { ...decision, allowed: false, reason: 'TENANT_SCOPE_DENIED', detail: '记录不属于当前租户' };
    const userRowScope = await this.inDecisionScope(record, decision.userDecision, user.departmentId, user.id);
    if (!userRowScope) return { ...decision, allowed: false, reason: 'ROW_SCOPE_DENIED', detail: '人员数据范围不允许' };
    if (agent) {
      const agentRowScope = await this.inDecisionScope(record, decision.agentDecision, agent.departmentId, agent.id);
      if (!agentRowScope) return { ...decision, allowed: false, reason: 'AGENT_ROW_SCOPE_DENIED', detail: 'Agent 数据范围不允许' };
    }
    return decision;
  }
  async inDecisionScope(record, decision, departmentId, actorId) {
    const grants = decision.grants ?? [{ scope: decision.scope, customScope: null }];
    for (const grant of grants) if (await this.inScope(record, grant.scope, departmentId, actorId, grant.customScope)) return true;
    return false;
  }
  async customInScope(record, custom, departmentId, actorId) {
    if (!custom || typeof custom !== 'object') return false;
    const recordDepartment = record.department_id ?? record.departmentId;
    if (custom.departmentIds?.length) {
      let covered = custom.departmentIds.includes(recordDepartment);
      if (!covered && custom.includeDescendants) {
        for (const id of custom.departmentIds) if ((await this.departmentAndChildren(id)).includes(recordDepartment)) { covered = true; break; }
      }
      if (!covered) return false;
    }
    if (custom.owner === 'subject' && (record.created_by ?? record.createdBy) !== actorId) return false;
    if (custom.statuses?.length && !custom.statuses.includes(record.status)) return false;
    const fieldMap = { departmentId: recordDepartment, status: record.status, createdBy: record.created_by ?? record.createdBy, resourceType: record.resource_type ?? record.resourceType };
    for (const condition of custom.conditions ?? []) {
      if (!Object.hasOwn(fieldMap, condition.field)) return false;
      if (condition.operator === 'eq' && fieldMap[condition.field] !== condition.value) return false;
      if (condition.operator === 'in' && (!Array.isArray(condition.value) || !condition.value.includes(fieldMap[condition.field]))) return false;
      if (!['eq', 'in'].includes(condition.operator)) return false;
    }
    return true;
  }
  async inScope(record, scope, departmentId, actorId, customScope = null) {
    if (!record) return true;
    if (customScope) return this.customInScope(record, customScope, departmentId, actorId);
    if (scope === 'tenant') return true;
    if (scope === 'own') return record.created_by === actorId || record.createdBy === actorId;
    if (scope === 'department') return (record.department_id ?? record.departmentId) === departmentId;
    if (scope === 'department_tree') return (await this.departmentAndChildren(departmentId)).includes(record.department_id ?? record.departmentId);
    if (scope === 'custom') return this.customInScope(record, customScope, departmentId, actorId);
    return false;
  }
  async filterRecords(user, interfaceCode, records, agent = null, base = null) {
    const output = [];
    for (const record of records) if ((await this.checkRecord(user, interfaceCode, record, agent, base)).allowed) output.push(record);
    return output;
  }
  async effective(user, agent = null) {
    const interfaces = await this.store.interfaces(); const output = [];
    for (const iface of interfaces) {
      if (!iface.enabled) continue;
      const decision = await this.baseCheck(user, iface.code, agent);
      output.push({ interfaceCode: iface.code, interfaceName: iface.name, effect: decision.allowed ? 'allow' : 'deny', recordScope: decision.allowed ? decision.scope : null, reason: decision.reason, detail: decision.detail });
    }
    return output;
  }
}

export function requireAdmin(user) {
  if (user.role !== 'admin') throw new ApiError(403, 'ADMIN_REQUIRED', '该操作仅限租户管理员');
}
