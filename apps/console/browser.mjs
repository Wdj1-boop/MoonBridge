import { chromium } from "playwright";
import { createServer } from "vite";
import assert from "node:assert/strict";
import fs from "node:fs/promises";
export async function verify(base, users) {
  const ui = await createServer({
    root: "apps/console",
    configFile: false,
    server: {
      host: "127.0.0.1",
      port: 17173,
      strictPort: true,
      proxy: { "/api": { target: base, headers: { origin: base } } },
    },
  });
  await ui.listen();
  let browser;
  try {
    browser = await chromium.launch({
      executablePath: process.env.CHROME_PATH,
      headless: true,
    });
    for (const width of [1280, 390]) {
      const page = await browser.newPage({ viewport: { width, height: 900 } });
      const errs = [];
      const auditQueries = [];
      page.on("pageerror", (err) => errs.push(err.stack || err.message));
      page.on("request", (request) => {
        if (request.url().includes("/api/v1/audit/events")) auditQueries.push(new URL(request.url()).search);
      });
      page.setDefaultTimeout(45000);
      page.setDefaultNavigationTimeout(60000);
      const openNavigation = async () => {
        if (width >= 680) return;
        const drawer = page.getByRole("dialog", { name: "工作台导航" });
        if (await drawer.isVisible().catch(() => false)) return;
        const menu = page.getByRole("button", { name: "展开导航", exact: true });
        await menu.waitFor();
        await menu.click();
        await drawer.waitFor();
      };
      console.log("Native browser check", width, "opening");
      await page.goto("http://127.0.0.1:17173", { timeout: 60000 });
      const tokenInput = page.locator("input[type=password]");
      await tokenInput.waitFor();
      await tokenInput.fill(users.sales);
      await page.getByText("连接测试服务").click();
      const composer = page.getByLabel("向 AI 提问或下发任务");
      await composer.waitFor();
      const mockPlanningRunId = "00000000-0000-4000-8000-0000000000a1";
      const chatRetryMessage = "聊天重试幂等回归-" + width;
      const chatStreamKeys = [];
      const chatStreamBodies = [];
      const chatPlanKeys = [];
      let chatStreamCalls = 0;
      await page.route("**/api/v1/assistant/plan", async route => {
        chatPlanKeys.push(route.request().headers()["idempotency-key"]);
        await route.fulfill({ status: 202, contentType: "application/json", body: JSON.stringify({ planningRunId: mockPlanningRunId }) });
      });
      await page.route("**/api/v1/runs/" + mockPlanningRunId, async route => {
        await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ id: mockPlanningRunId, state: "COMPLETED", result: { plan: { action: "answer", note: "mock plan" } } }) });
      });
      await page.route("**/api/v1/assistant/chat-stream", async route => {
        chatStreamCalls += 1;
        const body = JSON.parse(route.request().postData() || "{}");
        chatStreamKeys.push(route.request().headers()["idempotency-key"]);
        chatStreamBodies.push(body);
        if (chatStreamCalls === 1) {
          await route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ code: "STORE_UNAVAILABLE", traceId: "trace-ui-chat-retry" }) });
          return;
        }
        const conversationId = body.conversationId || "00000000-0000-4000-8000-0000000000c1";
        const events = [
          { type: "start", conversationId },
          { type: "messages", messages: [{ id: 1, role: "user", content: chatRetryMessage, createdAt: "2026-12-23T00:00:00.000Z", payload: {} }, { id: 2, role: "assistant", content: "重试幂等验证成功", createdAt: "2026-12-23T00:00:01.000Z", payload: {} }] },
          { type: "done", conversationId, state: "COMPLETED" },
        ];
        await route.fulfill({ status: 200, contentType: "application/x-ndjson; charset=utf-8", body: events.map(event => JSON.stringify(event)).join("\n") + "\n" });
      });
      await composer.fill(chatRetryMessage);
      await page.getByRole("button", { name: "发送", exact: true }).click();
      await page.locator(".assistant-failure").waitFor();
      assert.match(await page.locator(".assistant-failure").innerText(), /trace-ui-chat-retry/);
      assert.equal(await composer.inputValue(), chatRetryMessage, "chat draft must be restored after failure");
      await page.locator(".assistant-failure").getByRole("button", { name: "重试发送", exact: true }).click();
      await page.getByText("重试幂等验证成功", { exact: true }).waitFor();
      assert.equal(chatStreamCalls, 2, "chat retry must issue a second stream request");
      assert.ok(chatStreamKeys[0], "chat stream request must carry an Idempotency-Key");
      assert.equal(chatStreamKeys[1], chatStreamKeys[0], "chat retry must reuse the same Idempotency-Key");
      assert.deepEqual(chatStreamBodies[1], chatStreamBodies[0], "chat retry must keep the idempotent request body identical");
      assert.equal(chatStreamBodies[0].planningRunId, mockPlanningRunId, "chat request must submit the planningRunId");
      assert.equal(chatPlanKeys.length, 1, "chat retry must not create a second planning run");
      await page.unroute("**/api/v1/assistant/plan");
      await page.unroute("**/api/v1/runs/" + mockPlanningRunId);
      await page.unroute("**/api/v1/assistant/chat-stream");
      console.log("Native browser check", width, "opening middleware page");
      await openNavigation();
      await page.getByRole("button", { name: "基础组件", exact: true }).click();
      await page.getByRole("button", { name: "新增配置", exact: true }).click();
      const kindSelect = page.locator("#middleware-kind");
      await kindSelect.waitFor({ state: "visible" });
      await kindSelect.selectOption("postgresql");
      assert.equal(await page.getByLabel("数据库名称", { exact: true }).count(), 1);
      assert.equal(await page.getByLabel("供应商／驱动类型", { exact: true }).inputValue(), "postgresql");
      await kindSelect.selectOption("redis");
      assert.equal(await page.getByLabel("缓存数据库索引", { exact: true }).count(), 1);
      await kindSelect.selectOption("minio");
      assert.equal(await page.getByLabel("存储桶名称", { exact: true }).count(), 1);
      await kindSelect.selectOption("rabbitmq");
      assert.equal(await page.getByLabel("虚拟主机（VHost）", { exact: true }).count(), 1);
      await kindSelect.selectOption("embedding");
      assert.equal(await page.getByLabel("模型名称", { exact: true }).count(), 1);
      await page.getByRole("button", { name: "取消", exact: true }).click();
      const confirmation = page.getByRole("alertdialog", { name: "放弃未保存的修改？", exact: true });
      await confirmation.waitFor();
      const confirmationBox = await confirmation.boundingBox();
      assert.ok(confirmationBox && confirmationBox.x >= 0 && confirmationBox.y >= 0 && confirmationBox.x + confirmationBox.width <= width && confirmationBox.y + confirmationBox.height <= 900);
      assert.equal(await page.locator(".unsaved-confirm-backdrop").evaluate(element => getComputedStyle(element).position), "fixed");
      if (process.env.SHOT_DIR) await page.screenshot({ path: process.env.SHOT_DIR + "/middleware-unsaved-" + width + ".png" });
      const discard = page.getByRole("button", { name: "放弃修改", exact: true });
      if (await discard.count()) await discard.click();
      await page.getByRole("dialog", { name: "新增基础组件", exact: true }).waitFor({ state: "hidden" });
      console.log("Middleware component form passed", width);
      await openNavigation();
      await page.getByRole("button", { name: "接入向导", exact: true }).click();
      await page.locator(".setup-flow").waitFor();
      assert.equal(await page.locator(".setup-flow-step").count(), 5);
      assert.equal(await page.locator(".setup-progress-track").getAttribute("role"), "progressbar");
      if (process.env.SHOT_DIR) await page.screenshot({ path: process.env.SHOT_DIR + "/setup-flow-" + width + ".png" });
      await openNavigation();
      await page.getByRole("button", { name: "能力契约", exact: true }).click();
      await page.locator(".definition-list").waitFor();
      assert.ok((await page.locator(".definition-list .definition").count()) <= 8);
      assert.equal(await page.locator(".definition-list").evaluate(element => getComputedStyle(element).overflowY), "auto");
      await page.locator(".definition-pagination").waitFor();
      assert.match(await page.locator(".definition-pagination").innerText(), /每页 8 条/);
      if (process.env.SHOT_DIR) await page.screenshot({ path: process.env.SHOT_DIR + "/definition-pagination-" + width + ".png" });
      const hostScope = "192.168.10.250.getemployee";
      await page.route("**/api/v1/org/roles", route => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ roles: [{ id: "qa-host-role", name: "T100 测试角色", level: 10, parent_id: "", scopes: [hostScope], denied: [], status: "active" }], assignments: [], members: [{ subject: "sales", department: "sales-east" }, { subject: "qa-multi", department: "sales-east" }, { subject: "qa-multi", department: "finance-only" }] }) }));
      await page.route("**/api/v1/org/changes", route => route.fulfill({ status: 200, contentType: "application/json", body: "[]" }));
      await page.route("**/api/v1/integration/catalog", route => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ services: [{ id: "t100-demo", name: "T100 演示服务" }], interfaces: [{ scope: hostScope, name: "员工信息查询", service_id: "t100-demo", module: "人力资源", action: "read" }] }) }));
      await openNavigation();
      await page.getByRole("button", { name: "组织与授权", exact: true }).click();
      const roleCard = page.locator(".role-card").filter({ hasText: "T100 测试角色" });
      try {
        await roleCard.waitFor();
      } catch (error) {
        console.error("Organization role card diagnostics", width, { errors: errs, body: (await page.locator("body").innerText()).slice(0, 6000) });
        if (process.env.SHOT_DIR) await page.screenshot({ path: process.env.SHOT_DIR + "/organization-role-failure-" + width + ".png", fullPage: true });
        throw error;
      }
      assert.equal((await roleCard.innerText()).includes(hostScope), false);
      await roleCard.getByText("查看业务权限明细", { exact: true }).click();
      const permissionDialog = page.getByRole("dialog", { name: "T100 测试角色 · 权限明细", exact: true });
      await permissionDialog.waitFor();
      assert.equal((await permissionDialog.innerText()).includes(hostScope), false);
      await permissionDialog.getByText("员工信息查询", { exact: true }).waitFor();
      await permissionDialog.getByRole("tab", { name: "技术编码", exact: true }).click();
      await permissionDialog.getByText(hostScope, { exact: true }).waitFor();
      await permissionDialog.getByRole("button", { name: "关闭弹窗", exact: true }).click();
      await page.getByRole("button", { name: "新增角色", exact: true }).click();
      const createRoleDialog = page.getByRole("dialog", { name: "新增角色", exact: true });
      await createRoleDialog.waitFor();
      assert.equal(await createRoleDialog.locator("select").first().locator("option").count(), 2, "legacy role payloads must still support the role-parent selector");
      await createRoleDialog.getByRole("button", { name: "取消", exact: true }).click();
      if (process.env.SHOT_DIR) await page.screenshot({ path: process.env.SHOT_DIR + "/organization-permissions-" + width + ".png" });
      await page.getByRole("tab", { name: /成员授权/ }).click();
      const subjectSelect = page.getByLabel("人员", { exact: true });
      const departmentSelect = page.getByLabel("部门", { exact: true });
      await subjectSelect.waitFor();
      const subjectValues = await subjectSelect.locator("option").evaluateAll(nodes => nodes.map(node => node.value));
      assert.ok(subjectValues.includes("sales") && subjectValues.includes("qa-multi"), "member selector must come from API members instead of hardcoded demo users");
      await subjectSelect.selectOption("qa-multi");
      await page.locator('select[aria-label="部门"] option[value="finance-only"]').waitFor({ state: "attached" });
      const departmentValues = await departmentSelect.locator("option").evaluateAll(nodes => nodes.map(node => node.value));
      assert.deepEqual(departmentValues.sort(), ["finance-only", "sales-east"]);
      await page.unroute("**/api/v1/org/roles");
      await page.unroute("**/api/v1/org/changes");
      await page.route("**/api/v1/agents", route => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify([{ id: "qa-agent", name: "T100 协调 Agent", role: "coordinator", model: "", scopes: [hostScope], status: "active" }]) }));
      await page.route("**/api/v1/orchestrations", route => route.fulfill({ status: 200, contentType: "application/json", body: "[]" }));
      await page.route("**/api/v1/orchestration/apps", route => route.fulfill({ status: 200, contentType: "application/json", body: "[]" }));
      await openNavigation();
      await page.getByRole("button", { name: "任务编排", exact: true }).click();
      await page.getByRole("tab", { name: /Agent 管理/ }).click();
      const agentCard = page.locator(".role-card").filter({ hasText: "T100 协调 Agent" });
      await agentCard.waitFor();
      assert.equal((await agentCard.innerText()).includes(hostScope), false);
      await agentCard.getByText("查看业务权限明细", { exact: true }).click();
      const agentDialog = page.getByRole("dialog", { name: "T100 协调 Agent · 权限明细", exact: true });
      await agentDialog.waitFor();
      await agentDialog.getByText("员工信息查询", { exact: true }).waitFor();
      await agentDialog.getByRole("button", { name: "关闭弹窗", exact: true }).click();
      await page.unroute("**/api/v1/agents");
      await page.unroute("**/api/v1/orchestrations");
      await page.unroute("**/api/v1/orchestration/apps");
      await page.unroute("**/api/v1/integration/catalog");
      await openNavigation();
      await page.getByRole("button", { name: "业务办理", exact: true }).click();
      console.log("Native browser check", width, "opening business page");
      try {
        await page.getByLabel("已发布能力").selectOption("sales.customer_month");
      } catch (error) {
        console.error("Business page did not become ready", (await page.locator("body").innerText()).slice(-3000));
        throw error;
      }
      await page.getByLabel("客户编号").fill("C-102");
      await page.locator("input[type=month]").fill("2026-11");
      await page.getByText("预览查询条件").click();
      await page.getByText("确认查询").click();
      await page.locator("strong").filter({ hasText: "650.00 CNY" }).waitFor();
      await page.getByText("查看证据").click();
      await page.getByRole("link", { name: "导出证据" }).waitFor();
      assert.equal(await page.evaluate(() => document.body.scrollWidth), width);
      const closeDetail = page.getByRole("button", { name: "关闭详情", exact: true });
      if (await closeDetail.count()) {
        await closeDetail.click();
        await page.locator(".detail").waitFor({ state: "detached" });
      }
      const deadEventId = "11111111-1111-4111-8111-111111111111";
      let outboxDead = true;
      let outboxRetryCount = 0;
      const outboxStatuses = [];
      const deadItem = {
        seq: 4242, cursor: "4242", eventId: deadEventId, actor: "worker", ref: "qa-outbox",
        action: "outbox.qa_dead", at: new Date().toISOString(), attempts: 8,
        due: new Date().toISOString(), lease: null, dead: true, delivered: null,
      };
      const olderDeadItem = {
        seq: 4100, cursor: "4100", eventId: "33333333-3333-4333-8333-333333333333", actor: "worker", ref: "qa-outbox-older",
        action: "outbox.qa_dead_older", at: new Date(Date.now() - 60000).toISOString(), attempts: 9,
        due: new Date().toISOString(), lease: null, dead: true, delivered: null,
      };
      const outboxQueries = [];
      await page.route("**/api/v1/outbox**", route => {
        const req = route.request();
        const url = new URL(req.url());
        if (req.method() === "POST") {
          if (url.pathname === "/api/v1/outbox/" + deadEventId + "/retry") {
            outboxRetryCount += 1;
            outboxDead = false;
            return route.fulfill({
              status: 202,
              contentType: "application/json",
              body: JSON.stringify({ redriven: true, status: "QUEUED", eventId: deadEventId, attempts: 0, due: new Date().toISOString(), dead: false, delivered: null }),
            });
          }
          return route.fulfill({ status: 404, contentType: "application/json", body: JSON.stringify({ code: "NOT_FOUND" }) });
        }
        const status = url.searchParams.get("status") || "dead";
        const before = url.searchParams.get("before") || "";
        outboxStatuses.push(status);
        outboxQueries.push(url.search);
        const deadPending = status === "dead" && outboxDead;
        let items = [];
        let nextCursor = "";
        if (deadPending) {
          if (!before) {
            items = [deadItem];
            nextCursor = "4100";
          } else if (before === "4100") {
            items = [olderDeadItem];
          }
        }
        return route.fulfill({
          status: 200,
          contentType: "application/json",
          body: JSON.stringify({
            items,
            nextCursor,
            hasMore: Boolean(nextCursor),
            limit: 50,
            status,
            summary: { pending: 0, dead: deadPending ? 2 : 0, delivered: 0 },
          }),
        });
      });
      let alertRetryCount = 0;
      const alertDeliveryQueries = [];
      const alertDeliveryExportQueries = [];
      const alertDeliveryExportAccepts = [];
      let alertExportFailOnce = false;
      let alertExportDelayBefore = "";
      const alertDeliveryItems = [
        {
          code: "DEAD_LETTERS", severity: "critical", active: true, state: "exhausted",
          notificationId: "22222222-2222-4222-8222-222222222222",
          firstSeen: new Date(Date.now() - 3600000).toISOString(), lastSeen: new Date().toISOString(),
          attempts: 6, due: new Date().toISOString(), lease: null,
          lastAttemptAt: new Date(Date.now() - 60000).toISOString(), notifiedAt: null,
          lastError: "DELIVERY_EXHAUSTED", metric: "deadLetters", value: 1, threshold: 1, inFlight: false,
        },
        {
          code: "QUEUE_AGE", severity: "warning", active: false, state: "resolved",
          notificationId: "33333333-3333-4333-8333-333333333333",
          firstSeen: new Date(Date.now() - 7200000).toISOString(), lastSeen: new Date(Date.now() - 1800000).toISOString(),
          attempts: 1, due: new Date(Date.now() - 1800000).toISOString(), lease: null,
          lastAttemptAt: new Date(Date.now() - 3600000).toISOString(), notifiedAt: new Date(Date.now() - 3600000).toISOString(),
          lastError: null, metric: "oldestQueuedAgeSeconds", value: 421, threshold: 300, inFlight: false,
        },
      ];
      const alertHistoryBuckets = Array.from({ length: 24 }, (_, index) => ({
        hour: new Date(Date.UTC(2026, 11, 23, index, 0, 0)).toISOString().replace(":00.000Z", ":00:00Z"),
        notified: index === 23 ? 2 : 0,
        failed: index === 23 ? 1 : 0,
        exhausted: index === 23 ? 1 : 0,
        resolved: index === 23 ? 1 : 0,
        requeued: index === 23 ? 1 : 0,
      }));
      const alertHistoryRecent = [
        { cursor: "201", at: new Date(Date.now() - 60000).toISOString(), code: "DEAD_LETTERS", event: "exhausted", attempt: 6, error: "DELIVERY_EXHAUSTED", notificationId: "22222222-2222-4222-8222-222222222222" },
        { cursor: "200", at: new Date(Date.now() - 3600000).toISOString(), code: "QUEUE_AGE", event: "notified", attempt: 1, error: null, notificationId: "33333333-3333-4333-8333-333333333333" },
        { cursor: "199", at: new Date(Date.now() - 7200000).toISOString(), code: "DEAD_LETTERS", event: "failed", attempt: 2, error: "DELIVERY_HTTP_503", notificationId: "55555555-5555-4555-8555-555555555555" },
      ];
      const alertHistoryPayload = {
        windowHours: 24,
        retentionDays: 30,
        recentLimit: 50,
        buckets: alertHistoryBuckets,
        totals: { notified: 2, failed: 1, exhausted: 1, resolved: 1, requeued: 1 },
      };
      await page.route("**/api/v1/alerts/deliveries**", async route => {
        const req = route.request();
        const url = new URL(req.url());
        if (url.pathname === "/api/v1/alerts/deliveries/export") {
          const accept = req.headers()["accept"] || "";
          alertDeliveryExportAccepts.push(accept);
          const codeFilter = url.searchParams.get("code") || "";
          const eventFilter = url.searchParams.get("event") || "";
          const fromFilter = url.searchParams.get("from") || "";
          const toFilter = url.searchParams.get("to") || "";
          const before = url.searchParams.get("before") || "";
          if (alertExportFailOnce) {
            alertExportFailOnce = false;
            return route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ code: "ALERT_EXPORT_FAILED", traceId: "qa-export-retry" }) }).catch(() => {});
          }
          if (alertExportDelayBefore && before === alertExportDelayBefore) {
            alertExportDelayBefore = "";
            await new Promise(resolve => setTimeout(resolve, 2000));
          }
          alertDeliveryExportQueries.push(url.search);
          const inDateRange = item => (!fromFilter || item.at.slice(0, 10) >= fromFilter) && (!toFilter || item.at.slice(0, 10) <= toFilter);
          const filtered = alertHistoryRecent.filter(item => (!codeFilter || item.code === codeFilter) && (!eventFilter || item.event === eventFilter) && inDateRange(item));
          let offset = 0;
          if (before) {
            const cursorIndex = filtered.findIndex(item => item.cursor === before);
            offset = cursorIndex >= 0 ? cursorIndex + 1 : filtered.length;
          }
          const chunk = filtered.slice(offset, offset + 2);
          const nextAlertExportCursor = offset + chunk.length < filtered.length ? (chunk[chunk.length - 1]?.cursor || "") : "";
          const csvCell = value => {
            let text = value === null || value === undefined ? "" : String(value);
            if (/^[=+\-@\t\r]/.test(text)) text = "'" + text;
            return /[",\r\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
          };
          const csvLine = item => [item.at, item.code, item.code, item.event, item.event, item.attempt, item.error || "", item.error || "", item.notificationId].map(csvCell).join(",");
          const csvRows = chunk.map(csvLine);
          const csv = "\uFEFF时间,告警码,告警名称,事件,事件说明,尝试次数,错误码,错误说明,通知编号\r\n" + (csvRows.length ? csvRows.join("\r\n") + "\r\n" : "");
          if (accept.includes("text/csv")) {
            return route.fulfill({
              status: 200,
              contentType: "text/csv; charset=utf-8",
              headers: {
                "X-MB-Next-Cursor": nextAlertExportCursor,
                "X-MB-Has-More": String(Boolean(nextAlertExportCursor)),
                "X-MB-Row-Count": String(chunk.length),
                "X-MB-Max-Rows": "5000",
                "X-MB-Truncated": "false",
                "X-MB-Retention-Days": "30",
              },
              body: csv,
            }).catch(() => {});
          }
          return route.fulfill({
            status: 200,
            contentType: "application/json",
            body: JSON.stringify({ csv, rowCount: chunk.length, maxRows: 5000, limit: 2, nextCursor: nextAlertExportCursor, hasMore: Boolean(nextAlertExportCursor), truncated: false, retentionDays: 30, filters: { code: codeFilter, event: eventFilter, from: fromFilter, to: toFilter } }),
          }).catch(() => {});
        }
        if (req.method() === "POST") {
          const parts = url.pathname.split("/");
          const code = decodeURIComponent(parts[parts.length - 2] || "");
          const target = alertDeliveryItems.find(item => item.code === code);
          if (!target || !target.active) {
            return route.fulfill({ status: 409, contentType: "application/json", body: JSON.stringify({ code: target ? "ALERT_DELIVERY_INACTIVE" : "NOT_FOUND" }) });
          }
          alertRetryCount += 1;
          target.state = "pending";
          target.attempts = 0;
          target.notifiedAt = null;
          target.lastError = null;
          target.lastAttemptAt = null;
          target.notificationId = "44444444-4444-4444-8444-444444444444";
          return route.fulfill({
            status: 202,
            contentType: "application/json",
            body: JSON.stringify({ requeued: true, code, severity: target.severity, active: true, state: "pending", attempts: 0, due: target.due, notificationId: target.notificationId }),
          });
        }
        const codeFilter = url.searchParams.get("code") || "";
        const eventFilter = url.searchParams.get("event") || "";
        const fromFilter = url.searchParams.get("from") || "";
        const toFilter = url.searchParams.get("to") || "";
        const before = url.searchParams.get("before") || "";
        alertDeliveryQueries.push(url.search);
        const inDateRange = item => (!fromFilter || item.at.slice(0, 10) >= fromFilter) && (!toFilter || item.at.slice(0, 10) <= toFilter);
        const filteredRecent = alertHistoryRecent.filter(item => (!codeFilter || item.code === codeFilter) && (!eventFilter || item.event === eventFilter) && inDateRange(item));
        let offset = 0;
        if (before) {
          const cursorIndex = filteredRecent.findIndex(item => item.cursor === before);
          offset = cursorIndex >= 0 ? cursorIndex + 1 : filteredRecent.length;
        }
        const visibleRecent = filteredRecent.slice(offset, offset + 2);
        const nextAlertCursor = offset + visibleRecent.length < filteredRecent.length ? (visibleRecent[visibleRecent.length - 1]?.cursor || "") : "";
        const history = {
          ...alertHistoryPayload,
          filters: { code: codeFilter, event: eventFilter, from: fromFilter, to: toFilter },
          recent: visibleRecent,
          nextCursor: nextAlertCursor,
          hasMore: Boolean(nextAlertCursor),
        };
        return route.fulfill({
          status: 200,
          contentType: "application/json",
          body: JSON.stringify({ items: alertDeliveryItems, summary: { active: 1, pending: 1, delivered: 0, exhausted: 0 }, history, attemptLimit: 6, maxItems: 200 }),
        });
      });
      const metricsPayload = {
        states: { QUEUED: 2, RUNNING: 1, UNKNOWN: 1, COMPLETED: 4 },
        deadLetters: 1,
        outboxBacklog: 3,
        oldestQueued: new Date().toISOString(),
        oldestQueuedAgeSeconds: 421,
        oldestUnknown: new Date().toISOString(),
        oldestUnknownAgeSeconds: 1200,
        unresolved: 1,
        workers: [{ id: "qa-worker", seen_at: new Date().toISOString() }],
        staleWorkers: 0,
        auditArchiveFailures: 0,
        lastAuditArchive: { status: "SUCCEEDED", started: new Date().toISOString(), finished: new Date().toISOString() },
        auditChainEntries: 10,
        auditChainUnsealed: 2,
        auditChainOldestUnsealedAgeSeconds: 45,
        alerts: [
          { code: "DEAD_LETTERS", severity: "critical", metric: "deadLetters", value: 1, threshold: 1, message: "Dead-letter outbox events require manual handling" },
          { code: "QUEUE_AGE", severity: "warning", metric: "oldestQueuedAgeSeconds", value: 421, threshold: 300, message: "Oldest queued task exceeds the allowed age" },
        ],
        alertSummary: { status: "critical", critical: 1, warning: 1, total: 2 },
        alertThresholds: { staleWorkers: 1, outboxBacklog: 100, deadLetters: 1, unresolved: 5, queueAgeSeconds: 300, unknownAgeSeconds: 900, auditArchiveFailures: 1, auditChainLagSeconds: 300, modelMonthlyBudgetMicros: 0 },
        alertDeliveries: {
          active: 2, pending: 1, delivered: 1, exhausted: 0,
          resolved24h: 1, delivered24h: 1, failed24h: 1,
          lastNotifiedAt: new Date(Date.now() - 600000).toISOString(),
          lastAttemptAt: new Date(Date.now() - 60000).toISOString(),
        },
        alertWebhook: { configured: false, valid: true, reason: "" },
      };
      let metricsRequests = 0;
      await page.route("**/api/v1/metrics", route => {
        metricsRequests += 1;
        return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(metricsPayload) });
      });
      await openNavigation();
      await page.getByRole("button", { name: "运行监控", exact: true }).click();
      const alertPanel = page.locator(".monitor-alerts");
      await alertPanel.waitFor();
      assert.ok((await alertPanel.innerText()).includes("发件箱存在未处理死信"));
      assert.ok((await alertPanel.locator(".alert-summary").innerText()).includes("严重 1"));
      await alertPanel.getByRole("button", { name: "警告 1", exact: true }).click();
      assert.equal(await alertPanel.getByText("发件箱存在未处理死信", { exact: true }).count(), 0);
      await alertPanel.getByText("最早排队任务等待超时", { exact: true }).waitFor();
      await alertPanel.getByRole("button", { name: "全部 2", exact: true }).click();
      const workloadPanel = page.locator(".monitor-queues");
      await workloadPanel.waitFor();
      assert.ok((await workloadPanel.innerText()).includes("已等待 7 分 1 秒"));
      assert.ok((await workloadPanel.innerText()).includes("未决操作"));
      const deliveryPanel = page.locator(".monitor-deliveries");
      assert.ok((await deliveryPanel.innerText()).includes("已通知"));
      assert.ok((await deliveryPanel.innerText()).includes("Webhook 未配置"));
      assert.ok((await deliveryPanel.innerText()).includes("近 24 小时失败"));
      assert.ok((await deliveryPanel.innerText()).includes("近 24 小时已通知"));
      const thresholdPanel = page.locator(".monitor-thresholds");
      assert.ok((await thresholdPanel.innerText()).includes("5 分 0 秒"));
      metricsPayload.alertWebhook = { configured: true, valid: false, reason: "TOKEN_INVALID" };
      await page.getByRole("button", { name: "完整刷新", exact: true }).click();
      await deliveryPanel.getByText("Webhook 配置无效", { exact: true }).waitFor();
      await deliveryPanel.getByText(/TOKEN_INVALID/).waitFor();
      metricsPayload.alertWebhook = { configured: false, valid: true, reason: "" };
      const metricsBefore = metricsRequests;
      await page.getByLabel("自动刷新间隔").selectOption("5");
      const refreshDeadline = Date.now() + 12000;
      while (metricsRequests <= metricsBefore && Date.now() < refreshDeadline) await page.waitForTimeout(250);
      assert.ok(metricsRequests > metricsBefore, "run monitor auto refresh should re-fetch metrics");
      await page.getByLabel("自动刷新间隔").selectOption("0");
      const deliveryDetail = page.locator(".monitor-deliveries-detail");
      await deliveryDetail.locator(".alert-delivery-item").first().waitFor();
      assert.ok((await deliveryDetail.innerText()).includes("投递耗尽"));
      const historySection = deliveryDetail.locator(".alert-history");
      await historySection.waitFor();
      const historyText = await historySection.innerText();
      assert.ok(historyText.includes("近 24 小时投递趋势"), "alert delivery panel must show the 24 hour trend heading");
      assert.ok(historyText.includes("已通知 2"), "alert delivery trend must show notified totals");
      assert.ok(historyText.includes("保留 30 天"), "alert delivery trend must state the retention window");
      assert.equal(await historySection.locator(".alert-history-bar").count(), 1, "empty hours must be omitted from the trend rows");
      assert.ok((await historySection.locator(".alert-history-bar").innerText()).includes("23:00"), "trend row must be labelled by UTC hour");
      assert.ok((await historySection.locator(".alert-history-recent").innerText()).includes("DELIVERY_EXHAUSTED"), "recent history must keep the delivery failure reason");
      assert.ok((await historySection.locator(".alert-history-event").count()) >= 2, "recent history must list recorded delivery events");
      assert.equal(await historySection.getByLabel("按告警码筛选").inputValue(), "", "alert code filter must start empty");
      assert.equal(await historySection.getByLabel("按投递事件筛选").inputValue(), "", "alert event filter must start empty");
      assert.equal(new URL(page.url()).searchParams.get("alertcode"), null, "alert code filter must not start in the URL");
      assert.equal(new URL(page.url()).searchParams.get("alertevent"), null, "alert event filter must not start in the URL");
      assert.equal(new URL(page.url()).searchParams.get("alertpages"), null, "first alert history page must not write alertpages");
      await historySection.getByLabel("按投递事件筛选").selectOption("exhausted");
      await page.waitForFunction(() => document.querySelectorAll(".alert-history-event").length === 1);
      assert.ok(alertDeliveryQueries.some(query => query.includes("event=exhausted")), "event filter must be sent to the alert history API");
      await page.waitForFunction(() => new URL(location.href).searchParams.get("alertevent") === "exhausted");
      const filteredRecentText = await historySection.locator(".alert-history-recent").innerText();
      assert.ok(filteredRecentText.includes("投递耗尽") && !filteredRecentText.includes("已通知"), "event filter must narrow recent events");
      const eventCsvDownload = page.waitForEvent("download");
      await historySection.getByRole("button", { name: "导出 CSV", exact: true }).click();
      const eventCsv = await eventCsvDownload;
      assert.ok(eventCsv.suggestedFilename().includes("-exhausted.csv"), "filtered CSV filename must include the event filter");
      const eventCsvText = await fs.readFile(await eventCsv.path(), "utf8");
      assert.ok(eventCsvText.includes("DEAD_LETTERS") && !eventCsvText.includes("QUEUE_AGE"), "CSV export must contain only the filtered recent events");
      const filteredAllCsvDownload = page.waitForEvent("download");
      await historySection.getByRole("button", { name: "导出全部 CSV", exact: true }).click();
      const filteredAllCsv = await filteredAllCsvDownload;
      assert.ok(filteredAllCsv.suggestedFilename().includes("-exhausted.csv"), "server CSV export filename must include the event filter");
      const filteredAllCsvText = await fs.readFile(await filteredAllCsv.path(), "utf8");
      assert.ok(filteredAllCsvText.includes("DEAD_LETTERS") && !filteredAllCsvText.includes("QUEUE_AGE"), "server CSV export must honor active filters");
      assert.ok(alertDeliveryExportQueries.some(query => query.includes("event=exhausted")), "server CSV export must send the active filter query");
      await historySection.getByLabel("按告警码筛选").selectOption("QUEUE_AGE");
      await historySection.getByText("当前筛选条件下没有匹配的投递事件。", { exact: true }).waitFor();
      assert.ok(alertDeliveryQueries.some(query => query.includes("code=QUEUE_AGE") && query.includes("event=exhausted")), "combined filters must be sent to the alert history API");
      await page.waitForFunction(() => {
        const params = new URL(location.href).searchParams;
        return params.get("alertcode") === "QUEUE_AGE" && params.get("alertevent") === "exhausted";
      });
      assert.equal(await historySection.getByRole("button", { name: "导出 CSV", exact: true }).isDisabled(), true, "CSV export must be disabled when the filtered history is empty");
      assert.equal(await historySection.getByRole("button", { name: "导出全部 CSV", exact: true }).isDisabled(), true, "server CSV export must be disabled when the filtered history is empty");
      const outboxPanelEarly = page.locator(".outbox-panel");
      await outboxPanelEarly.locator(".outbox-item").filter({ hasText: "outbox.qa_dead" }).first().waitFor();
      assert.equal(new URL(page.url()).searchParams.get("outbox"), null, "default dead outbox status must not be written to the URL");
      assert.equal(new URL(page.url()).searchParams.get("outboxpages"), null, "first outbox page must not write outboxpages");
      await outboxPanelEarly.getByRole("button", { name: "加载更多", exact: true }).click();
      await outboxPanelEarly.locator(".outbox-item").filter({ hasText: "outbox.qa_dead_older" }).first().waitFor();
      await page.waitForFunction(() => new URL(location.href).searchParams.get("outboxpages") === "2");
      assert.ok(outboxQueries.some(query => query.includes("before=4100")), "loading more outbox items must request the next page with a cursor");
      await outboxPanelEarly.getByRole("button", { name: "已投递", exact: true }).click();
      await page.waitForFunction(() => {
        const params = new URL(location.href).searchParams;
        return params.get("outbox") === "delivered" && params.get("outboxpages") === null;
      });
      await outboxPanelEarly.getByText("暂无已投递事件", { exact: true }).waitFor();
      const outboxStatusesBeforeReload = outboxStatuses.length;
      const queriesBeforeReload = alertDeliveryQueries.length;
      await page.reload();
      const reloginToken = page.locator("input[type=password]");
      await reloginToken.waitFor();
      await reloginToken.fill(users.sales);
      await page.getByText("连接测试服务").click();
      await historySection.waitFor();
      assert.equal(await historySection.getByLabel("按告警码筛选").inputValue(), "QUEUE_AGE", "alert code filter must restore from the URL after reload");
      assert.equal(await historySection.getByLabel("按投递事件筛选").inputValue(), "exhausted", "alert event filter must restore from the URL after reload");
      assert.ok(alertDeliveryQueries.slice(queriesBeforeReload).some(query => query.includes("code=QUEUE_AGE") && query.includes("event=exhausted")), "restored URL filters must be sent to the alert history API after reload");
      const restoredOutboxPanel = page.locator(".outbox-panel");
      await restoredOutboxPanel.getByText("暂无已投递事件", { exact: true }).waitFor();
      assert.equal(await restoredOutboxPanel.getByRole("button", { name: "已投递", exact: true }).getAttribute("aria-pressed"), "true", "outbox status must restore from the URL after reload");
      assert.ok(outboxStatuses.slice(outboxStatusesBeforeReload).includes("delivered"), "restored outbox status must be sent to the outbox API after reload");
      await restoredOutboxPanel.getByRole("button", { name: "死信", exact: true }).click();
      await restoredOutboxPanel.locator(".outbox-item").filter({ hasText: "outbox.qa_dead" }).first().waitFor();
      await restoredOutboxPanel.getByRole("button", { name: "加载更多", exact: true }).click();
      await restoredOutboxPanel.locator(".outbox-item").filter({ hasText: "outbox.qa_dead_older" }).first().waitFor();
      await page.waitForFunction(() => new URL(location.href).searchParams.get("outboxpages") === "2");
      const outboxQueriesBeforeReload = outboxQueries.length;
      const outboxStatusesBeforePagesReload = outboxStatuses.length;
      await page.reload();
      const outboxPagesToken = page.locator("input[type=password]");
      await outboxPagesToken.waitFor();
      await outboxPagesToken.fill(users.sales);
      await page.getByText("连接测试服务").click();
      await historySection.waitFor();
      const pagedOutboxPanel = page.locator(".outbox-panel");
      await pagedOutboxPanel.locator(".outbox-item").filter({ hasText: "outbox.qa_dead_older" }).first().waitFor();
      assert.equal(new URL(page.url()).searchParams.get("outboxpages"), "2", "loaded outbox pages must restore from the URL after reload");
      assert.equal(await pagedOutboxPanel.getByRole("button", { name: "死信", exact: true }).getAttribute("aria-pressed"), "true", "outbox status must remain after page restore");
      assert.equal(await pagedOutboxPanel.locator(".outbox-item").count(), 2, "restored outbox pages must include both pages");
      const restoredOutboxQueries = outboxQueries.slice(outboxQueriesBeforeReload);
      assert.ok(restoredOutboxQueries.some(query => query.includes("status=dead") && !query.includes("before=")), "outbox page restore must fetch the first page");
      assert.ok(restoredOutboxQueries.some(query => query.includes("before=4100")), "outbox page restore must fetch the second page using the saved page count");
      assert.ok(outboxStatuses.slice(outboxStatusesBeforePagesReload).includes("dead"), "restored outbox status must be sent to the outbox API after page restore");
      await historySection.getByRole("button", { name: "清除筛选", exact: true }).click();
      await page.waitForFunction(() => document.querySelectorAll(".alert-history-event").length === 2);
      assert.equal(await historySection.getByLabel("按告警码筛选").inputValue(), "", "clearing filters must reset the alert code filter");
      assert.equal(await historySection.getByLabel("按投递事件筛选").inputValue(), "", "clearing filters must reset the event filter");
      await page.waitForFunction(() => {
        const params = new URL(location.href).searchParams;
        return params.get("alertcode") === null && params.get("alertevent") === null;
      });
      assert.equal(new URL(page.url()).searchParams.get("alertpages"), null, "clearing alert filters on the first page must not write alertpages");
      alertExportFailOnce = true;
      await historySection.getByRole("button", { name: "导出全部 CSV", exact: true }).click();
      await historySection.locator(".bulk-export-error").waitFor();
      assert.ok((await historySection.locator(".bulk-export-error").innerText()).includes("导出失败"), "failed server CSV export must show an inline error");
      assert.equal(await historySection.locator(".bulk-export-status").count(), 0, "failed server CSV export must clear progress state");
      const retryCsvDownload = page.waitForEvent("download");
      await historySection.getByRole("button", { name: "重试导出", exact: true }).click();
      const retryCsv = await retryCsvDownload;
      const retryCsvText = await fs.readFile(await retryCsv.path(), "utf8");
      assert.ok(retryCsvText.includes("DEAD_LETTERS") && retryCsvText.includes("QUEUE_AGE"), "retry after export failure must export all rows");
      assert.equal(await historySection.locator(".bulk-export-error").count(), 0, "successful retry must clear the export error");
      let canceledExportDownloaded = false;
      const onUnexpectedDownload = () => { canceledExportDownloaded = true; };
      page.once("download", onUnexpectedDownload);
      alertExportDelayBefore = "200";
      await historySection.getByRole("button", { name: "导出全部 CSV", exact: true }).click();
      await page.waitForFunction(() => {
        const status = document.querySelector(".alert-history .bulk-export-status");
        return Boolean(status && status.textContent && status.textContent.includes("第 1 批"));
      });
      assert.ok((await historySection.locator(".bulk-export-status").innerText()).includes("已导出 2 条"), "server CSV export must expose batch progress while continuing");
      await historySection.getByRole("button", { name: "取消导出", exact: true }).click();
      await page.getByText("已取消导出", { exact: true }).waitFor();
      await page.waitForFunction(() => !document.querySelector(".alert-history .bulk-export-status"));
      assert.equal(await historySection.locator(".bulk-export-error").count(), 0, "canceling export must not show a failure banner");
      assert.equal(canceledExportDownloaded, false, "canceling export must not trigger a download");
      page.off("download", onUnexpectedDownload);
      const exportQueriesBeforeAll = alertDeliveryExportQueries.length;
      const exportAcceptsBeforeAll = alertDeliveryExportAccepts.length;
      const allCsvDownload = page.waitForEvent("download");
      await historySection.getByRole("button", { name: "导出全部 CSV", exact: true }).click();
      const allCsv = await allCsvDownload;
      assert.match(allCsv.suggestedFilename(), /^alert-history-all-\d{8}-\d{4}\.csv$/, "server CSV export filename must include a timestamp");
      const allCsvText = await fs.readFile(await allCsv.path(), "utf8");
      assert.ok(allCsvText.startsWith("\uFEFF时间,告警码"), "server CSV export must use a UTF-8 BOM and stable header");
      assert.ok(allCsvText.includes("DELIVERY_HTTP_503"), "server CSV export must include events beyond the loaded pages");
      assert.ok(allCsvText.includes("QUEUE_AGE") && allCsvText.includes("DEAD_LETTERS"), "server CSV export must include all matching events");
      const allExportQueries = alertDeliveryExportQueries.slice(exportQueriesBeforeAll);
      const allExportAccepts = alertDeliveryExportAccepts.slice(exportAcceptsBeforeAll);
      assert.ok(allExportAccepts.length > 0 && allExportAccepts.every(accept => accept.includes("text/csv")), "server CSV export must request raw text/csv with JSON fallback");
      assert.equal(allExportQueries[0], "", "first server CSV export chunk without filters must not send filter params");
      assert.ok(allExportQueries.some(query => query.includes("before=200")), "server CSV export must continue with the row cursor");
      assert.equal(allCsvText.split("\uFEFF").length - 1, 1, "merged server CSV export must contain one BOM");
      assert.equal((allCsvText.match(/时间,告警码/g) || []).length, 1, "merged server CSV export must contain one header");
      assert.equal(allCsvText.trimEnd().split("\r\n").length, 4, "merged server CSV export must contain header and all events without duplicates");
      await historySection.getByRole("button", { name: "加载更多历史事件", exact: true }).click();
      await page.waitForFunction(() => document.querySelectorAll(".alert-history-event").length === 3);
      await page.waitForFunction(() => new URL(location.href).searchParams.get("alertpages") === "2");
      assert.ok(alertDeliveryQueries.some(query => query.includes("before=200")), "loading more alert history must request the next page with a cursor");
      const alertQueriesBeforeReload = alertDeliveryQueries.length;
      await page.reload();
      const alertPagesToken = page.locator("input[type=password]");
      await alertPagesToken.waitFor();
      await alertPagesToken.fill(users.sales);
      await page.getByText("连接测试服务").click();
      await historySection.waitFor();
      await page.waitForFunction(() => document.querySelectorAll(".alert-history-event").length === 3);
      assert.equal(new URL(page.url()).searchParams.get("alertpages"), "2", "loaded alert history pages must restore from the URL after reload");
      assert.equal(await historySection.locator(".alert-history-event").count(), 3, "restored alert history pages must include both pages");
      const restoredAlertQueries = alertDeliveryQueries.slice(alertQueriesBeforeReload);
      assert.ok(restoredAlertQueries.some(query => !query.includes("before=") && query.includes("limit=50")), "alert history page restore must fetch the first page");
      assert.ok(restoredAlertQueries.some(query => query.includes("before=200")), "alert history page restore must fetch the next page with the saved cursor");
      assert.equal(new URL(page.url()).searchParams.get("outboxpages"), "2", "alert history reload must preserve outbox page state");
      const fullCsvDownload = page.waitForEvent("download");
      await historySection.getByRole("button", { name: "导出 CSV", exact: true }).click();
      const fullCsv = await fullCsvDownload;
      assert.match(fullCsv.suggestedFilename(), /^alert-history-\d{8}-\d{4}\.csv$/, "CSV filename must include a timestamp");
      const fullCsvText = await fs.readFile(await fullCsv.path(), "utf8");
      assert.ok(fullCsvText.startsWith("\uFEFF时间,告警码"), "CSV export must use a UTF-8 BOM and stable header");
      assert.ok(fullCsvText.includes("DEAD_LETTERS") && fullCsvText.includes("DELIVERY_EXHAUSTED") && fullCsvText.includes("DELIVERY_HTTP_503") && fullCsvText.includes("QUEUE_AGE"), "CSV export must include loaded pages and failure codes");
      await historySection.getByLabel("按投递事件筛选").selectOption("notified");
      await page.waitForFunction(() => document.querySelectorAll(".alert-history-event").length === 1);
      await page.waitForFunction(() => {
        const params = new URL(location.href).searchParams;
        return params.get("alertevent") === "notified" && params.get("alertpages") === null;
      });
      await historySection.getByRole("button", { name: "清除筛选", exact: true }).click();
      await page.waitForFunction(() => document.querySelectorAll(".alert-history-event").length === 2);
      await page.waitForFunction(() => {
        const params = new URL(location.href).searchParams;
        return params.get("alertevent") === null && params.get("alertpages") === null;
      });
      await historySection.getByLabel("起始日期（UTC）").fill("2030-01-01");
      await historySection.getByText("当前筛选条件下没有匹配的投递事件。", { exact: true }).waitFor();
      assert.ok(alertDeliveryQueries.some(query => query.includes("from=2030-01-01")), "alert date from filter must be sent to the alert history API");
      await page.waitForFunction(() => new URL(location.href).searchParams.get("alertfrom") === "2030-01-01");
      await historySection.getByLabel("结束日期（UTC）").fill("2030-01-01");
      await page.waitForFunction(() => new URL(location.href).searchParams.get("alertto") === "2030-01-01");
      assert.ok(alertDeliveryQueries.some(query => query.includes("from=2030-01-01") && query.includes("to=2030-01-01")), "alert date range must be sent to the alert history API");
      assert.equal(await historySection.getByLabel("起始日期（UTC）").inputValue(), "2030-01-01", "alert from date filter must reflect the selected UTC date");
      assert.equal(await historySection.getByLabel("结束日期（UTC）").inputValue(), "2030-01-01", "alert to date filter must reflect the selected UTC date");
      await historySection.getByRole("button", { name: "清除筛选", exact: true }).click();
      await page.waitForFunction(() => document.querySelectorAll(".alert-history-event").length === 2);
      await page.waitForFunction(() => {
        const params = new URL(location.href).searchParams;
        return params.get("alertfrom") === null && params.get("alertto") === null;
      });
      assert.equal(await historySection.getByLabel("起始日期（UTC）").inputValue(), "", "clearing filters must reset the alert from date");
      assert.equal(await historySection.getByLabel("结束日期（UTC）").inputValue(), "", "clearing filters must reset the alert to date");
      assert.ok((await deliveryDetail.innerText()).includes("达到最大重试次数"));
      await deliveryDetail.getByRole("button", { name: "重新通知", exact: true }).click();
      const alertDialog = page.getByRole("dialog", { name: "重新通知告警", exact: true });
      await alertDialog.waitFor();
      await alertDialog.getByRole("button", { name: "重新通知告警", exact: true }).click();
      await page.getByText("告警投递已重新入队", { exact: true }).waitFor();
      assert.equal(alertRetryCount, 1);
      await deliveryDetail.getByText("待投递", { exact: true }).first().waitFor();
      if (process.env.SHOT_DIR) await page.screenshot({ path: process.env.SHOT_DIR + "/monitor-alerts-" + width + ".png" });
      await page.unroute("**/api/v1/metrics");
      const outboxPanel = page.locator(".outbox-panel");
      await outboxPanel.getByRole("button", { name: "死信", exact: true }).click();
      await outboxPanel.locator(".outbox-item").waitFor();
      assert.ok((await outboxPanel.locator(".outbox-summary").innerText()).includes("死信 2"));
      assert.ok((await outboxPanel.locator(".outbox-item").innerText()).includes("outbox.qa_dead"));
      await outboxPanel.getByRole("button", { name: "重放死信", exact: true }).click();
      const retryDialog = page.getByRole("dialog", { name: "重放死信", exact: true });
      await retryDialog.waitFor();
      await retryDialog.getByRole("button", { name: "重放死信", exact: true }).click();
      await page.getByText("死信已重新入队", { exact: true }).waitFor();
      await outboxPanel.getByText("暂无死信", { exact: true }).waitFor();
      assert.equal(outboxRetryCount, 1);
      await outboxPanel.getByRole("button", { name: "已投递", exact: true }).click();
      await outboxPanel.getByText("暂无已投递事件", { exact: true }).waitFor();
      assert.ok(outboxStatuses.includes("delivered"));
      await page.unroute("**/api/v1/outbox**");
      await page.unroute("**/api/v1/alerts/deliveries**");
      await openNavigation();
      await page.getByRole("button", { name: "审计中心", exact: true }).click();
      await page.waitForFunction(() => {
        const params = new URL(location.href).searchParams;
        return params.get("outbox") === null && params.get("outboxpages") === null;
      });
      const integrityPanel = page.locator(".integrity-panel");
      await integrityPanel.getByText("校验通过", { exact: true }).waitFor();
      assert.ok((await integrityPanel.locator(".integrity-grid").innerText()).includes("已封链条目"));
      await page.route("**/api/v1/audit/integrity", route => route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ format: "moonbridge-audit-chain-report/1", verify: "FAIL", entries: 3, checked: 3, events: 4, unsealed: 1, lastHash: "qa-hash", error: "AUDIT_ENTRY_TAMPERED", failedChainSeq: "2", complete: false }),
      }));
      await integrityPanel.getByRole("button", { name: "重新校验", exact: true }).click();
      await integrityPanel.getByText("校验失败", { exact: true }).waitFor();
      await integrityPanel.getByText(/错误码 AUDIT_ENTRY_TAMPERED/).waitFor();
      await page.unroute("**/api/v1/audit/integrity");
      const auditPanel = page.locator(".audit-panel");
      const auditFilters = auditPanel.locator(".audit-filters");
      await auditFilters.getByLabel("动作前缀").fill("audit.");
      await auditFilters.getByRole("button", { name: "查询", exact: true }).click();
      await page.waitForFunction(() => new URL(location.href).searchParams.get("auditaction") === "audit.");
      assert.ok(auditQueries.some(query => query.includes("action=audit.")), "audit filter query must be sent to the audit API");
      await auditPanel.locator(".audit-item").first().waitFor();
      assert.ok((await auditPanel.locator(".audit-list").innerText()).includes("audit."), "audit action filter must show matching audit events");
      await auditFilters.getByLabel("操作账号").fill("draft-not-applied");
      assert.equal(new URL(page.url()).searchParams.get("auditactor"), null, "unsubmitted audit draft must not be written to the URL");
      await auditFilters.getByLabel("操作账号").fill("");
      const auditBeforeReload = auditQueries.length;
      await page.reload();
      const auditToken = page.locator("input[type=password]");
      await auditToken.waitFor();
      await auditToken.fill(users.sales);
      await page.getByText("连接测试服务").click();
      const restoredAuditPanel = page.locator(".audit-panel");
      await restoredAuditPanel.locator(".audit-item").first().waitFor();
      assert.equal(await restoredAuditPanel.locator(".audit-filters").getByLabel("动作前缀").inputValue(), "audit.", "audit action filter must restore from the URL after reload");
      assert.equal(new URL(page.url()).searchParams.get("tab"), "审计中心", "audit deep link tab must restore after reload");
      assert.ok(auditQueries.slice(auditBeforeReload).some(query => query.includes("action=audit.")), "restored audit filter must be sent to the audit API after reload");
      const auditMockEvents = [
        { seq: 9001, at: "2026-12-23T00:00:00Z", actor: "qa", ref: "audit-ref-1", action: "audit.page_one", details: "=cmd|' /C calc'!A0" },
        { seq: 9002, at: "2026-12-23T00:00:01Z", actor: "qa", ref: "audit-ref-1", action: "audit.page_one", details: { nested: "x,y" } },
      ];
      const auditMockPage2 = [
        { seq: 9000, at: "2026-12-22T23:59:59Z", actor: "qa", ref: "audit-ref-2", action: "audit.page_two", details: "plain" },
      ];
      const auditMockQueries = [];
      await page.route("**/api/v1/audit/events**", route => {
        const url = new URL(route.request().url());
        auditMockQueries.push(url.search);
        const before = url.searchParams.get("before") || "";
        if (!before) {
          return route.fulfill({
            status: 200,
            contentType: "application/json",
            body: JSON.stringify({ events: auditMockEvents, nextCursor: "audit-page-2", hasMore: true, limit: 50 }),
          });
        }
        if (before === "audit-page-2") {
          return route.fulfill({
            status: 200,
            contentType: "application/json",
            body: JSON.stringify({ events: auditMockPage2, nextCursor: "", hasMore: false, limit: 50 }),
          });
        }
        return route.fulfill({ status: 400, contentType: "application/json", body: JSON.stringify({ code: "AUDIT_QUERY_INVALID" }) });
      });
      const auditExportQueries = [];
      const auditExportAccepts = [];
      let auditExportFailOnce = false;
      await page.route("**/api/v1/audit/events/export**", route => {
        const url = new URL(route.request().url());
        auditExportQueries.push(url.search);
        auditExportAccepts.push(route.request().headers()["accept"] || "");
        if (auditExportFailOnce) {
          auditExportFailOnce = false;
          return route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ code: "AUDIT_EXPORT_FAILED", traceId: "qa-audit-export-retry" }) });
        }
        const before = url.searchParams.get("before") || "";
        const exportPages = {
          "": [
            { seq: 9102, at: "2026-12-23T00:00:02Z", actor: "qa", ref: "audit-export-1", action: "audit.export_one", details: "=cmd|' /C calc'!A0" },
            { seq: 9101, at: "2026-12-23T00:00:01Z", actor: "qa", ref: "audit-export-1", action: "audit.export_one", details: { nested: "x,y" } },
          ],
          "9101": [
            { seq: 9100, at: "2026-12-23T00:00:00Z", actor: "qa", ref: "audit-export-2", action: "audit.export_two", details: "plain" },
          ],
        };
        const chunk = exportPages[before] || [];
        const nextCursor = before === "" ? "9101" : "";
        const csvCell = value => {
          let text = value === null || value === undefined ? "" : String(value);
          if (/^[=+\-@\t\r]/.test(text)) text = "'" + text;
          return /[",\r\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
        };
        const csvLine = item => [item.seq, item.at, item.action, item.actor, item.ref, typeof item.details === "string" ? item.details : JSON.stringify(item.details)].map(csvCell).join(",");
        const csv = "\uFEFF序号,时间,动作,操作账号,关联资源,详情\r\n" + (chunk.length ? chunk.map(csvLine).join("\r\n") + "\r\n" : "");
        return route.fulfill({
          status: 200,
          contentType: "application/json",
          body: JSON.stringify({ csv, rowCount: chunk.length, maxRows: 5000, limit: 5000, nextCursor, hasMore: Boolean(nextCursor), truncated: false, filters: { action: url.searchParams.get("action") || "", actor: url.searchParams.get("actor") || "", ref: url.searchParams.get("ref") || "", from: url.searchParams.get("from") || "", to: url.searchParams.get("to") || "" } }),
        });
      });
      const auditDateFilters = restoredAuditPanel.locator(".audit-filters");
      await auditDateFilters.getByLabel("起始日期（UTC）").fill("2026-12-01");
      await auditDateFilters.getByLabel("结束日期（UTC）").fill("2026-12-23");
      await auditDateFilters.getByRole("button", { name: "查询", exact: true }).click();
      await page.waitForFunction(() => {
        const params = new URL(location.href).searchParams;
        return params.get("auditfrom") === "2026-12-01" && params.get("auditto") === "2026-12-23";
      });
      assert.ok(auditMockQueries.some(query => query.includes("from=2026-12-01") && query.includes("to=2026-12-23")), "audit date range filter must be sent to the audit API");
      await restoredAuditPanel.locator(".audit-item").filter({ hasText: "audit.page_one" }).first().waitFor();
      await page.waitForFunction(() => document.querySelectorAll(".audit-item").length === 2);
      assert.equal(new URL(page.url()).searchParams.get("auditpages"), null, "first audit page must not write auditpages");
      await restoredAuditPanel.getByRole("button", { name: "加载更多", exact: true }).click();
      await restoredAuditPanel.locator(".audit-item").filter({ hasText: "audit.page_two" }).first().waitFor();
      await page.waitForFunction(() => document.querySelectorAll(".audit-item").length === 3);
      await page.waitForFunction(() => new URL(location.href).searchParams.get("auditpages") === "2");
      assert.equal(auditMockQueries.length, 2, "loading more must request the second audit page with a cursor");
      assert.ok(auditMockQueries[1].includes("before=audit-page-2"), "second audit page request must carry the next cursor");
      assert.ok((await restoredAuditPanel.locator(".audit-list").innerText()).includes("audit.page_two"), "loaded audit pages must include the second page");
      const auditCsvDownload = page.waitForEvent("download");
      await restoredAuditPanel.getByRole("button", { name: "导出 CSV", exact: true }).click();
      const auditCsv = await auditCsvDownload;
      assert.match(auditCsv.suggestedFilename(), /^audit-events-\d{8}-\d{4}-audit-2026-12-01-2026-12-23\.csv$/, "audit CSV filename must include a timestamp and sanitized date/filter");
      const auditCsvText = await fs.readFile(await auditCsv.path(), "utf8");
      assert.ok(auditCsvText.startsWith("\uFEFF序号,时间,动作,操作账号,关联资源,详情"), "audit CSV must use a UTF-8 BOM and stable header");
      assert.ok(auditCsvText.includes("'=cmd|"), "audit CSV must neutralize spreadsheet formula injection");
      assert.ok(auditCsvText.includes('"{""nested"":""x,y""}"'), "audit CSV must quote nested JSON details");
      assert.ok(auditCsvText.includes("audit.page_two"), "audit CSV must include all loaded pages");
      const auditAllCsvDownload = page.waitForEvent("download");
      await restoredAuditPanel.getByRole("button", { name: "导出全部 CSV", exact: true }).click();
      const auditAllCsv = await auditAllCsvDownload;
      assert.match(auditAllCsv.suggestedFilename(), /^audit-events-all-\d{8}-\d{4}-audit-2026-12-01-2026-12-23\.csv$/, "audit full CSV filename must include a timestamp and sanitized date/filter");
      const auditAllCsvText = await fs.readFile(await auditAllCsv.path(), "utf8");
      assert.equal((auditAllCsvText.match(/\uFEFF/g) || []).length, 1, "audit full CSV must keep a single BOM");
      assert.equal((auditAllCsvText.match(/序号,时间,动作,操作账号,关联资源,详情/g) || []).length, 1, "audit full CSV must keep a single header");
      assert.equal(auditExportQueries.length, 2, "audit full CSV must continue with the returned cursor");
      assert.ok(auditExportAccepts.length === 2 && auditExportAccepts.every(accept => accept.includes("text/csv")), "audit CSV export must request raw text/csv with JSON fallback");
      assert.ok(auditExportQueries[0].includes("action=audit.") && auditExportQueries[0].includes("from=2026-12-01") && auditExportQueries[0].includes("to=2026-12-23"), "audit full CSV must carry the applied date/filter");
      assert.ok(auditExportQueries[1].includes("before=9101"), "audit full CSV second batch must carry the cursor");
      assert.ok(auditAllCsvText.includes("audit.export_one") && auditAllCsvText.includes("audit.export_two"), "audit full CSV must merge every batch");
      assert.ok(auditAllCsvText.includes("'=cmd|"), "audit full CSV must neutralize spreadsheet formula injection");
      assert.ok(auditAllCsvText.includes('"{""nested"":""x,y""}"'), "audit full CSV must quote nested JSON details");
      assert.equal(auditAllCsvText.includes("audit.page_two"), false, "audit full CSV must not include rows from the list mock");
      auditExportFailOnce = true;
      const auditRetryQueriesBefore = auditExportQueries.length;
      await restoredAuditPanel.getByRole("button", { name: "导出全部 CSV", exact: true }).click();
      await restoredAuditPanel.locator(".bulk-export-error").waitFor();
      const auditRetryDownload = page.waitForEvent("download");
      await restoredAuditPanel.getByRole("button", { name: "重试导出", exact: true }).click();
      const auditRetryCsv = await auditRetryDownload;
      const auditRetryText = await fs.readFile(await auditRetryCsv.path(), "utf8");
      assert.ok(auditRetryText.includes("audit.export_one") && auditRetryText.includes("audit.export_two"), "audit export retry must merge all batches");
      assert.equal(await restoredAuditPanel.locator(".bulk-export-error").count(), 0, "successful audit export retry must clear the failure banner");
      assert.equal(auditExportQueries.slice(auditRetryQueriesBefore).length, 3, "audit export retry must issue the failed attempt plus two continuation batches");
      await page.unroute("**/api/v1/audit/events/export**");
      const auditMockBeforeReload = auditMockQueries.length;
      await page.reload();
      const auditPageToken = page.locator("input[type=password]");
      await auditPageToken.waitFor();
      await auditPageToken.fill(users.sales);
      await page.getByText("连接测试服务").click();
      const pagedAuditPanel = page.locator(".audit-panel");
      await pagedAuditPanel.locator(".audit-item").filter({ hasText: "audit.page_two" }).first().waitFor();
      await page.waitForFunction(() => document.querySelectorAll(".audit-item").length === 3);
      assert.equal(new URL(page.url()).searchParams.get("auditpages"), "2", "audit loaded pages must restore from the URL after reload");
      assert.equal(await pagedAuditPanel.locator(".audit-filters").getByLabel("动作前缀").inputValue(), "audit.", "audit filter must remain after page restore");
      assert.equal(await pagedAuditPanel.locator(".audit-filters").getByLabel("起始日期（UTC）").inputValue(), "2026-12-01", "audit from date must restore from the URL after reload");
      assert.equal(await pagedAuditPanel.locator(".audit-filters").getByLabel("结束日期（UTC）").inputValue(), "2026-12-23", "audit to date must restore from the URL after reload");
      const restoredAuditQueries = auditMockQueries.slice(auditMockBeforeReload);
      assert.ok(restoredAuditQueries.some(query => query.includes("action=audit.") && query.includes("from=2026-12-01") && query.includes("to=2026-12-23") && !query.includes("before=")), "audit restore must fetch the first page with date filters");
      assert.ok(restoredAuditQueries.some(query => query.includes("before=audit-page-2") && query.includes("from=2026-12-01") && query.includes("to=2026-12-23")), "audit restore must fetch the second page using the saved page count");
      await page.unroute("**/api/v1/audit/events**");
      assert.deepEqual(errs, []);
      if (process.env.SHOT_DIR)
        await page.screenshot({
          path: process.env.SHOT_DIR + "/console-" + width + ".png",
        });
      console.log("Web passed", width);
      await page.close();
    }
  } finally {
    await browser?.close();
    await ui.close();
  }
}
