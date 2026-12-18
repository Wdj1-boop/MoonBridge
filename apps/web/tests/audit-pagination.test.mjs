import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-audit-page-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'audit.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; const tokens = {};
before(async () => {
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  for (const username of ['admin', 'sales']) {
    const login = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username }) });
    tokens[username] = (await login.json()).data.token;
  }
  for (let index = 0; index < 35; index++) {
    await app.store.insert('audits', { id: `au-page-${index}`, tenant_id: 'default', request_id: `req-page-${index}`, actor_type: 'user', actor_id: 'user-admin', agent_id: null, run_id: `run-page-${index}`, step_id: null, interface_code: index % 5 === 0 ? 'asset.create' : 'customer.read', action: 'read', resource_id: null, decision: index % 7 === 0 ? 'DENY' : 'ALLOW', reason: 'PAGINATION_TEST', details_json: '{}', created_at: new Date(Date.UTC(2026, 0, 1, 0, 0, index)).toISOString() });
  }
  for (let index = 0; index < 3; index++) {
    await app.store.insert('audits', { id: `au-sales-${index}`, tenant_id: 'default', request_id: `req-sales-${index}`, actor_type: 'user', actor_id: 'user-sales', agent_id: null, run_id: null, step_id: null, interface_code: 'customer.read', action: 'read', resource_id: null, decision: 'ALLOW', reason: 'PRIVATE_TEST', details_json: '{}', created_at: new Date(Date.UTC(2025, 11, 31, 0, 0, index)).toISOString() });
  }
});
after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(query = '', user = 'admin') {
  const response = await fetch(`${base}/api/audit${query ? `?${query}` : ''}`, { headers: { authorization: `Bearer ${tokens[user]}` } });
  return { status: response.status, body: await response.json() };
}

test('audit API paginates before returning rows and keeps page metadata accurate', async () => {
  const first = await api('page=1&pageSize=10');
  assert.equal(first.status, 200); assert.equal(first.body.data.total, 38); assert.equal(first.body.data.pageCount, 4); assert.equal(first.body.data.items.length, 10); assert.equal(first.body.data.items[0].request_id, 'req-page-34');
  const second = await api('page=2&pageSize=10');
  assert.equal(second.body.data.items.length, 10);
  assert.ok(!second.body.data.items.some(row => first.body.data.items.some(firstRow => firstRow.id === row.id)));
  const last = await api('page=4&pageSize=10'); assert.equal(last.body.data.items.length, 8);
  const beyond = await api('page=99&pageSize=10'); assert.equal(beyond.body.data.page, 4); assert.equal(beyond.body.data.items.length, 8);
});

test('audit interface filter fuzzy matches registered Chinese name and interface code', async () => {
  const chinese = await api('interfaceQuery=%E6%96%B0%E5%A2%9E%E8%B5%84%E4%BA%A7&pageSize=100');
  assert.equal(chinese.body.data.total, 7); assert.ok(chinese.body.data.items.every(row => row.interface_code === 'asset.create'));
  const code = await api('interfaceQuery=asset.cre&pageSize=100'); assert.equal(code.body.data.total, 7);
  const combined = await api('interfaceQuery=%E6%96%B0%E5%A2%9E%E8%B5%84%E4%BA%A7&decision=DENY&pageSize=100'); assert.equal(combined.body.data.total, 1);
  const request = await api('query=req-page-34'); assert.equal(request.body.data.total, 1);
  const run = await api('runId=run-page-34'); assert.equal(run.body.data.total, 1);
  const future = await api('from=2026-01-02'); assert.equal(future.body.data.total, 0);
});

test('non-admin audit pagination and totals are restricted to the current actor in SQL', async () => {
  const result = await api('page=1&pageSize=10', 'sales');
  assert.equal(result.body.data.total, 3); assert.equal(result.body.data.items.length, 3); assert.ok(result.body.data.items.every(row => row.actor_id === 'user-sales'));
});
