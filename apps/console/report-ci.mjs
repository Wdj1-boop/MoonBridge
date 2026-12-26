import { spawn, spawnSync } from "node:child_process";

const origin = process.env.MB_REPORT_BASE || "http://127.0.0.1:3210";
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const child = spawn(process.execPath, ["apps/console/local.mjs"], {
  env: { ...process.env, PORT: "3210" },
  stdio: ["ignore", "pipe", "pipe"],
  windowsHide: true,
});
let output = "";
child.stdout.on("data", chunk => { output += chunk.toString(); });
child.stderr.on("data", chunk => { output += chunk.toString(); });
const stop = () => { if (child.exitCode === null) child.kill("SIGINT"); };
process.once("exit", stop);
try {
  let ready = false;
  for (let index = 0; index < 180; index++) {
    if (child.exitCode !== null) break;
    try {
      const response = await fetch(origin + "/health", { signal: AbortSignal.timeout(1500) });
      if (response.ok) { ready = true; break; }
    } catch {}
    await sleep(1000);
  }
  if (!ready) throw Error("MoonBridge did not become ready on " + origin + "\n" + output.slice(-5000));
  for (const script of ["apps/console/report-smoke.mjs", "apps/console/report-browser-smoke.mjs", "apps/console/report-model-smoke.mjs"]) {
    const result = spawnSync(process.execPath, [script], { env: { ...process.env, MB_REPORT_BASE: origin, MB_REPORT_ORIGIN: origin }, stdio: "inherit", windowsHide: true });
    if (result.status !== 0) throw Error(script + " failed with status " + result.status);
  }
  console.log("Report API and browser acceptance passed");
} finally {
  stop();
}
