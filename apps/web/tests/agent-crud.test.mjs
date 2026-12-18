import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-agent-crud-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'agent-crud.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; const tokens = {};
before(async () => {
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  for (const username of ['admin', 'sales']) {
    const response = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username }) });
    tokens[username] = (await response.json()).data.token;
  }
});
after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, method = 'GET', body, user = 'admin') {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${tokens[user]}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}
async function waitRun(runId) {
  for (let index = 0; index < 100; index++) { const result = await api(`/api/agent-runs/${runId}`); if (!['queued', 'running', 'cancelling'].includes(result.body.data.status)) return result.body.data; await new Promise(resolve => setTimeout(resolve, 30)); }
  assert.fail('run timeout');
}

test('Agent editing, disabled state and auditable soft deletion form a complete lifecycle', async () => {
  const created = await api('/api/agents', 'POST', { id: 'agent-crud-demo', name: '生命周期验收 Agent', role: 'reader', description: '初始职责', departmentId: 'dept-sales', config: { execution: { provider: 'deterministic', providerId: 'deterministic', model: 'deterministic-dag', temperature: 0 } } });
  assert.equal(created.status, 201); assert.equal(created.body.data.version, 1);
  const granted = await api('/api/permissions', 'POST', { interfaceCode: 'customer.read', subjectType: 'agent', subjectId: 'agent-crud-demo', effect: 'allow', recordScope: 'department' });
  assert.equal(granted.status, 201);

  const memberUpdate = await api('/api/agents/agent-crud-demo', 'PATCH', { name: '越权修改' }, 'sales');
  assert.equal(memberUpdate.status, 403);
  const updated = await api('/api/agents/agent-crud-demo', 'PATCH', { name: '生命周期验收 Agent · 已编辑', description: '编辑后的职责', status: 'disabled' });
  assert.equal(updated.status, 200); assert.equal(updated.body.data.version, 2); assert.equal(updated.body.data.status, 'disabled'); assert.equal(updated.body.data.config.execution.model, 'deterministic-dag');
  const disabledRun = await api('/api/agent-runs', 'POST', { template: 'single', agentId: 'agent-crud-demo', input: { interfaceCode: 'customer.read', input: {} } });
  assert.equal(disabledRun.status, 409); assert.equal(disabledRun.body.error.code, 'AGENT_DISABLED');

  const enabled = await api('/api/agents/agent-crud-demo', 'PATCH', { status: 'active' });
  assert.equal(enabled.status, 200); assert.equal(enabled.body.data.version, 3);
  const started = await api('/api/agent-runs', 'POST', { template: 'single', agentId: 'agent-crud-demo', input: { interfaceCode: 'customer.read', input: {} } });
  assert.equal(started.status, 202); const run = await waitRun(started.body.data.id); assert.equal(run.status, 'completed');

  const memberDelete = await api('/api/agents/agent-crud-demo', 'DELETE', undefined, 'sales');
  assert.equal(memberDelete.status, 403);
  const removed = await api('/api/agents/agent-crud-demo', 'DELETE');
  assert.equal(removed.status, 200); assert.equal(removed.body.data.mode, 'soft');
  const agents = await api('/api/agents'); assert.ok(!agents.body.data.items.some(agent => agent.id === 'agent-crud-demo'));
  const permissions = await api('/api/permissions'); assert.ok(!permissions.body.data.items.some(permission => permission.subjectId === 'agent-crud-demo'));
  const historical = await api(`/api/agent-runs/${run.id}`); assert.equal(historical.status, 200); assert.equal(historical.body.data.agentId, 'agent-crud-demo');
  const deletedRun = await api('/api/agent-runs', 'POST', { template: 'single', agentId: 'agent-crud-demo', input: { interfaceCode: 'customer.read', input: {} } });
  assert.equal(deletedRun.status, 404); assert.equal(deletedRun.body.error.code, 'AGENT_NOT_FOUND');
  const restore = await api('/api/agents/agent-crud-demo', 'PATCH', { status: 'active' });
  assert.equal(restore.status, 404);
  const overview = await api('/api/overview'); assert.equal(overview.body.data.stats.agents, 4);
});
