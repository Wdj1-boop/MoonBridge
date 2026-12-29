// Security regression for privileged administration, SSO bindings and revocation.
if (process.env.MB_LOCAL_ISOLATED !== "1") {
  throw Error("Security lifecycle smoke requires an isolated instance (MB_LOCAL_ISOLATED=1).");
}
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { randomBytes, randomUUID } from "node:crypto";
import pg from "pg";

const origin = (process.env.MB_REPORT_ORIGIN || process.env.MB_REPORT_BASE).replace(/\/$/, "");
const demoPassword = process.env.MB_LOCAL_PASSWORD || "Demo@12345";
const db = new pg.Client({
  host: "127.0.0.1",
  port: Number(process.env.MB_LOCAL_PG_PORT || 0),
  database: "moonbridge_local",
  user: "mbtest",
  password: fs.readFileSync(path.join(process.env.MB_LOCAL_ROOT || "", "dbpass"), "utf8").trim(),
  ssl: false,
});
await db.connect();
await db.query("delete from bridge.limits");

async function call(method, route, { token = "", dept = "", body, cookie = "" } = {}) {
  const headers = { Origin: origin, Accept: "application/json" };
  if (body !== undefined) headers["Content-Type"] = "application/json";
  if (method === "POST") headers["Idempotency-Key"] = randomUUID();
  if (token) headers.Authorization = `Bearer ${token}`;
  if (dept) headers["X-MoonBridge-Department"] = dept;
  if (cookie) headers.Cookie = cookie;
  const response = await fetch(`${origin}/api/v1/${route}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(20000),
  });
  const text = await response.text();
  let data = {};
  try { data = text ? JSON.parse(text) : {}; } catch { data = { raw: text }; }
  return { status: response.status, data };
}

async function expect(method, route, options, status, code) {
  const r = await call(method, route, options);
  assert.equal(r.status, status, `${method} ${route}: expected ${status}, got ${r.status} ${JSON.stringify(r.data)}`);
  if (code) assert.equal(r.data.code, code, `${method} ${route}: expected code ${code}, got ${JSON.stringify(r.data)}`);
  return r.data;
}

async function login(username, password = demoPassword, status = 200) {
  const r = await call("POST", "local-login", { body: { username, password } });
  assert.equal(r.status, status, `login ${username}: expected ${status}, got ${r.status} ${JSON.stringify(r.data)}`);
  return r.data;
}

const saveRole = (token, id, scopes, status = 200, code) => expect("POST", "org/roles/save", {
  token: token.token || token,
  dept: token.department,
  body: { id, parentId: "", name: id, level: 40, scopes, denied: [], status: "active" },
}, status, code);
const savePerson = (token, body, status = 200, code) => expect("POST", "org/personnel/save", {
  token: token.token || token,
  dept: token.department,
  body: { status: "active", password: "", ...body },
}, status, code);
const me = (token, cookie = "") => call("GET", "me", { token: token.token || token, cookie });
const personList = (token, q) => expect("GET", `org/personnel?q=${encodeURIComponent(q)}&page=1&pageSize=50`, { token: token.token || token, dept: token.department }, 200);

const summary = {};
try {
  const admin = await login("admin");
  await saveRole(admin, "audit-catalog-only", ["catalog"]);
  await saveRole(admin, "audit-operate-only", ["operate"]);
  await saveRole(admin, "audit-operate-approve", ["operate", "approve"]);

  // 1) catalog is a configuration scope, not the built-in root identity.
  await savePerson(admin, { subject: "auditops", displayName: "配置管理员", department: admin.department, roleId: "audit-catalog-only", password: "AuditOps12345" });
  const ops = await login("auditops", "AuditOps12345");
  const opsMe = await me(ops);
  assert.deepEqual(opsMe.data.rights, ["catalog"]);
  await savePerson(ops, { subject: "admin", displayName: "系统管理员", department: admin.department, roleId: "audit-catalog-only", password: "MustNotTake123" }, 403, "PERSONNEL_ADMIN_PROTECTED");
  await login("admin", demoPassword, 200);
  await login("admin", "MustNotTake123", 401);
  await expect("POST", "org/assignments/delete", { token: admin.token, dept: admin.department, body: { subject: "admin", department: admin.department } }, 403, "PERSONNEL_PROTECTED_ACCOUNT");
  await expect("POST", "org/assignments/save", { token: ops.token, dept: ops.department, body: { subject: "auditops", department: ops.department, roleId: "role-admin" } }, 403, "PERSONNEL_ADMIN_PROTECTED");
  await expect("POST", "org/roles/save", { token: ops.token, dept: ops.department, body: { id: "role-admin", parentId: "", name: "角色篡改", level: 100, scopes: ["catalog", "approve"], denied: [], status: "active" } }, 403, "ROLE_GRANT_EXCEEDS_MANAGER");
  const adminRow = (await personList(ops, "admin")).items.find(row => row.subject === "admin");
  assert.equal(adminRow.canEdit, false, "catalog operator must not edit root admin");
  summary.nonRootCatalogCannotTakeOverAdmin = true;
  summary.rootCannotRevokeOwnLastAdminAccess = true;

  // 2) Revoking the primary department deactivates both the binding and old token.
  await savePerson(admin, { subject: "revtest", displayName: "主部门撤权", department: admin.department, roleId: "audit-operate-only", password: "RevTest12345" });
  const rev = await login("revtest", "RevTest12345");
  assert.ok((await me(rev)).data.rights.includes("operate"));
  await expect("POST", "org/assignments/delete", { token: admin.token, dept: admin.department, body: { subject: "revtest", department: admin.department } }, 200);
  assert.equal((await db.query("select count(*)::int as n from bridge.org_assignments where subject='revtest' and department=$1", [admin.department])).rows[0].n, 0);
  const revokedBinding = await db.query("select active from bridge.bindings where subject='revtest' and department=$1 and client='console' and agent=''", [admin.department]);
  assert.equal(revokedBinding.rows[0].active, false, "primary department binding must be inactive after revoke");
  assert.equal((await me(rev)).status, 401, "old bearer token must stop working immediately after revoke");
  summary.primaryRevocationStopsBindingAndToken = true;

  // 3) External SSO bindings preserve base scopes while role changes take effect.
  await db.query("insert into bridge.bindings(subject,department,client,agent,base_scopes,token_hash,person_scopes,client_scopes,agent_scopes,active,valid_until) values('ssouser',$1,'console','','{operate}',sha256(convert_to($2,'UTF8')),'{operate}','{operate}','{operate}',true,'infinity')", [admin.department, randomBytes(32).toString("hex")]);
  await db.query("insert into bridge.org_assignments(subject,department,role_id,updated_by) values('ssouser',$1,'audit-operate-only','audit-seed')", [admin.department]);
  const ssoCookie = "sso_cookie_" + "y".repeat(40);
  await db.query("insert into bridge.oidc_sessions(token_hash,subject,expires_at) values(sha256(convert_to($1,'UTF8')),'ssouser',now()+interval '1 hour')", [ssoCookie]);
  const ssoMe = () => me("", "mb_session=" + ssoCookie);
  assert.ok(!(await ssoMe()).data.rights.includes("approve"));
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssouser", department: admin.department, roleId: "audit-operate-approve" } }, 200);
  const upgraded = await ssoMe();
  assert.ok(upgraded.data.rights.includes("operate") && upgraded.data.rights.includes("approve"), "SSO role upgrade must grant approve");
  let scopes = (await db.query("select person_scopes,client_scopes,agent_scopes from bridge.bindings where subject='ssouser' and department=$1 and client='console' and agent=''", [admin.department])).rows[0];
  for (const field of ["person_scopes", "client_scopes", "agent_scopes"]) assert.ok(scopes[field].includes("operate") && scopes[field].includes("approve"), `${field} must contain base+role scopes`);
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssouser", department: admin.department, roleId: "audit-operate-only" } }, 200);
  assert.ok(!(await ssoMe()).data.rights.includes("approve"), "SSO role downgrade must remove approve");
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssouser", department: admin.department, roleId: "audit-operate-approve" } }, 200);
  await saveRole(admin, "audit-operate-approve", ["operate", "approve", "audit"]);
  assert.ok((await ssoMe()).data.rights.includes("audit"), "editing a role must refresh effective SSO scopes");
  await saveRole(admin, "audit-operate-approve", ["operate", "audit"]);
  const afterRoleEdit = await ssoMe();
  assert.ok(afterRoleEdit.data.rights.includes("operate") && afterRoleEdit.data.rights.includes("audit") && !afterRoleEdit.data.rights.includes("approve"), "role edit must not retain previous role scope");
  await expect("POST", "org/assignments/delete", { token: admin.token, dept: admin.department, body: { subject: "ssouser", department: admin.department } }, 200);
  assert.equal((await ssoMe()).status, 401, "SSO cookie must stop working after department revoke");
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssouser", department: admin.department, roleId: "audit-operate-only" } }, 200);
  assert.ok((await ssoMe()).data.rights.includes("operate"), "explicit reassignment must reactivate the external identity");
  summary.externalRoleUpgradeDowngradeEditAndRevoke = true;

  // A legacy/external binding may first meet role synchronization with no
  // effective scope change. Persist its enrollment baseline even in that case;
  // later no-op saves must not bump epoch, and downgrades must not retain a
  // previous role as part of the baseline.
  await db.query("insert into bridge.bindings(subject,department,client,agent,token_hash,person_scopes,client_scopes,agent_scopes,active,valid_until) values('ssolazy',$1,'console','',$2,'{operate}','{operate}','{operate}',true,'infinity')", [admin.department, randomBytes(32)]);
  await db.query("insert into bridge.org_assignments(subject,department,role_id,updated_by) values('ssolazy',$1,'audit-operate-only','audit-seed')", [admin.department]);
  const lazyBefore = (await db.query("select epoch from bridge.bindings where subject='ssolazy' and department=$1 and client='console' and agent=''", [admin.department])).rows[0];
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssolazy", department: admin.department, roleId: "audit-operate-only" } }, 200);
  const lazySeeded = (await db.query("select base_scopes,epoch from bridge.bindings where subject='ssolazy' and department=$1 and client='console' and agent=''", [admin.department])).rows[0];
  assert.deepEqual(lazySeeded.base_scopes, ["operate"], "first no-op synchronization must persist the enrollment baseline");
  assert.equal(lazySeeded.epoch, lazyBefore.epoch, "metadata-only baseline initialization must not invalidate the binding");
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssolazy", department: admin.department, roleId: "audit-operate-only" } }, 200);
  const lazyNoop = (await db.query("select epoch from bridge.bindings where subject='ssolazy' and department=$1 and client='console' and agent=''", [admin.department])).rows[0];
  assert.equal(lazyNoop.epoch, lazySeeded.epoch, "subsequent no-op role saves must not invalidate the binding");
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssolazy", department: admin.department, roleId: "audit-operate-approve" } }, 200);
  const lazyUpgraded = (await db.query("select epoch from bridge.bindings where subject='ssolazy' and department=$1 and client='console' and agent=''", [admin.department])).rows[0];
  assert.equal(lazyUpgraded.epoch, lazySeeded.epoch + 1, "an effective scope upgrade must bump the binding epoch");
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssolazy", department: admin.department, roleId: "audit-operate-only" } }, 200);
  const lazyDowngraded = (await db.query("select base_scopes,client_scopes from bridge.bindings where subject='ssolazy' and department=$1 and client='console' and agent=''", [admin.department])).rows[0];
  assert.deepEqual(lazyDowngraded.base_scopes, ["operate"]);
  assert.ok(lazyDowngraded.client_scopes.includes("operate") && !lazyDowngraded.client_scopes.includes("approve"), "downgrade after a no-op first sync must remove the previous role scope");
  summary.externalNoopBaselineAndDowngrade = true;

  // An explicitly empty enrollment baseline is different from an uninitialized
  // baseline. It must stay empty through the first role grant and later edits.
  await db.query("insert into bridge.bindings(subject,department,client,agent,token_hash,person_scopes,client_scopes,agent_scopes,active,valid_until) values('ssoempty',$1,'console','',$2,'{}','{}','{}',true,'infinity')", [admin.department, randomBytes(32)]);
  await db.query("insert into bridge.org_assignments(subject,department,role_id,updated_by) values('ssoempty',$1,'audit-operate-only','audit-seed')", [admin.department]);
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssoempty", department: admin.department, roleId: "audit-operate-only" } }, 200);
  let emptyBaseline = (await db.query("select base_scopes,base_scopes_initialized,client_scopes from bridge.bindings where subject='ssoempty' and department=$1 and client='console' and agent=''", [admin.department])).rows[0];
  assert.deepEqual(emptyBaseline.base_scopes, []);
  assert.equal(emptyBaseline.base_scopes_initialized, true);
  assert.ok(emptyBaseline.client_scopes.includes("operate"));
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssoempty", department: admin.department, roleId: "audit-operate-approve" } }, 200);
  await expect("POST", "org/assignments/save", { token: admin.token, dept: admin.department, body: { subject: "ssoempty", department: admin.department, roleId: "audit-operate-only" } }, 200);
  emptyBaseline = (await db.query("select base_scopes,client_scopes from bridge.bindings where subject='ssoempty' and department=$1 and client='console' and agent=''", [admin.department])).rows[0];
  assert.deepEqual(emptyBaseline.base_scopes, [], "an empty enrollment baseline must not absorb a previous role");
  assert.ok(emptyBaseline.client_scopes.includes("operate") && !emptyBaseline.client_scopes.includes("approve"));
  summary.externalEmptyBaselineAndDowngrade = true;

  // 4) Password reset revokes opaque OIDC sessions as well as bearer tokens.
  await savePerson(admin, { subject: "cookieuser", displayName: "会话撤销", department: admin.department, roleId: "audit-operate-only", password: "CookieBefore123" });
  const cookieToken = "cookie_user_" + "z".repeat(40);
  await db.query("insert into bridge.oidc_sessions(token_hash,subject,expires_at) values(sha256(convert_to($1,'UTF8')),'cookieuser',now()+interval '1 hour')", [cookieToken]);
  assert.equal((await me("", "mb_session=" + cookieToken)).status, 200);
  const cookieRow = (await personList(admin, "cookieuser")).items[0];
  await savePerson(admin, { subject: "cookieuser", displayName: cookieRow.displayName, department: cookieRow.department, roleId: cookieRow.roleId, password: "CookieAfter123" });
  assert.equal((await me("", "mb_session=" + cookieToken)).status, 401, "old OIDC cookie must be revoked by password reset");
  await login("cookieuser", "CookieAfter123", 200);
  assert.equal((await db.query("select count(*)::int as n from bridge.oidc_sessions where subject='cookieuser'")).rows[0].n, 0);
  summary.passwordResetRevokesOidcSession = true;

  // 5) Expired or inactive bindings never make an ordinary employee protected.
  await savePerson(admin, { subject: "formerboss", displayName: "历史高权限", department: admin.department, roleId: "audit-operate-only", password: "Former12345" });
  await savePerson(admin, { subject: "reviewmgr", displayName: "部门负责人", department: admin.department, roleId: "role-manager", password: "Manager12345" });
  const mgr = await login("reviewmgr", "Manager12345");
  const beforeStale = (await personList(mgr, "formerboss")).items[0];
  assert.equal(beforeStale.privileged, false);
  assert.equal(beforeStale.canEdit, true);
  await db.query("insert into bridge.bindings(subject,department,client,agent,token_hash,person_scopes,client_scopes,agent_scopes,active,valid_until) values('formerboss','finance-only','console','',$1,'{catalog}','{catalog}','{catalog}',false,now()-interval '2 days')", [randomBytes(32)]);
  const afterStale = (await personList(mgr, "formerboss")).items[0];
  assert.equal(afterStale.privileged, false, "inactive expired catalog binding must not mark user privileged");
  assert.equal(afterStale.canEdit, true, "department manager must retain ordinary-user edit access");
  const rolesAfterStale = await expect("GET", "org/roles", { token: mgr.token, dept: mgr.department }, 200);
  assert.ok(!rolesAfterStale.protectedSubjects.includes("formerboss"));
  summary.inactiveExpiredBindingsIgnored = true;

  // 6) Existing external identities are adopted, not rejected as nonexistent duplicates.
  await db.query("insert into bridge.bindings(subject,department,client,agent,token_hash,person_scopes,client_scopes,agent_scopes,active,valid_until) values('ssoexternal',$1,'console','',$2,'{operate}','{operate}','{operate}',true,'infinity')", [admin.department, randomBytes(32)]);
  await savePerson(admin, { subject: "ssoexternal", displayName: "外部身份纳管", department: admin.department, roleId: "audit-operate-only", password: "External12345" });
  assert.equal((await personList(admin, "ssoexternal")).total, 1, "adopted external identity must appear in personnel directory");
  const externalRoles = await expect("GET", "org/roles", { token: admin.token, dept: admin.department }, 200);
  assert.ok(externalRoles.members.some(row => row.subject === "ssoexternal"));
  const externalLogin = await login("ssoexternal", "External12345");
  assert.ok((await me(externalLogin)).data.rights.includes("operate"));

  await db.query("insert into bridge.bindings(subject,department,client,agent,token_hash,person_scopes,client_scopes,agent_scopes,active,valid_until) values('mcpcase',$1,'mcp-client','agent-1',$2,'{operate}','{operate}','{operate}',true,'infinity')", [admin.department, randomBytes(32)]);
  await savePerson(admin, { subject: "mcpcase", displayName: "MCP身份纳管", department: admin.department, roleId: "audit-operate-only", password: "McpCase12345" });
  assert.equal((await personList(admin, "mcpcase")).total, 1, "non-console binding must not block personnel creation");
  summary.externalIdentityAdoption = true;

  // 7) IdP spelling is preserved, local aliases are unique, and OIDC stays exact.
  const mixedSubject = "Case.User|North-01";
  await savePerson(admin, { subject: mixedSubject, displayName: "大小写主体", department: admin.department, roleId: "audit-operate-only", password: "CaseUser12345" });
  const caseLogin = await login("case.user|north-01", "CaseUser12345");
  const caseMe = await me(caseLogin);
  assert.equal(caseMe.data.name, mixedSubject, "IdP subject spelling must be preserved");
  const caseCookie = "case_cookie_" + "c".repeat(40);
  await db.query("insert into bridge.oidc_sessions(token_hash,subject,expires_at) values(sha256(convert_to($1,'UTF8')),$2,now()+interval '1 hour')", [caseCookie, mixedSubject]);
  assert.equal((await me("", "mb_session=" + caseCookie)).status, 200);
  const lowerCookie = "lower_cookie_" + "d".repeat(40);
  await db.query("insert into bridge.oidc_sessions(token_hash,subject,expires_at) values(sha256(convert_to($1,'UTF8')),$2,now()+interval '1 hour')", [lowerCookie, mixedSubject.toLowerCase()]);
  assert.equal((await me("", "mb_session=" + lowerCookie)).status, 401, "OIDC subject matching must remain case-sensitive");
  await savePerson(admin, { subject: mixedSubject.toLowerCase(), displayName: "歧义账号", department: admin.department, roleId: "audit-operate-only", password: "Duplicate12345" }, 409);
  summary.caseSensitiveIdentityAndUniqueAlias = true;

  console.log(JSON.stringify({ ok: true, summary }, null, 2));
} finally {
  await db.end();
}
