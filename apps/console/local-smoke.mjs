import assert from "node:assert/strict";
import fs from "node:fs";
import { randomUUID } from "node:crypto";
import { chromium } from "playwright";
import { createServer } from "node:http";

export async function smoke(origin) {
  const login = (username, password, from = origin) =>
    fetch(origin + "/api/v1/local-login", {
      method: "POST",
      headers: { "Content-Type": "application/json", Origin: from },
      body: JSON.stringify({ username, password }),
    });
  const api = (path, token, body) =>
    fetch(origin + "/api/v1/" + path, {
      method: body ? "POST" : "GET",
      headers: {
        "Content-Type": "application/json",
        Origin: origin,
        Authorization: "Bearer " + token,
        ...(body ? { "Idempotency-Key": randomUUID() } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    });
  assert.equal((await login("admin", "bad")).status, 401);
  assert.equal(
    (await login("admin", "Demo@12345", "https://invalid.example")).status,
    403,
  );
  assert.equal((await fetch(origin + "/api/v1/me")).status, 401);
  const adminResponse = await login("admin", "Demo@12345");
  const salesResponse = await login("sales", "Demo@12345");
  assert.equal(adminResponse.status, 200);
  assert.equal(salesResponse.status, 200);
  const adminToken = (await adminResponse.json()).token;
  const salesToken = (await salesResponse.json()).token;
  const isolated = await api("conversations", adminToken, {
    title: "权限隔离验证",
  });
  assert.equal(isolated.status, 200);
  const isolatedId = (await isolated.json()).conversationId;
  assert.equal(
    (await api(`conversations/${isolatedId}/messages`, salesToken)).status,
    404,
  );
  assert.equal(
    (await api(`conversations/${isolatedId}/delete`, adminToken, {})).status,
    200,
  );

  const chrome =
    process.env.CHROME_PATH ||
    "C:/Program Files/Google/Chrome/Application/chrome.exe";
  const browser = await chromium.launch({
    executablePath: fs.existsSync(chrome) ? chrome : undefined,
    headless: true,
  });
  try {
    const page = await browser.newPage({ viewport: { width: 1440, height: 1000 } });
    page.setDefaultTimeout(12000);
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    page.on("console", (msg) => {
      if (msg.type() === "error" && msg.text().includes("Security Policy"))
        errors.push(msg.text());
    });
    const click = (name) =>
      page.getByRole("button", { name, exact: true }).click();
    const signIn = async (role) => {
      await page.getByRole("button", { name: new RegExp(role) }).click();
      await page.getByLabel("密码", { exact: true }).fill("Demo@12345");
      await click("登录工作台");
      await page.getByText("Native · 本地演示").waitFor();
      await page.locator("fieldset.stack:enabled").waitFor();
    };
    const send = async (text) => {
      await page.locator("fieldset.stack:enabled").waitFor();
      const count = await page.locator(".assistant-message.assistant").count();
      const response = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/assistant/chat");
      const currentId = await page.locator(".assistant-console").getAttribute("data-conversation-id");
      await page.getByLabel("向 AI 提问或下发任务").fill(text);
      const planning = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/assistant/plan");
      await click("发送");
      const planningBody = await (await planning).json();
      const chatResponse = await response;
      assert.equal(chatResponse.status(), 200);
      assert.equal((await chatResponse.json()).conversationId, currentId);
      await page
        .locator(".assistant-message.assistant")
        .nth(count)
        .waitFor({ timeout: 45000 });
    };
    const newConversation = async () => {
      const response = page.waitForResponse(
        (r) =>
          r.request().method() === "POST" &&
          new URL(r.url()).pathname === "/api/v1/conversations",
      );
      await click("新建会话");
      const created = await response;
      assert.equal(created.status(), 200);
      const id = (await created.json()).conversationId;
      await page.locator(`.assistant-console[data-conversation-id="${id}"]`).waitFor();
      await page.getByText("直接告诉 AI 你的任务", { exact: true }).waitFor();
      return id;
    };
    const checkWidth = async () => {
      const width = await page.evaluate(() => window.innerWidth);
      assert.equal(
        await page.evaluate(() => document.documentElement.scrollWidth),
        width,
      );
    };
    try {
      await page.goto(origin);
      await page.getByLabel("密码", { exact: true }).fill("incorrect");
      await click("登录工作台");
      await page
        .getByRole("alert")
        .filter({ hasText: /账号或密码有误/ })
        .waitFor();
      await page.getByRole("button", { name: /业务员/ }).click();
      assert.equal(
        await page.getByLabel("账号", { exact: true }).inputValue(),
        "sales",
      );
      await signIn("业务员");
      await page.getByRole("heading", { name: "员工 AI 助手" }).waitFor();
      await page.locator(".conversation-link.active").waitFor();
      assert.equal(
        await page
          .getByRole("navigation")
          .getByRole("button", { name: "能力管理", exact: true })
          .count(),
        0,
      );

      await send("你能做什么？");
      assert.match(
        await page.locator(".assistant-message.assistant").last().innerText(),
        /我可以根据您的权限/,
      );
      await newConversation();
      await send("查询中兴公司上月的订单、出货和毛利");
      await page.getByText("650.00 CNY", { exact: true }).waitFor({
        timeout: 45000,
      });
      assert.deepEqual(
        await page.locator(".assistant-metrics strong").allTextContents(),
        ["2笔", "1笔", "650.00 CNY"],
      );
      assert.equal((await page.locator("body").innerText()).includes("财务隔离文档"), false);
      await click("查看任务证据");
      await click("查看证据");
      await page.getByRole("link", { name: "导出证据" }).waitFor();
      await click("关闭");
      await click("上下文与证据");
      await page.getByRole("dialog").getByRole("heading", { name: "知识引用", exact: true }).waitFor();
      await click("关闭弹窗");
      fs.mkdirSync("docs/screenshots", { recursive: true });
      await page.screenshot({
        path: "docs/screenshots/native-ai-assistant.png",
        fullPage: true,
      });

      await newConversation();
      await send("把 C-102 的备注改为每周三对账");
      await page
        .locator(".assistant-message.assistant")
        .last()
        .filter({ hasText: "AI 没有直接修改数据" })
        .waitFor();
      await click("查看预检差异");
      await page.locator(".detail").filter({ hasText: "业务变更" }).waitFor();
      await click("查看证据");
      await page.getByRole("link", { name: "导出证据" }).waitFor();
      await click("关闭");

      await newConversation();
      await click("删除当前会话");
      const deleted = page.waitForResponse(
        (r) => new URL(r.url()).pathname.endsWith("/delete"),
      );
      const replacement = page.waitForResponse(
        (r) =>
          r.request().method() === "POST" &&
          new URL(r.url()).pathname === "/api/v1/conversations",
      );
      await click("确认删除会话");
      assert.equal((await deleted).status(), 200);
      assert.equal((await replacement).status(), 200);
      await page.getByText("直接告诉 AI 你的任务", { exact: true }).waitFor();

      for (const width of [390, 320]) {
        await page.setViewportSize({ width, height: 850 });
        await checkWidth();
      }
      await page.setViewportSize({ width: 390, height: 850 });
      await page.screenshot({
        path: "docs/screenshots/native-ai-assistant-mobile.png",
        fullPage: true,
      });
      await page.setViewportSize({ width: 1440, height: 1000 });
      await click("退出登录");
      await signIn("管理员");
      await page.reload();
      await click("我的业务");
      await click("预览查询条件");
      await click("确认查询");
      await page.getByText("650.00 CNY", { exact: true }).waitFor();
      assert.deepEqual(
        await page.locator(".detail section strong").allTextContents(),
        ["2 笔", "1 笔", "650.00 CNY"],
      );
      await click("查看证据");
      await page.getByRole("link", { name: "导出证据" }).waitFor();
      await click("关闭");
      await page.getByLabel("搜索任务").fill("no-match-for-moonbridge-ui-test");
      await click("清除筛选");
      for (const width of [1440, 1024, 768, 390, 320]) {
        await page.setViewportSize({ width, height: 850 });
        const navigate = async (name) => {
          if (width <= 1000) await click("展开导航");
          await page
            .getByRole("navigation")
            .getByRole("button", { name })
            .click();
          await page.locator("fieldset.stack:enabled").waitFor();
          await checkWidth();
        };
        await checkWidth();
        await navigate("审批与处理");
        await navigate("能力管理");
        await page.getByRole("button", { name: "查看定义" }).first().click();
        assert.ok(await page.getByLabel("JSON 定义").inputValue());
        await navigate("访问治理");
        await click("客户月度经营核对");
        await click("检查权限交集");
        await page.getByText("允许访问", { exact: true }).waitFor();
        await navigate("运行监控");
        await page.locator(".controls button").click();
        await page.getByRole("dialog").waitFor();
        await page.keyboard.press("Escape");
        await page.getByRole("dialog").waitFor({ state: "hidden" });
        await navigate("我的业务");
      }
      await click("展开导航");
      await click("退出登录");
      await page.getByLabel("密码", { exact: true }).waitFor();
      assert.deepEqual(errors, []);
      console.log(
        "Native AI conversation, employee permissions, 2 / 1 / 650.00 CNY, preview-only writes, session deletion, legacy workflow and responsive layout passed",
      );
    } catch (error) {
      console.error((await page.locator("body").innerText()).slice(0, 2500));
      throw error;
    }
  } finally {
    await browser.close();
  }
}

export async function modelSmoke(origin) {
  const modelRequests = [];
  const secret = "native-model-smoke-key-123456";
  const modelName = "moonbridge-native-test";
  const mock = createServer(async (req, res) => {
    try {
      let body = "";
      for await (const chunk of req) body += chunk;
      if (req.method === "GET" && req.url === "/v1/models") {
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ data: Array.from({ length: 11 }, (_, index) => ({ id: index === 0 ? modelName : `model-${index + 1}` })) }));
        return;
      }
      const payload = JSON.parse(body);
      const content = payload.messages.at(-1).content;
      if (content === "只回复 OK") {
        modelRequests.push({ test: true, payload, authorization: req.headers.authorization });
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ choices: [{ message: { role: "assistant", content: "OK" } }] }));
        return;
      }
      const input = JSON.parse(content);
      modelRequests.push({ input, payload, authorization: req.headers.authorization });
      let plan;
      if (input.question.includes("客户备注规则")) {
        plan = { action: "answer", capability: "", target: "", month: "", metrics: [], note: "模型回答：客户备注修改只能先生成预检，之后必须由独立审批人复核。", unsupported: false };
      } else if (input.question.includes("那毛利")) {
        plan = { action: "query", capability: "sales.customer_month", target: "C-102", month: "2026-11", metrics: ["posted_gross_profit"], note: "", unsupported: false };
      } else if (input.question.includes("中兴公司")) {
        plan = { action: "query", capability: "sales.customer_month", target: "C-102", month: "2026-11", metrics: ["order_count", "shipment_count", "posted_gross_profit"], note: "", unsupported: false };
      } else {
        plan = { action: "unsupported", capability: "", target: "", month: "", metrics: [], note: "", unsupported: true };
      }
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ choices: [{ message: { role: "assistant", content: JSON.stringify(plan) } }] }));
    } catch (error) {
      res.writeHead(400, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ error: error.message }));
    }
  });
  await new Promise((resolve) => mock.listen(0, "127.0.0.1", resolve));
  const address = mock.address();
  const baseUrl = `http://127.0.0.1:${address.port}/v1`;
  const login = (username, password) => fetch(origin + "/api/v1/local-login", {
    method: "POST",
    headers: { "Content-Type": "application/json", Origin: origin },
    body: JSON.stringify({ username, password }),
  });
  const api = (path, token, body) => fetch(origin + "/api/v1/" + path, {
    method: body ? "POST" : "GET",
    headers: {
      "Content-Type": "application/json",
      Origin: origin,
      Authorization: "Bearer " + token,
      ...(body ? { "Idempotency-Key": randomUUID() } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const adminToken = (await (await login("admin", "Demo@12345")).json()).token;
  const salesToken = (await (await login("sales", "Demo@12345")).json()).token;
  const cleanup = async () => {
    const current = await (await api("model-config", adminToken)).json();
    for (const provider of (current.providers || []).filter(item => !item.isDefault)) {
      const removed = await api("model-config/delete", adminToken, { id: provider.id });
      assert.equal(removed.status, 200);
    }
    const remaining = current.providers?.find(item => item.isDefault) || current.providers?.[0];
    const response = await api("model-config", adminToken, {
      id: remaining?.id || "",
      name: "本地默认模型",
      enabled: false,
      isDefault: true,
      providerType: "ollama",
      baseUrl: "http://127.0.0.1:11434/v1",
      defaultModel: "deepseek-r1:14b",
      allowedModels: [],
      apiKey: "",
      clearApiKey: true,
    });
    assert.equal(response.status, 200);
  };;
  const chrome = process.env.CHROME_PATH || "C:/Program Files/Google/Chrome/Application/chrome.exe";
  const browser = await chromium.launch({ executablePath: fs.existsSync(chrome) ? chrome : undefined, headless: true });
  try {
    assert.equal((await api("model-config", salesToken)).status, 403);
    const page = await browser.newPage({ viewport: { width: 1440, height: 1000 } });
    page.setDefaultTimeout(15000);
    const errors = [];
    page.on("pageerror", (error) => errors.push(error.message));
    const click = (name) => page.getByRole("button", { name, exact: true }).click();
    const signIn = async (role) => {
      await page.getByRole("button", { name: new RegExp(role) }).click();
      await page.getByLabel("密码", { exact: true }).fill("Demo@12345");
      await click("登录工作台");
      await page.getByText("Native · 本地演示").waitFor();
      await page.locator("fieldset.stack:enabled").waitFor();
    };
    const send = async (text) => {
      await page.locator("fieldset.stack:enabled").waitFor();
      const count = await page.locator(".assistant-message.assistant").count();
      const response = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/assistant/chat");
      const currentId = await page.locator(".assistant-console").getAttribute("data-conversation-id");
      await page.getByLabel("向 AI 提问或下发任务").fill(text);
      const planning = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/assistant/plan");
      await click("发送");
      const planningBody = await (await planning).json();
      const chatResponse = await response;
      assert.equal(chatResponse.status(), 200);
      assert.equal((await chatResponse.json()).conversationId, currentId);
      await page.locator(".assistant-message.assistant").nth(count).waitFor({ timeout: 45000 });
      return planningBody;
    };
    try {
      await page.goto(origin);
      await signIn("管理员");
      await click("模型配置");
      await page.waitForFunction(() => document.querySelector(".model-provider-card") || document.body.innerText.includes("尚未登记模型供应商"));
      const firstInstall = await page.locator(".model-provider-card").count() === 0;
      if (firstInstall) await click("新增供应商");
      else await page.locator(".model-provider-card").first().getByRole("button", { name: "编辑", exact: true }).click();
      await page.getByLabel("供应商名称").waitFor();
      if (firstInstall) await page.getByLabel("供应商名称").fill("本地默认模型");
      await page.getByLabel("模型接入方式").selectOption("openai-compatible");
      await page.getByLabel("默认模型名称").fill(modelName);
      await page.getByLabel("模型服务地址").fill(baseUrl);
      await page.getByLabel("模型 API Key").fill(secret);
      await page.getByLabel("启用默认模型", { exact: true }).check();
      const saved = page.waitForResponse((r) => r.request().method() === "POST" && new URL(r.url()).pathname === "/api/v1/model-config");
      await click(firstInstall ? "创建供应商" : "保存修改");
      assert.equal((await saved).status(), 200);
      await page.getByText(/模型供应商已保存/).waitFor();
      assert.equal((await page.locator("body").innerText()).includes(secret), false);
      const publicConfig = await (await api("model-config", adminToken)).json();
      assert.equal(publicConfig.defaultModel, modelName);
      assert.equal(publicConfig.baseUrl, baseUrl);
      assert.equal(publicConfig.enabled, true);
      assert.equal(publicConfig.apiKeyConfigured, true);
      assert.equal(JSON.stringify(publicConfig).includes(secret), false);
      await page.screenshot({ path: "docs/screenshots/native-model-config.png", fullPage: true });
      await page.setViewportSize({ width: 390, height: 850 });
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
      await page.setViewportSize({ width: 1440, height: 1000 });
      await click("退出登录");
      await signIn("业务员");
      await page.getByText(`${modelName} · 模型已启用`, { exact: true }).waitFor();

      await send("你的后台使用的大模型是什么");
      assert.match(await page.locator(".assistant-message.assistant").last().innerText(), new RegExp(modelName));
      assert.equal(modelRequests.length, 0);
      const created = page.waitForResponse((r) => r.request().method() === "POST" && new URL(r.url()).pathname === "/api/v1/conversations");
      await click("新建会话");
      const createdResponse = await created;
      assert.equal(createdResponse.status(), 200);
      const createdId = (await createdResponse.json()).conversationId;
      await page.locator(`.assistant-console[data-conversation-id="${createdId}"]`).waitFor();
      const before = await (await api("conversations", salesToken)).json();
      const activeTitle = await page.locator(".conversation-link.active strong").innerText();

      const customerPlan = await send("公司的客户备注规则是什么？");
      assert.ok(customerPlan, "model planning returned null after provider was enabled");
      await page.getByText(/模型回答：客户备注修改只能先生成预检/).waitFor();
      assert.equal(await page.locator(".assistant-message.assistant").last().locator(".assistant-planner").innerText(), "默认模型规划");
      await send("查询中兴公司上月的订单、出货和毛利");
      await page.locator(".assistant-message.assistant").last().getByText("650.00 CNY", { exact: true }).waitFor({ timeout: 45000 });
      await send("那毛利呢？");
      await page.locator(".assistant-message.assistant").last().getByText("650.00 CNY", { exact: true }).waitFor({ timeout: 45000 });
      const after = await (await api("conversations", salesToken)).json();
      assert.equal(after.length, before.length);
      assert.equal(modelRequests.length, 3);
      assert.equal(modelRequests[0].authorization, `Bearer ${secret}`);
      assert.equal(modelRequests[0].input.knowledge.some(item => item.document_id && Number.isInteger(item.seq) && item.content.includes("备注")), true);
      assert.ok(modelRequests.at(-1).input.history.length >= 4);
      assert.equal(modelRequests.at(-1).payload.model, modelName);
      await page.screenshot({ path: "docs/screenshots/native-ai-continuous.png", fullPage: true });

      await page.reload();
      await page.getByText(/模型回答：客户备注修改只能先生成预检/).waitFor();
      assert.equal(await page.locator(".conversation-link.active strong").innerText(), activeTitle === "员工 AI 助手" ? "公司的客户备注规则是什么？" : activeTitle);
      const reloaded = await (await api("conversations", salesToken)).json();
      assert.equal(reloaded.length, before.length);

      const firstProviderId = publicConfig.id;
      await click("退出登录");
      await signIn("管理员");
      await click("模型配置");
      await click("新增供应商");
      await page.getByLabel("供应商名称").fill("备用模型供应商");
      await page.getByLabel("模型接入方式").selectOption("openai-compatible");
      await page.getByLabel("默认模型名称").fill(modelName);
      await page.getByLabel("模型服务地址").fill(baseUrl);
      await page.getByLabel("模型 API Key").fill(secret);
      await click("获取模型列表");
      await page.getByText(/已获取 11 个模型，可在下方选择或手动输入/).waitFor();
      await click("展开模型列表");
      assert.equal(await page.locator(".model-combobox-menu button").count(), 11);
      await click("展开模型列表");
      await page.screenshot({ path: "docs/screenshots/native-model-provider-editor.png", fullPage: true });
      await page.setViewportSize({ width: 390, height: 850 });
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
      await page.setViewportSize({ width: 1440, height: 1000 });
      const secondSaved = page.waitForResponse((r) => r.request().method() === "POST" && new URL(r.url()).pathname === "/api/v1/model-config");
      await click("创建供应商");
      const secondResponse = await secondSaved;
      assert.equal(secondResponse.status(), 200);
      const secondId = (await secondResponse.json()).savedProviderId;
      const secondItem = page.locator(`.model-provider-card[data-provider-id="${secondId}"]`);
      await secondItem.waitFor();
      assert.equal((await (await api("model-config", adminToken)).json()).providers.length, 2);

      const tested = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/model-config/test");
      await secondItem.getByRole("button", { name: "测试连接" }).click();
      const testResponse = await tested;
      assert.equal(testResponse.status(), 200);
      assert.equal((await testResponse.json()).healthy, true);
      await secondItem.getByText("连接正常", { exact: true }).waitFor();
      await page.locator("fieldset.stack:enabled").waitFor();
      await page.waitForTimeout(250);
      await page.screenshot({ path: "docs/screenshots/native-model-provider-test.png", fullPage: true });
      await click("关闭弹窗");
      await secondItem.getByRole("button", { name: "编辑", exact: true }).click();
      await page.getByLabel("设为默认供应商", { exact: true }).check();
      const defaulted = page.waitForResponse((r) => r.request().method() === "POST" && new URL(r.url()).pathname === "/api/v1/model-config");
      await click("保存修改");
      assert.equal((await defaulted).status(), 200);
      const current = await (await api("model-config", adminToken)).json();
      assert.equal(current.id, secondId);
      await secondItem.getByText("连接正常", { exact: true }).waitFor();
      assert.equal((await api("model-config/delete", adminToken, { id: secondId })).status, 409);
      await page.screenshot({ path: "docs/screenshots/native-model-providers.png", fullPage: true });

      const firstItem = page.locator(`.model-provider-card[data-provider-id="${firstProviderId}"]`);
      await firstItem.getByRole("button", { name: "编辑", exact: true }).click();
      await click("删除供应商");
      const deleted = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/model-config/delete");
      await click("确认删除模型供应商");
      assert.equal((await deleted).status(), 200);
      assert.equal((await (await api("model-config", adminToken)).json()).providers.length, 1);
      await secondItem.getByRole("button", { name: "编辑", exact: true }).click();
      assert.equal(await page.getByRole("button", { name: "删除供应商", exact: true }).count(), 0);
      await click("取消");
      const directDefault = await api("model-config", adminToken, { id: "", name: "直接默认供应商", enabled: true, isDefault: true, providerType: "openai-compatible", baseUrl, defaultModel: modelName, allowedModels: [], availableModels: [modelName], apiKey: secret, clearApiKey: false });
      assert.equal(directDefault.status, 200);
      const directDefaultId = (await directDefault.json()).savedProviderId;
      assert.equal((await api("model-config/default", adminToken, { id: secondId })).status, 200);
      assert.equal((await api("model-config/delete", adminToken, { id: directDefaultId })).status, 200);
      assert.deepEqual(errors, []);
      console.log("Admin multi-provider CRUD, connection test, default switch, encrypted credential, real model planning and continuous conversation passed");
    } catch (error) {
      console.error((await page.locator("body").innerText()).slice(0, 3000));
      throw error;
    }
  } finally {
    await browser.close();
    await cleanup();
    await new Promise((resolve) => mock.close(resolve));
  }
}
