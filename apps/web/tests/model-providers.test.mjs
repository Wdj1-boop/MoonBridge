import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-providers-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'providers.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; let token; let legacy;
before(async () => {
  legacy = http.createServer((request, response) => {
    response.writeHead(200, { 'content-type': 'application/json' });
    if (request.url === '/v1/models') return response.end(JSON.stringify({ data: [{ id: 'demo-llm' }, { id: 'other-llm' }] }));
    if (request.url === '/v1/chat/completions') return response.end(JSON.stringify({ choices: [{ message: { content: '{"interfaceCode":"customer.read","input":{}}' } }] }));
    response.writeHead(404); response.end('{}');
  });
  await new Promise(resolve => legacy.listen(9002, '127.0.0.1', resolve));
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  const login = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username: 'admin' }) });
  token = (await login.json()).data.token;
});
after(async () => { await app.close(); await new Promise(resolve => legacy.close(resolve)); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, method = 'GET', body) {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}
async function waitRun(runId) {
  for (let index = 0; index < 100; index++) { const result = await api(`/api/agent-runs/${runId}`); if (!['queued', 'running'].includes(result.body.data.status)) return result.body.data; await new Promise(resolve => setTimeout(resolve, 30)); }
  assert.fail('run timeout');
}

test('model provider registry supports secure creation, health checks and default routing', async () => {
  const created = await api('/api/model-providers', 'POST', { name: '验收模型服务', providerType: 'custom', baseUrl: 'http://127.0.0.1:9002/v1', apiKey: 'test-key', defaultModel: 'demo-llm', allowedModels: ['demo-llm'], settings: { modelDiscovery: true, timeoutMillis: 60000 }, isDefault: true });
  assert.equal(created.status, 201); assert.equal(created.body.data.apiKeyConfigured, true); assert.equal(created.body.data.api_key_encrypted, undefined); assert.equal(created.body.data.apiKey, undefined);
  const providerId = created.body.data.id;
  const tested = await api(`/api/model-providers/${providerId}/test`, 'POST');
  assert.equal(tested.status, 200); assert.equal(tested.body.data.healthStatus, 'ready'); assert.deepEqual(tested.body.data.availableModels, ['demo-llm', 'other-llm']);
  const bootstrap = await api('/api/bootstrap');
  const catalogEntry = bootstrap.body.data.modelProviders.find(item => item.providerId === providerId);
  assert.deepEqual(catalogEntry.models.map(model => model.id), ['demo-llm']);
  const discovered = await api('/api/model-providers/discover', 'POST', { providerType: 'custom', baseUrl: 'http://127.0.0.1:9002/v1', apiKey: 'test-key', allowedModels: ['demo-llm'], settings: { timeoutMillis: 60000 } });
  assert.equal(discovered.status, 200); assert.deepEqual(discovered.body.data.models, ['demo-llm', 'other-llm']);
  const reused = await api('/api/model-providers/discover', 'POST', { providerId, providerType: 'custom', baseUrl: 'http://127.0.0.1:9002/v1', apiKey: '', settings: { timeoutMillis: 60000 } });
  assert.equal(reused.status, 200); assert.deepEqual(reused.body.data.models, ['demo-llm', 'other-llm']);
  assert.equal((await api('/api/model-providers')).body.data.items.length, 1);
  const alternate = await api('/api/model-providers', 'POST', { name: '备用模型服务', providerType: 'custom', baseUrl: 'http://127.0.0.1:9002/v1', apiKey: 'test-key', defaultModel: 'demo-llm', allowedModels: ['demo-llm'], settings: { modelDiscovery: true }, isDefault: false });
  assert.equal(alternate.status, 201);
  const switched = await api(`/api/model-providers/${alternate.body.data.id}/default`, 'POST');
  assert.equal(switched.status, 200); assert.equal(switched.body.data.isDefault, true);
  const list = await api('/api/model-providers');
  assert.equal(list.body.data.items.find(item => item.id === providerId).isDefault, false);
  assert.equal(list.body.data.items.find(item => item.id === alternate.body.data.id).isDefault, true);
  const denied = await api(`/api/model-providers/${alternate.body.data.id}`, 'DELETE');
  assert.equal(denied.status, 409); assert.equal(denied.body.error.code, 'MODEL_PROVIDER_DEFAULT');
});

test('Agent uses the selected providerId and real model through the new provider registry', async () => {
  const created = await api('/api/model-providers', 'POST', { name: 'Agent 专用模型', providerType: 'custom', baseUrl: 'http://127.0.0.1:9002/v1', apiKey: 'test-key', defaultModel: 'demo-llm', allowedModels: ['demo-llm'], settings: { modelDiscovery: true }, isDefault: true });
  assert.equal(created.status, 201); const providerId = created.body.data.id;
  const agent = await api('/api/agents', 'POST', { id: 'agent-provider-registry', name: '供应商注册表 Agent', role: 'reader', description: '验证 providerId 调用', departmentId: 'dept-sales', config: { execution: { provider: 'openai-compatible', providerId, model: 'demo-llm', temperature: 0 } } });
  assert.equal(agent.status, 201);
  await api('/api/permissions', 'POST', { interfaceCode: 'customer.read', subjectType: 'agent', subjectId: 'agent-provider-registry', effect: 'allow', recordScope: 'department' });
  const started = await api('/api/agent-runs', 'POST', { template: 'single', agentId: 'agent-provider-registry', input: { task: '请查询客户信息' } });
  const run = await waitRun(started.body.data.id);
  assert.equal(run.status, 'completed'); assert.equal(run.sharedState.steps.invoke.modelDecision.providerId, providerId); assert.equal(run.sharedState.steps.invoke.modelDecision.model, 'demo-llm');
});
