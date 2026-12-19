import { ApiError, assert, id, json, now, safeJson, text } from '../../common/utils.mjs';
import { resolveTemplates, valueAt } from './integration-normalizer.mjs';

export class IntegrationAuthService {
  constructor(store, providerRegistry, config = {}) { this.store = store; this.providerRegistry = providerRegistry; this.config = config; }
  async init() {
    const timestamp = now();
    await this.store.insert('integration_auth_profiles', { id: 'erp-demo-basic', tenant_id: 'default', service_id: 'service-legacy', type: 'basic_token',
      config_json: safeJson({ login: { method: 'POST', path: '/integration/login', bodyMapping: { username: '{{credential.username}}', password: '{{credential.password}}' }, tokenPath: 'data.token', header: 'Authorization', template: 'Bearer {{token}}', expiresInSeconds: 3600 } }),
      built_in: 1, created_at: timestamp, updated_at: timestamp }, true);
  }
  async optionalProfile(serviceId) { const row = await this.store.get('SELECT * FROM integration_auth_profiles WHERE service_id=?', [serviceId]); return row ? { ...row, config: json(row.config_json, {}) } : null; }
  async profile(serviceId) { const profile = await this.optionalProfile(serviceId); assert(profile, 400, 'AUTH_PROFILE_NOT_FOUND', '服务认证模板未配置，请联系管理员'); return profile; }
  async saveCredential(user, serviceId, input) {
    const profile = await this.profile(serviceId); const service = await this.store.serviceById(serviceId); assert(service?.status === 'active', 404, 'SERVICE_NOT_FOUND', '服务不存在或已停用');
    const username = text(input.username, 500); const password = text(input.password, 1000); assert(username && password, 400, 'CREDENTIAL_INCOMPLETE', '服务账号和密码均不能为空');
    const existing = await this.store.get('SELECT * FROM integration_credentials WHERE user_id=? AND service_id=?', [user.id, serviceId]);
    const timestamp = now(); const credentialId = existing?.id ?? id('cred');
    await this.store.upsert('integration_credentials', { id: credentialId, tenant_id: 'default', user_id: user.id, service_id: serviceId, auth_profile_id: profile.id,
      username_encrypted: this.providerRegistry.encrypt(username), password_encrypted: this.providerRegistry.encrypt(password), token_encrypted: null, token_expires_at: null,
      status: 'active', last_test_status: null, last_tested_at: null, created_at: existing?.created_at ?? timestamp, updated_at: timestamp });
    await this.store.audit({ requestId: id('req'), actorId: user.id, interfaceCode: 'integration.credential.manage', action: existing ? 'update' : 'create', decision: 'ALLOW', reason: 'SERVICE_CREDENTIAL_SAVED', details: { serviceId, credentialId } });
    return { id: credentialId, configured: true, serviceId, status: 'active' };
  }
  async status(user, serviceId) {
    const row = await this.store.get('SELECT * FROM integration_credentials WHERE user_id=? AND service_id=?', [user.id, serviceId]);
    return { configured: Boolean(row && row.status === 'active'), status: row?.status ?? 'missing', lastTestStatus: row?.last_test_status ?? null, lastTestedAt: row?.last_tested_at ?? null, tokenExpiresAt: row?.token_expires_at ?? null };
  }
  async credential(user, serviceId) {
    const row = await this.store.get("SELECT * FROM integration_credentials WHERE user_id=? AND service_id=? AND status='active'", [user.id, serviceId]);
    assert(row, 403, 'CREDENTIAL_REQUIRED', '当前用户尚未配置该服务的账号凭证，请先在“服务认证”菜单完成本人认证，或联系部门负责人'); return row;
  }
  serviceOrigin(service) {
    const url = new URL(service.base_url); const allowed = this.config.legacy?.allowedOrigins ?? [];
    assert(['http:', 'https:'].includes(url.protocol) && allowed.includes(url.origin), 403, 'CONNECTOR_ORIGIN_DENIED', `服务认证地址未加入 legacy.allowedOrigins：${url.origin}`); return url.origin;
  }
  async login(user, serviceId, force = false) {
    const credential = await this.credential(user, serviceId); const profile = await this.profile(serviceId);
    if (!force && credential.token_encrypted && credential.token_expires_at && Date.parse(credential.token_expires_at) - Number(this.config.integration?.credentialRefreshSkewSeconds ?? 60) * 1000 > Date.now()) return this.providerRegistry.decrypt(credential.token_encrypted);
    try {
      const login = profile.config.login; const service = await this.store.serviceById(serviceId); const origin = this.serviceOrigin(service);
      const credentialValues = { username: this.providerRegistry.decrypt(credential.username_encrypted), password: this.providerRegistry.decrypt(credential.password_encrypted) };
      const loginBody = resolveTemplates(login.bodyMapping ?? { username: '{{credential.username}}', password: '{{credential.password}}' }, { credential: credentialValues });
      const url = new URL(login.path, `${origin}/`); assert(url.origin === origin, 403, 'CONNECTOR_ORIGIN_DENIED', '认证路径试图越过登记的 origin');
      const response = await fetch(url, { method: login.method ?? 'POST', headers: { 'content-type': 'application/json' }, body: safeJson(loginBody), signal: AbortSignal.timeout(this.config.legacy?.requestTimeoutMillis ?? 6000) });
      if (!response.ok) throw new ApiError(response.status === 401 ? 401 : 502, response.status === 401 ? 'AUTH_FAILED' : 'AUTH_UNAVAILABLE', response.status === 401 ? '服务账号或密码无效，请重新保存本人凭证' : `认证接口返回 HTTP ${response.status}`);
      const payload = await response.json(); const token = valueAt(payload, login.tokenPath ?? 'data.token'); assert(token, 401, 'AUTH_FAILED', '认证接口未按模板返回有效 Token');
      const expiresAt = new Date(Date.now() + Number(login.expiresInSeconds ?? payload.data?.expiresIn ?? 3600) * 1000).toISOString();
      await this.store.update('integration_credentials', credential.id, { token_encrypted: this.providerRegistry.encrypt(String(token)), token_expires_at: expiresAt, last_test_status: 'ready', last_tested_at: now(), updated_at: now(), status: 'active' });
      return String(token);
    } catch (error) {
      await this.store.update('integration_credentials', credential.id, { token_encrypted: null, token_expires_at: null, last_test_status: 'failed', last_tested_at: now(), updated_at: now() });
      if (error instanceof ApiError) throw error;
      throw new ApiError(502, 'AUTH_UNAVAILABLE', `服务认证暂不可用：${error.message}`);
    }
  }
  async headers(user, serviceId) {
    const token = await this.login(user, serviceId); const profile = await this.profile(serviceId); const login = profile.config.login;
    return { [login.header ?? 'Authorization']: String(login.template ?? 'Bearer {{token}}').replace('{{token}}', token) };
  }
  async test(user, serviceId) { await this.login(user, serviceId, true); return { ...(await this.status(user, serviceId)), tested: true, message: '服务认证成功，Token 已加密缓存' }; }
  async remove(user, serviceId) {
    const row = await this.credential(user, serviceId); await this.store.update('integration_credentials', row.id, { status: 'deleted', token_encrypted: null, token_expires_at: null, password_encrypted: null, updated_at: now() });
    await this.store.audit({ requestId: id('req'), actorId: user.id, interfaceCode: 'integration.credential.manage', action: 'delete', decision: 'ALLOW', reason: 'SERVICE_CREDENTIAL_DELETED', details: { serviceId } }); return { deleted: true, serviceId };
  }
}
