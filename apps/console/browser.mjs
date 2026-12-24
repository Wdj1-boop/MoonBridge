import { chromium } from "playwright";
import { createServer } from "vite";
import assert from "node:assert/strict";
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
      page.on("pageerror", (err) => errs.push(err.message));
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
      const discard = page.getByRole("button", { name: "放弃修改", exact: true });
      if (await discard.count()) await discard.click();
      await page.getByRole("dialog", { name: "新增基础组件", exact: true }).waitFor({ state: "hidden" });
      console.log("Middleware component form passed", width);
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
