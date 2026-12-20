import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-operations-browser-'));
let app; let browser;
try {
  const loaded = loadConfig({ databaseFile: path.join(temp, 'browser.db'), objectDirectory: path.join(temp, 'objects') });
  loaded.config.server.port = 0;
  app = await createApplication({ loaded, silent: true }); const address = await app.start();
  browser = await chromium.launch({ executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: true });
  const page = await browser.newPage({ viewport: { width: 1440, height: 1050 } }); const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  page.on('console', message => { if (message.type() === 'error' && !message.text().includes('favicon')) errors.push(message.text()); });
  page.on('dialog', dialog => dialog.accept());
  await page.goto(`http://127.0.0.1:${address.port}`, { waitUntil: 'networkidle' });
  await page.locator('.demo-users [data-demo-user="admin"]').click();
  await page.locator('.nav-item[data-route="operations"]').click();
  await page.locator('h1').filter({ hasText: '写操作中心' }).waitFor();
  await page.locator('[data-action="operation-new"]').click();
  await page.locator('#operation-dry-run-form select[name="interfaceCode"]').selectOption('customer.delete');
  await page.locator('#operation-dry-run-form textarea[name="input"]').fill(JSON.stringify({ id: 'CUS-001', expectedVersion: 1 }));
  await page.locator('#operation-dry-run-form button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelector('#modal')?.textContent.includes('APPROVAL_PENDING'));
  assert.equal((await app.store.record('CUS-001')).deleted_at, null);
  await page.locator('#modal [data-action="operation-approve"]').click();
  await page.waitForFunction(() => document.querySelector('#modal')?.textContent.includes('APPROVED'));
  await page.locator('#modal [data-action="operation-commit"]').click();
  await page.waitForFunction(() => document.querySelector('#modal')?.textContent.includes('SUCCEEDED'));
  const record = await app.store.record('CUS-001'); assert.equal(record.status, 'deleted'); assert.equal(record.version, 2);
  fs.mkdirSync('docs/screenshots', { recursive: true }); await page.screenshot({ path: 'docs/screenshots/write-operation-succeeded.png', fullPage: true });
  assert.deepEqual(errors, []);
  console.log('Operations browser smoke passed: Dry Run, approval, Commit and successful evidence.');
} finally {
  if (browser) await browser.close(); if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true });
}
