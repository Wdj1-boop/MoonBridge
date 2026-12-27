// Browser smoke test for the Report Center against the running local demo.
// Usage: node apps/console/report-browser-smoke.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { randomUUID } from "node:crypto";
import { chromium } from "playwright";

// The seeded demo has no notifications, and schedules only fire through the worker,
// so the notification panel would otherwise render an empty table and its wired
// actions would stay untested. When run under report-ci.mjs the isolated
// PostgreSQL port and password are available, so we seed one notification row and
// drive the real buttons instead of only asserting the empty caption.
async function isolatedDb() {
  const root = (process.env.MB_LOCAL_ROOT || "").trim();
  const port = Number(process.env.MB_LOCAL_PG_PORT || 0);
  if (!root || !port) return null;
  const dbpass = path.join(root, "dbpass");
  if (!fs.existsSync(dbpass)) return null;
  const { default: pg } = await import("pg");
  const client = new pg.Client({ host: "127.0.0.1", port, database: "moonbridge_local", user: "mbtest", password: fs.readFileSync(dbpass, "utf8").trim(), ssl: false });
  await client.connect();
  return client;
}

const base = (process.env.MB_REPORT_BASE || "http://127.0.0.1:3210").replace(/\/$/, "");
const password = process.env.MB_LOCAL_PASSWORD || "Demo@12345";
const chrome = process.env.CHROME_PATH || (process.platform === "win32" ? "C:/Program Files/Google/Chrome/Application/chrome.exe" : "");
const screenshotDir = process.env.MB_REPORT_SCREENSHOT_DIR || "";
if (screenshotDir) fs.mkdirSync(screenshotDir, { recursive: true });
const shot = async (target, name, options = {}) => {
  if (screenshotDir) await target.screenshot({ path: path.join(screenshotDir, name), ...options });
};

const browser = await chromium.launch({ executablePath: chrome && fs.existsSync(chrome) ? chrome : undefined, headless: true });
const context = await browser.newContext({ viewport: { width: 1440, height: 1000 }, acceptDownloads: true });
const page = await context.newPage();
const workspaceAssets = [];
page.on("request", request => {
  const url = request.url();
  if (/\/(ReportCenter|enterprise|InnovationPage)(?:-[A-Za-z0-9_-]+)?\.(?:js|css|tsx)(?:\?|$)/.test(url)) {
    workspaceAssets.push(url);
  }
});
const pageErrors = [];
page.on("pageerror", error => pageErrors.push(error.message));
page.on("console", message => {
  if (message.type() === "error") pageErrors.push(message.text());
});

try {
  await page.goto(base, { waitUntil: "networkidle" });
  await page.locator('input[name="username"]').fill("sales");
  await page.locator("#password").fill(password);
  await page.locator('button[type="submit"]').click();
  await page.getByRole("button", { name: /报表中心/ }).first().waitFor({ timeout: 20000 });
  assert.deepEqual(workspaceAssets, [], "default workspace must not eager-load report, enterprise or innovation assets");
  await page.getByRole("button", { name: /报表中心/ }).first().click();
  await page.getByRole("heading", { name: "报表中心" }).waitFor({ timeout: 15000 });
  assert.ok(
    workspaceAssets.some(url => url.includes("ReportCenter") && /\.(?:js|tsx)(?:\?|$)/.test(url)),
    "report workspace must load its deferred JavaScript chunk",
  );
  await page.getByRole("tab", { name: /报表工作台/ }).waitFor();
  await page.locator(".report-kpi-card").first().waitFor({ timeout: 45000 });

  const withTimeout = (promise, message, timeoutMs = 10000) => Promise.race([
    promise,
    new Promise((_, reject) => setTimeout(() => reject(Error(message)), timeoutMs)),
  ]);
  const reportRunsTotal = () => page.evaluate(async () => {
    const token = sessionStorage.getItem("moonbridge.native.local") || "";
    const department = sessionStorage.getItem("moonbridge.native.department") || "";
    const response = await fetch("/api/v1/reports/runs?page=1&pageSize=1", {
      headers: { Authorization: "Bearer " + token, "X-MoonBridge-Department": department },
    });
    if (!response.ok) throw Error("failed to read report runs: " + response.status);
    const data = await response.json();
    return Number(data.total ?? (data.items || []).length);
  });
  const runsBefore = await reportRunsTotal();
  const seenKeys = [];
  const seenRunIds = [];
  const completions = [];
  let generationCalls = 0;
  let releaseFirst;
  const firstGate = new Promise(resolve => { releaseFirst = resolve; });
  let firstSeenResolve;
  const firstSeen = new Promise(resolve => { firstSeenResolve = resolve; });
  let secondSeenResolve;
  const secondSeen = new Promise(resolve => { secondSeenResolve = resolve; });
  const generationRoute = async route => {
    generationCalls += 1;
    const call = generationCalls;
    seenKeys.push(route.request().headers()["idempotency-key"] || "");
    let complete;
    completions.push(new Promise(resolve => { complete = resolve; }));
    try {
      if (call === 1) firstSeenResolve();
      if (call === 2) {
        secondSeenResolve();
        releaseFirst();
      }
      const response = await route.fetch();
      const payload = await response.json();
      if (payload.runId) seenRunIds.push(payload.runId);
      if (call === 1) await firstGate;
      await route.fulfill({ response, json: payload });
    } finally {
      complete();
    }
  };
  await page.route("**/api/v1/reports/assistant:generate", generationRoute);
  await page.locator("#report-question").fill("统计我今年每月开了多少单，按客户排名，展示趋势图和明细表");
  await page.getByRole("button", { name: "生成报表", exact: true }).click();
  await withTimeout(firstSeen, "first report generation request was not issued");
  // Pin the client-side guard itself: while a submission is in flight the button
  // must be disabled, otherwise duplicate submits would reach the network at all.
  assert.equal(
    await page.evaluate(() => {
      const button = document.querySelector(".report-generate-button");
      return button instanceof HTMLButtonElement ? button.disabled : null;
    }),
    true,
    "the generate button must be disabled while a report submission is in flight",
  );
  // The in-flight guard legitimately disables this button, and React drops clicks
  // dispatched at a disabled element, so a raw DOM click cannot exercise the
  // duplicate-submit path. Invoke the handler React attached to the button instead:
  // that is the same callback a second real submit would run, and it keeps the
  // regression honest about both the client guard and server-side idempotency.
  await page.evaluate(() => {
    const button = document.querySelector(".report-generate-button");
    if (!(button instanceof HTMLButtonElement)) throw Error("generate button not found");
    const propsKey = Object.keys(button).find(key => key.startsWith("__reactProps$"));
    const props = propsKey ? button[propsKey] : undefined;
    if (!props || typeof props.onClick !== "function") throw Error("generate button exposes no click handler");
    props.onClick();
  });
  await withTimeout(secondSeen, "duplicate report generation request was not issued");
  await withTimeout(Promise.all(completions), "report generation requests did not complete", 45000);
  await page.unroute("**/api/v1/reports/assistant:generate", generationRoute);
  assert.equal(generationCalls, 2, "duplicate clicks must issue two concurrent requests for this regression");
  assert.ok(seenKeys[0], "report generation request must carry an Idempotency-Key");
  assert.equal(new Set(seenKeys).size, 1, "duplicate submissions in one logical action must reuse the same Idempotency-Key: " + seenKeys.join(","));
  assert.equal(new Set(seenRunIds).size, 1, "duplicate submissions must resolve to one report run: " + seenRunIds.join(","));
  const runsAfter = await reportRunsTotal();
  assert.equal(runsAfter - runsBefore, 1, "duplicate submissions must create exactly one report run");
  await page.locator('.report-viewer[aria-busy="false"] .report-evidence').waitFor({ timeout: 45000 });
  const kpiText = await page.locator(".report-kpi-grid").innerText();
  assert.ok(kpiText.includes("订单量"), "KPI should include order_count label: " + kpiText);
  assert.ok(kpiText.includes("3"), "KPI should show 3 valid orders for the current year: " + kpiText);
  assert.ok((await page.locator(".report-chart-card svg").count()) >= 2, "LINE and BAR charts should render as SVG");
  assert.ok((await page.locator(".report-table").count()) >= 1, "detail table should render");
  assert.ok((await page.locator(".report-evidence").count()) >= 1, "evidence panel should render");
  await page.getByRole("button", { name: "配置报表", exact: true }).click();
  const configText = await page.locator(".report-config").innerText();
  assert.ok(configText.includes("指标") && configText.includes("维度") && configText.includes("筛选条件"));
  assert.equal(await page.locator(".report-config .report-spec-preview").count(), 0, "JSON must not be part of the visual configuration panel");
  await page.getByRole("button", { name: "收起配置", exact: true }).click();

  const [download] = await Promise.all([
    page.waitForEvent("download", { timeout: 20000 }),
    page.locator(".report-viewer-actions").getByRole("button", { name: /导出 CSV/ }).click(),
  ]);
  const csvFilename = download.suggestedFilename();
  assert.match(csvFilename, /^report-.+\.csv$/);
  const csv = fs.readFileSync(await download.path(), "utf8");
  assert.ok(csv.includes("报表名称") && csv.includes("订单量") && csv.includes("C-102"));
  assert.ok(csv.includes("部分成功说明"));
  for (const [type, signature] of [["XLSX", "PK\u0003\u0004"], ["PDF", "%PDF-"]]) {
    const [file] = await Promise.all([
      page.waitForEvent("download", { timeout: 20000 }),
      page.locator(".report-viewer-actions").getByRole("button", { name: new RegExp(`导出 ${type}`) }).click(),
    ]);
    const bytes = fs.readFileSync(await file.path());
    assert.equal(bytes.subarray(0, signature.length).toString("ascii"), signature, `${type} binary signature should be valid`);
    assert.match(file.suggestedFilename(), new RegExp(`report-.+\\.${type.toLowerCase()}$`));
  }

  const sidebar = page.locator(".report-template-sidebar");
  await sidebar.getByLabel("搜索模板").fill("部门月度经营分析");
  const systemCard = sidebar.locator(".report-template-card").filter({ hasText: "部门月度经营分析" }).first();
  await systemCard.waitFor();
  await systemCard.getByRole("button", { name: /使用/ }).click();
  await page.waitForTimeout(700);
  await page.locator(".report-viewer .report-kpi-grid").waitFor({ timeout: 45000 });

  await page.getByRole("tab", { name: /模板管理/ }).click();
  await page.getByRole("heading", { name: "模板管理" }).waitFor();
  assert.ok((await page.locator(".report-template-card").count()) >= 2);

  await page.getByRole("tab", { name: /我的报表/ }).click();
  await page.getByRole("heading", { name: "我的报表" }).waitFor();

  await page.getByRole("tab", { name: /生成与导出记录/ }).click();
  await page.getByRole("heading", { name: "报表运行记录" }).waitFor();
  await page.locator(".report-history-table").waitFor();
  const historyText = await page.locator(".report-history-table").innerText();
  assert.ok(historyText.includes("已完成") || historyText.includes("成功"));
  await page.getByRole("tab", { name: /^通知/ }).click();
  await page.getByText("报表通知与订阅", { exact: true }).waitFor();

  // Exercise the notification actions, which had no handler wired at all: mark-read
  // and subscription toggle. The seeded demo has no notifications and schedules only
  // fire through the worker, so seed one row against a run the signed-in user already
  // owns. The panel refetches when the top-level tab changes, so bouncing to the
  // workbench and back reloads it without a full page reload.
  const seedDb = await isolatedDb();
  if (seedDb) {
    const seededRun = await seedDb.query(
      `select b.id as binding, r.id as run_id, r.requested_by as recipient, r.department
         from bridge.report_runs r
         join bridge.bindings b on b.id=r.binding and b.subject=r.requested_by
        where r.requested_by='sales' and r.department='sales-east'
        order by r.created_at desc limit 1`,
    );
    if (seededRun.rows.length) {
      const runRow = seededRun.rows[0];
      const seededSchedule = randomUUID();
      await seedDb.query(
        // enabled=false keeps the worker scheduler from claiming this fixture row
        // and creating extra runs while the rest of the acceptance is running.
        "insert into bridge.report_schedules(id,name,kind,owner,department,recipients,created_by,enabled,next_run_at) " +
        "values ($1::uuid,'browser smoke schedule','SCHEDULE',$2,$3,'[]'::jsonb,$2,false,now()+interval '1 year')",
        [seededSchedule, runRow.recipient, runRow.department],
      );
      await seedDb.query(
        "insert into bridge.report_notifications(schedule_id,run_id,recipient,binding,department,kind,title,content,payload,status) " +
        "values ($1::uuid,$2::uuid,$3,$4::uuid,$5,'SCHEDULE','browser smoke notification','verifies notification actions',$6::jsonb,'UNREAD')",
        [seededSchedule, runRow.run_id, runRow.recipient, runRow.binding, runRow.department,
         JSON.stringify({ browserSmokeSeeded: true })],
      );
      await seedDb.query(
        "insert into bridge.report_notifications(schedule_id,run_id,recipient,binding,department,kind,title,content,payload,status) " +
        "values ($1::uuid,$2::uuid,$3,$4::uuid,$5,'ANOMALY','browser smoke notification batch','verifies read-all action',$6::jsonb,'UNREAD')",
        [seededSchedule, runRow.run_id, runRow.recipient, runRow.binding, runRow.department,
         JSON.stringify({ browserSmokeSeeded: true })],
      );
      try {
        await page.getByRole("tab", { name: /报表工作台/ }).click();
        await page.getByRole("tab", { name: /生成与导出记录/ }).click();
        await page.getByRole("tab", { name: /^通知/ }).click();
        const seededRow = page.locator("tr", { hasText: "browser smoke notification" }).first();
        await seededRow.waitFor({ timeout: 20000 });
        assert.equal(
          await seededRow.getByRole("button", { name: "标记已读" }).count(),
          1,
          "an unread notification must offer the mark-read action",
        );
        assert.equal(
          await seededRow.getByRole("button", { name: "取消订阅" }).count(),
          1,
          "a notification bound to a schedule must offer the subscription toggle",
        );
        await seededRow.getByRole("button", { name: "取消订阅" }).click();
        await page.getByText("已取消该定时任务的订阅", { exact: true }).waitFor({ timeout: 20000 });
        await seededRow.getByRole("button", { name: "恢复订阅" }).waitFor({ timeout: 20000 });
        await seededRow.getByRole("button", { name: "标记已读" }).click();
        await page.getByText("通知已标记为已读", { exact: true }).waitFor({ timeout: 20000 });
        assert.equal(
          await seededRow.getByRole("button", { name: "标记已读" }).count(),
          0,
          "a read notification must stop offering mark-read",
        );
        const batchRow = page.locator("tr", { hasText: "browser smoke notification batch" }).first();
        await page.getByRole("button", { name: "全部已读", exact: true }).click();
        await page.getByText(/条通知标记为已读/).waitFor({ timeout: 20000 });
        assert.equal(await batchRow.getByRole("button", { name: "标记已读" }).count(), 0, "read-all must mark the remaining row");
        assert.ok((await batchRow.innerText()).includes("已读"));
      } finally {
        await seedDb.query("delete from bridge.report_notifications where payload->>'browserSmokeSeeded'='true'");
        await seedDb.query("delete from bridge.report_schedules where id=$1::uuid", [seededSchedule]);
        await seedDb.end();
      }
    } else {
      await seedDb.end();
    }
  }

  await page.getByRole("tab", { name: /报表工作台/ }).click();
  await page.getByRole("button", { name: "存为模板", exact: true }).click();
  await page.locator(".visual-template-editor").waitFor();
  await page.locator(".visual-template-preview .report-kpi-card").first().waitFor({ timeout: 45000 });
  assert.equal(await page.locator(".visual-json-editor").count(), 0, "visual template editing must be the default");
  assert.ok((await page.locator(".visual-template-preview .report-chart-card").count()) >= 2, "template editor should preview real charts");
  const desktopScroll = await page.evaluate(() => ({
    dialogOverflow: getComputedStyle(document.querySelector("dialog")).overflowY,
    contentHeight: document.querySelector("dialog .modalContent")?.clientHeight || 0,
    contentScroll: document.querySelector("dialog .modalContent")?.scrollHeight || 0,
    innerConfigOverflow: getComputedStyle(document.querySelector(".visual-template-config .report-config")).overflowY,
  }));
  assert.equal(desktopScroll.dialogOverflow, "hidden", "desktop dialog must not add a duplicate scrollbar");
  assert.ok(desktopScroll.contentScroll <= desktopScroll.contentHeight + 1, "desktop modal content should fit the fixed dialog");
  assert.equal(desktopScroll.innerConfigOverflow, "visible", "inner report config must not create a nested scrollbar");
  await page.getByRole("tab", { name: "高级 JSON", exact: true }).click();
  await page.locator(".visual-json-editor").waitFor();
  await page.getByRole("tab", { name: "可视化设计", exact: true }).click();
  await page.locator(".visual-template-preview").waitFor();
  assert.equal(await page.getByLabel("选择要添加的指标").count(), 0, "metric add panel should be collapsed by default");
  await page.getByRole("button", { name: "展开添加指标", exact: true }).click();
  const metricSelect = page.getByLabel("选择要添加的指标");
  await metricSelect.selectOption({ index: 1 });
  await page.getByRole("button", { name: "添加指标", exact: true }).click();
  assert.equal(await page.getByLabel("选择要添加的维度").count(), 0, "dimension add panel should be collapsed by default");
  await page.getByRole("button", { name: "展开添加维度", exact: true }).click();
  const dimensionSelect = page.getByLabel("选择要添加的维度");
  await dimensionSelect.selectOption({ index: 1 });
  await page.getByRole("button", { name: "添加维度", exact: true }).click();
  await page.getByRole("button", { name: "手动选择日期", exact: true }).click();
  await page.getByLabel("开始日期").fill("2026-01-01");
  await page.getByLabel("结束日期").fill("2026-12-31");
  await page.locator(".visual-preview-head button").click();
  await page.locator('.visual-template-preview .report-viewer[aria-busy="false"] .report-kpi-card').first().waitFor({ timeout: 45000 });
  assert.ok((await page.locator(".visual-template-preview .report-kpi-grid").innerText()).includes("3"), "manual date range should return the current-year orders");
  await page.getByRole("tab", { name: "高级 JSON", exact: true }).click();
  const editedSpec = await page.locator(".report-spec-input").inputValue();
  assert.ok(editedSpec.includes("2026-01-01T00:00:00+08:00"), "manual start date should use the start of day");
  assert.ok(editedSpec.includes("2026-12-31T23:59:59+08:00"), "manual end date should include the selected day");
  await page.getByRole("tab", { name: "可视化设计", exact: true }).click();
  await page.getByRole("button", { name: "使用动态变量", exact: true }).click();
  assert.equal(await page.getByLabel("起始值").inputValue(), "{{currentYearStart}}");
  assert.equal(await page.getByLabel("结束值").inputValue(), "{{currentYearEnd}}");
  await page.getByRole("button", { name: "取消", exact: true }).click();
  await page.getByRole("button", { name: "放弃修改", exact: true }).click();
  if (await page.getByRole("button", { name: "收起模板库", exact: true }).count()) {
    await page.getByRole("button", { name: "收起模板库", exact: true }).click();
  }
  await page.setViewportSize({ width: 390, height: 844 });
  await page.waitForTimeout(400);
  await page.getByRole("button", { name: "展开模板库", exact: true }).click();
  await page.locator(".report-template-sidebar").waitFor({ state: "visible" });
  await page.getByRole("button", { name: "新建", exact: true }).click();
  await page.locator(".visual-template-preview .report-kpi-card").first().waitFor({ timeout: 45000 });
  const mobileScroll = await page.evaluate(() => ({
    dialogOverflow: getComputedStyle(document.querySelector("dialog")).overflowY,
    contentHeight: document.querySelector("dialog .modalContent")?.clientHeight || 0,
    contentScroll: document.querySelector("dialog .modalContent")?.scrollHeight || 0,
    gridOverflow: getComputedStyle(document.querySelector(".visual-template-editor-grid")).overflowY,
    configOverflow: getComputedStyle(document.querySelector(".visual-template-config")).overflowY,
  }));
  assert.equal(mobileScroll.dialogOverflow, "hidden", "mobile dialog must not add a duplicate scrollbar");
  assert.ok(mobileScroll.contentScroll <= mobileScroll.contentHeight + 1, "mobile modal content should fit the fixed dialog");
  assert.equal(mobileScroll.gridOverflow, "auto", "mobile editor should use one unified content scroll area");
  assert.equal(mobileScroll.configOverflow, "visible", "mobile config must not create another scrollbar");
  await shot(page, "report-template-editor-mobile.png", { fullPage: false });
  await page.getByRole("button", { name: "取消", exact: true }).click();
  await page.getByRole("button", { name: "配置报表", exact: true }).click();
  await page.locator(".report-config").waitFor({ state: "visible" });
  await page.getByRole("button", { name: "收起配置", exact: true }).click();
  await page.getByRole("button", { name: "收起模板库", exact: true }).click();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  assert.ok(overflow <= 1, "mobile Report Center must not overflow horizontally: " + overflow);
  await shot(page, "report-center-mobile.png", { fullPage: true });
  await page.setViewportSize({ width: 1440, height: 1000 });
  await page.getByRole("tab", { name: /报表工作台/ }).click();
  await page.waitForTimeout(300);
  await shot(page, "report-center-workbench.png", { fullPage: false });

  // Conversational template draft: generate, regenerate, stop, recover, edit and apply.
  await page.getByRole("tab", { name: /模板管理/ }).click();
  await page.getByRole("button", { name: "AI 生成", exact: true }).click();
  await page.locator(".template-conversation").waitFor();
  await page.getByRole("textbox", { name: "模板需求", exact: true }).fill("创建销售月度分析模板，统计订单量、订单金额和已入账毛利，按月展示趋势，按客户排名，并保留订单明细");
  await page.route("**/api/v1/reports/assistant:generate", async route => {
    const payload = JSON.parse(route.request().postData() || "{}");
    assert.ok(!payload.question.includes("purchase_count"), "capability hints must not leak into the user's planning question");
    assert.ok(!payload.question.includes("agent-executor\n指标"), "the planner question must not contain the capability catalog");
    assert.ok(!payload.question.includes("supplierId(供应商)"), "filter metadata must not be parsed as user intent");
    await route.fulfill({ status: 500, contentType: "application/json", body: JSON.stringify({ code: "MODEL_UNAVAILABLE", message: "模拟模型不可用" }) });
  });
  await page.getByRole("button", { name: "生成模板", exact: true }).click();
  await page.locator(".template-draft-ready").waitFor({ timeout: 45000 });
  assert.ok((await page.locator(".template-draft-panel").innerText()).includes("草案 v1"));
  await page.getByText("本草案由本地规则生成", { exact: false }).waitFor();
  await page.unroute("**/api/v1/reports/assistant:generate");
  await page.route("**/api/v1/reports/assistant:generate", async route => {
    await route.fulfill({ status: 500, contentType: "application/json", body: JSON.stringify({ code: "MODEL_UNAVAILABLE", message: "模拟模型不可用" }) });
  });
  await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("增加出货单量，其他配置保持不变");
  await page.getByRole("button", { name: "生成新版本", exact: true }).click();
  await page.locator(".template-draft-panel").filter({ hasText: "草案 v2" }).waitFor({ timeout: 45000 });
  assert.ok((await page.locator(".template-draft-panel").innerText()).includes("出货单量"));
  await page.unroute("**/api/v1/reports/assistant:generate");

  await page.route("**/api/v1/reports/assistant:generate", async route => {
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ runId: crypto.randomUUID(), state: "PERMISSION_DENIED", errorCode: "REPORT_DIMENSION_UNAVAILABLE", message: "缺少物料基础信息能力", resolvedSpec: {} }) });
  });
  await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("明细表中的字段缺少物料的基础信息");
  await page.getByRole("button", { name: "生成新版本", exact: true }).click();
  await page.locator(".template-draft-panel").filter({ hasText: "草案 v3" }).waitFor({ timeout: 45000 });
  const detailChat = await page.locator(".template-chat-panel").innerText();
  assert.ok(detailChat.includes("未提供完全匹配的专用字段"), "missing specialized fields should use authorized substitutes instead of failing");
  assert.ok(!detailChat.includes("缺少物料基础信息能力"), "the recovered draft must not retain the previous capability error");
  const detailHeaders = await page.locator(".template-draft-panel .report-detail thead").innerText();
  assert.ok(detailHeaders.includes("订单编号") && detailHeaders.includes("客户编号") && detailHeaders.includes("开单时间"), "AI detail completion should populate readable authorized columns");
  await shot(page, "report-template-detail-fields.png", { fullPage: false });
  await page.unroute("**/api/v1/reports/assistant:generate");

  const controlledRegeneration = async (instruction, revision) => {
    await page.route("**/api/v1/reports/assistant:generate", async route => {
      await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ runId: crypto.randomUUID(), state: "PERMISSION_DENIED", errorCode: "REPORT_METRIC_UNAVAILABLE", message: "模拟能力不匹配", resolvedSpec: {} }) });
    });
    await page.getByRole("textbox", { name: "修改意见", exact: true }).fill(instruction);
    await page.getByRole("button", { name: "生成新版本", exact: true }).click();
    await page.locator(".template-draft-panel").filter({ hasText: `草案 v${revision}` }).waitFor({ timeout: 45000 });
    await page.unroute("**/api/v1/reports/assistant:generate");
  };
  await controlledRegeneration("把订单量改成出货单量，把趋势折线图改成面积图，把排名柱状图改成饼图", 4);
  let controlledText = await page.locator(".template-draft-panel").innerText();
  assert.ok(controlledText.includes("出货单量") && controlledText.includes("面积趋势图") && controlledText.includes("占比饼图"), "AI should replace metrics and chart types together");
  assert.ok(!controlledText.includes("趋势折线图") && !controlledText.includes("排名柱状图"), "replaced chart types must not remain in the preview");
  await controlledRegeneration("删除出货单量，只保留订单金额和已入账毛利的KPI和明细表", 5);
  controlledText = await page.locator(".template-draft-panel").innerText();
  assert.ok(controlledText.includes("订单金额") && controlledText.includes("已入账毛利") && !controlledText.includes("出货单量"), "AI should remove metrics while retaining selected content");
  assert.ok(!controlledText.includes("面积趋势图") && !controlledText.includes("占比饼图"), "AI should remove charts excluded by the instruction");
  await controlledRegeneration("增加一个按业务员统计订单量的柱状图", 6);
  controlledText = await page.locator(".template-draft-panel").innerText();
  assert.ok(controlledText.includes("订单量") && controlledText.includes("排名柱状图") && controlledText.includes("业务员"), "AI should add a metric chart with an authorized dimension");
  await shot(page, "report-template-ai-full-control.png", { fullPage: false });
  await controlledRegeneration("增加订单金额的面积趋势图、出货单量的占比饼图和订单量同比、环比", 7);
  controlledText = await page.locator(".template-draft-panel").innerText();
  assert.ok(controlledText.includes("面积趋势图") && controlledText.includes("占比饼图"), "AI should append additional views instead of only editing existing ones");
  assert.ok(controlledText.includes("同比") && controlledText.includes("环比"), "AI should add YOY and MOM comparison views");
  const areaCard = await page.locator(".template-draft-panel .report-chart-card").filter({ hasText: "面积趋势图" }).innerText();
  const pieCard = await page.locator(".template-draft-panel .report-chart-card").filter({ hasText: "占比饼图" }).innerText();
  assert.ok(areaCard.includes("订单金额"), "the additional area view must use order_amount");
  assert.ok(pieCard.includes("出货单量"), "the additional pie view must use shipment_count");
  await shot(page, "report-template-ai-multi-view.png", { fullPage: false });

  await page.route("**/api/v1/reports/assistant:generate", async route => {
    await new Promise(resolve => setTimeout(resolve, 1200));
    try { await route.continue(); } catch { /* The stop action aborts this request. */ }
  });
  await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("再生成一个版本");
  await page.getByRole("button", { name: "生成新版本", exact: true }).click();
  await page.locator(".template-generation-steps").waitFor();
  await page.getByRole("button", { name: "停止生成", exact: true }).click();
  await page.getByText("已停止本次生成", { exact: false }).waitFor();
  assert.ok(await page.getByRole("button", { name: "直接应用", exact: true }).isEnabled(), "stopped generation must keep the previous draft applicable");
  assert.equal(await page.getByRole("button", { name: "停止生成", exact: true }).count(), 0, "stop must not resubmit the form");
  await page.unroute("**/api/v1/reports/assistant:generate");

  await page.route("**/api/v1/reports/assistant:generate", async route => {
    await route.fulfill({ status: 500, contentType: "application/json", body: JSON.stringify({ code: "MODEL_UNAVAILABLE", message: "模拟生成失败" }) });
  });
  await page.route("**/api/v1/reports/preview", async route => {
    await route.fulfill({ status: 500, contentType: "application/json", body: JSON.stringify({ code: "MODEL_UNAVAILABLE", message: "模拟规则兜底失败" }) });
  });
  await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("再次重新生成");
  await page.getByRole("button", { name: "生成新版本", exact: true }).click();
  await page.getByText("生成失败：", { exact: false }).waitFor({ timeout: 15000 });
  assert.ok(await page.getByRole("button", { name: "直接应用", exact: true }).isEnabled(), "failed regeneration must keep the previous draft applicable");
  await page.unroute("**/api/v1/reports/assistant:generate");
  await page.unroute("**/api/v1/reports/preview");

  await page.getByRole("button", { name: "编辑后应用", exact: true }).click();
  await page.locator(".visual-template-editor").waitFor();
  assert.ok(await page.getByRole("button", { name: "保存并应用", exact: true }).count());
  await page.getByRole("tab", { name: "对话生成", exact: true }).click();
  await page.locator(".template-draft-ready").waitFor();
  const draftName = await page.locator(".template-draft-basic input").inputValue();
  await page.getByRole("button", { name: "直接应用", exact: true }).click();
  await page.locator(".template-conversation").waitFor({ state: "detached", timeout: 45000 });
  await page.locator('.report-main-column .report-viewer[aria-busy="false"] .report-kpi-card').first().waitFor({ timeout: 45000 });
  await page.locator(".report-workbench-toolbar strong").filter({ hasText: draftName }).waitFor({ timeout: 15000 });

  await page.setViewportSize({ width: 390, height: 844 });
  await page.getByRole("tab", { name: /模板管理/ }).click();
  await page.getByRole("button", { name: "AI 生成", exact: true }).click();
  await page.getByRole("textbox", { name: "模板需求", exact: true }).fill("创建销售月度分析模板，统计订单量，按月展示趋势");
  await page.route("**/api/v1/reports/assistant:generate", async route => {
    await route.fulfill({ status: 500, contentType: "application/json", body: JSON.stringify({ code: "MODEL_UNAVAILABLE", message: "模拟模型不可用" }) });
  });
  await page.getByRole("button", { name: "生成模板", exact: true }).click();
  await page.locator(".template-draft-ready").waitFor({ timeout: 45000 });
  await page.unroute("**/api/v1/reports/assistant:generate");
  assert.equal(await page.getByRole("tab", { name: /模板预览/ }).getAttribute("aria-selected"), "true");
  await shot(page, "report-template-conversation-mobile.png", { fullPage: false });
  await page.getByRole("button", { name: "取消/返回", exact: true }).click();
  await page.getByRole("button", { name: "放弃修改", exact: true }).click();
  await page.setViewportSize({ width: 1440, height: 1000 });

  const adminContext = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  try {
    const adminPage = await adminContext.newPage();
    adminPage.on("pageerror", error => pageErrors.push(error.message));
    // Native confirm() blocks the page and stalls Playwright's click unless a dialog
    // listener is already installed, so capture the prompt and accept it here.
    const confirmPrompts = [];
    adminPage.on("dialog", async dialog => {
      confirmPrompts.push(dialog.message());
      await dialog.accept();
    });
    await adminPage.goto(base, { waitUntil: "networkidle" });
    await adminPage.locator('input[name="username"]').fill("admin");
    await adminPage.locator("#password").fill(password);
    await adminPage.locator('button[type="submit"]').click();
    const adminNav = adminPage.locator("aside nav button").filter({ hasText: "报表中心" });
    await adminNav.waitFor({ timeout: 30000 });
    await adminNav.click();
    await adminPage.locator(".report-empty-preview-note").waitFor({ timeout: 45000 });
    assert.ok((await adminPage.locator(".report-kpi-card").count()) >= 3, "empty admin preview must keep zero-value KPI cards");
    assert.ok((await adminPage.locator(".report-chart-card").count()) >= 3, "empty admin preview must keep chart and table cards");
    assert.ok((await adminPage.locator(".report-table").count()) >= 1, "empty admin preview must keep detail headers");
    assert.ok((await adminPage.locator(".report-kpi-grid").innerText()).includes("0"), "empty KPI values must be real zeroes");
    await shot(adminPage, "report-empty-preview-admin.png", { fullPage: false });

    // Template grants (design 08 §9.4) are enforced by the backend but previously had
    // no console surface at all, so drive the panel end to end: open it from a card,
    // save a grant for a real department member, then revoke it.
    await adminPage.getByRole("tab", { name: /模板管理/ }).click();
    await adminPage.getByRole("heading", { name: "模板管理" }).waitFor();
    const grantCard = adminPage.locator(".report-template-card").filter({ has: adminPage.getByRole("button", { name: "授权", exact: true }) }).first();
    await grantCard.waitFor({ timeout: 20000 });
    await grantCard.getByRole("button", { name: "授权", exact: true }).click();
    const grantDialog = adminPage.locator("dialog").filter({ hasText: "模板授权" }).first();
    await grantDialog.waitFor({ timeout: 20000 });
    await grantDialog.getByLabel("授权对象类型").selectOption("USER");
    await grantDialog.getByLabel("授权人员").selectOption({ label: "sales（sales-east）" });
    await grantDialog.getByLabel("授权操作 USE").check();
    await grantDialog.getByRole("button", { name: "保存授权" }).click();
    await adminPage.getByText("模板授权已保存", { exact: true }).waitFor({ timeout: 30000 });
    await grantDialog.getByText("sales", { exact: false }).first().waitFor({ timeout: 20000 });

    // Revocation must ask for confirmation rather than delete silently.
    await grantDialog.getByRole("button", { name: "撤销" }).first().click();
    await adminPage.getByText("模板授权已撤销", { exact: true }).waitFor({ timeout: 30000 });
    assert.ok(
      confirmPrompts.some(message => message.includes("撤销")),
      "revocation must confirm before deleting the grant: " + confirmPrompts.join(" | "),
    );
    await shot(adminPage, "report-template-grants.png", { fullPage: false });
  } finally {
    await adminContext.close();
  }

  const realErrors = pageErrors.filter(message => !/401|Failed to load resource/.test(message));
  assert.deepEqual(realErrors, [], "browser console/page errors: " + realErrors.join(" | "));
  console.log(JSON.stringify({ ok: true, kpiText, csvFilename, mobileOverflow: overflow, lazyWorkspace: true }, null, 2));
} finally {
  await browser.close();
}
