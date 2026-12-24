import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { hashPassword } from '../common/utils.mjs';
import { AuthService, PermissionService, intersectFieldRestrictions } from '../domain/identity/security.mjs';
import { GatewayService } from '../domain/interfaces/gateway.mjs';
import { HttpLegacyConnector } from '../infrastructure/connectors/http-legacy-connector.mjs';
import { DEFAULT_CONFIG_ENCRYPTION_KEY, loadConfig, validateConfig, validateProductionBootstrap } from '../config/loader.mjs';

const user = { id: 'user-sales', role: 'member', tenantId: 'default', departmentId: 'dept-sales', active: true, authEpoch: 2 };
const agent = { id: 'agent-reader', name: 'reader', role: 'reader', status: 'active', tenantId: 'default', departmentId: 'dept-sales' };
const iface = { code: 'customer.read', tenant_id: 'default', enabled: 1, fields_json: '[]' };
const rule = (subjectType, subjectId, fields = [], overrides = {}) => ({
  id: `${subjectType}-${subjectId}-${Math.random()}`, tenant_id: 'default', interface_code: 'customer.read', subject_type: subjectType,
  subject_id: subjectId, effect: 'allow', record_scope: 'department', fields_json: JSON.stringify(fields), created_at: new Date().toISOString(), ...overrides,
});
const permissionService = (rules, registered = iface) => new PermissionService({
  interfaceByCode: async () => registered,
  permissions: async () => rules,
  departments: async () => [
    { id: 'dept-root', tenant_id: 'default', parent_id: null },
    { id: 'dept-sales', tenant_id: 'default', parent_id: 'dept-root' },
  ],
});

function productionConfig() {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-production-config-'));
  const { config } = loadConfig({ databaseFile: path.join(temp, 'test.db'), objectDirectory: path.join(temp, 'objects') });
  config.environment = 'production';
  config.auth.demoMode = false;
  config.operations.enforcePreparedWrites = true;
  config.security.configEncryptionKey = 'production-key-that-is-longer-than-thirty-two-characters';
  config.database = { ...config.database, provider: 'postgres', fallback: '' };
  config.legacy.allowedOrigins = ['https://erp.example.internal'];
  return config;
}

test('field restrictions union per subject, intersect across user and Agent, then intersect interface projection', async () => {
  const service = permissionService([
    rule('user', user.id, ['id', 'title']),
    rule('agent', agent.id, ['title', 'owner']),
  ]);
  const decision = await service.baseCheck(user, iface.code, agent);
  assert.equal(decision.allowed, true);
  assert.deepEqual(decision.fields, ['title']);
  assert.deepEqual(intersectFieldRestrictions(decision.fields, ['id', 'title', 'content']), ['title']);

  const additive = permissionService([
    rule('user', user.id, ['id']),
    rule('user', user.id, []),
    rule('agent', agent.id, ['title']),
  ]);
  assert.deepEqual((await additive.baseCheck(user, iface.code, agent)).fields, ['title']);

  const disjoint = permissionService([rule('user', user.id, ['id']), rule('agent', agent.id, ['content'])]);
  const denied = await disjoint.baseCheck(user, iface.code, agent);
  assert.equal(denied.allowed, false);
  assert.equal(denied.reason, 'FIELD_PERMISSION_DENIED');
});

test('Gateway applies effective field permissions instead of only the interface field list', async () => {
  const record = {
    id: 'CUS-001', tenant_id: 'default', resource_type: 'customer', title: '客户名称', content: '敏感内容',
    department_id: 'dept-sales', status: 'active', owner: '林悦', version: 1, created_by: user.id,
    created_at: new Date().toISOString(), updated_at: new Date().toISOString(), deleted_at: null,
  };
  const gateway = new GatewayService(
    { record: async () => record },
    { checkRecord: async () => ({ allowed: true }) },
    null,
    { legacy: {} },
  );
  const registered = { ...iface, resource_type: 'customer', action: 'read', fields_json: JSON.stringify(['id', 'title', 'content']) };
  const result = await gateway.internal({ iface: registered, input: { id: record.id }, user, agent: null, base: { fields: ['title', 'owner'] }, operationId: null });
  assert.deepEqual(result.record, { title: '客户名称' });
});

test('Gateway denies disjoint user and interface field whitelists instead of returning unrestricted data', async () => {
  const record = {
    id: 'CUS-001', tenant_id: 'default', resource_type: 'customer', title: '客户名称', content: '敏感内容',
    department_id: 'dept-sales', status: 'active', owner: '林悦', version: 1, created_by: user.id,
    created_at: new Date().toISOString(), updated_at: new Date().toISOString(), deleted_at: null,
  };
  const gateway = new GatewayService(
    { record: async () => record },
    { checkRecord: async () => ({ allowed: true }) },
    null,
    { legacy: {} },
  );
  const registered = { ...iface, resource_type: 'customer', action: 'read', fields_json: JSON.stringify(['id', 'content']) };
  await assert.rejects(
    gateway.internal({ iface: registered, input: { id: record.id }, user, agent: null, base: { fields: ['title', 'owner'] }, operationId: null }),
    error => error.code === 'FIELD_PERMISSION_DENIED' && error.status === 403,
  );
});

test('permission decisions fail closed for cross-tenant data, cross-tenant Agents and invalid scopes', async () => {
  const allowed = permissionService([rule('user', user.id)]);
  const base = await allowed.baseCheck(user, iface.code);
  const row = await allowed.checkRecord(user, iface.code, { id: 'OTHER', tenant_id: 'tenant-b', department_id: 'dept-sales', created_by: user.id }, null, base);
  assert.equal(row.allowed, false);
  assert.equal(row.reason, 'TENANT_SCOPE_DENIED');

  const foreignAgent = await allowed.baseCheck(user, iface.code, { ...agent, tenantId: 'tenant-b' });
  assert.equal(foreignAgent.allowed, false);
  assert.equal(foreignAgent.reason, 'AGENT_TENANT_DENIED');

  const invalid = permissionService([rule('user', user.id, [], { record_scope: 'unexpected-scope' })]);
  const invalidDecision = await invalid.baseCheck(user, iface.code);
  assert.equal(invalidDecision.allowed, false);
  assert.equal(invalidDecision.reason, 'USER_PERMISSION_DENIED');
  assert.equal(invalidDecision.detail, 'INVALID_RECORD_SCOPE');

  const foreignInterface = await allowed.baseCheck(user, iface.code, null);
  assert.equal(foreignInterface.allowed, true);
  const deniedInterface = await permissionService([], { ...iface, tenant_id: 'tenant-b' }).baseCheck(user, iface.code);
  assert.equal(deniedInterface.reason, 'TENANT_SCOPE_DENIED');
});

test('demo authentication cannot bypass passwords when demo mode is disabled', async () => {
  const auth = new AuthService(null, null, { demoMode: false });
  await assert.rejects(auth.login('admin', null, true), error => error.code === 'DEMO_MODE_DISABLED');
});

test('production configuration rejects unsafe defaults while development remains compatible', () => {
  assert.doesNotThrow(() => validateConfig(productionConfig()));

  const demo = productionConfig(); demo.auth.demoMode = true;
  assert.throws(() => validateConfig(demo), error => error.code === 'PRODUCTION_CONFIG_UNSAFE' && /demoMode/.test(error.message));

  const bypass = productionConfig(); bypass.operations.enforcePreparedWrites = false;
  assert.throws(() => validateConfig(bypass), error => error.code === 'PRODUCTION_CONFIG_UNSAFE' && /enforcePreparedWrites/.test(error.message));

  const tenants = productionConfig(); tenants.security.tenantMode = 'multi';
  assert.throws(() => validateConfig(tenants), error => error.code === 'PRODUCTION_CONFIG_UNSAFE' && /tenantMode/.test(error.message));

  const key = productionConfig(); key.security.configEncryptionKey = DEFAULT_CONFIG_ENCRYPTION_KEY;
  assert.throws(() => validateConfig(key), error => error.code === 'PRODUCTION_CONFIG_UNSAFE' && /MODEL_CONFIG_ENCRYPTION_KEY/.test(error.message));

  const fallback = productionConfig(); fallback.database.fallback = 'sqlite';
  assert.throws(() => validateConfig(fallback), error => error.code === 'PRODUCTION_CONFIG_UNSAFE' && /SQLite/.test(error.message));

  const insecure = productionConfig(); insecure.legacy.allowedOrigins = ['http://erp.example.internal'];
  assert.throws(() => validateConfig(insecure), error => error.code === 'CONFIG_INVALID' && /HTTPS/.test(error.message));

  assert.throws(() => validateProductionBootstrap(productionConfig(), { users: [{ username: 'admin', password: 'Demo@12345' }] }), error => error.code === 'PRODUCTION_CONFIG_UNSAFE');
  assert.doesNotThrow(() => validateProductionBootstrap(productionConfig(), { users: [{ username: 'initial-admin', password: 'a-unique-bootstrap-secret' }] }));
});

test('HTTP connector protects identity headers, blocks redirects and enforces streaming response limits', async t => {
  let seenHeaders; let redirectTargetHits = 0;
  const server = http.createServer((request, response) => {
    if (request.url === '/echo') {
      seenHeaders = request.headers;
      response.writeHead(200, { 'content-type': 'application/json' }); response.end('{"ok":true}'); return;
    }
    if (request.url === '/redirect') {
      response.writeHead(302, { location: '/redirect-target' }); response.end(); return;
    }
    if (request.url === '/redirect-target') { redirectTargetHits += 1; response.end('{"followed":true}'); return; }
    if (request.url === '/large') {
      response.writeHead(200, { 'content-type': 'application/json' });
      response.write('x'.repeat(32)); setImmediate(() => response.end('y'.repeat(32))); return;
    }
    response.writeHead(404); response.end();
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const origin = `http://127.0.0.1:${server.address().port}`;
  const connector = new HttpLegacyConnector({ allowedOrigins: [origin], requestTimeoutMillis: 1000, maxResponseBytes: 64 });
  const definition = (requestPath, headers = {}) => ({ method: 'GET', path: requestPath, connector_json: JSON.stringify({ baseUrl: origin, headers }) });
  const context = {
    requestId: 'req-security', scope: 'department', user, agent,
    headers: { authorization: 'Bearer service-token', 'X-MoonBridge-User-Id': 'spoofed-context-user' },
  };

  const result = await connector.invoke(definition('/echo', {
    'x-moonbridge-user-id': 'spoofed-connector-user',
    'X-MoonBridge-Agent-Id': 'spoofed-agent',
    host: 'attacker.example',
  }), {}, context);
  assert.deepEqual(result, { ok: true });
  assert.equal(seenHeaders['x-moonbridge-user-id'], user.id);
  assert.equal(seenHeaders['x-moonbridge-agent-id'], agent.id);
  assert.equal(seenHeaders['x-moonbridge-tenant-id'], 'default');
  assert.equal(seenHeaders['x-moonbridge-auth-epoch'], '2');
  assert.equal(seenHeaders.authorization, 'Bearer service-token');
  assert.equal(seenHeaders.host, `127.0.0.1:${server.address().port}`);

  connector.config.maxResponseBytes = 16;
  await assert.rejects(connector.invoke(definition('/large'), {}, context), error => error.code === 'UPSTREAM_RESPONSE_TOO_LARGE');
  connector.config.maxResponseBytes = 64;
  await assert.rejects(connector.invoke(definition('/redirect'), {}, context), error => error.code === 'CONNECTOR_REDIRECT_DENIED');
  assert.equal(redirectTargetHits, 0);

  const credentialUrl = definition('/echo');
  credentialUrl.connector_json = JSON.stringify({ baseUrl: origin.replace('http://', 'http://user:password@') });
  await assert.rejects(connector.invoke(credentialUrl, {}, context), error => error.code === 'CONNECTOR_INVALID');
});


test('single-tenant authentication rejects an unsupported tenant before issuing a session', async () => {
  const row = { id: 'foreign-user', tenant_id: 'tenant-b', username: 'foreign', password_hash: hashPassword('secret'), active: 1, auth_epoch: 1 };
  const auth = new AuthService({ userByName: async () => row }, null, { demoMode: false, tenantMode: 'single', tenantId: 'default' });
  await assert.rejects(auth.login('foreign', 'secret', false), error => error.code === 'TENANT_SCOPE_DENIED');
});
