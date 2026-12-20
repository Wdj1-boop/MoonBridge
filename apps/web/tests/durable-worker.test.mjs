import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { publicUser } from '../common/utils.mjs';
import { TaskOrchestrator } from '../domain/agents/agent-registry.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-durable-worker-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'worker.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
loaded.config.orchestration.worker.enabled = false;
let app; let user; let sequence = 0;

before(async () => {
  app = await createApplication({ loaded, silent: true });
  user = publicUser(await app.store.user('user-admin'));
});
after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });

async function createQueuedRun(interfaceCode = 'customer.read') {
  const runId = `run-durable-${++sequence}`;
  await app.store.createRun({
    id: runId, tenantId: user.tenantId, agentId: 'agent-reader', userId: user.id, template: 'single', input: {},
    plan: [{ id: 'invoke', name: '持久化查询', agentId: 'agent-reader', interfaceCode, input: {}, dependsOn: [] }],
  });
  return runId;
}

test('two Workers atomically claim a queued run exactly once', async () => {
  const runId = await createQueuedRun();
  const competitor = new TaskOrchestrator(app.store, app.gateway, app.middleware, app.registry, app.orchestrator.models, {
    enabled: false, workerId: 'worker-competitor', leaseMs: 5000, heartbeatMs: 1000, pollMs: 1000, recoveryBatchSize: 10,
  });
  const results = await Promise.all([app.orchestrator.execute(runId), competitor.execute(runId)]);
  assert.equal(results.filter(Boolean).length, 1);
  const run = await app.store.run(runId);
  assert.equal(run.status, 'completed');
  assert.equal(run.attempt, 1);
  assert.equal(run.fencing_token, 1);
  assert.equal(run.worker_id, null);
  assert.ok(run.evidence_key);
});

test('recovery dispatches a persisted queued run and preserves its result', async () => {
  const runId = await createQueuedRun();
  await app.orchestrator.recover();
  await app.orchestrator.drain();
  const run = await app.store.run(runId);
  assert.equal(run.status, 'completed');
  assert.equal(run.attempt, 1);
  assert.ok(JSON.parse(run.shared_state_json).steps.invoke.output.items.length >= 1);
});

test('an expired running lease becomes UNKNOWN and is never automatically replayed', async () => {
  const runId = await createQueuedRun('customer.create');
  const expiredAt = new Date(Date.now() - 1000).toISOString();
  const claimed = await app.store.claimQueuedRun(runId, 'worker-dead', expiredAt);
  assert.equal(claimed.status, 'running');
  await app.orchestrator.recover();
  const run = await app.store.run(runId);
  assert.equal(run.status, 'unknown');
  assert.equal(run.fencing_token, 2);
  assert.equal(run.worker_id, null);
  assert.equal(run.current_step, null);
  assert.match(run.error, /对账/);
  assert.deepEqual(JSON.parse(run.shared_state_json).steps, {});
  assert.equal(await app.orchestrator.execute(runId), false);
});

test('stale fencing tokens cannot update state or renew a recovered lease', async () => {
  const runId = await createQueuedRun();
  const expiredAt = new Date(Date.now() - 1000).toISOString();
  const claimed = await app.store.claimQueuedRun(runId, 'worker-stale', expiredAt);
  const stale = { workerId: 'worker-stale', token: Number(claimed.fencing_token) };
  assert.equal(await app.store.expireRun(runId, stale.token, new Date().toISOString()), true);
  assert.equal(await app.store.updateRun(runId, { status: 'failed', error: 'stale write' }, stale), false);
  assert.equal(await app.store.renewRunLease(runId, stale.workerId, stale.token, new Date(Date.now() + 5000).toISOString()), false);
  const run = await app.store.run(runId);
  assert.equal(run.status, 'unknown');
  assert.doesNotMatch(run.error, /stale write/);
});

test('cancelling a queued run is durable and recovery does not execute it', async () => {
  const started = await app.orchestrator.start(user, { template: 'single', agentId: 'agent-reader', input: { interfaceCode: 'customer.read', input: {} } });
  assert.equal(started.status, 'queued');
  const cancelled = await app.orchestrator.cancel(user, started.id);
  assert.equal(cancelled.status, 'cancelled');
  await app.orchestrator.recover();
  await app.orchestrator.drain();
  const run = await app.store.run(started.id);
  assert.equal(run.status, 'cancelled');
  assert.equal(run.attempt, 0);
  assert.deepEqual(JSON.parse(run.shared_state_json).steps, {});
});

test('an expired read-only run resumes without repeating completed steps', async () => {
  const runId = await createQueuedRun();
  const expiredAt = new Date(Date.now() - 1000).toISOString();
  await app.store.claimQueuedRun(runId, 'worker-readonly-dead', expiredAt);
  await app.store.updateRun(runId, { sharedState: {
    input: {}, steps: { invoke: { status: 'succeeded', name: '已持久化步骤', agentId: 'agent-reader', output: { items: [{ id: 'PRESERVED-RESULT' }] } } },
  } });
  await app.orchestrator.recover(); await app.orchestrator.drain();
  const run = await app.store.run(runId); const state = JSON.parse(run.shared_state_json);
  assert.equal(run.status, 'completed');
  assert.equal(run.attempt, 2);
  assert.equal(run.fencing_token, 3);
  assert.equal(state.steps.invoke.output.items[0].id, 'PRESERVED-RESULT');
});

test('outbox retries publication with a stable event ID and persists terminal delivery state', async () => {
  const eventId = await app.store.enqueueOutbox('default', 'test.outbox.delivery', { value: 'payload-1' });
  const originalPublish = app.middleware.queue.publish; const attempts = []; let fail = true;
  app.middleware.queue.publish = async (type, payload) => {
    if (payload.eventId === eventId) attempts.push({ type, payload });
    if (fail) throw new Error('temporary queue outage');
  };
  try {
    await app.orchestrator.publishOutbox();
    let event = (await app.store.outboxEvents()).find(item => item.id === eventId);
    assert.equal(event.status, 'pending'); assert.equal(event.attempts, 1); assert.match(event.last_error, /temporary queue outage/);
    fail = false;
    await app.store.execute('UPDATE outbox_events SET available_at=? WHERE id=?', [new Date(Date.now() - 1000).toISOString(), eventId]);
    await app.orchestrator.publishOutbox();
    event = (await app.store.outboxEvents()).find(item => item.id === eventId);
    assert.equal(event.status, 'published'); assert.equal(event.attempts, 2); assert.ok(event.published_at);
    assert.equal(attempts.length, 2);
    assert.equal(attempts[0].payload.eventId, eventId); assert.equal(attempts[1].payload.eventId, eventId);
    assert.equal(attempts[1].payload.outboxAttempt, 2);
  } finally { app.middleware.queue.publish = originalPublish; }
});
