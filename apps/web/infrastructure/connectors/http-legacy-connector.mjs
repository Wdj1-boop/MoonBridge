import { ApiError, assert, json, safeJson } from '../../common/utils.mjs';

const blockedHeaders = /^(?:host|content-length|connection|transfer-encoding|upgrade|te|trailer|expect)$/i;
const identityHeaders = /^x-moonbridge-/i;

function customHeaders(...sources) {
  const output = {};
  for (const source of sources) {
    for (const [name, value] of Object.entries(source ?? {})) {
      if (value == null || blockedHeaders.test(name) || identityHeaders.test(name)) continue;
      output[name] = String(value);
    }
  }
  return output;
}

async function readLimitedBody(response, maxBytes) {
  const declared = Number(response.headers.get('content-length'));
  assert(!Number.isFinite(declared) || declared <= maxBytes, 502, 'UPSTREAM_RESPONSE_TOO_LARGE', '老系统响应超过大小限制');
  if (!response.body) return Buffer.alloc(0);
  const reader = response.body.getReader(); const chunks = []; let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) {
      await reader.cancel().catch(() => {});
      throw new ApiError(502, 'UPSTREAM_RESPONSE_TOO_LARGE', '老系统响应超过大小限制');
    }
    chunks.push(Buffer.from(value));
  }
  return Buffer.concat(chunks, size);
}

export class HttpLegacyConnector {
  constructor(config) { this.config = config; }
  async dryRun(iface, input, context) {
    const connector = json(iface.connector_json, {}); const contract = connector.dryRun;
    assert(contract?.path && typeof contract.path === 'string', 400, 'DRY_RUN_UNSUPPORTED', 'HTTP 连接器未登记独立 Dry Run 路径');
    return this.invoke({ ...iface, method: contract.method ?? 'POST', path: contract.path }, input, context);
  }
  async invoke(iface, input, context) {
    const connector = json(iface.connector_json, {});
    const baseUrl = new URL(connector.baseUrl);
    assert(['http:', 'https:'].includes(baseUrl.protocol), 400, 'CONNECTOR_INVALID', '老系统仅允许 HTTP/HTTPS');
    assert(!baseUrl.username && !baseUrl.password, 400, 'CONNECTOR_INVALID', '老系统地址不能包含用户名或密码');
    assert(this.config.allowedOrigins.includes(baseUrl.origin), 403, 'CONNECTOR_ORIGIN_DENIED', `老系统 origin 未加入 allowlist：${baseUrl.origin}`);
    const path = iface.path.replace(/:([A-Za-z0-9_]+)/g, (_match, name) => {
      const value = input.path?.[name] ?? input[name];
      assert(value !== undefined && value !== null && value !== '', 400, 'PATH_PARAMETER_REQUIRED', `缺少路径参数：${name}`);
      return encodeURIComponent(String(value));
    });
    const url = new URL(path, baseUrl);
    assert(url.origin === baseUrl.origin && this.config.allowedOrigins.includes(url.origin), 403, 'CONNECTOR_ORIGIN_DENIED', '请求路径试图越过登记的 origin');
    if (iface.method === 'GET') for (const [key, value] of Object.entries(input.query ?? {})) url.searchParams.set(key, String(value));
    const response = await fetch(url, {
      method: iface.method,
      redirect: 'manual',
      headers: {
        ...customHeaders(connector.headers, context.headers),
        'content-type': 'application/json',
        'x-moonbridge-request-id': context.requestId,
        'x-moonbridge-row-scope': context.scope,
        'x-moonbridge-user-id': context.user.id,
        'x-moonbridge-agent-id': context.agent?.id ?? '',
        'x-moonbridge-department-id': context.agent?.departmentId ?? context.user.departmentId,
        'x-moonbridge-tenant-id': context.user.tenantId ?? context.user.tenant_id ?? 'default',
        'x-moonbridge-auth-epoch': String(context.user.authEpoch ?? context.user.auth_epoch ?? 1),
      },
      body: ['GET', 'DELETE'].includes(iface.method) ? undefined : safeJson(input.body ?? input),
      signal: AbortSignal.timeout(this.config.requestTimeoutMillis),
    });
    if (response.status >= 300 && response.status < 400) {
      await response.body?.cancel().catch(() => {});
      throw new ApiError(502, 'CONNECTOR_REDIRECT_DENIED', '老系统返回重定向，跨地址转发已拦截');
    }
    const buffer = await readLimitedBody(response, this.config.maxResponseBytes);
    const body = buffer.byteLength ? json(Buffer.from(buffer).toString('utf8'), null) : null;
    if (!response.ok) throw new ApiError(502, 'UPSTREAM_ERROR', `老系统返回 HTTP ${response.status}`, { body: typeof body === 'object' ? body : String(body).slice(0, 300) });
    return body;
  }
}
