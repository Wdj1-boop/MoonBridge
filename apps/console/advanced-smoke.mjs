import assert from "node:assert/strict";
import fs from "node:fs";
import { createServer } from "node:http";
import { randomUUID } from "node:crypto";
import { chromium } from "playwright";

const schema = () => ({ type: "object", properties: { customerId: { type: "string" }, month: { type: "string" } }, required: ["customerId", "month"], additionalProperties: false });
const answer = content => ({ choices: [{ message: { role: "assistant", content: JSON.stringify(content) } }] });

export async function advancedSmoke(origin) {
  if (process.env.ADVANCED_ONLY !== "1") {
    // The legacy suite intentionally verifies the 300/minute limit. Start the
    // additional calls in a fresh window instead of weakening that assertion.
    const delay = 61000 - (Date.now() % 60000);
    console.log(`Waiting ${Math.ceil(delay / 1000)}s for a fresh API rate-limit window`);
    await new Promise(resolve => setTimeout(resolve, delay));
  }
  const upstream = [];
  const server = createServer(async (req, res) => {
    let body = "";
    for await (const chunk of req) body += chunk;
    upstream.push({ url: req.url, body, headers: req.headers });
    const json = value => { res.writeHead(200, { "Content-Type": "application/json" }); res.end(JSON.stringify(value)); };
    if (req.url === "/v1/chat/completions") {
      const payload = JSON.parse(body || "{}");
      const system = payload.messages?.[0]?.content || "";
      const input = JSON.parse(payload.messages?.[1]?.content || "{}");
      if (system.includes("受限工具生成器")) {
        if (input.goal?.includes("危险")) return json(answer({ name: "危险工具", description: "必须拒绝", requestSchema: { type: "object" }, steps: [{ op: "shell", command: "whoami" }], input: {} }));
        return json(answer({ name: "客户订单只读摘要", description: "仅保留订单号和部门，最多两行", requestSchema: schema(), steps: [{ op: "interface", interfaceId: "demo.sales.orders", input: { customerId: "$input.customerId", month: "$input.month" }, as: "orders" }, { op: "project", fields: ["orderId", "department"] }, { op: "limit", count: 2 }], input: { customerId: "C-102", month: "2026-11" } }));
      }
      if (system.includes("多Agent任务编排器")) return json(answer({ steps: [] }));
      if (input.document && input.rules) return json(answer(JSON.parse(input.document)));
      return json(answer({ action: "unsupported", capability: "", target: "", month: "", metrics: [], note: "", unsupported: true }));
    }
    if (req.url === "/json/orders") return json({ items: [{ orderId: "ADV-1", customerId: "C-102", department: "sales-east" }], complete: true });
    if (req.url === "/soap") {
      assert.ok(body.includes("queryCustomerOrders"));
      assert.ok(body.includes("<customerId>C-102</customerId>"));
      res.writeHead(200, { "Content-Type": "text/xml" });
      res.end("<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\"><soap:Body><queryResponse><item><orderId>SOAP-1</orderId><customerId>C-102</customerId><department>sales-east</department></item><item><orderId>SOAP-2</orderId><customerId>C-102</customerId><department>sales-east</department></item></queryResponse></soap:Body></soap:Envelope>");
      return;
    }
    if (req.url === "/soap-nested" || req.url === "/soap-nested-denied") {
      const department = req.url.endsWith("denied") ? "finance-only" : "sales-east";
      res.writeHead(200, { "Content-Type": "text/xml" });
      res.end(`<soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/"><soap:Body><queryResponse><item><orderId>NESTED-1</orderId><party><department>${department}</department><contacts><phone>10086</phone><phone>10010</phone></contacts></party></item></queryResponse></soap:Body></soap:Envelope>`);
      return;
    }
    if (req.url === "/soap-mtom") {
      const boundary = "moonbridge-mtom-boundary";
      const xml = "<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\"><soap:Body><queryResponse><item><orderId>MTOM-1</orderId><party><department>sales-east</department></party></item></queryResponse></soap:Body></soap:Envelope>";
      const body = Buffer.concat([
        Buffer.from(`--${boundary}\r\nContent-Type: application/xop+xml; charset=UTF-8\r\nContent-ID: <soap>\r\n\r\n${xml}\r\n--${boundary}\r\nContent-Type: text/plain\r\nContent-ID: <invoice-1>\r\nContent-Transfer-Encoding: binary\r\n\r\n`),
        Buffer.from("hello"),
        Buffer.from(`\r\n--${boundary}--\r\n`),
      ]);
      res.writeHead(200, { "Content-Type": `multipart/related; type="application/xop+xml"; boundary="${boundary}"` });
      res.end(body);
      return;
    }
    res.writeHead(404).end();
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  const login = async username => {
    const response = await fetch(origin + "/api/v1/local-login", { method: "POST", headers: { "Content-Type": "application/json", Origin: origin }, body: JSON.stringify({ username, password: "Demo@12345" }) });
    assert.equal(response.status, 200);
    return (await response.json()).token;
  };
  const adminToken = await login("admin");
  const salesToken = await login("sales");
  const financeToken = await login("finance");
  const api = async (path, token, body, headers = {}) => {
    const response = await fetch(origin + "/api/v1/" + path, { method: body === undefined ? "GET" : "POST", headers: { "Content-Type": "application/json", Origin: origin, ...(token ? { Authorization: "Bearer " + token } : {}), "X-MoonBridge-Department": "sales-east", ...(body !== undefined ? { "Idempotency-Key": randomUUID() } : {}), ...headers }, body: body === undefined ? undefined : JSON.stringify(body) });
    const data = await response.json();
    return { status: response.status, data };
  };
  const waitRun = async id => {
    for (let index = 0; index < 240; index++) {
      const result = await api("runs/" + id, salesToken);
      if (["COMPLETED", "PARTIAL", "FAILED", "INVALIDATED"].includes(result.data.state)) {
        return result.data;
      }
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw Error("advanced run timeout");
  };
  const initialModel = await api("model-config", adminToken);
  const originalDefault = initialModel.data.providers?.find(item => item.isDefault);
  let providerId = "";
  const serviceSecret = "advanced-service-secret-123456";
  const browser = await chromium.launch({ executablePath: fs.existsSync("C:/Program Files/Google/Chrome/Application/chrome.exe") ? "C:/Program Files/Google/Chrome/Application/chrome.exe" : undefined, headless: true });
  try {
    const savedProvider = await api("model-config", adminToken, { id: "", name: "高级能力验收模型", enabled: true, isDefault: true, providerType: "openai-compatible", baseUrl: baseUrl + "/v1", defaultModel: "advanced-planner", allowedModels: [], availableModels: ["advanced-planner"], apiKey: "advanced-model-token-123456", clearApiKey: false });
    assert.equal(savedProvider.status, 200);
    providerId = savedProvider.data.savedProviderId;
    for (const service of ["advanced-erp", "advanced-soap"]) assert.equal((await api("integration/services/save", adminToken, { id: service, name: service, baseUrl, authType: "bearer", credential: serviceSecret, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "advanced.orders", serviceId: "advanced-erp", module: "销售", name: "委派订单", description: "验证委派令牌", method: "POST", path: "/json/orders", action: "read", scope: "sales.customer_month", requestSchema: schema(), responseMapping: { departmentField: "department" }, status: "active" })).status, 200);
    const soapMapping = { transport: "genero-soap", operation: "queryCustomerOrders", namespace: "http://tempuri.org/", itemTag: "item", soapAction: "query", departmentField: "department", endpointVerified: true };
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "advanced.soap.orders", serviceId: "advanced-soap", module: "销售", name: "SOAP 订单", description: "验证 Genero SOAP", method: "POST", path: "/soap", action: "read", scope: "sales.customer_month", requestSchema: schema(), responseMapping: soapMapping, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "advanced.soap.unverified", serviceId: "advanced-soap", module: "销售", name: "未验证 SOAP", description: "必须拒绝", method: "POST", path: "/soap", action: "read", scope: "sales.customer_month", requestSchema: schema(), responseMapping: { ...soapMapping, endpointVerified: false }, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "advanced.soap.nested", serviceId: "advanced-soap", module: "销售", name: "嵌套 SOAP", description: "嵌套对象与部门路径", method: "POST", path: "/soap-nested", action: "read", scope: "sales.customer_month", requestSchema: schema(), responseMapping: { ...soapMapping, departmentField: "party.department" }, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "advanced.soap.nested_denied", serviceId: "advanced-soap", module: "销售", name: "越权嵌套 SOAP", description: "嵌套部门必须拦截", method: "POST", path: "/soap-nested-denied", action: "read", scope: "sales.customer_month", requestSchema: schema(), responseMapping: { ...soapMapping, departmentField: "party.department" }, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "advanced.soap.mtom", serviceId: "advanced-soap", module: "销售", name: "MTOM SOAP", description: "二进制附件与 XML 分离", method: "POST", path: "/soap-mtom", action: "read", scope: "sales.customer_month", requestSchema: schema(), responseMapping: { ...soapMapping, departmentField: "party.department", includeAttachments: true }, status: "active" })).status, 200);
    assert.equal((await api("integration/interfaces/save", adminToken, { id: "advanced.soap.mtom_metadata", serviceId: "advanced-soap", module: "销售", name: "MTOM 元数据", description: "默认仅返回附件元数据", method: "POST", path: "/soap-mtom", action: "read", scope: "sales.customer_month", requestSchema: schema(), responseMapping: { ...soapMapping, departmentField: "party.department" }, status: "active" })).status, 200);

    const exchanged = await api("token/exchange", salesToken, { audience: "advanced-erp", scopes: ["sales.customer_month"] });
    assert.equal(exchanged.status, 200);
    assert.ok(exchanged.data.accessToken.startsWith("mbd_"));
    assert.equal(exchanged.data.expiresIn, 60);
    assert.equal(exchanged.data.accessToken.length, 68);
    const introspected = await api("delegation/introspect", "", { token: exchanged.data.accessToken, audience: "advanced-erp" }, { "X-MoonBridge-Service-Id": "advanced-erp", "X-MoonBridge-Service-Secret": serviceSecret });
    assert.equal(introspected.status, 200);
    assert.equal(introspected.data.sub, "sales");
    assert.equal(introspected.data.scope, "sales.customer_month");
    const rfcBody = { grant_type: "urn:ietf:params:oauth:grant-type:token-exchange", subject_token: salesToken, subject_token_type: "urn:ietf:params:oauth:token-type:access_token", requested_token_type: "urn:ietf:params:oauth:token-type:access_token", audience: "advanced-erp", scope: "sales.customer_month" };
    const rfc = await api("token/exchange", salesToken, rfcBody);
    assert.equal(rfc.status, 200);
    assert.ok(rfc.data.access_token.startsWith("mbd_"));
    assert.equal(rfc.data.issued_token_type, "urn:ietf:params:oauth:token-type:access_token");
    assert.equal(rfc.data.token_type, "Bearer");
    assert.equal(rfc.data.scope, "sales.customer_month");
    assert.equal(rfc.data.expires_in, 60);
    for (const body of [
      { audience: "advanced-erp", scopes: ["sales.customer_month"] },
      { ...rfcBody, subject_token: exchanged.data.accessToken },
    ]) {
      const chained = await api("token/exchange", exchanged.data.accessToken, body);
      assert.equal(chained.status, 403);
      assert.equal(chained.data.code, "DELEGATION_CHAIN_DENIED");
    }
    assert.equal((await api("token/exchange", salesToken, { ...rfcBody, subject_token: "incorrect-subject-token" })).status, 403);
    const formResponse = await fetch(origin + "/api/v1/token/exchange", { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded", Origin: origin, Authorization: "Bearer " + salesToken, "X-MoonBridge-Department": "sales-east" }, body: new URLSearchParams(rfcBody) });
    assert.equal(formResponse.status, 200);
    const formToken = await formResponse.json();
    assert.ok(formToken.access_token.startsWith("mbd_"));
    const duplicateForm = await fetch(origin + "/api/v1/token/exchange", { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded", Origin: origin, Authorization: "Bearer " + salesToken }, body: new URLSearchParams(rfcBody).toString() + "&audience=other" });
    assert.equal(duplicateForm.status, 400);
    assert.equal((await api("delegation/introspect", "", { token: exchanged.data.accessToken, audience: "wrong-audience" }, { "X-MoonBridge-Service-Id": "advanced-erp", "X-MoonBridge-Service-Secret": serviceSecret })).status, 403);
    assert.equal((await api("delegation/introspect", "", { token: exchanged.data.accessToken, audience: "advanced-erp" }, { "X-MoonBridge-Service-Id": "advanced-erp", "X-MoonBridge-Service-Secret": "incorrect-service-secret-123" })).status, 401);
    assert.equal((await api("token/exchange", salesToken, { audience: "advanced-erp", scopes: ["catalog"] })).status, 403);
    assert.equal((await api("delegation/revoke", salesToken, { jti: exchanged.data.jti })).status, 200);
    assert.equal((await api("delegation/introspect", "", { token: exchanged.data.accessToken, audience: "advanced-erp" }, { "X-MoonBridge-Service-Id": "advanced-erp", "X-MoonBridge-Service-Secret": serviceSecret })).status, 401);
    const basePlan = await api("plans", salesToken, { capability: "sales.customer_month", input: { customerId: "C-102", month: "2026-11", metrics: ["posted_gross_profit"] } });
    const baseRun = await api("runs", salesToken, { planId: basePlan.data.id });
    assert.equal((await waitRun(baseRun.data.runId)).state, "COMPLETED");

    const jsonRun = await api("integration/invoke", salesToken, { interfaceId: "advanced.orders", input: { customerId: "C-102", month: "2026-11" } });
    assert.equal(jsonRun.status, 202);
    assert.equal((await waitRun(jsonRun.data.runId)).result.output.items[0].orderId, "ADV-1");
    const jsonCall = upstream.find(call => call.url === "/json/orders");
    assert.ok(jsonCall.headers["x-moonbridge-delegation"]?.startsWith("mbd_"));
    const downstreamIdentity = await api("delegation/introspect", "", { token: jsonCall.headers["x-moonbridge-delegation"], audience: "advanced-erp" }, { "X-MoonBridge-Service-Id": "advanced-erp", "X-MoonBridge-Service-Secret": serviceSecret });
    assert.equal(downstreamIdentity.data.sub, "sales");

    const soapCount = upstream.filter(call => call.url === "/soap").length;
    const soapRun = await api("integration/invoke", salesToken, { interfaceId: "advanced.soap.orders", input: { customerId: "C-102", month: "2026-11" } });
    assert.equal((await waitRun(soapRun.data.runId)).result.output.items.length, 2);
    const unverified = await api("integration/invoke", salesToken, { interfaceId: "advanced.soap.unverified", input: { customerId: "C-102", month: "2026-11" } });
    assert.equal((await waitRun(unverified.data.runId)).result.error, "SOAP_ENDPOINT_NOT_VERIFIED");
    assert.equal(upstream.filter(call => call.url === "/soap").length, soapCount + 1);
    const nestedRun = await api("integration/invoke", salesToken, { interfaceId: "advanced.soap.nested", input: { customerId: "C-102", month: "2026-11" } });
    const nestedResult = await waitRun(nestedRun.data.runId);
    assert.equal(nestedResult.result.output.items[0].party.department, "sales-east");
    assert.equal(nestedResult.result.output.items[0].party.contacts.phone.length, 2);
    const nestedDenied = await api("integration/invoke", salesToken, { interfaceId: "advanced.soap.nested_denied", input: { customerId: "C-102", month: "2026-11" } });
    assert.equal((await waitRun(nestedDenied.data.runId)).result.error, "RESPONSE_SCOPE_MISMATCH");
    const mtomRun = await api("integration/invoke", salesToken, { interfaceId: "advanced.soap.mtom", input: { customerId: "C-102", month: "2026-11" } });
    const mtomResult = await waitRun(mtomRun.data.runId);
    assert.equal(mtomResult.result.output.items[0].party.department, "sales-east");
    assert.equal(mtomResult.result.output.attachments[0].cid, "invoice-1");
    assert.equal(mtomResult.result.output.attachments[0].size, 5);
    assert.equal(mtomResult.result.output.attachments[0].sha256, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824");
    assert.equal(mtomResult.result.output.attachments[0].contentBase64, "aGVsbG8=");
    const metadataRun = await api("integration/invoke", salesToken, { interfaceId: "advanced.soap.mtom_metadata", input: { customerId: "C-102", month: "2026-11" } });
    const metadataResult = await waitRun(metadataRun.data.runId);
    assert.equal(metadataResult.result.output.attachments[0].contentBase64, undefined);
    assert.equal(metadataResult.result.output.attachments[0].sha256, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824");

    assert.equal((await api("tools/generate", salesToken, { goal: "危险：生成 shell 工具" })).status, 422);
    const generationKey = randomUUID();
    const generated = await api("tools/generate", salesToken, { goal: "为 C-102 在 2026-11 创建只读摘要" }, { "Idempotency-Key": generationKey });
    assert.equal(generated.status, 202);
    const generationReplay = await api("tools/generate", salesToken, { goal: "为 C-102 在 2026-11 创建只读摘要" }, { "Idempotency-Key": generationKey });
    assert.equal(generationReplay.data.toolId, generated.data.toolId);
    assert.equal(generationReplay.data.runId, generated.data.runId);
    assert.equal((await api("tools/generate", salesToken, { goal: "不同参数" }, { "Idempotency-Key": generationKey })).status, 409);
    const sandboxRun = await waitRun(generated.data.runId);
    assert.equal(sandboxRun.state, "COMPLETED");
    assert.equal(sandboxRun.result.sandbox.passed, true);
    const toolId = generated.data.toolId;
    let tools = (await api("tools", salesToken)).data;
    assert.equal(tools.find(item => item.id === toolId).status, "TEMPORARY_ACTIVE");
    for (let index = 0; index < 20; index++) {
      const invoked = await api("tools/invoke", salesToken, { toolId, input: { customerId: "C-102", month: "2026-11" }, sessionId: "advanced-session-" + (index % 3) });
      assert.equal(invoked.status, 202);
      const completed = await waitRun(invoked.data.runId);
      assert.equal(completed.state, "COMPLETED");
      assert.equal(completed.result.output.items.length, 2);
    }
    tools = (await api("tools", salesToken)).data;
    assert.equal(tools.find(item => item.id === toolId).status, "PENDING_APPROVAL");
    const approved = await api("tools/review", financeToken, { toolId, decision: "approve", comment: "独立复核通过" });
    assert.equal(approved.status, 200);
    assert.equal(approved.data.status, "PROJECT_ACTIVE");
    assert.equal(approved.data.reviewer, "finance");
    const interfaceBefore = (await api("integration/catalog", adminToken)).data.interfaces.find(item => item.id === "demo.sales.orders");
    const interfaceBody = { id: interfaceBefore.id, serviceId: interfaceBefore.service_id, module: interfaceBefore.module, name: interfaceBefore.name, description: interfaceBefore.description, method: interfaceBefore.method, path: interfaceBefore.path, action: interfaceBefore.action, scope: interfaceBefore.scope, requestSchema: interfaceBefore.request_schema, responseMapping: interfaceBefore.response_mapping, status: "active" };
    assert.equal((await api("integration/interfaces/save", adminToken, { ...interfaceBody, description: "契约升级验收" })).status, 200);
    assert.equal((await api("tools/invoke", salesToken, { toolId, input: { customerId: "C-102", month: "2026-11" }, sessionId: "stale-contract" })).status, 409);
    const revalidated = await api("tools/revalidate", salesToken, { toolId });
    assert.equal(revalidated.status, 202);
    assert.equal((await waitRun(revalidated.data.runId)).result.toolStatus, "PENDING_APPROVAL");
    tools = (await api("tools", salesToken)).data;
    assert.equal(tools.find(item => item.id === toolId).version, 2);
    const reapproved = await api("tools/review", financeToken, { toolId, decision: "approve", comment: "新契约独立复核通过" });
    assert.equal(reapproved.status, 200);
    const resumed = await api("tools/invoke", salesToken, { toolId, input: { customerId: "C-102", month: "2026-11" }, sessionId: "revalidated-contract" });
    assert.equal((await waitRun(resumed.data.runId)).state, "COMPLETED");

    // Runtime Agent scheduling: an archived tool joins the MCP directory, reuses
    // the same contract/scope checks, and only ever runs its reviewed read-only DSL.
    const rpc = async (body, token) => {
      const response = await fetch(origin + "/mcp", { method: "POST", headers: { "Content-Type": "application/json", Origin: origin, ...(token ? { Authorization: "Bearer " + token } : {}), "X-MoonBridge-Department": "sales-east" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, ...body }) });
      return { status: response.status, data: await response.json() };
    };
    const mcpArgs = { customerId: "C-102", month: "2026-11" };
    const listed = await rpc({ method: "tools/list" }, salesToken);
    assert.equal(listed.status, 200);
    const mcpTool = listed.data.result.tools.find(item => item.name === "tool_" + toolId);
    assert.ok(mcpTool, "an archived tool must appear in the runtime tool directory");
    assert.equal(mcpTool.inputSchema.type, "object");
    const forged = await rpc({ method: "tools/call", params: { name: "tool_" + toolId + "/../../etc/passwd", arguments: mcpArgs } }, salesToken);
    assert.ok(forged.data.error, "a forged tool name must never be callable");
    const wrongArgs = await rpc({ method: "tools/call", params: { name: "tool_" + toolId, arguments: { customerId: "C-102" } } }, salesToken);
    assert.ok(wrongArgs.data.error, "arguments must match the archived request schema");
    const notArchived = await rpc({ method: "tools/call", params: { name: "tool_11111111-1111-4111-8111-111111111111", arguments: mcpArgs } }, salesToken);
    assert.ok(notArchived.data.error, "an unknown tool id must not resolve to a run");
    const mcpInvoked = await rpc({ method: "tools/call", params: { name: "tool_" + toolId, arguments: mcpArgs } }, salesToken);
    assert.equal(mcpInvoked.status, 200);
    assert.ok(mcpInvoked.data.result.structuredContent.runId);
    const mcpRun = await waitRun(mcpInvoked.data.result.structuredContent.runId);
    assert.equal(mcpRun.state, "COMPLETED");
    assert.equal(mcpRun.result.output.items.length, 2);

    const suspended = await api("tools/suspend", salesToken, { toolId, comment: "停用生命周期验收" });
    assert.equal(suspended.status, 200);
    assert.equal(suspended.data.status, "SUSPENDED");
    assert.equal((await api("tools/invoke", salesToken, { toolId, input: { customerId: "C-102", month: "2026-11" }, sessionId: "suspended-tool" })).status, 403);
    const suspendedList = await rpc({ method: "tools/list" }, salesToken);
    assert.equal(suspendedList.data.result.tools.some(item => item.name === "tool_" + toolId), false, "a suspended tool must leave the runtime directory");
    const suspendedCall = await rpc({ method: "tools/call", params: { name: "tool_" + toolId, arguments: mcpArgs } }, salesToken);
    assert.ok(suspendedCall.data.error, "a suspended tool must reject runtime calls");
    assert.equal((await api("integration/interfaces/save", adminToken, interfaceBody)).status, 200);

    const localRoot = process.env.MB_LOCAL_ROOT || "";
    const dbpass = localRoot ? localRoot + "/dbpass" : "";
    if (dbpass && fs.existsSync(dbpass)) {
      const { default: pg } = await import("pg");
      const db = new pg.Client({ host: "127.0.0.1", port: Number(process.env.MB_LOCAL_PG_PORT || 55439), database: "moonbridge_local", user: "mbtest", password: fs.readFileSync(dbpass, "utf8").trim(), ssl: false });
      await db.connect();
      let pageIds = [];
      try {
        const inserted = await db.query(
          "insert into bridge.dynamic_tools(id,binding,department,owner_name,name,description,language,code,input,code_hash,contract_hash,status,version) select gen_random_uuid(),binding,department,owner_name,name,description,language,code,input,code_hash,contract_hash,'PROJECT_ACTIVE',1 from bridge.dynamic_tools where id=$1 cross join generate_series(1,55) returning id",
          [toolId],
        );
        pageIds = inserted.rows.map(row => row.id);
        const firstPage = await rpc({ method: "tools/list" }, salesToken);
        assert.equal(firstPage.status, 200);
        assert.equal(firstPage.data.result.tools.filter(item => item.name.startsWith("tool_")).length, 50);
        assert.ok(firstPage.data.result.nextCursor, "more than 50 active tools must expose nextCursor");
        const secondPage = await rpc({ method: "tools/list", params: { cursor: firstPage.data.result.nextCursor } }, salesToken);
        assert.equal(secondPage.status, 200);
        assert.equal(secondPage.data.result.tools.filter(item => item.name.startsWith("tool_")).length, 5);
        assert.equal(secondPage.data.result.nextCursor || "", "");
        const secondCall = await rpc({ method: "tools/call", params: { name: secondPage.data.result.tools[0].name, arguments: mcpArgs } }, salesToken);
        assert.equal(secondCall.status, 200, "a tool outside the first page must remain callable");
        assert.equal((await waitRun(secondCall.data.result.structuredContent.runId)).state, "COMPLETED");
      } finally {
        if (pageIds.length) await db.query("delete from bridge.dynamic_tools where id=any($1::uuid[])", [pageIds]);
        await db.end();
      }
    }

    const automatic = await api("orchestrations", salesToken, { goal: "为 C-102 在 2026-11 制作只读摘要", conversationId: "" });
    assert.equal(automatic.status, 202);
    const automaticPlan = await waitRun(automatic.data.planningRunId);
    assert.ok(automaticPlan.result.dynamicTool?.toolId);
    assert.equal((await waitRun(automaticPlan.result.dynamicTool.runId)).state, "COMPLETED");

    const importKey = randomUUID();
    const importDocument = { schemaVersion: "moonbridge.service-import/v1", service: { name: "幂等扫描服务", baseUrl, authType: "none", description: "重复导入验证" }, interfaces: [{ id: "idem.orders", module: "销售", capability: "客户经营", name: "幂等订单", description: "幂等扫描", method: "POST", path: "/json/orders", action: "read", scope: "sales.customer_month", requestSchema: schema(), responseMapping: { departmentField: "department" } }], accessPolicy: [{ interfaceId: "idem.orders", roles: ["employee", "manager"] }], orchestration: { name: "幂等应用", description: "重复导入验证", steps: [{ interfaceId: "idem.orders", inputTemplate: { customerId: "C-102", month: "2026-11" } }] } };
    const imported = await api("integration/document-import", adminToken, { fileName: "idem-scan.json", content: JSON.stringify(importDocument) }, { "Idempotency-Key": importKey });
    assert.equal(imported.status, 200);
    const importReplay = await api("integration/document-import", adminToken, { fileName: "idem-scan.json", content: JSON.stringify(importDocument) }, { "Idempotency-Key": importKey });
    assert.equal(importReplay.data.importId, imported.data.importId);
    assert.equal((await api("integration/document-import", adminToken, { fileName: "changed.json", content: "{}" }, { "Idempotency-Key": importKey })).status, 409);

    const t100Origin = process.env.SMOKE_T100_ORIGIN;
    assert.ok(t100Origin);
    const directDenied = await fetch(t100Origin + "/operations/queryCustomerOrders", { method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer demo-t100-adapter-token-1234567890" }, body: JSON.stringify({ customerId: "C-102", month: "2026-11" }) });
    assert.equal(directDenied.status, 401);
    const t100Source = { id: "", name: "高级验收 T100 适配器", description: "真实下游委派验证", sourceType: "t100_adapter", host: "", port: Number(new URL(t100Origin).port), username: "", repository: t100Origin, rootPath: "default", repoRef: "main", baseUrl: t100Origin, authType: "none", knownHosts: "", privateKey: "", includeRules: [], excludeRules: [], enabled: true };
    const t100Sources = await api("integration/remote-sources/save", adminToken, t100Source);
    const t100SourceId = t100Sources.data.find(item => item.name === t100Source.name).id;
    const t100Start = await api("integration/remote-scans", adminToken, { sourceId: t100SourceId, repoRef: "main" });
    assert.equal(t100Start.status, 202);
    let t100View;
    for (let index = 0; index < 100; index++) {
      t100View = await api("integration/remote-scans/" + t100Start.data.jobId, adminToken);
      if (t100View.data.job?.status === "review") break;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    assert.equal(t100View.data.job.status, "review");
    const t100Draft = structuredClone(t100View.data.job.draft);
    t100Draft.interfaces = t100Draft.interfaces.map(item => ({ ...item, roles: ["employee", "manager"] }));
    const t100Applied = await api("integration/document-import/apply", adminToken, { id: t100View.data.job.draft_import_id, draft: t100Draft });
    assert.equal(t100Applied.status, 200);
    const semanticDocuments = (await api("rag/documents", adminToken)).data;
    const scannedSemantics = semanticDocuments.filter(item => item.sourceRef?.startsWith("remote-scan:") && item.title.includes("T100"));
    assert.equal(scannedSemantics.length, t100Draft.interfaces.length, "each published scan interface must have a scoped semantic document");
    assert.ok(scannedSemantics.every(item => item.status === "ready" && item.chunkCount === 1));
    const semanticSearch = await api("rag/search", adminToken, { query: "客户订单", scope: "t100.customer.orders.read" });
    assert.equal(semanticSearch.status, 200);
    assert.ok(semanticSearch.data.items.some(item => item.scope === "t100.customer.orders.read" && item.content.includes("queryCustomerOrders") && !item.content.includes("projectScan")), "scan search must return normalized interface semantics");
    const t100ServiceId = t100Applied.data.serviceId;
    assert.equal((await api("integration/services/save", adminToken, { id: t100ServiceId, name: "高级验收 T100 适配器", baseUrl: t100Origin, authType: "bearer", credential: "demo-t100-adapter-token-1234567890", status: "active" })).status, 200);
    assert.equal((await api("org/assignments/save", adminToken, { subject: "sales", department: "sales-east", roleId: t100ServiceId + ".employee" })).status, 200);
    const t100Interface = t100Applied.data.catalog.interfaces.find(item => item.service_id === t100ServiceId && item.name === "T100 客户订单查询");
    const t100Run = await api("integration/invoke", salesToken, { interfaceId: t100Interface.id, input: { customerId: "C-102", month: "2026-11" } });
    assert.equal(t100Run.status, 202);
    assert.equal((await waitRun(t100Run.data.runId)).result.output.items[0].orderId, "T100-SO-001");
    assert.equal((await api("org/assignments/save", adminToken, { subject: "sales", department: "sales-east", roleId: "role-employee" })).status, 200);
    await api("orchestration/apps/delete", adminToken, { id: t100Applied.data.application.id });
    for (const item of t100Applied.data.catalog.interfaces.filter(item => item.service_id === t100ServiceId)) await api("integration/interfaces/delete", adminToken, { id: item.id });
    for (const suffix of ["coordinator", "executor", "summarizer"]) await api("agents/delete", adminToken, { id: t100ServiceId + "." + suffix });
    await api("org/roles/delete", adminToken, { id: t100ServiceId + ".manager" });
    await api("org/roles/delete", adminToken, { id: t100ServiceId + ".employee" });
    await api("integration/services/delete", adminToken, { id: t100ServiceId });

    assert.equal((await api("org/roles/save", adminToken, { id: "advanced-revoke-role", parentId: "", name: "撤权验收角色", level: 10, scopes: ["model"], denied: ["sales.customer_month"], status: "active" })).status, 200);
    assert.equal((await api("org/assignments/save", adminToken, { subject: "sales", department: "sales-east", roleId: "advanced-revoke-role" })).status, 200);
    const revokedTools = (await api("tools", salesToken)).data;
    assert.equal(revokedTools.find(item => item.id === toolId).code, null);
    assert.equal(revokedTools.find(item => item.id === toolId).sandbox_report.state, "POLICY_CHANGED");
    assert.equal((await api("org/assignments/save", adminToken, { subject: "sales", department: "sales-east", roleId: "role-employee" })).status, 200);
    assert.equal((await api("org/roles/delete", adminToken, { id: "advanced-revoke-role" })).status, 200);

    const page = await browser.newPage();
    await page.addInitScript(token => { sessionStorage.setItem("moonbridge.native.local", token); sessionStorage.setItem("moonbridge.native.department", "sales-east"); }, adminToken);
    await page.goto(origin, { waitUntil: "networkidle" });
    await page.getByRole("button", { name: "动态工具", exact: true }).click();
    await page.getByRole("heading", { name: "动态工具池" }).waitFor();
    await page.close();
    console.log("Delegation exchange/revoke, downstream interceptor, AI DSL sandbox/revalidation, async idempotency, independent tool archive/suspend, MCP runtime tool directory, verified Genero SOAP/MTOM and real T100 authorization passed");
  } finally {
    await api("org/assignments/save", adminToken, { subject: "sales", department: "sales-east", roleId: "role-employee" });
    await api("org/roles/delete", adminToken, { id: "advanced-revoke-role" });
    for (const id of ["advanced.orders", "advanced.soap.orders", "advanced.soap.unverified", "advanced.soap.nested", "advanced.soap.nested_denied", "advanced.soap.mtom", "advanced.soap.mtom_metadata"]) await api("integration/interfaces/delete", adminToken, { id });
    for (const id of ["advanced-erp", "advanced-soap"]) await api("integration/services/delete", adminToken, { id });
    if (originalDefault) {
      await api("model-config/default", adminToken, { id: originalDefault.id });
      await api("model-config/delete", adminToken, { id: providerId });
    } else if (providerId) {
      await api("model-config", adminToken, { id: providerId, name: "高级能力验收模型（已停用）", enabled: false, isDefault: true, providerType: "openai-compatible", baseUrl: baseUrl + "/v1", defaultModel: "advanced-planner", allowedModels: [], availableModels: ["advanced-planner"], apiKey: "advanced-model-token-123456", clearApiKey: false });
    }
    await browser.close();
    await new Promise(resolve => server.close(resolve));
  }
}
