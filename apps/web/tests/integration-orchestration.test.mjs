import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { createLegacyDemoServer } from '../../examples/legacy-server.mjs';
import { publicAgent, publicUser } from '../common/utils.mjs';
import { decimalToCents, centsToDecimal } from '../domain/integrations/integration-executor.mjs';
import { selectEntity } from '../domain/integrations/integration-normalizer.mjs';
import { IntegrationPlanner } from '../domain/integrations/integration-planner.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-integration-'));
let app; let legacy; let base; let token; let salesToken; let financeToken;
const goal = '帮我看下中兴公司客户在ERP系统中总共的下了多少订单，利润是多少，另外对应多少笔出货单';
async function api(pathname, method = 'GET', body, auth = token) {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', ...(auth ? { authorization: `Bearer ${auth}` } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}
async function login(username) { const result = await api('/api/auth/demo', 'POST', { username }, null); return result.body.data.token; }
async function waitRun(runId) { for (let index = 0; index < 150; index++) { const result = await api(`/api/ai/runs/${runId}`); if (['completed', 'failed'].includes(result.body.data.status)) return result.body.data; await new Promise(resolve => setTimeout(resolve, 20)); } assert.fail('AI run timeout'); }

test.before(async () => {
  legacy = createLegacyDemoServer(); await new Promise(resolve => legacy.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${legacy.address().port}`;
  const loaded = loadConfig({ databaseFile: path.join(temp, 'integration.db'), objectDirectory: path.join(temp, 'objects') });
  loaded.config.server.port = 0; loaded.config.legacy.allowedOrigins = [...loaded.config.legacy.allowedOrigins, origin];
  loaded.bootstrap = structuredClone(loaded.bootstrap);
  loaded.bootstrap.services.find(item => item.id === 'service-legacy').baseUrl = origin;
  for (const item of loaded.bootstrap.interfaces) if (item.integrationEnabled) item.connector.baseUrl = origin;
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  token = await login('admin'); salesToken = await login('sales'); financeToken = await login('finance');
});
test.after(async () => { if (app) await app.close(); if (legacy) await new Promise(resolve => legacy.close(resolve)); fs.rmSync(temp, { recursive: true, force: true }); });

test('catalog and plan preview are generated from service-module-interface semantics', async () => {
  const catalog = await api('/api/integration/catalog'); assert.equal(catalog.status, 200);
  assert.deepEqual(catalog.body.data.items.map(item => item.capability).sort(), ['erp.customer.search', 'erp.finance.profit', 'erp.order.search', 'erp.shipment.search']);
  assert.ok(catalog.body.data.items.every(item => item.service.id === 'service-legacy' && item.module.id));
  assert.ok(!JSON.stringify(catalog.body).includes('admin123'));
  const preview = await api('/api/integration/plans:preview', 'POST', { goal }); assert.equal(preview.status, 200, JSON.stringify(preview.body));
  assert.equal(preview.body.data.goalSpec.customerName, '中兴公司'); assert.equal(preview.body.data.steps.length, 4);
  assert.deepEqual(preview.body.data.parallelGroups, [['customer'], ['orders', 'shipments', 'finance']]);
  assert.ok(preview.body.data.steps.every(step => step.allowed));
});

test('per-user credentials login, cache encrypted tokens, and execute the real cross-system DAG', async () => {
  let status = await api('/api/integration/services/service-legacy/credential'); assert.equal(status.body.data.configured, false);
  const saved = await api('/api/integration/services/service-legacy/credential', 'PUT', { username: 'admin', password: 'admin123' }); assert.equal(saved.status, 200); assert.ok(!JSON.stringify(saved.body).includes('admin123'));
  const tested = await api('/api/integration/services/service-legacy/credential/test', 'POST', {}); assert.equal(tested.status, 200, JSON.stringify(tested.body)); assert.equal(tested.body.data.lastTestStatus, 'ready');
  const run = await api('/api/integration/runs', 'POST', { goal }); assert.equal(run.status, 201, JSON.stringify(run.body));
  assert.equal(run.body.data.status, 'completed', JSON.stringify(run.body.data)); assert.equal(run.body.data.result.metrics.orderCount, 3); assert.equal(run.body.data.result.metrics.shipmentCount, 2); assert.equal(run.body.data.result.metrics.profit, '34000.25');
  const evidence = await api(`/api/integration/runs/${run.body.data.id}/evidence`); assert.equal(evidence.status, 200);
  assert.equal(evidence.body.data.steps.length, 4); assert.ok(evidence.body.data.steps.every(step => step.status === 'succeeded'), JSON.stringify(evidence.body.data.steps));
  const customer = evidence.body.data.steps.find(step => step.id.endsWith(':customer')); assert.equal(customer.input.keyword, '中兴公司');
  for (const id of ['orders', 'shipments', 'finance']) assert.equal(evidence.body.data.steps.find(step => step.id.endsWith(`:${id}`)).input.customerId, 'ZTE-001');
  const serialized = JSON.stringify(evidence.body); assert.ok(!serialized.includes('admin123')); assert.ok(!serialized.includes('demo.ey')); assert.ok(!/Bearer\s+demo\./.test(serialized));
  const credential = await app.store.get('SELECT * FROM integration_credentials WHERE user_id=? AND service_id=?', ['user-admin', 'service-legacy']);
  assert.ok(credential.password_encrypted.startsWith('v1:')); assert.ok(credential.token_encrypted.startsWith('v1:')); assert.ok(!credential.token_encrypted.includes('demo.'));
});

test('automatic integration routing refuses a model-preferred but unauthorized Agent', async () => {
  const timestamp = new Date().toISOString(); await app.store.insert('agents', { id: 'agent-remote-unauthorized', tenant_id: 'default', name: '无 ERP 权限的远程模型 Agent', role: 'reader', description: '验证模型偏好不能越过接口权限', department_id: 'dept-sales', owner_user_id: 'user-admin', status: 'active', version: 1, config_json: JSON.stringify({ execution: { provider: 'openai-compatible', providerId: 'provider-default', model: 'unavailable-remote' } }), created_at: timestamp, updated_at: timestamp }, true);
  const admin = publicUser(await app.store.user('user-admin')); const generic = await app.router.route(admin, goal); assert.equal(generic.agent.id, 'agent-remote-unauthorized');
  const selected = await app.integrations.resolveAgent(admin, goal); assert.equal(selected.id, 'agent-reader');
  const run = await api('/api/integration/runs', 'POST', { goal }); assert.equal(run.status, 201); assert.equal(run.body.data.agentId, 'agent-reader'); assert.equal(run.body.data.status, 'completed');
});

test('AI session automatically selects agent, runs integration and exposes linked evidence', async () => {
  const session = await api('/api/ai/sessions', 'POST', { title: 'ERP 经营查询' }); assert.equal(session.status, 201);
  const sent = await api(`/api/ai/sessions/${session.body.data.id}/messages`, 'POST', { content: goal }); const aiRun = await waitRun(sent.body.data.id); assert.equal(aiRun.status, 'completed', aiRun.error);
  const messages = await api(`/api/ai/sessions/${session.body.data.id}/messages`); const answer = messages.body.data.items.at(-1).content;
  assert.ok(answer.includes('订单共 3 笔'), answer); assert.ok(answer.includes('出货单共 2 笔'), answer); assert.ok(answer.includes('34000.25 CNY'), answer); assert.ok(answer.includes('证据接口'));
  const evidence = await api(`/api/ai/runs/${aiRun.id}/evidence`); assert.equal(evidence.body.data.integration.run.result.metrics.orderCount, 3); assert.ok(evidence.body.data.integration.steps.length === 4);
  const integration = await app.store.get('SELECT * FROM integration_runs WHERE ai_run_id=?', [aiRun.id]); assert.equal(integration.agent_id, 'agent-reader');
});

test('permission denial, missing credential, empty result and partial failures are explicit', async () => {
  const financeRun = await api('/api/integration/runs', 'POST', { goal }, financeToken); assert.equal(financeRun.status, 403); assert.equal(financeRun.body.error.code, 'INTEGRATION_PERMISSION_DENIED');
  const admin = publicUser(await app.store.user('user-admin')); const writer = publicAgent(await app.store.agent('agent-writer'));
  await assert.rejects(() => app.integrations.run(admin, goal, { agent: writer }), error => error.code === 'INTEGRATION_PERMISSION_DENIED');
  const empty = await api('/api/integration/runs', 'POST', { goal: '查询不存在公司在 ERP 中的订单' }); assert.equal(empty.body.data.status, 'failed'); assert.ok(empty.body.data.result.failures.some(item => item.code === 'INTEGRATION_EMPTY_RESULT'));
  const deleted = await api('/api/integration/services/service-legacy/credential', 'DELETE'); assert.equal(deleted.status, 200);
  const missing = await api('/api/integration/runs', 'POST', { goal }); assert.equal(missing.body.data.status, 'failed'); assert.ok(missing.body.data.result.failures.some(item => item.code === 'CREDENTIAL_REQUIRED'));
  await api('/api/integration/services/service-legacy/credential', 'PUT', { username: 'admin', password: 'admin123' });
  await app.store.update('interfaces', 'if_erp.shipment.search', { path: '/integration/not-found' });
  const partial = await api('/api/integration/runs', 'POST', { goal }); assert.equal(partial.body.data.status, 'partial', JSON.stringify(partial.body.data)); assert.equal(partial.body.data.result.metrics.orderCount, 3); assert.equal(partial.body.data.result.metrics.profit, '34000.25'); assert.ok(partial.body.data.result.failures.some(item => item.stepId === 'shipments'));
  await app.store.update('interfaces', 'if_erp.shipment.search', { path: '/integration/shipments/search' });
});

test('money arithmetic and ambiguous matching never guess', () => {
  assert.equal(decimalToCents('-1000.25'), -100025n); assert.equal(centsToDecimal(2300000n + 1200050n - 100025n), '34000.25');
  assert.throws(() => selectEntity({ items: [{ customerId: '1', name: '同名公司' }, { customerId: '2', name: '同名公司' }] }, 'unique', { customerName: '同名公司' }), error => error.code === 'INTEGRATION_AMBIGUOUS_RESULT');
});


test('remote model can interpret goals only inside the schema-constrained metric set', async () => {
  const calls = []; const models = { config: { agentModel: { allowRemoteContent: false } }, executionFor: () => ({ model: 'demo-planner' }), remoteClient: async () => ({ config: { baseUrl: 'http://127.0.0.1:11434/v1' }, chat: async (messages) => { calls.push(messages); return '{"customerName":"中兴公司","metrics":["orderCount","profit","unsafeMetric"]}'; } }) };
  const planner = new IntegrationPlanner(app.store, app.gateway.permissions, models); const plan = await planner.plan(publicUser(await app.store.user('user-admin')), publicAgent(await app.store.agent('agent-reader')), goal);
  assert.equal(plan.goalSpec.plannerMode, 'remote_model_schema_constrained'); assert.deepEqual(plan.goalSpec.metrics.sort(), ['orderCount', 'profit']); assert.ok(!plan.goalSpec.metrics.includes('unsafeMetric'));
  assert.ok(calls[0][1].content.includes('requestSchema')); assert.ok(!calls[0][1].content.includes('admin123'));
});


test('new semantic metrics execute without changing planner code', async () => {
  const registered = await api('/api/interfaces', 'POST', {
    code: 'erp.return.search', name: 'ERP 退货单查询', resourceType: 'order', action: 'search', method: 'POST', path: '/integration/orders/search',
    risk: 'R0', fields: [], serviceId: 'service-legacy', moduleId: 'module-legacy-order', matchStrategy: 'all', integrationEnabled: true,
    requestSchema: { type: 'object', required: ['customerId'], properties: { customerId: { type: 'string' } }, additionalProperties: false },
    responseSchema: { type: 'object', required: ['orderId', 'customerId', 'departmentId'], properties: { orderId: { type: 'string' }, customerId: { type: 'string' }, departmentId: { type: 'string' } } },
    connector: { type: 'http', baseUrl: `http://127.0.0.1:${legacy.address().port}` },
    requestMapping: {
      capability: 'erp.return.search', body: { customerId: '{{steps.customer.output.selected.customerId}}' },
      semantic: { metrics: [{ code: 'returnCount', stepId: 'returns', name: '查询退货单', label: '退货', displayLabel: '退货（笔）', unit: '笔', kind: 'count', idFields: ['orderId', 'id'], keywords: ['退货', 'return'], dependsOn: ['customer'], order: 4 }] },
    },
    responseMapping: { itemsPath: 'data.items', fields: { orderId: 'orderId', customerId: 'customerId', orderDate: 'orderDate', amount: 'amount', currency: 'currency', departmentId: 'departmentId', createdBy: 'createdBy' } },
  });
  assert.equal(registered.status, 201, JSON.stringify(registered.body));
  const granted = await api('/api/permissions', 'POST', { interfaceCode: 'erp.return.search', subjectType: 'agent', subjectId: 'agent-reader', effect: 'allow', recordScope: 'department' });
  assert.equal(granted.status, 201);
  const newGoal = '查询中兴公司在 ERP 中的退货单';
  assert.equal(await app.integrations.isIntegrationTask(newGoal), true);
  const run = await api('/api/integration/runs', 'POST', { goal: newGoal });
  assert.equal(run.status, 201, JSON.stringify(run.body)); assert.equal(run.body.data.status, 'completed', JSON.stringify(run.body));
  assert.equal(run.body.data.result.metrics.returnCount, 3);
  assert.equal(run.body.data.result.metricCards[0].label, '退货（笔）');
  assert.ok(run.body.data.result.answer.includes('退货共 3 笔'), run.body.data.result.answer);
});
