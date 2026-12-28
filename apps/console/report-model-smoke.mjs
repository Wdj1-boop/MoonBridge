import assert from "node:assert/strict";
if (process.env.MB_LOCAL_ISOLATED !== "1" && process.env.MB_ALLOW_SHARED_REPORT_DB !== "1") {
  throw Error("Model report smoke tests mutate model configuration. Use `npm run test:report:ci`, or set MB_ALLOW_SHARED_REPORT_DB=1 to explicitly allow a shared database.");
}
import fs from "node:fs";
import path from "node:path";
import { createServer } from "node:http";
import { randomUUID } from "node:crypto";

const base = (process.env.MB_REPORT_BASE || "http://127.0.0.1:3210").replace(/\/$/, "");
const origin = process.env.MB_REPORT_ORIGIN || base;
const localRoot = process.env.MB_LOCAL_ROOT || path.join(process.env.LOCALAPPDATA || process.env.HOME || "", "MoonBridge-dev");
const pgPort = Number(process.env.MB_LOCAL_PG_PORT || 55439);
const demoAgent = "agent-executor";
const reportSpec = {
  schemaVersion: "moonbridge.report/v1",
  name: "模型生成年度订单分析",
  description: "由默认模型生成的报表定义",
  agentBindings: [{ agentId: demoAgent, capability: "agent.report", version: 1 }],
  dataScope: { type: "CURRENT_USER" },
  filters: [{ field: "orderedAt", operator: "BETWEEN", value: ["{{currentYearStart}}", "{{currentYearEnd}}"] }],
  metrics: [{ code: "order_count", aggregation: "COUNT" }],
  dimensions: ["order_month", "customer"],
  visualizations: [
    { type: "KPI", metrics: ["order_count"] },
    { type: "LINE", x: "order_month", y: ["order_count"] },
    { type: "BAR", x: "customer", y: ["order_count"], limit: 10 },
    { type: "TABLE", columns: ["order_month", "customer", "order_count"] },
  ],
};
let modelCalls = 0;
let modelBehavior = "ready";
const mock = createServer(async (req, res) => {
  if (req.method === "GET") {
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ data: [{ id: "report-test-model" }] }));
    return;
  }
  let body = "";
  for await (const chunk of req) body += chunk;
  const payload = JSON.parse(body || "{}");
  const input = JSON.parse(payload.messages?.at(-1)?.content || "{}");
  assert.ok(Array.isArray(input.agents), "report planner should receive authorized Agent hints");
  assert.ok(input.currentTime?.currentMonthStart, "report planner time context must expose current month start");
  assert.ok(input.currentTime?.currentMonthEnd, "report planner time context must expose current month end");
  modelCalls += 1;
  await new Promise(resolve => setTimeout(resolve, 250));
  if (modelBehavior === "failure") {
    res.writeHead(503, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ error: "model unavailable" }));
    return;
  }
  res.writeHead(200, { "Content-Type": "application/json" });
  const content = modelBehavior === "needs-input"
    ? { state: "NEEDS_INPUT", errorCode: "REPORT_INPUT_MISSING", message: "请补充统计时间范围" }
    : { state: "READY", spec: reportSpec };
  res.end(JSON.stringify({ choices: [{ message: { role: "assistant", content: JSON.stringify(content) } }] }));
});
await new Promise(resolve => mock.listen(0, "127.0.0.1", resolve));
const baseUrl = `http://127.0.0.1:${mock.address().port}/v1`;
const request = async (token, department, method, route, body, extraHeaders = {}) => {
  const response = await fetch(base + "/api/v1/" + route, {
    method,
    headers: { "Content-Type": "application/json", Origin: origin, Authorization: "Bearer " + token, "X-MoonBridge-Department": department, ...(method === "POST" ? { "Idempotency-Key": randomUUID() } : {}), ...extraHeaders },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await response.json();
  if (!response.ok) throw Error(`${method} ${route}: ${response.status} ${JSON.stringify(data)}`);
  return { status: response.status, data };
};
const login = await request("", "", "POST", "local-login", { username: "admin", password: "Demo@12345" });
const sales = await request("", "", "POST", "local-login", { username: "sales", password: "Demo@12345" });
login.token = login.data.token;
login.department = login.data.department;
sales.token = sales.data.token;
sales.department = sales.data.department;
const original = await request(login.token, login.department, "GET", "model-config");
const originalDefault = (original.data.providers || []).find(item => item.isDefault);
let createdId = "";
try {
  const saved = await request(login.token, login.department, "POST", "model-config", {
    id: "", name: "报表模型验收", enabled: true, isDefault: true,
    providerType: "openai-compatible", baseUrl, defaultModel: "report-test-model",
    allowedModels: ["report-test-model"], availableModels: [], apiKey: "report-smoke-key-1234567890", clearApiKey: false,
  });
  createdId = saved.data.savedProviderId;
  assert.ok(createdId);
  const generationKey = randomUUID();
  const generationBody = { question: "分析我的年度订单趋势", templateId: "", conversationId: "" };
  const firstRequest = request(sales.token, sales.department, "POST", "reports/assistant:generate", generationBody, { "Idempotency-Key": generationKey });
  await new Promise(resolve => setTimeout(resolve, 50));
  const duplicateRequest = request(sales.token, sales.department, "POST", "reports/assistant:generate", generationBody, { "Idempotency-Key": generationKey });
  const [queued, duplicate] = await Promise.all([firstRequest, duplicateRequest]);
  assert.equal(queued.status, 202);
  assert.ok(queued.data.runId);
  assert.equal(duplicate.status, 202);
  if (duplicate.data.runId) assert.equal(duplicate.data.runId, queued.data.runId);
  else assert.equal(duplicate.data.state, "IN_PROGRESS");
  assert.equal(modelCalls, 1, "same idempotency key must reserve before calling the model");
  assert.equal(queued.data.plannerMode, "model", "report assistant should use the configured default model");
  let completed;
  for (let i = 0; i < 60; i++) {
    const current = await request(sales.token, sales.department, "GET", "reports/runs/" + queued.data.runId);
    if (["COMPLETED", "FAILED", "PERMISSION_DENIED"].includes(current.data.state)) { completed = current.data; break; }
    await new Promise(resolve => setTimeout(resolve, 250));
  }
  assert.equal(completed?.state, "COMPLETED", JSON.stringify(completed));
  assert.equal(completed.result.kpi.order_count.value, 3);
  const replayed = await request(sales.token, sales.department, "POST", "reports/assistant:generate", generationBody, { "Idempotency-Key": generationKey });
  assert.equal(replayed.status, 202);
  assert.equal(replayed.data.runId, queued.data.runId);
  assert.equal(modelCalls, 1, "completed replay must not call the model again");
  modelBehavior = "failure";
  const degraded = await request(sales.token, sales.department, "POST", "reports/assistant:generate", generationBody);
  assert.equal(degraded.data.plannerMode, "rules");
  assert.equal(degraded.data.degraded, true);
  assert.equal(degraded.data.degradationReason, "REPORT_MODEL_UNAVAILABLE");
  assert.ok(degraded.data.runId);
  modelBehavior = "needs-input";
  const clarification = await request(sales.token, sales.department, "POST", "reports/assistant:generate", generationBody);
  assert.equal(clarification.data.state, "NEEDS_INPUT");
  assert.equal(clarification.data.plannerMode, "model");
  assert.equal(clarification.data.degraded, false);
  assert.equal(clarification.data.degradationReason, "");
  assert.equal(clarification.data.plannerMessage, "请补充统计时间范围");
  console.log(JSON.stringify({ ok: true, plannerMode: queued.data.plannerMode, degradedMode: degraded.data.plannerMode, clarificationMode: clarification.data.plannerMode, runId: queued.data.runId }, null, 2));
} finally {
  mock.close();
  const dbpass = path.join(localRoot, "dbpass");
  if (createdId && fs.existsSync(dbpass)) {
    if (originalDefault) {
      if (originalDefault.enabled) await request(login.token, login.department, "POST", "model-config/default", { id: originalDefault.id });
      else await request(login.token, login.department, "POST", "model-config", { ...originalDefault, enabled: false, isDefault: true, apiKey: "", clearApiKey: false });
    }
    const { default: pg } = await import("pg");
    const db = new pg.Client({ host: "127.0.0.1", port: pgPort, database: "moonbridge_local", user: "mbtest", password: fs.readFileSync(dbpass, "utf8").trim(), ssl: false });
    await db.connect();
    try { await db.query("delete from bridge.model_providers where id=$1", [createdId]); } finally { await db.end(); }
  }
}
