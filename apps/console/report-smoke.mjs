// End-to-end smoke test for the Agent Report Center against a running local demo.
// Usage: npm run test:report:ci
if (process.env.MB_LOCAL_ISOLATED !== "1" && process.env.MB_ALLOW_SHARED_REPORT_DB !== "1") {
  throw Error("Report smoke tests create data. Use `npm run test:report:ci`, or set MB_ALLOW_SHARED_REPORT_DB=1 to explicitly allow a shared demo database.");
}
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { randomUUID } from "node:crypto";
import { unzipSync, strFromU8 } from "fflate";

const base = (process.env.MB_REPORT_BASE || "http://127.0.0.1:3210").replace(/\/$/, "");
const origin = process.env.MB_REPORT_ORIGIN || base;
const password = process.env.MB_LOCAL_PASSWORD || "Demo@12345";
const terminal = new Set(["COMPLETED", "PARTIAL", "NEEDS_INPUT", "PERMISSION_DENIED", "FAILED", "EXPIRED", "CANCELLED"]);

async function request(token, department, method, path, body, extraHeaders = {}) {
  const headers = {
    Accept: "application/json",
    "Content-Type": "application/json",
    Origin: origin,
    ...extraHeaders,
  };
  if (token) headers.Authorization = "Bearer " + token;
  if (department) headers["X-MoonBridge-Department"] = department;
  if (method === "POST") headers["Idempotency-Key"] = randomUUID();
  const response = await fetch(base + "/api/v1/" + path, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const contentType = response.headers.get("content-type") || "";
  const data = contentType.includes("application/json") ? await response.json() : await response.text();
  return { status: response.status, data, headers: response.headers };
}

async function expectOk(token, department, method, path, body, extraHeaders = {}) {
  const result = await request(token, department, method, path, body, extraHeaders);
  if (result.status < 200 || result.status >= 300) {
    throw new Error(`${method} ${path} -> ${result.status} ${JSON.stringify(result.data)}`);
  }
  return result;
}

async function expectError(token, department, method, path, body, status, code, extraHeaders = {}) {
  const result = await request(token, department, method, path, body, extraHeaders);
  assert.equal(result.status, status, `${method} ${path}: expected ${status}, got ${result.status} ${JSON.stringify(result.data)}`);
  if (code) assert.equal(result.data?.code, code, `${method} ${path}: expected code ${code}, got ${JSON.stringify(result.data)}`);
  return result;
}

async function downloadBinary(actor, path) {
  const response = await fetch(base + path, {
    headers: { Authorization: "Bearer " + actor.token, "X-MoonBridge-Department": actor.department, Origin: origin },
  });
  assert.equal(response.status, 200, `download ${path} failed with ${response.status}`);
  return { bytes: Buffer.from(await response.arrayBuffer()), contentType: response.headers.get("content-type") || "", headers: response.headers };
}

async function login(username, department = "") {
  const result = await expectOk("", "", "POST", "local-login", { username, password }, department ? { "X-MoonBridge-Department": department } : {});
  return { token: result.data.token, department: result.data.department };
}

async function waitRun(actor, runId, timeoutMs = 30000) {
  const deadline = Date.now() + timeoutMs;
  let last;
  while (Date.now() < deadline) {
    const result = await expectOk(actor.token, actor.department, "GET", "reports/runs/" + runId);
    last = result.data;
    if (terminal.has(last.state)) return last;
    await new Promise(resolve => setTimeout(resolve, 400));
  }
  throw new Error("report run timeout: " + JSON.stringify(last));
}

function assertOwnerRows(run, owner) {
  const rows = run.dataset?.rows || [];
  for (const row of rows) {
    if ("ownerId" in row) assert.equal(row.ownerId, owner, "CURRENT_USER report must only contain the current user's rows");
  }
}

const admin = await login("admin");
const sales = await login("sales");
const finance = await login("finance", "finance-only");
const results = {};

// 1. Catalog exposes only authorized Agent capabilities and chart types.
const catalog = (await expectOk(sales.token, sales.department, "GET", "reports/catalog")).data;
assert.ok(catalog.agents.some(agent => agent.agentId === "agent-executor"), "demo report agent should be visible to sales");
assert.ok(catalog.agents.find(agent => agent.agentId === "agent-executor").metrics.some(metric => metric.code === "order_count"));
assert.ok(catalog.chartTypes.includes("KPI") && catalog.chartTypes.includes("TABLE"));
assert.ok(catalog.templates.some(template => template.ownerType === "SYSTEM"), "system demo template should be listed");
results.catalog = { agents: catalog.agents.length, templates: catalog.templates.length };

// 2. Natural language generation: current-year monthly orders, customer ranking, trend and detail table.
const generated = await expectOk(sales.token, sales.department, "POST", "reports/assistant:generate", {
  question: "统计我今年每月开了多少单，按客户排名，展示趋势图和明细表",
  templateId: "",
  conversationId: "",
});
assert.equal(generated.status, 202);
assert.ok(generated.data.runId);
const run = await waitRun(sales, generated.data.runId);
assert.equal(run.state, "COMPLETED", JSON.stringify(run));
assert.equal(Number(run.result.kpi.order_count.value), 3, "2026 valid orders for sales: O1, O2, O4");
assert.ok(run.result.visualizations.some(item => item.type === "KPI"));
assert.ok(run.result.visualizations.some(item => item.type === "LINE"));
assert.ok(run.result.visualizations.some(item => item.type === "BAR"));
assert.ok(run.result.visualizations.some(item => item.type === "TABLE"));
assert.ok((run.dataset.rows || []).length >= 3);
assert.ok(run.evidence.sourceExecutions.length >= 1);
assertOwnerRows(run, "sales");
results.assistantGenerate = run.runId;

// 3. Explicit month filter matches the demo ERP monthly counts (2 valid orders, 650.00 gross profit in 2026-11).
const novSpec = JSON.parse(JSON.stringify(run.resolvedSpec));
novSpec.name = "2026-11 月度经营核对";
novSpec.filters = [{ field: "orderedAt", operator: "BETWEEN", value: ["2026-11-01T00:00:00+08:00", "2026-12-01T00:00:00+08:00"] }];
novSpec.metrics = [
  { code: "order_count", aggregation: "COUNT" },
  { code: "order_amount", aggregation: "SUM" },
  { code: "posted_gross_profit", aggregation: "SUM" },
];
const novQueued = await expectOk(sales.token, sales.department, "POST", "reports/preview", {
  templateId: "",
  reportId: "",
  spec: novSpec,
  question: "",
  filters: null,
  metrics: null,
  dimensions: null,
  visualizations: null,
  dataScope: null,
  name: "",
});
assert.equal(novQueued.status, 202);
const novRun = await waitRun(sales, novQueued.data.runId);
assert.equal(novRun.state, "COMPLETED", JSON.stringify(novRun));
assert.equal(Number(novRun.result.kpi.order_count.value), 2);
assert.equal(Number(novRun.result.kpi.order_amount.value), 2200);
assert.equal(Number(novRun.result.kpi.posted_gross_profit.value), 650);
assertOwnerRows(novRun, "sales");
results.preview = { runId: novRun.runId, orderCount: 2, grossProfit: 650 };

// 3.1 Cancelling a completed run must not overwrite its terminal state.
await expectError(sales.token, sales.department, "POST", "reports/runs/" + novRun.runId + "/cancel", {}, 409, "REPORT_RUN_STATE_CONFLICT");
// The console cancels by id in the request body (draft stop + run history action),
// so that form must resolve to the same report handler rather than the generic
// resource lookup, which would answer a bare NOT_FOUND.
await expectError(sales.token, sales.department, "POST", "reports/cancel", { id: novRun.runId, runId: novRun.runId }, 409, "REPORT_RUN_STATE_CONFLICT");
await expectError(sales.token, sales.department, "POST", "reports/cancel", { id: "", runId: "" }, 404, "REPORT_RUN_NOT_FOUND");
await expectError(sales.token, sales.department, "POST", "reports/cancel", { id: "not-a-uuid", runId: "not-a-uuid" }, 404, "REPORT_RUN_NOT_FOUND");
const afterCancel = (await expectOk(sales.token, sales.department, "GET", "reports/runs/" + novRun.runId)).data;
assert.equal(afterCancel.state, "COMPLETED", "terminal report runs must not be overwritten by a late cancel");
assert.ok((afterCancel.dataset.rows || []).length >= 1);

// 4. Sales cannot widen data scope to the department.
const widened = JSON.parse(JSON.stringify(novSpec));
widened.dataScope = { type: "CURRENT_DEPARTMENT" };
await expectError(sales.token, sales.department, "POST", "reports/preview", {
  templateId: "", reportId: "", spec: widened, question: "", filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
}, 403, "REPORT_DATA_SCOPE_DENIED");

// 5. Spec whitelist rejects unknown fields, client permission fields and forbidden content.
const badUnknown = JSON.parse(JSON.stringify(novSpec));
badUnknown.permissions = ["*"];
await expectError(sales.token, sales.department, "POST", "reports/preview", {
  templateId: "", reportId: "", spec: badUnknown, question: "", filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
}, 422, "REPORT_SPEC_INVALID");
const badSql = JSON.parse(JSON.stringify(novSpec));
badSql.filters = [{ field: "orderedAt", operator: "EQ", value: "'; DROP TABLE bridge.reports; --" }];
await expectError(sales.token, sales.department, "POST", "reports/preview", {
  templateId: "", reportId: "", spec: badSql, question: "", filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
}, 422, "REPORT_SPEC_FORBIDDEN");

// 6. Dataset pagination is bounded and drilldown filters the current user's detail rows.
const page = (await expectOk(sales.token, sales.department, "GET", `reports/runs/${novRun.runId}/dataset?page=1&pageSize=1`)).data;
assert.equal(page.rows.length, 1);
assert.ok(page.totalRows >= 1);
const secondDatasetPage = (await expectOk(sales.token, sales.department, "GET", `reports/runs/${novRun.runId}/dataset?page=2&pageSize=1`)).data;
assert.equal(secondDatasetPage.rows.length, 1);
assert.equal(secondDatasetPage.page, 2);
assert.equal(secondDatasetPage.totalRows, page.totalRows);
assert.notDeepEqual(secondDatasetPage.rows, page.rows, "SQL dataset pagination must advance to the next row");
await expectError(sales.token, sales.department, "POST", `reports/runs/${novRun.runId}/drilldown`, {
  dimension: "", value: "", metric: "", page: 1, pageSize: 100, filters: {},
}, 422, "REPORT_FIELD_DENIED");
const drill = (await expectOk(sales.token, sales.department, "POST", `reports/runs/${novRun.runId}/drilldown`, {
  dimension: "customer", value: "C-102", metric: "", page: 1, pageSize: 100, filters: {},
})).data;
assert.ok(drill.rows.length >= 1);
assert.ok(drill.rows.every(row => row.customer === "C-102"));
results.pagination = { totalRows: page.totalRows, drillRows: drill.rows.length };
// Extreme page values must clamp offsets safely instead of overflowing into a
// negative SQL OFFSET (HTTP 500) or wrapping back to the first page.
const extremeQuery = "page=2147483647&pageSize=100";
const extremeDataset = (await expectOk(sales.token, sales.department, "GET", `reports/runs/${novRun.runId}/dataset?${extremeQuery}`)).data;
assert.equal(extremeDataset.rows.length, 0, "extreme dataset page must be empty");
assert.equal(extremeDataset.page, 2147483647);
const extremeDrill = (await expectOk(sales.token, sales.department, "POST", `reports/runs/${novRun.runId}/drilldown`, {
  dimension: "customer", value: "C-102", metric: "", page: 2147483647, pageSize: 100, filters: {},
})).data;
assert.equal(extremeDrill.rows.length, 0, "extreme drilldown page must be empty");
for (const endpoint of ["reports/runs", "reports", "report-exports", "report-templates", "report-schedules", "report-notifications"]) {
  const extremeList = (await expectOk(sales.token, sales.department, "GET", `${endpoint}?${extremeQuery}`)).data;
  assert.equal(extremeList.items.length, 0, `${endpoint} extreme page must be empty`);
  assert.equal(extremeList.page, 2147483647, `${endpoint} must echo the requested page without wrapping`);
}

// 7. CSV export re-checks permissions and is downloadable as text/csv; another user cannot export it.
const exported = (await expectOk(sales.token, sales.department, "POST", `reports/runs/${novRun.runId}/export`, { fileType: "CSV", note: "smoke" })).data;
assert.equal(exported.fileStatus, "READY");
assert.match(exported.downloadUrl, /^\/api\/v1\/report-exports\/.+\/download$/);
const csvResponse = await fetch(base + exported.downloadUrl, {
  headers: { Authorization: "Bearer " + sales.token, "X-MoonBridge-Department": sales.department },
});
assert.equal(csvResponse.status, 200);
assert.ok((csvResponse.headers.get("content-type") || "").includes("text/csv"));
const csvText = await csvResponse.text();
assert.ok(csvText.includes("报表名称"));
assert.ok(csvText.includes("订单量"));
assert.ok(csvText.includes("C-102"));
assert.ok(csvText.includes("部分成功说明"));
assert.equal(exported.rowCount, novRun.dataset.totalRows);
await expectError(admin.token, admin.department, "POST", `reports/runs/${novRun.runId}/export`, { fileType: "CSV", note: "" }, 403, "REPORT_RUN_FORBIDDEN");
const exportView = (await expectOk(sales.token, sales.department, "GET", `report-exports/${exported.id}`)).data;
assert.equal(exportView.id, exported.id);
assert.equal(exportView.rowCount, exported.rowCount);
const adminExportView = (await expectOk(admin.token, admin.department, "GET", `report-exports/${exported.id}`)).data;
assert.equal(adminExportView.id, exported.id, "same-department auditor can still read restricted export metadata");
assert.equal(adminExportView.downloadUrl || "", "", "non-owner export metadata must not expose a download address");
assert.equal(adminExportView.fileRef || "", "", "non-owner export metadata must not expose a download file reference");
assert.equal(adminExportView.canDownload, false, "non-owner export metadata must report canDownload false");
const adminExportList = (await expectOk(admin.token, admin.department, "GET", "report-exports?page=1&pageSize=50")).data;
const adminExportRow = adminExportList.items.find(item => item.id === exported.id);
assert.ok(adminExportRow, "same-department auditor export list keeps restricted metadata");
assert.equal(adminExportRow.downloadUrl || "", "", "auditor export list must not expose a download address");
assert.equal(adminExportRow.canDownload, false, "auditor export list must report canDownload false");
// Local login always reports sales-east; use the admin's existing finance-only
// identity to exercise the forbidden branch rather than another auditor view.
await expectError(admin.token, "finance-only", "GET", `report-exports/${exported.id}`, undefined, 403, "REPORT_EXPORT_FORBIDDEN");
const restrictedRun = (await expectOk(admin.token, admin.department, "GET", `reports/runs/${novRun.runId}`)).data;
assert.equal(restrictedRun.dataRestricted, true);
assert.equal((restrictedRun.dataset?.schema || []).length, 0, "restricted run views must not expose historical dataset schema");
assert.equal(restrictedRun.dataset?.rows, undefined);
assert.equal(restrictedRun.resolvedSpec?.visualizations, undefined, "restricted run views must not expose historical field keys");
assert.equal(restrictedRun.resolvedSpec?.filters, undefined, "restricted run views must not expose historical filter fields");
assert.ok(!JSON.stringify(restrictedRun.resolvedSpec || {}).includes("orderId"), "restricted run views must not leak historical field keys");
const xlsxExport = (await expectOk(sales.token, sales.department, "POST", `reports/runs/${novRun.runId}/export`, { fileType: "XLSX", note: "" })).data;
const xlsxDownload = await downloadBinary(sales, xlsxExport.downloadUrl);
assert.equal(xlsxDownload.bytes.subarray(0, 4).toString("ascii"), "PK\u0003\u0004");
assert.ok(xlsxDownload.contentType.includes("spreadsheetml"));
const xlsxParts = unzipSync(new Uint8Array(xlsxDownload.bytes));
for (const part of ["[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/worksheets/sheet1.xml"]) assert.ok(xlsxParts[part], `missing XLSX part ${part}`);
assert.ok(strFromU8(xlsxParts["xl/worksheets/sheet1.xml"]).includes("order_count"));
const pdfExport = (await expectOk(sales.token, sales.department, "POST", `reports/runs/${novRun.runId}/export`, { fileType: "PDF", note: "" })).data;
const pdfDownload = await downloadBinary(sales, pdfExport.downloadUrl);
assert.equal(pdfDownload.bytes.subarray(0, 5).toString("ascii"), "%PDF-");
assert.ok(pdfDownload.contentType.includes("application/pdf"));
results.export = { exportId: exported.id, rowCount: exported.rowCount, csvBytes: csvText.length, xlsxBytes: xlsxDownload.bytes.length, pdfBytes: pdfDownload.bytes.length };

const localDbPassword = path.join(process.env.MB_LOCAL_ROOT || path.join(process.env.LOCALAPPDATA || process.env.HOME || "", "MoonBridge-dev"), "dbpass");

// 8. Personal template create/edit/copy/publish review flow.
const personal = (await expectOk(sales.token, sales.department, "POST", "report-templates/save", {
  id: "",
  templateId: "",
  name: "我的月度开单分析",
  description: "按客户和月份查看有效订单量",
  ownerType: "PERSONAL",
  spec: novSpec,
  changeNote: "初始版本",
})).data;
assert.equal(personal.ownerType, "PERSONAL");
assert.equal(personal.version, 1);
assert.equal(personal.rev, 1);
const editBody = {
  id: personal.id,
  templateId: personal.id,
  name: "我的月度开单分析（更新）",
  description: "按客户和月份查看有效订单量与毛利",
  ownerType: "PERSONAL",
  spec: novSpec,
  changeNote: "补充说明",
};
await expectError(sales.token, sales.department, "POST", "report-templates/save", editBody, 428, "IF_MATCH_REQUIRED");
const edited = (await expectOk(sales.token, sales.department, "POST", "report-templates/save", editBody, { "If-Match": `"${personal.rev}"` })).data;
assert.equal(edited.version, 2);
const versions = (await expectOk(sales.token, sales.department, "GET", `report-templates/${personal.id}/versions`)).data;
assert.ok(versions.versions.length >= 2);
// Template list SQL must execute and its ownerType/status/keyword filters must
// apply to every visibility branch, not only the explicit-grant branch.
const templateList = (await expectOk(sales.token, sales.department, "GET", "report-templates?page=1&pageSize=50")).data;
assert.ok(templateList.items.some(template => template.id === personal.id), "template list must return the caller's personal template");
const filteredTemplates = (await expectOk(sales.token, sales.department, "GET", "report-templates?status=ACTIVE&ownerType=PERSONAL&q=" + encodeURIComponent("月度开单分析"))).data;
assert.ok(filteredTemplates.items.every(template => template.status === "ACTIVE" && template.ownerType === "PERSONAL"), "template list filters must apply to every visibility branch");
assert.ok(filteredTemplates.items.some(template => template.id === personal.id), "filtered template list must include the matching personal template");
const archivedTemplates = (await expectOk(sales.token, sales.department, "GET", "report-templates?status=ARCHIVED&page=1&pageSize=50")).data;
assert.ok(archivedTemplates.items.every(template => template.status === "ARCHIVED"), "archived filter must exclude active personal templates");
const noTemplates = (await expectOk(sales.token, sales.department, "GET", "report-templates?q=" + encodeURIComponent("__no_such_template_keyword_zz__"))).data;
assert.equal(noTemplates.total, 0, "keyword filter must not fall back to unfiltered rows");
assert.equal(noTemplates.items.length, 0);

const systemTemplate = catalog.templates.find(template => template.ownerType === "SYSTEM");
assert.ok(systemTemplate);
const isolated = { token: sales.token, department: "finance-only" };
let isolatedBinding;
if (fs.existsSync(localDbPassword)) {
  const { default: pg } = await import("pg");
  const fixture = new pg.Client({ host: "127.0.0.1", port: Number(process.env.MB_LOCAL_PG_PORT || 55439), database: "moonbridge_local", user: "mbtest", password: fs.readFileSync(localDbPassword, "utf8").trim(), ssl: false });
  await fixture.connect();
  try {
    const inserted = await fixture.query("insert into bridge.bindings(subject,department,client,agent,token_hash,person_scopes,client_scopes,agent_scopes,valid_until) select subject,'finance-only',client,agent,token_hash,'{}','{}','{}',now()+interval '1 hour' from bridge.bindings where subject='sales' and department='sales-east' and client='console' and agent='' on conflict(subject,department,client,agent) do update set active=true,valid_until=excluded.valid_until,person_scopes='{}',client_scopes='{}',agent_scopes='{}' returning id", []);
    isolatedBinding = inserted.rows[0]?.id;
  } finally { await fixture.end(); }
}
const financeCatalog = (await expectOk(isolated.token, isolated.department, "GET", "reports/catalog")).data;
assert.equal(financeCatalog.templates.some(template => template.id === systemTemplate.id), false, "system template must not leak to an ungranted department");
if (isolatedBinding && fs.existsSync(localDbPassword)) {
  const { default: pg } = await import("pg");
  const fixture = new pg.Client({ host: "127.0.0.1", port: Number(process.env.MB_LOCAL_PG_PORT || 55439), database: "moonbridge_local", user: "mbtest", password: fs.readFileSync(localDbPassword, "utf8").trim(), ssl: false });
  await fixture.connect();
  try { await fixture.query("delete from bridge.bindings where id=$1", [isolatedBinding]); } finally { await fixture.end(); }
}
await expectError(sales.token, sales.department, "POST", "report-templates/grants/save", {
  templateId: personal.id, subjectType: "DEPARTMENT", subjectId: "finance-only", department: "finance-only", actions: ["VIEW", "USE"],
}, 403, "REPORT_TEMPLATE_FORBIDDEN");
const copied = (await expectOk(sales.token, sales.department, "POST", "report-templates/copy", {
  id: systemTemplate.id, templateId: systemTemplate.id, name: "系统模板副本", description: "",
})).data;
assert.equal(copied.ownerType, "PERSONAL");
assert.equal(copied.sourceTemplateId, systemTemplate.id);

// Generate from a template through the formal run endpoint.
const templateRunQueued = await expectOk(sales.token, sales.department, "POST", "reports/runs", {
  templateId: personal.id,
  reportId: "",
  spec: null,
  question: "使用我的模板生成",
  filters: null,
  metrics: null,
  dimensions: null,
  visualizations: null,
  dataScope: null,
  name: "",
});
assert.equal(templateRunQueued.status, 202);
const templateRun = await waitRun(sales, templateRunQueued.data.runId);
assert.equal(templateRun.state, "COMPLETED", JSON.stringify(templateRun));
assert.equal(Number(templateRun.result.kpi.order_count.value), 2);
assertOwnerRows(templateRun, "sales");

// Disabled templates must not be usable through explicit grants or administrator
// status, and an inactive template must fail closed on every generation path.
const adminGrantBody = {
  templateId: personal.id, subjectType: "USER", subjectId: "admin", department: sales.department, actions: ["USE", "VIEW", "USE"],
};
await expectError(sales.token, sales.department, "POST", "report-templates/grants/save", adminGrantBody, 428, "IF_MATCH_REQUIRED");
await expectError(sales.token, sales.department, "POST", "report-templates/grants/save", adminGrantBody, 412, "REVISION_CHANGED", { "If-Match": `"${edited.rev + 1}"` });
const grantSaved = (await expectOk(sales.token, sales.department, "POST", "report-templates/grants/save", adminGrantBody, { "If-Match": `"${edited.rev}"` })).data;
assert.equal(grantSaved.rev, edited.rev + 1, "grant save must advance the template revision");
assert.ok((grantSaved.grants || []).some(grant => grant.subjectId === "admin"), "saved grant must be listed");
assert.deepEqual((grantSaved.grants || []).find(grant => grant.subjectId === "admin").actions, ["VIEW", "USE"], "duplicate grant actions must be canonical and deduplicated");
if (fs.existsSync(localDbPassword)) {
  const { default: pg } = await import("pg");
  const db = new pg.Client({ host: "127.0.0.1", port: Number(process.env.MB_LOCAL_PG_PORT || 55439), database: "moonbridge_local", user: "mbtest", password: fs.readFileSync(localDbPassword, "utf8").trim(), ssl: false });
  await db.connect();
  try {
    await db.query("insert into bridge.org_assignments(subject,department,role_id,updated_by) values('grant-fixture-employee',$1,'role-employee','report-smoke'),('grant-fixture-manager',$1,'role-manager','report-smoke') on conflict(subject,department) do update set role_id=excluded.role_id", [sales.department]);
    await expectError(sales.token, sales.department, "POST", "report-templates/grants/save", {
      templateId: personal.id, subjectType: "ROLE", subjectId: "role-manager", department: sales.department, actions: ["VIEW", "USE"],
    }, 403, "ROLE_GRANT_EXCEEDS_MANAGER", { "If-Match": `"${grantSaved.rev}"` });
    const roleGrantSaved = (await expectOk(sales.token, sales.department, "POST", "report-templates/grants/save", {
      templateId: personal.id, subjectType: "ROLE", subjectId: "role-employee", department: sales.department, actions: ["VIEW", "USE"],
    }, { "If-Match": `"${grantSaved.rev}"` })).data;
    assert.equal(roleGrantSaved.rev, grantSaved.rev + 1);
    assert.ok(roleGrantSaved.grants.some(grant => grant.subjectType === "ROLE" && grant.subjectId === "role-employee"));
  } finally {
    await db.query("delete from bridge.org_assignments where subject in ('grant-fixture-employee','grant-fixture-manager')");
    await db.end();
  }
}
await expectOk(sales.token, sales.department, "POST", "report-templates/publish", {
  id: personal.id, templateId: personal.id, action: "disable", note: "临时停用验证",
});
const disabledTemplate = (await expectOk(admin.token, admin.department, "GET", `report-templates/${personal.id}`)).data;
assert.equal(disabledTemplate.status, "DISABLED");
assert.equal(disabledTemplate.canUse, false);
assert.equal((disabledTemplate.actions || []).includes("USE"), false);
await expectError(admin.token, admin.department, "POST", "reports/preview", {
  templateId: personal.id, reportId: "", spec: null, question: "", filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
}, 409, "REPORT_TEMPLATE_INACTIVE");
await expectError(admin.token, admin.department, "POST", "reports/save", {
  id: "", reportId: "", name: "停用模板保存", description: "", businessType: "销售月度分析", templateId: personal.id, templateVersion: disabledTemplate.version, spec: novSpec, filters: {},
}, 409, "REPORT_TEMPLATE_INACTIVE");
await expectOk(sales.token, sales.department, "POST", "report-templates/publish", {
  id: personal.id, templateId: personal.id, action: "enable", note: "恢复启用",
});
// Deleting a grant uses the same template revision guard and bumps rev.
const enabledTemplate = (await expectOk(sales.token, sales.department, "GET", `report-templates/${personal.id}`)).data;
const adminGrant = (enabledTemplate.grants || []).find(grant => grant.subjectId === "admin");
assert.ok(adminGrant, "template owner must see saved grants");
const grantDeleteBody = { templateId: personal.id, grantId: adminGrant.id };
await expectError(sales.token, sales.department, "POST", "report-templates/grants/delete", grantDeleteBody, 428, "IF_MATCH_REQUIRED");
await expectError(sales.token, sales.department, "POST", "report-templates/grants/delete", grantDeleteBody, 412, "REVISION_CHANGED", { "If-Match": `"${enabledTemplate.rev + 1}"` });
const grantDeleted = (await expectOk(sales.token, sales.department, "POST", "report-templates/grants/delete", grantDeleteBody, { "If-Match": `"${enabledTemplate.rev}"` })).data;
assert.equal(grantDeleted.rev, enabledTemplate.rev + 1, "grant delete must advance the template revision");
assert.equal((grantDeleted.grants || []).some(grant => grant.id === adminGrant.id), false, "deleted grant must not remain");

// Submit personal template for department publication, then review.
const submitted = (await expectOk(sales.token, sales.department, "POST", "report-templates/publish", {
  id: personal.id, templateId: personal.id, action: "submit", note: "申请部门发布",
})).data;
assert.equal(submitted.status, "PENDING_REVIEW");
const pendingView = (await expectOk(sales.token, sales.department, "GET", `report-templates/${personal.id}`)).data;
assert.equal(pendingView.canEdit, false, "pending review templates must not advertise edit capability");
assert.equal((pendingView.actions || []).includes("EDIT"), false);
await expectError(sales.token, sales.department, "POST", "report-templates/save", {
  id: personal.id, templateId: personal.id, name: "待审核模板被修改", description: "待审核期间不得变更",
  ownerType: "PERSONAL", spec: novSpec, changeNote: "待审核期间修改应拒绝",
}, 409, "REPORT_TEMPLATE_STATE_CONFLICT", { "If-Match": `"${submitted.rev}"` });
await expectError(sales.token, sales.department, "POST", "report-templates/publish", {
  id: personal.id, templateId: personal.id, action: "enable", note: "待审核不可直接启用",
}, 409, "REPORT_TEMPLATE_STATE_CONFLICT");
await expectError(sales.token, sales.department, "POST", "report-templates/review", {
  id: personal.id, templateId: personal.id, decision: "approve", note: "self",
}, 403, "REPORT_TEMPLATE_FORBIDDEN");
const approved = (await expectOk(admin.token, admin.department, "POST", "report-templates/review", {
  id: personal.id, templateId: personal.id, decision: "approve", note: "同意发布",
})).data;
assert.equal(approved.status, "ACTIVE");
assert.equal(approved.ownerType, "DEPARTMENT");
assert.equal(approved.reviewedBy, "admin");
// Approval transfers ownership to the department: the original submitter may
// keep using it as a department member but must not edit, publish/disable,
// delete or manage grants on the shared department template.
const approvedView = (await expectOk(sales.token, sales.department, "GET", `report-templates/${personal.id}`)).data;
assert.ok(approvedView.actions.includes("USE"));
assert.equal(approvedView.actions.includes("EDIT"), false, "department template must not stay editable by its historical submitter");
assert.equal(approvedView.actions.includes("PUBLISH"), false, "department template must not stay publishable by its historical submitter");
await expectError(sales.token, sales.department, "POST", "report-templates/save", {
  id: personal.id, templateId: personal.id, name: "越权修改部门模板", description: "提交人不再拥有编辑权",
  ownerType: "PERSONAL", spec: novSpec, changeNote: "越权验证",
}, 403, "REPORT_TEMPLATE_FORBIDDEN");
await expectError(sales.token, sales.department, "POST", "report-templates/publish", {
  id: personal.id, templateId: personal.id, action: "disable", note: "越权停用验证",
}, 403, "REPORT_TEMPLATE_FORBIDDEN");
await expectError(sales.token, sales.department, "POST", "report-templates/delete", {
  id: personal.id, templateId: personal.id,
}, 403, "REPORT_TEMPLATE_FORBIDDEN");
results.templates = { personal: personal.id, version: edited.version, copied: copied.id, departmentApproved: approved.id };

// 9. Saved report save/list/refresh/compare/delete.
const saved = (await expectOk(sales.token, sales.department, "POST", "reports/save", {
  id: "",
  reportId: "",
  name: "我的月度开单",
  description: "持续关注自身订单量",
  businessType: "销售月度分析",
  templateId: personal.id,
  templateVersion: approved.version,
  spec: novSpec,
  filters: {},
})).data;
assert.ok(saved.id && saved.rev === 1);
const savedList = (await expectOk(sales.token, sales.department, "GET", "reports?page=1&pageSize=12&q=月度")).data;
assert.ok(savedList.items.some(item => item.id === saved.id));
const refreshed = await expectOk(sales.token, sales.department, "POST", "reports/refresh", { id: saved.id, reportId: saved.id, filters: {} });
assert.equal(refreshed.status, 202);
const refreshedRun = await waitRun(sales, refreshed.data.runId);
assert.equal(refreshedRun.state, "COMPLETED");
const compare = (await expectOk(sales.token, sales.department, "GET", `reports/runs/${refreshedRun.runId}/compare?baseRunId=${novRun.runId}`)).data;
assert.ok(compare.metrics.some(metric => metric.code === "order_count"));
// A refreshed saved report keeps its saved template version/name snapshot even
// after the template is renamed and bumped to a newer version.
const renamed = (await expectOk(admin.token, admin.department, "POST", "report-templates/save", {
  id: personal.id,
  templateId: personal.id,
  name: "我的月度开单分析（改名）",
  description: "按客户和月份查看有效订单量与毛利",
  ownerType: "PERSONAL",
  spec: novSpec,
  changeNote: "改名验证快照",
}, { "If-Match": `"${approved.rev}"` })).data;
assert.ok(renamed.version > approved.version);
const snapshotRefresh = await expectOk(sales.token, sales.department, "POST", "reports/refresh", { id: saved.id, reportId: saved.id, filters: {} });
assert.equal(snapshotRefresh.status, 202);
const snapshotRun = await waitRun(sales, snapshotRefresh.data.runId);
assert.equal(snapshotRun.state, "COMPLETED", JSON.stringify(snapshotRun));
assert.equal(snapshotRun.templateVersion, approved.version);
assert.equal(snapshotRun.templateName, approved.name);
// A saved report run keeps its own template binding: an explicit conflicting
// templateId is rejected, and an omitted templateId inherits the saved binding
// and its frozen snapshot instead of bypassing the template gate.
const otherTemplate = (await expectOk(sales.token, sales.department, "POST", "report-templates/save", {
  id: "", templateId: "", name: "我的第二份模板", description: "模板绑定一致性验证",
  ownerType: "PERSONAL", spec: novSpec, changeNote: "模板绑定一致性回归",
})).data;
assert.ok(otherTemplate.id && otherTemplate.id !== personal.id);
await expectError(sales.token, sales.department, "POST", "reports/runs", {
  templateId: otherTemplate.id, reportId: saved.id, spec: novSpec, question: "", filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
}, 422, "REPORT_TEMPLATE_MISMATCH");
const inheritedReply = await expectOk(sales.token, sales.department, "POST", "reports/runs", {
  templateId: "", reportId: saved.id, spec: null, question: "", filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
});
assert.equal(inheritedReply.status, 202);
const inheritedRun = await waitRun(sales, inheritedReply.data.runId);
assert.equal(inheritedRun.state, "COMPLETED", JSON.stringify(inheritedRun));
assert.equal(inheritedRun.templateVersion, approved.version);
assert.equal(inheritedRun.templateName, approved.name);
// Editing a saved report without a templateId keeps its binding, re-checks
// template USE permission and re-freezes the template snapshot; a client
// supplied templateVersion is ignored.
const updateSavedBody = {
  id: saved.id, reportId: saved.id, name: "我的月度开单（更新）", description: "更新后重新冻结模板快照",
  businessType: "销售月度分析", templateId: "", templateVersion: 0, spec: novSpec, filters: {},
};
await expectError(sales.token, sales.department, "POST", "reports/save", updateSavedBody, 428, "IF_MATCH_REQUIRED");
await expectError(sales.token, sales.department, "POST", "reports/save", updateSavedBody, 412, "REVISION_CHANGED", { "If-Match": `"${saved.rev + 1}"` });
const resaved = (await expectOk(sales.token, sales.department, "POST", "reports/save", updateSavedBody, { "If-Match": `"${saved.rev}"` })).data;
assert.equal(resaved.rev, saved.rev + 1, "saved report update must advance its revision");
assert.equal(resaved.templateId, personal.id);
assert.equal(resaved.templateVersion, renamed.version);
assert.equal(resaved.templateName, renamed.name);
// A client supplied reportId must resolve to a saved report owned by the caller,
// even when a complete spec is provided; cross-user or unknown ids fail closed.
for (const endpoint of ["reports/preview", "reports/runs"]) {
  await expectError(admin.token, admin.department, "POST", endpoint, {
    templateId: "", reportId: saved.id, spec: novSpec, question: "", filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
  }, 404, "REPORT_NOT_FOUND");
}
await expectError(sales.token, sales.department, "POST", "reports/runs", {
  templateId: "", reportId: randomUUID(), spec: novSpec, question: "", filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
}, 404, "REPORT_NOT_FOUND");
results.saved = { id: saved.id, refreshedRunId: refreshedRun.runId, compareMetrics: compare.metrics.length };

// 10. Run history, export list, and permission-limited refusal states.
const runList = (await expectOk(sales.token, sales.department, "GET", "reports/runs?page=1&pageSize=10&state=COMPLETED")).data;
assert.ok(runList.items.some(item => item.id === novRun.runId));
const exportList = (await expectOk(sales.token, sales.department, "GET", "report-exports?page=1&pageSize=20")).data;
assert.ok(exportList.items.some(item => item.id === exported.id));
const unavailable = await expectOk(sales.token, sales.department, "POST", "reports/assistant:generate", {
  question: "生成库存报表，按仓库排名",
  templateId: "",
  conversationId: "",
});
assert.equal(unavailable.status, 202);
const unavailableRun = await waitRun(sales, unavailable.data.runId);
assert.equal(unavailableRun.state, "PERMISSION_DENIED");
assert.ok(unavailableRun.errorMessage.includes("Agent") || unavailableRun.errorMessage.includes("报表"));
results.history = { runs: runList.total, exports: exportList.total, unavailableState: unavailableRun.state };
// Non-owner audit views of runs without a dataset (failed/denied/queued) must
// also withhold historical field keys from spec/resolvedSpec, while the owner
// still receives the full spec.
assert.ok(Array.isArray(unavailableRun.resolvedSpec?.filters), "owner run detail keeps full resolvedSpec");
const adminUnavailable = (await expectOk(admin.token, admin.department, "GET", `reports/runs/${unavailable.data.runId}`)).data;
assert.equal(adminUnavailable.resolvedSpec?.filters, undefined, "non-owner run detail hides filter fields even without dataset");
assert.equal(adminUnavailable.resolvedSpec?.dimensions, undefined, "non-owner run detail hides dimension fields even without dataset");
assert.equal(adminUnavailable.resolvedSpec?.visualizations, undefined, "non-owner run detail hides visualization columns even without dataset");

// 11. Admin scheduled / anomaly task API lifecycle, batching and notifications.
// A personal template owned by admin is not usable by another department member.
const adminPersonal = (await expectOk(admin.token, admin.department, "POST", "report-templates/save", {
  id: "", templateId: "", name: "管理员个人模板（定时权限门禁）", description: "仅拥有者可用",
  ownerType: "PERSONAL", spec: novSpec, changeNote: "模板权限回归",
})).data;
assert.ok(adminPersonal.id);
await expectError(sales.token, sales.department, "POST", "reports/runs", {
  templateId: adminPersonal.id, reportId: "", spec: null, question: "", filters: null,
  metrics: null, dimensions: null, visualizations: null, dataScope: null, name: "",
}, 403, "REPORT_TEMPLATE_FORBIDDEN");
// A schedule created from a saved report inherits that report's template
// binding; a conflicting templateId is rejected and stored template metadata
// always comes from the bound template row instead of the request body.
const adminSaved = (await expectOk(admin.token, admin.department, "POST", "reports/save", {
  id: "", reportId: "", name: "管理员的保存报表", description: "定时绑定一致性回归",
  businessType: "销售月度分析", templateId: systemTemplate.id, templateVersion: 999, spec: novSpec, filters: {},
})).data;
assert.equal(adminSaved.templateVersion, systemTemplate.version);
await expectError(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "", scheduleId: "", name: "冲突模板绑定的定时任务", kind: "SCHEDULE",
  templateId: adminPersonal.id, reportId: adminSaved.id, spec: novSpec,
  recipients: ["admin"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
}, 422, "REPORT_TEMPLATE_MISMATCH");
const inheritedSchedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "", scheduleId: "", name: "继承保存报表模板绑定的定时任务", kind: "SCHEDULE",
  templateId: "", reportId: adminSaved.id, spec: novSpec,
  recipients: ["admin"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
})).data;
assert.equal(inheritedSchedule.templateId, systemTemplate.id);
assert.equal(inheritedSchedule.templateVersion, systemTemplate.version);
assert.equal(inheritedSchedule.templateName, systemTemplate.name);
await expectError(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "", scheduleId: "", name: "未知异常指标任务", kind: "ANOMALY", templateId: systemTemplate.id, reportId: "", spec: novSpec,
  recipients: ["sales"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
  anomaly: { metric: "missing_metric", comparator: "BELOW", threshold: 5, severity: "warning" },
}, 422, "REPORT_SPEC_INVALID");
await expectError(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "", scheduleId: "", name: "重复接收人任务", kind: "SCHEDULE", templateId: systemTemplate.id, reportId: "", spec: novSpec,
  recipients: ["sales", "sales"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
}, 422, "REPORT_SPEC_INVALID");
// Explicitly supplied recipients must resolve to active console bindings in
// the schedule department; unknown names fail at save time instead of being
// silently skipped on every trigger.
await expectError(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "", scheduleId: "", name: "不存在的接收人任务", kind: "SCHEDULE", templateId: systemTemplate.id, reportId: "", spec: novSpec,
  recipients: ["missing-recipient"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
}, 422, "REPORT_SCHEDULE_RECIPIENT_INVALID");
// Wrong JSON field types must fail closed with 422 instead of being coerced
// into defaults (for example a string `enabled` enabling a schedule).
const scheduleTypePayload = {
  id: "", scheduleId: "", name: "非法输入类型任务", kind: "SCHEDULE", templateId: systemTemplate.id, reportId: "", spec: novSpec,
  recipients: ["admin"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
};
for (const [field, value] of [
  ["enabled", "false"],
  ["enabled", 0],
  ["hour", "8"],
  ["hour", 8.5],
  ["dayOfWeek", true],
  ["dayOfMonth", "1"],
  ["recipients", "admin"],
  ["recipients", ["admin", 7]],
  ["kind", 7],
  ["spec", "invalid"],
  ["anomaly", "invalid"],
]) {
  await expectError(admin.token, admin.department, "POST", "report-schedules/save", { ...scheduleTypePayload, [field]: value }, 422, "REPORT_SPEC_INVALID");
}
const schedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "",
  scheduleId: "",
  name: "销售月度异常检查",
  kind: "ANOMALY",
  templateId: systemTemplate.id,
  reportId: "",
  spec: novSpec,
  recipients: ["sales", "admin"],
  cadence: "DAILY",
  hour: 8,
  dayOfWeek: 1,
  dayOfMonth: 1,
  enabled: true,
  anomaly: { metric: "order_count", comparator: "BELOW", threshold: 5, severity: "warning" },
})).data;
assert.ok(schedule.id);
const secondSchedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "", scheduleId: "", name: "销售定时月报", kind: "SCHEDULE", templateId: systemTemplate.id, reportId: "", spec: novSpec,
  recipients: ["sales"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
})).data;
assert.ok(secondSchedule.id);
const restrictedSchedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "", scheduleId: "", name: "无模板授权接收人定时任务", kind: "SCHEDULE",
  templateId: adminPersonal.id, reportId: "", spec: novSpec,
  recipients: ["sales"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
})).data;
assert.ok(restrictedSchedule.id);
const linkedSchedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
  id: "", scheduleId: "", name: "关联保存报表的定时任务", kind: "SCHEDULE",
  templateId: "", reportId: adminSaved.id, spec: novSpec,
  recipients: ["admin"], cadence: "DAILY", hour: 8, dayOfWeek: 1, dayOfMonth: 1, enabled: true,
})).data;
assert.equal(linkedSchedule.reportId, adminSaved.id);
// A saved report still referenced by a schedule must not be deleted: the
// schedule's frozen provenance cannot be silently cleared.
await expectError(admin.token, admin.department, "POST", "reports/delete", {
  id: adminSaved.id, reportId: adminSaved.id,
}, 409, "REPORT_IN_USE", { "If-Match": `"${adminSaved.rev}"` });
// Updating an existing schedule requires a matching If-Match revision.
const scheduleUpdateBody = {
  id: inheritedSchedule.id,
  scheduleId: inheritedSchedule.id,
  name: "继承保存报表模板绑定的定时任务（已更新）",
  kind: "SCHEDULE",
  templateId: "",
  reportId: "",
  spec: novSpec,
  recipients: ["admin"],
  cadence: "DAILY",
  hour: 8,
  dayOfWeek: 1,
  dayOfMonth: 1,
  enabled: true,
};
await expectError(admin.token, admin.department, "POST", "report-schedules/save", scheduleUpdateBody, 428, "IF_MATCH_REQUIRED");
await expectError(admin.token, admin.department, "POST", "report-schedules/save", scheduleUpdateBody, 412, "REVISION_CHANGED", { "If-Match": `"${inheritedSchedule.rev + 1}"` });
const updatedSchedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", scheduleUpdateBody, { "If-Match": `"${inheritedSchedule.rev}"` })).data;
assert.equal(updatedSchedule.rev, inheritedSchedule.rev + 1);
assert.equal(updatedSchedule.templateId, systemTemplate.id);
assert.equal(updatedSchedule.templateVersion, systemTemplate.version);
assert.equal(updatedSchedule.templateName, systemTemplate.name);
assert.equal(updatedSchedule.reportId, adminSaved.id, "editing a schedule without reportId keeps its saved report reference");
await expectError(admin.token, admin.department, "POST", "report-schedules/save", {
  ...scheduleUpdateBody,
  templateId: adminPersonal.id,
  reportId: "",
}, 422, "REPORT_TEMPLATE_MISMATCH", { "If-Match": `"${updatedSchedule.rev}"` });
await expectError(admin.token, admin.department, "POST", "report-schedules/save", {
  ...scheduleUpdateBody,
  recipients: ["missing-recipient"],
}, 422, "REPORT_SCHEDULE_RECIPIENT_INVALID", { "If-Match": `"${updatedSchedule.rev}"` });
for (const [field, value] of [["enabled", "false"], ["hour", 8.5]]) {
  await expectError(admin.token, admin.department, "POST", "report-schedules/save", {
    ...scheduleUpdateBody,
    [field]: value,
  }, 422, "REPORT_SPEC_INVALID", { "If-Match": `"${updatedSchedule.rev}"` });
}
// Partial schedule updates preserve omitted options instead of resetting
// creation defaults: explicit false disables, then an omitted field keeps it.
const disabledSchedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
  id: updatedSchedule.id,
  scheduleId: updatedSchedule.id,
  name: "继承保存报表模板绑定的定时任务（停用）",
  enabled: false,
}, { "If-Match": `"${updatedSchedule.rev}"` })).data;
assert.equal(disabledSchedule.enabled, false);
assert.equal(disabledSchedule.kind, "SCHEDULE");
assert.deepEqual(disabledSchedule.recipients, ["admin"]);
assert.equal(disabledSchedule.cadence, "DAILY");
assert.equal(disabledSchedule.hour, 8);
assert.equal(disabledSchedule.dayOfWeek, 1);
assert.equal(disabledSchedule.dayOfMonth, 1);
assert.equal(disabledSchedule.templateId, systemTemplate.id);
assert.equal(disabledSchedule.reportId, adminSaved.id);
assert.equal(disabledSchedule.rev, updatedSchedule.rev + 1);
const inheritedDisabled = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
  id: disabledSchedule.id,
  scheduleId: disabledSchedule.id,
  name: "继承保存报表模板绑定的定时任务（局部更新）",
}, { "If-Match": `"${disabledSchedule.rev}"` })).data;
assert.equal(inheritedDisabled.enabled, false, "partial update must not re-enable a disabled schedule");
assert.equal(inheritedDisabled.kind, "SCHEDULE");
assert.deepEqual(inheritedDisabled.recipients, ["admin"]);
assert.equal(inheritedDisabled.cadence, "DAILY");
assert.equal(inheritedDisabled.hour, 8);
assert.equal(inheritedDisabled.dayOfWeek, 1);
assert.equal(inheritedDisabled.dayOfMonth, 1);
assert.equal(inheritedDisabled.templateId, systemTemplate.id);
assert.equal(inheritedDisabled.reportId, adminSaved.id);
assert.equal(inheritedDisabled.rev, disabledSchedule.rev + 1);
const schedules = (await expectOk(admin.token, admin.department, "GET", "report-schedules?page=1&pageSize=20")).data;
assert.ok(schedules.items.some(item => item.id === schedule.id));
assert.ok(schedules.items.some(item => item.id === secondSchedule.id));
let scheduleDeleteRev = schedule.rev;
if (fs.existsSync(localDbPassword) && process.env.MB_REPORT_SKIP_SCHEDULE_RUN !== "1") {
  const { default: pg } = await import("pg");
  const db = new pg.Client({
    host: "127.0.0.1",
    port: Number(process.env.MB_LOCAL_PG_PORT || 55439),
    database: "moonbridge_local",
    user: "mbtest",
    password: fs.readFileSync(localDbPassword, "utf8").trim(),
    ssl: false,
  });
  await db.connect();
  try {
    await db.query("update bridge.report_schedules set next_run_at=now(), enabled=true where id in ($1,$2,$3,$4)", [schedule.id, secondSchedule.id, restrictedSchedule.id, linkedSchedule.id]);
    let scheduledRun, secondScheduledRun, adminScheduledRun, linkedScheduledRun;
    const deadline = Date.now() + 30000;
    while (Date.now() < deadline) {
      const list = (await expectOk(sales.token, sales.department, "GET", "reports/runs?page=1&pageSize=50")).data.items || [];
      scheduledRun = list.find(item => item.scheduleId === schedule.id);
      secondScheduledRun = list.find(item => item.scheduleId === secondSchedule.id);
      const adminRuns = (await expectOk(admin.token, admin.department, "GET", "reports/runs?page=1&pageSize=50")).data.items || [];
      adminScheduledRun = adminRuns.find(item => item.scheduleId === schedule.id && item.requestedBy === "admin");
      linkedScheduledRun = adminRuns.find(item => item.scheduleId === linkedSchedule.id);
      if (scheduledRun && secondScheduledRun && adminScheduledRun && linkedScheduledRun) break;
      await new Promise(resolve => setTimeout(resolve, 500));
    }
    assert.ok(scheduledRun, "worker should trigger the due scheduled report within the maintenance window");
    assert.ok(secondScheduledRun, "a second schedule due in the same batch must not be skipped");
    assert.ok(adminScheduledRun, "the second recipient must run under their own binding");
    assert.ok(linkedScheduledRun, "a schedule linked to a saved report must trigger");
    assert.equal(linkedScheduledRun.reportId, adminSaved.id, "scheduled runs must keep the schedule's saved report linkage");
    assert.equal(linkedScheduledRun.templateId, systemTemplate.id);
    assert.equal(linkedScheduledRun.templateVersion, systemTemplate.version);
    assert.equal(scheduledRun.requestedBy, "sales");
    assert.equal(scheduledRun.trigger, "SCHEDULE");
    const completed = await waitRun(sales, scheduledRun.runId);
    const linkedCompleted = await waitRun(admin, linkedScheduledRun.runId);
    assert.equal(completed.state, "COMPLETED", JSON.stringify(completed));
    assert.equal(linkedCompleted.state, "COMPLETED", JSON.stringify(linkedCompleted));
    const linkedSaved = (await expectOk(admin.token, admin.department, "GET", "reports?page=1&pageSize=50")).data.items.find(item => item.id === adminSaved.id);
    assert.ok(linkedSaved, "admin saved report must remain listed after the schedule run");
    assert.equal(linkedSaved.lastRunId, linkedScheduledRun.runId, "owner-recipient scheduled run must become the saved report lastRun");
    assert.equal(linkedSaved.lastRun?.runId, linkedScheduledRun.runId);
    assert.equal(linkedSaved.lastRun?.state, "COMPLETED");
    assert.equal(Number(completed.result.kpi.order_count.value), 2);
    assertOwnerRows(completed, "sales");
    await waitRun(sales, secondScheduledRun.runId);
    let restrictedSkip;
    for (let i = 0; i < 40 && !restrictedSkip; i++) {
      const events = await db.query("select details from bridge.events where action='report.schedule.skipped' and details->>'scheduleId'=$1 and details->>'reason'='TEMPLATE_FORBIDDEN' order by seq desc limit 1", [restrictedSchedule.id]);
      restrictedSkip = events.rows[0]?.details;
      if (!restrictedSkip) await new Promise(resolve => setTimeout(resolve, 300));
    }
    assert.ok(restrictedSkip, "scheduled recipient without template USE permission must be skipped");
    assert.equal(restrictedSkip.recipient, "sales");
    const restrictedRecipientRuns = (await expectOk(sales.token, sales.department, "GET", "reports/runs?page=1&pageSize=50")).data.items || [];
    assert.equal(restrictedRecipientRuns.some(item => item.scheduleId === restrictedSchedule.id), false, "unauthorized recipient must not receive a run from a restricted template");
    let anomaly;
    for (let i = 0; i < 20 && !anomaly; i++) {
      const events = await db.query("select details from bridge.events where action='report.anomaly.detected' and details->>'scheduleId'=$1 order by seq desc limit 1", [schedule.id]);
      anomaly = events.rows[0]?.details;
      if (!anomaly) await new Promise(resolve => setTimeout(resolve, 300));
    }
    assert.ok(anomaly, "anomaly Agent rule should emit a detected event after the scheduled run completes");
    assert.equal(anomaly.metric, "order_count");
    const salesNotifications = (await expectOk(sales.token, sales.department, "GET", "report-notifications?page=1&pageSize=50")).data;
    const anomalyNotification = salesNotifications.items.find(item => item.runId === scheduledRun.runId && item.kind === "ANOMALY");
    assert.ok(anomalyNotification, "anomaly must create an in-app notification for the recipient");
    const secondNotification = salesNotifications.items.find(item => item.runId === secondScheduledRun.runId && item.kind === "SCHEDULE");
    assert.ok(secondNotification, "scheduled report must create an in-app notification");
    const adminMetrics = (await expectOk(admin.token, admin.department, "GET", "reports/metrics")).data;
    const adminNotifications = (await expectOk(admin.token, admin.department, "GET", "report-notifications?page=1&pageSize=50")).data;
    assert.equal(adminMetrics.unreadNotifications, adminNotifications.unread, "report metrics unread count must match the caller's own notifications");
    await expectOk(sales.token, sales.department, "POST", "report-notifications/read", { id: anomalyNotification.id, notificationId: anomalyNotification.id });
    const readAll = (await expectOk(sales.token, sales.department, "POST", "report-notifications/read-all", {})).data;
    assert.ok(readAll.readCount >= 1, "read-all must mark the remaining unread notifications");
    const allRead = (await expectOk(sales.token, sales.department, "GET", "report-notifications?page=1&pageSize=50")).data;
    assert.equal(allRead.unread, 0);
    assert.ok(allRead.items.every(item => item.status === "READ"));
    const readAllAgain = (await expectOk(sales.token, sales.department, "POST", "report-notifications/read-all", {})).data;
    assert.equal(readAllAgain.readCount, 0, "read-all must be a no-op when no unread rows remain");
    await expectError(sales.token, sales.department, "POST", "report-notifications/subscription", { scheduleId: schedule.id, enabled: "false" }, 422, "REPORT_SUBSCRIPTION_INVALID");
    await expectOk(sales.token, sales.department, "POST", "report-notifications/subscription", { scheduleId: schedule.id, enabled: false });
    await db.query("update bridge.report_schedules set next_run_at=now(), enabled=true where id=$1", [schedule.id]);
    let adminFollowup;
    for (let i = 0; i < 25 && !adminFollowup; i++) {
      const adminRuns = (await expectOk(admin.token, admin.department, "GET", "reports/runs?page=1&pageSize=50")).data.items || [];
      adminFollowup = adminRuns.find(item => item.scheduleId === schedule.id && item.requestedBy === "admin" && item.id !== adminScheduledRun.id);
      if (!adminFollowup) await new Promise(resolve => setTimeout(resolve, 400));
    }
    assert.ok(adminFollowup, "unsubscribing one recipient must not block other recipients");
    const salesFollowup = (await expectOk(sales.token, sales.department, "GET", "reports/runs?page=1&pageSize=50")).data.items.find(item => item.scheduleId === schedule.id && item.id !== scheduledRun.id);
    assert.equal(salesFollowup, undefined, "unsubscribed recipient must not receive a new scheduled run");
    let states = [];
    for (let i = 0; i < 30; i++) {
      states = (await db.query("select binding::text, recipient, last_state from bridge.report_schedule_states where schedule_id=$1 order by recipient", [schedule.id])).rows;
      if (states.length === 2) break;
      await new Promise(resolve => setTimeout(resolve, 300));
    }
    assert.equal(states.length, 2, "each recipient must keep an independent anomaly baseline");
    assert.equal(new Set(states.map(row => row.binding)).size, 2, "anomaly baselines must be keyed by recipient binding");
    for (const row of states) assert.ok(Number.isFinite(Number(row.last_state)), "recipient baseline must persist the observed metric value");
    const adminScheduleView = (await expectOk(admin.token, admin.department, "GET", "report-schedules?page=1&pageSize=20")).data.items.find(item => item.id === schedule.id);
    const adminState = states.find(row => row.recipient === "admin");
    assert.equal(adminScheduleView.lastState, adminState.last_state, "schedule view must expose only the viewer's own anomaly baseline");
    // Metadata-only updates keep per-recipient baselines; changing the anomaly
    // rule resets them so the next run observes again.
    const renamedSchedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
      id: schedule.id, scheduleId: schedule.id, name: "销售月度异常检查（改名）", enabled: true,
    }, { "If-Match": `"${adminScheduleView.rev}"` })).data;
    assert.equal(renamedSchedule.rev, adminScheduleView.rev + 1);
    const keptStates = (await db.query("select count(*)::int as count from bridge.report_schedule_states where schedule_id=$1", [schedule.id])).rows[0].count;
    assert.equal(keptStates, 2, "metadata-only schedule edits must keep anomaly baselines");
    const ruleChangedSchedule = (await expectOk(admin.token, admin.department, "POST", "report-schedules/save", {
      id: schedule.id, scheduleId: schedule.id, name: "销售月度异常检查（改名）",
      anomaly: { metric: "order_count", comparator: "ABOVE", threshold: 999, severity: "info" },
    }, { "If-Match": `"${renamedSchedule.rev}"` })).data;
    assert.equal(ruleChangedSchedule.rev, renamedSchedule.rev + 1);
    const clearedStates = (await db.query("select count(*)::int as count from bridge.report_schedule_states where schedule_id=$1", [schedule.id])).rows[0].count;
    assert.equal(clearedStates, 0, "changing the anomaly rule must clear old recipient baselines");
    scheduleDeleteRev = ruleChangedSchedule.rev;
    await expectOk(sales.token, sales.department, "POST", "report-notifications/subscription", { scheduleId: schedule.id, enabled: true });
    results.scheduleRun = { runId: scheduledRun.runId, secondRunId: secondScheduledRun.runId, requestedBy: scheduledRun.requestedBy, anomalySeverity: anomaly.severity, notificationId: anomalyNotification.id, adminFollowupRunId: adminFollowup.id };
    // The due claim, next_run_at advance and queued runs must commit in one
    // transaction. Inject a failure while inserting the fixture schedule's run
    // and verify the whole pass rolls back: the occurrence stays due and is
    // retried after the fault clears instead of being skipped without a run.
    const atomicFixture = (await db.query(
      "insert into bridge.report_schedules(name,kind,template_id,template_version,template_name,report_id,spec,owner,department,recipients,cadence,hour,day_of_week,day_of_month,enabled,next_run_at,anomaly,created_by) " +
      "select '调度器事务原子性回归', 'SCHEDULE', template_id, template_version, template_name, report_id, spec, owner, department, '[\"admin\"]'::jsonb, cadence, hour, day_of_week, day_of_month, false, now(), '{}'::jsonb, owner " +
      "from bridge.report_schedules where id=$1 returning id",
      [secondSchedule.id],
    )).rows[0]?.id;
    assert.ok(atomicFixture, "atomic scheduler fixture must be inserted");
    try {
      await db.query("drop trigger if exists report_schedule_tick_fault_trigger on bridge.report_runs");
      await db.query("drop function if exists bridge.report_schedule_tick_fault()");
      await db.query("drop sequence if exists bridge.report_schedule_tick_fault_seq");
      await db.query("create sequence bridge.report_schedule_tick_fault_seq");
      await db.query("grant usage, select, update on sequence bridge.report_schedule_tick_fault_seq to public");
      await db.query(
        "create or replace function bridge.report_schedule_tick_fault() returns trigger language plpgsql as $$ " +
        "begin if NEW.schedule_id = '" + atomicFixture + "'::uuid then " +
        "perform nextval('bridge.report_schedule_tick_fault_seq'); " +
        "raise exception 'injected scheduler tick failure'; end if; return NEW; end $$",
      );
      await db.query("create trigger report_schedule_tick_fault_trigger before insert on bridge.report_runs for each row execute function bridge.report_schedule_tick_fault()");
      await db.query("update bridge.report_schedules set enabled=true, next_run_at=now() where id=$1", [atomicFixture]);
      let faultFired = false;
      const faultDeadline = Date.now() + 20000;
      while (Date.now() < faultDeadline && !faultFired) {
        const probe = (await db.query("select last_value, is_called from bridge.report_schedule_tick_fault_seq")).rows[0];
        faultFired = Boolean(probe?.is_called);
        if (!faultFired) await new Promise(resolve => setTimeout(resolve, 250));
      }
      assert.ok(faultFired, "worker scheduler must attempt the due fixture and hit the injected failure");
      await new Promise(resolve => setTimeout(resolve, 400));
      const afterFailure = (await db.query("select next_run_at <= now() as still_due, last_run_at, enabled from bridge.report_schedules where id=$1", [atomicFixture])).rows[0];
      assert.equal(afterFailure?.enabled, true);
      assert.equal(afterFailure?.still_due, true, "a failed scheduler pass must roll back next_run_at so the occurrence remains due");
      assert.equal(afterFailure?.last_run_at, null, "a failed scheduler pass must not persist last_run_at");
      const partialRuns = (await db.query("select count(*)::int as count from bridge.report_runs where schedule_id=$1", [atomicFixture])).rows[0].count;
      assert.equal(partialRuns, 0, "a failed scheduler pass must not leave partial run rows behind");
      await db.query("drop trigger if exists report_schedule_tick_fault_trigger on bridge.report_runs");
      await db.query("drop function if exists bridge.report_schedule_tick_fault()");
      let atomicRun;
      const retryDeadline = Date.now() + 20000;
      while (Date.now() < retryDeadline && !atomicRun) {
        atomicRun = (await db.query("select id from bridge.report_runs where schedule_id=$1", [atomicFixture])).rows[0];
        if (!atomicRun) await new Promise(resolve => setTimeout(resolve, 300));
      }
      assert.ok(atomicRun, "the rolled back schedule must be retried on a later tick");
      const advanced = (await db.query("select next_run_at > now() as advanced from bridge.report_schedules where id=$1", [atomicFixture])).rows[0];
      assert.equal(advanced?.advanced, true, "a successful retry must advance next_run_at with the queued run");
      await db.query("update bridge.report_schedules set enabled=false where id=$1", [atomicFixture]);
      const settleDeadline = Date.now() + 15000;
      while (Date.now() < settleDeadline) {
        const state = (await db.query("select state from bridge.report_runs where id=$1", [atomicRun.id])).rows[0]?.state;
        if (state && !["QUEUED", "RUNNING", "DRAFT", "VALIDATING"].includes(state)) break;
        await new Promise(resolve => setTimeout(resolve, 300));
      }
      results.scheduleAtomic = { faultFired, retriedRunId: atomicRun.id };
    } finally {
      await db.query("drop trigger if exists report_schedule_tick_fault_trigger on bridge.report_runs").catch(() => {});
      await db.query("drop function if exists bridge.report_schedule_tick_fault()").catch(() => {});
      await db.query("drop sequence if exists bridge.report_schedule_tick_fault_seq").catch(() => {});
      const fixtureRuns = (await db.query("select id from bridge.report_runs where schedule_id=$1", [atomicFixture]).catch(() => ({ rows: [] }))).rows;
      const fixtureRunIds = fixtureRuns.map(row => row.id);
      if (fixtureRunIds.length > 0) {
        await db.query("delete from bridge.resources where kind='jobs' and target = any($1::text[])", [fixtureRunIds]).catch(() => {});
        await db.query("delete from bridge.report_runs where id = any($1::uuid[])", [fixtureRunIds]).catch(() => {});
      }
      await db.query("delete from bridge.report_schedules where id=$1", [atomicFixture]).catch(() => {});
    }
    // Completion side effects for anomaly schedules (detected/alert/notification
    // events, in-app notification and the recipient baseline) must commit
    // atomically. Inject a failure while upserting the baseline and verify the
    // earlier notification and events roll back with it.
    const afterFixture = (await db.query(
      "insert into bridge.report_schedules(name,kind,template_id,template_version,template_name,report_id,spec,owner,department,recipients,cadence,hour,day_of_week,day_of_month,enabled,next_run_at,anomaly,created_by) " +
      "select '异常回调事务原子性回归', 'ANOMALY', template_id, template_version, template_name, null, spec, owner, department, '[\"sales\"]'::jsonb, cadence, hour, day_of_week, day_of_month, false, now(), " +
      "'{\"metric\":\"order_count\",\"comparator\":\"BELOW\",\"threshold\":5,\"severity\":\"warning\"}'::jsonb, owner " +
      "from bridge.report_schedules where id=$1 returning id",
      [secondSchedule.id],
    )).rows[0]?.id;
    assert.ok(afterFixture, "after-run atomicity fixture must be inserted");
    try {
      await db.query("drop trigger if exists report_schedule_after_fault_trigger on bridge.report_schedule_states");
      await db.query("drop function if exists bridge.report_schedule_after_fault()");
      await db.query("drop sequence if exists bridge.report_schedule_after_fault_seq");
      await db.query("create sequence bridge.report_schedule_after_fault_seq");
      await db.query("grant usage, select, update on sequence bridge.report_schedule_after_fault_seq to public");
      await db.query(
        "create or replace function bridge.report_schedule_after_fault() returns trigger language plpgsql as $$ " +
        "begin if NEW.schedule_id = '" + afterFixture + "'::uuid then " +
        "perform nextval('bridge.report_schedule_after_fault_seq'); " +
        "raise exception 'injected anomaly baseline failure'; end if; return NEW; end $$",
      );
      await db.query("create trigger report_schedule_after_fault_trigger before insert or update on bridge.report_schedule_states for each row execute function bridge.report_schedule_after_fault()");
      await db.query("update bridge.report_schedules set enabled=true, next_run_at=now() where id=$1", [afterFixture]);
      let afterFaultFired = false;
      const afterFaultDeadline = Date.now() + 20000;
      while (Date.now() < afterFaultDeadline && !afterFaultFired) {
        const probe = (await db.query("select last_value, is_called from bridge.report_schedule_after_fault_seq")).rows[0];
        afterFaultFired = Boolean(probe?.is_called);
        if (!afterFaultFired) await new Promise(resolve => setTimeout(resolve, 250));
      }
      assert.ok(afterFaultFired, "worker anomaly after-run must attempt the baseline upsert and hit the injected failure");
      let afterRunId;
      const afterRunDeadline = Date.now() + 15000;
      while (Date.now() < afterRunDeadline && !afterRunId) {
        afterRunId = (await db.query("select id from bridge.report_runs where schedule_id=$1 order by created_at desc limit 1", [afterFixture])).rows[0]?.id;
        if (!afterRunId) await new Promise(resolve => setTimeout(resolve, 250));
      }
      assert.ok(afterRunId, "fault fixture must produce an anomaly run");
      const afterRunState = (await db.query("select state from bridge.report_runs where id=$1", [afterRunId])).rows[0]?.state;
      assert.equal(afterRunState, "COMPLETED", "the run itself stays completed when after-run side effects roll back");
      await new Promise(resolve => setTimeout(resolve, 500));
      const anomalyNotices = (await db.query("select count(*)::int as count from bridge.report_notifications where run_id=$1 and kind='ANOMALY'", [afterRunId])).rows[0].count;
      assert.equal(anomalyNotices, 0, "failed baseline upsert must roll back the anomaly notification");
      const afterEvents = (await db.query("select count(*)::int as count from bridge.events where ref = any($1::text[]) and action in ('report.anomaly.detected','report.anomaly.alert','report.notification.created')", [[afterRunId, afterFixture]])).rows[0].count;
      assert.equal(afterEvents, 0, "failed baseline upsert must roll back anomaly and notification events");
      const afterBaselines = (await db.query("select count(*)::int as count from bridge.report_schedule_states where schedule_id=$1", [afterFixture])).rows[0].count;
      assert.equal(afterBaselines, 0, "failed baseline upsert must not leave a baseline row");
      await db.query("update bridge.report_schedules set enabled=false where id=$1", [afterFixture]);
      results.scheduleAfterAtomic = { faultFired: afterFaultFired, runId: afterRunId };
    } finally {
      await db.query("drop trigger if exists report_schedule_after_fault_trigger on bridge.report_schedule_states").catch(() => {});
      await db.query("drop function if exists bridge.report_schedule_after_fault()").catch(() => {});
      await db.query("drop sequence if exists bridge.report_schedule_after_fault_seq").catch(() => {});
      const fixtureRuns = (await db.query("select id from bridge.report_runs where schedule_id=$1", [afterFixture]).catch(() => ({ rows: [] }))).rows;
      const fixtureRunIds = fixtureRuns.map(row => row.id);
      await db.query("delete from bridge.report_notifications where schedule_id=$1", [afterFixture]).catch(() => {});
      await db.query("delete from bridge.report_schedule_states where schedule_id=$1", [afterFixture]).catch(() => {});
      await db.query("delete from bridge.events where ref = any($1::text[])", [[afterFixture, ...fixtureRunIds]]).catch(() => {});
      if (fixtureRunIds.length > 0) {
        await db.query("delete from bridge.resources where kind='jobs' and target = any($1::text[])", [fixtureRunIds]).catch(() => {});
        await db.query("delete from bridge.report_runs where id = any($1::uuid[])", [fixtureRunIds]).catch(() => {});
      }
      await db.query("delete from bridge.report_schedules where id=$1", [afterFixture]).catch(() => {});
    }
    // Failure notifications must persist the notification row and its audit
    // event in one transaction. Queue a schedule whose recipient is denied the
    // department data scope, inject a failure while inserting the notification
    // audit event, and verify the notification row rolls back while the failed
    // run stays committed. Clearing the fault and retrying must persist the
    // notification together with exactly one run failure event.
    const failureFixture = (await db.query(
      "insert into bridge.report_schedules(name,kind,template_id,template_version,template_name,report_id,spec,owner,department,recipients,cadence,hour,day_of_week,day_of_month,enabled,next_run_at,anomaly,created_by) " +
      "select '失败通知事务原子性回归', 'SCHEDULE', template_id, template_version, template_name, null, " +
      "jsonb_set(spec, '{dataScope}', '{\"type\":\"CURRENT_DEPARTMENT\"}'::jsonb), owner, department, '[\"sales\"]'::jsonb, cadence, hour, day_of_week, day_of_month, false, now(), '{}'::jsonb, owner " +
      "from bridge.report_schedules where id=$1 returning id",
      [secondSchedule.id],
    )).rows[0]?.id;
    assert.ok(failureFixture, "failure notification fixture must be inserted");
    try {
      await db.query("drop trigger if exists report_failure_notify_fault_trigger on bridge.events");
      await db.query("drop function if exists bridge.report_failure_notify_fault()");
      await db.query("drop sequence if exists bridge.report_failure_notify_fault_seq");
      await db.query("create sequence bridge.report_failure_notify_fault_seq");
      await db.query("grant usage, select, update on sequence bridge.report_failure_notify_fault_seq to public");
      await db.query(
        "create or replace function bridge.report_failure_notify_fault() returns trigger language plpgsql as $$ " +
        "begin if NEW.action = 'report.notification.created' and NEW.details->>'scheduleId' = '" + failureFixture + "' then " +
        "perform nextval('bridge.report_failure_notify_fault_seq'); " +
        "raise exception 'injected failure notification event failure'; end if; return NEW; end $$",
      );
      await db.query("create trigger report_failure_notify_fault_trigger before insert on bridge.events for each row execute function bridge.report_failure_notify_fault()");
      await db.query("update bridge.report_schedules set enabled=true, next_run_at=now() where id=$1", [failureFixture]);
      let notifyFaultFired = false;
      const notifyFaultDeadline = Date.now() + 20000;
      while (Date.now() < notifyFaultDeadline && !notifyFaultFired) {
        const probe = (await db.query("select last_value, is_called from bridge.report_failure_notify_fault_seq")).rows[0];
        notifyFaultFired = Boolean(probe?.is_called);
        if (!notifyFaultFired) await new Promise(resolve => setTimeout(resolve, 250));
      }
      assert.ok(notifyFaultFired, "worker tick must attempt the failed schedule notification and hit the injected event failure");
      let failedRun;
      const failedRunDeadline = Date.now() + 20000;
      while (Date.now() < failedRunDeadline && !failedRun) {
        failedRun = (await db.query("select id, state from bridge.report_runs where schedule_id=$1 order by created_at desc limit 1", [failureFixture])).rows[0];
        if (!failedRun) await new Promise(resolve => setTimeout(resolve, 250));
      }
      assert.ok(failedRun, "queue rejection must persist a terminal failed run");
      assert.equal(failedRun.state, "PERMISSION_DENIED", "department-scope denial must persist as a permission-denied run");
      await new Promise(resolve => setTimeout(resolve, 400));
      const rolledBackNotices = (await db.query("select count(*)::int as count from bridge.report_notifications where run_id=$1 and kind='SCHEDULE'", [failedRun.id])).rows[0].count;
      assert.equal(rolledBackNotices, 0, "event insert failure must roll back the failure notification row");
      const failedEvents = (await db.query("select count(*)::int as count from bridge.events where ref=$1 and action='report.notification.created'", [failedRun.id])).rows[0].count;
      assert.equal(failedEvents, 0, "event insert failure must not leave a notification event behind");
      await db.query("drop trigger if exists report_failure_notify_fault_trigger on bridge.events");
      await db.query("drop function if exists bridge.report_failure_notify_fault()");
      await db.query("update bridge.report_schedules set enabled=true, next_run_at=now() where id=$1", [failureFixture]);
      let retryRun;
      const retryDeadline = Date.now() + 20000;
      while (Date.now() < retryDeadline && !retryRun) {
        retryRun = (await db.query("select id, state from bridge.report_runs where schedule_id=$1 and id<>$2 order by created_at desc limit 1", [failureFixture, failedRun.id])).rows[0];
        if (!retryRun) await new Promise(resolve => setTimeout(resolve, 250));
      }
      assert.ok(retryRun, "clearing the fault must allow the failed schedule to retry");
      await db.query("update bridge.report_schedules set enabled=false where id=$1", [failureFixture]);
      let retryNotices = 0;
      let retryEvents = 0;
      const notifyDeadline = Date.now() + 15000;
      while (Date.now() < notifyDeadline) {
        retryNotices = (await db.query("select count(*)::int as count from bridge.report_notifications where run_id=$1 and kind='SCHEDULE'", [retryRun.id])).rows[0].count;
        retryEvents = (await db.query("select count(*)::int as count from bridge.events where ref=$1 and action='report.notification.created'", [retryRun.id])).rows[0].count;
        if (retryNotices === 1 && retryEvents === 1) break;
        await new Promise(resolve => setTimeout(resolve, 250));
      }
      assert.equal(retryNotices, 1, "retry must persist the failure notification");
      assert.equal(retryEvents, 1, "retry must persist exactly one notification event");
      results.scheduleNotifyAtomic = { faultFired: notifyFaultFired, failedRunId: failedRun.id, retryRunId: retryRun.id };
    } finally {
      await db.query("drop trigger if exists report_failure_notify_fault_trigger on bridge.events").catch(() => {});
      await db.query("drop function if exists bridge.report_failure_notify_fault()").catch(() => {});
      await db.query("drop sequence if exists bridge.report_failure_notify_fault_seq").catch(() => {});
      const fixtureRuns = (await db.query("select id from bridge.report_runs where schedule_id=$1", [failureFixture]).catch(() => ({ rows: [] }))).rows;
      const fixtureRunIds = fixtureRuns.map(row => row.id);
      await db.query("delete from bridge.report_notifications where schedule_id=$1", [failureFixture]).catch(() => {});
      await db.query("delete from bridge.events where ref = any($1::text[])", [[failureFixture, ...fixtureRunIds]]).catch(() => {});
      if (fixtureRunIds.length > 0) {
        await db.query("delete from bridge.resources where kind='jobs' and target = any($1::text[])", [fixtureRunIds]).catch(() => {});
        await db.query("delete from bridge.report_runs where id = any($1::uuid[])", [fixtureRunIds]).catch(() => {});
      }
      await db.query("delete from bridge.report_schedules where id=$1", [failureFixture]).catch(() => {});
    }
  } finally {
    await db.end();
  }
}
const scheduleDeleteBody = { id: schedule.id, scheduleId: schedule.id };
await expectError(admin.token, admin.department, "POST", "report-schedules/delete", scheduleDeleteBody, 428, "IF_MATCH_REQUIRED");
await expectError(admin.token, admin.department, "POST", "report-schedules/delete", scheduleDeleteBody, 412, "REVISION_CHANGED", { "If-Match": `"${scheduleDeleteRev + 1}"` });
await expectOk(admin.token, admin.department, "POST", "report-schedules/delete", scheduleDeleteBody, { "If-Match": `"${scheduleDeleteRev}"` });
await expectOk(admin.token, admin.department, "POST", "report-schedules/delete", { id: secondSchedule.id, scheduleId: secondSchedule.id }, { "If-Match": `"${secondSchedule.rev}"` });
// A template referenced by a schedule or saved report cannot be deleted,
// because nulling its binding would bypass the template ACTIVE/USE gate.
const adminPersonalDeleteBody = { id: adminPersonal.id, templateId: adminPersonal.id };
await expectError(admin.token, admin.department, "POST", "report-templates/delete", adminPersonalDeleteBody, 428, "IF_MATCH_REQUIRED");
await expectError(admin.token, admin.department, "POST", "report-templates/delete", adminPersonalDeleteBody, 412, "REVISION_CHANGED", { "If-Match": `"${adminPersonal.rev + 1}"` });
await expectError(admin.token, admin.department, "POST", "report-templates/delete", adminPersonalDeleteBody, 409, "REPORT_TEMPLATE_IN_USE", { "If-Match": `"${adminPersonal.rev}"` });
await expectOk(admin.token, admin.department, "POST", "report-schedules/delete", { id: restrictedSchedule.id, scheduleId: restrictedSchedule.id }, { "If-Match": `"${restrictedSchedule.rev}"` });
await expectOk(admin.token, admin.department, "POST", "report-templates/delete", adminPersonalDeleteBody, { "If-Match": `"${adminPersonal.rev}"` });
const refTemplate = (await expectOk(admin.token, admin.department, "POST", "report-templates/save", {
  id: "", templateId: "", name: "引用保护回归模板", description: "保存报表引用时不得删除",
  ownerType: "PERSONAL", spec: novSpec, changeNote: "引用保护回归",
})).data;
const refSaved = (await expectOk(admin.token, admin.department, "POST", "reports/save", {
  id: "", reportId: "", name: "引用保护保存报表", description: "模板引用保护回归",
  businessType: "销售月度分析", templateId: refTemplate.id, templateVersion: 0, spec: novSpec, filters: {},
})).data;
await expectError(admin.token, admin.department, "POST", "report-templates/delete", {
  id: refTemplate.id, templateId: refTemplate.id,
}, 409, "REPORT_TEMPLATE_IN_USE", { "If-Match": `"${refTemplate.rev}"` });
await expectOk(admin.token, admin.department, "POST", "reports/delete", { id: refSaved.id, reportId: refSaved.id }, { "If-Match": `"${refSaved.rev}"` });
await expectOk(admin.token, admin.department, "POST", "report-templates/delete", { id: refTemplate.id, templateId: refTemplate.id }, { "If-Match": `"${refTemplate.rev}"` });
results.schedules = { created: schedule.id, second: secondSchedule.id };

// 12. Database pagination beyond 500 rows and physical retention cleanup.
if (fs.existsSync(localDbPassword)) {
  const { default: pg } = await import("pg");
  const db = new pg.Client({ host: "127.0.0.1", port: Number(process.env.MB_LOCAL_PG_PORT || 55439), database: "moonbridge_local", user: "mbtest", password: fs.readFileSync(localDbPassword, "utf8").trim(), ssl: false });
  await db.connect();
  try {
    const inserted = await db.query("insert into bridge.report_runs(requested_by,binding,department,resolved_spec,state) select 'sales',(select id from bridge.bindings where subject='sales' and department='sales-east' and client='console' and agent='' limit 1),'sales-east','{}','COMPLETED' from generate_series(1,505) returning id");
    const pageTwo = (await expectOk(sales.token, sales.department, "GET", "reports/runs?page=2&pageSize=50")).data;
    assert.equal(pageTwo.items.length, 50);
    assert.ok(pageTwo.total >= 505);
    await db.query("delete from bridge.report_runs where id=any($1::uuid[])", [inserted.rows.map(row => row.id)]);
    // Reading a queued run whose job row is already terminal must synchronize
    // the run and return the persisted error code, message and completion time
    // rather than the pre-sync queued snapshot.
    const insertQueuedFailedRun = async () => {
      const job = await db.query(
        "insert into bridge.resources(kind,binding,department,owner_name,capability,scope,version,epoch,target,state,data) " +
        "select 'jobs', id, 'sales-east', 'sales', 'report.generate', '', 1, 0, 'report-sync-fixture-' || gen_random_uuid(), 'FAILED', '{}'::jsonb " +
        "from bridge.bindings where subject='sales' and department='sales-east' and client='console' and agent='' and active=true and (valid_until is null or valid_until > now()) limit 1 returning id",
        [],
      );
      const jobId = job.rows[0]?.id;
      assert.ok(jobId, "sales console binding must exist for report sync fixture");
      const run = await db.query(
        "insert into bridge.report_runs(requested_by,binding,department,resolved_spec,state,job_id) " +
        "select 'sales', id, 'sales-east', '{}'::jsonb, 'QUEUED', $1 " +
        "from bridge.bindings where subject='sales' and department='sales-east' and client='console' and agent='' and active=true and (valid_until is null or valid_until > now()) limit 1 returning id",
        [jobId],
      );
      const runId = run.rows[0]?.id;
      assert.ok(runId, "report run sync fixture must be inserted");
      return { jobId, runId };
    };
    const cleanupQueuedFailedRun = async ({ jobId, runId }) => {
      await db.query("delete from bridge.report_runs where id=$1", [runId]);
      await db.query("delete from bridge.resources where id=$1", [jobId]);
    };
    const detailSync = await insertQueuedFailedRun();
    try {
      const syncedView = (await expectOk(sales.token, sales.department, "GET", "reports/runs/" + detailSync.runId)).data;
      assert.equal(syncedView.state, "FAILED", JSON.stringify(syncedView));
      assert.equal(syncedView.status, "FAILED");
      assert.equal(syncedView.errorCode, "REPORT_EXECUTION_FAILED");
      assert.ok((syncedView.errorMessage || "").includes("报表"), JSON.stringify(syncedView));
      assert.ok(syncedView.completedAt, "synced run response must include completedAt");
      assert.equal(syncedView.evidence?.errorCode, "REPORT_EXECUTION_FAILED");
      assert.equal(syncedView.evidence?.errorMessage, syncedView.errorMessage);
      assert.equal(syncedView.evidence?.generatedAt, syncedView.completedAt);
      const storedRun = await db.query("select state,error_code,error_message,completed_at from bridge.report_runs where id=$1", [detailSync.runId]);
      assert.equal(storedRun.rows[0]?.state, "FAILED");
      assert.equal(storedRun.rows[0]?.error_code, "REPORT_EXECUTION_FAILED");
      assert.ok(storedRun.rows[0]?.completed_at, "job sync must persist completed_at");
    } finally {
      await cleanupQueuedFailedRun(detailSync);
    }
    // Run lists and saved-report lastRun summaries must apply the same
    // terminal job sync instead of returning a stale queued snapshot until a
    // detail or export read happens.
    const listSync = await insertQueuedFailedRun();
    try {
      const listed = (await expectOk(sales.token, sales.department, "GET", "reports/runs?page=1&pageSize=50&q=" + listSync.runId)).data;
      const listedItem = listed.items.find(item => item.runId === listSync.runId);
      assert.ok(listedItem, "queued fixture run must be listed");
      assert.equal(listedItem.state, "FAILED", JSON.stringify(listedItem));
      assert.equal(listedItem.errorCode, "REPORT_EXECUTION_FAILED");
      assert.ok(listedItem.completedAt, "list sync must expose completedAt");
      const listedStored = await db.query("select state,error_code,completed_at from bridge.report_runs where id=$1", [listSync.runId]);
      assert.equal(listedStored.rows[0]?.state, "FAILED");
      assert.equal(listedStored.rows[0]?.error_code, "REPORT_EXECUTION_FAILED");
      assert.ok(listedStored.rows[0]?.completed_at, "list sync must persist completed_at");
    } finally {
      await cleanupQueuedFailedRun(listSync);
    }
    const originalSalesLastRun = (await db.query("select last_run_id from bridge.reports where id=$1", [resaved.id])).rows[0]?.last_run_id ?? null;
    const lastRunSync = await insertQueuedFailedRun();
    await db.query("update bridge.reports set last_run_id=$1 where id=$2", [lastRunSync.runId, resaved.id]);
    try {
      const myReports = (await expectOk(sales.token, sales.department, "GET", "reports?page=1&pageSize=50")).data;
      const mySaved = myReports.items.find(item => item.id === resaved.id);
      assert.ok(mySaved, "sales saved report must be listed");
      assert.equal(mySaved.lastRun?.state, "FAILED", JSON.stringify(mySaved.lastRun));
      assert.equal(mySaved.lastRun?.errorCode, "REPORT_EXECUTION_FAILED");
      assert.ok(mySaved.lastRun?.completedAt, "lastRun sync must expose completedAt");
      const lastRunStored = await db.query("select state,error_code,completed_at from bridge.report_runs where id=$1", [lastRunSync.runId]);
      assert.equal(lastRunStored.rows[0]?.state, "FAILED");
      assert.equal(lastRunStored.rows[0]?.error_code, "REPORT_EXECUTION_FAILED");
      assert.ok(lastRunStored.rows[0]?.completed_at, "lastRun sync must persist completed_at");
    } finally {
      await db.query("update bridge.reports set last_run_id=$1 where id=$2", [originalSalesLastRun, resaved.id]);
      await cleanupQueuedFailedRun(lastRunSync);
    }
    // Dataset pagination, drilldown, comparison and export creation must apply
    // the same terminal job sync and surface the persisted cause instead of a
    // misleading "still generating" response.
    const assertTerminalSyncError = async (fixture, request) => {
      try {
        await request(fixture.runId);
        const stored = await db.query("select state,error_code,completed_at from bridge.report_runs where id=$1", [fixture.runId]);
        assert.equal(stored.rows[0]?.state, "FAILED");
        assert.equal(stored.rows[0]?.error_code, "REPORT_EXECUTION_FAILED");
        assert.ok(stored.rows[0]?.completed_at, "read/export sync must persist completed_at");
      } finally {
        await cleanupQueuedFailedRun(fixture);
      }
    };
    const datasetSync = await insertQueuedFailedRun();
    await assertTerminalSyncError(datasetSync, id =>
      expectError(sales.token, sales.department, "GET", `reports/runs/${id}/dataset?page=1&pageSize=10`, undefined, 409, "REPORT_EXECUTION_FAILED"),
    );
    const drilldownSync = await insertQueuedFailedRun();
    await assertTerminalSyncError(drilldownSync, id =>
      expectError(sales.token, sales.department, "POST", `reports/runs/${id}/drilldown`, {
        dimension: "customer", value: "C-102", metric: "", page: 1, pageSize: 100, filters: {},
      }, 409, "REPORT_EXECUTION_FAILED"),
    );
    const compareSync = await insertQueuedFailedRun();
    await assertTerminalSyncError(compareSync, id =>
      expectError(sales.token, sales.department, "GET", `reports/runs/${id}/compare?baseRunId=${novRun.runId}`, undefined, 409, "REPORT_EXECUTION_FAILED"),
    );
    const exportSync = await insertQueuedFailedRun();
    await assertTerminalSyncError(exportSync, id =>
      expectError(sales.token, sales.department, "POST", `reports/runs/${id}/export`, { fileType: "CSV", note: "" }, 409, "REPORT_EXECUTION_FAILED"),
    );
    // Both cancel routes must sync a linked terminal job before checking the
    // cancellable state, so a queued run whose job already failed is rejected
    // with 409 instead of being overwritten as CANCELLED.
    const assertCancelConflict = async (fixture, request) => {
      try {
        await request(fixture.runId);
        const stored = await db.query("select state,error_code,completed_at from bridge.report_runs where id=$1", [fixture.runId]);
        assert.equal(stored.rows[0]?.state, "FAILED");
        assert.equal(stored.rows[0]?.error_code, "REPORT_EXECUTION_FAILED");
        assert.ok(stored.rows[0]?.completed_at, "cancel sync must persist completed_at");
        const job = await db.query("select state from bridge.resources where id=$1", [fixture.jobId]);
        assert.equal(job.rows[0]?.state, "FAILED", "cancel conflict must leave the terminal job unchanged");
      } finally {
        await cleanupQueuedFailedRun(fixture);
      }
    };
    const bodyCancelSync = await insertQueuedFailedRun();
    await assertCancelConflict(bodyCancelSync, id =>
      expectError(sales.token, sales.department, "POST", "reports/cancel", { id, runId: id }, 409, "REPORT_RUN_STATE_CONFLICT"),
    );
    const pathCancelSync = await insertQueuedFailedRun();
    await assertCancelConflict(pathCancelSync, id =>
      expectError(sales.token, sales.department, "POST", `reports/runs/${id}/cancel`, {}, 409, "REPORT_RUN_STATE_CONFLICT"),
    );
    const originalLastRun = (await db.query("select last_run_id from bridge.reports where id=$1", [adminSaved.id])).rows[0]?.last_run_id ?? null;
    await db.query("update bridge.reports set last_run_id=$1 where id=$2", [run.runId, adminSaved.id]);
    try {
      const mine = (await expectOk(admin.token, admin.department, "GET", "reports?page=1&pageSize=50")).data;
      const savedRow = mine.items.find(item => item.id === adminSaved.id);
      assert.ok(savedRow, "admin saved report must remain listed");
      assert.equal(savedRow.lastRun, null, "lastRun must not expose a run belonging to another identity");
    } finally {
      await db.query("update bridge.reports set last_run_id=$1 where id=$2", [originalLastRun, adminSaved.id]);
    }
    await db.query("update bridge.report_datasets set expires_at=now()-interval '1 hour' where run_id=$1", [novRun.runId]);
    await db.query("update bridge.report_exports set expires_at=now()-interval '1 hour' where id=$1", [exported.id]);
    let cleaned = false;
    for (let i = 0; i < 25; i++) {
      const remaining = await db.query("select (select count(*) from bridge.report_datasets where run_id=$1) as datasets,(select content from bridge.report_exports where id=$2) as content", [novRun.runId, exported.id]);
      if (Number(remaining.rows[0].datasets) === 0 && remaining.rows[0].content === "") { cleaned = true; break; }
      await new Promise(resolve => setTimeout(resolve, 400));
    }
    assert.ok(cleaned, "expired dataset and export payload must be physically removed");
    results.retention = { datasetDeleted: true, exportCleared: true };
  } finally { await db.end(); }
}

// 13. Delete saved report with the current If-Match revision.
const savedDeleteBody = { id: saved.id, reportId: saved.id };
await expectError(sales.token, sales.department, "POST", "reports/delete", savedDeleteBody, 428, "IF_MATCH_REQUIRED");
await expectError(sales.token, sales.department, "POST", "reports/delete", savedDeleteBody, 412, "REVISION_CHANGED", { "If-Match": `"${resaved.rev + 1}"` });
const deleted = (await expectOk(sales.token, sales.department, "POST", "reports/delete", savedDeleteBody, { "If-Match": `"${resaved.rev}"` })).data;
assert.equal(deleted.deleted, true);

// 14. Archived templates are terminal and cannot be re-enabled or published.
await expectOk(sales.token, sales.department, "POST", "report-templates/publish", {
  id: copied.id, templateId: copied.id, action: "archive", note: "归档后验证终态",
});
for (const action of ["enable", "publish", "disable", "archive"]) {
  await expectError(sales.token, sales.department, "POST", "report-templates/publish", {
    id: copied.id, templateId: copied.id, action, note: "",
  }, 409, "REPORT_TEMPLATE_STATE_CONFLICT");
}

console.log(JSON.stringify({ ok: true, results }, null, 2));
