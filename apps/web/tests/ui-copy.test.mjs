import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

const read = (relative) => fs.readFileSync(new URL(`../../../${relative}`, import.meta.url), 'utf8');

test('legacy interface keeps visible eyebrow and status copy in Chinese', () => {
  const html = read('apps/web/public/index.html');
  const app = read('apps/web/public/app.js');
  for (const label of ['AGENT ACCESS CONTROL', 'WELCOME BACK', '>MOONBRIDGE<']) {
    assert.ok(!html.includes(label), `index.html should not expose ${label}`);
  }
  for (const label of ['CURRENT BRANCH', 'VALIDATED PLAN', 'LIVE RESULT', 'TASK COMPOSER', 'CAPABILITY CATALOG', 'AUTO DAG', 'FAIL CLOSED', 'PERSISTED', 'DEFAULT DENY', 'LIVE BACKEND']) {
    assert.ok(!app.includes(`>${label}<`), `app.js should not render ${label} as visible text`);
  }
  assert.ok(html.includes('企业业务与 AI 权限治理'));
  assert.ok(html.includes('企业业务工作台'));
  assert.ok(app.includes('当前分支'));
  assert.ok(app.includes('执行结果'));
  assert.ok(app.includes('能力目录'));
  assert.ok(app.includes('title="AUTO DAG"'));
  assert.ok(app.includes('title="FAIL CLOSED"'));
  assert.ok(!app.includes("textContent = step.complete ? '✓'"), 'setup status should use SVG icons instead of text characters');
  assert.ok(app.includes('stateNode.innerHTML = `${icon(status[0])}'));
  assert.ok(app.includes("stateNode.setAttribute('aria-label', status[1])"));
});

test('native console avoids English section eyebrows and exposes login polish copy', () => {
  for (const path of ['apps/console/enterprise.tsx', 'apps/console/RemoteScan.tsx', 'apps/console/ScanImport.tsx']) {
    const source = read(path);
    assert.doesNotMatch(source, /(CONTRACT INVOCATION|EXECUTION DETAIL|CONTROLLED REMOTE CONNECTOR|SOURCE DETAIL|PARSED SERVICE)/, `${path} should not expose English section eyebrows`);
  }
  const elements = read('apps/console/elements.tsx');
  assert.ok(elements.includes('演示环境'));
  assert.ok(!elements.includes('Native · 本地演示'));
  assert.ok(elements.includes('VITE_SSO_LOGIN_URL'));
  assert.ok(elements.includes('前往统一身份认证登录'));
  assert.ok(elements.includes('取消'));
});

test('SSO login entry is documented and wired through build configuration', () => {
  for (const path of ['Dockerfile', 'deploy/Dockerfile', 'deploy/compose.yaml', 'deploy/.env.example', 'deploy/README.md']) {
    assert.ok(read(path).includes('VITE_SSO_LOGIN_URL'), `${path} should document or pass VITE_SSO_LOGIN_URL`);
  }
});
