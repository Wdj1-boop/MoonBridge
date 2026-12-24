import { ApiError } from '../../common/utils.mjs';
import { PERMISSION_DEFINITIONS } from './access-control.mjs';

const tenantOf = value => value?.tenant_id ?? value?.tenantId ?? 'default';
const CAPABILITY_CODES = new Set(PERMISSION_DEFINITIONS.map(item => item.code));
const emptyAccess = effectiveInterfaces => ({
  roles: [], permissions: [], visibleMenus: [], departmentIds: [], isDepartmentManager: false, effectiveInterfaces,
});

// Canonical security entry point shared by the management plane (capabilities)
// and the data plane (interfaces, records and fields). Both engines stay pure
// policy evaluators; this facade adds fail-closed identity, tenant and unknown
// capability checks so no route, service or connector can bypass them.
export class SecurityFacade {
  constructor({ store = null, access, permissions, tenantId = 'default' } = {}) {
    this.store = store;
    this.accessControl = access;
    this.permissionEngine = permissions;
    this.tenantId = tenantId;
  }

  get version() { return this.accessControl.version; }
  get industrial() { return this.accessControl.industrial; }
  set industrial(value) { this.accessControl.industrial = value; this.permissionEngine.industrial = value; }

  checkUser(user) {
    if (!user || typeof user !== 'object') return { allowed: false, reason: 'AUTH_REQUIRED', detail: '缺少认证主体' };
    if (user.active === false) return { allowed: false, reason: 'USER_DISABLED', detail: '身份已停用' };
    if (tenantOf(user) !== this.tenantId) return { allowed: false, reason: 'TENANT_SCOPE_DENIED', detail: '身份不属于当前部署租户' };
    return null;
  }

  async authorizeCapability(user, capabilityCode, target = {}) {
    const invalid = this.checkUser(user);
    if (invalid) return { ...invalid, capabilityCode };
    const code = String(capabilityCode ?? '').trim();
    if (!CAPABILITY_CODES.has(code)) return { allowed: false, reason: 'UNKNOWN_CAPABILITY', detail: `未知能力：${code || '(empty)'}`, capabilityCode: code };
    const targetTenant = target?.tenant_id ?? target?.tenantId;
    if (targetTenant !== undefined && targetTenant !== tenantOf(user)) {
      return { allowed: false, reason: 'TENANT_SCOPE_DENIED', detail: '目标不属于当前租户', capabilityCode: code };
    }
    const decision = await this.accessControl.authorize(user, code, target ?? {});
    return { ...decision, capabilityCode: code };
  }

  async requireCapability(user, capabilityCode, target = {}) {
    const decision = await this.authorizeCapability(user, capabilityCode, target);
    if (!decision.allowed) {
      throw new ApiError(403, 'ACCESS_DENIED', `无权执行 ${capabilityCode}`, { reason: decision.reason, capabilityCode, ...(decision.detail ? { detail: decision.detail } : {}) });
    }
    return decision;
  }

  async authorize(user, capabilityCode, target = {}) { return this.authorizeCapability(user, capabilityCode, target); }
  async require(user, capabilityCode, target = {}) { return this.requireCapability(user, capabilityCode, target); }

  async authorizeInterface(user, interfaceCode, { agent = null, record = null } = {}) {
    const invalid = this.checkUser(user);
    if (invalid) return { ...invalid, interfaceCode };
    const decision = await this.permissionEngine.baseCheck(user, interfaceCode, agent);
    if (!decision.allowed || !record) return decision;
    return this.permissionEngine.checkRecord(user, interfaceCode, record, agent, decision);
  }

  async requireInterface(user, interfaceCode, options = {}) {
    const decision = await this.authorizeInterface(user, interfaceCode, options);
    if (!decision.allowed) throw new ApiError(403, decision.reason ?? 'ACCESS_DENIED', `无权访问接口 ${interfaceCode}`, { reason: decision.reason, interfaceCode, detail: decision.detail });
    return decision;
  }

  // Data-plane engine compatibility, used by Gateway and permission consumers.
  baseCheck(user, interfaceCode, agent = null) { return this.authorizeInterface(user, interfaceCode, { agent }); }
  checkRecord(user, interfaceCode, record, agent = null, base = null) {
    const invalid = this.checkUser(user);
    if (invalid) return { ...invalid, interfaceCode, allowed: false };
    if (!base) return this.authorizeInterface(user, interfaceCode, { agent, record });
    if (!base.allowed) return base;
    return this.permissionEngine.checkRecord(user, interfaceCode, record, agent, base);
  }
  effective(user, agent = null) { return this.permissionEngine.effective(user, agent); }
  filterRecords(user, interfaceCode, records, agent = null, base = null) {
    const invalid = this.checkUser(user);
    if (invalid) return [];
    return this.permissionEngine.filterRecords(user, interfaceCode, records, agent, base);
  }

  async effectivePermissions(user, agent = null) {
    const invalid = this.checkUser(user);
    if (invalid) return { ...invalid, capabilities: [], interfaces: [], access: emptyAccess([]) };
    const [view, interfaces] = await Promise.all([this.accessControl.access(user), this.permissionEngine.effective(user, agent)]);
    const effectiveInterfaces = interfaces.filter(item => item.effect === 'allow').map(item => item.interfaceCode);
    const admin = this.accessControl.isAdmin(user) || await this.accessControl.systemAdmin(user);
    const capabilities = PERMISSION_DEFINITIONS.map(definition => {
      const allowed = view.permissions.includes(definition.code);
      return {
        code: definition.code, name: definition.name, domain: definition.domain, resource: definition.resource,
        action: definition.action, riskLevel: definition.riskLevel, menuCode: definition.menuCode,
        effect: allowed ? 'allow' : 'deny', reason: allowed ? (admin ? 'SYSTEM_ADMIN' : 'ROLE_ALLOWED') : 'NO_ALLOW_RULE',
      };
    });
    return { allowed: true, reason: 'ALLOW', access: { ...view, effectiveInterfaces }, capabilities, interfaces };
  }

  // Management-plane engine compatibility, used by IAM and capability consumers.
  isAdmin(user) { return this.accessControl.isAdmin(user); }
  async systemAdmin(user) { if (this.checkUser(user)) return false; return this.accessControl.systemAdmin(user); }
  async access(user) {
    if (this.checkUser(user)) return emptyAccess([]);
    return this.accessControl.access(user);
  }
  async departmentScope(user, capabilityCode) {
    if (this.checkUser(user)) return { type: 'none' };
    return this.accessControl.departmentScope(user, capabilityCode);
  }
  async delegation(userId, departmentId) {
    const user = { id: userId, tenantId: this.tenantId, active: true };
    if (this.checkUser(user)) return null;
    return this.accessControl.delegation(userId, departmentId);
  }
  async role(roleId) { return this.accessControl.role(roleId); }
  async rolePermissions(roleId, seen) { return this.accessControl.rolePermissions(roleId, seen); }
  async assignments(userId) { return this.accessControl.assignments(userId); }
  async children(departmentId) { return this.accessControl.children(departmentId); }
  invalidate() { this.accessControl.invalidate(); this.permissionEngine.invalidate(); }
}
