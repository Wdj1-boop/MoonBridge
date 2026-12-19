import { randomBytes } from 'node:crypto';
import { ApiError, assert, json, publicPermission, publicUser, sha256, verifyPassword } from '../../common/utils.mjs';

const scopeRank = { own: 0, department: 1, department_tree: 2, tenant: 3 };

export class AuthService {
  constructor(store, cache, config) { this.store = store; this.cache = cache; this.config = config; }
  async login(username, password, demo = false) {
    const user = await this.store.userByName(String(username ?? '').trim());
    assert(user && Boolean(user.active), 401, 'AUTH_INVALID', '用户名或密码错误');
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
    const tokenHash = sha256(token);
    let session = await this.cache.get(`session:${tokenHash}`);
    if (!session) {
      const row = await this.store.session(tokenHash);
      if (row) session = { userId: row.user_id, authEpoch: row.auth_epoch, expiresAt: row.expires_at };
    }
    assert(session && Date.parse(session.expiresAt) > Date.now(), 401, 'AUTH_EXPIRED', '登录已过期，请重新登录');
    const user = await this.store.user(session.userId);
    assert(user && Boolean(user.active) && Number(user.auth_epoch) === Number(session.authEpoch), 401, 'AUTH_REVOKED', '身份已撤销，请重新登录');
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
    const all = await this.store.permissions();
    let subjectIds = [subject.id];
    if (subjectType === 'user') subjectIds = [subject.id, ...(await this.departmentAndParents(subject.departmentId))];
    const rules = all.filter(rule => rule.interface_code === interfaceCode && rule.subject_id && subjectIds.includes(rule.subject_id) && (
      rule.subject_id === subject.id ? rule.subject_type === subjectType : rule.subject_type === 'department'
    ));
    const denies = rules.filter(rule => rule.effect === 'deny');
    if (denies.length) return { allowed: false, reason: 'EXPLICIT_DENY', rules: denies.map(publicPermission), scope: 'own', fields: [] };
    const allows = rules.filter(rule => rule.effect === 'allow');
    if (!allows.length) return { allowed: false, reason: 'NO_ALLOW_RULE', rules: [], scope: 'own', fields: [] };
    const scope = allows.reduce((widest, rule) => scopeRank[rule.record_scope] > scopeRank[widest] ? rule.record_scope : widest, 'own');
    const fieldRules = allows.map(rule => json(rule.fields_json, [])).filter(fields => fields.length);
    const fields = fieldRules.length ? [...new Set(fieldRules.flat())] : [];
    return { allowed: true, reason: 'ALLOW', rules: allows.map(publicPermission), scope, fields };
  }
  async baseCheck(user, interfaceCode, agent = null) {
    const iface = await this.store.interfaceByCode(interfaceCode);
    assert(iface, 404, 'INTERFACE_NOT_FOUND', `接口未注册：${interfaceCode}`);
    assert(Boolean(iface.enabled), 403, 'INTERFACE_DISABLED', `接口已停用：${interfaceCode}`);
    const userDecision = user.role === 'admin'
      ? { allowed: true, reason: 'TENANT_ADMIN', scope: 'tenant', fields: [], rules: [] }
      : await this.subjectDecision('user', user, interfaceCode);
    if (!userDecision.allowed) return { allowed: false, reason: 'USER_PERMISSION_DENIED', detail: userDecision.reason, interfaceCode, userDecision, agentDecision: null };
    let agentDecision = null;
    if (agent) {
      assert(agent.status === 'active', 403, 'AGENT_DISABLED', `Agent 已停用：${agent.name}`);
      agentDecision = await this.subjectDecision('agent', agent, interfaceCode);
      if (!agentDecision.allowed) return { allowed: false, reason: 'AGENT_PERMISSION_DENIED', detail: agentDecision.reason, interfaceCode, userDecision, agentDecision };
    }
    const scopes = [userDecision.scope, ...(agentDecision ? [agentDecision.scope] : [])];
    const scope = scopes.reduce((narrowest, value) => scopeRank[value] < scopeRank[narrowest] ? value : narrowest, 'tenant');
    return { allowed: true, reason: 'ALLOW', interfaceCode, interface: iface, scope, userDecision, agentDecision, fields: [] };
  }
  async checkRecord(user, interfaceCode, record, agent = null, base = null) {
    const decision = base ?? await this.baseCheck(user, interfaceCode, agent);
    if (!decision.allowed) return decision;
    const userRowScope = await this.inScope(record, decision.userDecision.scope, user.departmentId, user.id);
    if (!userRowScope) return { ...decision, allowed: false, reason: 'ROW_SCOPE_DENIED', detail: '人员数据范围不允许' };
    if (agent) {
      const agentRowScope = await this.inScope(record, decision.agentDecision.scope, agent.departmentId, agent.id);
      if (!agentRowScope) return { ...decision, allowed: false, reason: 'AGENT_ROW_SCOPE_DENIED', detail: 'Agent 数据范围不允许' };
    }
    return decision;
  }
  async inScope(record, scope, departmentId, actorId) {
    if (!record) return true;
    if (scope === 'tenant') return true;
    if (scope === 'own') return record.created_by === actorId || record.createdBy === actorId;
    if (scope === 'department') return (record.department_id ?? record.departmentId) === departmentId;
    if (scope === 'department_tree') return (await this.departmentAndChildren(departmentId)).includes(record.department_id ?? record.departmentId);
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
