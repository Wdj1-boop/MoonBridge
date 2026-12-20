import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { publicUser } from '../common/utils.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-write-operations-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'operations.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
loaded.config.orchestration.worker.enabled = false;
let app; let base; let sequence = 0; const tokens = {};

before(async () => {
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  for (const username of ['admin', 'sales', 'operator']) await login(username);
});
after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });

async function login(username) {
  const response = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username }) });
  assert.equal(response.status, 200); tokens[username] = (await response.json()).data.token;
}
async function api(pathname, method = 'GET', body, user = 'admin') {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${tokens[user]}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}
const binding = operation => ({ paramsHash: operation.paramsHash, baseVersion: operation.baseVersion });
async function customer() {
  const created = await api('/api/records', 'POST', { resourceType: 'customer', title: `预检客户 ${++sequence}`, content: '写操作预检测试', departmentId: 'dept-sales' });
  assert.equal(created.status, 201); return created.body.data.record;
}
async function dryRun(input, user = 'sales') {
  return api('/api/operations:dry-run', 'POST', input, user);
}

test('R2 delete requires bound approval, executes once and replays without another write', async () => {
  const record = await customer();
  const prepared = await dryRun({ interfaceCode: 'customer.delete', input: { id: record.id, expectedVersion: 1 } });
  assert.equal(prepared.status, 201);
  const operation = prepared.body.data;
  assert.equal(operation.state, 'APPROVAL_PENDING');
  assert.equal(operation.approvalsRequired, 1);
  assert.equal(operation.preview.after.status, 'deleted');
  assert.equal((await app.store.record(record.id)).deleted_at, null);

  const early = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(early.status, 409); assert.equal(early.body.error.code, 'APPROVAL_REQUIRED');
  const memberApproval = await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' }, 'operator');
  assert.equal(memberApproval.status, 403);
  const tampered = await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), paramsHash: 'tampered', decision: 'approve' });
  assert.equal(tampered.status, 409); assert.equal(tampered.body.error.code, 'APPROVAL_MISMATCH');
  const approved = await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve', comment: '核对客户与版本' });
  assert.equal(approved.status, 200); assert.equal(approved.body.data.state, 'APPROVED');

  const wrongCommit = await api(`/api/operations/${operation.id}:commit`, 'POST', { ...binding(operation), baseVersion: 99 }, 'sales');
  assert.equal(wrongCommit.status, 409); assert.equal(wrongCommit.body.error.code, 'APPROVAL_MISMATCH');
  const committed = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(committed.status, 200); assert.equal(committed.body.data.state, 'SUCCEEDED');
  assert.equal(committed.body.data.result.record.status, 'deleted');
  const replay = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(replay.status, 200); assert.equal(replay.body.data.idempotentReplay, true);
  assert.equal(replay.body.data.result.record.id, record.id);
  const stored = await app.store.record(record.id); assert.equal(stored.version, 2); assert.equal(stored.status, 'deleted');
});

test('Agent version changes invalidate a prepared create before any record is written', async () => {
  const prepared = await dryRun({ interfaceCode: 'customer.create', agentId: 'agent-writer', input: { title: 'Agent 版本绑定客户', content: '不应写入', departmentId: 'dept-sales' } });
  assert.equal(prepared.status, 201); const operation = prepared.body.data;
  assert.equal(operation.state, 'APPROVED'); assert.equal(operation.approvalsRequired, 0);
  const otherCommitter = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation));
  assert.equal(otherCommitter.status, 403); assert.equal(otherCommitter.body.error.code, 'OPERATION_COMMITTER_MISMATCH');
  const changed = await api('/api/agents/agent-writer', 'PATCH', { description: '版本变化验证' });
  assert.equal(changed.status, 200);
  const committed = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(committed.status, 409); assert.equal(committed.body.error.code, 'AGENT_VERSION_CHANGED');
  assert.equal(await app.store.record(operation.input.id), null);
});

test('record version conflicts fail the Commit and require a fresh Dry Run', async () => {
  const record = await customer();
  const prepared = await dryRun({ interfaceCode: 'customer.update', input: { id: record.id, title: '预检中的标题', expectedVersion: 1 } });
  assert.equal(prepared.status, 201); const operation = prepared.body.data;
  const concurrent = await api(`/api/records/${record.id}`, 'PATCH', { resourceType: 'customer', title: '并发修改后的标题', expectedVersion: 1 }, 'sales');
  assert.equal(concurrent.status, 200); assert.equal(concurrent.body.data.record.version, 2);
  const committed = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(committed.status, 409); assert.equal(committed.body.error.code, 'PRECONDITION_FAILED');
  const current = await api(`/api/operations/${operation.id}`, 'GET', undefined, 'sales');
  assert.equal(current.body.data.state, 'FAILED'); assert.equal(current.body.data.error, 'PRECONDITION_FAILED');
  assert.equal((await app.store.record(record.id)).title, '并发修改后的标题');
  const replay = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(replay.status, 409); assert.equal(replay.body.error.code, 'OPERATION_NOT_COMMITTABLE');
});

test('interface contract changes invalidate approval before Commit', async () => {
  const record = await customer();
  const prepared = await dryRun({ interfaceCode: 'customer.delete', input: { id: record.id, expectedVersion: 1 } });
  const operation = prepared.body.data;
  const approved = await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' });
  assert.equal(approved.status, 200);
  const edited = await api('/api/interfaces/customer.delete', 'PATCH', { name: '删除客户信息 · 合同已调整' });
  assert.equal(edited.status, 200);
  const committed = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(committed.status, 409); assert.equal(committed.body.error.code, 'CONTRACT_CHANGED');
  assert.equal((await app.store.record(record.id)).deleted_at, null);
});

test('R3 requires two distinct approvers and rejects initiator self-approval', async () => {
  const registered = await api('/api/interfaces', 'POST', {
    code: 'customer.purge', name: '高风险删除客户', resourceType: 'customer', action: 'delete', method: 'DELETE', path: '/internal/customers/:id',
    risk: 'R3', fields: [], requestSchema: {}, responseSchema: {}, connector: { type: 'internal' }, serviceId: 'service-core', moduleId: 'module-customer',
  });
  assert.equal(registered.status, 201);
  const granted = await api('/api/permissions', 'POST', { interfaceCode: 'customer.purge', subjectType: 'department', subjectId: 'dept-sales', effect: 'allow', recordScope: 'department' });
  assert.equal(granted.status, 201);
  const record = await customer();
  const prepared = await dryRun({ interfaceCode: 'customer.purge', input: { id: record.id, expectedVersion: 1 } });
  const operation = prepared.body.data;
  assert.equal(operation.approvalsRequired, 2);
  const self = await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' }, 'sales');
  assert.equal(self.status, 403); assert.equal(self.body.error.code, 'SELF_APPROVAL_DENIED');
  const first = await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' });
  assert.equal(first.body.data.state, 'APPROVAL_PENDING'); assert.equal(first.body.data.approvalCount, 1);

  const assigned = await api('/api/iam/users/user-sales-member/roles', 'POST', { roleId: 'role-system-admin', scopeType: 'tenant', scopeId: 'default' });
  assert.equal(assigned.status, 201); await login('operator');
  const second = await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' }, 'operator');
  assert.equal(second.status, 200); assert.equal(second.body.data.state, 'APPROVED'); assert.equal(second.body.data.approvalCount, 2);
  const committed = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(committed.status, 200); assert.equal(committed.body.data.state, 'SUCCEEDED');
  assert.equal((await app.store.record(record.id)).status, 'deleted');
});

test('production-style policy blocks direct R2 writes but allows an approved operation', async () => {
  app.config.operations.enforcePreparedWrites = true;
  try {
    const record = await customer();
    const direct = await api(`/api/records/${record.id}?resourceType=customer`, 'DELETE', undefined, 'sales');
    assert.equal(direct.status, 409); assert.equal(direct.body.error.code, 'APPROVAL_REQUIRED');
    assert.equal((await app.store.record(record.id)).deleted_at, null);

    const prepared = await dryRun({ interfaceCode: 'customer.delete', input: { id: record.id, expectedVersion: 1 } });
    assert.equal(prepared.status, 201); const operation = prepared.body.data;
    await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' });
    const committed = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
    assert.equal(committed.status, 200); assert.equal(committed.body.data.state, 'SUCCEEDED');
    assert.equal((await app.store.record(record.id)).status, 'deleted');
  } finally { app.config.operations.enforcePreparedWrites = false; }
});

test('concurrent Commit stays in progress and only a stale interruption becomes UNKNOWN', async () => {
  const prepared = await dryRun({ interfaceCode: 'customer.create', input: { title: '提交中断状态验证', content: '不能重复写入', departmentId: 'dept-sales' } });
  const operation = prepared.body.data;
  assert.equal(await app.store.transitionOperation(operation.id, 'APPROVED', { state: 'COMMITTING' }), true);
  const concurrent = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(concurrent.status, 202); assert.equal(concurrent.body.error.code, 'OPERATION_IN_PROGRESS');
  assert.equal((await app.store.operation(operation.id)).state, 'COMMITTING');

  const stale = new Date(Date.now() - (app.config.operations.commitUnknownAfterSeconds + 1) * 1000).toISOString();
  await app.store.execute('UPDATE operations SET updated_at=? WHERE id=?', [stale, operation.id]);
  const interrupted = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
  assert.equal(interrupted.status, 202); assert.equal(interrupted.body.error.code, 'OPERATION_UNKNOWN');
  assert.equal((await app.store.operation(operation.id)).state, 'UNKNOWN');
  assert.equal(await app.store.record(operation.input.id), null);
});

test('HTTP writes without a verifiable Dry Run contract fail before network execution', async () => {
  const registered = await api('/api/interfaces', 'POST', {
    code: 'erp.customer.delete', name: '外部删除客户', resourceType: 'customer', action: 'delete', method: 'DELETE', path: '/integration/customers/:id',
    risk: 'R2', fields: [], requestSchema: {}, responseSchema: {}, connector: { type: 'http', baseUrl: 'http://127.0.0.1:9001' }, serviceId: 'service-legacy', moduleId: 'module-legacy-customer',
  });
  assert.equal(registered.status, 201);
  await api('/api/permissions', 'POST', { interfaceCode: 'erp.customer.delete', subjectType: 'department', subjectId: 'dept-sales', effect: 'allow', recordScope: 'department' });
  const prepared = await dryRun({ interfaceCode: 'erp.customer.delete', input: { id: 'EXT-001', expectedVersion: 1 } });
  assert.equal(prepared.status, 400); assert.equal(prepared.body.error.code, 'DRY_RUN_UNSUPPORTED');
});

test('reconciliation attributes a completed create through last_operation_id', async () => {
  const prepared = await dryRun({ interfaceCode: 'customer.create', input: { title: '对账成功客户', content: '提交成功但响应丢失', departmentId: 'dept-sales' } });
  const operation = prepared.body.data; const sales = publicUser(await app.store.user('user-sales'));
  await app.store.transitionOperation(operation.id, 'APPROVED', { state: 'COMMITTING' });
  await app.gateway.execute({ user: sales, interfaceCode: operation.interfaceCode, input: operation.input, operationId: operation.id, idempotencyKey: `operation:${operation.id}` });
  await app.store.transitionOperation(operation.id, 'SUCCEEDED', { state: 'UNKNOWN', response_json: null, error: 'COMMIT_INTERRUPTED' });
  const reconciled = await api(`/api/operations/${operation.id}:reconcile`, 'POST', {}, 'sales');
  assert.equal(reconciled.status, 200); assert.equal(reconciled.body.data.state, 'SUCCEEDED');
  assert.equal(reconciled.body.data.reconciliation.outcome, 'SUCCEEDED');
  assert.equal(reconciled.body.data.result.record.id, operation.input.id);
  assert.equal((await app.store.record(operation.input.id)).last_operation_id, operation.id);
});

test('reconciliation distinguishes NOT_EXECUTED without creating a record', async () => {
  const prepared = await dryRun({ interfaceCode: 'customer.create', input: { title: '对账未执行客户', content: '提交前中断', departmentId: 'dept-sales' } });
  const operation = prepared.body.data;
  await app.store.transitionOperation(operation.id, 'APPROVED', { state: 'UNKNOWN', error: 'COMMIT_INTERRUPTED' });
  const reconciled = await api(`/api/operations/${operation.id}:reconcile`, 'POST', {}, 'sales');
  assert.equal(reconciled.status, 200); assert.equal(reconciled.body.data.state, 'NOT_EXECUTED');
  assert.equal(reconciled.body.data.result, null);
  assert.equal(await app.store.record(operation.input.id), null);
});

test('ambiguous reconciliation enters MANUAL_REQUIRED and appears in the workbench filter', async () => {
  const record = await customer();
  const prepared = await dryRun({ interfaceCode: 'customer.update', input: { id: record.id, title: '对账中的修改', expectedVersion: 1 } });
  const operation = prepared.body.data;
  await app.store.transitionOperation(operation.id, 'APPROVED', { state: 'UNKNOWN', error: 'COMMIT_INTERRUPTED' });
  const other = await api(`/api/records/${record.id}`, 'PATCH', { resourceType: 'customer', title: '其他操作产生的修改', expectedVersion: 1 }, 'sales');
  assert.equal(other.status, 200);
  const reconciled = await api(`/api/operations/${operation.id}:reconcile`, 'POST', {}, 'sales');
  assert.equal(reconciled.status, 200); assert.equal(reconciled.body.data.state, 'MANUAL_REQUIRED');
  assert.equal(reconciled.body.data.reconciliation.recordVersion, 2);
  const workbench = await api('/api/operations?status=manual_required', 'GET', undefined, 'sales');
  assert.equal(workbench.status, 200); assert.ok(workbench.body.data.items.some(item => item.id === operation.id));
});

test('registered HTTP Dry Run contract previews safely and Commit executes only once', async () => {
  let dryCalls = 0; let commitCalls = 0;
  const before = { id: 'EXT-DRY-1', title: '外部预检客户', departmentId: 'dept-sales', createdBy: 'user-sales', status: 'active', version: 1 };
  const server = http.createServer((request, response) => {
    const after = { ...before, status: 'deleted', version: 2 };
    response.writeHead(200, { 'content-type': 'application/json' });
    if (request.url === '/dry-delete') { dryCalls += 1; response.end(JSON.stringify({ before, after, baseVersion: 1 })); return; }
    if (request.url === '/delete') { commitCalls += 1; response.end(JSON.stringify(after)); return; }
    response.writeHead(404); response.end();
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${server.address().port}`; app.config.legacy.allowedOrigins.push(origin);
  try {
    const registered = await api('/api/interfaces', 'POST', {
      code: 'erp.customer.drydelete', name: '外部合同化删除', resourceType: 'customer', action: 'delete', method: 'POST', path: '/delete', risk: 'R2', fields: [],
      requestSchema: {}, responseSchema: {}, connector: { type: 'http', baseUrl: origin, dryRun: { method: 'POST', path: '/dry-delete' } }, serviceId: 'service-legacy', moduleId: 'module-legacy-customer',
    });
    assert.equal(registered.status, 201, JSON.stringify(registered.body));
    await api('/api/permissions', 'POST', { interfaceCode: 'erp.customer.drydelete', subjectType: 'department', subjectId: 'dept-sales', effect: 'allow', recordScope: 'department' });
    const prepared = await dryRun({ interfaceCode: 'erp.customer.drydelete', input: { id: before.id, expectedVersion: 1 } });
    assert.equal(prepared.status, 201, JSON.stringify(prepared.body)); const operation = prepared.body.data;
    assert.equal(dryCalls, 1); assert.equal(commitCalls, 0); assert.equal(operation.preview.after.status, 'deleted');
    await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' });
    const committed = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
    assert.equal(committed.status, 200, JSON.stringify(committed.body)); assert.equal(commitCalls, 1);
    await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales');
    assert.equal(commitCalls, 1);
  } finally { await new Promise(resolve => server.close(resolve)); }
});


test('create compensation deletes only the created record and is idempotent', async () => {
  const prepared = await dryRun({ interfaceCode: 'customer.create', input: { title: '新增补偿客户', content: '补偿删除', departmentId: 'dept-sales' } });
  const original = prepared.body.data;
  const committed = await api(`/api/operations/${original.id}:commit`, 'POST', binding(original), 'sales'); assert.equal(committed.status, 200);
  const compensation = await api(`/api/operations/${original.id}:compensate`, 'POST', {}, 'sales');
  assert.equal(compensation.status, 201, JSON.stringify(compensation.body)); assert.equal(compensation.body.data.interfaceCode, 'customer.delete');
  assert.equal(compensation.body.data.compensationOf, original.id);
  const repeated = await api(`/api/operations/${original.id}:compensate`, 'POST', {}, 'sales'); assert.equal(repeated.body.data.id, compensation.body.data.id);
  const operation = compensation.body.data;
  await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' });
  const restored = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales'); assert.equal(restored.status, 200);
  assert.equal((await app.store.record(original.input.id)).status, 'deleted');
});

test('update compensation restores the previewed before values', async () => {
  const record = await customer(); const originalTitle = record.title;
  const prepared = await dryRun({ interfaceCode: 'customer.update', input: { id: record.id, title: '需要补偿的修改', expectedVersion: 1 } });
  const original = prepared.body.data; await api(`/api/operations/${original.id}:commit`, 'POST', binding(original), 'sales');
  const compensation = await api(`/api/operations/${original.id}:compensate`, 'POST', {}, 'sales');
  assert.equal(compensation.status, 201, JSON.stringify(compensation.body)); assert.equal(compensation.body.data.input.title, originalTitle);
  const operation = compensation.body.data; assert.equal(operation.state, 'APPROVED');
  const restored = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales'); assert.equal(restored.status, 200);
  assert.equal((await app.store.record(record.id)).title, originalTitle);
});

test('delete compensation restores a soft-deleted record through a new approval', async () => {
  const record = await customer();
  const prepared = await dryRun({ interfaceCode: 'customer.delete', input: { id: record.id, expectedVersion: 1 } }); const original = prepared.body.data;
  await api(`/api/operations/${original.id}/approvals`, 'POST', { ...binding(original), decision: 'approve' });
  await api(`/api/operations/${original.id}:commit`, 'POST', binding(original), 'sales');
  const compensation = await api(`/api/operations/${original.id}:compensate`, 'POST', {}, 'sales');
  assert.equal(compensation.status, 201, JSON.stringify(compensation.body)); assert.equal(compensation.body.data.interfaceCode, 'customer.restore');
  const operation = compensation.body.data;
  await api(`/api/operations/${operation.id}/approvals`, 'POST', { ...binding(operation), decision: 'approve' });
  const restored = await api(`/api/operations/${operation.id}:commit`, 'POST', binding(operation), 'sales'); assert.equal(restored.status, 200, JSON.stringify(restored.body));
  const current = await app.store.record(record.id); assert.equal(current.status, 'active'); assert.equal(current.deleted_at, null); assert.equal(current.version, 3);
});

test('compensation refuses to overwrite a later operation by another actor', async () => {
  const record = await customer();
  const prepared = await dryRun({ interfaceCode: 'customer.update', input: { id: record.id, title: '补偿前版本', expectedVersion: 1 } }); const original = prepared.body.data;
  await api(`/api/operations/${original.id}:commit`, 'POST', binding(original), 'sales');
  const later = await api(`/api/records/${record.id}`, 'PATCH', { resourceType: 'customer', title: '后续操作版本', expectedVersion: 2 }, 'sales'); assert.equal(later.status, 200);
  const compensation = await api(`/api/operations/${original.id}:compensate`, 'POST', {}, 'sales');
  assert.equal(compensation.status, 409); assert.equal(compensation.body.error.code, 'COMPENSATION_CONFLICT');
  assert.equal((await app.store.record(record.id)).title, '后续操作版本');
});
