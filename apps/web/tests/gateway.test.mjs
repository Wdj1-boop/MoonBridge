import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-test-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'test.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; const tokens = {};

before(async () => {
  app = await createApplication({ loaded, silent: true });
  const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  for (const username of ['admin', 'sales', 'finance']) {
    const response = await api('/api/auth/demo', 'POST', { username });
    assert.equal(response.status, 200); tokens[username] = response.body.data.token;
  }
});
after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });

async function api(pathname, method = 'GET', body, user = 'admin', headers = {}) {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', ...(user ? { authorization: `Bearer ${tokens[user]}` } : {}), ...headers }, body: body === undefined ? undefined : JSON.stringify(body) });
  const payload = await response.json(); return { status: response.status, body: payload };
}
async function waitRun(runId, user = 'admin') {
  for (let index = 0; index < 100; index++) {
    const response = await api(`/api/agent-runs/${runId}`, 'GET', undefined, user);
    if (!['queued', 'running', 'cancelling'].includes(response.body.data.status)) return response.body.data;
    await new Promise(resolve => setTimeout(resolve, 30));
  }
  assert.fail('Agent run timed out');
}

test('health and authenticated bootstrap are available', async () => {
  const health = await api('/api/health', 'GET', undefined, null); assert.equal(health.status, 200); assert.equal(health.body.data.database.active, 'sqlite');
  const bootstrap = await api('/api/bootstrap'); assert.equal(bootstrap.status, 200); assert.equal(bootstrap.body.data.agents.length, 4); assert.equal(bootstrap.body.data.interfaces.length, 16);
});

test('department row scope filters list and direct read without leaking finance records', async () => {
  const list = await api('/api/records?resourceType=customer', 'GET', undefined, 'sales');
  assert.equal(list.status, 200); assert.deepEqual(list.body.data.items.map(item => item.id).sort(), ['CUS-001', 'CUS-002']);
  const denied = await api('/api/records/CUS-003?resourceType=customer', 'GET', undefined, 'sales');
  assert.equal(denied.status, 403); assert.equal(denied.body.error.code, 'ROW_SCOPE_DENIED');
  const noInterface = await api('/api/records?resourceType=customer', 'GET', undefined, 'finance');
  assert.equal(noInterface.status, 403); assert.equal(noInterface.body.error.code, 'USER_PERMISSION_DENIED');
});

test('real CRUD and idempotent create persist exactly one record', async () => {
  const input = { resourceType: 'customer', title: 'API 闭环测试客户', content: 'create update read delete', departmentId: 'dept-root' };
  const created = await api('/api/records', 'POST', input, 'admin', { 'idempotency-key': 'test-create-once' });
  assert.equal(created.status, 201); const recordId = created.body.data.record.id;
  const replay = await api('/api/records', 'POST', input, 'admin', { 'idempotency-key': 'test-create-once' });
  assert.equal(replay.body.data.idempotentReplay, true); assert.equal(replay.body.data.record.id, recordId);
  const updated = await api(`/api/records/${recordId}`, 'PATCH', { resourceType: 'customer', title: 'API 闭环测试客户 · 已修改', expectedVersion: 1 });
  assert.equal(updated.status, 200); assert.equal(updated.body.data.record.version, 2);
  const removed = await api(`/api/records/${recordId}?resourceType=customer`, 'DELETE', undefined, 'admin', { 'idempotency-key': 'test-delete-once' });
  assert.equal(removed.status, 200); assert.equal(removed.body.data.record.status, 'deleted');
});

test('user permission never substitutes for Agent permission and denied delete leaves record intact', async () => {
  const started = await api('/api/demo/scenario', 'POST', { name: 'delete-check', id: 'CUS-001' });
  assert.equal(started.status, 202); const run = await waitRun(started.body.data.id);
  assert.equal(run.status, 'completed_with_denials');
  assert.equal(run.sharedState.steps.delete.status, 'denied');
  assert.equal(run.sharedState.steps.delete.output.error.code, 'AGENT_PERMISSION_DENIED');
  assert.equal(run.sharedState.steps.verify.status, 'succeeded');
  const record = await api('/api/records/CUS-001?resourceType=customer'); assert.equal(record.status, 200);
  assert.ok(run.evidenceKey);
});

test('multi-Agent controlled create performs create, independent read, policy review and evidence archive', async () => {
  const started = await api('/api/demo/scenario', 'POST', { name: 'controlled-create', title: '多 Agent 自动化验收客户' }, 'sales');
  assert.equal(started.status, 202); const run = await waitRun(started.body.data.id, 'sales');
  assert.equal(run.status, 'completed');
  for (const stepId of ['create', 'verify', 'policy', 'summary']) assert.equal(run.sharedState.steps[stepId].status, 'succeeded');
  assert.equal(run.sharedState.steps.verify.output.record.title, '多 Agent 自动化验收客户');
  const evidence = await fetch(`${base}/api/agent-runs/${run.id}/evidence`, { headers: { authorization: `Bearer ${tokens.sales}` } });
  assert.equal(evidence.status, 200); assert.equal((await evidence.json()).id, run.id);
});

test('semantic search only searches authorized candidates', async () => {
  const result = await api('/api/search', 'POST', { resourceType: 'customer', query: '财务专属客户' }, 'sales');
  assert.equal(result.status, 200); assert.ok(result.body.data.items.every(item => item.departmentId === 'dept-sales'));
});

test('permission changes take effect immediately for later Agent runs', async () => {
  const granted = await api('/api/permissions', 'POST', { interfaceCode: 'customer.delete', subjectType: 'agent', subjectId: 'agent-writer', effect: 'allow', recordScope: 'department' });
  assert.equal(granted.status, 201);
  const started = await api('/api/demo/scenario', 'POST', { name: 'delete-check', id: 'CUS-002' });
  const run = await waitRun(started.body.data.id); assert.equal(run.status, 'completed'); assert.equal(run.sharedState.steps.delete.status, 'succeeded');
  const missing = await api('/api/records/CUS-002?resourceType=customer'); assert.equal(missing.status, 404);
});

test('member cannot administer permissions and all decisions are auditable', async () => {
  const denied = await api('/api/permissions', 'POST', { interfaceCode: 'customer.read', subjectType: 'user', subjectId: 'user-sales-member', effect: 'allow', recordScope: 'department' }, 'finance'); assert.equal(denied.status, 403); assert.equal(denied.body.error.code, 'ACCESS_DENIED');
  const own = await api('/api/permissions', 'GET', undefined, 'finance'); assert.equal(own.status, 200); assert.ok(own.body.data.items.every(rule => rule.subjectType === 'user' && rule.subjectId === 'user-finance'));
  const audits = await api('/api/audit'); assert.equal(audits.status, 200); assert.ok(audits.body.data.items.some(item => item.reason === 'AGENT_PERMISSION_DENIED')); assert.ok(audits.body.data.items.some(item => item.decision === 'ALLOW'));
});
import http from 'node:http';

test('external legacy responses are post-validated and cross-department rows fail closed', async () => {
  const seenHeaders = [];
  const legacy = http.createServer((request, response) => {
    seenHeaders.push(request.headers);
    response.writeHead(200, { 'content-type': 'application/json' });
    response.end(JSON.stringify({ total: 2, items: [
      { id: 'EXT-SALES', title: '本部门老系统记录', departmentId: 'dept-sales', createdBy: 'user-sales' },
      { id: 'EXT-FINANCE', title: '财务越权记录', departmentId: 'dept-finance', createdBy: 'user-finance' },
    ] }));
  });
  await new Promise(resolve => legacy.listen(0, '127.0.0.1', resolve));
  const legacyPort = legacy.address().port; loaded.config.legacy.allowedOrigins.push(`http://127.0.0.1:${legacyPort}`);
  try {
    const baseType = await api('/api/base-data', 'POST', { category: 'business_type', code: 'external', name: '老系统外部记录', metadata: { recordEnabled: false } });
    assert.equal(baseType.status, 201);
    const registered = await api('/api/interfaces', 'POST', { code: 'external.read', name: '老系统查询', resourceType: 'external', action: 'read', method: 'GET', path: '/records', risk: 'R0', fields: ['id', 'title', 'departmentId', 'createdBy'], connector: { type: 'http', baseUrl: `http://127.0.0.1:${legacyPort}` } });
    assert.equal(registered.status, 201);
    for (const [subjectType, subjectId] of [['user', 'user-sales'], ['agent', 'agent-reader']]) {
      const granted = await api('/api/permissions', 'POST', { interfaceCode: 'external.read', subjectType, subjectId, effect: 'allow', recordScope: 'department' });
      assert.equal(granted.status, 201);
    }
    const started = await api('/api/agent-runs', 'POST', { template: 'single', agentId: 'agent-reader', input: { interfaceCode: 'external.read', input: {} } }, 'sales');
    const run = await waitRun(started.body.data.id, 'sales'); assert.equal(run.status, 'completed');
    const output = run.sharedState.steps.invoke.output;
    assert.deepEqual(output.data.items.map(item => item.id), ['EXT-SALES']);
    assert.equal(output.data.total, 1); assert.equal(output.data.upstreamTotal, 2);
    assert.equal(seenHeaders[0]['x-moonbridge-row-scope'], 'department');
    assert.equal(seenHeaders[0]['x-moonbridge-user-id'], 'user-sales');
    assert.equal(seenHeaders[0]['x-moonbridge-agent-id'], 'agent-reader');
  } finally { await new Promise(resolve => legacy.close(resolve)); }
});

test('Agent registration persists execution model and deterministic natural-language planning stays within permissions', async () => {
  const bootstrap = await api('/api/bootstrap');
  assert.equal(bootstrap.body.data.modelProviders[0].provider, 'deterministic');
  const created = await api('/api/agents', 'POST', { id: 'agent-model-test', name: '模型注册验证 Agent', role: 'reader', description: '验证执行模型绑定', departmentId: 'dept-sales', config: { execution: { provider: 'deterministic', model: 'deterministic-dag', temperature: 0 } } });
  assert.equal(created.status, 201); assert.equal(created.body.data.config.execution.model, 'deterministic-dag');
  const invalid = await api('/api/agents', 'POST', { id: 'agent-model-invalid', name: '非法模型 Agent', role: 'reader', description: '非法模型', departmentId: 'dept-sales', config: { execution: { provider: 'openai-compatible', model: 'not-registered' } } });
  assert.equal(invalid.status, 400); assert.equal(invalid.body.error.code, 'AGENT_MODEL_NOT_ALLOWED');
  const granted = await api('/api/permissions', 'POST', { interfaceCode: 'customer.read', subjectType: 'agent', subjectId: 'agent-model-test', effect: 'allow', recordScope: 'department' });
  assert.equal(granted.status, 201);
  const started = await api('/api/agent-runs', 'POST', { template: 'single', agentId: 'agent-model-test', input: { task: '查询老系统接入客户' } }, 'sales');
  assert.equal(started.status, 202); const run = await waitRun(started.body.data.id, 'sales');
  assert.equal(run.status, 'completed');
  assert.equal(run.sharedState.steps.invoke.modelDecision.provider, 'deterministic');
  assert.equal(run.sharedState.steps.invoke.execution.model, 'deterministic-dag');
  assert.ok(run.sharedState.steps.invoke.output.items.length >= 1);
});

test('configured OpenAI-compatible Agent model performs actual tool planning through the backend', async () => {
  const requests = [];
  const modelServer = http.createServer((request, response) => {
    let body = ''; request.on('data', chunk => body += chunk); request.on('end', () => {
      requests.push({ url: request.url, body });
      response.writeHead(200, { 'content-type': 'application/json' });
      if (request.url === '/v1/models') return response.end(JSON.stringify({ data: [{ id: 'demo-llm' }] }));
      if (request.url === '/v1/chat/completions') return response.end(JSON.stringify({ choices: [{ message: { content: '{"interfaceCode":"customer.read","input":{}}' } }] }));
      response.writeHead(404); response.end('{}');
    });
  });
  await new Promise(resolve => modelServer.listen(9002, '127.0.0.1', resolve));
  let remoteApp;
  try {
    const remoteLoaded = loadConfig({ databaseFile: path.join(temp, 'remote-model.db'), objectDirectory: path.join(temp, 'remote-objects') });
    remoteLoaded.config.server.port = 0;
    remoteLoaded.config.agentModel = { ...remoteLoaded.config.agentModel, provider: 'openai-compatible', model: 'demo-llm', allowedModels: 'demo-llm', baseUrl: 'http://127.0.0.1:9002/v1', apiKey: 'test-key' };
    remoteApp = await createApplication({ loaded: remoteLoaded, silent: true }); const address = await remoteApp.start(); const remoteBase = `http://127.0.0.1:${address.port}`;
    const login = await fetch(`${remoteBase}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username: 'admin' }) });
    const token = (await login.json()).data.token;
    const call = async (pathname, payload) => { const response = await fetch(`${remoteBase}${pathname}`, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: JSON.stringify(payload) }); return { status: response.status, body: await response.json() }; };
    const agent = await call('/api/agents', { id: 'agent-remote-model', name: '远程模型 Agent', role: 'reader', description: 'OpenAI 兼容模型测试', departmentId: 'dept-sales', config: { execution: { provider: 'openai-compatible', model: 'demo-llm', temperature: 0 } } });
    assert.equal(agent.status, 201);
    await call('/api/permissions', { interfaceCode: 'customer.read', subjectType: 'agent', subjectId: 'agent-remote-model', effect: 'allow', recordScope: 'department' });
    const started = await call('/api/agent-runs', { template: 'single', agentId: 'agent-remote-model', input: { task: '请查询客户信息' } });
    let run;
    for (let index = 0; index < 100; index++) { const response = await fetch(`${remoteBase}/api/agent-runs/${started.body.data.id}`, { headers: { authorization: `Bearer ${token}` } }); run = (await response.json()).data; if (!['queued','running'].includes(run.status)) break; await new Promise(resolve => setTimeout(resolve, 30)); }
    assert.equal(run.status, 'completed');
    assert.equal(run.sharedState.steps.invoke.modelDecision.provider, 'openai-compatible');
    assert.equal(run.sharedState.steps.invoke.modelDecision.model, 'demo-llm');
    assert.equal(run.sharedState.steps.invoke.output.items[0].title, '澄川智能制造');
    assert.ok(requests.some(request => request.url === '/v1/chat/completions' && request.body.includes('demo-llm')));
  } finally { if (remoteApp) await remoteApp.close(); await new Promise(resolve => modelServer.close(resolve)); }
});

test('admin-managed business types and risk levels drive interface registration', async () => {
  const businessType = await api('/api/base-data', 'POST', { category: 'business_type', code: 'supplier', name: '供应商信息', description: '供应商基础资料', metadata: { recordEnabled: true } });
  assert.equal(businessType.status, 201); assert.equal(businessType.body.data.builtIn, false);
  const risk = await api('/api/base-data', 'POST', { category: 'risk_level', code: 'R4', name: 'R4 · 特别管控', description: '自定义高风险能力' });
  assert.equal(risk.status, 201);
  const registered = await api('/api/interfaces', 'POST', { code: 'supplier.read', name: '查询供应商', resourceType: 'supplier', action: 'read', method: 'GET', path: '/internal/suppliers', risk: 'R4', fields: ['id', 'title', 'departmentId'], connector: { type: 'internal' } });
  assert.equal(registered.status, 201); assert.equal(registered.body.data.risk, 'R4');
  const invalid = await api('/api/interfaces', 'POST', { code: 'supplier.invalid', name: '非法风险', resourceType: 'supplier', action: 'read', method: 'GET', path: '/internal/suppliers', risk: 'R99', fields: [], connector: { type: 'internal' } });
  assert.equal(invalid.status, 400); assert.equal(invalid.body.error.code, 'BASE_DATA_INVALID');
  const renamed = await api(`/api/base-data/${encodeURIComponent(risk.body.data.id)}`, 'PATCH', { name: 'R4 · 极高风险', description: '更新后的风险标签', sortOrder: 50, active: true });
  assert.equal(renamed.status, 200); assert.equal(renamed.body.data.name, 'R4 · 极高风险');
  const inUse = await api(`/api/base-data/${encodeURIComponent(businessType.body.data.id)}`, 'DELETE');
  assert.equal(inUse.status, 409); assert.equal(inUse.body.error.code, 'BASE_DATA_IN_USE');
  const unused = await api('/api/base-data', 'POST', { category: 'business_type', code: 'temporary', name: '临时类型' });
  const removed = await api(`/api/base-data/${encodeURIComponent(unused.body.data.id)}`, 'DELETE');
  assert.equal(removed.status, 200);
  const bootstrap = await api('/api/bootstrap');
  assert.ok(bootstrap.body.data.baseData.some(item => item.category === 'business_type' && item.code === 'supplier'));
  assert.ok(bootstrap.body.data.baseData.some(item => item.category === 'risk_level' && item.code === 'R4' && item.name === 'R4 · 极高风险'));
});

test('interfaces are registered and validated within service and module boundaries', async () => {
  const service = await api('/api/services', 'POST', { code: 'sales-service', name: '销售域服务', description: '销售业务服务', baseUrl: 'http://127.0.0.1:9001' });
  assert.equal(service.status, 201); assert.equal(service.body.data.serviceId, 'service-sales-service');
  const module = await api('/api/modules', 'POST', { serviceId: service.body.data.serviceId, code: 'crm', name: '客户关系模块', description: '销售客户关系接口' });
  assert.equal(module.status, 201); assert.equal(module.body.data.moduleId, 'module-sales-service-crm');
  const registered = await api('/api/interfaces', 'POST', { code: 'supplier.read', name: '查询供应商', resourceType: 'supplier', action: 'read', method: 'GET', path: '/internal/suppliers', risk: 'R4', fields: ['id', 'title', 'departmentId'], connector: { type: 'internal' }, serviceId: service.body.data.serviceId, moduleId: module.body.data.moduleId });
  assert.equal(registered.status, 201); assert.equal(registered.body.data.serviceId, service.body.data.serviceId); assert.equal(registered.body.data.moduleId, module.body.data.moduleId);
  const updated = await api('/api/interfaces/supplier.read', 'PATCH', { name: '查询供应商 · 已编辑', method: 'POST', path: '/internal/suppliers-v2', risk: 'R1', fields: ['id', 'title', 'departmentId', 'version'], serviceId: 'service-core', moduleId: 'module-customer' });
  assert.equal(updated.status, 200); assert.equal(updated.body.data.code, 'supplier.read'); assert.equal(updated.body.data.serviceId, 'service-core'); assert.equal(updated.body.data.moduleId, 'module-customer'); assert.equal(updated.body.data.method, 'POST'); assert.equal(updated.body.data.path, '/internal/suppliers-v2');  const invalid = await api('/api/interfaces', 'POST', { code: 'supplier.invalid.module', name: '错误模块', resourceType: 'supplier', action: 'read', method: 'GET', path: '/internal/suppliers', risk: 'R4', fields: [], connector: { type: 'internal' }, serviceId: service.body.data.serviceId, moduleId: 'module-general' });
  assert.equal(invalid.status, 400); assert.equal(invalid.body.error.code, 'MODULE_INVALID');
  const services = await fetch(`${base}/api/services`, { headers: { authorization: `Bearer ${tokens.admin}` } }).then(response => response.json());
  const savedService = services.data.items.find(item => item.id === service.body.data.serviceId);
  assert.equal(savedService.interfaceCount, 0);
  const coreService = services.data.items.find(item => item.id === 'service-core');
  assert.ok(coreService.modules.find(module => module.id === 'module-customer').interfaceCount >= 1);
});
