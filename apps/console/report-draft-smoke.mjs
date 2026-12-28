import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { createServer } from "node:http";
import { randomUUID } from "node:crypto";
if (process.env.MB_LOCAL_ISOLATED !== "1" && process.env.MB_ALLOW_SHARED_REPORT_DB !== "1") {
  throw Error("Draft smoke tests create templates and runs. Use `npm run test:report:ci`, or explicitly set MB_ALLOW_SHARED_REPORT_DB=1.");
}

const origin = (process.env.MB_REPORT_ORIGIN || process.env.MB_REPORT_BASE || "http://127.0.0.1:3210").replace(/\/$/, "");
const root = process.env.MB_LOCAL_ROOT || path.join(process.env.LOCALAPPDATA || process.env.HOME || "", "MoonBridge-dev");
const password = process.env.MB_LOCAL_PASSWORD || "Demo@12345";
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

const request = async (token, department, method, route, body, expected = 200, headers = {}) => {
  const response = await fetch(`${origin}/api/v1/${route}`, {
    method,
    headers: { "Content-Type": "application/json", Origin: origin, Authorization: `Bearer ${token}`, "X-MoonBridge-Department": department, ...(method === "POST" ? { "Idempotency-Key": randomUUID() } : {}), ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await response.json().catch(() => ({}));
  assert.equal(response.status, expected, `${method} ${route}: ${response.status} ${JSON.stringify(data)}`);
  return data;
};

const login = async username => {
  const result = await request("", "", "POST", "local-login", { username, password });
  return { token: result.token, department: result.department };
};

const admin = await login("admin");
const sales = await login("sales");
const originalModels = await request(admin.token, admin.department, "GET", "model-config");
const originalDefault = (originalModels.providers || []).find(item => item.isDefault);
const baseSpec = {
  schemaVersion: "moonbridge.report/v1",
  name: "服务端草案验收模板",
  description: "服务端规划、预览与幂等应用验收",
  agentBindings: [{ agentId: "agent-executor", capability: "agent.report", version: 3 }],
  dataScope: { type: "CURRENT_USER" },
  filters: [],
  metrics: [{ code: "order_count", aggregation: "COUNT" }],
  dimensions: ["order_month"],
  visualizations: [
    { type: "KPI", metrics: ["order_count"] },
    { type: "TABLE", columns: ["order_month", "orderId", "order_count"] },
  ],
};

let createdProviderId = "";
const createdTemplateIds = new Set();
const mock = createServer(async (req, res) => {
  let text = "";
  for await (const chunk of req) text += chunk;
  const payload = JSON.parse(text || "{}");
  const prompt = JSON.stringify(payload.messages || []);
  if (prompt.includes("DELAY_DRAFT")) await sleep(3000);
  res.writeHead(200, { "Content-Type": "application/json" });
  res.end(JSON.stringify({ choices: [{ message: { role: "assistant", content: JSON.stringify({ state: "READY", spec: baseSpec }) } }] }));
});

const pollDraft = async (id, wanted, timeoutMs = 30000) => {
  const deadline = Date.now() + timeoutMs;
  let current;
  while (Date.now() < deadline) {
    current = await request(sales.token, sales.department, "GET", `report-template-drafts/${id}`);
    if (wanted.includes(current.status)) return current;
    await sleep(200);
  }
  throw Error(`draft ${id} did not reach ${wanted}: ${JSON.stringify(current)}`);
};

try {
  await new Promise(resolve => mock.listen(0, "127.0.0.1", resolve));
  const provider = await request(admin.token, admin.department, "POST", "model-config", {
    id: "", name: "草案验收模型", enabled: true, isDefault: true,
    providerType: "openai-compatible", baseUrl: `http://127.0.0.1:${mock.address().port}/v1`,
    defaultModel: "draft-smoke-model", allowedModels: ["draft-smoke-model"], availableModels: [],
    apiKey: "draft-smoke-key-1234567890", clearApiKey: false,
  });
  createdProviderId = provider.savedProviderId;

  const created = await request(sales.token, sales.department, "POST", "report-template-drafts", {
    question: "创建月度订单模板", instruction: "", baseDraftId: "", baseSpec: null, forceRules: true,
  });
  const ready = await pollDraft(created.draftId, ["READY"]);
  assert.equal(ready.canApply, true);
  assert.ok(ready.previewRunId);
  assert.equal(ready.previewRun.state, "COMPLETED");
  for (const row of ready.previewRun.dataset.rows || []) {
    assert.equal(row.order_count, undefined, "raw detail rows must not contain aggregate metric values");
    assert.ok(row.orderId);
  }
  assert.ok(Array.isArray(ready.previewRun.result.detailDatasets));

  const name = `草案验收-${Date.now()}`;
  const applyBody = { id: ready.draftId, draftId: ready.draftId, name, description: "草案应用验收", ownerType: "PERSONAL", spec: { ...ready.resolvedSpec, name, description: "草案应用验收" }, changeNote: "自动验收" };
  const applied = await request(sales.token, sales.department, "POST", `report-template-drafts/${ready.draftId}/apply`, applyBody);
  createdTemplateIds.add(applied.template.id);
  assert.equal(applied.alreadyApplied, false);
  assert.equal(applied.draft.templateId, applied.template.id);
  const repeat = await request(sales.token, sales.department, "POST", `report-template-drafts/${ready.draftId}/apply`, applyBody);
  assert.equal(repeat.alreadyApplied, true);
  assert.equal(repeat.template.id, applied.template.id);

  // Concurrent apply with fresh idempotency keys must still return the one saved template.
  const concurrent = await Promise.all([
    request(sales.token, sales.department, "POST", `report-template-drafts/${ready.draftId}/apply`, applyBody),
    request(sales.token, sales.department, "POST", `report-template-drafts/${ready.draftId}/apply`, applyBody),
  ]);
  assert.ok(concurrent.every(item => item.template.id === applied.template.id && item.alreadyApplied));

  // List endpoints provide real server-side pagination and effective-status filtering.
  const listed = await request(sales.token, sales.department, "GET", "report-template-drafts?page=1&pageSize=1&status=APPLIED");
  assert.equal(listed.pageSize, 1);
  assert.equal(listed.items.length, 1);
  assert.ok(listed.total >= 1);
  assert.equal(listed.items[0].status, "APPLIED");
  await request(sales.token, sales.department, "GET", "report-template-drafts?status=NOT_A_STATUS", undefined, 422);
  await request(admin.token, admin.department, "GET", `report-template-drafts/${ready.draftId}`, undefined, 403);

  // Applied drafts stay APPLIED and keep their saved template reference.
  const lateCancel = await request(sales.token, sales.department, "POST", `report-template-drafts/${ready.draftId}/cancel`, { id: ready.draftId, draftId: ready.draftId });
  assert.equal(lateCancel.status, "APPLIED");
  assert.equal(lateCancel.templateId, applied.template.id);


  const modified = await request(sales.token, sales.department, "POST", "report-template-drafts", {
    question: "再生成月度订单模板", instruction: "去掉表格，增加柱状图", baseDraftId: ready.draftId, baseSpec: ready.resolvedSpec, forceRules: true,
  });
  const modifiedReady = await pollDraft(modified.draftId, ["READY"]);
  const readyLateCancel = await request(sales.token, sales.department, "POST", `report-template-drafts/${modified.draftId}/cancel`, { id: modified.draftId, draftId: modified.draftId });
  assert.equal(readyLateCancel.status, "READY");
  assert.equal(readyLateCancel.previewRunId, modifiedReady.previewRunId);
  assert.ok(modifiedReady.resolvedSpec.metrics.length >= 1, "view-only follow-up must preserve base metrics");
  assert.ok(modifiedReady.resolvedSpec.visualizations.some(v => v.type === "BAR"));
  assert.ok(!modifiedReady.resolvedSpec.visualizations.some(v => v.type === "TABLE"));
  const changedSpec = { ...modifiedReady.resolvedSpec, visualizations: modifiedReady.resolvedSpec.visualizations.slice(0, 1) };
  await request(sales.token, sales.department, "POST", `report-template-drafts/${modified.draftId}/apply`, { ...applyBody, draftId: modified.draftId, id: modified.draftId, name: name + "-变更", spec: changedSpec }, 409);
  await request(sales.token, sales.department, "POST", `report-template-drafts/${modified.draftId}/apply`, { ...applyBody, draftId: modified.draftId, id: modified.draftId, spec: { ...modifiedReady.resolvedSpec, name } }, 409);
  const modifiedApplied = await request(sales.token, sales.department, "POST", `report-template-drafts/${modified.draftId}/apply`, {
    ...applyBody, draftId: modified.draftId, id: modified.draftId, name: name + "-变更", spec: { ...modifiedReady.resolvedSpec, name: name + "-变更" },
  });
  createdTemplateIds.add(modifiedApplied.template.id);
  assert.equal(modifiedApplied.template.name, name + "-变更");

  const slow = await request(sales.token, sales.department, "POST", "report-template-drafts", {
    question: "DELAY_DRAFT 创建月度订单模板", instruction: "", baseDraftId: "", baseSpec: null, forceRules: false,
  });
  await pollDraft(slow.draftId, ["RUNNING"], 8000);
  await request(sales.token, sales.department, "POST", `report-template-drafts/${slow.draftId}/cancel`, { id: slow.draftId, draftId: slow.draftId });
  await sleep(3800);
  const cancelled = await request(sales.token, sales.department, "GET", `report-template-drafts/${slow.draftId}`);
  assert.equal(cancelled.status, "CANCELLED");
  assert.equal(cancelled.previewRunId, "");

  const previewRun = ready.previewRun;
  const beforeExports = await request(sales.token, sales.department, "GET", "report-exports?page=1&pageSize=50");
  const csv1 = await request(sales.token, sales.department, "POST", `reports/runs/${previewRun.runId}/export-preview`, { fileType: "CSV" });
  const csv2 = await request(sales.token, sales.department, "POST", `reports/runs/${previewRun.runId}/export-preview`, { fileType: "CSV" });
  assert.equal(csv1.exportId, csv2.exportId, "preview must reuse an unexpired artifact");
  assert.ok(csv1.csv.includes("订单量"));
  const xlsx = await request(sales.token, sales.department, "POST", `reports/runs/${previewRun.runId}/export-preview`, { fileType: "XLSX" });
  assert.equal(Buffer.from(xlsx.contentBase64, "base64").subarray(0, 4).toString("ascii"), "PK\u0003\u0004");
  const { unzipSync } = await import("fflate");
  const xlsxEntries = unzipSync(new Uint8Array(Buffer.from(xlsx.contentBase64, "base64")));
  assert.ok(xlsxEntries["xl/worksheets/sheet1.xml"], "XLSX archive must be readable by a real ZIP reader");
  const sheetXml = new TextDecoder().decode(xlsxEntries["xl/worksheets/sheet1.xml"]);
  assert.ok(sheetXml.includes("订单量") && sheetXml.includes("<row"), "XLSX worksheet must contain exported cells");
  const afterExports = await request(sales.token, sales.department, "GET", "report-exports?page=1&pageSize=50");
  assert.equal(afterExports.total, beforeExports.total + 2);
  console.log(JSON.stringify({ ok: true, draft: ready.draftId, cancel: cancelled.status, exportReuse: csv1.exportId === csv2.exportId }, null, 2));
} finally {
  mock.close();
  for (const id of createdTemplateIds) {
    try {
      const view = await request(sales.token, sales.department, "GET", `report-templates/${id}`);
      await request(sales.token, sales.department, "POST", "report-templates/delete", { id, templateId: id }, 200, { "If-Match": `"${view.rev}"` });
    } catch {}
  }
  const dbpass = path.join(root, "dbpass");
  if (fs.existsSync(dbpass)) {
    const { default: pg } = await import("pg");
    const db = new pg.Client({ host: "127.0.0.1", port: Number(process.env.MB_LOCAL_PG_PORT || 55439), database: "moonbridge_local", user: "mbtest", password: fs.readFileSync(dbpass, "utf8").trim() });
    await db.connect();
    try {
      if (originalDefault) await request(admin.token, admin.department, "POST", "model-config/default", { id: originalDefault.id });
      if (createdProviderId) await db.query("delete from bridge.model_providers where id=$1", [createdProviderId]);
      await db.query("delete from bridge.report_template_drafts where requested_by=$1", ["sales"]);
    } finally { await db.end(); }
  }
}
