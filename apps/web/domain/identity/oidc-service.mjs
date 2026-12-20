import { createPublicKey, verify as verifySignature } from 'node:crypto';
import { ApiError, assert } from '../../common/utils.mjs';

const decode = value => {
  try { return JSON.parse(Buffer.from(value, 'base64url').toString('utf8')); }
  catch { throw new ApiError(401, 'AUTH_INVALID', 'OIDC Token 格式无效'); }
};

export class OidcService {
  constructor(config) { this.config = config; this.keys = new Map(); this.fetchedAt = 0; this.pending = null; }
  async jwks() {
    if (Date.now() - this.fetchedAt < this.config.cacheSeconds * 1000 && this.keys.size) return this.keys;
    if (this.pending) return this.pending;
    this.pending = (async () => {
      let document;
      try {
        const response = await fetch(this.config.jwksUrl, { signal: AbortSignal.timeout(5000), redirect: 'error', headers: { accept: 'application/json' } });
        if (!response.ok) throw new Error(`JWKS HTTP ${response.status}`);
        document = await response.json();
      } catch (error) {
        const staleLimit = (this.config.staleIfErrorSeconds ?? 900) * 1000;
        if (this.keys.size && Date.now() - this.fetchedAt <= staleLimit) return this.keys;
        throw new ApiError(503, 'AUTH_JWKS_UNAVAILABLE', 'OIDC 公钥服务暂不可用，且没有可用的宽限期公钥');
      }
      const keys = new Map();
      for (const key of document.keys ?? []) if (key.kid && key.kty === 'RSA' && (!key.use || key.use === 'sig')) keys.set(key.kid, key);
      this.keys = keys; this.fetchedAt = Date.now(); return keys;
    })();
    try { return await this.pending; } finally { this.pending = null; }
  }
  async verify(token) {
    const parts = String(token).split('.');
    assert(parts.length === 3 && token.length <= 16384, 401, 'AUTH_INVALID', 'OIDC Token 格式无效');
    const header = decode(parts[0]); const payload = decode(parts[1]);
    assert(header.alg === 'RS256' && header.kid, 401, 'AUTH_INVALID', 'OIDC 仅接受带 kid 的 RS256 Token');
    const now = Math.floor(Date.now() / 1000);
    assert(payload.exp && Number(payload.exp) > now, 401, 'AUTH_EXPIRED', 'OIDC Token 已过期');
    assert(!payload.nbf || Number(payload.nbf) <= now + 30, 401, 'AUTH_INVALID', 'OIDC Token 尚未生效');
    assert(payload.iss === this.config.issuer, 401, 'AUTH_INVALID', 'OIDC issuer 不匹配');
    const audiences = Array.isArray(payload.aud) ? payload.aud : [payload.aud];
    assert(audiences.includes(this.config.audience), 401, 'AUTH_INVALID', 'OIDC audience 不匹配');
    const keys = await this.jwks(); const jwk = keys.get(header.kid);
    assert(jwk, 401, 'AUTH_INVALID', 'OIDC 签名公钥不存在');
    const key = createPublicKey({ key: jwk, format: 'jwk' });
    const valid = verifySignature('sha256', Buffer.from(`${parts[0]}.${parts[1]}`), key, Buffer.from(parts[2], 'base64url'));
    assert(valid, 401, 'AUTH_INVALID', 'OIDC 签名验证失败');
    const username = payload[this.config.usernameClaim] ?? payload.sub;
    assert(typeof username === 'string' && username.trim(), 401, 'AUTH_INVALID', 'OIDC 缺少用户标识');
    return { username: username.trim(), tenantId: payload[this.config.tenantClaim] ?? null, authEpoch: payload.auth_epoch ?? null };
  }
}
