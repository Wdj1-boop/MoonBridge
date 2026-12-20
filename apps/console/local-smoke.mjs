import assert from "node:assert/strict";
import fs from "node:fs";
import { chromium } from "playwright";

export async function smoke(origin) {
  const login = (password, from = origin) =>
    fetch(origin + "/api/v1/local-login", {
      method: "POST",
      headers: { "Content-Type": "application/json", Origin: from },
      body: JSON.stringify({ username: "admin", password }),
    });
  assert.equal((await login("bad")).status, 401);
  assert.equal(
    (await login("Demo@12345", "https://invalid.example")).status,
    403,
  );
  assert.equal((await fetch(origin + "/api/v1/me")).status, 401);
  const chrome =
    process.env.CHROME_PATH ||
    "C:/Program Files/Google/Chrome/Application/chrome.exe";
  const browser = await chromium.launch({
    executablePath: fs.existsSync(chrome) ? chrome : undefined,
    headless: true,
  });
  try {
    const page = await browser.newPage();
    page.setDefaultTimeout(9000);
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    page.on("console", (msg) => {
      if (msg.type() === "error" && msg.text().includes("Security Policy"))
        errors.push(msg.text());
    });
    page.on("dialog", (d) => d.accept());
    const click = (name) =>
      page.getByRole("button", { name, exact: true }).click();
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
      await page.getByRole("button", { name: /管理员/ }).click();
      await click("显示密码");
      await click("隐藏密码");
      await page.getByLabel("密码", { exact: true }).fill("Demo@12345");
      await click("登录工作台");
      await page.getByText("Native · 本地演示").waitFor();
      await page.reload();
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
        const checkWidth = async () =>
          assert.equal(
            await page.evaluate(() => document.documentElement.scrollWidth),
            width,
          );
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
        "Local demo login, origin guard, reload, Native job, 2 / 1 / 650.00 CNY and logout passed",
      );
    } catch (error) {
      console.error((await page.locator("body").innerText()).slice(0, 700));
      throw error;
    }
  } finally {
    await browser.close();
  }
}
