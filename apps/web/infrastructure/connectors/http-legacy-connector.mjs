import { ApiError, assert, json, safeJson } from '../../common/utils.mjs';
export class HttpLegacyConnector {
  constructor(config) { this.config = config; }
  async invoke(iface, input, context) {
    const connector = json(iface.connector_json, {});
    const baseUrl = new URL(connector.baseUrl);
    assert(['http:', 'https:'].includes(baseUrl.protocol), 400, 'CONNECTOR_INVALID', '老系统仅允许 HTTP/HTTPS');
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
      headers: { 'content-type': 'application/json', 'x-moonbridge-request-id': context.requestId, 'x-moonbridge-row-scope': context.scope, 'x-moonbridge-user-id': context.user.id, 'x-moonbridge-agent-id': context.agent?.id ?? '', 'x-moonbridge-department-id': context.agent?.departmentId ?? context.user.departmentId, ...(connector.headers ?? {}), ...(context.headers ?? {}) },
      body: ['GET', 'DELETE'].includes(iface.method) ? undefined : safeJson(input.body ?? input),
      signal: AbortSignal.timeout(this.config.requestTimeoutMillis),
    });
    const buffer = await response.arrayBuffer();
    assert(buffer.byteLength <= this.config.maxResponseBytes, 502, 'UPSTREAM_RESPONSE_TOO_LARGE', '老系统响应超过大小限制');
    const body = buffer.byteLength ? json(Buffer.from(buffer).toString('utf8'), null) : null;
    if (!response.ok) throw new ApiError(502, 'UPSTREAM_ERROR', `老系统返回 HTTP ${response.status}`, { body: typeof body === 'object' ? body : String(body).slice(0, 300) });
    return body;
  }
}
