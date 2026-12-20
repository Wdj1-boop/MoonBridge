import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { publicUser } from '../common/utils.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-industrial-iam-'));
let app; let base; const tokens = {}; const ids = {};
before(async () => {
  const loaded = loadConfig({ databaseFile: path.join(temp, 'iam.db'), objectDirectory: path.join(temp, 'objects') }); loaded.config.server.port = 0; loaded.config.orchestration.worker.enabled = false;
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  for (const username of ['admin', 'sales', 'operator', 'finance']) await login(username);
});
after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });
async function login(username) {
  const response = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username }) });
  tokens[username] = (await response.json()).data.token;
}
async function api(pathname, method = 'GET', body, username = 'admin') {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${tokens[username]}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}
async function createRole(code, permissions) {
  const result = await api('/api/iam/roles', 'POST', { code, name: code, description: `${code} test role`, level: 40, permissions });
  assert.equal(result.status, 201, JSON.stringify(result.body)); return result.body.data;
}
async function orgRecord(title, status = 'active') {
  const result = await api('/api/records', 'POST', { resourceType: 'customer', title, content: '组织权限测试', departmentId: ids.department, status });
  assert.equal(result.status, 201, JSON.stringify(result.body)); return result.body.data.record;
}

test('arbitrary organization levels, positions and cross-department membership work together', async () => {
  let result = await api('/api/iam/orgs', 'POST', { id: 'org-company', name: '集团公司', orgType: 'company', parentId: 'dept-root' }); assert.equal(result.status, 201, JSON.stringify(result.body));
  result = await api('/api/iam/orgs', 'POST', { id: 'org-department', name: '一级部门', orgType: 'department', parentId: 'org-company' }); assert.equal(result.status, 201); ids.department = 'org-department';
  result = await api('/api/iam/orgs', 'POST', { id: 'org-team', name: '下级团队', orgType: 'team', parentId: 'org-company' }); assert.equal(result.status, 201); ids.team = 'org-team';
  const delegationDenied = await api('/api/iam/batch-grants', 'POST', { userIds: ['user-sales-member'], roleId: 'role-auditor', scopeType: 'department', scopeId: ids.department }, 'sales');
  assert.equal(delegationDenied.status, 403, JSON.stringify(delegationDenied.body));
  const elevated = await api('/api/iam/users/user-sales/roles', 'POST', { roleId: 'role-system-admin', scopeType: 'tenant', scopeId: 'default' });
  assert.equal(elevated.status, 201, JSON.stringify(elevated.body)); await login('sales');
  const role = await createRole('org_reader', [{ code: 'business.record.read', effect: 'allow', constraints: {} }]); ids.readerRole = role.id;
  result = await api('/api/iam/positions', 'POST', { id: 'pos-reader', code: 'reader', name: '跨部门查询岗', departmentId: ids.department }); assert.equal(result.status, 201, JSON.stringify(result.body));
  result = await api('/api/iam/position-roles', 'POST', { positionId: 'pos-reader', roleId: role.id }); assert.equal(result.status, 201, JSON.stringify(result.body));
  result = await api('/api/iam/role-interface-grants', 'POST', { roleId: role.id, interfaceCode: 'customer.read', effect: 'allow', recordScope: 'department' }); assert.equal(result.status, 201, JSON.stringify(result.body));
  result = await api('/api/iam/org-assignments', 'POST', { userId: 'user-sales-member', departmentId: ids.department, positionId: 'pos-reader', isPrimary: false }); assert.equal(result.status, 201, JSON.stringify(result.body)); ids.orgAssignment = result.body.data.id;
  await login('operator');
  const record = await orgRecord('跨部门可读客户');
  const records = await api('/api/records?resourceType=customer', 'GET', undefined, 'operator'); assert.equal(records.status, 200, JSON.stringify(records.body));
  assert.ok(records.body.data.items.some(item => item.id === record.id)); assert.ok(records.body.data.items.some(item => item.id === 'CUS-001'));
  const effective = await api('/api/iam/effective/user-sales-member', 'GET', undefined, 'operator'); assert.equal(effective.status, 200, JSON.stringify(effective.body));
  assert.ok(effective.body.data.assignments.some(item => item.source === 'position' && item.role_id === role.id));
  const moved = await api(`/api/iam/orgs/${ids.department}/move`, 'POST', { parentId: ids.team, expectedVersion: 1 }); assert.equal(moved.status, 200, JSON.stringify(moved.body));
  assert.equal(moved.body.data.parent_id, ids.team); assert.equal(moved.body.data.depth, 3);
  const cycle = await api(`/api/iam/orgs/${ids.team}/move`, 'POST', { parentId: ids.department, expectedVersion: 1 }); assert.equal(cycle.status, 409); assert.equal(cycle.body.error.code, 'ORG_CYCLE_DETECTED');
  const stale = await api(`/api/iam/orgs/${ids.department}/move`, 'POST', { parentId: 'org-company', expectedVersion: 1 }); assert.equal(stale.status, 409); assert.equal(stale.body.error.code, 'ORG_VERSION_CONFLICT');
});

test('custom department and record rules filter data without affecting existing department access', async () => {
  const role = await createRole('custom_reader', [{ code: 'business.record.read', effect: 'allow', constraints: {} }]);
  const granted = await api('/api/iam/role-interface-grants', 'POST', { roleId: role.id, interfaceCode: 'customer.read', effect: 'allow', recordScope: 'custom',
    customScope: { departmentIds: [ids.department], includeDescendants: true, statuses: ['active'], conditions: [{ field: 'resourceType', operator: 'eq', value: 'customer' }] } });
  assert.equal(granted.status, 201, JSON.stringify(granted.body));
  const assigned = await api('/api/iam/batch-grants', 'POST', { userIds: ['user-finance'], roleId: role.id, scopeType: 'department', scopeId: ids.department }); assert.equal(assigned.status, 201, JSON.stringify(assigned.body));
  await login('finance'); const active = await orgRecord('自定义规则可见客户'); const inactive = await orgRecord('自定义规则隐藏客户', 'archived');
  const records = await api('/api/records?resourceType=customer', 'GET', undefined, 'finance'); assert.equal(records.status, 200, JSON.stringify(records.body));
  assert.ok(records.body.data.items.some(item => item.id === active.id)); assert.ok(!records.body.data.items.some(item => item.id === inactive.id));
});

test('sensitive grants require separated approval and temporary interface access expires', async () => {
  const role = await createRole('temporary_delete', [{ code: 'business.record.delete', effect: 'allow', constraints: {} }]);
  const interfaceRequest = await api('/api/iam/role-interface-grants', 'POST', { roleId: role.id, interfaceCode: 'customer.delete', effect: 'allow', recordScope: 'department' }, 'sales');
  assert.equal(interfaceRequest.status, 201); assert.equal(interfaceRequest.body.data.status, 'PENDING');
  const selfRequest = await api('/api/iam/batch-grants', 'POST', { userIds: ['user-finance'], roleId: role.id, scopeType: 'department', scopeId: 'dept-finance' });
  assert.equal(selfRequest.body.data.status, 'PENDING');
  const selfApproval = await api(`/api/iam/change-requests/${selfRequest.body.data.id}/approve`, 'POST', { decision: 'approve' });
  assert.equal(selfApproval.status, 403); assert.equal(selfApproval.body.error.code, 'SELF_APPROVAL_DENIED');
  const approvedInterface = await api(`/api/iam/change-requests/${interfaceRequest.body.data.id}/approve`, 'POST', { decision: 'approve' }); assert.equal(approvedInterface.status, 200, JSON.stringify(approvedInterface.body));
  const expiresAt = new Date(Date.now() + 700).toISOString();
  const request = await api('/api/iam/batch-grants', 'POST', { userIds: ['user-sales-member'], roleId: role.id, scopeType: 'department', scopeId: ids.department, expiresAt }, 'sales');
  assert.equal(request.status, 201, JSON.stringify(request.body)); assert.equal(request.body.data.status, 'PENDING');
  const approved = await api(`/api/iam/change-requests/${request.body.data.id}/approve`, 'POST', { decision: 'approve' }); assert.equal(approved.status, 200, JSON.stringify(approved.body));
  await login('operator'); const first = await orgRecord('临时权限可删除客户'); const second = await orgRecord('到期后禁止删除客户');
  const granted = await api(`/api/records/${first.id}?resourceType=customer`, 'DELETE', undefined, 'operator'); assert.equal(granted.status, 200, JSON.stringify(granted.body));
  await new Promise(resolve => setTimeout(resolve, 800));
  const expired = await api(`/api/records/${second.id}?resourceType=customer`, 'DELETE', undefined, 'operator'); assert.equal(expired.status, 403, JSON.stringify(expired.body)); assert.equal(expired.body.error.code, 'ROW_SCOPE_DENIED');
});

test('explicit deny wins across roles and revocation restores access while SoD remains enforced', async () => {
  const role = await createRole('deny_reader', [{ code: 'business.record.read', effect: 'deny', constraints: {} }]);
  const granted = await api('/api/iam/role-interface-grants', 'POST', { roleId: role.id, interfaceCode: 'customer.read', effect: 'deny', recordScope: 'department' }); assert.equal(granted.status, 201, JSON.stringify(granted.body));
  const assigned = await api('/api/iam/batch-grants', 'POST', { userIds: ['user-sales-member'], roleId: role.id, scopeType: 'department', scopeId: ids.department }); assert.equal(assigned.status, 201, JSON.stringify(assigned.body));
  await login('operator'); const denied = await api('/api/records?resourceType=customer', 'GET', undefined, 'operator'); assert.equal(denied.status, 403); assert.equal(denied.body.error.code, 'USER_PERMISSION_DENIED');
  const effective = await api('/api/iam/effective/user-sales-member', 'GET', undefined, 'operator'); const assignment = effective.body.data.assignments.find(item => item.role_id === role.id);
  const revoked = await api(`/api/iam/assignments/${assignment.id}`, 'DELETE'); assert.equal(revoked.status, 200, JSON.stringify(revoked.body));
  await login('operator'); assert.equal((await api('/api/records?resourceType=customer', 'GET', undefined, 'operator')).status, 200);
  const sod = await api('/api/iam/sod-rules', 'POST', { code: 'read-delete-exclusive', name: '查询与删除职责互斥', leftPermissionCode: 'business.record.read', rightPermissionCode: 'business.record.delete' }); assert.equal(sod.status, 201, JSON.stringify(sod.body));
  const conflict = await api('/api/iam/batch-grants', 'POST', { userIds: ['user-sales-member'], roleId: (await app.store.get("SELECT id FROM roles WHERE code='temporary_delete'")).id, scopeType: 'department', scopeId: ids.department }, 'sales');
  assert.equal(conflict.status, 409, JSON.stringify(conflict.body)); assert.equal(conflict.body.error.code, 'SOD_CONFLICT');
});

test('concurrent organization updates are fenced and management APIs reject unauthorized users', async () => {
  const created = await api('/api/iam/orgs', 'POST', { id: 'org-concurrent', name: '并发组织', orgType: 'team', parentId: 'dept-root' }); assert.equal(created.status, 201);
  const admin = publicUser(await app.store.user('user-admin'));
  const results = await Promise.allSettled([
    app.industrial.moveOrg(admin, 'org-concurrent', { parentId: 'org-company', expectedVersion: 1 }),
    app.industrial.moveOrg(admin, 'org-concurrent', { parentId: 'org-company', expectedVersion: 1 }),
  ]);
  assert.equal(results.filter(item => item.status === 'fulfilled').length, 1); assert.equal(results.filter(item => item.status === 'rejected').length, 1);
  assert.equal(results.find(item => item.status === 'rejected').reason.code, 'ORG_VERSION_CONFLICT');
  await login('operator');
  const createDenied = await api('/api/iam/orgs', 'POST', { name: '越权组织', orgType: 'team', parentId: 'dept-root' }, 'operator'); assert.equal(createDenied.status, 403);
  const grantDenied = await api('/api/iam/batch-grants', 'POST', { userIds: ['user-sales-member'], roleId: ids.readerRole, scopeType: 'department', scopeId: ids.department }, 'operator'); assert.equal(grantDenied.status, 403);
  const foreignEffective = await api('/api/iam/effective/user-finance', 'GET', undefined, 'operator'); assert.equal(foreignEffective.status, 403);
});


test('versioned caches avoid duplicate role queries and invalidate correctly', async () => {
  app.industrial.invalidate();
  const original = app.store.all; let grantQueries = 0; let bindingQueries = 0;
  app.store.all = async function (sql, params) {
    if (sql.includes('FROM role_interface_grants')) grantQueries += 1;
    if (sql.includes('FROM position_roles')) bindingQueries += 1;
    return original.call(this, sql, params);
  };
  try {
    await app.industrial.roleAssignments('user-sales-member'); await app.industrial.roleAssignments('user-sales-member');
    assert.equal(bindingQueries, 1);
    await app.industrial.interfaceRules('user-sales-member', 'customer.read'); await app.industrial.interfaceRules('user-sales-member', 'customer.read');
    assert.equal(grantQueries, 1);
    app.industrial.invalidate(); await app.industrial.interfaceRules('user-sales-member', 'customer.read');
    assert.equal(grantQueries, 2);
  } finally { app.store.all = original; }
});


test('legacy sensitive grant APIs cannot bypass approval in production mode', async () => {
  app.config.environment = 'production';
  try {
    const roleId = (await app.store.get("SELECT id FROM roles WHERE code='temporary_delete'")).id;
    const legacyRole = await api('/api/iam/users/user-finance/roles', 'POST', { roleId, scopeType: 'department', scopeId: 'dept-finance' });
    assert.equal(legacyRole.status, 409); assert.equal(legacyRole.body.error.code, 'IAM_APPROVAL_REQUIRED');
    const legacyInterface = await api('/api/permissions', 'POST', { interfaceCode: 'customer.delete', subjectType: 'user', subjectId: 'user-finance', effect: 'allow', recordScope: 'department' });
    assert.equal(legacyInterface.status, 409); assert.equal(legacyInterface.body.error.code, 'IAM_APPROVAL_REQUIRED');
  } finally { app.config.environment = 'development'; }
});


test('inline organization editing updates metadata and rejects stale versions', async () => {
  const current = await app.store.department('org-concurrent');
  const updated = await api('/api/iam/orgs/org-concurrent', 'PATCH', { name: '并发组织·内联编辑', orgType: 'team', parentId: 'org-company', expectedVersion: current.version });
  assert.equal(updated.status, 200, JSON.stringify(updated.body)); assert.equal(updated.body.data.name, '并发组织·内联编辑'); assert.equal(updated.body.data.version, current.version + 1);
  const stale = await api('/api/iam/orgs/org-concurrent', 'PATCH', { name: '过期修改', orgType: 'team', parentId: 'org-company', expectedVersion: current.version });
  assert.equal(stale.status, 409); assert.equal(stale.body.error.code, 'ORG_VERSION_CONFLICT');
});
