import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { createLegacyDemoServer } from '../../examples/legacy-server.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-integration-browser-'));
let app; let legacy; let browser;
try {
  legacy = createLegacyDemoServer(); await new Promise(resolve => legacy.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${legacy.address().port}`; const loaded = loadConfig({ databaseFile: path.join(temp, 'browser.db'), objectDirectory: path.join(temp, 'objects') });
  loaded.config.server.port = 0; loaded.config.legacy.allowedOrigins.push(origin); loaded.bootstrap = structuredClone(loaded.bootstrap); loaded.bootstrap.services.find(item => item.id === 'service-legacy').baseUrl = origin;
  for (const item of loaded.bootstrap.interfaces) if (item.integrationEnabled) item.connector.baseUrl = origin;
  app = await createApplication({ loaded, silent: true }); const address = await app.start();
  browser = await chromium.launch({ executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: true });
  const page = await browser.newPage({ viewport: { width: 1440, height: 1050 } }); const errors = [];
  page.on('pageerror', error => errors.push(error.message)); page.on('console', message => { if (message.type() === 'error' && !message.text().includes('favicon')) errors.push(message.text()); });
  await page.goto(`http://127.0.0.1:${address.port}`, { waitUntil: 'networkidle' }); await page.locator('.demo-users [data-demo-user="admin"]').click();
  await page.locator('.nav-item[data-route="serviceAuth"]').click(); await page.locator('h1').filter({ hasText: '服务认证' }).waitFor();
  await page.locator('[data-action="integration-credential"][data-id="service-legacy"]').click(); await page.locator('#integration-credential-form button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelector('.service-auth-grid')?.textContent.includes('认证正常'));
  await page.locator('.nav-item[data-route="integration"]').click(); await page.locator('h1').filter({ hasText: '集成任务' }).waitFor();
  assert.ok(!(await page.locator('#main-content').textContent()).includes('本人服务认证'));
  await page.locator('.integration-view-tabs [data-tab="catalog"]').click(); await page.locator('.integration-catalog-view').waitFor();
  assert.equal(await page.locator('.integration-capability').count(), 4);
  await page.locator('.integration-view-tabs [data-tab="task"]').click(); await page.locator('#integration-task-form').waitFor();
  await page.locator('[data-action="integration-goal-example"][data-example="summary"]').click();

  await page.locator('[data-action="preview-integration"]').click(); await page.locator('.integration-plan').waitFor();
  assert.equal(await page.locator('.integration-step-card').count(), 4);
  await page.locator('#integration-task-form button[type="submit"]').click(); await page.waitForFunction(() => document.querySelector('.integration-run-result')?.textContent.includes('34000.25'));
  assert.ok((await page.locator('.integration-run-result').textContent()).includes('订单（笔）'));
  await page.evaluate(() => document.querySelectorAll('.toast').forEach(node => node.remove()));
  fs.mkdirSync('docs/screenshots', { recursive: true }); await page.screenshot({ path: 'docs/screenshots/integration-task.png', fullPage: true });
  await page.setViewportSize({ width: 390, height: 844 }); await page.screenshot({ path: 'docs/screenshots/integration-task-mobile.png', fullPage: true });
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), 'mobile integration layout has horizontal overflow');
  await page.locator('.integration-run-result [data-action="integration-evidence"]').click(); await page.locator('#modal[open] .dag-list').waitFor();
  assert.equal(await page.locator('#modal[open] .dag-step.succeeded').count(), 4); assert.ok(!(await page.locator('#modal').textContent()).includes('admin123'));
  await page.screenshot({ path: 'docs/screenshots/integration-evidence.png', fullPage: true }); assert.deepEqual(errors, []);
  console.log('Integration browser smoke passed: authentication, DAG preview, real execution, metrics and four-step evidence.');
} finally {
  if (browser) await browser.close(); if (app) await app.close(); if (legacy) await new Promise(resolve => legacy.close(resolve)); fs.rmSync(temp, { recursive: true, force: true });
}
