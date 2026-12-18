import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-permission-rules-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'permissions.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; let token;
before(async () => {
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  const login = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username: 'admin' }) });
  token = (await login.json()).data.token;
});
after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, method = 'GET', body) {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}

test('permission creation is visible and repeated save updates the existing subject rule', async () => {
  const input = { interfaceCode: 'asset.create', subjectType: 'user', subjectId: 'user-finance', effect: 'allow', recordScope: 'department' };
  const created = await api('/api/permissions', 'POST', input);
  assert.equal(created.status, 201); assert.equal(created.body.data.updated, false);
  const updated = await api('/api/permissions', 'POST', { ...input, effect: 'deny', recordScope: 'own' });
  assert.equal(updated.status, 200); assert.equal(updated.body.data.updated, true); assert.equal(updated.body.data.id, created.body.data.id);
  assert.equal(updated.body.data.effect, 'deny'); assert.equal(updated.body.data.recordScope, 'own');
  const listed = await api('/api/permissions');
  const matches = listed.body.data.items.filter(rule => rule.interfaceCode === 'asset.create' && rule.subjectType === 'user' && rule.subjectId === 'user-finance');
  assert.equal(matches.length, 1); assert.equal(matches[0].effect, 'deny'); assert.equal(matches[0].recordScope, 'own');
});
