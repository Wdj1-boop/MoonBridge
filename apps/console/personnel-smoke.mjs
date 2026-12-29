// End-to-end personnel management & permission boundary acceptance (isolated instance only).
if (process.env.MB_LOCAL_ISOLATED !== "1") {
  throw Error("Personnel smoke requires an isolated instance (MB_LOCAL_ISOLATED=1).");
}
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { randomUUID } from "node:crypto";
import { chromium } from "playwright";
import pg from "pg";

const origin = (process.env.MB_REPORT_ORIGIN || process.env.MB_REPORT_BASE || "http://127.0.0.1:3210").replace(/\/$/, "");
const demoPassword = process.env.MB_LOCAL_PASSWORD || "Demo@12345";
const shotDir = (process.env.MB_PERSONNEL_SCREENSHOT_DIR || "").trim();

const pgClient = new pg.Client({
  host: "127.0.0.1",
  port: Number(process.env.MB_LOCAL_PG_PORT || 0),
  database: "moonbridge_local",
  user: "mbtest",
  password: fs.readFileSync(path.join(process.env.MB_LOCAL_ROOT || "", "dbpass"), "utf8").trim(),
  ssl: false,
});
await pgClient.connect();

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

async function rawApi(token, dept, method, route, body) {
  const response = await fetch(`${origin}/api/v1/${route}`, {
    method,
    headers: {
      Accept: "application/json",
      "Content-Type": "application/json",
      Origin: origin,
      ...(token ? { Authorization: `Bearer ${token}`, "X-MoonBridge-Department": dept || "sales-east" } : {}),
      ...(method === "POST" ? { "Idempotency-Key": randomUUID() } : {}),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let data = {};
  try { data = text ? JSON.parse(text) : {}; } catch { data = { raw: text }; }
  return { status: response.status, data };
}

async function api(token, dept, method, route, body, expectedStatus = 200, expectedCode) {
  const r = await rawApi(token, dept, method, route, body);
  assert.equal(r.status, expectedStatus, `${method} ${route}: expected ${expectedStatus}, got ${r.status} ${JSON.stringify(r.data)}`);
  if (expectedCode) assert.equal(r.data.code, expectedCode, `${method} ${route}: expected code ${expectedCode}, got ${JSON.stringify(r.data)}`);
  return r.data;
}

async function login(username, password = demoPassword, expectedStatus = 200) {
  const r = await rawApi("", "", "POST", "local-login", { username, password });
  assert.equal(r.status, expectedStatus, `login ${username}: expected ${expectedStatus}, got ${r.status} ${JSON.stringify(r.data)}`);
  return r.data;
}

const savePerson = (token, body, status = 200, code) => api(token, "sales-east", "POST", "org/personnel/save", {
  status: "active",
  password: "",
  ...body,
}, status, code);

try {
  await pgClient.query("delete from bridge.limits");
  const admin = await login("admin");
  const adminToken = admin.token;

  // 1) Directory backfill and no secret fields exposed.
  const initialList = await api(adminToken, "sales-east", "GET", "org/personnel?page=1&pageSize=10");
  assert.ok(initialList.summary.total >= 3, "built-in accounts should be backfilled into personnel");
  assert.equal(initialList.pageSize, 10);
  assert.ok(initialList.assignableRoles.some(r => r.id === "role-employee"));
  for (const row of initialList.items) {
    for (const key of Object.keys(row)) assert.ok(!/password|token/i.test(key), `sensitive key leaked in list payload: ${key}`);
  }

  // 2) Admin creates employee -> new employee logs in with password -> scoped identity.
  const createdZ = await savePerson(adminToken, {
    subject: "ZhangSan", displayName: "张伟", department: "sales-east", roleId: "role-employee", password: "Zhang12345",
  });
  assert.equal(createdZ.ok, true);
  const zsLogin = await login("zhangsan", "Zhang12345");
  assert.ok(zsLogin.token.length >= 32);
  const zsMe = await api(zsLogin.token, "sales-east", "GET", "me");
  assert.equal(zsMe.name, "ZhangSan");
  assert.equal(zsMe.displayName, "张伟");
  assert.ok(!zsMe.rights.includes("catalog"));
  assert.ok(zsMe.capabilities.length > 0, "new employee receives role capability scopes");
  await api(zsLogin.token, "sales-east", "GET", "org/personnel", undefined, 403);
  await api(zsLogin.token, "sales-east", "GET", "org/roles", undefined, 403);

  // Password hash is bcrypt and token encrypted at rest.
  const hashCheck = await pgClient.query("select password_hash, token_encrypted is not null as has_tok from bridge.personnel where subject='ZhangSan'");
  assert.ok(hashCheck.rows[0].password_hash.startsWith("$2"), "password must be stored as bcrypt hash");
  assert.notEqual(hashCheck.rows[0].password_hash, "Zhang12345");
  assert.equal(hashCheck.rows[0].has_tok, true);

  // 3) Department manager creation and delegation boundaries.
  await savePerson(adminToken, { subject: "manager01", displayName: "王经理", department: "sales-east", roleId: "role-manager", password: "Manage12345" });
  const mgr = await login("manager01", "Manage12345");
  const mgrMe = await api(mgr.token, "sales-east", "GET", "me");
  assert.ok(mgrMe.rights.includes("org.manage"), "manager must receive org.manage in me.rights");
  assert.ok(!mgrMe.rights.includes("catalog"), "manager must not receive catalog");

  const mgrList = await api(mgr.token, "sales-east", "GET", "org/personnel?page=1&pageSize=50");
  assert.equal(mgrList.scope, "department");
  assert.ok(mgrList.items.every(row => row.department === "sales-east"));
  const adminRowInMgrView = mgrList.items.find(row => row.subject === "admin");
  assert.ok(adminRowInMgrView, "manager can see root admin in own department directory for context");
  assert.equal(adminRowInMgrView.canEdit, false);
  assert.equal(adminRowInMgrView.canDisable, false);
  assert.equal(adminRowInMgrView.privileged, true);

  await savePerson(mgr.token, { subject: "lisi", displayName: "李四", department: "sales-east", roleId: "role-employee", password: "Lisi12345" });
  const lisiLogin = await login("lisi", "Lisi12345");
  assert.ok(lisiLogin.token.length >= 32);

  await savePerson(mgr.token, { subject: "crossbad", displayName: "跨部", department: "finance-only", roleId: "role-employee", password: "Cross12345" }, 403, "PERSONNEL_SCOPE_DENIED");
  await savePerson(mgr.token, { subject: "adminbad", displayName: "提权", department: "sales-east", roleId: "role-admin", password: "Hack12345" }, 403, "ROLE_GRANT_EXCEEDS_MANAGER");
  await savePerson(mgr.token, { subject: "admin", displayName: "篡改管理员", department: "sales-east", roleId: "role-employee" }, 403, "PERSONNEL_ADMIN_PROTECTED");
  await savePerson(mgr.token, { subject: "admin", displayName: "系统管理员", department: "sales-east", roleId: "role-manager", password: "Hack12345" }, 403, "PERSONNEL_ADMIN_PROTECTED");
  await api(mgr.token, "sales-east", "POST", "org/assignments/save", { subject: "admin", department: "sales-east", roleId: "role-employee" }, 403, "PERSONNEL_ADMIN_PROTECTED");
  await api(mgr.token, "sales-east", "POST", "org/assignments/delete", { subject: "admin", department: "sales-east" }, 403, "PERSONNEL_ADMIN_PROTECTED");
  await api(mgr.token, "sales-east", "POST", "org/roles/save", { id: "", parentId: "", name: "x", level: 10, scopes: [], denied: [], status: "active" }, 403);
  await savePerson(mgr.token, { subject: "weakpwd", displayName: "弱密码", department: "sales-east", roleId: "role-employee", password: "12345678" }, 422, "PERSONNEL_PASSWORD_INVALID");

  // 4) Cross-department grant to personnel without pre-existing binding, and revocation.
  await savePerson(adminToken, { subject: "cross01", displayName: "跨部员工", department: "sales-east", roleId: "role-employee", password: "Cross12345" });
  const crossLogin = await login("cross01", "Cross12345");
  await api(adminToken, "sales-east", "POST", "org/assignments/save", { subject: "cross01", department: "finance-only", roleId: "role-employee" }, 200);
  const crossFinanceMe = await api(crossLogin.token, "finance-only", "GET", "me");
  assert.equal(crossFinanceMe.department, "finance-only");
  assert.ok(crossFinanceMe.departments.some(d => d.id === "finance-only"), "cross-department identity visible in me.departments");
  await api(adminToken, "sales-east", "POST", "org/assignments/delete", { subject: "cross01", department: "finance-only" }, 200);
  await api(crossLogin.token, "finance-only", "GET", "me", undefined, 401, "INVALID_IDENTITY");

  // 5) Edit display name (session stays valid), reset password (old session revoked), disable/enable lifecycle.
  await savePerson(adminToken, { subject: "lisi", displayName: "李四更新", department: "sales-east", roleId: "role-employee" });
  assert.equal((await api(lisiLogin.token, "sales-east", "GET", "me")).displayName, "李四更新");
  await savePerson(adminToken, { subject: "lisi", displayName: "李四更新", department: "sales-east", roleId: "role-employee", password: "NewLisi6789" });
  await api(lisiLogin.token, "sales-east", "GET", "me", undefined, 401);
  await login("lisi", "Lisi12345", 401);
  const lisiNewLogin = await login("lisi", "NewLisi6789");
  assert.equal((await api(lisiNewLogin.token, "sales-east", "GET", "me")).displayName, "李四更新");

  await savePerson(mgr.token, { subject: "manager01", displayName: "王经理", department: "sales-east", roleId: "role-manager", status: "disabled" }, 403, "PERSONNEL_SELF_DISABLE");
  await savePerson(adminToken, { subject: "admin", displayName: "系统管理员", department: "sales-east", roleId: "role-admin", status: "disabled" }, 403, "PERSONNEL_PROTECTED_ACCOUNT");

  await savePerson(adminToken, { subject: "lisi", displayName: "李四更新", department: "sales-east", roleId: "role-employee", status: "disabled" });
  await api(lisiNewLogin.token, "sales-east", "GET", "me", undefined, 401);
  await login("lisi", "NewLisi6789", 403);
  await savePerson(adminToken, { subject: "lisi", displayName: "李四更新", department: "sales-east", roleId: "role-employee", status: "active" });
  const lisiReenabled = await login("lisi", "NewLisi6789");
  assert.equal((await api(lisiReenabled.token, "sales-east", "GET", "me")).displayName, "李四更新");

  // 6) Fixed-size pagination and Chinese keyword filter.
  for (let i = 1; i <= 12; i++) {
    await savePerson(adminToken, {
      subject: `emp${String(i).padStart(2, "0")}`,
      displayName: `验收员工${String(i).padStart(2, "0")}`,
      department: "sales-east",
      roleId: "role-employee",
      password: "EmpPass123",
    });
  }
  const page1 = await api(adminToken, "sales-east", "GET", "org/personnel?pageSize=10&page=1");
  assert.equal(page1.items.length, 10);
  assert.equal(page1.pageSize, 10);
  assert.ok(page1.pageCount >= 2);
  const page2 = await api(adminToken, "sales-east", "GET", `org/personnel?pageSize=10&page=${page1.pageCount}`);
  assert.ok(page2.items.every(r => !page1.items.some(p1 => p1.subject === r.subject)), "pages must not overlap");
  const searchCn = await api(adminToken, "sales-east", "GET", `org/personnel?q=${encodeURIComponent("李四更新")}`);
  assert.equal(searchCn.total, 1);
  assert.equal(searchCn.items[0].displayName, "李四更新");
  await pgClient.query("delete from bridge.limits");
  console.log("API personnel lifecycle & permission boundary assertions passed");

  const chrome = process.env.CHROME_PATH || (process.platform === "win32" ? "C:/Program Files/Google/Chrome/Application/chrome.exe" : "");
  let browser;
  const pageErrors = [];
  try {
    browser = await chromium.launch({ executablePath: chrome && fs.existsSync(chrome) ? chrome : undefined, headless: true });
    if (shotDir) fs.mkdirSync(shotDir, { recursive: true });

    // Admin UI: create personnel through modal, verify dropdown display names, and 成员授权 entry point.
    const adminPage = await browser.newPage({ viewport: { width: 1440, height: 1000 } });
    adminPage.setDefaultTimeout(30000);
    adminPage.on("pageerror", e => pageErrors.push("admin: " + e.message));
  const saveResponses = [];
  adminPage.on("response", async response => {
    if (response.url().includes("/api/v1/org/personnel/save")) {
      try { saveResponses.push({ status: response.status(), body: await response.text() }); } catch {}
    }
  });
    await adminPage.goto(origin, { waitUntil: "networkidle" });
    await adminPage.locator('input[name="username"]').fill("admin");
    await adminPage.locator("#password").fill(demoPassword);
    await adminPage.locator('button[type="submit"]').click();
    await adminPage.getByRole("button", { name: "组织与授权", exact: true }).click();
    await adminPage.getByRole("tab", { name: /人员管理/ }).click();
    await adminPage.locator(".personnel-table").waitFor({ timeout: 20000 });
    await adminPage.getByRole("button", { name: "新增人员", exact: true }).click();
    const createForm = adminPage.locator("form.personnel-form");
    await createForm.waitFor();
    await adminPage.getByLabel("姓名", { exact: true }).fill("王小芳");
    await adminPage.getByLabel("登录账号", { exact: true }).fill("wangxf");
    await createForm.locator('select[aria-label="角色"]').selectOption("role-employee");
    await adminPage.getByLabel("登录密码", { exact: true }).fill("Wang12345");
    await adminPage.getByLabel("确认密码", { exact: true }).fill("Wang12345");
    if (shotDir) await adminPage.screenshot({ path: path.join(shotDir, "personnel-create-modal.png") });
    await createForm.getByRole("button", { name: "创建人员", exact: true }).click();
    try {
      await createForm.waitFor({ state: "detached", timeout: 15000 });
    } catch (waitError) {
      const formText = await createForm.innerText().catch(() => '<detached>');
      const errText = await adminPage.locator('form.personnel-form .form-error').allTextContents().catch(() => []);
      console.error('CREATE MODAL DID NOT CLOSE. formErrors=', JSON.stringify(errText), 'saveResponses=', JSON.stringify(saveResponses), 'formText=', String(formText).slice(0, 600));
      if (shotDir) await adminPage.screenshot({ path: path.join(shotDir, 'personnel-create-error-debug.png') });
      throw waitError;
    }
    await adminPage.getByLabel("搜索人员", { exact: true }).fill("王小芳");
    const searchResponse = adminPage.waitForResponse(response => {
      const url = new URL(response.url());
      return url.pathname.endsWith("/org/personnel") && url.searchParams.get("q") === "王小芳" && response.status() === 200;
    }, { timeout: 20000 });
    await adminPage.locator(".personnel-filter-bar").getByRole("button", { name: "查询", exact: true }).click();
    await searchResponse;
    await adminPage.waitForFunction(() => document.querySelectorAll(".personnel-table tbody tr").length === 1, undefined, { timeout: 20000 });
    assert.equal(await adminPage.locator(".personnel-table tbody tr").count(), 1, "keyword filter should narrow list to Wang Xiaofang");
    if (shotDir) await adminPage.screenshot({ path: path.join(shotDir, "personnel-list-admin.png") });

    await adminPage.setViewportSize({ width: 390, height: 850 });
    await adminPage.locator('.personnel-table-window').waitFor();
    const mobileOverflow = await adminPage.evaluate(() => document.documentElement.scrollWidth);
    assert.equal(mobileOverflow, 390, 'personnel management table must not cause page horizontal overflow at 390px');
    await adminPage.setViewportSize({ width: 1440, height: 1000 });

    // 成员授权 tab exposes 新增人员 entry which switches to personnel tab and opens modal.
    await adminPage.getByRole("tab", { name: /成员授权/ }).click();
    const memberEntryBtn = adminPage.getByRole("button", { name: "新增人员", exact: true });
    await memberEntryBtn.waitFor();
    await memberEntryBtn.click();
    await createForm.waitFor({ timeout: 15000 });
    assert.equal(await adminPage.getByRole("tab", { name: /人员管理/ }).getAttribute("aria-selected"), "true");
    await createForm.getByRole("button", { name: "取消", exact: true }).click();
    await createForm.waitFor({ state: "detached" });
    assert.equal(await adminPage.locator(".unsaved-confirm-backdrop").count(), 0, "untouched create modal must close directly without dirty prompt");

    // Department manager UI: menu visible via org.manage, role tab hidden, admin row has no action buttons.
    const mgrPage = await browser.newPage({ viewport: { width: 1440, height: 1000 } });
    mgrPage.setDefaultTimeout(30000);
    mgrPage.on("pageerror", e => pageErrors.push("manager: " + e.message));
    await mgrPage.goto(origin, { waitUntil: "networkidle" });
    await mgrPage.locator('input[name="username"]').fill("manager01");
    await mgrPage.locator("#password").fill("Manage12345");
    await mgrPage.locator('button[type="submit"]').click();
    const mgrOrgNav = mgrPage.getByRole("button", { name: "组织与授权", exact: true });
    await mgrOrgNav.waitFor({ timeout: 25000 });
    await mgrOrgNav.click();
    await mgrPage.getByRole("tab", { name: /人员管理/ }).waitFor();
    assert.equal(await mgrPage.getByRole("tab", { name: /人员管理/ }).getAttribute("aria-selected"), "true");
    assert.equal(await mgrPage.getByRole("tab", { name: /角色管理/ }).count(), 0, "manager must not see 角色管理 tab");
    assert.equal(await mgrPage.getByRole("button", { name: "新增角色", exact: true }).count(), 0, "manager must not see 新增角色 button");
    await mgrPage.locator(".personnel-table tbody tr").first().waitFor({ timeout: 15000 });
  assert.equal(await mgrPage.getByLabel("按部门筛选", { exact: true }).isDisabled(), true, "manager department filter locked to own department");
    await mgrPage.locator(".personnel-table tbody tr").filter({ hasText: "@admin" }).first().waitFor({ timeout: 15000 });
    const adminTr = mgrPage.locator(".personnel-table tbody tr").filter({ hasText: "@admin" }).first();
    assert.equal(await adminTr.locator("button").count(), 0, "protected admin row must render zero action buttons for manager");
    await mgrPage.locator(".personnel-table tbody tr").filter({ hasText: "李四更新" }).first().getByRole("button", { name: "编辑", exact: true }).waitFor();
    if (shotDir) await mgrPage.screenshot({ path: path.join(shotDir, "personnel-list-manager.png") });

    await mgrPage.getByRole("tab", { name: /成员授权/ }).click();
    const mgrSubjectOptions = await mgrPage.locator('select[aria-label="人员"] option').evaluateAll(opts => opts.map(o => o.value));
    assert.ok(!mgrSubjectOptions.includes("admin"), "manager assignment dropdown must not offer admin");
    const mgrRoleOptions = await mgrPage.locator('select[aria-label="角色"] option').evaluateAll(opts => opts.map(o => o.value));
    assert.ok(!mgrRoleOptions.includes("role-admin"), "manager role dropdown must not offer admin role");
    assert.ok(mgrRoleOptions.includes("role-employee"), "manager role dropdown should offer delegable employee role");

    // New employee UI: real name shown in identity badge, org menu hidden, direct API still 403.
    const empPage = await browser.newPage({ viewport: { width: 1440, height: 1000 } });
    empPage.setDefaultTimeout(30000);
    empPage.on("pageerror", e => pageErrors.push("employee: " + e.message));
    await empPage.goto(origin, { waitUntil: "networkidle" });
    await empPage.locator('input[name="username"]').fill("wangxf");
    await empPage.locator("#password").fill("Wang12345");
    await empPage.locator('button[type="submit"]').click();
    await empPage.locator(".identity-trigger").filter({ hasText: "王小芳" }).waitFor({ timeout: 25000 });
    assert.equal(await empPage.getByRole("button", { name: "组织与授权", exact: true }).count(), 0, "ordinary employee must not see 组织与授权 menu");
    await empPage.waitForFunction(() => Boolean(sessionStorage.getItem("moonbridge.native.local")), null, { timeout: 10000 });
  const directStatus = await empPage.evaluate(async () => {
      const token = sessionStorage.getItem("moonbridge.native.local") || "";
      const dept = sessionStorage.getItem("moonbridge.native.department") || "";
      const r = await fetch("/api/v1/org/personnel", { headers: { Authorization: "Bearer " + token, "X-MoonBridge-Department": dept } });
      return r.status;
    });
    assert.equal(directStatus, 403, "hidden menu must not be bypassable by calling API directly");

    const overflowAdmin = await adminPage.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
    const overflowMgr = await mgrPage.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
    assert.equal(overflowAdmin, false, "admin page horizontal overflow");
    assert.equal(overflowMgr, false, "manager page horizontal overflow");
    assert.deepEqual(pageErrors, [], "browser pages must have zero uncaught errors");

    console.log(JSON.stringify({
      ok: true,
      migration: "062_personnel_management.sql",
      backfillBuiltins: true,
      realPasswordLoginForNewPersonnel: true,
      bcryptAndEncryptedTokenAtRest: true,
      managerCanCreateInOwnDeptOnly: true,
      managerCannotTouchAdminOrGrantCatalog: true,
      protectedRowsRenderZeroButtonsInUI: true,
      crossDeptAssignAndRevokeBindingLifecycle: true,
      passwordResetRevokesOldTokenAndPassword: true,
      disableRevokesSessionImmediately: true,
      paginationAndChineseSearch: true,
      ordinaryEmployeeMenuHiddenAndDirectApi403: true,
      displayNameShownInIdentityBadge: true,
    }, null, 2));
  } finally {
    if (browser) await browser.close();
  }
} catch (error) {
  console.error(error);
  process.exitCode = 1;
} finally {
  await pgClient.end().catch(() => {});
  process.exit(process.exitCode || 0);
}
