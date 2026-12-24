import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { SecurityFacade } from '../domain/identity/security-facade.mjs';

const admin = { id: 'user-admin', role: 'admin', tenantId: 'default', departmentId: 'dept-sales', active: true };
const member = { id: 'user-member', role: 'member', tenantId: 'default', departmentId: 'dept-sales', active: true };

function facadeFixture() {
  const calls = [];
  const access = {
    version: 1, industrial: null,
    isAdmin: user => user.role === 'admin',
    systemAdmin: async user => user.role === 'admin',
    authorize: async (user, code, target) => {
      calls.push({ user: user.id, code, target });
      return user.role === 'admin' ? { allowed: true, reason: 'SYSTEM_ADMIN' } : { allowed: false, reason: 'NO_ALLOW_RULE' };
    },
    access: async () => ({ roles: [], permissions: ['workspace.overview.read'], visibleMenus: ['overview'], departmentIds: [], isDepartmentManager: false }),
    invalidate() { this.version += 1; },
  };
  const permissions = {
    baseCheck: async (user, code, agent) => ({ allowed: user.active !== false, reason: 'ALLOW', interfaceCode: code, interface: { code }, scope: 'department', fields: [], agent: agent?.id ?? null }),
    checkRecord: async (user, code, record, agent, base) => ({ ...base, allowed: record?.departmentId === user.departmentId }),
    effective: async () => [{ interfaceCode: 'customer.read', interfaceName: '客户', effect: 'allow', recordScope: 'department', reason: 'ALLOW' }],
    filterRecords: async () => [],
    invalidate() {},
  };
  return { security: new SecurityFacade({ store: null, access, permissions, tenantId: 'default' }), calls };
}

test('SecurityFacade fails closed for unknown capabilities, disabled identities, tenant drift and denied roles', async () => {
  const { security, calls } = facadeFixture();
  const unknown = await security.authorizeCapability(admin, 'unknown.capability');
  assert.equal(unknown.allowed, false);
  assert.equal(unknown.reason, 'UNKNOWN_CAPABILITY');
  assert.equal(calls.length, 0);

  const allowed = await security.authorizeCapability(admin, 'workspace.overview.read');
  assert.equal(allowed.allowed, true);
  assert.equal(allowed.reason, 'SYSTEM_ADMIN');
  assert.equal(allowed.capabilityCode, 'workspace.overview.read');

  const disabled = await security.authorizeCapability({ ...admin, active: false }, 'workspace.overview.read');
  assert.equal(disabled.allowed, false);
  assert.equal(disabled.reason, 'USER_DISABLED');

  const foreign = await security.authorizeCapability({ ...admin, tenantId: 'tenant-b' }, 'workspace.overview.read');
  assert.equal(foreign.allowed, false);
  assert.equal(foreign.reason, 'TENANT_SCOPE_DENIED');

  const foreignTarget = await security.authorizeCapability(admin, 'workspace.overview.read', { tenantId: 'tenant-b' });
  assert.equal(foreignTarget.allowed, false);
  assert.equal(foreignTarget.reason, 'TENANT_SCOPE_DENIED');

  await assert.rejects(
    security.requireCapability(member, 'workspace.overview.read'),
    error => error.status === 403 && error.code === 'ACCESS_DENIED' && error.details.reason === 'NO_ALLOW_RULE',
  );
});

test('SecurityFacade unifies interface decisions and effective management plus data permissions', async () => {
  const { security } = facadeFixture();
  const base = await security.authorizeInterface(admin, 'customer.read', { agent: { id: 'agent-reader' } });
  assert.equal(base.allowed, true);
  assert.equal(base.agent, 'agent-reader');

  const denied = await security.authorizeInterface(admin, 'customer.read', { record: { departmentId: 'dept-finance' } });
  assert.equal(denied.allowed, false);

  const viaAlias = await security.baseCheck(admin, 'customer.read');
  assert.equal(viaAlias.allowed, true);
  assert.equal((await security.checkRecord(admin, 'customer.read', { departmentId: 'dept-finance' }, null, viaAlias)).allowed, false);

  const effective = await security.effectivePermissions(admin);
  assert.equal(effective.allowed, true);
  assert.ok(effective.capabilities.some(item => item.code === 'workspace.overview.read' && item.effect === 'allow' && item.reason === 'SYSTEM_ADMIN'));
  assert.ok(effective.access.effectiveInterfaces.includes('customer.read'));
  assert.equal(effective.interfaces.length, 1);

  const disabled = await security.effectivePermissions({ ...admin, active: false });
  assert.equal(disabled.allowed, false);
  assert.equal(disabled.reason, 'USER_DISABLED');
  assert.deepEqual(disabled.access.effectiveInterfaces, []);
});

test('HTTP routes enforce centralized capability guards without breaking bootstrap', async t => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-facade-'));
  const loaded = loadConfig({ databaseFile: path.join(temp, 'facade.db'), objectDirectory: path.join(temp, 'objects') });
  loaded.config.server.port = 0;
  const app = await createApplication({ loaded, silent: true });
  t.after(async () => { await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });
  const address = await app.start();
  const base = `http://127.0.0.1:${address.port}`;
  async function login(username) {
    const response = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username }) });
    assert.equal(response.status, 200);
    return (await response.json()).data.token;
  }
  async function request(pathname, token, method = 'GET') {
    const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: method === 'POST' ? '{}' : undefined });
    return response.status;
  }
  const adminToken = await login('admin');
  await app.store.execute('DELETE FROM user_role_assignments WHERE user_id=?', ['user-finance']);
  app.industrial.invalidate();
  const financeToken = await login('finance');

  assert.equal(await request('/api/overview', adminToken), 200);
  assert.equal(await request('/api/overview', financeToken), 403);
  assert.equal(await request('/api/knowledge-embedding-profiles', financeToken), 403);
  assert.equal(await request('/api/permissions/effective', financeToken), 403);
  assert.equal(await request('/api/iam/evaluate', financeToken, 'POST'), 403);
  assert.equal(await request('/api/bootstrap', financeToken), 200);
});
