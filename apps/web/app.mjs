import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { AgentRegistry, TaskOrchestrator } from './domain/agents.mjs';
import { loadConfig, projectRoot } from './config/loader.mjs';
import { GatewayService } from './domain/gateway.mjs';
import { AgentModelService } from './domain/model-service.mjs';
import { VectorService } from './infrastructure/vector-service.mjs';
import { MiddlewareManager } from './infrastructure/middleware.mjs';
import { AuthService, PermissionService, requireAdmin } from './domain/security.mjs';
import { createStore } from './infrastructure/store.mjs';
import { ApiError, assert, errorPayload, id, json, now, publicAgent, publicInterface, publicPermission, publicUser, redact, safeJson, text } from './common/utils.mjs';

const mime = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.json': 'application/json; charset=utf-8', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon' };

async function readBody(request, limit) {
  const chunks = []; let size = 0;
  for await (const chunk of request) { size += chunk.length; if (size > limit) throw new ApiError(413, 'PAYLOAD_TOO_LARGE', '请求体超过大小限制'); chunks.push(chunk); }
  if (!size) return {};
  const raw = Buffer.concat(chunks).toString('utf8');
  try { return JSON.parse(raw); } catch { throw new ApiError(400, 'JSON_INVALID', '请求体必须是合法 JSON'); }
}

function tokenFrom(request) {
  const header = request.headers.authorization ?? '';
  return header.startsWith('Bearer ') ? header.slice(7) : null;
}

function send(response, status, payload, requestId = payload.requestId, headers = {}) {
  response.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', 'x-request-id': requestId, ...headers });
  response.end(safeJson(payload));
}

function decisionPublic(decision) {
  return { allowed: decision.allowed, reason: decision.reason, detail: decision.detail, interfaceCode: decision.interfaceCode, scope: decision.scope, user: decision.userDecision ? { allowed: decision.userDecision.allowed, reason: decision.userDecision.reason, scope: decision.userDecision.scope } : null, agent: decision.agentDecision ? { allowed: decision.agentDecision.allowed, reason: decision.agentDecision.reason, scope: decision.agentDecision.scope } : null };
}

export async function createApplication(options = {}) {
  const loaded = options.loaded ?? loadConfig(options);
  const { config, bootstrap } = loaded;
  let store; let databaseStatus;
  try {
    store = await createStore(config.database, bootstrap);
    databaseStatus = { configured: config.database.provider, active: store.provider, status: 'ready', detail: '' };
  } catch (error) {
    if (!config.database.fallback || config.database.fallback === config.database.provider) throw error;
    const fallbackConfig = { ...config.database, provider: config.database.fallback };
    store = await createStore(fallbackConfig, bootstrap);
    databaseStatus = { configured: config.database.provider, active: store.provider, status: 'degraded', detail: error.message };
  }
  const middleware = new MiddlewareManager(config, store);
  try { await middleware.init(); } catch (error) { await store.close(); throw error; }
  const permissions = new PermissionService(store);
  const auth = new AuthService(store, middleware.cache, config.auth);
  const vector = new VectorService(store, middleware);
  const gateway = new GatewayService(store, permissions, vector, config);
  const models = new AgentModelService(config, middleware, store);
  const registry = new AgentRegistry(store, models);
  const orchestrator = new TaskOrchestrator(store, gateway, middleware, registry, models);
  const logs = [];
  const log = (entry) => { logs.push({ at: now(), ...entry }); if (logs.length > 100) logs.shift(); if (!options.silent) console.log(`[moonbridge] ${entry.message}`, entry.detail ?? ''); };
  middleware.registry.on('change', payload => {
    if (Array.isArray(payload.interfaces)) Promise.all(payload.interfaces.map(item => upsertInterface(item, 'nacos'))).then(() => log({ message: 'Nacos interfaces synchronized', detail: payload.interfaces.length })).catch(error => log({ message: 'Nacos sync failed', detail: error.message }));
  });
  middleware.registry.on('error', error => log({ message: 'Registry polling failed', detail: error.message }));
  const initialRegistryConfig = await middleware.registry.getConfig();
  if (Array.isArray(initialRegistryConfig.interfaces)) for (const item of initialRegistryConfig.interfaces) await upsertInterface(item, 'nacos');
  try { await vector.indexAll(); } catch (error) { log({ message: 'Vector index initialization degraded', detail: error.message }); databaseStatus.vectorIndexError = error.message; }
  for (const run of await store.runs(200)) if (['queued', 'running', 'cancelling'].includes(run.status)) await store.updateRun(run.id, { status: 'unknown', error: '服务进程重启；为防止重复写，任务未自动重放', currentStep: null });

  async function upsertInterface(input, actorId) {
    assert(/^[a-z][a-z0-9_.-]{2,100}$/.test(input.code), 400, 'SCHEMA_INVALID', '接口编码格式不正确，例如 customer.read');
    assert(['create', 'read', 'update', 'delete', 'search', 'permission'].includes(input.action), 400, 'SCHEMA_INVALID', '接口 action 不受支持');
    assert(['GET', 'POST', 'PUT', 'PATCH', 'DELETE'].includes(input.method), 400, 'SCHEMA_INVALID', 'HTTP method 不受支持');
    const current = await store.interfaceByCode(input.code);
    const connector = input.connector ?? (current ? json(current.connector_json, {}) : { type: 'internal' });
    assert(['internal', 'http'].includes(connector.type), 400, 'CONNECTOR_INVALID', 'connector.type 仅支持 internal/http');
    if (connector.type === 'http') { const origin = new URL(connector.baseUrl).origin; assert(config.legacy.allowedOrigins.includes(origin), 403, 'CONNECTOR_ORIGIN_DENIED', 'connector.baseUrl 必须加入 legacy.allowedOrigins'); }
    await store.upsert('interfaces', {
      id: current?.id ?? `if_${input.code}`, tenant_id: 'default', code: input.code, name: text(input.name, 150),
      resource_type: text(input.resourceType, 80), action: input.action, method: input.method,
      path: text(input.path, 500), risk: input.risk ?? 'R0', enabled: input.enabled === false ? 0 : 1,
      fields_json: safeJson(input.fields ?? []), connector_json: safeJson(connector), updated_at: now(),
    });
    permissions.invalidate();
    return publicInterface(await store.interfaceByCode(input.code));
  }

  async function api(request, response, url, requestId) {
    const pathname = url.pathname;
    if (pathname === '/api/health' && request.method === 'GET') return send(response, 200, { ok: true, data: { service: 'MoonBridge Control', version: '0.2.0', time: now(), database: databaseStatus, middleware: middleware.status() }, requestId });
    if (pathname === '/api/auth/login' && request.method === 'POST') {
      const body = await readBody(request, config.server.requestBodyLimit); const result = await auth.login(body.username, body.password, false);
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/auth/demo' && request.method === 'POST') {
      assert(config.auth.demoMode, 403, 'DEMO_MODE_DISABLED', '演示免密登录已关闭');
      const body = await readBody(request, config.server.requestBodyLimit); const result = await auth.login(body.username, null, true);
      return send(response, 200, { ok: true, data: result, requestId });
    }
    const user = await auth.me(tokenFrom(request));
    if (pathname === '/api/auth/me' && request.method === 'GET') return send(response, 200, { ok: true, data: { user, demoMode: config.auth.demoMode }, requestId });
    if (pathname === '/api/auth/logout' && request.method === 'POST') { await auth.logout(tokenFrom(request)); return send(response, 200, { ok: true, data: { loggedOut: true }, requestId }); }
    const body = ['POST', 'PUT', 'PATCH'].includes(request.method) ? await readBody(request, config.server.requestBodyLimit) : {};

    if (pathname === '/api/bootstrap' && request.method === 'GET') return send(response, 200, { ok: true, data: { user, departments: await store.departments(), users: (await store.users()).map(publicUser), interfaces: (await store.interfaces()).map(publicInterface), agents: await registry.list(), modelProviders: models.catalog(), demoMode: config.auth.demoMode }, requestId });
    if (pathname === '/api/overview' && request.method === 'GET') return send(response, 200, { ok: true, data: { stats: await store.overview(), database: databaseStatus, middleware: middleware.status(), recentAudits: (await store.audits({ limit: 8 })).filter(row => user.role === 'admin' || row.actor_id === user.id), effective: (await permissions.effective(user)).filter(item => item.effect === 'allow').length }, requestId });
    if (pathname === '/api/middleware' && request.method === 'GET') return send(response, 200, { ok: true, data: { database: { ...databaseStatus, health: await store.health() }, components: await middleware.health(), config: redact(config), logs }, requestId });

    if (pathname === '/api/records' && request.method === 'GET') {
      const type = url.searchParams.get('resourceType') ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.read`, input: { query: url.searchParams.get('query') ?? '', limit: url.searchParams.get('limit') ?? 100 }, requestId, idempotencyKey: null });
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/records' && request.method === 'POST') {
      const type = body.resourceType ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.create`, input: body, requestId, idempotencyKey: request.headers['idempotency-key'] ?? id('ui') });
      return send(response, 201, { ok: true, data: result, requestId });
    }
    const recordMatch = pathname.match(/^\/api\/records\/([^/]+)$/);
    if (recordMatch && request.method === 'GET') {
      const type = url.searchParams.get('resourceType') ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.read`, input: { id: decodeURIComponent(recordMatch[1]) }, requestId });
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (recordMatch && request.method === 'PATCH') {
      const result = await gateway.execute({ user, interfaceCode: `${body.resourceType ?? 'customer'}.update`, input: { ...body, id: decodeURIComponent(recordMatch[1]) }, requestId, idempotencyKey: request.headers['idempotency-key'] ?? id('ui') });
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (recordMatch && request.method === 'DELETE') {
      const type = url.searchParams.get('resourceType') ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.delete`, input: { id: decodeURIComponent(recordMatch[1]) }, requestId, idempotencyKey: request.headers['idempotency-key'] ?? id('ui') });
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/search' && request.method === 'POST') {
      const type = body.resourceType ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.search`, input: body, requestId });
      return send(response, 200, { ok: true, data: result, requestId });
    }

    if (pathname === '/api/interfaces' && request.method === 'GET') {
      let items = (await store.interfaces()).map(publicInterface);
      if (user.role !== 'admin') { const allowed = new Set((await permissions.effective(user)).filter(item => item.effect === 'allow').map(item => item.interfaceCode)); items = items.filter(item => allowed.has(item.code)); }
      return send(response, 200, { ok: true, data: { items }, requestId });
    }
    if (pathname === '/api/interfaces' && request.method === 'POST') { requireAdmin(user); return send(response, 201, { ok: true, data: await upsertInterface(body, user.id), requestId }); }

    if (pathname === '/api/permissions' && request.method === 'GET') { requireAdmin(user); return send(response, 200, { ok: true, data: { items: (await store.permissions()).map(publicPermission) }, requestId }); }
    if (pathname === '/api/permissions' && request.method === 'POST') {
      requireAdmin(user);
      assert(await store.interfaceByCode(body.interfaceCode), 400, 'SCHEMA_INVALID', '接口未注册');
      assert(['user', 'department', 'agent'].includes(body.subjectType), 400, 'SCHEMA_INVALID', 'subjectType 仅支持 user/department/agent');
      assert(['allow', 'deny'].includes(body.effect), 400, 'SCHEMA_INVALID', 'effect 仅支持 allow/deny');
      assert(['own', 'department', 'department_tree', 'tenant'].includes(body.recordScope), 400, 'SCHEMA_INVALID', 'recordScope 不受支持');
      const subject = body.subjectType === 'user' ? await store.user(body.subjectId) : body.subjectType === 'agent' ? await store.agent(body.subjectId) : await store.department(body.subjectId);
      assert(subject, 400, 'SCHEMA_INVALID', '授权主体不存在');
      const permissionId = id('perm');
      await store.insert('permissions', { id: permissionId, tenant_id: 'default', interface_code: body.interfaceCode, subject_type: body.subjectType, subject_id: body.subjectId, effect: body.effect, record_scope: body.recordScope, fields_json: safeJson(body.fields ?? []), created_by: user.id, created_at: now() });
      permissions.invalidate();
      return send(response, 201, { ok: true, data: publicPermission(await store.permission(permissionId)), requestId });
    }
    const permissionMatch = pathname.match(/^\/api\/permissions\/([^/]+)$/);
    if (permissionMatch && request.method === 'DELETE') { requireAdmin(user); await store.execute('DELETE FROM permissions WHERE id=?', [permissionMatch[1]]); permissions.invalidate(); return send(response, 200, { ok: true, data: { deleted: true }, requestId }); }
    if (pathname === '/api/permissions/check' && request.method === 'POST') {
      const checkedUser = body.userId && user.role === 'admin' ? publicUser(await store.user(body.userId)) : user;
      assert(checkedUser, 404, 'USER_NOT_FOUND', '人员不存在');
      const agent = body.agentId ? publicAgent(await store.agent(body.agentId)) : null;
      let decision = await permissions.baseCheck(checkedUser, body.interfaceCode, agent);
      if (decision.allowed && body.recordId) { const record = await store.record(body.recordId); if (record) decision = await permissions.checkRecord(checkedUser, body.interfaceCode, record, agent, decision); }
      return send(response, 200, { ok: true, data: decisionPublic(decision), requestId });
    }
    if (pathname === '/api/permissions/effective' && request.method === 'GET') {
      const agent = url.searchParams.get('agentId') ? publicAgent(await store.agent(url.searchParams.get('agentId'))) : null;
      return send(response, 200, { ok: true, data: { items: await permissions.effective(user, agent) }, requestId });
    }

    if (pathname === '/api/agents' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await registry.list() }, requestId });
    if (pathname === '/api/agents' && request.method === 'POST') { requireAdmin(user); return send(response, 201, { ok: true, data: await registry.upsert(body, user.id), requestId }); }
    if (pathname === '/api/agent-runs' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await orchestrator.list(user) }, requestId });
    if (pathname === '/api/agent-runs' && request.method === 'POST') { const run = await orchestrator.start(user, body); return send(response, 202, { ok: true, data: run, requestId }); }
    const runMatch = pathname.match(/^\/api\/agent-runs\/([^/]+)$/);
    if (runMatch && request.method === 'GET') return send(response, 200, { ok: true, data: await orchestrator.get(user, runMatch[1]), requestId });
    const cancelMatch = pathname.match(/^\/api\/agent-runs\/([^/]+)\/cancel$/);
    if (cancelMatch && request.method === 'POST') return send(response, 200, { ok: true, data: await orchestrator.cancel(user, cancelMatch[1]), requestId });
    const evidenceMatch = pathname.match(/^\/api\/agent-runs\/([^/]+)\/evidence$/);
    if (evidenceMatch && request.method === 'GET') {
      const run = await orchestrator.get(user, evidenceMatch[1]); assert(run.evidenceKey, 404, 'EVIDENCE_NOT_READY', '任务证据尚未生成');
      const content = await middleware.objectStore.get(run.evidenceKey);
      response.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'content-disposition': `attachment; filename="${run.id}.json"` }); return response.end(content);
    }

    if (pathname === '/api/audit' && request.method === 'GET') {
      const rows = await store.audits({ limit: 500, decision: url.searchParams.get('decision'), agentId: url.searchParams.get('agentId'), runId: url.searchParams.get('runId') });
      return send(response, 200, { ok: true, data: { items: rows.filter(row => user.role === 'admin' || row.actor_id === user.id).slice(0, 200) }, requestId });
    }
    if (pathname === '/api/demo/scenario' && request.method === 'POST') {
      if (body.name === 'cross-department') {
        const checkedUser = user.role === 'admin' ? publicUser(await store.user('user-sales')) : user;
        try { await gateway.execute({ user: checkedUser, interfaceCode: 'customer.read', input: { id: 'CUS-003' }, requestId }); }
        catch (error) { return send(response, 200, { ok: true, data: { blocked: true, code: error.code, message: error.message, requestId }, requestId }); }
        return send(response, 200, { ok: true, data: { blocked: false, message: '当前身份有权访问该记录；请切换 sales 演示身份验证' }, requestId });
      }
      if (body.name === 'delete-check') return send(response, 202, { ok: true, data: await orchestrator.start(user, { template: 'delete-check', input: { id: body.id ?? 'CUS-001' } }), requestId });
      if (body.name === 'inspect') return send(response, 202, { ok: true, data: await orchestrator.start(user, { template: 'inspect', input: { query: body.query ?? '老系统 权限' } }), requestId });
      if (body.name === 'controlled-create') return send(response, 202, { ok: true, data: await orchestrator.start(user, { template: 'controlled-create', input: { record: { title: body.title ?? `多 Agent 接入客户 ${new Date().toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit' })}`, content: body.content ?? '由业务办理 Agent 新增、信息检索 Agent 回读、权限复核 Agent 汇总的真实演示记录。', owner: user.displayName, departmentId: 'dept-sales' } } }), requestId });
      throw new ApiError(400, 'SCENARIO_NOT_FOUND', '未知演示场景');
    }
    throw new ApiError(404, 'API_NOT_FOUND', `接口不存在：${request.method} ${pathname}`);
  }

  const publicRoot = path.join(projectRoot, 'apps', 'web', 'public');
  const server = http.createServer(async (request, response) => {
    const requestId = id('req');
    response.setHeader('x-content-type-options', 'nosniff');
    response.setHeader('x-frame-options', 'DENY');
    response.setHeader('referrer-policy', 'no-referrer');
    response.setHeader('content-security-policy', "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; font-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'");
    try {
      const url = new URL(request.url, 'http://localhost');
      if (url.pathname.startsWith('/api/')) await api(request, response, url, requestId);
      else {
        assert(['GET', 'HEAD'].includes(request.method), 405, 'METHOD_NOT_ALLOWED', '静态资源仅支持 GET/HEAD');
        const requested = url.pathname === '/' ? 'index.html' : decodeURIComponent(url.pathname.slice(1));
        const file = path.resolve(publicRoot, requested);
        assert(file.startsWith(publicRoot + path.sep) && fs.existsSync(file) && fs.statSync(file).isFile(), 404, 'NOT_FOUND', '页面或资源不存在');
        response.writeHead(200, { 'content-type': mime[path.extname(file)] ?? 'application/octet-stream', 'cache-control': path.extname(file) === '.html' ? 'no-cache' : 'public, max-age=300' });
        if (request.method === 'HEAD') response.end(); else fs.createReadStream(file).pipe(response);
      }
    } catch (error) {
      if (!options.silent && !(error instanceof ApiError)) console.error(error);
      if (!response.headersSent) send(response, error.status ?? 500, errorPayload(error, requestId), requestId);
      else response.end();
    }
  });
  return {
    server, config, store, middleware, permissions, gateway, registry, orchestrator, databaseStatus,
    async start() { await new Promise((resolve, reject) => { server.once('error', reject); server.listen(config.server.port, config.server.host, resolve); }); return server.address(); },
    async close() { for (const timer of orchestrator.active.values()) clearImmediate(timer); await new Promise(resolve => server.listening ? server.close(resolve) : resolve()); await middleware.close(); await store.close(); },
  };
}
