import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-rbac-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'rbac.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; const tokens = {};
before(async () => {
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  for (const username of ['admin', 'sales', 'finance', 'operator']) tokens[username] = await login(username);
});
after(async () => { if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });
async function login(username) { const response = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username }) }); return (await response.json()).data.token; }
async function api(pathname, method = 'GET', body, user = 'admin') {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${tokens[user]}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}

test('role definitions, hierarchy and last administrator are protected', async () => {
  const created = await api('/api/iam/roles', 'POST', { code: 'knowledge_manager', name: '知识库管理员', level: 30, parentRoleId: 'role-department-member', permissions: [{ code: 'knowledge.base.read', effect: 'allow' }] });
  assert.equal(created.status, 201, JSON.stringify(created.body)); assert.equal(created.body.data.permissionVersion, 1);
  const roleId = created.body.data.id;
  const updated = await api(`/api/iam/roles/${roleId}`, 'PATCH', { expectedVersion: 1, description: '仅管理授权知识库', permissions: [{ code: 'knowledge.base.read', effect: 'allow' }, { code: 'knowledge.search.execute', effect: 'allow' }] });
  assert.equal(updated.status, 200); assert.equal(updated.body.data.permissionVersion, 2);
  const stale = await api(`/api/iam/roles/${roleId}`, 'PATCH', { expectedVersion: 1, description: '旧版本覆盖' }); assert.equal(stale.status, 409);
  const second = await api('/api/iam/roles', 'POST', { code: 'child_role', name: '子角色', parentRoleId: roleId, permissions: [] }); assert.equal(second.status, 201);
  const cycle = await api(`/api/iam/roles/${roleId}`, 'PATCH', { parentRoleId: second.body.data.id }); assert.equal(cycle.status, 409);
  const lastAdmin = await api('/api/iam/assignments/ura-admin-system', 'DELETE'); assert.equal(lastAdmin.status, 409); assert.equal(lastAdmin.body.error.code, 'LAST_ADMIN_REQUIRED');
});

test('department manager can only delegate within own department and permission ceiling', async () => {
  const adminBoot = await api('/api/bootstrap'); assert.ok(adminBoot.body.data.access.visibleMenus.includes('models')); assert.ok(adminBoot.body.data.access.visibleMenus.includes('iam'));
  const salesBoot = await api('/api/bootstrap', 'GET', undefined, 'sales'); assert.ok(salesBoot.body.data.access.roles.some(role => role.code === 'department_manager')); assert.ok(!salesBoot.body.data.access.visibleMenus.includes('models')); assert.ok(salesBoot.body.data.access.visibleMenus.includes('iam'));
  const financeBoot = await api('/api/bootstrap', 'GET', undefined, 'finance'); assert.ok(!financeBoot.body.data.access.visibleMenus.includes('iam')); assert.equal(financeBoot.body.data.access.effectiveInterfaces.length, 0);
  assert.ok(salesBoot.body.data.access.effectiveInterfaces.includes('customer.read'));
  const users = await api('/api/iam/users', 'GET', undefined, 'sales'); assert.deepEqual(users.body.data.items?.map(item => item.id), ['user-sales-member'], JSON.stringify(users.body));
  assert.equal((await api('/api/iam/users', 'GET', undefined, 'finance')).status, 403);
  assert.equal((await api('/api/iam/roles', 'POST', { code: 'bad_role', name: '越权角色', permissions: [] }, 'sales')).status, 403);
  assert.equal((await api('/api/model-providers', 'GET', undefined, 'sales')).status, 403);
  assert.equal((await api('/api/middleware', 'GET', undefined, 'sales')).status, 403);

  const assigned = await api('/api/iam/users/user-sales-member/roles', 'POST', { roleId: 'role-department-member', scopeType: 'department', scopeId: 'dept-sales' }, 'sales');
  assert.equal(assigned.status, 201, JSON.stringify(assigned.body));
  assert.equal((await api('/api/iam/users/user-sales-member/roles', 'POST', { roleId: 'role-department-member', scopeType: 'tenant', scopeId: 'default' }, 'sales')).status, 403);
  assert.equal((await api('/api/iam/users/user-sales/roles', 'POST', { roleId: 'role-department-member', scopeType: 'department', scopeId: 'dept-sales' }, 'sales')).status, 403);
  assert.equal((await api('/api/iam/users/user-finance/roles', 'POST', { roleId: 'role-department-member', scopeType: 'department', scopeId: 'dept-finance' }, 'sales')).status, 403);
  assert.equal((await api('/api/iam/users/user-sales-member/roles', 'POST', { roleId: 'role-system-admin', scopeType: 'department', scopeId: 'dept-sales' }, 'sales')).status, 403);
  assert.equal((await api('/api/iam/users/user-sales-member/roles', 'POST', { roleId: 'role-auditor', scopeType: 'department', scopeId: 'dept-sales' }, 'sales')).status, 403);
  tokens.operator = await login('operator');
  const operatorBoot = await api('/api/bootstrap', 'GET', undefined, 'operator'); assert.ok(operatorBoot.body.data.access.roles.some(role => role.code === 'department_member'));

  const rule = await api('/api/permissions', 'POST', { interfaceCode: 'customer.read', subjectType: 'user', subjectId: 'user-sales-member', effect: 'allow', recordScope: 'department' }, 'sales'); assert.equal(rule.status, 201);
  const tenantRule = await api('/api/permissions', 'POST', { interfaceCode: 'customer.read', subjectType: 'user', subjectId: 'user-sales-member', effect: 'allow', recordScope: 'tenant' }, 'sales'); assert.equal(tenantRule.status, 403);
  const otherRule = await api('/api/permissions', 'POST', { interfaceCode: 'customer.read', subjectType: 'user', subjectId: 'user-finance', effect: 'allow', recordScope: 'department' }, 'sales'); assert.equal(otherRule.status, 403);
  const revoked = await api(`/api/iam/assignments/${assigned.body.data.id}`, 'DELETE', undefined, 'sales'); assert.equal(revoked.status, 200);
});

test('base data catalogs are filtered by administrator, manager and member visibility', async () => {
  const admin = await api('/api/base-data?page=1&pageSize=100'); assert.equal(admin.body.data.scope, 'system'); assert.ok(admin.body.data.categories.some(item => item.code === 'model_provider_type')); assert.ok(admin.body.data.items.some(item => item.category === 'connector_type'));
  const sales = await api('/api/base-data?page=1&pageSize=100', 'GET', undefined, 'sales'); assert.equal(sales.body.data.scope, 'department'); assert.ok(sales.body.data.categories.some(item => item.code === 'permission_scope')); assert.ok(!sales.body.data.categories.some(item => ['model_provider_type', 'connector_type', 'health_status'].includes(item.code)));
  const salesTypes = sales.body.data.items.filter(item => item.category === 'business_type'); assert.ok(salesTypes.length > 0); assert.ok(salesTypes.every(item => ['customer', 'asset'].includes(item.code)));
  const salesBootstrap = await api('/api/bootstrap', 'GET', undefined, 'sales'); assert.equal(salesBootstrap.body.data.baseDataScope, 'department'); assert.ok(!salesBootstrap.body.data.baseData.some(item => item.category === 'model_provider_type'));
  const finance = await api('/api/base-data?page=1&pageSize=100', 'GET', undefined, 'finance'); assert.equal(finance.body.data.scope, 'restricted'); assert.deepEqual(finance.body.data.categories.map(item => item.code).sort(), ['business_type', 'enabled_status', 'record_status']); assert.equal(finance.body.data.items.filter(item => item.category === 'business_type').length, 0); assert.ok(finance.body.data.items.some(item => item.category === 'record_status'));
  assert.equal((await api('/api/base-data?category=model_provider_type', 'GET', undefined, 'finance')).status, 403);
  const financeBootstrap = await api('/api/bootstrap', 'GET', undefined, 'finance'); assert.equal(financeBootstrap.body.data.baseDataScope, 'restricted'); assert.ok(!financeBootstrap.body.data.baseData.some(item => item.category === 'business_type'));
});

test('administrator can configure other departments while members cannot bypass hidden APIs', async () => {
  const assigned = await api('/api/iam/users/user-finance/roles', 'POST', { roleId: 'role-auditor', scopeType: 'department', scopeId: 'dept-finance' });
  assert.equal(assigned.status, 201, JSON.stringify(assigned.body));
  tokens.finance = await login('finance'); const financeBoot = await api('/api/bootstrap', 'GET', undefined, 'finance'); assert.ok(financeBoot.body.data.access.roles.some(role => role.code === 'auditor'));
  const managerAssignment = await api('/api/iam/department-managers', 'POST', { userId: 'user-finance', departmentId: 'dept-finance', delegationPolicyId: 'delegation-sales-default' });
  assert.equal(managerAssignment.status, 201);
  assert.equal((await api('/api/iam/users/user-admin/roles', 'POST', { roleId: 'role-department-member', scopeType: 'department', scopeId: 'dept-sales' }, 'sales')).status, 403);
  assert.equal((await api('/api/agents', 'POST', { name: '越权 Agent', departmentId: 'dept-sales', role: 'reader', description: 'x', config: { execution: { provider: 'deterministic', model: 'deterministic-dag' } } }, 'finance')).status, 403);
});

test('formally assigned system_admin role grants equivalent backend capability and revokes cleanly', async () => {
  const assigned = await api('/api/iam/users/user-sales-member/roles', 'POST', { roleId: 'role-system-admin', scopeType: 'tenant', scopeId: 'default' });
  assert.equal(assigned.status, 201);
  tokens.operator = await login('operator');
  const users = await api('/api/iam/users', 'GET', undefined, 'operator'); assert.ok(users.body.data.items.length >= 4);
  const created = await api('/api/iam/roles', 'POST', { code: 'dynamic_admin_role', name: '动态管理员角色', permissions: [] }, 'operator'); assert.equal(created.status, 201);
  const revoked = await api(`/api/iam/assignments/${assigned.body.data.id}`, 'DELETE'); assert.equal(revoked.status, 200);
  const denied = await api('/api/iam/users', 'GET', undefined, 'operator'); assert.equal(denied.status, 401);
});
