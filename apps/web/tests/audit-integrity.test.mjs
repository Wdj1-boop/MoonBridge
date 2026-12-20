import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-audit-integrity-'));
let app; let base; let token;
test.before(async () => {
  const loaded = loadConfig({ databaseFile: path.join(temp, 'audit.db'), objectDirectory: path.join(temp, 'objects') }); loaded.config.server.port = 0;
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  const login = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username: 'admin' }) });
  token = (await login.json()).data.token;
});
test.after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, method = 'GET', body) {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}

test('audit chain verifies valid events and detects direct database tampering', async () => {
  const created = await api('/api/records', 'POST', { resourceType: 'customer', title: '审计链客户', content: '完整性验证', departmentId: 'dept-root' });
  assert.equal(created.status, 201);
  const ready = await api('/api/ready'); assert.equal(ready.status, 200);
  const metrics = await api('/api/metrics'); assert.equal(metrics.status, 200); assert.ok(metrics.body.data.audit.valid); assert.ok(metrics.body.data.outbox);
  const valid = await api('/api/audit/verify'); assert.equal(valid.status, 200); assert.equal(valid.body.data.valid, true); assert.ok(valid.body.data.checked >= 1);
  const row = await app.store.get('SELECT * FROM audits WHERE entry_hash IS NOT NULL ORDER BY chain_sequence DESC LIMIT 1');
  await app.store.execute('UPDATE audits SET reason=? WHERE id=?', ['TAMPERED_REASON', row.id]);
  const invalid = await api('/api/audit/verify'); assert.equal(invalid.body.data.valid, false); assert.equal(invalid.body.data.error, 'ENTRY_HASH_MISMATCH');
  await app.store.execute('UPDATE audits SET reason=? WHERE id=?', [row.reason, row.id]);
  const restored = await api('/api/audit/verify'); assert.equal(restored.body.data.valid, true);
  await app.store.execute('DELETE FROM audits WHERE id=?', [row.id]);
  const deleted = await api('/api/audit/verify'); assert.equal(deleted.body.data.valid, false); assert.equal(deleted.body.data.error, 'CHAIN_LENGTH_MISMATCH');
});


test('top-level transactions serialize on a shared connection', async () => {
  let active = 0; let maximum = 0; const completions = [];
  await Promise.all(Array.from({ length: 6 }, (_, index) => app.store.transaction(async () => {
    active += 1; maximum = Math.max(maximum, active);
    await new Promise(resolve => setTimeout(resolve, 15));
    await app.store.get('SELECT 1 AS value'); completions.push(index); active -= 1;
  })));
  assert.equal(maximum, 1); assert.equal(completions.length, 6);
});
