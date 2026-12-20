import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { generateKeyPairSync, sign } from 'node:crypto';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { OidcService } from '../domain/identity/oidc-service.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-oidc-'));
const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const jwk = publicKey.export({ format: 'jwk' }); const kid = 'moonbridge-test-key';
const jwks = http.createServer((request, response) => { response.writeHead(200, { 'content-type': 'application/json' }); response.end(JSON.stringify({ keys: [{ ...jwk, kid, use: 'sig', alg: 'RS256' }] })); });
await new Promise(resolve => jwks.listen(0, '127.0.0.1', resolve));
const loaded = loadConfig({ databaseFile: path.join(temp, 'oidc.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0; loaded.config.auth.demoMode = false;
loaded.config.auth.oidc = { enabled: true, issuer: 'https://issuer.example.test', audience: 'moonbridge', jwksUrl: `http://127.0.0.1:${jwks.address().port}/keys`, usernameClaim: 'preferred_username', tenantClaim: 'tenant_id', cacheSeconds: 300 };
let app; let base;
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
function token(payload) {
  const header = encode({ alg: 'RS256', typ: 'JWT', kid }); const body = encode({ iss: loaded.config.auth.oidc.issuer, aud: 'moonbridge', sub: 'user-admin', preferred_username: 'admin', tenant_id: 'default', auth_epoch: 1, exp: Math.floor(Date.now() / 1000) + 300, ...payload });
  const signature = sign('sha256', Buffer.from(`${header}.${body}`), privateKey).toString('base64url'); return `${header}.${body}.${signature}`;
}
async function me(jwt) {
  const response = await fetch(`${base}/api/auth/me`, { headers: { authorization: `Bearer ${jwt}` } }); return { status: response.status, body: await response.json() };
}

test.before(async () => { app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`; });
test.after(async () => { if (app) await app.close(); await new Promise(resolve => jwks.close(resolve)); fs.rmSync(temp, { recursive: true, force: true }); });

test('OIDC accepts a valid provisioned identity and rejects issuer, tenant and expiry violations', async () => {
  const valid = await me(token({})); assert.equal(valid.status, 200, JSON.stringify(valid.body)); assert.equal(valid.body.data.user.username, 'admin');
  assert.equal((await me(token({ iss: 'https://attacker.example.test' }))).status, 401);
  assert.equal((await me(token({ tenant_id: 'tenant-b' }))).status, 401);
  assert.equal((await me(token({ exp: Math.floor(Date.now() / 1000) - 10 }))).status, 401);
  assert.equal((await me(token({ preferred_username: 'not-provisioned' }))).status, 401);
});


test('JWKS uses only a bounded stale-if-error window and then fails closed', async () => {
  const server = http.createServer((request, response) => { response.writeHead(200, { 'content-type': 'application/json' }); response.end(JSON.stringify({ keys: [{ ...jwk, kid, use: 'sig', alg: 'RS256' }] })); });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const service = new OidcService({ jwksUrl: `http://127.0.0.1:${server.address().port}/keys`, cacheSeconds: 30, staleIfErrorSeconds: 60 });
  await service.jwks(); await new Promise(resolve => server.close(resolve));
  service.fetchedAt = Date.now() - 31_000;
  assert.equal((await service.jwks()).get(kid).kid, kid);
  service.fetchedAt = Date.now() - 61_000;
  await assert.rejects(service.jwks(), error => error.code === 'AUTH_JWKS_UNAVAILABLE' && error.status === 503);
});
