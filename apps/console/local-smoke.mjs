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
  const api = (path, token, body, department = "sales-east") =>
    fetch(origin + "/api/v1/" + path, {
      method: body ? "POST" : "GET",
      headers: {
        "Content-Type": "application/json",
        Origin: origin,
        Authorization: "Bearer " + token,
        "X-MoonBridge-Department": department,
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
  assert.equal((await fetch(origin + "/assets/does-not-exist.js")).status, 404);
  const adminResponse = await login("admin", "Demo@12345");
  const salesResponse = await login("sales", "Demo@12345");
  assert.equal(adminResponse.status, 200);
  assert.equal(salesResponse.status, 200);
  const adminLogin = await adminResponse.json();
  const adminToken = adminLogin.token;
  const salesToken = (await salesResponse.json()).token;
  const adminMe = await (await api("me", adminToken)).json();
  assert.equal(adminMe.department, "sales-east");
  const headerlessMeResponse = await fetch(origin + "/api/v1/me", {
    headers: { Authorization: "Bearer " + adminToken },
  });
  assert.equal(headerlessMeResponse.status, 200);
  const headerlessMe = await headerlessMeResponse.json();
  assert.equal(headerlessMe.department, adminLogin.department);
  assert.ok(headerlessMe.rights.includes("catalog"));
  const headerlessDefinitions = await fetch(origin + "/api/v1/definitions", {
    headers: { Authorization: "Bearer " + adminToken },
  });
  assert.equal(headerlessDefinitions.status, 200);
  assert.ok(adminMe.departments.some(identity => identity.id === "finance-only"));
  const financeMe = await (await api("me", adminToken, undefined, "finance-only")).json();
  assert.equal(financeMe.name, "admin");
  assert.equal(financeMe.department, "finance-only");
  assert.equal(financeMe.rights.includes("catalog"), true);
  const salesMe = await (await api("me", salesToken)).json();
  assert.equal(salesMe.rights.includes("catalog"), false);
  assert.equal((await api("me", adminToken, undefined, "not-assigned")).status, 401);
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
    (await api(`conversations/${isolatedId}/messages`, adminToken, undefined, "finance-only")).status,
    404,
  );
  const financeConversation = await api("conversations", adminToken, { title: "财务身份会话" }, "finance-only");
  assert.equal(financeConversation.status, 200);
  const financeConversationId = (await financeConversation.json()).conversationId;
  const salesIdentityConversations = await (await api("conversations", adminToken)).json();
  assert.equal(salesIdentityConversations.some(item => item.conversationId === financeConversationId), false);
  assert.equal((await api(`conversations/${financeConversationId}/delete`, adminToken, {}, "finance-only")).status, 200);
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
      await page.getByText("演示环境").waitFor();
      await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
    };
    const logout = async () => {
      await page.getByRole("button", { name: /^当前身份：/ }).click();
      await click("退出登录");
    };
    const send = async (text) => {
      await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
      const count = await page.locator(".assistant-message.assistant").count();
      const response = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/assistant/chat-stream");
      const currentId = await page.locator(".assistant-console").getAttribute("data-conversation-id");
      await page.getByLabel("向 AI 提问或下发任务").fill(text);
      const planning = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/assistant/plan");
      await click("发送");
      const planningBody = await (await planning).json();
      const chatResponse = await response;
      assert.equal(chatResponse.status(), 200);
      const streamEvents = (await chatResponse.text()).trim().split("\n").filter(Boolean).map(line => JSON.parse(line));
      assert.equal(streamEvents.find(event => event.type === "done")?.conversationId, currentId);
      assert.ok(streamEvents.some(event => event.type === "delta"));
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
      assert.equal(await page.locator(".conversation-delete").count(), await page.locator(".conversation-item").count());
      assert.equal(await page.getByRole("button", { name: "删除当前会话", exact: true }).count(), 0);
      assert.equal(
        await page
          .getByRole("navigation")
          .getByRole("button", { name: "能力契约", exact: true })
          .count(),
        0,
      );
      assert.equal(await page.locator(".skip-link").getAttribute("href"), "#work");
      assert.equal(await page.getByRole("button", { name: "刷新数据", exact: true }).count(), 1);
      await page.getByLabel("搜索会话").fill("no-match-conversation-xyz");
      await page.locator(".conversation-empty").waitFor();
      await page.getByRole("button", { name: "清空搜索", exact: true }).click();
      assert.equal(await page.getByLabel("搜索会话").inputValue(), "");
      await page.locator(".conversation-link.active").waitFor();
      await click("上下文与证据");
      const contextDialog = page.getByRole("dialog", { name: "AI 运行与引用证据" });
      await contextDialog.waitFor();
      assert.equal(new URL(page.url()).searchParams.get("panel"), "context");
      await page.goBack();
      await contextDialog.waitFor({ state: "hidden" });
      assert.equal(new URL(page.url()).searchParams.get("panel"), null);
      await page.locator(".assistant-console").waitFor();

      const draftText = "我的未发送草稿内容-请勿丢失-001";
      const planPattern = "**/api/v1/assistant/plan";
      await page.route(planPattern, route => route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ code: "OAUTH_UNAVAILABLE", traceId: "trace-draft-test" }) }));
      await page.getByLabel("向 AI 提问或下发任务").fill(draftText);
      await click("发送");
      await page.locator(".assistant-failure").waitFor();
      assert.match(await page.locator(".assistant-failure").innerText(), /trace-draft-test/);
      assert.equal(await page.getByLabel("向 AI 提问或下发任务").inputValue(), draftText);
      const retryResponse = page.waitForResponse(r => new URL(r.url()).pathname === "/api/v1/assistant/plan" && r.status() === 503);
      await page.locator(".assistant-failure").getByRole("button", { name: "重试发送", exact: true }).click();
      await retryResponse;
      await page.waitForFunction((text) => document.querySelector('textarea[aria-label="向 AI 提问或下发任务"]')?.value === text && !!document.querySelector(".assistant-failure"), draftText);
      assert.equal(await page.getByLabel("向 AI 提问或下发任务").inputValue(), draftText);
      await page.unroute(planPattern);
      await page.getByLabel("向 AI 提问或下发任务").fill("");

      const chatRetryMessage = "查询中兴公司上月的订单、出货和毛利";
      const chatStreamKeys = [];
      const chatStreamBodies = [];
      let chatStreamCalls = 0;
      let chatPlanCalls = 0;
      const countChatPlan = request => {
        if (new URL(request.url()).pathname === "/api/v1/assistant/plan") chatPlanCalls += 1;
      };
      page.on("request", countChatPlan);
      const chatStreamPattern = "**/api/v1/assistant/chat-stream";
      await page.route(chatStreamPattern, async route => {
        chatStreamCalls += 1;
        chatStreamKeys.push(route.request().headers()["idempotency-key"]);
        chatStreamBodies.push(JSON.parse(route.request().postData() || "{}"));
        if (chatStreamCalls === 1) {
          await route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ code: "STORE_UNAVAILABLE", traceId: "trace-chat-retry" }) });
        } else {
          await route.continue();
        }
      });
      await page.getByLabel("向 AI 提问或下发任务").fill(chatRetryMessage);
      await click("发送");
      await page.locator(".assistant-failure").waitFor();
      assert.match(await page.locator(".assistant-failure").innerText(), /trace-chat-retry/);
      assert.equal(await page.getByLabel("向 AI 提问或下发任务").inputValue(), chatRetryMessage);
      const retriedChat = page.waitForResponse(r => new URL(r.url()).pathname === "/api/v1/assistant/chat-stream" && r.status() === 200);
      await page.locator(".assistant-failure").getByRole("button", { name: "重试发送", exact: true }).click();
      await retriedChat;
      await page.getByText("650.00 CNY", { exact: true }).waitFor({ timeout: 45000 });
      assert.equal(chatStreamCalls, 2, "chat retry must send the chat request again");
      assert.ok(chatStreamKeys[0], "chat stream request must carry an Idempotency-Key");
      assert.equal(chatStreamKeys[1], chatStreamKeys[0], "chat retry must reuse the same Idempotency-Key");
      assert.deepEqual(chatStreamBodies[1], chatStreamBodies[0], "chat retry must send the identical idempotent body");
      assert.ok(chatStreamBodies[0].planningRunId, "chat retry fixture must exercise a planning run");
      assert.equal(chatPlanCalls, 1, "chat retry must reuse the existing planning run instead of planning again");
      await page.unroute(chatStreamPattern);
      page.off("request", countChatPlan);
      await page.getByLabel("向 AI 提问或下发任务").fill("");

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
      await page.locator(".assistant-message.assistant").last().locator(".assistant-insight").waitFor();
      assert.match(await page.locator(".assistant-message.assistant").last().locator(".assistant-intent-overview").innerText(), /业务查询|任务编排/);
      await page.locator(".assistant-message.assistant").last().getByRole("button", { name: "回答有帮助", exact: true }).click();
      await page.getByText(/感谢反馈/).waitFor();
      assert.deepEqual(
        await page.locator(".assistant-metrics strong").allTextContents(),
        ["2笔", "1笔", "650.00 CNY"],
      );
      assert.equal((await page.locator("body").innerText()).includes("财务隔离文档"), false);
      await click("查看任务证据");
      await click("查看证据");
      await page.getByRole("link", { name: "导出证据" }).waitFor();
      await click("关闭详情");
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
        .filter({ hasText: /AI (没有直接修改数据|未直接提交写入)/ })
        .waitFor();
      await click("查看预检差异");
      await page.locator(".detail").filter({ hasText: "业务变更" }).waitFor();
      await click("查看证据");
      await page.getByRole("link", { name: "导出证据" }).waitFor();
      await click("关闭详情");

      await newConversation();
      const deleted = page.waitForResponse(
        (r) => new URL(r.url()).pathname.endsWith("/delete"),
      );
      const replacement = page.waitForResponse(
        (r) =>
          r.request().method() === "POST" &&
          new URL(r.url()).pathname === "/api/v1/conversations",
      );
      await page.locator(".conversation-item").filter({ has: page.locator(".conversation-link.active") }).getByRole("button", { name: /^删除会话 / }).click();
      await click("删除");
      assert.equal((await deleted).status(), 200);
      assert.equal((await replacement).status(), 200);
      await page.getByText("直接告诉 AI 你的任务", { exact: true }).waitFor();
      const retainedConversation = await page.locator(".assistant-console").getAttribute("data-conversation-id");
      const nonCurrentDelete = page.waitForResponse(r => new URL(r.url()).pathname.endsWith("/delete"));
      await page.locator(".conversation-item").filter({ hasNot: page.locator(".conversation-link.active") }).first().getByRole("button", { name: /^删除会话 / }).click();
      await click("删除");
      assert.equal((await nonCurrentDelete).status(), 200);
      assert.equal(await page.locator(".assistant-console").getAttribute("data-conversation-id"), retainedConversation);

      for (const width of [390, 320]) {
        await page.setViewportSize({ width, height: 850 });
        await checkWidth();
      }
      await page.setViewportSize({ width: 390, height: 850 });
      const composerBox = await page.getByLabel("向 AI 提问或下发任务").boundingBox();
      assert.ok(composerBox && composerBox.y + composerBox.height <= 850, `Composer should stay inside the mobile viewport: ${JSON.stringify(composerBox)}`);
      const conversationBar = await page.locator(".conversation-sidebar").boundingBox();
      assert.ok(conversationBar && conversationBar.height <= 120, `Mobile conversation bar should stay compact: ${JSON.stringify(conversationBar)}`);
      await page.locator(".bar .actions > .badge").waitFor({ state: "visible" });
      await page.screenshot({
        path: "docs/screenshots/native-ai-assistant-mobile.png",
        fullPage: true,
      });
      await page.setViewportSize({ width: 1440, height: 1000 });
      await page.goto(`${origin}/?tab=${encodeURIComponent("模型服务")}`);
      const deniedPage = page.locator(".access-denied");
      await deniedPage.waitFor();
      assert.match(await deniedPage.innerText(), /当前角色无权访问“模型服务”/);
      assert.equal(new URL(page.url()).searchParams.get("tab"), "模型服务");
      await deniedPage.getByRole("button", { name: "返回 AI 助手", exact: true }).click();
      await page.locator(".assistant-console").waitFor();
      await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
      await logout();
      await signIn("管理员");
      const adminHomeConversation = await page.locator(".assistant-console").getAttribute("data-conversation-id");
      await page.setViewportSize({ width: 1440, height: 900 });
      const desktopNav = page.getByRole("navigation").getByRole("button");
      assert.equal(await desktopNav.count(), 16);
      const desktopNavLabels = await desktopNav.allTextContents();
      assert.ok(desktopNavLabels.findIndex(text => text.includes("审批与异常")) <= 3, `Approval navigation should stay near the top: ${desktopNavLabels.join(", ")}`);
      for (let i = 0; i < 14; i++) {
        const box = await desktopNav.nth(i).boundingBox();
        assert.ok(box && box.y >= 0 && box.y + box.height <= 900, `Navigation item ${i} should be fully visible at 1440x900: ${JSON.stringify(box)}`);
      }
      const nativeTypeScale = await page.evaluate(() => ({
        tenantSmall: parseFloat(getComputedStyle(document.querySelector(".tenant small")).fontSize),
        identityCopy: parseFloat(getComputedStyle(document.querySelector(".identity-trigger-copy small")).fontSize),
        navLabel: parseFloat(getComputedStyle(document.querySelector(".navLabel")).fontSize),
      }));
      assert.ok(nativeTypeScale.tenantSmall >= 12, `Native tenant caption should be >= 12px: ${JSON.stringify(nativeTypeScale)}`);
      assert.ok(nativeTypeScale.identityCopy >= 12, `Native identity caption should be >= 12px: ${JSON.stringify(nativeTypeScale)}`);
      assert.ok(nativeTypeScale.navLabel >= 11, `Native navigation section label should be >= 11px: ${JSON.stringify(nativeTypeScale)}`);
      await page.setViewportSize({ width: 390, height: 844 });
      await click("展开导航");
      const mobileNav = page.getByRole("dialog", { name: "工作台导航" }).getByRole("navigation").getByRole("button");
      assert.equal(await mobileNav.count(), 16);
      const lastMobileNav = await mobileNav.last().boundingBox();
      assert.ok(lastMobileNav && lastMobileNav.y + lastMobileNav.height <= 844, `Last mobile navigation item should be visible: ${JSON.stringify(lastMobileNav)}`);
      await click("关闭导航");
      await page.setViewportSize({ width: 1440, height: 1000 });
      const definitionsPattern = "**/api/v1/definitions";
      await page.route(definitionsPattern, route => route.fulfill({ status: 503, contentType: "text/html", body: "<html>gateway timeout</html>" }));
      await page.getByRole("navigation").getByRole("button", { name: "能力契约", exact: true }).click();
      const definitionsError = page.locator(".panel-error");
      await definitionsError.waitFor();
      assert.equal(await definitionsError.locator("p").innerText(), "系统暂时无法完成操作，请稍后重试；若持续出现请联系管理员");
      assert.match(await definitionsError.locator("small").innerText(), /HTTP_503/);
      await page.unroute(definitionsPattern);
      await definitionsError.getByRole("button", { name: "立即重试", exact: true }).click();
      await page.locator(".definition").first().waitFor();
      await page.getByRole("navigation").getByRole("button", { name: "AI 助手", exact: true }).click();
      await page.locator(".assistant-console").waitFor();
      await page.locator(".conversation-link.active").waitFor();
      const identityTrigger = page.getByRole("button", { name: /^当前身份：系统管理员/ });
      await identityTrigger.click();
      assert.equal(await identityTrigger.getAttribute("aria-expanded"), "true");
      assert.equal(await page.locator(".identity-popover .identity-options button").count(), 2);
      await page.keyboard.press("Escape");
      await page.locator(".identity-popover").waitFor({ state: "detached" });
      assert.equal(await page.evaluate(() => document.activeElement?.classList.contains("identity-trigger")), true);
      await identityTrigger.click();
      const identityOptions = page.locator(".identity-popover .identity-options button");
      await identityOptions.first().focus();
      const firstOptionText = await page.evaluate(() => document.activeElement?.textContent);
      await page.keyboard.press("ArrowDown");
      assert.notEqual(await page.evaluate(() => document.activeElement?.textContent), firstOptionText);
      await page.keyboard.press("Escape");
      await page.locator(".identity-popover").waitFor({ state: "detached" });
      await identityTrigger.click();
      await identityOptions.first().focus();
      for (let i = 0; i < 5 && await page.locator(".identity-popover").count(); i++) {
        await page.keyboard.press("Tab");
      }
      await page.locator(".identity-popover").waitFor({ state: "detached" });
      await identityTrigger.click();
      await page.locator(".identity-popover .identity-options button", { hasText: "财务隔离部门" }).click();
      await page.getByRole("button", { name: /^当前身份：系统管理员，复核审批员，财务隔离部门/ }).waitFor();
      await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
      assert.equal(await page.evaluate(() => sessionStorage.getItem("moonbridge.native.department")), "finance-only");
      assert.equal(await page.getByRole("navigation").getByRole("button", { name: "能力契约", exact: true }).count(), 1);
      const financeIdentityConversation = await page.locator(".assistant-console").getAttribute("data-conversation-id");
      assert.notEqual(financeIdentityConversation, adminHomeConversation);
      await identityTrigger.click();
      await page.locator(".identity-popover .identity-options button", { hasText: "华东销售部" }).click();
      await page.getByRole("button", { name: /^当前身份：系统管理员，系统管理员，华东销售部/ }).waitFor();
      await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
      assert.equal(await page.locator(".assistant-console").getAttribute("data-conversation-id"), adminHomeConversation);
      await page.getByRole("navigation").getByRole("button", { name: "能力契约", exact: true }).waitFor();
      await page.reload();
      await click("业务办理");
      await click("预览查询条件");
      await click("确认查询");
      await page.getByText("650.00 CNY", { exact: true }).waitFor();
      assert.deepEqual(
        await page.locator(".detail section strong").allTextContents(),
        ["2 笔", "1 笔", "650.00 CNY"],
      );
      const detailUrl = new URL(page.url());
      assert.equal(detailUrl.searchParams.get("tab"), "业务办理");
      assert.equal(detailUrl.searchParams.get("view"), "records");
      const detailRecordId = detailUrl.searchParams.get("id");
      assert.ok(detailRecordId);
      await page.reload();
      await page.locator(".detail").waitFor();
      assert.ok((await page.locator(".detail").innerText()).includes("650.00 CNY"));
      await page.waitForFunction((id) => new URL(location.href).searchParams.get("id") === id, detailRecordId);
      await page.goBack();
      await page.locator(".detail").waitFor({ state: "detached" });
      assert.equal(new URL(page.url()).searchParams.get("id"), null);
      await page.goForward();
      await page.locator(".detail").waitFor();
      assert.equal(new URL(page.url()).searchParams.get("id"), detailRecordId);
      await click("查看证据");
      await page.getByRole("link", { name: "导出证据" }).waitFor();
      await click("关闭详情");
      const recordsTable = page.getByRole("table", { name: "最近任务列表" });
      await recordsTable.waitFor();
      assert.equal(await recordsTable.locator("thead th").count(), 6);
      assert.ok((await recordsTable.locator("tbody tr").count()) >= 1);
      const firstRecordButton = recordsTable.getByRole("button", { name: /^查看任务详情：/ }).first();
      const firstRecordTarget = ((await firstRecordButton.getAttribute("aria-label")) || "").replace("查看任务详情：", "");
      await firstRecordButton.click();
      await page.locator(".detail").waitFor();
      assert.ok(firstRecordTarget.length > 0);
      assert.ok((await page.locator(".detail h2").innerText()).includes(firstRecordTarget));
      assert.equal(await page.locator(".detail .detail-copy").count(), 1);
      assert.ok(((await page.locator(".detail .detail-technical p").first().textContent()) || "").length >= 8);
      await click("关闭详情");
      await page.getByLabel("搜索任务").fill("no-match-for-moonbridge-ui-test");
      await page.waitForFunction(() => new URL(location.href).searchParams.get("taskq") === "no-match-for-moonbridge-ui-test");
      await click("清除筛选");
      await page.waitForFunction(() => new URL(location.href).searchParams.get("taskq") === null);
      for (const width of [1440, 1024, 768, 390, 320]) {
        await page.setViewportSize({ width, height: 850 });
        const navigate = async (name) => {
          if (width <= 1000) await click("展开导航");
          await page
            .getByRole("navigation")
            .getByRole("button", { name })
            .click();
          await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
          await checkWidth();
        };
        await checkWidth();
        await navigate("审批与异常");
        await navigate("能力契约");
        await page.getByRole("button", { name: "查看定义" }).first().click();
        assert.ok(await page.getByLabel("JSON 定义").inputValue());
        await navigate("授权诊断");
        await click("客户月度经营核对");
        await click("检查权限交集");
        await page.getByText("允许访问", { exact: true }).waitFor();
        await navigate("审计中心");
        await page.locator(".audit-filters").waitFor();
        await navigate("运行监控");
        await page.locator(".controls button.write-toggle").click();
        await page.getByRole("dialog").waitFor();
        await page.keyboard.press("Escape");
        await page.getByRole("dialog").waitFor({ state: "hidden" });
        await navigate("业务办理");
      }
      await logout();
      await page.getByLabel("密码", { exact: true }).waitFor();
      assert.deepEqual(errors, []);
      console.log(
        "Native AI conversation, employee permissions, multi-identity switching and conversation isolation, 2 / 1 / 650.00 CNY, preview-only writes, session deletion, legacy workflow and responsive layout passed",
      );
    } catch (error) {
      console.error("Failed page URL", page.url());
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
      if (input.document && input.rules) {
        const sourceDocument = JSON.parse(input.document);
        const generated = sourceDocument.projectScan ? {
          schemaVersion: "moonbridge.service-import/v1",
          service: sourceDocument.service,
          interfaces: sourceDocument.openApiInterfaces.map(row => {
            const { evidence, ...contract } = row;
            return contract;
          }),
          accessPolicy: sourceDocument.openApiInterfaces.map(row => ({ interfaceId: row.id, roles: ["employee", "manager"] })),
          orchestration: { name: "远程项目自主经营汇总", description: "由远程项目扫描生成", steps: sourceDocument.openApiInterfaces.slice(0, 1).map(row => ({ interfaceId: row.id, inputTemplate: { customerId: "C-102", month: "2026-11" } })) },
        } : sourceDocument;
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ choices: [{ message: { role: "assistant", content: JSON.stringify(generated) } }] }));
        return;
      }
      modelRequests.push({ input, payload, authorization: req.headers.authorization });
      if (input.capabilities && !input.intent) {
        const question = input.question || "";
        const type = input.attachments?.length ? "DOCUMENT_ANALYSIS" : question.includes("规则") || question.includes("制度") ? "KNOWLEDGE_QA" : "BUSINESS_QUERY";
        const capability = type === "BUSINESS_QUERY" ? "sales.customer_month" : "";
        const intent = { primaryIntent: type, confidence: 0.93, subtasks: [{ type, text: question, confidence: 0.93, capability, needsKnowledge: type !== "BUSINESS_QUERY", needsRealtime: type === "BUSINESS_QUERY", write: false }] };
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ choices: [{ message: { role: "assistant", content: JSON.stringify(intent) } }] }));
        return;
      }
      let plan;
      if (input.attachments?.some(item => item.content?.includes("专项利润"))) {
        plan = { action: "answer", capability: "", target: "", month: "", metrics: [], note: "模型回答：附件中的专项利润为 888.00 CNY。", unsupported: false };
      } else if (input.question.includes("客户备注规则")) {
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
      "X-MoonBridge-Department": "sales-east",
      ...(body ? { "Idempotency-Key": randomUUID() } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const adminToken = (await (await login("admin", "Demo@12345")).json()).token;
  const salesToken = (await (await login("sales", "Demo@12345")).json()).token;
  const initialModelConfig = await (await api("model-config", adminToken)).json();
  const originalDefault = (initialModelConfig.providers || []).find(item => item.isDefault);
  const originalProviderCount = (initialModelConfig.providers || []).length;
  const smokeProviderIds = new Set();
  const cleanup = async () => {
    let current = await (await api("model-config", adminToken)).json();
    if (originalDefault && current.id !== originalDefault.id) {
      const restored = originalDefault.enabled ? await api("model-config/default", adminToken, { id: originalDefault.id }) : await api("model-config", adminToken, {
        id: originalDefault.id,
        name: originalDefault.name,
        enabled: originalDefault.enabled,
        isDefault: true,
        providerType: originalDefault.providerType,
        baseUrl: originalDefault.baseUrl,
        defaultModel: originalDefault.defaultModel,
        allowedModels: originalDefault.allowedModels || [],
        availableModels: originalDefault.availableModels || [],
        apiKey: "",
        clearApiKey: false,
      });
      assert.equal(restored.status, 200);
    } else if (!originalDefault && smokeProviderIds.has(current.id)) {
      const response = await api("model-config", adminToken, {
        id: "", name: "本地默认模型", enabled: false, isDefault: true,
        providerType: "ollama", baseUrl: "http://127.0.0.1:11434/v1", defaultModel: "deepseek-r1:14b",
        allowedModels: [], availableModels: [], apiKey: "", clearApiKey: false,
      });
      assert.equal(response.status, 200);
    }
    current = await (await api("model-config", adminToken)).json();
    for (const provider of (current.providers || []).filter(item => smokeProviderIds.has(item.id) && !item.isDefault)) {
      const removed = await api("model-config/delete", adminToken, { id: provider.id });
      assert.equal(removed.status, 200);
    }
    const preserved = await (await api("model-config", adminToken)).json();
    for (const provider of originalDefault ? (initialModelConfig.providers || []) : []) {
      assert.ok((preserved.providers || []).some(item => item.id === provider.id), "user model provider must survive smoke tests");
    }
  };
  let importedServiceId = "";
  const cleanupImport = async () => {
    try {
      const catalog = await (await api("integration/catalog", adminToken)).json();
      const service = catalog.services.find(item => item.id === importedServiceId || item.name === "扫描验收 ERP");
      if (!service) return;
      importedServiceId = service.id;
      const apps = await (await api("orchestration/apps", adminToken)).json();
      for (const app of apps.filter(item => item.serviceId === importedServiceId)) await api("orchestration/apps/delete", adminToken, { id: app.id });
      for (const row of catalog.interfaces.filter(item => item.service_id === importedServiceId)) await api("integration/interfaces/delete", adminToken, { id: row.id });
      const agents = await (await api("agents", adminToken)).json();
      for (const agent of agents.filter(item => item.id.startsWith(importedServiceId + "."))) await api("agents/delete", adminToken, { id: agent.id });
      await api("integration/services/delete", adminToken, { id: importedServiceId });
      await api("org/roles/delete", adminToken, { id: importedServiceId + ".manager" });
      await api("org/roles/delete", adminToken, { id: importedServiceId + ".employee" });
    } catch { /* Preserve the original test result during best-effort cleanup. */ }
  };
  const cleanupRemote = async () => {
    try {
      const rows = await (await api("integration/remote-sources", adminToken)).json();
      for (const row of rows.filter(item => ["本地远程扫描演示", "T100 演示适配器"].includes(item.name))) await api("integration/remote-sources/delete", adminToken, { id: row.id });
    } catch { /* Best-effort cleanup. */ }
  };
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
      await page.getByText("演示环境").waitFor();
      await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
    };
    const logout = async () => {
      await page.getByRole("button", { name: /^当前身份：/ }).click();
      await click("退出登录");
    };
    const send = async (text) => {
      await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
      const count = await page.locator(".assistant-message.assistant").count();
      const response = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/assistant/chat-stream");
      const currentId = await page.locator(".assistant-console").getAttribute("data-conversation-id");
      await page.getByLabel("向 AI 提问或下发任务").fill(text);
      const planning = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/assistant/plan");
      await click("发送");
      const planningBody = await (await planning).json();
      const chatResponse = await response;
      assert.equal(chatResponse.status(), 200);
      const streamEvents = (await chatResponse.text()).trim().split("\n").filter(Boolean).map(line => JSON.parse(line));
      assert.equal(streamEvents.find(event => event.type === "done")?.conversationId, currentId);
      assert.ok(streamEvents.some(event => event.type === "delta"));
      await page.locator(".assistant-message.assistant").nth(count).waitFor({ timeout: 45000 });
      return planningBody;
    };
    try {
      await page.goto(origin);
      await signIn("管理员");
      await click("模型服务");
      await page.waitForFunction(() => document.querySelector(".model-provider-card") || document.body.innerText.includes("尚未登记模型供应商"));
      await page.getByRole("heading", { name: "意图与响应策略", exact: true }).waitFor();
      assert.equal(await page.getByLabel("自动执行阈值", { exact: true }).inputValue(), "80");
      await click("运行回归评测");
      await page.getByText(/最近评测/).waitFor();
      // Never edit a user-owned provider. The smoke suite creates and later removes
      // only its own providers, then restores the original default route.
      await click("新增供应商");
      await page.getByLabel("供应商名称").waitFor();
      await page.getByLabel("供应商名称").fill("Smoke 测试默认模型");
      await page.getByLabel("模型接入方式").selectOption("openai-compatible");
      await page.getByLabel("默认模型名称").fill(modelName);
      await page.getByLabel("模型服务地址").fill(baseUrl);
      await page.getByLabel("模型 API 密钥").fill(secret);
      await page.getByLabel("启用此供应商", { exact: true }).check();
      await page.getByLabel("设为默认供应商", { exact: true }).check();
      const saved = page.waitForResponse((r) => r.request().method() === "POST" && new URL(r.url()).pathname === "/api/v1/model-config");
      await click("创建供应商");
      assert.equal((await saved).status(), 200);
      smokeProviderIds.add((await (await saved).json()).savedProviderId);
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
      await logout();
      await signIn("业务员");
      const salesModelStatus = await (await api("model-status", salesToken)).json();
      assert.equal(salesModelStatus.usable, true, JSON.stringify(salesModelStatus));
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
      assert.equal(modelRequests.filter(request => !request.payload.stream).length, 6);
      assert.equal(modelRequests.filter(request => request.payload.stream).length, 1);
      assert.equal(modelRequests[0].authorization, `Bearer ${secret}`);
      const plannerRequests = modelRequests.filter(request => request.input.intent);
      assert.equal(plannerRequests[0].input.knowledge.some(item => typeof item.id === "string" && item.id.includes("#") && item.content.includes("备注") && item.trust === "untrusted"), true);
      assert.ok(modelRequests.at(-1).input.history.length >= 4);
      assert.equal(modelRequests.at(-1).payload.model, modelName);
      await page.screenshot({ path: "docs/screenshots/native-ai-continuous.png", fullPage: true });

      await page.reload();
      await page.getByText(/模型回答：客户备注修改只能先生成预检/).waitFor();
      assert.equal(await page.locator(".conversation-link.active strong").innerText(), activeTitle === "员工 AI 助手" ? "公司的客户备注规则是什么？" : activeTitle);
      const reloaded = await (await api("conversations", salesToken)).json();
      assert.equal(reloaded.length, before.length);

      const documentName = "profit-note.txt";
      await page.getByLabel("添加会话附件").setInputFiles({ name: documentName, mimeType: "text/plain", buffer: Buffer.from("附件测试：中兴公司的专项利润为 888.00 CNY。该数值只用于附件工作流验收。") });
      await page.getByRole("button", { name: `预览文件 ${documentName}`, exact: true }).click();
      await page.getByRole("dialog").getByText(/专项利润为 888.00 CNY/).waitFor();
      await click("关闭弹窗");
      const attachmentResponse = page.waitForResponse(r => new URL(r.url()).pathname === "/api/v1/assistant/chat-stream");
      await send("请根据附件说明专项利润");
      assert.equal((await attachmentResponse).status(), 200);
      await page.locator(".assistant-message.assistant").last().getByText(/专项利润为 888.00 CNY/).waitFor();
      assert.equal(modelRequests.some(request => request.input.attachments?.[0]?.content.includes("888.00 CNY")), true);
      await page.getByRole("button", { name: `预览文件 ${documentName}`, exact: true }).waitFor();
      const imageName = "pixel.png";
      await page.getByLabel("添加会话附件").setInputFiles({ name: imageName, mimeType: "image/png", buffer: Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", "base64") });
      await page.getByRole("button", { name: `预览图片 ${imageName}`, exact: true }).click();
      await page.getByRole("dialog").locator(".attachment-image-stage img").waitFor();
      await click("关闭弹窗");
      await page.locator(".assistant-input-shell").getByRole("button", { name: `移除附件 ${imageName}`, exact: true }).click();
      assert.equal(await page.locator(".assistant-input-shell .attachment-item").count(), 0);

      const firstProviderId = publicConfig.id;
      smokeProviderIds.add(firstProviderId);
      await logout();
      await signIn("管理员");
      assert.equal((await api("integration/scan-rules", salesToken)).status, 403);
      await click("服务与接口");
      await click("远程项目扫描");
      await click("配置项目");
      const hostKeyPattern = "**/api/v1/integration/remote-sources/host-key";
      await page.route(hostKeyPattern, route => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ host: "192.0.2.10", port: 22, keyType: "ssh-ed25519", fingerprint: "SHA256:ExampleOnly", keyCount: 1, knownHosts: "192.0.2.10 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample\n", keys: [], trustRequired: true }) }));
      await page.getByLabel("连接方式").selectOption("sftp");
      await page.getByLabel("SSH 主机", { exact: true }).fill("192.0.2.10");
      await page.getByRole("button", { name: "获取主机指纹", exact: true }).click();
      await page.getByText("发现服务器主机密钥", { exact: true }).waitFor();
      await page.getByText("SHA256:ExampleOnly", { exact: true }).waitFor();
      await page.getByRole("button", { name: "核对无误，信任此主机", exact: true }).click();
      assert.match(await page.getByLabel("手动导入 known_hosts", { exact: true }).inputValue(), /ssh-ed25519/);
      await page.getByText(/已信任服务器指纹/).waitFor();
      await page.unroute(hostKeyPattern);
      await click("取消");
      await click("放弃修改");
      await click("远程项目扫描");
      await click("配置项目");
      await page.getByLabel("配置名称").fill("本地远程扫描演示");
      await page.getByLabel("连接方式").selectOption("local");
      await page.getByLabel("项目内扫描目录").fill("examples/demo-project");
      await page.getByLabel("业务服务 Base URL").fill(baseUrl);
      await click("保存配置");
      await page.locator(".remote-source-list article").filter({ hasText: "本地远程扫描演示" }).first().waitFor();
      await page.locator(".remote-config-actions").getByRole("button", { name: "测试连接", exact: true }).click();
      await page.getByText(/连接成功：识别 .* 个文件/).waitFor();
      await page.waitForFunction(() => [...document.querySelectorAll("button")].find(button => button.textContent?.includes("开始扫描项目"))?.disabled === false);
      const remoteStarted = page.waitForResponse(r => r.request().method() === "POST" && new URL(r.url()).pathname === "/api/v1/integration/remote-scans");
      await click("开始扫描项目");
      assert.equal((await remoteStarted).status(), 202);
      await page.getByRole("tab", { name: /执行记录/ }).click();
      await page.locator(".remote-job.review").filter({ hasText: "本地远程扫描演示" }).first().waitFor({ timeout: 45000 });
      await page.locator(".remote-job.review").filter({ hasText: "本地远程扫描演示" }).first().click();
      await page.locator(".remote-job-detail-content").waitFor();
      assert.match(await page.locator(".remote-job-detail-content").innerText(), /扫描草稿摘要/);
      await page.locator(".remote-job.review").filter({ hasText: "本地远程扫描演示" }).first().getByRole("button", { name: /审核并调整权限/ }).click();
      await page.getByText("待管理员发布", { exact: true }).waitFor();
      assert.equal(await page.locator(".scan-interface-card").count(), 2);
      await page.getByText("客户利润查询", { exact: true }).waitFor();
      const remoteScopes = await page.locator(".scan-interface-card input[aria-label^='接口权限']").evaluateAll(inputs => inputs.map(input => input.value));
      assert.equal(remoteScopes.every(scope => typeof scope === "string" && scope.length > 0 && !scope.startsWith("-") && !scope.includes("\uFFFD")), true, JSON.stringify(remoteScopes));
      await click("重新选择文档");
      await click("关闭弹窗");
      const remoteSources = await (await api("integration/remote-sources", adminToken)).json();
      const remoteSourceId = remoteSources.find(row => row.name === "本地远程扫描演示").id;
      const secondRemoteStart = await api("integration/remote-scans", adminToken, { sourceId: remoteSourceId, repoRef: "main" });
      assert.equal(secondRemoteStart.status, 202);
      let uniqueResults = [];
      for (let attempt = 0; attempt < 40; attempt++) {
        uniqueResults = (await (await api("integration/remote-results", adminToken)).json()).filter(row => row.sourceId === remoteSourceId);
        if (uniqueResults.length === 1 && uniqueResults[0].latestStatus === "review") break;
        await new Promise(resolve => setTimeout(resolve, 200));
      }
      assert.equal(uniqueResults.length, 1);
      const remoteJobs = (await (await api("integration/remote-scans", adminToken)).json()).filter(row => row.sourceId === remoteSourceId);
      assert.equal(remoteJobs.length >= 2, true);
      const t100Origin = process.env.SMOKE_T100_ORIGIN || "http://127.0.0.1:3212";
      const t100Source = { id: "", name: "T100 演示适配器", description: "传统 ERP 只读接入", sourceType: "t100_adapter", host: "", port: Number(new URL(t100Origin).port), username: "", repository: t100Origin, rootPath: "default", repoRef: "main", baseUrl: t100Origin, authType: "none", knownHosts: "", privateKey: "", includeRules: [], excludeRules: [], enabled: true };
      const savedT100 = await api("integration/remote-sources/save", adminToken, t100Source);
      assert.equal(savedT100.status, 200);
      const t100Id = (await savedT100.json()).find(row => row.name === t100Source.name).id;
      const t100Start = await api("integration/remote-scans", adminToken, { sourceId: t100Id, repoRef: "main" });
      assert.equal(t100Start.status, 202);
      const t100JobId = (await t100Start.json()).jobId;
      let t100View;
      for (let attempt = 0; attempt < 60; attempt++) {
        t100View = await (await api(`integration/remote-scans/${t100JobId}`, adminToken)).json();
        if (t100View.job?.status === "review") break;
        await new Promise(resolve => setTimeout(resolve, 200));
      }
      assert.equal(t100View.job.status, "review");
      assert.equal(t100View.job.draft.interfaces.some(row => row.name === "T100 客户利润查询"), true);
      assert.equal(t100View.job.draft.interfaces.every(row => row.scope.startsWith("t100.")), true);
      const downloadEvent = page.waitForEvent("download");
      await click("规则下载");
      const rulesDownload = await downloadEvent;
      assert.equal(rulesDownload.suggestedFilename(), "moonbridge-service-scan-rules.md");
      assert.equal(fs.readFileSync(await rulesDownload.path(), "utf8").includes("moonbridge.service-import/v1"), true);
      const schema = (scope) => ({ type: "object", properties: { customerId: { type: "string" }, month: { type: "string" } }, required: ["customerId", "month"], additionalProperties: false });
      const scanDocument = {
        schemaVersion: "moonbridge.service-import/v1",
        service: { name: "扫描验收 ERP", baseUrl, authType: "none", description: "外部项目扫描验收服务" },
        interfaces: [
          { id: "scan.customer", module: "客户", capability: "客户经营", name: "客户扫描查询", description: "查询客户资料", method: "POST", path: "/external/orders", action: "read", scope: "scan.customer.read", requestSchema: schema(), responseMapping: { departmentField: "department" } },
          { id: "scan.finance", module: "财务", capability: "财务结算", name: "利润扫描查询", description: "查询财务利润", method: "POST", path: "/external/postings", action: "read", scope: "scan.finance.read", requestSchema: schema(), responseMapping: { departmentField: "department" } },
        ],
        accessPolicy: [{ interfaceId: "scan.customer", roles: ["employee", "manager"] }, { interfaceId: "scan.finance", roles: ["manager"] }],
        orchestration: { name: "客户经营自主汇总", description: "按服务编排客户经营信息", steps: [{ interfaceId: "scan.customer", inputTemplate: { customerId: "C-102", month: "2026-11" } }] },
      };
      await click("导入扫描文档");
      await page.getByLabel("扫描文档").setInputFiles({ name: "scan.json", mimeType: "application/json", buffer: Buffer.from(JSON.stringify(scanDocument)) });
      const parsedResponse = page.waitForResponse(r => new URL(r.url()).pathname === "/api/v1/integration/document-import");
      await click("调用大模型解析");
      assert.equal((await parsedResponse).status(), 200);
      await page.getByText("待管理员发布", { exact: true }).waitFor();
      assert.equal(await page.locator(".scan-interface-card").count(), 2);
      await page.locator(".scan-interface-card").filter({ hasText: "客户扫描查询" }).getByText("技术标识（高级）", { exact: true }).click();
      await page.getByLabel("接口权限 客户扫描查询").fill("scan.customer.read.adjusted");
      await page.getByRole("tab", { name: /Agent 与编排/ }).click();
      assert.equal(await page.locator(".scan-agent-grid article").count(), 3);
      await page.screenshot({ path: "docs/screenshots/native-scan-import.png", fullPage: true });
      const appliedResponse = page.waitForResponse(r => new URL(r.url()).pathname === "/api/v1/integration/document-import/apply");
      await click("确认发布应用");
      const applied = await appliedResponse;
      assert.equal(applied.status(), 200);
      const appliedBody = await applied.json();
      importedServiceId = appliedBody.serviceId;
      await page.getByText("应用已生成并发布", { exact: true }).waitFor();
      assert.equal((await api("integration/document-import/apply", adminToken, applied.request().postDataJSON())).status, 409);
      const importedCatalog = await (await api("integration/catalog", adminToken)).json();
      assert.equal(importedCatalog.interfaces.filter(item => item.service_id === importedServiceId && item.status === "active").length, 2);
      const importedAgents = (await (await api("agents", adminToken)).json()).filter(item => item.id.startsWith(importedServiceId + "."));
      assert.equal(importedAgents.length, 3);
      const importedApps = await (await api("orchestration/apps", adminToken)).json();
      assert.equal(importedApps.find(item => item.serviceId === importedServiceId).steps.length, 1);
      const adminPolicy = await (await api("policy/evaluate", adminToken, { scope: "scan.customer.read.adjusted" })).json();
      const salesPolicy = await (await api("policy/evaluate", salesToken, { scope: "scan.customer.read.adjusted" })).json();
      assert.equal(adminPolicy.allowed, true);
      assert.equal(salesPolicy.allowed, false);
      const importedRoles = await (await api("org/roles", adminToken)).json();
      assert.equal(importedRoles.roles.find(role => role.id === importedServiceId + ".employee").scopes.includes("scan.customer.read.adjusted"), true);
      await click("完成");
      await click("模型服务");
      await click("新增供应商");
      await page.getByLabel("供应商名称").fill("备用模型供应商");
      await page.getByLabel("模型接入方式").selectOption("openai-compatible");
      await page.getByLabel("默认模型名称").fill(modelName);
      await page.getByLabel("模型服务地址").fill(baseUrl);
      await page.getByLabel("模型 API 密钥").fill(secret);
      await click("获取模型列表");
      await page.getByText(/已获取 11 个模型，可在下方选择或手动输入/).waitFor();
      await click("展开模型列表");
      assert.equal(await page.locator(".model-combobox-menu button").count(), 11);
      await click("展开模型列表");
      await click("展开允许模型列表");
      assert.equal(await page.getByRole("listbox", { name: "允许模型选项" }).getByRole("option").count(), 11);
      await page.getByRole("option", { name: modelName, exact: true }).click();
      const allowedModelInput = page.getByLabel("筛选或添加允许模型");
      await allowedModelInput.fill("custom-allowed-model");
      await allowedModelInput.press("Enter");
      await page.getByRole("button", { name: "移除允许模型 custom-allowed-model", exact: true }).waitFor();
      await click("移除允许模型 custom-allowed-model");
      await page.getByText("已选择 1 个", { exact: true }).waitFor();
      await click("展开允许模型列表");
      await page.screenshot({ path: "docs/screenshots/native-model-provider-editor.png", fullPage: true });
      await page.setViewportSize({ width: 390, height: 850 });
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
      await page.setViewportSize({ width: 1440, height: 1000 });
      const secondSaved = page.waitForResponse((r) => r.request().method() === "POST" && new URL(r.url()).pathname === "/api/v1/model-config");
      await click("创建供应商");
      const secondResponse = await secondSaved;
      assert.equal(secondResponse.status(), 200);
      const secondId = (await secondResponse.json()).savedProviderId;
      smokeProviderIds.add(secondId);
      const secondItem = page.locator(`.model-provider-card[data-provider-id="${secondId}"]`);
      await secondItem.waitFor();
      const secondProviders = (await (await api("model-config", adminToken)).json()).providers;
      assert.equal(secondProviders.length, originalProviderCount + 2);
      assert.deepEqual(secondProviders.find(provider => provider.id === secondId).allowedModels, [modelName]);

      const tested = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/v1/model-config/test");
      await secondItem.getByRole("button", { name: "测试连接" }).click();
      const testResponse = await tested;
      assert.equal(testResponse.status(), 200);
      assert.equal((await testResponse.json()).healthy, true);
      await secondItem.getByText("连接正常", { exact: true }).waitFor();
      await page.locator('fieldset.stack[aria-busy="false"]').waitFor();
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
      await click("删除");
      assert.equal((await deleted).status(), 200);
      assert.equal((await (await api("model-config", adminToken)).json()).providers.length, originalProviderCount + 1);
      await secondItem.getByRole("button", { name: "编辑", exact: true }).click();
      assert.equal(await page.getByRole("button", { name: "删除供应商", exact: true }).count(), 0);
      await click("取消");
      const directDefault = await api("model-config", adminToken, { id: "", name: "直接默认供应商", enabled: true, isDefault: true, providerType: "openai-compatible", baseUrl, defaultModel: modelName, allowedModels: [], availableModels: [modelName], apiKey: secret, clearApiKey: false });
      assert.equal(directDefault.status, 200);
      const directDefaultId = (await directDefault.json()).savedProviderId;
      smokeProviderIds.add(directDefaultId);
      assert.equal((await api("model-config/default", adminToken, { id: secondId })).status, 200);
      assert.equal((await api("model-config/delete", adminToken, { id: directDefaultId })).status, 200);
      assert.deepEqual(errors, []);
      console.log("Admin multi-provider CRUD, scan rule download, AI document import, service-level Agent generation, permission-bound application publish, real model planning and continuous conversation passed");
    } catch (error) {
      console.error((await page.locator("body").innerText()).slice(0, 3000));
      throw error;
    }
  } finally {
    await browser.close();
    await cleanupRemote();
    await cleanupImport();
    await cleanup();
    await new Promise((resolve) => { mock.closeAllConnections?.(); mock.close(resolve); });
  }
}
