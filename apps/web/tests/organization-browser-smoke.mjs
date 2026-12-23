import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-organization-browser-'));
let app; let browser;
try {
  const loaded = loadConfig({ databaseFile: path.join(temp, 'browser.db'), objectDirectory: path.join(temp, 'objects') }); loaded.config.server.port = 0;
  app = await createApplication({ loaded, silent: true }); const address = await app.start();
  browser = await chromium.launch({ executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: true });
  const page = await browser.newPage({ viewport: { width: 1500, height: 1100 } }); const errors = [];
  page.on('pageerror', error => errors.push(error.message)); page.on('console', message => { if (message.type() === 'error' && !message.text().includes('favicon')) errors.push(message.text()); });
  await page.goto(`http://127.0.0.1:${address.port}`, { waitUntil: 'networkidle' }); await page.locator('.demo-users [data-demo-user="admin"]').click();
  await page.locator('.nav-item[data-route="organization"]').click(); await page.locator('h1').filter({ hasText: '组织与成员' }).waitFor();
  await page.locator('[data-action="org-create"]').first().click(); assert.equal(await page.locator('#org-inline-form select[name="parentId"]').inputValue(), 'dept-root');
  assert.equal(await page.locator('#org-inline-form select[name="orgType"]').inputValue(), 'company');
  await page.locator('#org-inline-form select[name="orgType"]').selectOption('team');
  await page.locator('#org-inline-form input[name="name"]').fill('浏览器测试团队'); await page.locator('#org-inline-form button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelector('#main-content')?.textContent.includes('浏览器测试团队'));
  const org = await app.store.get('SELECT * FROM departments WHERE name=?', ['浏览器测试团队']);
  await page.locator('[data-action="org-create"]').click(); assert.equal(await page.locator('#org-inline-form select[name="parentId"]').inputValue(), org.id);
  assert.equal(await page.locator('#org-inline-form select[name="orgType"]').inputValue(), 'team');
  await page.locator('[data-action="org-editor-cancel"]').first().click();
  await page.locator('#org-type-filter').selectOption('team'); assert.ok((await page.locator('#org-tree-nodes').textContent()).includes('浏览器测试团队'));
  assert.ok(!(await page.locator('#org-tree-nodes').textContent()).includes('客户运营部'));
  await page.locator('#org-type-filter').selectOption('all');

  await page.locator('[data-action="org-position-create"]').click(); await page.locator('#org-position-form input[name="code"]').fill('browser-reader'); await page.locator('#org-position-form input[name="name"]').fill('浏览器查询岗'); await page.locator('#org-position-form select[name="departmentId"]').selectOption(org.id); await page.locator('#org-position-form button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelector('#main-content')?.textContent.includes('浏览器查询岗'));
  const position = await app.store.get('SELECT * FROM positions WHERE code=?', ['browser-reader']);
  await page.locator('[data-action="org-position-role"]').click(); await page.locator('#org-position-role-form select[name="positionId"]').selectOption(position.id); await page.locator('#org-position-role-form select[name="roleId"]').selectOption('role-auditor'); await page.locator('#org-position-role-form button[type="submit"]').click();
  await page.locator('[data-action="org-position-role"]').click(); await page.locator('#org-position-role-form select[name="positionId"]').selectOption(position.id); await page.locator('#org-position-role-form select[name="roleId"]').selectOption('role-auditor'); await page.locator('#org-position-role-form button[type="submit"]').click();
  await page.waitForFunction(() => !document.querySelector('#modal')?.open);
  assert.equal(Number((await app.store.get('SELECT COUNT(*) AS count FROM position_roles WHERE position_id=? AND role_id=?', [position.id, 'role-auditor'])).count), 1);
  await page.waitForFunction(() => !document.querySelector('#modal')?.open);
  await page.locator('[data-action="org-assign"]').click(); await page.locator('#org-assignment-form select[name="userId"]').selectOption('user-sales-member'); await page.locator('#org-assignment-form select[name="departmentId"]').selectOption(org.id); await page.locator('#org-assignment-form select[name="positionId"]').selectOption(position.id); await page.locator('#org-assignment-form button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelector('#main-content')?.textContent.includes('陈曦'));
  await page.locator('[data-action="org-batch-grant"]').first().click(); await page.locator('#org-batch-grant-form select[name="roleId"]').selectOption('role-auditor'); await page.locator('#org-batch-grant-form select[name="scopeId"]').selectOption(org.id); await page.locator('#org-batch-grant-form button[type="submit"]').click();
  await page.waitForFunction(() => !document.querySelector('#modal')?.open);
  await page.locator(`[data-action="org-edit"][data-id="${org.id}"]`).first().click(); await page.evaluate(() => document.querySelectorAll('.toast').forEach(node => node.remove())); fs.mkdirSync('docs/screenshots', { recursive: true }); await page.screenshot({ path: 'docs/screenshots/organization-inline-editor.png', fullPage: true });
  await page.locator('#org-inline-form select[name="parentId"]').selectOption('dept-sales'); await page.locator('#org-inline-form button[type="submit"]').click();
  await page.waitForFunction(() => !document.querySelector('#modal')?.open);
  await page.locator(`[data-action="org-edit"][data-id="${org.id}"]`).first().click(); await page.locator('#org-inline-name').fill('浏览器测试团队·已修改'); await page.locator('#org-inline-form button[type="submit"]').click();
  await page.waitForFunction(() => document.querySelector('.org-identity h2')?.textContent.includes('已修改'));
  const edited = await app.store.department(org.id); assert.equal(edited.name, '浏览器测试团队·已修改'); assert.equal(edited.version, 3);
  const moved = await app.store.department(org.id); assert.equal(moved.parent_id, 'dept-sales'); assert.equal(moved.version, 3);
  const effective = await app.industrial.effective('user-sales-member'); assert.ok(effective.assignments.some(item => item.source === 'position' && item.role_id === 'role-auditor')); assert.ok(effective.assignments.some(item => item.role_id === 'role-auditor' && !item.source));
  await page.locator('#org-tree-search').fill('客户运营');
  await page.waitForFunction(() => document.querySelector('#org-tree-nodes')?.textContent.includes('客户运营部'));
  assert.ok(!(await page.locator('#org-tree-nodes').textContent()).includes('浏览器测试团队'));
  await page.locator('#org-tree-search').fill('');
  await page.locator('[data-action="org-toggle"][data-id="dept-root"]').click();
  assert.ok(!(await page.locator('#org-tree-nodes').textContent()).includes('客户运营部'));
  await page.locator('[data-action="org-toggle"][data-id="dept-root"]').click();
  await page.locator('.org-tree-node[data-id="dept-sales"]').click();
  assert.ok((await page.locator('.org-identity h2').textContent()).includes('客户运营部'));
  const touchMetrics = await page.evaluate(() => {
    const action = document.querySelector('.org-node-actions button');
    const navLabel = document.querySelector('.nav-section');
    const meta = document.querySelector('.sidebar-meta');
    return {
      actionWidth: action ? action.getBoundingClientRect().width : 0,
      navFont: navLabel ? parseFloat(getComputedStyle(navLabel).fontSize) : 0,
      metaFont: meta ? parseFloat(getComputedStyle(meta).fontSize) : 0,
    };
  });
  assert.ok(touchMetrics.actionWidth >= 32, `Organization tree action should be at least 32px, got ${touchMetrics.actionWidth}`);
  assert.ok(touchMetrics.navFont >= 11, `Sidebar section label should be at least 11px, got ${touchMetrics.navFont}`);
  assert.ok(touchMetrics.metaFont >= 11, `Sidebar meta should be at least 11px, got ${touchMetrics.metaFont}`);
  await page.locator('.org-workspace-tabs [data-action="org-tab"][data-tab="permissions"]').click(); await page.waitForFunction(() => document.querySelector('.org-workspace-content')?.textContent.includes('角色接口与数据权限'));
  await page.locator('.org-workspace-tabs [data-action="org-tab"][data-tab="approvals"]').click(); await page.waitForFunction(() => document.querySelector('.org-workspace-content')?.textContent.includes('所有变更都已处理'));
  await page.locator('[data-action="org-effective-open"]').click(); await page.waitForFunction(() => document.querySelector('#modal[open]')?.textContent.includes('角色来源'));
  await page.locator('#modal [data-action="close-modal"]').first().click();
  await page.locator('#org-tree-search').fill('浏览器测试团队'); await page.locator('.org-tree-node').last().click();
  await page.locator('.org-workspace-tabs [data-action="org-tab"][data-tab="overview"]').click();
  assert.equal(await page.locator('.nav-item[data-route="iam"]').count(), 0);
  await page.locator('.org-workspace-tabs [data-route="iam"]').click(); await page.locator('h1').filter({ hasText: '角色与成员' }).waitFor();
  await page.locator('.nav-item[data-route="organization"]').click(); await page.locator('h1').filter({ hasText: '组织与成员' }).waitFor();
  await page.evaluate(() => document.querySelectorAll('.toast').forEach(node => node.remove()));
  fs.mkdirSync('docs/screenshots', { recursive: true }); await page.screenshot({ path: 'docs/screenshots/organization-iam.png', fullPage: true });
  await page.setViewportSize({ width: 390, height: 844 }); await page.screenshot({ path: 'docs/screenshots/organization-iam-mobile.png', fullPage: true });
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), 'mobile layout has horizontal overflow');
  assert.deepEqual(errors, []);
  console.log('Organization browser smoke passed: org, position, cross-department membership, batch grant and move.');
} finally { if (browser) await browser.close(); if (app) await app.close(); fs.rmSync(temp, { recursive: true, force: true }); }
