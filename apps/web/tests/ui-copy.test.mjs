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
  assert.ok(!app.includes('>STEP '), 'guide step label should be localized');
  assert.ok(app.includes('>步骤 ${String(index + 1)'), 'guide step label should use Chinese copy');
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
  assert.ok(elements.includes('url.protocol !== "http:" && url.protocol !== "https:"'), 'SSO URL should reject non-http(s) protocols');
  assert.ok(elements.includes('rel="noreferrer"'));
  const uiCss = read('apps/console/ui.css');
  assert.ok(uiCss.includes('a.primary'), 'SSO anchor should share primary button styling');
  assert.ok(uiCss.includes('.sso-entry { display: inline-flex; align-items: center; justify-content: center; gap: 8px; padding: 8px 13px; border: 1px solid transparent; border-radius: 9px; text-decoration: none; }'));
});

test('SSO login entry is documented and wired through build configuration', () => {
  for (const path of ['Dockerfile', 'deploy/Dockerfile', 'deploy/compose.yaml', 'deploy/.env.example', 'deploy/README.md']) {
    assert.ok(read(path).includes('VITE_SSO_LOGIN_URL'), `${path} should document or pass VITE_SSO_LOGIN_URL`);
  }
});

test('legacy chat composer has accessible name and worker error codes are localized', () => {
  const app = read('apps/web/public/app.js');
  assert.ok(app.includes('<textarea name="content" required aria-label="会话消息内容"'));
  const model = read('apps/console/model.ts');
  for (const code of ['REMOTE_WORKER_TIMEOUT', 'REMOTE_WORKER_UNAVAILABLE', 'T100_METADATA_LIMIT', 'T100_URL_INVALID', 'T100_CONNECTION_PARAMETER_INVALID']) {
    assert.ok(model.includes(`  ${code}:`), `model.ts should map ${code}`);
  }
  assert.ok(model.includes('const code = k.split(":")[0]'));
});

test('remote scan and worker error codes are localized in both consoles', () => {
  const model = read('apps/console/model.ts');
  const app = read('apps/web/public/app.js');
  const codes = [
    'GIT_SSH_KEY_REQUIRED', 'REMOTE_REF_INVALID', 'REMOTE_ROOT_NOT_FOUND', 'T100_ENDPOINT_INVALID',
    'REMOTE_WORKER_RESPONSE_LIMIT', 'REMOTE_WORKER_BODY_INVALID', 'REMOTE_WORKER_BODY_LIMIT',
    'REMOTE_WORKER_UNAUTHORIZED', 'REMOTE_WORKER_METHOD_NOT_ALLOWED', 'REMOTE_WORKER_NOT_FOUND',
    'REMOTE_CONFIG_EXISTS', 'REMOTE_RULE_LIMIT', 'REMOTE_CREDENTIAL_LIMIT', 'REMOTE_RESULT_NOT_FOUND',
    'REMOTE_RESULT_ACTION_INVALID', 'IMPORT_DESCRIPTION_LIMIT',
  ];
  for (const code of codes) {
    assert.ok(model.includes(`  ${code}:`), `model.ts should map ${code}`);
    assert.ok(app.includes(`  ${code}:`), `app.js should map ${code}`);
  }
  assert.ok(model.includes('code.startsWith("T100_HTTP_")'), 'model.ts should localize T100 HTTP status codes');
  assert.ok(app.includes('/^T100_HTTP_/'), 'app.js should localize T100 HTTP status codes');
});

test('remote scan WSDL placeholder matches the https endpoint contract', () => {
  const remoteScan = read('apps/console/RemoteScan.tsx');
  assert.ok(remoteScan.includes('https://erp.example.com/service'));
  assert.ok(!remoteScan.includes('service?wsdl'), 'WSDL endpoint placeholder must not include a query string');
});

test('minimum legible type scale is enforced in both consoles', () => {
  const effectiveFontSize = (css, selector) => {
    let found = null;
    for (const chunk of css.split('}')) {
      const brace = chunk.lastIndexOf('{');
      if (brace < 0) continue;
      const head = chunk.slice(0, brace);
      const previousBrace = head.lastIndexOf('{');
      const selectorList = head.slice(previousBrace + 1).replace(/\/\*[\s\S]*?\*\//g, '').split(',').map(part => part.trim());
      if (!selectorList.includes(selector)) continue;
      const matches = [...chunk.slice(brace + 1).matchAll(/font-size:\s*([0-9]+)px/g)];
      if (matches.length) found = Number(matches[matches.length - 1][1]);
    }
    return found;
  };
  const legacy = read('apps/web/public/styles.css');
  const legacyExpectations = [
    ['.nav-section', 11], ['.sidebar-meta', 11], ['.login-footer', 11], ['.version-badge', 11],
    ['.tenant-card small', 12], ['.chat-session-item small', 12], ['.org-inline-editor>p', 12],
    ['.setup-progress-current', 12], ['.middleware-detail', 11], ['.error-details', 12],
    ['.filter-bar select', 13], ['.org-inline-editor input', 13], ['.list-pagination select', 13],
    ['.business-type-select>span', 11], ['.chat-session-select small', 12],
  ];
  for (const [selector, minimum] of legacyExpectations) {
    const size = effectiveFontSize(legacy, selector);
    assert.ok(size >= minimum, `Legacy ${selector} should render at >= ${minimum}px, got ${size}px`);
  }
  const refinements = read('apps/console/refinements.css');
  const nativeExpectations = [
    ['.assistant-planner', 12], ['.model-provider-head small', 12], ['.model-selected-chip', 11],
    ['.attachment-copy small', 12], ['.assistant-failure small', 12], ['.identity-write-state small', 11],
    ['.panel-warning small', 12], ['.toast-copy small', 12], ['.tenant small', 12],
    ['.identity-trigger-copy small', 12], ['.identity-security-note', 11], ['.model-multiselect-summary', 12],
  ];
  for (const [selector, minimum] of nativeExpectations) {
    const size = effectiveFontSize(refinements, selector);
    assert.ok(size >= minimum, `Native ${selector} should render at >= ${minimum}px, got ${size}px`);
  }
});
