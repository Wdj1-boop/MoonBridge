import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { zipSync, strToU8 } from 'fflate';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-import-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'import.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; let token;
before(async () => {
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  const response = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username: 'admin' }) });
  token = (await response.json()).data.token;
});
after(async () => { await app.close(); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, body) {
  const response = await fetch(`${base}${pathname}`, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}
const preview = (format, content, fileName = 'import.json', encoding = 'utf8', options = {}) => api('/api/interfaces/import/preview', { format, content, fileName, encoding, options });
const openApi = resource => ({ openapi: '3.0.0', info: { title: 'Import test', version: '1.0.0' }, servers: [{ url: 'http://127.0.0.1:9001' }], paths: { [`/${resource}`]: { get: { summary: `Query ${resource}`, responses: { 200: { description: 'OK', content: { 'application/json': { schema: { type: 'object', properties: { id: { type: 'string' }, title: { type: 'string' }, departmentId: { type: 'string' } } } } } } } } } } });

test('OpenAPI JSON supports preview, transactional commit and duplicate skipping', async () => {
  const parsed = await preview('openapi', JSON.stringify(openApi('library')));
  assert.equal(parsed.status, 200); assert.equal(parsed.body.data.sourceFormat, 'openapi');
  assert.equal(parsed.body.data.items[0].code, 'library.read'); assert.equal(parsed.body.data.items[0].selected, true); assert.equal(parsed.body.data.items[0].missingBaseType, true);
  const committed = await api('/api/interfaces/import/commit', { importId: parsed.body.data.importId, selectedCodes: ['library.read'], onDuplicate: 'skip' });
  assert.equal(committed.status, 200); assert.equal(committed.body.data.summary.imported, 1); assert.equal(committed.body.data.permissionRequired, true);
  const duplicate = await preview('auto', JSON.stringify(openApi('library')));
  assert.equal(duplicate.body.data.summary.duplicates, 1); assert.equal(duplicate.body.data.items[0].selected, false);
  const skipped = await api('/api/interfaces/import/commit', { importId: duplicate.body.data.importId, selectedCodes: ['library.read'], onDuplicate: 'skip' });
  assert.equal(skipped.body.data.summary.skipped, 1);
  const bootstrap = await fetch(`${base}/api/bootstrap`, { headers: { authorization: `Bearer ${token}` } }).then(response => response.json());
  assert.ok(bootstrap.data.interfaces.some(item => item.code === 'library.read'));
  assert.ok(bootstrap.data.baseData.some(item => item.code === 'library'));
});

test('OpenAPI YAML and Apifox exports are parsed', async () => {
  const yaml = 'openapi: 3.0.0\ninfo:\n  title: YAML import\n  version: 1.0.0\nservers:\n  - url: http://127.0.0.1:9001\npaths:\n  /catalogs:\n    get:\n      summary: Query catalogs\n      responses:\n        "200":\n          description: OK\n';
  const yamlResult = await preview('auto', yaml, 'openapi.yaml');
  assert.equal(yamlResult.status, 200); assert.equal(yamlResult.body.data.sourceFormat, 'openapi'); assert.equal(yamlResult.body.data.items[0].code, 'catalog.read');
  const apifox = { ...openApi('journal'), 'x-apifox': { version: '1.0' } };
  const apifoxResult = await preview('apifox', JSON.stringify(apifox), 'apifox.json');
  assert.equal(apifoxResult.status, 200); assert.equal(apifoxResult.body.data.sourceFormat, 'apifox'); assert.equal(apifoxResult.body.data.items[0].code, 'journal.read');
});

test('Postman collection is parsed', async () => {
  const collection = { info: { _postman_id: 'demo', name: 'Blog API' }, item: [{ name: 'Query blogs', request: { method: 'GET', url: { raw: 'http://127.0.0.1:9001/blogs' } } }] };
  const result = await preview('postman', JSON.stringify(collection), 'postman.json');
  assert.equal(result.status, 200); assert.equal(result.body.data.sourceFormat, 'postman'); assert.equal(result.body.data.items[0].code, 'blog.read');
});

test('Markdown and HTML endpoint definitions are parsed with duplicate detection', async () => {
  const markdown = '# Customer API\n\nGET /customers\n\nPOST /customers\n';
  const mdResult = await preview('markdown', markdown, 'customers.md');
  assert.equal(mdResult.status, 200); assert.equal(mdResult.body.data.summary.total, 2); assert.equal(mdResult.body.data.summary.duplicates, 2);
  const html = '<html><body><table><tr><td>GET</td><td>/assets</td><td>Query assets</td></tr></table><script>GET /ignored</script></body></html>';
  const htmlResult = await preview('html', html, 'assets.html');
  assert.equal(htmlResult.status, 200); assert.equal(htmlResult.body.data.items[0].code, 'asset.read'); assert.equal(htmlResult.body.data.items[0].duplicate, true);
});

test('Word docx paragraphs are parsed and can be imported', async () => {
  const xml = '<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>GET /manuals</w:t></w:r></w:p><w:p><w:r><w:t>POST /manuals</w:t></w:r></w:p></w:body></w:document>';
  const bytes = zipSync({ 'word/document.xml': strToU8(xml) });
  const result = await preview('auto', Buffer.from(bytes).toString('base64'), 'manual.docx', 'base64');
  assert.equal(result.status, 200); assert.equal(result.body.data.sourceFormat, 'word'); assert.equal(result.body.data.summary.total, 2);
  const committed = await api('/api/interfaces/import/commit', { importId: result.body.data.importId, selectedCodes: ['manual.read', 'manual.create'], onDuplicate: 'skip' });
  assert.equal(committed.status, 200); assert.equal(committed.body.data.summary.imported, 2);
});

test('service-scope import creates a new service and auto-assigns business modules', async () => {
  const parsed = await preview('openapi', JSON.stringify(openApi('billing')), 'service.json', 'utf8', { importMode: 'service', serviceId: 'new', newServiceCode: 'billing-service', newServiceName: '账单服务' });
  assert.equal(parsed.status, 200); assert.equal(parsed.body.data.options.importMode, 'service'); assert.equal(parsed.body.data.target.serviceName, '账单服务'); assert.equal(parsed.body.data.target.moduleName, '按业务类型自动分模块');
  const committed = await api('/api/interfaces/import/commit', { importId: parsed.body.data.importId, onDuplicate: 'skip' });
  assert.equal(committed.status, 200); assert.equal(committed.body.data.summary.imported, 1);
  const services = await fetch(`${base}/api/services`, { headers: { authorization: `Bearer ${token}` } }).then(response => response.json());
  const service = services.data.items.find(item => item.id === 'service-billing-service');
  assert.ok(service); assert.equal(service.interfaceCount, 1);
  const module = service.modules.find(item => item.code === 'billing');
  assert.ok(module); assert.equal(module.id, 'module-billing-service-billing'); assert.equal(module.interfaceCount, 1);
});
