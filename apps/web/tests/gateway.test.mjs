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
  const bootstrap = await api('/api/bootstrap'); assert.equal(bootstrap.status, 200); assert.equal(bootstrap.body.data.agents.length, 4); assert.equal(bootstrap.body.data.interfaces.length, 10);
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
  const denied = await api('/api/permissions', 'GET', undefined, 'sales'); assert.equal(denied.status, 403); assert.equal(denied.body.error.code, 'ADMIN_REQUIRED');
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
  await new Promise(resolve => legacy.listen(9001, '127.0.0.1', resolve));
  try {
    const registered = await api('/api/interfaces', 'POST', { code: 'external.read', name: '老系统查询', resourceType: 'external', action: 'read', method: 'GET', path: '/records', risk: 'R0', fields: ['id', 'title', 'departmentId', 'createdBy'], connector: { type: 'http', baseUrl: 'http://127.0.0.1:9001' } });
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
