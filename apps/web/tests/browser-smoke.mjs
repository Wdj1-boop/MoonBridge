import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { chromium } from 'playwright';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-browser-smoke-'));
const screenshotRoot = process.env.SHOT_DIR || 'docs/screenshots';
fs.mkdirSync(screenshotRoot, { recursive: true });
let app; let modelServer;
modelServer = http.createServer((request, response) => {
  response.writeHead(200, { 'content-type': 'application/json' });
  if (request.url === '/v1/models') return response.end(JSON.stringify({ data: [{ id: 'deepseek-r1:14b' }, { id: 'fixture-other-model' }] }));
  if (request.url === '/v1/chat/completions') return response.end(JSON.stringify({ choices: [{ message: { content: '{"interfaceCode":"customer.read","input":{}}' } }] }));
  response.writeHead(404); response.end('{}');
});
await new Promise(resolve => modelServer.listen(0, '127.0.0.1', resolve));
const modelBaseUrl = `http://127.0.0.1:${modelServer.address().port}/v1`;
const loaded = loadConfig({ databaseFile: path.join(temp, 'browser.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
loaded.config.agentModel = { ...loaded.config.agentModel, provider: 'openai-compatible', baseUrl: modelBaseUrl, apiKey: 'browser-fixture-key', model: 'deepseek-r1:14b', allowedModels: 'deepseek-r1:14b' };
app = await createApplication({ loaded, silent: true });
const address = await app.start();
const base = `http://127.0.0.1:${address.port}`;
const chromePath = process.env.CHROME_PATH || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const browser = await chromium.launch({ executablePath: fs.existsSync(chromePath) ? chromePath : undefined, headless: true });
const page = await browser.newPage({ viewport: { width: 1440, height: 1000 }, deviceScaleFactor: 1 });
const errors = [];
let allowExpected503 = false;
page.on('pageerror', error => errors.push(`pageerror: ${error.message}`));
page.on('console', message => {
  if (message.type() !== 'error' || message.text().includes('favicon')) return;
  if (allowExpected503 && message.text().includes('503')) return;
  errors.push(`console: ${message.text()}`);
});
const assert = async (condition, message) => { if (!await condition) throw new Error(message); };
const results = [];
async function capture(options) {
  await page.evaluate(() => document.querySelectorAll('.toast').forEach(node => node.remove()));
  await page.screenshot(options);
}
try {
  await page.goto(base, { waitUntil: 'networkidle' });
  await assert(page.locator('h1').filter({ hasText: '让每一次 Agent 调用' }).isVisible(), 'Login hero missing');
  await capture({ path: screenshotRoot + '/login.png', fullPage: true }); results.push('login');

  await page.locator('.demo-users [data-demo-user="admin"]').click();
  await page.locator('h1').filter({ hasText: '欢迎回来' }).waitFor();
  await capture({ path: screenshotRoot + '/overview.png', fullPage: true }); results.push('overview');

  await page.locator('[data-action="run-scenario"][data-scenario="delete-check"]').click();
  await page.locator('h1').filter({ hasText: 'Agent 协作' }).waitFor();
  await page.waitForFunction(() => document.querySelector('#run-detail')?.textContent.includes('部分拦截'), null, { timeout: 15000 });
  await capture({ path: screenshotRoot + '/agent-denied.png', fullPage: true }); results.push('agent-denied');
  await page.locator('#modal [data-action="close-modal"]').first().click();
  await page.locator('[data-action="agent-view"][data-view="registry"]').click();
  await page.locator('.agent-summary-card').first().waitFor();
  await capture({ path: screenshotRoot + '/agents-registry.png', fullPage: true }); results.push('agent-registry');
  const initialAgentCount = await page.locator('.agent-summary-card').count();
  await page.locator('[data-filter-form="agents"] select[name="role"]').selectOption('writer');
  await page.waitForFunction(() => document.querySelectorAll('.agent-summary-card').length === 1);
  await page.locator('[data-action="reset-filters"][data-page="agents"]').click();
  await page.waitForFunction((count) => document.querySelectorAll('.agent-summary-card').length === count, initialAgentCount); results.push('agent-filter');
  await page.locator('[data-action="new-agent"]').click();
  const uiAgentId = `agent-ui-model-${Date.now()}`;
  await page.locator('#agent-form [name="id"]').fill(uiAgentId);
  await page.locator('#agent-form [name="name"]').fill('界面模型验证 Agent');
  await page.locator('#agent-form [name="description"]').fill('验证注册时绑定执行后端与模型。');
  await assert(page.locator('#agent-execution-provider').inputValue().then(value => value === 'deterministic'), 'Default execution provider should be deterministic');
  await assert(page.locator('#agent-execution-model').inputValue().then(value => value === 'deterministic-dag'), 'Default model should be deterministic-dag');
  await page.locator('#agent-execution-provider').selectOption('provider-default');
  await page.waitForFunction(() => document.querySelector('#agent-execution-model')?.textContent.includes('deepseek-r1:14b'));
  await page.locator('#agent-execution-model').selectOption('deepseek-r1:14b');
  await page.screenshot({ path: screenshotRoot + '/agent-model-registration.png', fullPage: true });
  await page.locator('#agent-form button[type="submit"]').click();
  await page.waitForFunction((agentId) => document.querySelector('.agent-registry-grid')?.textContent.includes(agentId), uiAgentId);
  await assert(page.locator('.agent-registry-grid').textContent().then(text => text.includes('deepseek-r1:14b')), 'Registered remote model is not visible on Agent card'); results.push('agent-model-registration');
  await page.locator('.nav-item[data-route="models"]').click();
  const uiProviderName = `界面测试模型供应商-${Date.now()}`;
  await page.locator('[data-action="new-model-provider"]').click();
  await page.locator('#model-provider-form [name="name"]').fill(uiProviderName);
  await page.locator('#model-provider-form [name="providerType"]').selectOption('custom');
  await page.locator('#model-provider-form [name="baseUrl"]').fill(modelBaseUrl);
  await page.locator('#model-provider-form [name="apiKey"]').fill('ollama');
  await page.locator('[data-action="discover-provider-models"]').click();
  await page.locator('#default-model-list [data-id="deepseek-r1:14b"]').waitFor({ state: 'attached' });
  await page.locator('#default-model-list [data-id="deepseek-r1:14b"]').click();
  await page.locator('[data-action="toggle-allowed-model-dropdown"]').click();
  await page.locator('#allowed-model-list [data-id="deepseek-r1:14b"]').click();
  await page.locator('[data-action="toggle-allowed-model-dropdown"]').click();
  await assert(page.locator('#allowed-model-tags').textContent().then(text => text.includes('deepseek-r1:14b')), 'Fetched default model was not added to allowed models');
  await page.locator('#model-provider-form button[type="submit"]').click();
  await page.locator('.model-provider-card').filter({ hasText: uiProviderName }).waitFor();
  await page.locator('.model-provider-card').filter({ hasText: uiProviderName }).locator('[data-action="test-model-provider"]').click();
  await page.locator('#modal[open]').waitFor();
  await page.locator('#modal').filter({ hasText: '连接正常' }).waitFor();
  await capture({ path: screenshotRoot + '/model-providers.png', fullPage: true }); results.push('model-provider-crud');
  await page.locator('#modal [data-action="close-modal"]').first().click();
  await page.locator('.model-provider-card').filter({ hasText: uiProviderName }).locator('[data-action="default-model-provider"]').click();
  await page.locator('.model-provider-card').filter({ hasText: uiProviderName }).locator('.badge.success').first().waitFor();
  await page.locator('.nav-item[data-route="agents"]').click();
  await page.locator('[data-action="new-agent"]').click();
  await assert(page.locator('#agent-execution-provider').textContent().then(text => text.includes(uiProviderName)), 'New model provider missing from Agent model catalog');
  await page.locator('#modal [data-action="close-modal"]').first().click();

  await page.locator('[data-action="new-task"]').click();
  await page.locator('#run-form').waitFor();
  await page.locator('[data-action="select-template"][data-template="single"]').click();
  await page.locator('#run-form textarea[name="task"]').waitFor();
  await capture({ path: screenshotRoot + '/task-launcher.png', fullPage: true }); results.push('task-launcher-modal');
  await page.locator('#modal [data-action="close-modal"]').first().click();
  await page.locator('[data-action="agent-view"][data-view="runs"]').click();
  await page.locator('[data-filter-form="runs"] select[name="status"]').selectOption('completed_with_denials');
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length >= 1 && document.querySelector('tbody')?.textContent.includes('部分拦截'));
  await page.locator('[data-action="reset-filters"][data-page="runs"]').click(); results.push('run-filter');

  await page.locator('.nav-item[data-route="permissions"]').click();
  await page.locator('.subject-policy-card').first().waitFor();
  await assert(page.locator('.subject-policy-card').count().then(count => count === 4), 'Expected four grouped subjects on first page');
  const expectedSubjectInterfaceCount = loaded.bootstrap.permissions.filter(permission => permission.subjectId === 'dept-sales' && permission.effect === 'allow').length;
  const firstSubjectInterfaceCount = await page.locator('.subject-policy-card').first().locator('.interface-permission').count();
  await assert(Promise.resolve(firstSubjectInterfaceCount === expectedSubjectInterfaceCount), `First subject should aggregate ${expectedSubjectInterfaceCount} interfaces, received ${firstSubjectInterfaceCount}`);
  await page.locator('[data-action="permission-page"][data-page="2"]').click();
  await page.waitForFunction(() => document.querySelector('.pagination')?.textContent.includes('第 2 / 2 页'));
  await capture({ path: screenshotRoot + '/permissions-page.png', fullPage: true }); results.push('permission-pagination');
  await page.locator('[data-filter-form="permissions"] input[type="search"]').fill('customer.delete');
  await page.locator('[data-filter-form="permissions"] button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelectorAll('.subject-policy-card').length === 1);
  await page.locator('[data-action="reset-filters"][data-page="permissions"]').click();
  await page.waitForFunction(() => document.querySelectorAll('.subject-policy-card').length === 4); results.push('permission-filter');
  await page.locator('[data-action="permission-group"]').first().click();
  await page.locator('#modal[open]').waitFor();
  await assert(page.locator('.permission-rule-item').count().then(count => count === expectedSubjectInterfaceCount), 'Subject management modal should contain all independent rules');
  await page.locator('#modal [data-action="close-modal"]').first().click(); results.push('permission-grouped');
  await page.locator('[data-action="open-evaluator"]').click();
  await page.locator('#evaluator-form button[type="submit"]').click();
  await page.locator('#evaluator-result .decision-banner.deny').waitFor();
  await capture({ path: screenshotRoot + '/permissions.png', fullPage: true }); results.push('permission-evaluator');
  await page.locator('#modal [data-action="close-modal"]').first().click();

  await page.locator('.nav-item[data-route="business"]').click();
  await page.locator('[data-action="new-record"]').click();
  const title = `浏览器验收客户 ${Date.now()}`;
  await page.locator('#record-form [name="title"]').fill(title);
  await page.locator('#record-form [name="content"]').fill('通过真实 Chrome 页面创建并持久化的验收记录。');
  await page.locator('#record-form button[type="submit"]').click();
  await page.locator('td').filter({ hasText: title }).waitFor(); results.push('business-create');
  await capture({ path: screenshotRoot + '/business.png', fullPage: true });
  await page.locator('[data-filter-form="business"] select[name="department"]').selectOption('dept-finance');
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length === 1 && document.querySelector('tbody')?.textContent.includes('CUS-003'));
  await page.locator('[data-action="reset-filters"][data-page="business"]').click();
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length >= 4); results.push('business-filter');

  await page.locator('.nav-item[data-route="interfaces"]').click();
  await page.locator('.interface-card').first().waitFor();
  const initialInterfaceCount = await page.locator('.interface-card').count();
  await assert(page.locator('.service-tree-root').count().then(count => count >= 4), 'Expected service tree with all services and three service roots');
  await page.locator('[data-action="select-module"][data-id="module-asset"]').click();
  await page.locator('.interface-branch-head').filter({ hasText: '资产与适配器' }).waitFor();
  await page.locator('[data-action="select-service"][data-id="service-core"]').click();
  await page.locator('[data-filter-form="interfaces"] input[type="search"]').fill('customer.delete');
  await page.locator('[data-filter-form="interfaces"] button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelectorAll('.interface-card').length === 1 && document.querySelector('.interface-card')?.textContent.includes('customer.delete'));
  await page.locator('[data-action="reset-filters"][data-page="interfaces"]').click();
  await page.waitForFunction((count) => document.querySelectorAll('.interface-card').length === count, initialInterfaceCount); results.push('interface-filter');
  await page.locator('[data-action="select-service"][data-id="all"]').click();
  await page.locator('.interface-module-card').first().waitFor();
  const allServiceGroupTitles = new Set();
  for (let pageNumber = 1; pageNumber <= 10; pageNumber++) {
    for (const title of await page.locator('.interface-module-card h3').allTextContents()) allServiceGroupTitles.add(title);
    const next = page.locator(`[data-action="list-page"][data-list="interfaces"][data-page="${pageNumber + 1}"]`);
    if (!await next.count() || await next.isDisabled()) break;
    await next.click();
    await page.waitForFunction(expected => document.querySelector('.list-pagination')?.textContent.includes(`第 ${expected} /`), pageNumber + 1);
  }
  const interfaceServiceIds = new Set(loaded.bootstrap.interfaces.map(item => item.serviceId));
  for (const service of loaded.bootstrap.services.filter(item => interfaceServiceIds.has(item.id))) await assert(allServiceGroupTitles.has(service.name), `All-services view should include ${service.name}; actual groups: ${JSON.stringify([...allServiceGroupTitles])}`);
  await assert(!allServiceGroupTitles.has('客户业务'), 'All-services view must not split again by module');
  await capture({ path: screenshotRoot + '/interface-all-services.png', fullPage: true }); results.push('all-services-grouping');

  await page.locator('[data-action="interface-detail"]').first().click();
  await page.locator('#modal[open]').waitFor();
  await capture({ path: screenshotRoot + '/interface-detail.png', fullPage: true }); results.push('interface-detail-modal');
  await page.locator('#modal [data-action="close-modal"]').first().click();

  await page.locator('[data-action="edit-interface"]').first().click();
  await page.locator('#interface-form').waitFor();
  await assert(page.locator('#interface-form .generated-code-field code').innerText().then(async value => value === await page.locator('#interface-form').getAttribute('data-code')), 'Capability code should be immutable during editing');
  await assert(page.locator('#interface-form [name="code"]').count().then(count => count === 0), 'Capability code must not be editable through a form input');
  await page.locator('#interface-form [name="name"]').fill('资产新增接口 · 已编辑');
  await page.locator('#interface-service').selectOption('service-legacy');
  await page.locator('#interface-module').selectOption('module-general');
  await page.screenshot({ path: screenshotRoot + '/interface-edit.png', fullPage: true });
  await page.locator('#interface-form button[type="submit"]').click();
  await page.locator('[data-action="select-service"][data-id="service-legacy"]').click();
  await page.waitForFunction(() => document.querySelector('.interface-card-grid')?.textContent.includes('资产新增接口 · 已编辑')); results.push('interface-edit');

  await page.locator('[data-action="manage-services"]').first().click();
  const uiServiceCode = `ui-service-${Date.now()}`;
  await page.locator('#service-form [name="code"]').fill(uiServiceCode);
  await page.locator('#service-form [name="name"]').fill('界面测试服务');
  await page.locator('#service-form button[type="submit"]').click();
  await page.locator('.interface-branch-head').filter({ hasText: '界面测试服务' }).waitFor();

  await page.locator('[data-action="manage-services"]').first().click();
  const uiModuleCode = `ui-module-${Date.now()}`;
  await page.locator('#module-form [name="serviceId"]').selectOption(`service-${uiServiceCode}`);
  await page.locator('#module-form [name="code"]').fill(uiModuleCode);
  await page.locator('#module-form [name="name"]').fill('界面测试模块');
  await page.locator('#module-form button[type="submit"]').click();
  await page.locator('.interface-branch-head').filter({ hasText: '界面测试模块' }).waitFor(); results.push('service-module-hierarchy');
  await page.locator('[data-action="select-service"][data-id="service-core"]').click();

  const importResource = `ui-import-${Date.now()}`;
  const importDocument = JSON.stringify({ openapi: '3.0.0', info: { title: 'Browser import', version: '1.0.0' }, servers: [{ url: 'http://127.0.0.1:9001' }], paths: { [`/${importResource}`]: { get: { summary: 'Browser query', responses: { 200: { description: 'OK' } } }, post: { summary: 'Browser create', responses: { 201: { description: 'Created' } } } } } });
  await page.locator('[data-action="import-interfaces"]').click();
  await page.locator('#import-content').fill(importDocument);
  await page.locator('#interface-import-form button[type="submit"]').click();
  await page.locator('.import-candidate').first().waitFor();
  await assert(page.locator('.import-candidate').count().then(count => count === 2), 'Expected two parsed import candidates');
  await capture({ path: screenshotRoot + '/interface-import-preview.png', fullPage: true });
  await page.locator('[data-action="commit-import"]').click();
  await page.waitForFunction(code => document.querySelector('.interface-card-grid')?.textContent.includes(code), `${importResource}.read`); results.push('interface-import');

  const serviceImportCode = `ui-service-import-${Date.now()}`;
  const serviceImportResource = `ui-scope-${Date.now()}`;
  await page.locator('[data-action="import-interfaces"]').click();
  await page.locator('[name="importMode"][value="service"]').check();
  await page.locator('#import-service').selectOption('new');
  await page.locator('#new-service-fields [name="newServiceCode"]').fill(serviceImportCode);
  await page.locator('#new-service-fields [name="newServiceName"]').fill('界面导入服务');
  const serviceImportDocument = JSON.stringify({ openapi: '3.0.0', info: { title: 'Service import', version: '1.0.0' }, servers: [{ url: 'http://127.0.0.1:9001' }], paths: { [`/${serviceImportResource}`]: { get: { summary: 'Service scoped query', responses: { 200: { description: 'OK' } } } } } });
  await page.locator('#import-content').fill(serviceImportDocument);
  await page.locator('#interface-import-form button[type="submit"]').click();
  await page.locator('.import-candidate').first().waitFor();
  await capture({ path: screenshotRoot + '/service-import-scope.png', fullPage: true });
  await page.locator('[data-action="commit-import"]').click();
  await page.locator('.interface-branch-head').filter({ hasText: '界面导入服务' }).waitFor();
  await assert(page.locator('.service-tree').textContent().then(text => text.includes('界面导入服务')), 'Newly imported service missing from service tree'); results.push('service-import-mode');

  await page.locator('.nav-item[data-route="baseData"]').click();
  await page.locator('h1').filter({ hasText: '基础信息' }).waitFor();
  await capture({ path: screenshotRoot + '/base-data.png', fullPage: true });
  const uiTypeCode = `ui-type-${Date.now()}`;
  await page.locator('[data-action="new-base-data"]').click();
  await page.locator('#base-data-form [name="code"]').fill(uiTypeCode);
  await page.locator('#base-data-form [name="name"]').fill('界面自定义业务类型');
  await page.locator('#base-data-form [name="description"]').fill('由管理员在基础信息页新增，用于验证统一下拉选项。');
  await page.locator('#base-data-form button[type="submit"]').click();
  await page.waitForFunction(code => document.querySelector('tbody')?.textContent.includes(code), uiTypeCode);
  await page.locator('#base-category-select').selectOption('risk_level');
  await page.locator('[data-action="new-base-data"]').click();
  const uiRiskCode = `R${Date.now().toString().slice(-6)}`;
  await page.locator('#base-data-form [name="code"]').fill(uiRiskCode);
  await page.locator('#base-data-form [name="name"]').fill('界面自定义风险');
  await page.locator('#base-data-form button[type="submit"]').click();
  await page.waitForFunction(code => document.querySelector('tbody')?.textContent.includes(code), uiRiskCode); results.push('base-data-crud');
  await page.locator('.nav-item[data-route="interfaces"]').click();
  await page.locator('[data-filter-form="interfaces"] select[name="resourceType"]').waitFor();
  await assert(page.locator('[data-filter-form="interfaces"] select[name="resourceType"]').textContent().then(text => text.includes('界面自定义业务类型')), 'Custom business type missing from interface filter');
  await assert(page.locator('[data-filter-form="interfaces"] select[name="risk"]').textContent().then(text => text.includes('界面自定义风险')), 'Custom risk missing from interface filter');
  await page.locator('[data-action="new-interface"]').click();
  await assert(page.locator('#interface-form [name="resourceType"]').textContent().then(text => text.includes('界面自定义业务类型')), 'Custom business type missing from registration form');
  await assert(page.locator('#interface-form [name="risk"]').textContent().then(text => text.includes('界面自定义风险')), 'Custom risk missing from registration form');
  await page.locator('#modal [data-action="close-modal"]').first().click(); results.push('base-data-options');

  await page.locator('.nav-item[data-route="business"]').click();
  await page.locator('#business-type-select').selectOption(uiTypeCode);
  await page.locator('.empty-state').filter({ hasText: '尚未登记查询接口' }).waitFor();
  await page.locator('[data-action="register-capability"][data-capability="read"]').click();
  await assert(page.locator('#interface-form').getAttribute('data-code').then(value => value === `${uiTypeCode}.read`), 'Capability registration was not prefilled correctly');
  await page.locator('#modal [data-action="close-modal"]').first().click(); results.push('business-capability-guidance');

  await page.locator('.nav-item[data-route="middleware"]').click();
  await page.locator('.middleware-card').first().waitFor();
  await assert(page.locator('.middleware-card').count().then(count => count === 8), 'Expected eight middleware cards');
  await capture({ path: screenshotRoot + '/middleware.png', fullPage: true }); results.push('middleware');
  await assert(!await page.locator('.config-grid').count(), 'Inline configuration panel should be removed');
  await page.locator('[data-filter-form="middleware"] select[name="provider"]').selectOption('sqlite');
  await page.waitForFunction(() => document.querySelectorAll('.middleware-card-button').length === 2);
  await page.locator('[data-action="reset-filters"][data-page="middleware"]').click();
  await page.waitForFunction(() => document.querySelectorAll('.middleware-card-button').length === 8); results.push('middleware-filter');
  await page.locator('.middleware-card-button[data-tab="database"]').click();
  await page.locator('#modal[open]').waitFor();
  await assert(page.locator('#modal-title').filter({ hasText: '数据库' }).isVisible(), 'Database configuration modal missing');
  await page.screenshot({ path: screenshotRoot + '/middleware-modal.png', fullPage: true }); results.push('middleware-config-modal');
  await page.locator('#modal [data-action="close-modal"]').last().click();

  await page.locator('.nav-item[data-route="audit"]').click();
  await page.locator('[data-filter-form="audit"] input[name="query"]').fill('AGENT_PERMISSION_DENIED');
  await page.locator('[data-filter-form="audit"] button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length >= 1 && document.querySelector('tbody')?.textContent.includes('AGENT_PERMISSION_DENIED'));
  await page.locator('[data-action="reset-filters"][data-page="audit"]').click(); results.push('audit-filter');

  await page.locator('.nav-item[data-route="guide"]').click();
  await page.locator('.setup-step-button').first().waitFor();
  await assert(page.locator('.setup-step-button').count().then(count => count === 5), 'Expected five setup steps');
  await page.locator('.setup-step-button').nth(1).click();
  await assert(page.locator('.setup-step-button').nth(1).getAttribute('class').then(value => value.includes('active')), 'Second setup step did not become active');
  await capture({ path: screenshotRoot + '/guide.png', fullPage: true }); results.push('guide-accordion');

  await page.locator('.nav-item[data-route="business"]').click();
  await page.setViewportSize({ width: 390, height: 844 });
  await page.waitForTimeout(300);
  const dimensions = await page.evaluate(() => ({ viewport: innerWidth, document: document.documentElement.scrollWidth }));
  await assert(dimensions.document <= dimensions.viewport + 1, `Horizontal overflow: ${JSON.stringify(dimensions)}`);
  await capture({ path: screenshotRoot + '/mobile-business.png', fullPage: true }); results.push('mobile-responsive');

  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.setViewportSize({ width: 1024, height: 768 });
  const landscape = await page.evaluate(() => ({ viewport: innerWidth, document: document.documentElement.scrollWidth }));
  await assert(landscape.document <= landscape.viewport + 1, `Landscape overflow: ${JSON.stringify(landscape)}`);
  results.push('landscape-reduced-motion');

  await page.setViewportSize({ width: 1440, height: 1000 });
  await page.locator('#user-trigger').click();
  await page.locator('#user-dropdown:not([hidden])').waitFor();
  await page.keyboard.press('Escape');
  await assert(page.locator('#user-dropdown').isHidden(), 'User dropdown should close on Escape');
  await assert(page.locator('#user-trigger').getAttribute('aria-expanded').then(value => value === 'false'), 'User dropdown aria-expanded should reset');
  await page.locator('#user-trigger').click();
  await page.locator('#user-dropdown:not([hidden])').waitFor();
  await page.locator('#main-content h1').first().click();
  await assert(page.locator('#user-dropdown').isHidden(), 'User dropdown should close on outside click');
  results.push('user-dropdown-keyboard');

  await page.locator('.nav-item[data-route="business"]').click();
  await page.locator('.business-quick-types [data-action="resource-type"][data-type="customer"]').click();
  await page.locator('[data-action="new-record"]').click();
  await page.locator('#record-form [name="title"]').fill('未保存草稿验证');
  await page.keyboard.press('Escape');
  await page.locator('#modal-unsaved-guard').waitFor();
  await assert(page.locator('#modal[open]').isVisible(), 'Dirty modal should stay open on Escape');
  await page.locator('#modal-unsaved-guard [data-unsaved="continue"]').click();
  await assert(page.locator('#record-form [name="title"]').inputValue().then(value => value === '未保存草稿验证'), 'Continue editing should preserve draft');
  await page.locator('#modal [data-action="close-modal"]').first().click();
  await page.locator('#modal-unsaved-guard [data-unsaved="discard"]').click();
  await page.locator('#modal').waitFor({ state: 'hidden' });
  results.push('legacy-modal-unsaved-guard');

  await page.locator('.nav-item[data-route="chat"]').click();
  await page.locator('.chat-session-item').first().waitFor();
  const chatSessionText = await page.locator('.chat-session-list').innerText();
  await assert(!chatSessionText.includes("|| '") && !chatSessionText.includes("'}") && !chatSessionText.includes('暂无会话'), `Chat session list rendered template residue: ${chatSessionText}`);
  results.push('chat-session-template');

  await page.setViewportSize({ width: 390, height: 844 });
  await page.locator('#mobile-menu').click();
  await page.locator('#sidebar.open').waitFor();
  await assert(page.locator('#sidebar-close').isVisible(), 'Mobile drawer close button should be visible');
  await assert(page.evaluate(() => document.activeElement?.id === 'sidebar-close'), 'Focus should enter mobile drawer');
  await page.keyboard.press('Escape');
  await assert(!(await page.locator('#sidebar').evaluate(node => node.classList.contains('open'))), 'Mobile drawer should close on Escape');
  await assert(page.evaluate(() => document.activeElement?.id === 'mobile-menu'), 'Focus should return to menu trigger');
  results.push('mobile-drawer-keyboard');

  await page.setViewportSize({ width: 1440, height: 900 });
  const legacyNav = page.locator('#sidebar .nav-item');
  const legacyNavCount = await legacyNav.count();
  await assert(legacyNavCount === 17, `Expected 17 legacy navigation items, found ${legacyNavCount}`);
  for (let i = 0; i < legacyNavCount; i++) {
    const box = await legacyNav.nth(i).boundingBox();
    await assert(box && box.y >= 0 && box.y + box.height <= 900, `Legacy navigation item ${i} should be visible at 1440x900: ${JSON.stringify(box)}`);
  }
  const legacyTypeScale = await page.evaluate(() => ({
    navSection: parseFloat(getComputedStyle(document.querySelector('.nav-section')).fontSize),
    tenantSmall: parseFloat(getComputedStyle(document.querySelector('.tenant-card small')).fontSize),
    userRole: parseFloat(getComputedStyle(document.querySelector('.user-trigger-copy small')).fontSize),
  }));
  await assert(legacyTypeScale.navSection >= 11, `Legacy nav section text should be >= 11px: ${JSON.stringify(legacyTypeScale)}`);
  await assert(legacyTypeScale.tenantSmall >= 12, `Legacy tenant caption should be >= 12px: ${JSON.stringify(legacyTypeScale)}`);
  await assert(legacyTypeScale.userRole >= 12, `Legacy user role caption should be >= 12px: ${JSON.stringify(legacyTypeScale)}`);
  results.push('legacy-type-scale');
  results.push('legacy-sidebar-compact');
  await page.setViewportSize({ width: 1440, height: 1000 });
  await page.locator('.nav-item[data-route="overview"]').click();
  await page.locator('#main-content h1').waitFor();
  const preservedText = (await page.locator('#main-content').innerText()).slice(0, 80);
  allowExpected503 = true;
  await page.route('**/api/overview', route => route.fulfill({ status: 503, contentType: 'application/json', body: JSON.stringify({ ok: false, error: { code: 'ERP_GATEWAY_TIMEOUT', message: 'socket hang up (upstream 10.0.0.12:8080)' } }) }));
  await page.locator('.topbar [data-action="refresh-route"]').click();
  await page.locator('#route-warning').waitFor();
  const warningText = await page.locator('#route-warning').innerText();
  await assert(!warningText.includes('10.0.0.12') && !warningText.includes('socket hang up'), `Route warning leaked internal details: ${warningText}`);
  await assert(warningText.includes('ERP 网关请求超时'), `Route warning did not use friendly message: ${warningText}`);
  await assert((await page.locator('#main-content').innerText()).includes(preservedText), 'Refresh failure should preserve existing content');
  await page.unroute('**/api/overview');
  allowExpected503 = false;
  await page.locator('#route-warning [data-action="refresh-route"]').click();
  await page.locator('#route-warning').waitFor({ state: 'hidden' });
  results.push('route-error-friendly-warning');

  console.log(JSON.stringify({ ok: errors.length === 0, results, errors }, null, 2));
  if (errors.length) process.exitCode = 1;
} catch (error) {
  console.error(error);
  await capture({ path: screenshotRoot + '/browser-failure.png', fullPage: true });
  console.log(JSON.stringify({ results, errors }, null, 2)); process.exitCode = 1;
} finally { await browser.close(); await app.close(); await new Promise(resolve => modelServer.close(resolve)); fs.rmSync(temp, { recursive: true, force: true }); }
