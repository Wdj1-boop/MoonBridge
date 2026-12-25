import assert from "node:assert/strict";
import fs from "node:fs";
import { randomUUID, createHash } from "node:crypto";
import { createServer } from "node:http";
import { chromium } from "playwright";
import { PDFDocument, StandardFonts } from "pdf-lib";
import { zipSync, strToU8 } from "fflate";

export async function enterpriseSmoke(origin) {
  const calls = [];
  const mock = createServer(async (req, res) => {
    let body = "";
    for await (const chunk of req) body += chunk;
    calls.push({ url: req.url, method: req.method, authorization: req.headers.authorization, body });
    if (req.url === "/") {
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ status: "ok" }));
      return;
    }
    if (req.url === "/v1/embeddings") {
      const input = JSON.parse(body);
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ data: input.input.map((text, index) => ({ index, embedding: [text.includes("订单") ? 1 : 0, text.includes("毛利") ? 1 : 0, 0.5] })) }));
      return;
    }
    if (req.url === "/external/orders") {
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ items: [{ orderId: "EXT1", department: "sales-east", customerId: "C-102" }] }));
      return;
    }
    if (req.url === "/external/inventory") {
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ items: [{ sku: "SKU-1", department: "sales-east", quantity: 8 }] }));
      return;
    }
    if (req.url === "/external/bad") {
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ items: [{ orderId: "BAD", department: "finance-only" }] }));
      return;
    }
    res.writeHead(404).end();
  });
  await new Promise(resolve => mock.listen(0, "127.0.0.1", resolve));
  const baseUrl = `http://127.0.0.1:${mock.address().port}`;
  const login = async username => {
    const response = await fetch(origin + "/api/v1/local-login", { method: "POST", headers: { "Content-Type": "application/json", Origin: origin }, body: JSON.stringify({ username, password: "Demo@12345" }) });
    assert.equal(response.status, 200);
    return (await response.json()).token;
  };
  const adminToken = await login("admin");
  const salesToken = await login("sales");
  const api = async (path, token, body) => {
    const response = await fetch(origin + "/api/v1/" + path, {
      method: body ? "POST" : "GET",
      headers: { "Content-Type": "application/json", Origin: origin, Authorization: "Bearer " + token, "X-MoonBridge-Department": "sales-east", ...(body ? { "Idempotency-Key": randomUUID() } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    });
    const data = await response.json();
    return { status: response.status, data };
  };
  const waitResource = async (id, token = salesToken) => {
    for (let attempt = 0; attempt < 160; attempt++) {
      const result = await api("runs/" + id, token);
      if (["COMPLETED", "PARTIAL", "FAILED", "INVALIDATED"].includes(result.data.state)) return result.data;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw Error("resource completion timeout");
  };
  const waitOrchestration = async id => {
    for (let attempt = 0; attempt < 160; attempt++) {
      const rows = await api("orchestrations", salesToken);
      const result = rows.data.find(item => item.id === id);
      if (result && ["COMPLETED", "PARTIAL", "FAILED"].includes(result.state)) return result;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw Error("orchestration completion timeout");
  };
  const cleanup = async () => {
    const documents = await api("rag/documents", adminToken);
    if (documents.status === 200) {
      for (const document of documents.data) {
        if (!document.sourceRef && document.title !== "客户经营统计口径" && document.status !== "revoked") await api("rag/documents/delete", adminToken, { id: document.id });
      }
    }
    for (const [path, body] of [
      ["integration/interfaces/delete", { id: "mock.orders" }],
      ["integration/interfaces/delete", { id: "mock.bad" }],
      ["integration/interfaces/delete", { id: "mock.write" }],
      ["integration/interfaces/delete", { id: "mock.inventory" }],
      ["integration/services/delete", { id: "mock-erp" }],
      ["middleware/delete", { id: "embedding-smoke" }],
      ["middleware/delete", { id: "custom-search-smoke" }],
      ["org/assignments/save", { subject: "sales", department: "sales-east", roleId: "role-employee" }],
      ["org/roles/delete", { id: "role-smoke-child" }],
    ]) await api(path, adminToken, body);
  };
  const browser = await chromium.launch({ executablePath: fs.existsSync("C:/Program Files/Google/Chrome/Application/chrome.exe") ? "C:/Program Files/Google/Chrome/Application/chrome.exe" : undefined, headless: true });
  try {
    const catalog = await api("integration/catalog", adminToken);
    assert.equal(catalog.status, 200);
    assert.ok(catalog.data.interfaces.some(item => item.id === "demo.sales.orders"));
    const local = await api("integration/invoke", salesToken, { interfaceId: "demo.sales.orders", input: { customerId: "C-102", month: "2026-11" } });
    assert.equal(local.status, 202);
    const localDone = await waitResource(local.data.runId);
    assert.equal(localDone.result.output.items.length, 4);
    const plan = await api("plans", salesToken, { capability: "sales.customer_month", input: { customerId: "C-102", month: "2026-11", metrics: ["order_count"] } });
    assert.equal(plan.status, 201);
    assert.equal((await api("runs", salesToken, { planId: plan.data.id })).status, 202);
    assert.equal((await api("runs", salesToken, { planId: plan.data.id })).status, 422);

    const secret = "external-smoke-token-123456";
    assert.equal((await api("integration/services/save", adminToken, { id: "mock-erp", name: "外部 Mock ERP", baseUrl, authType: "bearer", credential: secret, status: "active" })).status, 200);
    const schema = { type: "object", properties: { customerId: { type: "string" }, month: { type: "string" } }, required: ["customerId", "month"], additionalProperties: false };
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "mock.orders", serviceId: "mock-erp", module: "销售", name: "外部订单", description: "订单", method: "POST", path: "/external/orders", action: "read", scope: "sales.customer_month", requestSchema: schema, responseMapping: { departmentField: "department" }, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "mock.bad", serviceId: "mock-erp", module: "销售", name: "越权响应", description: "订单", method: "POST", path: "/external/bad", action: "read", scope: "sales.customer_month", requestSchema: schema, responseMapping: { departmentField: "department" }, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "mock.write", serviceId: "mock-erp", module: "客户", name: "客户备注修改", description: "备注", method: "POST", path: "/external/write", action: "write", scope: "crm.customer_note_update", requestSchema: schema, responseMapping: {}, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "mock.inventory", serviceId: "mock-erp", module: "库存", name: "库存查询", description: "库存数量和仓库信息", method: "POST", path: "/external/inventory", action: "read", scope: "sales.customer_month", requestSchema: schema, responseMapping: { departmentField: "department" }, status: "active" })).status, 200);
    const external = await api("integration/invoke", salesToken, { interfaceId: "mock.orders", input: { customerId: "C-102", month: "2026-11" } });
    assert.equal(external.status, 202);
    assert.equal((await waitResource(external.data.runId)).result.output.items[0].orderId, "EXT1");
    assert.equal(calls.at(-1).authorization, `Bearer ${secret}`);
    const bad = await api("integration/invoke", salesToken, { interfaceId: "mock.bad", input: { customerId: "C-102", month: "2026-11" } });
    assert.equal(bad.status, 202);
    assert.equal((await waitResource(bad.data.runId)).result.error, "RESPONSE_SCOPE_MISMATCH");
    assert.equal((await api("integration/invoke", salesToken, { interfaceId: "mock.orders", input: { month: "2026-11" } })).status, 422);
    const writePreview = await api("integration/invoke", salesToken, { interfaceId: "mock.write", input: { customerId: "C-102", month: "2026-11" } });
    assert.equal(writePreview.status, 200);
    assert.equal(writePreview.data.state, "PREVIEW_REQUIRED");
    assert.equal(writePreview.data.executed, false);
    assert.equal(calls.some(call => call.url === "/external/write"), false);
    assert.equal((await api("integration/interfaces/delete", adminToken, { id: "mock.bad" })).status, 200);
    assert.equal((await api("integration/interfaces/delete", adminToken, { id: "mock.write" })).status, 200);
    const chatConversation = await api("conversations", salesToken, { title: "通用编排会话" });
    const conversationId = chatConversation.data.conversationId;
    const fallback = await api("assistant/chat", salesToken, { conversationId, message: "查询库存信息" });
    assert.equal(fallback.data.state, "ORCHESTRATE_REQUIRED");
    const assistantRun = await api("assistant/orchestrate", salesToken, { conversationId, goal: "查询客户 C-102 在 2026-11 的库存信息" });
    assert.equal(assistantRun.data.state, "QUEUED", JSON.stringify(assistantRun));
    const assistantPlanned = await waitResource(assistantRun.data.planningRunId);
    const assistantDone = await waitOrchestration(assistantPlanned.result.orchestrationId);
    assert.ok(Object.keys(assistantDone.shared_state).some(key => key.endsWith(":mock.inventory")), JSON.stringify(assistantDone));
    const assistantMessages = await api("conversations/" + conversationId + "/messages", salesToken);
    assert.equal(assistantMessages.data.at(-1).payload.orchestrationId, assistantPlanned.result.orchestrationId);
    assert.equal((await api("integration/interfaces/delete", adminToken, { id: "mock.inventory" })).status, 200);

    assert.equal((await api("middleware/save", adminToken, { id: "embedding-smoke", kind: "embedding", provider: "openai-compatible", url: baseUrl + "/v1", model: "bge-m3", username: "", secret, settings: {}, enabled: true })).status, 200);
    const imported = await api("rag/documents", adminToken, { title: "远程向量订单口径", fileName: "orders.md", content: "客户订单和毛利按权限口径统计。", splitMethod: "semantic", scope: "sales.customer_month" });
    assert.equal(imported.status, 202);
    assert.equal((await waitResource(imported.data.runId, adminToken)).result.embeddingModel, "bge-m3");
    assert.ok(calls.some(call => call.url === "/v1/embeddings"));
    assert.equal((await api("middleware/test", adminToken, { id: "embedding-smoke" })).data.healthy, true);
    assert.equal((await api("middleware/save", adminToken, { id: "custom-search-smoke", kind: "elasticsearch", provider: "elastic", url: baseUrl, model: "", username: "", secret: "", settings: {}, enabled: true })).status, 200);
    assert.equal((await api("middleware/test", adminToken, { id: "custom-search-smoke" })).data.healthy, true);
    assert.equal((await api("middleware/delete", adminToken, { id: "custom-search-smoke" })).status, 200);
    const searched = await api("rag/search", salesToken, { query: "订单毛利", scope: "" });
    assert.equal(searched.status, 200);
    assert.equal(searched.data.embeddingModel, "bge-m3");
    assert.ok(searched.data.items.length > 0);
    assert.ok(searched.data.items.some(item => item.embedding_model === "bge-m3" && item.score > 20));

    const uploadParts = ["客户订单按下单日期统计。", "毛利按已过账日期统计。"];
    const uploadBody = uploadParts.join("\n");
    const upload = await api("rag/uploads", adminToken, { title: "分块上传验收", fileName: "chunks.md", splitMethod: "hybrid", scope: "sales.customer_month", totalChunks: 2, totalBytes: uploadParts.reduce((sum, part) => sum + Buffer.byteLength(part), 0) });
    assert.equal(upload.status, 200);
    const uploadId = upload.data.id;
    const digest = content => createHash("sha256").update(content).digest("hex");
    assert.equal((await api("rag/uploads/" + uploadId + "/chunks", adminToken, { seq: 0, content: uploadParts[0], sha256: digest(uploadParts[0]) })).status, 200);
    assert.equal((await api("rag/uploads/" + uploadId + "/complete", adminToken, {})).status, 422);
    assert.equal((await api("rag/uploads/" + uploadId + "/chunks", adminToken, { seq: 1, content: uploadParts[1], sha256: digest("wrong") })).status, 422);
    assert.equal((await api("rag/uploads/" + uploadId + "/chunks", adminToken, { seq: 1, content: uploadParts[1], sha256: digest(uploadParts[1]) })).status, 200);
    const uploadDone = await api("rag/uploads/" + uploadId + "/complete", adminToken, {});
    assert.equal(uploadDone.status, 202);
    assert.equal((await waitResource(uploadDone.data.runId, adminToken)).state, "COMPLETED");

    const run = await api("orchestrations", salesToken, { goal: "查询中兴公司客户订单、出货和毛利并汇总" });
    assert.equal(run.status, 202);
    const orchestrationPlanned = await waitResource(run.data.planningRunId);
    const orchestrationDone = await waitOrchestration(orchestrationPlanned.result.orchestrationId);
    assert.equal(orchestrationDone.state, "COMPLETED");
    const salesRuns = await api("orchestrations", salesToken);
    assert.ok(salesRuns.data[0].steps.length >= 3);
    assert.ok(Object.keys(salesRuns.data[0].shared_state).some(key => key.endsWith(":demo.sales.orders")));
    assert.equal((await api("orchestrations", adminToken)).data.some(item => item.id === orchestrationPlanned.result.orchestrationId), false);

    assert.equal((await api("org/roles/save", adminToken, { id: "role-smoke-child", parentId: "role-employee", name: "验收子角色", level: 20, scopes: ["model"], denied: [], status: "active" })).status, 200);
    assert.equal((await api("org/assignments/save", adminToken, { subject: "sales", department: "sales-east", roleId: "role-smoke-child" })).status, 200);
    assert.equal((await api("org/roles/save", adminToken, { id: "role-smoke-child", parentId: "role-employee", name: "验收子角色", level: 20, scopes: [], denied: ["model"], status: "active" })).status, 200);
    assert.equal((await api("policy/evaluate", salesToken, { scope: "model" })).data.allowed, false);
    assert.equal((await api("org/roles/save", adminToken, { id: "role-smoke-child", parentId: "role-employee", name: "验收子角色", level: 20, scopes: ["model"], denied: [], status: "active" })).status, 200);
    assert.equal((await api("policy/evaluate", salesToken, { scope: "model" })).data.allowed, true);
    assert.equal((await api("org/roles/save", adminToken, { id: "role-employee", parentId: "", name: "企业业务员", level: 10, scopes: ["sales.customer_month", "crm.customer_note_update", "procurement.supplier_month", "model"], denied: ["sales.customer_month#posted_gross_profit"], status: "active" })).status, 200);
    assert.ok(!(await api("me", salesToken)).data.capabilities.find(item => item.code === "sales.customer_month").metrics.includes("posted_gross_profit"));
    assert.equal((await api("org/roles/save", adminToken, { id: "role-employee", parentId: "", name: "企业业务员", level: 10, scopes: ["sales.customer_month", "crm.customer_note_update", "procurement.supplier_month", "model"], denied: [], status: "active" })).status, 200);
    assert.equal((await api("org/assignments/save", adminToken, { subject: "sales", department: "sales-east", roleId: "role-manager" })).status, 200);
    assert.equal((await api("org/roles", salesToken)).status, 200);
    assert.equal((await api("org/assignments/save", salesToken, { subject: "finance", department: "sales-east", roleId: "role-admin" })).status, 403);
    assert.equal((await api("org/assignments/save", adminToken, { subject: "sales", department: "sales-east", roleId: "role-employee" })).status, 200);
    assert.equal((await api("org/roles/delete", adminToken, { id: "role-smoke-child" })).status, 200);
    assert.ok((await api("me", adminToken)).data.capabilities.some(item => item.code === "sales.customer_month"));

    const page = await browser.newPage({ viewport: { width: 1440, height: 1000 } });
    page.setDefaultTimeout(15000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.on("console", message => { if (message.type() === "error") console.error("BROWSER", message.text()); });
    await page.goto(origin);
    await page.getByLabel("密码", { exact: true }).fill("Demo@12345");
    await page.getByRole("button", { name: "登录工作台", exact: true }).click();
    await page.getByText("演示环境").waitFor();
    const click = name => page.getByRole("button", { name, exact: true }).click();
    await click("服务与接口");
    await page.getByText("本地 ERP 沙箱", { exact: true }).waitFor();
    await page.locator(".service-directory-card").filter({ hasText: "本地 ERP 沙箱" }).getByRole("button", { name: "查看模块", exact: true }).click();
    await page.locator(".service-module-card").filter({ hasText: "销售" }).getByRole("button", { name: "查看接口", exact: true }).click();
    await page.locator(".compact-row").filter({ hasText: "客户订单查询" }).getByRole("button", { name: "调试", exact: true }).click();
    await page.locator(".debug-panel textarea").fill('{"customerId":"C-102","month":"2026-11"}');
    await click("执行权限校验并调用");
    await page.locator(".result-block").waitFor();
    assert.match(await page.locator(".result-block").innerText(), /COMPLETED/);
    await page.screenshot({ path: "docs/screenshots/native-integration-catalog.png", fullPage: true });
    await click("关闭弹窗");
    await page.locator(".debug-panel").waitFor({ state: "hidden" });
    await page.locator(".service-breadcrumb").getByRole("button", { name: "服务目录", exact: true }).click();
    await page.locator(".service-directory").waitFor();
    assert.equal(await page.locator(".compact-row").count(), 0);

    await click("知识库");
    await click("检索并精排");
    await page.getByText(/知识块 #1/).first().waitFor();
    assert.equal(await page.locator(".feedback-region .enterprise-error").count(), 0);
    assert.equal(await page.locator(".feedback-region .enterprise-notice").innerText(), "操作已完成");
    await page.screenshot({ path: "docs/screenshots/native-knowledge-rag.png", fullPage: true });
    await page.route("**/api/v1/rag/search", route => route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ code: "STORE_UNAVAILABLE", traceId: "trace-demo-123" }) }));
    await click("检索并精排");
    const serviceError = page.locator(".feedback-region .enterprise-error");
    await serviceError.waitFor();
    assert.match(await serviceError.innerText(), /系统暂时无法保存或读取数据/);
    assert.match(await serviceError.innerText(), /trace-demo-123/);
    assert.match(await serviceError.innerText(), /HTTP 503/);
    assert.equal((await serviceError.innerText()).includes("操作失败，请检查后重试"), false);
    await page.unroute("**/api/v1/rag/search");
    await click("检索并精排");
    await page.locator(".feedback-region .enterprise-notice").waitFor();

    await page.getByRole("tab", { name: /文档导入与管理/ }).click();
    await page.locator(".document-list .enterprise-card").first().waitFor();
    await page.getByLabel("文档关键词").fill("customer-guide.md");
    await click("查询文档");
    assert.equal(await page.locator(".document-list .enterprise-card").count(), 1);
    assert.match(await page.locator(".document-list").innerText(), /customer-guide\.md/);
    await click("重置筛选");
    assert.ok(await page.locator(".document-list .enterprise-card").count() >= 2);
    await page.getByLabel("发布状态").selectOption("ready");
    await click("查询文档");
    assert.ok(await page.locator(".document-list .enterprise-card").count() > 0);
    await click("重置筛选");
    assert.match(await page.locator(".document-pagination").innerText(), /每页 12 份/);
    await page.getByRole("button", { name: /预览文档/ }).first().click();
    await page.getByRole("dialog").locator(".document-preview-content").waitFor();
    assert.ok((await page.getByRole("dialog").locator(".document-preview-content").innerText()).length > 0);
    await click("关闭弹窗");
    const pdf = await PDFDocument.create();
    const pdfPage = pdf.addPage([400, 300]);
    pdfPage.drawText("Customer order and profit guide", { x: 30, y: 220, size: 16, font: await pdf.embedFont(StandardFonts.Helvetica) });
    const pdfBytes = await pdf.save();
    await page.locator('input[type="file"]').setInputFiles({ name: "guide.pdf", mimeType: "application/pdf", buffer: Buffer.from(pdfBytes) });
    await page.getByLabel("知识标题").fill("PDF 订单指南");
    assert.equal(await page.getByRole("button", { name: "切分、向量化并写入", exact: true }).isDisabled(), false, await page.locator(".upload-panel").innerText());
    await click("切分、向量化并写入");
    await page.waitForFunction(() => { const button = Array.from(document.querySelectorAll("button")).find(item => item.textContent === "切分、向量化并写入"); return button && button.getAttribute("aria-busy") === "false"; }, null, { timeout: 45000 });
    await page.getByText("PDF 订单指南", { exact: true }).first().waitFor();
    const docx = zipSync({ "word/document.xml": strToU8('<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>供应商采购和出货统计规则</w:t></w:r></w:p></w:body></w:document>') });
    await page.locator('input[type="file"]').setInputFiles({ name: "supplier.docx", mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document", buffer: Buffer.from(docx) });
    await page.getByLabel("知识标题").fill("DOCX 采购规则");
    const docxUpload = await page.getByRole("button", { name: "切分、向量化并写入", exact: true });
    const formState = await page.locator(".upload-panel").innerText() + " | title=" + await page.getByLabel("知识标题").inputValue() + " | scope=" + await page.getByLabel("知识访问范围").inputValue() + " | files=" + await page.locator('input[type="file"]').evaluate(input => input.files.length);
    assert.equal(await docxUpload.isDisabled(), false, formState);
    await click("切分、向量化并写入");
    await page.getByText("DOCX 采购规则", { exact: true }).first().waitFor();

    await click("任务编排");
    await page.getByRole("tab", { name: "下发任务", exact: true }).click();
    await click("自动规划并执行");
    await page.locator(".run-detail-head").getByText("已完成", { exact: true }).waitFor({ timeout: 30000 });
    await page.screenshot({ path: "docs/screenshots/native-agent-orchestration.png", fullPage: true });
    await page.getByRole("tab", { name: "下发任务", exact: true }).click();
    await page.getByLabel("任务目标").fill("查询中兴公司客户订单、出货和毛利并汇总");
    await click("自动规划并执行");
    await page.locator(".run-detail-head").getByText("已完成", { exact: true }).waitFor({ timeout: 30000 });
    const aggregateRuns = (await api("orchestrations", adminToken)).data;
    assert.ok(aggregateRuns.length >= 2);
    const invocationCount = aggregateRuns.flatMap(item => item.agentGraph.nodes).length;
    const aggregateAgentCount = new Set(aggregateRuns.flatMap(item => item.agentGraph.nodes.map(node => node.agentId))).size;
    assert.ok(aggregateAgentCount < invocationCount);
    await page.getByRole("tab", { name: "Agent 图编排", exact: true }).click();
    await page.locator(".agent-flow").waitFor();
    await page.locator(".agent-flow-directory").waitFor();
    await page.locator(".agent-flow-active-summary").waitFor();
    assert.ok(await page.locator(".agent-flow-node").count() > 0);
    assert.equal(await page.locator(".agent-flow").getAttribute("data-aggregate"), "true");
    assert.equal(await page.getByRole("button", { name: "图编排", exact: true }).count(), 0);
    assert.equal((await page.locator(".agent-flow-nodes").textContent()).includes("接口编码"), false);
    assert.equal((await page.locator(".agent-flow-nodes").textContent()).includes("node.aggregate"), false);
    const flowNode = page.locator(".agent-flow-node").first();
    const initialTransform = await flowNode.getAttribute("transform");
    const flowBox = await flowNode.boundingBox();
    await page.mouse.move(flowBox.x + 45, flowBox.y + 25);
    await page.mouse.down();
    await page.mouse.move(flowBox.x + 95, flowBox.y + 45, { steps: 5 });
    await page.mouse.up();
    assert.notEqual(await flowNode.getAttribute("transform"), initialTransform);
    const initialSvgWidth = await page.locator(".agent-flow-svg").evaluate(element => element.style.width);
    await page.getByRole("button", { name: "放大", exact: true }).click();
    assert.notEqual(await page.locator(".agent-flow-svg").evaluate(element => element.style.width), initialSvgWidth);
    await page.getByRole("button", { name: "重置布局", exact: true }).click();
    assert.equal(await flowNode.getAttribute("transform"), initialTransform);
    await flowNode.locator(".agent-flow-node-card").click();
    const nodeDialog = page.getByRole("dialog", { name: /Agent 节点说明/ });
    await nodeDialog.waitFor();
    assert.equal(await nodeDialog.getAttribute("aria-modal"), "false");
    assert.ok((await page.locator(".agent-flow-viewport").boundingBox()).height >= 500);
    assert.ok((await nodeDialog.boundingBox()).width >= 400);
    assert.equal(await page.locator("dialog[open]").count(), 0);
    assert.ok(await nodeDialog.locator(".agent-flow-task-link").count() > 0);
    await nodeDialog.locator(".agent-flow-task-link").first().click();
    await page.locator(".step-section").waitFor();
    await page.getByRole("tab", { name: "Agent 图编排", exact: true }).click();
    await page.screenshot({ path: "docs/screenshots/native-agent-flow.png", fullPage: true });
    await page.getByRole("tab", { name: "任务记录", exact: true }).click();
    assert.ok(await page.locator(".run-history-item").count() <= 5);
    const nextPage = page.getByRole("button", { name: "下一页", exact: true });
    if (await nextPage.isEnabled()) {
      await nextPage.click();
      await page.locator(".run-pagination span").getByText(/2 \//).waitFor();
      await page.getByRole("button", { name: "上一页", exact: true }).click();
    }
    await page.getByLabel("搜索任务").fill("no-match-agent-run");
    await page.getByText("没有匹配的任务", { exact: true }).waitFor();
    await page.getByLabel("搜索任务").fill("");
    await page.getByRole("tab", { name: /Agent 管理/ }).click();
    await page.getByRole("button", { name: "查看业务权限明细", exact: true }).first().click();
    await page.getByText("外部订单", { exact: true }).first().waitFor();
    await page.getByRole("button", { name: "关闭弹窗", exact: true }).click();
    await page.getByRole("tab", { name: "任务记录", exact: true }).click();
    await click("组织与授权");
    await page.locator(".enterprise-card strong").getByText("企业业务员", { exact: true }).waitFor();
    await page.getByRole("tab", { name: /角色管理/ }).waitFor();
    await page.getByRole("tab", { name: /变更记录/ }).waitFor();
    await page.getByRole("tab", { name: /成员授权/ }).click();
    await page.getByText("保存授权", { exact: true }).waitFor();
    await page.getByRole("tab", { name: /变更记录/ }).click();
    await page.getByText("保存角色", { exact: true }).first().waitFor();
    await page.getByRole("tab", { name: /角色管理/ }).click();
    await page.screenshot({ path: "docs/screenshots/native-organization-permissions.png", fullPage: true });
    await click("基础组件");
    await page.getByText(/向量模型 · openai-compatible/).waitFor();
    await page.getByRole("button", { name: "测试连接", exact: true }).click();
    await page.getByText("连接正常", { exact: true }).waitFor();
    await click("服务与接口");
    await click("新增服务");
    await page.getByLabel("服务名称", { exact: true }).fill("无效地址验收");
    await page.getByLabel("服务 Base URL", { exact: true }).fill("ftp://invalid.example");
    await click("保存服务");
    const invalidUrlError = page.getByRole("dialog", { name: "新增服务" }).getByRole("alert").filter({ hasText: "服务地址无效" });
    await invalidUrlError.waitFor();
    assert.equal((await invalidUrlError.innerText()).includes("SERVICE_URL_INVALID"), false);
    await click("取消");
    const discardService = page.getByRole("button", { name: "放弃修改", exact: true });
    await discardService.waitFor();
    const serviceCancel = page.getByRole("button", { name: "取消", exact: true });
    await serviceCancel.focus();
    await page.keyboard.press("Enter");
    await discardService.waitFor();
    await page.getByRole("dialog", { name: "新增服务" }).waitFor();
    await page.getByRole("button", { name: "继续编辑", exact: true }).click();
    await invalidUrlError.waitFor();
    await click("取消");
    await discardService.click();
    await click("接入向导");
    await page.getByRole("button", { name: "查看配置", exact: true }).first().click();
    await page.getByRole("heading", { name: "组织与授权", exact: true, level: 1 }).waitFor();
    await page.goBack();
    await page.getByRole("heading", { name: "接入向导", exact: true, level: 1 }).waitFor();
    await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
    await page.reload();
    await page.getByRole("heading", { name: "接入向导", exact: true, level: 1 }).waitFor();
    await click("任务编排");
    await page.getByRole("tab", { name: "任务记录", exact: true }).click();
    await page.locator(".step-item").first().waitFor();
    const stepStates = await page.locator(".step-item .badge").allTextContents();
    assert.ok(stepStates.includes("已完成"));
    assert.equal(stepStates.includes("已写入"), false);
    await click("业务办理");
    await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
    const launchTab = page.getByRole("tab", { name: "发起业务", exact: true });
    await launchTab.focus();
    await page.keyboard.press("ArrowRight");
    await page.waitForFunction(() => document.querySelector('[role="tab"][aria-selected="true"]')?.textContent?.includes("最近任务"));
    assert.equal(await page.getByRole("tab", { name: /最近任务/ }).getAttribute("aria-selected"), "true");
    for (const tab of ["服务与接口", "知识库", "任务编排", "组织与授权", "基础组件"]) {
      await page.setViewportSize({ width: 390, height: 850 });
      await click("展开导航");
      await click(tab);
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
      if (tab === "任务编排") {
        await page.getByRole("tab", { name: "Agent 图编排", exact: true }).click();
        await page.locator(".agent-flow").waitFor();
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
        await page.getByRole("tab", { name: "任务记录", exact: true }).click();
      }
    }
    assert.deepEqual(errors, []);
    console.log("Enterprise interface, RAG, multi-Agent, organization, middleware and responsive UI acceptance passed");
  } finally {
    await browser.close();
    await cleanup();
    await new Promise(resolve => mock.close(resolve));
  }
}
