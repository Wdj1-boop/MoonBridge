import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { createLegacyDemoServer } from '../../examples/legacy-server.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-setup-progress-'));
let app; let legacy; let base; let token;
test.before(async () => {
  legacy = createLegacyDemoServer(); await new Promise(resolve => legacy.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${legacy.address().port}`; const loaded = loadConfig({ databaseFile: path.join(temp, 'setup.db'), objectDirectory: path.join(temp, 'objects') });
  loaded.config.server.port = 0; loaded.config.legacy.allowedOrigins.push(origin); loaded.bootstrap = structuredClone(loaded.bootstrap);
  loaded.bootstrap.services.find(item => item.id === 'service-legacy').baseUrl = origin;
  for (const item of loaded.bootstrap.interfaces) if (item.integrationEnabled) item.connector.baseUrl = origin;
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  const login = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username: 'admin' }) }); token = (await login.json()).data.token;
});
test.after(async () => { if (app) await app.close(); if (legacy) await new Promise(resolve => legacy.close(resolve)); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, method = 'GET', body) {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}

test('setup progress locks dependencies and marks changed prerequisites stale', async () => {
  let progress = await api('/api/setup/progress'); assert.equal(progress.body.data.completed, 3); assert.equal(progress.body.data.currentStep, 'credentials'); assert.equal(progress.body.data.readiness.integration, false);
  assert.equal(progress.body.data.steps.find(step => step.id === 'verification').status, 'locked');
  let result = await api('/api/integration/services/service-legacy/credential', 'PUT', { username: 'admin', password: 'admin123' }); assert.equal(result.status, 200);
  result = await api('/api/integration/services/service-legacy/credential/test', 'POST', {}); assert.equal(result.status, 200);
  progress = await api('/api/setup/progress'); assert.equal(progress.body.data.completed, 4); assert.equal(progress.body.data.currentStep, 'verification'); assert.equal(progress.body.data.readiness.integration, true);
  result = await api('/api/integration/runs', 'POST', { goal: '查询中兴公司在 ERP 中的订单数量' }); assert.equal(result.status, 201);
  progress = await api('/api/setup/progress'); assert.equal(progress.body.data.completed, 5); assert.equal(progress.body.data.readiness.verification, true);
  await app.store.execute("UPDATE interfaces SET updated_at=? WHERE code='erp.order.search'", [new Date().toISOString()]);
  progress = await api('/api/setup/progress'); assert.equal(progress.body.data.steps.find(step => step.id === 'credentials').status, 'stale'); assert.equal(progress.body.data.readiness.integration, false);
  await api('/api/integration/services/service-legacy/credential/test', 'POST', {});
  progress = await api('/api/setup/progress'); assert.equal(progress.body.data.readiness.integration, true); assert.equal(progress.body.data.steps.find(step => step.id === 'verification').status, 'stale');
});
