// Browser smoke test for the Report Center.
if (process.env.MB_LOCAL_ISOLATED !== "1" && process.env.MB_ALLOW_SHARED_REPORT_DB !== "1") {
  throw Error("Report browser tests create templates and runs. Use `npm run test:report:ci`, or set MB_ALLOW_SHARED_REPORT_DB=1 to explicitly allow a shared demo database.");
}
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
let latestCompletedRun = null;
page.on("response", async response => {
  if (/\/api\/v1\/reports\/runs\/[^/?]+$/.test(response.url())) {
    try {
      const body = await response.json();
      const run = body.data || body;
      if (["COMPLETED", "PARTIAL"].includes(run.state) && run.resolvedSpec) latestCompletedRun = run;
    } catch {}
  }
});
const apiErrors = [];
page.on("response", async response => {
  if (response.url().includes("/api/") && response.status() >= 400) {
    try {
      const body = await response.json();
      apiErrors.push(`${response.status()} ${new URL(response.url()).pathname} ${body.code || ""} ${body.traceId || ""}`);
    } catch {}
  }
});
page.on("pageerror", error => pageErrors.push(error.message));
page.on("console", message => {
  if (message.type() === "error") pageErrors.push(message.text());
});

const extraTemplateIds = new Set();
const sessionApi = async (method, route, body, rev) => {
  const token = await page.evaluate(() => sessionStorage.getItem("moonbridge.native.local") || "");
  const department = await page.evaluate(() => sessionStorage.getItem("moonbridge.native.department") || "");
  const response = await fetch(`${base}/api/v1/${route}`, {
    method,
    headers: { "Content-Type": "application/json", Origin: base, Authorization: `Bearer ${token}`, "X-MoonBridge-Department": department, ...(method === "POST" ? { "Idempotency-Key": randomUUID() } : {}), ...(rev != null ? { "If-Match": `"${rev}"` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw Error(`${method} ${route} failed: ${response.status} ${JSON.stringify(data)}`);
  return data;
};
const ensureStandaloneTemplateFixture = async () => {
  const existing = await page.locator(".report-template-card").count();
  if (existing >= 2) return;
  const list = await sessionApi("GET", "report-templates?page=1&pageSize=50");
  const seed = (list.items || [])[0];
  assert.ok(seed, "at least one authorized seed template exists");
  const detail = await sessionApi("GET", `report-templates/${seed.id}`);
  const name = `浏览器独立夹具-${Date.now()}`;
  const created = await sessionApi("POST", "report-templates/save", {
    id: "", templateId: "", name, description: "浏览器套件独立夹具，不依赖其他测试残留", ownerType: "PERSONAL", spec: detail.spec, changeNote: "独立测试夹具",
  });
  extraTemplateIds.add(created.id);
  await page.getByRole("button", { name: "刷新", exact: true }).first().click();
  const deadline = Date.now() + 15000;
  while (Date.now() < deadline && (await page.locator(".report-template-card").count()) < 2) {
    await page.waitForTimeout(250);
  }
};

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

  let previewDownloadTriggered = false;
  const countDownload = () => { previewDownloadTriggered = true; };
  page.on("download", countDownload);
  await page.getByRole("tab", { name: "预览 CSV", exact: true }).click();
  await page.locator(".report-format-preview table").waitFor({ timeout: 20000 });
  await page.waitForTimeout(250);
  assert.equal(previewDownloadTriggered, false, "clicking format preview must not trigger a download");
  page.off("download", countDownload);
  const [download] = await Promise.all([
    page.waitForEvent("download", { timeout: 20000 }),
    page.getByRole("button", { name: "导出 CSV", exact: true }).click(),
  ]);
  const csvFilename = download.suggestedFilename();
  assert.match(csvFilename, /^report-.+\.csv$/);
  const csv = fs.readFileSync(await download.path(), "utf8");
  assert.ok(csv.includes("报表名称") && csv.includes("订单量") && csv.includes("C-102"));
  assert.ok(csv.includes("部分成功说明"));
  for (const [type, signature] of [["XLSX", "PK\u0003\u0004"], ["PDF", "%PDF-"]]) {
    await page.getByRole("tab", { name: `预览 ${type}`, exact: true }).click();
    try {
      await page.locator(type === "PDF" ? ".report-pdf-canvas-wrap canvas:not([hidden])" : ".report-format-preview table").waitFor({ timeout: 20000 });
      if (type === "PDF") {
        // A visible <canvas> is not proof of rendered PDF content: verify actual
        // non-white pixels after CMap font loading and page render complete.
        await page.waitForFunction(() => {
          const canvas = document.querySelector(".report-pdf-canvas-wrap canvas");
          if (!(canvas instanceof HTMLCanvasElement) || canvas.hidden || !canvas.width || !canvas.height) return false;
          const ctx = canvas.getContext("2d");
          if (!ctx) return false;
          const pixels = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
          for (let i = 0; i < pixels.length; i += 64) {
            if (pixels[i] < 240 || pixels[i + 1] < 240 || pixels[i + 2] < 240) return true;
          }
          return false;
        }, undefined, { timeout: 20000 });
      }
    } catch (waitError) {
      const previewText = await page.locator(".report-format-preview").innerText().catch(() => "<no preview panel>");
      console.error(`Export preview ${type} failed to render. Panel text: ${previewText.slice(0, 1200)}`);
      console.error("Browser errors so far: " + pageErrors.slice(-12).join(" | "));
      await shot(page, `report-export-preview-${type.toLowerCase()}-failure.png`, { fullPage: false }).catch(() => undefined);
      throw waitError;
    }
    await page.getByLabel("下载格式").selectOption(type);
    const [file] = await Promise.all([
      page.waitForEvent("download", { timeout: 20000 }),
      page.getByRole("button", { name: new RegExp(`导出 ${type}`) }).click(),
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
  try {
    await page.locator(".report-viewer .report-kpi-grid").waitFor({ timeout: 45000 });
  } catch (waitError) {
    const viewerText = await page.locator(".report-main-column").innerText().catch(() => "<no main column>");
    console.error("Template use viewer text: " + viewerText.slice(0, 2000));
    console.error("Recent API errors: " + apiErrors.slice(-15).join(" | "));
    console.error("Browser errors: " + pageErrors.slice(-12).join(" | "));
    await shot(page, "report-template-use-failure.png", { fullPage: false }).catch(() => undefined);
    throw waitError;
  }

  await page.getByRole("tab", { name: /模板管理/ }).click();
  await page.getByRole("heading", { name: "模板管理" }).waitFor();
  await ensureStandaloneTemplateFixture();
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
  assert.ok(!editedSpec.includes("2026-12-31T23:59:59") && editedSpec.includes("2026-01-01"), "manual date range must use date-only bounds without fake 23:59:59 timestamps");
  const editedDateValues = JSON.parse(editedSpec).filters.find(item => item.field === "orderedAt")?.value;
  assert.deepEqual(editedDateValues, ["2026-01-01", "2027-01-01"], "manual end date should be stored as the exclusive next day");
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

  // Conversational template UI states use controlled draft-task responses;
  // the final apply action still persists a real template and run on the server.
  assert.ok(latestCompletedRun, "a completed preview run is available for draft fixtures");
  const loginResponse = await fetch(base + "/api/v1/local-login", { method: "POST", headers: { "Content-Type": "application/json", Origin: base }, body: JSON.stringify({ username: "sales", password }) }).then(r => r.json());
  const nodeApi = async (route, body, expected = 200, extraHeaders = {}) => {
    const response = await fetch(`${base}/api/v1/${route}`, { method: body ? "POST" : "GET", headers: { "Content-Type": "application/json", Origin: base, Authorization: `Bearer ${loginResponse.token}`, "X-MoonBridge-Department": loginResponse.department, ...(body ? { "Idempotency-Key": randomUUID() } : {}), ...extraHeaders }, body: body ? JSON.stringify(body) : undefined });
    const data = await response.json();
    assert.equal(response.status, expected, `${route}: ${JSON.stringify(data)}`);
    return data;
  };
  const tasks = new Map();
  let cancelCalled = false;
  const createdDraftTemplates = new Set();
  const draftSpecFor = (body, partial = false) => {
    const spec = structuredClone(latestCompletedRun.resolvedSpec || latestCompletedRun.spec);
    if ((body.instruction || "").includes("增加出货")) {
      if (!spec.metrics.some(item => item.code === "shipment_count")) spec.metrics.push({ code: "shipment_count", aggregation: "COUNT" });
      const kpi = spec.visualizations.find(item => item.type === "KPI");
      if (kpi && !kpi.metrics.includes("shipment_count")) kpi.metrics.push("shipment_count");
    }
    spec.name = body.instruction ? "AI 修订月度分析模板" : "AI 销售月度分析模板";
    return spec;
  };
  const draftView = (task, state) => {
    const partial = state === "PARTIAL";
    const preview = task.spec ? { ...structuredClone(latestCompletedRun), state: partial ? "PARTIAL" : "COMPLETED", status: partial ? "PARTIAL" : "COMPLETED", resolvedSpec: task.spec, spec: task.spec } : null;
    return { draftId: task.id, draftIdRef: task.id, status: state, revision: task.revision, sourcePrompt: task.body.question, instruction: task.body.instruction, resolvedSpec: task.spec, spec: task.spec, previewRun: preview, plannerMode: "model", canApply: state === "READY", errorMessage: state === "FAILED" ? "模拟模型生成失败" : "" };
  };
  await page.route(/\/api\/v1\/report-template-drafts$/, async route => {
    const body = route.request().postDataJSON();
    const task = { id: randomUUID(), body, spec: draftSpecFor(body), started: Date.now() };
    tasks.set(task.id, task);
    await route.fulfill({ json: draftView(task, "RUNNING") });
  });
  let recentListFixture = null;
  await page.route(/\/api\/v1\/report-template-drafts\?/, async route => {
    await route.fulfill({ json: { items: recentListFixture ? [recentListFixture] : [], total: recentListFixture ? 1 : 0, page: 1, pageSize: 5 } });
  });
  await page.route(/\/api\/v1\/report-template-drafts\/[^/]+\/cancel$/, async route => {
    const id = route.request().url().split("/").at(-2);
    const task = tasks.get(id);
    if (task) { task.cancelled = true; await route.fulfill({ json: draftView(task, "CANCELLED") }); }
    else await route.fulfill({ status: 404, json: { code: "REPORT_DRAFT_NOT_FOUND" } });
    cancelCalled = true;
  });
  await page.route(/\/api\/v1\/report-template-drafts\/[^/]+\/apply$/, async route => {
    const body = route.request().postDataJSON();
    const task = [...tasks.values()].find(item => item.id === body.draftId);
    const template = await nodeApi("report-templates/save", { id: "", templateId: "", name: body.name, description: body.description, ownerType: "PERSONAL", spec: body.spec, changeNote: "browser smoke draft" });
    createdDraftTemplates.add(template.id);
    const run = await nodeApi("reports/runs", { templateId: template.id, reportId: "", spec: null, question: `应用 ${body.name}`, filters: null, metrics: null, dimensions: null, visualizations: null, dataScope: null }, 202);
    await route.fulfill({ json: { template, run, draft: draftView(task || { id: body.draftId, body, spec: body.spec, revision: 1 }, "APPLIED") } });
  });
  await page.route(/\/api\/v1\/report-template-drafts\/[^/]+$/, async route => {
    const id = route.request().url().split("/").at(-1);
    const task = tasks.get(id);
    if (!task) return route.fulfill({ status: 404, json: { code: "REPORT_DRAFT_NOT_FOUND" } });
    const instruction = task.body.instruction || "";
    if (task.cancelled) return route.fulfill({ json: draftView(task, "CANCELLED") });
    if (instruction.includes("慢任务") || Date.now() - task.started < 120) return route.fulfill({ json: draftView(task, "RUNNING") });
    if (instruction.includes("部分失败")) return route.fulfill({ json: draftView(task, "PARTIAL") });
    if (instruction.includes("失败测试")) return route.fulfill({ json: draftView(task, "FAILED") });
    return route.fulfill({ json: draftView(task, "READY") });
  });

  try {
    await page.getByRole("tab", { name: /模板管理/ }).click();
    await page.getByRole("button", { name: "AI 生成", exact: true }).click();
    await page.locator(".template-conversation").waitFor();
    await page.getByRole("textbox", { name: "模板需求", exact: true }).fill("创建销售月度分析模板");
    await page.getByRole("button", { name: "生成模板", exact: true }).click();
    await page.locator(".template-draft-ready").waitFor({ timeout: 15000 });
    assert.ok((await page.locator(".template-draft-panel").innerText()).includes("草案 v1"));

    await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("增加出货单量");
    await page.getByRole("button", { name: "生成新版本", exact: true }).click();
    await page.locator(".template-draft-panel").filter({ hasText: "草案 v2" }).waitFor({ timeout: 15000 });
    assert.ok((await page.locator(".template-draft-panel").innerText()).includes("出货单量"));

    await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("部分失败测试");
    await page.getByRole("button", { name: "生成新版本", exact: true }).click();
    await page.getByText("预览包含获取失败的指标", { exact: false }).waitFor({ timeout: 15000 });
    assert.equal(await page.getByRole("button", { name: "直接应用", exact: true }).isEnabled(), false, "PARTIAL draft must not be directly applicable");

    await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("失败测试");
    await page.getByRole("button", { name: "生成新版本", exact: true }).click();
    await page.getByText("模拟模型生成失败", { exact: false }).first().waitFor({ timeout: 15000 });

    await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("慢任务测试");
    await page.getByRole("button", { name: "生成新版本", exact: true }).click();
    await page.locator(".template-generation-steps").waitFor({ timeout: 15000 });
    await page.getByRole("button", { name: "停止生成", exact: true }).click();
    await page.getByText("已请求服务端停止本次生成", { exact: false }).waitFor({ timeout: 15000 });
    assert.equal(cancelCalled, true, "stop must call the server draft cancel endpoint");
    assert.equal(await page.getByRole("button", { name: "停止生成", exact: true }).count(), 0);

    // Restore a READY draft and exercise real template creation/application.
    await page.getByRole("textbox", { name: "修改意见", exact: true }).fill("恢复生成");
    await page.getByRole("button", { name: "生成新版本", exact: true }).click();
    await page.locator(".template-draft-ready").waitFor({ timeout: 15000 });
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
    await page.getByRole("textbox", { name: "模板需求", exact: true }).fill("创建销售月度分析模板");
    await page.getByRole("button", { name: "生成模板", exact: true }).click();
    await page.locator(".template-draft-ready").waitFor({ timeout: 15000 });
    assert.equal(await page.getByRole("tab", { name: /模板预览/ }).getAttribute("aria-selected"), "true");
    await shot(page, "report-template-conversation-mobile.png", { fullPage: false });
    await page.getByRole("button", { name: "取消/返回", exact: true }).click();
    await page.getByRole("button", { name: "放弃修改", exact: true }).click();
    await page.setViewportSize({ width: 1440, height: 1000 });

    // Persisted server drafts can be resumed from the collapsed recent-drafts list
    // without creating a brand-new generation task.
    const resumableId = randomUUID();
    const resumableTask = { id: resumableId, revision: 4, body: { question: "恢复月度订单模板", instruction: "" }, spec: draftSpecFor({ instruction: "恢复月度订单模板" }), started: Date.now() - 10000 };
    resumableTask.body.question = "恢复月度订单模板";
    tasks.set(resumableId, resumableTask);
    recentListFixture = draftView(resumableTask, "READY");
    recentListFixture.revision = 4;
    const postCountBeforeResume = tasks.size;
    await page.getByRole("button", { name: "AI 生成", exact: true }).click();
    await page.getByRole("button", { name: /最近服务端草案/ }).waitFor({ timeout: 10000 });
    await page.getByRole("button", { name: /最近服务端草案/ }).click();
    await page.locator(".template-recent-drafts li button").first().click();
    await page.locator(".template-draft-ready").waitFor({ timeout: 15000 });
    await page.getByText("已恢复服务端保存的草案 v4", { exact: false }).waitFor({ timeout: 10000 });
    assert.equal(tasks.size, postCountBeforeResume, "resuming a persisted draft must not POST a new draft task");
    await page.getByRole("button", { name: "取消/返回", exact: true }).click();
    await page.getByRole("button", { name: "放弃修改", exact: true }).click();
  } finally {
    for (const id of createdDraftTemplates) {
      try {
        const view = await nodeApi(`report-templates/${id}`);
        await nodeApi("report-templates/delete", { id, templateId: id }, 200, { "If-Match": `"${view.rev}"` });
      } catch {}
    }
    await page.unroute(/\/api\/v1\/report-template-drafts/);
  }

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
  for (const id of extraTemplateIds) {
    try {
      const detail = await sessionApi("GET", `report-templates/${id}`);
      await sessionApi("POST", "report-templates/delete", { id, templateId: id }, detail.rev);
    } catch {}
  }
  await browser.close();
}
