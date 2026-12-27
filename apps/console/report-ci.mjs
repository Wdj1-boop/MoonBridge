import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import net from "node:net";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { setTimeout as wait } from "node:timers/promises";

const projectRoot = fileURLToPath(new URL("../../", import.meta.url));
process.chdir(projectRoot);
const win = process.platform === "win32";
const normalRoot = path.join(win ? process.env.LOCALAPPDATA : process.env.HOME, "MoonBridge-dev");

async function availablePorts(count) {
  const servers = Array.from({ length: count }, () => net.createServer());
  await Promise.all(servers.map(server => new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  })));
  const ports = servers.map(server => server.address().port);
  await Promise.all(servers.map(server => new Promise(resolve => server.close(resolve))));
  return ports;
}

let exitCode = 1;
let temporaryRoot = "";
let pgPort = 0;
let child;
let serverOutput = "";

try {
  let origin = (process.env.MB_REPORT_BASE || "").replace(/\/$/, "");
  const isolated = !origin;
  if (isolated) {
    temporaryRoot = fs.mkdtempSync(path.join(os.tmpdir(), "moonbridge-report-ci-"));
    const [apiPort, isolatedPgPort, remotePort, t100Port] = await availablePorts(4);
    pgPort = isolatedPgPort;
    origin = `http://127.0.0.1:${apiPort}`;
    const pgBin = process.env.MB_LOCAL_PG_BIN || path.join(normalRoot, "pg", "bin");
    const moonHome = process.env.MOON_HOME || path.join(normalRoot, "moon");
    const exe = win ? ".exe" : "";
    const buildReady = [
      path.join(projectRoot, "_build/native/release/build/apps/api/api" + exe),
      path.join(projectRoot, "_build/native/release/build/apps/worker/worker" + exe),
      path.join(projectRoot, "apps/console/dist/index.html"),
    ].every(file => fs.existsSync(file));
    const skipBuild = process.env.MB_LOCAL_SKIP_BUILD || (buildReady ? "1" : "0");
    console.log(`Starting isolated MoonBridge report acceptance at ${origin}`);
    child = spawn(process.execPath, ["apps/console/local.mjs"], {
      windowsHide: true,
      stdio: ["ignore", "pipe", "pipe"],
      env: {
        ...process.env,
        PORT: String(apiPort),
        MB_MODE: "test",
        MB_LOCAL_ISOLATED: "1",
        MB_LOCAL_ROOT: temporaryRoot,
        MB_LOCAL_PORT: String(apiPort),
        MB_LOCAL_PG_PORT: String(pgPort),
        MB_LOCAL_REMOTE_PORT: String(remotePort),
        MB_LOCAL_T100_PORT: String(t100Port),
        MB_LOCAL_PG_BIN: pgBin,
        MB_LOCAL_SKIP_BUILD: skipBuild,
        ...(fs.existsSync(path.join(moonHome, "bin", "moon" + exe)) ? { MOON_HOME: moonHome } : {}),
      },
    });
    child.stdout.on("data", chunk => { serverOutput = (serverOutput + chunk.toString()).slice(-20000); });
    child.stderr.on("data", chunk => { serverOutput = (serverOutput + chunk.toString()).slice(-20000); });
    let ready = false;
    for (let index = 0; index < 300; index++) {
      if (child.exitCode !== null) break;
      try {
        const health = await fetch(origin + "/health", { signal: AbortSignal.timeout(1500) });
        const body = await health.json();
        if (health.ok && body.localDemo && (await fetch(origin + "/ready", { signal: AbortSignal.timeout(1500) })).ok) {
          ready = true;
          break;
        }
      } catch {}
      await wait(1000);
    }
    if (!ready) throw Error("MoonBridge did not become ready on " + origin + "\n" + serverOutput);
  }

  const scriptEnv = {
    ...process.env,
    MB_REPORT_BASE: origin,
    MB_REPORT_ORIGIN: origin,
    ...(isolated ? { MB_LOCAL_ISOLATED: "1", MB_LOCAL_ROOT: temporaryRoot, MB_LOCAL_PG_PORT: String(pgPort) } : {}),
  };
  const resetLimits = async () => {
    if (!isolated) return;
    const dbpass = path.join(temporaryRoot, "dbpass");
    if (!fs.existsSync(dbpass)) return;
    const { default: pg } = await import("pg");
    const client = new pg.Client({
      host: "127.0.0.1",
      port: pgPort,
      database: "moonbridge_local",
      user: "mbtest",
      password: fs.readFileSync(dbpass, "utf8").trim(),
      ssl: false,
    });
    await client.connect();
    try { await client.query("delete from bridge.limits"); }
    finally { await client.end(); }
  };
  for (const script of ["apps/console/report-smoke.mjs", "apps/console/report-browser-smoke.mjs", "apps/console/report-model-smoke.mjs"]) {
    const result = spawnSync(process.execPath, [script], { env: scriptEnv, stdio: "inherit", windowsHide: true });
    if (result.error) throw result.error;
    if (result.status !== 0) throw Error(script + " failed with status " + result.status);
    await resetLimits();
  }
  console.log("Report API and browser acceptance passed");
  exitCode = 0;
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  if (serverOutput) console.error(serverOutput.slice(-4000));
  exitCode = 1;
} finally {
  if (child && child.exitCode === null) {
    if (win) spawnSync("taskkill", ["/pid", String(child.pid), "/T", "/F"], { windowsHide: true, stdio: "ignore" });
    else child.kill("SIGINT");
    for (let attempt = 0; attempt < 60 && child.exitCode === null; attempt++) await wait(250);
    if (child.exitCode === null) child.kill("SIGKILL");
  }
  if (temporaryRoot) {
    const pgData = path.join(temporaryRoot, "db");
    if (fs.existsSync(path.join(pgData, "PG_VERSION"))) {
      const pgBin = process.env.MB_LOCAL_PG_BIN || path.join(normalRoot, "pg", "bin");
      const pgCtl = path.join(pgBin, "pg_ctl" + (win ? ".exe" : ""));
      const stopped = spawnSync(pgCtl, ["-D", pgData, "-w", "-m", "fast", "stop"], { windowsHide: true, stdio: "ignore" });
      if (stopped.error || stopped.status !== 0) {
        const status = spawnSync(pgCtl, ["-D", pgData, "status"], { windowsHide: true, stdio: "ignore" });
        if (status.status === 0) {
          console.error("Failed to stop the isolated PostgreSQL instance cleanly");
          exitCode = 1;
        }
      }
    }
    const resolved = path.resolve(temporaryRoot);
    const tempBase = path.resolve(os.tmpdir());
    if (path.dirname(resolved) === tempBase && path.basename(resolved).startsWith("moonbridge-report-ci-")) {
      let removed = false;
      for (let attempt = 0; attempt < 5 && !removed; attempt++) {
        try {
          fs.rmSync(resolved, { recursive: true, force: true });
          removed = true;
        } catch {
          await wait(250);
        }
      }
      if (!removed || fs.existsSync(resolved)) {
        console.error("Report acceptance temporary files remain at " + resolved);
        exitCode = 1;
      } else {
        console.log("Isolated report acceptance environment removed");
      }
    } else {
      console.error("Refusing to remove an unexpected temporary directory: " + resolved);
      exitCode = 1;
    }
  }
}
process.exitCode = exitCode;
