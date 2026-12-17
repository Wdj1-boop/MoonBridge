import fs from 'node:fs';
import { chromium } from 'playwright';

fs.mkdirSync('docs/screenshots', { recursive: true });

const browser = await chromium.launch({ executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: true });
const page = await browser.newPage({ viewport: { width: 1440, height: 1000 }, deviceScaleFactor: 1 });
const errors = [];
page.on('pageerror', error => errors.push(`pageerror: ${error.message}`));
page.on('console', message => { if (message.type() === 'error' && !message.text().includes('favicon')) errors.push(`console: ${message.text()}`); });
const assert = async (condition, message) => { if (!await condition) throw new Error(message); };
const results = [];
async function capture(options) {
  await page.evaluate(() => document.querySelectorAll('.toast').forEach(node => node.remove()));
  await page.screenshot(options);
}
try {
  await page.goto('http://127.0.0.1:3210', { waitUntil: 'networkidle' });
  await assert(page.locator('h1').filter({ hasText: '让每一次 Agent 调用' }).isVisible(), 'Login hero missing');
  await capture({ path: 'docs/screenshots/login.png', fullPage: true }); results.push('login');

  await page.locator('.demo-users [data-demo-user="admin"]').click();
  await page.locator('h1').filter({ hasText: '欢迎回来' }).waitFor();
  await capture({ path: 'docs/screenshots/overview.png', fullPage: true }); results.push('overview');

  await page.locator('[data-action="run-scenario"][data-scenario="delete-check"]').click();
  await page.locator('h1').filter({ hasText: 'Agent 协作' }).waitFor();
  await page.waitForFunction(() => document.querySelector('#run-detail')?.textContent.includes('部分拦截'), null, { timeout: 15000 });
  await capture({ path: 'docs/screenshots/agent-denied.png', fullPage: true }); results.push('agent-denied');
  await page.locator('#modal [data-action="close-modal"]').first().click();
  await page.locator('[data-action="agent-view"][data-view="registry"]').click();
  await page.locator('.agent-summary-card').first().waitFor();
  await capture({ path: 'docs/screenshots/agents-registry.png', fullPage: true }); results.push('agent-registry');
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
  await page.locator('#agent-execution-provider').selectOption('openai-compatible');
  await page.waitForFunction(() => document.querySelector('#agent-execution-model')?.textContent.includes('deepseek-r1:14b'));
  await page.locator('#agent-execution-model').selectOption('deepseek-r1:14b');
  await page.screenshot({ path: 'docs/screenshots/agent-model-registration.png', fullPage: true });
  await page.locator('#agent-form button[type="submit"]').click();
  await page.waitForFunction((agentId) => document.querySelector('.agent-registry-grid')?.textContent.includes(agentId), uiAgentId);
  await assert(page.locator('.agent-registry-grid').textContent().then(text => text.includes('deepseek-r1:14b')), 'Registered remote model is not visible on Agent card'); results.push('agent-model-registration');
  await page.locator('[data-action="new-task"]').click();
  await page.locator('#run-form').waitFor();
  await page.locator('[data-action="select-template"][data-template="single"]').click();
  await page.locator('#run-form textarea[name="task"]').waitFor();
  await capture({ path: 'docs/screenshots/task-launcher.png', fullPage: true }); results.push('task-launcher-modal');
  await page.locator('#modal [data-action="close-modal"]').first().click();
  await page.locator('[data-action="agent-view"][data-view="runs"]').click();
  await page.locator('[data-filter-form="runs"] select[name="status"]').selectOption('completed_with_denials');
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length >= 1 && document.querySelector('tbody')?.textContent.includes('部分拦截'));
  await page.locator('[data-action="reset-filters"][data-page="runs"]').click(); results.push('run-filter');

  await page.locator('.nav-item[data-route="permissions"]').click();
  await page.locator('[data-action="permission-page"][data-page="2"]').click();
  await page.waitForFunction(() => document.querySelector('.pagination')?.textContent.includes('第 2 / 2 页'));
  await capture({ path: 'docs/screenshots/permissions-page.png', fullPage: true }); results.push('permission-pagination');
  await page.locator('[data-filter-form="permissions"] input[type="search"]').fill('customer.delete');
  await page.locator('[data-filter-form="permissions"] button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelectorAll('.permission-rules .rule-row').length === 1);
  await page.locator('[data-action="reset-filters"][data-page="permissions"]').click();
  await page.waitForFunction(() => document.querySelectorAll('.permission-rules .rule-row').length === 8); results.push('permission-filter');
  await page.locator('[data-action="open-evaluator"]').click();
  await page.locator('#evaluator-form button[type="submit"]').click();
  await page.locator('#evaluator-result .decision-banner.deny').waitFor();
  await capture({ path: 'docs/screenshots/permissions.png', fullPage: true }); results.push('permission-evaluator');
  await page.locator('#modal [data-action="close-modal"]').first().click();

  await page.locator('.nav-item[data-route="business"]').click();
  await page.locator('[data-action="new-record"]').click();
  const title = `浏览器验收客户 ${Date.now()}`;
  await page.locator('#record-form [name="title"]').fill(title);
  await page.locator('#record-form [name="content"]').fill('通过真实 Chrome 页面创建并持久化的验收记录。');
  await page.locator('#record-form button[type="submit"]').click();
  await page.locator('td').filter({ hasText: title }).waitFor(); results.push('business-create');
  await capture({ path: 'docs/screenshots/business.png', fullPage: true });
  await page.locator('[data-filter-form="business"] select[name="department"]').selectOption('dept-finance');
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length === 1 && document.querySelector('tbody')?.textContent.includes('CUS-003'));
  await page.locator('[data-action="reset-filters"][data-page="business"]').click();
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length >= 4); results.push('business-filter');

  await page.locator('.nav-item[data-route="interfaces"]').click();
  await page.locator('[data-filter-form="interfaces"] input[type="search"]').fill('customer.delete');
  await page.locator('[data-filter-form="interfaces"] button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length === 1 && document.querySelector('tbody')?.textContent.includes('customer.delete'));
  await page.locator('[data-action="reset-filters"][data-page="interfaces"]').click();
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length >= 10); results.push('interface-filter');
  await page.locator('[data-action="interface-detail"]').first().click();
  await page.locator('#modal[open]').waitFor();
  await capture({ path: 'docs/screenshots/interface-detail.png', fullPage: true }); results.push('interface-detail-modal');
  await page.locator('#modal [data-action="close-modal"]').first().click();

  await page.locator('.nav-item[data-route="middleware"]').click();
  await page.locator('.middleware-card').first().waitFor();
  await assert(page.locator('.middleware-card').count().then(count => count === 8), 'Expected eight middleware cards');
  await capture({ path: 'docs/screenshots/middleware.png', fullPage: true }); results.push('middleware');
  await assert(!await page.locator('.config-grid').count(), 'Inline configuration panel should be removed');
  await page.locator('[data-filter-form="middleware"] select[name="provider"]').selectOption('sqlite');
  await page.waitForFunction(() => document.querySelectorAll('.middleware-card-button').length === 2);
  await page.locator('[data-action="reset-filters"][data-page="middleware"]').click();
  await page.waitForFunction(() => document.querySelectorAll('.middleware-card-button').length === 8); results.push('middleware-filter');
  await page.locator('.middleware-card-button[data-tab="database"]').click();
  await page.locator('#modal[open]').waitFor();
  await assert(page.locator('#modal-title').filter({ hasText: '数据库' }).isVisible(), 'Database configuration modal missing');
  await page.screenshot({ path: 'docs/screenshots/middleware-modal.png', fullPage: true }); results.push('middleware-config-modal');
  await page.locator('#modal [data-action="close-modal"]').last().click();

  await page.locator('.nav-item[data-route="audit"]').click();
  await page.locator('[data-filter-form="audit"] input[type="search"]').fill('AGENT_PERMISSION_DENIED');
  await page.locator('[data-filter-form="audit"] button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelectorAll('tbody tr').length >= 1 && document.querySelector('tbody')?.textContent.includes('AGENT_PERMISSION_DENIED'));
  await page.locator('[data-action="reset-filters"][data-page="audit"]').click(); results.push('audit-filter');

  await page.locator('.nav-item[data-route="guide"]').click();
  await page.locator('h1').filter({ hasText: '接入与配置指南' }).waitFor();
  await assert(page.locator('.guide-accordion').count().then(count => count === 5), 'Expected five accordion steps');
  await page.locator('.guide-accordion summary').nth(1).click();
  await assert(page.locator('.guide-accordion').nth(1).getAttribute('open').then(value => value !== null), 'Second guide step did not expand');
  await capture({ path: 'docs/screenshots/guide.png', fullPage: true }); results.push('guide-accordion');

  await page.locator('.nav-item[data-route="business"]').click();
  await page.setViewportSize({ width: 390, height: 844 });
  await page.waitForTimeout(300);
  const dimensions = await page.evaluate(() => ({ viewport: innerWidth, document: document.documentElement.scrollWidth }));
  await assert(dimensions.document <= dimensions.viewport + 1, `Horizontal overflow: ${JSON.stringify(dimensions)}`);
  await capture({ path: 'docs/screenshots/mobile-business.png', fullPage: true }); results.push('mobile-responsive');

  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.setViewportSize({ width: 1024, height: 768 });
  const landscape = await page.evaluate(() => ({ viewport: innerWidth, document: document.documentElement.scrollWidth }));
  await assert(landscape.document <= landscape.viewport + 1, `Landscape overflow: ${JSON.stringify(landscape)}`);
  results.push('landscape-reduced-motion');

  console.log(JSON.stringify({ ok: errors.length === 0, results, errors }, null, 2));
  if (errors.length) process.exitCode = 1;
} catch (error) {
  console.error(error);
  await capture({ path: 'docs/screenshots/browser-failure.png', fullPage: true });
  console.log(JSON.stringify({ results, errors }, null, 2)); process.exitCode = 1;
} finally { await browser.close(); }
