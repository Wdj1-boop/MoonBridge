import { ApiError, paginateItems, safeJson } from '../../common/utils.mjs';

export async function readBody(request, limit) {
  const chunks = []; let size = 0;
  for await (const chunk of request) { size += chunk.length; if (size > limit) throw new ApiError(413, 'PAYLOAD_TOO_LARGE', '请求体超过大小限制'); chunks.push(chunk); }
  if (!size) return {};
  const raw = Buffer.concat(chunks).toString('utf8');
  try { return JSON.parse(raw); } catch { throw new ApiError(400, 'JSON_INVALID', '请求体必须是合法 JSON'); }
}

export function tokenFrom(request) {
  const header = request.headers.authorization ?? '';
  return header.startsWith('Bearer ') ? header.slice(7) : null;
}

export function send(response, status, payload, requestId = payload.requestId, headers = {}) {
  response.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', 'x-request-id': requestId, ...headers });
  response.end(safeJson(payload));
}

export function listResult(items, url, filter = null) {
  const source = filter ? items.filter(filter) : items;
  if (!url.searchParams.has('page')) return { items: source };
  return paginateItems(source, url.searchParams.get('page'), url.searchParams.get('pageSize'));
}
export function includesQuery(item, query, fields) { if (!query) return true; const normalized = query.toLowerCase(); return fields.map(field => item[field] ?? '').join(' ').toLowerCase().includes(normalized); }

export function decisionPublic(decision) {
  return { allowed: decision.allowed, reason: decision.reason, detail: decision.detail, interfaceCode: decision.interfaceCode, scope: decision.scope, user: decision.userDecision ? { allowed: decision.userDecision.allowed, reason: decision.userDecision.reason, scope: decision.userDecision.scope } : null, agent: decision.agentDecision ? { allowed: decision.agentDecision.allowed, reason: decision.agentDecision.reason, scope: decision.agentDecision.scope } : null };
}
