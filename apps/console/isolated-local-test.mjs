// Run browser acceptance against an isolated, disposable MoonBridge environment.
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
const temporaryRoot = fs.mkdtempSync(path.join(os.tmpdir(), "moonbridge-smoke-"));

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
try {
  const [apiPort, pgPort, remotePort, t100Port] = await availablePorts(4);
  const pgBin = process.env.MB_LOCAL_PG_BIN || path.join(normalRoot, "pg", "bin");
  const moonHome = process.env.MOON_HOME || path.join(normalRoot, "moon");
  console.log(`Starting isolated MoonBridge acceptance at http://127.0.0.1:${apiPort}`);
  const child = spawn(process.execPath, ["apps/console/local.mjs", "--test", "--smoke"], {
    windowsHide: true,
    stdio: "inherit",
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
      MOON_HOME: moonHome,
    },
  });
  exitCode = await new Promise((resolve, reject) => {
    child.once("error", reject);
    child.once("exit", code => resolve(code ?? 1));
  });
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
} finally {
  const pgData = path.join(temporaryRoot, "db");
  if (fs.existsSync(path.join(pgData, "PG_VERSION"))) {
    const pgCtl = path.join(process.env.MB_LOCAL_PG_BIN || path.join(normalRoot, "pg", "bin"), "pg_ctl" + (win ? ".exe" : ""));
    const stopped = spawnSync(pgCtl, ["-D", pgData, "-w", "-m", "fast", "stop"], { windowsHide: true, stdio: "inherit" });
    if (stopped.error || stopped.status !== 0) {
      const status = spawnSync(pgCtl, ["-D", pgData, "status"], { windowsHide: true, stdio: "ignore" });
      if (status.status === 0) {
        console.error("Failed to stop the isolated PostgreSQL instance cleanly");
        exitCode = 1;
      }
    }
  }
  const resolved = path.resolve(temporaryRoot);
  if (path.dirname(resolved) !== path.resolve(os.tmpdir()) || !path.basename(resolved).startsWith("moonbridge-smoke-")) {
    throw Error("Refusing to remove an unexpected temporary directory: " + resolved);
  }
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
    console.error("Isolated test files remain at " + resolved);
    exitCode = 1;
  } else {
    console.log("Isolated acceptance environment removed");
  }
}
process.exitCode = exitCode;
