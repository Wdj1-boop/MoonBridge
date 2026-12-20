// Local development supervisor. Both HTTP and background jobs run in MoonBit Native.
import fs from "node:fs";
import path from "node:path";
import { spawn, spawnSync } from "node:child_process";
import { randomUUID, createHmac } from "node:crypto";
import { setTimeout as wait } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import net from "node:net";

process.chdir(fileURLToPath(new URL("../../", import.meta.url)));
const { env } = process;
const win = process.platform === "win32";
const root = path.join(win ? env.LOCALAPPDATA : env.HOME, "MoonBridge-dev");
const host = "127.0.0.1",
  port = Number(env.PORT || 3210);
if (!Number.isInteger(port) || port < 1024 || port > 65535)
  throw Error("Invalid PORT");
const origin = "http://" + host + ":" + port;
const exe = win ? ".exe" : "";
const pgBin = env.MB_LOCAL_PG_BIN || path.join(root, "pg", "bin");
const data = path.join(root, "db");
const database = "moonbridge_local",
  runtime = "mb_local_runtime",
  login = "mb_local_login";
const children = [];
const run = (cmd, args) => {
  const { status, error } = spawnSync(cmd, args, {
    stdio: "inherit",
    windowsHide: true,
  });
  if (error) throw error;
  if (status !== 0) throw Error(cmd + " exited " + status);
};
const npm = (...args) =>
  win
    ? run("cmd.exe", ["/d", "/c", "npm", "--prefix", "apps/console", ...args])
    : run("npm", ["--prefix", "apps/console", ...args]);
function secret(name) {
  const file = path.join(root, name);
  if (!fs.existsSync(file))
    fs.writeFileSync(file, randomUUID() + "\n", { flag: "wx", mode: 0o600 });
  const value = fs.readFileSync(file, "utf8").trim();
  if (value.length < 20) throw Error("Invalid local credential file " + name);
  return value;
}
async function provision() {
  const { default: pg } = await import("pg");
  const { default: YAML } = await import("yaml");
  if (
    fs.existsSync(path.join(data, "PG_VERSION")) &&
    !fs.existsSync(path.join(root, "dbpass"))
  )
    throw Error("Missing dbpass for local cluster");
  const password = secret("dbpass");
  const pgctl = path.join(pgBin, "pg_ctl" + exe);
  if (!fs.existsSync(pgctl))
    throw Error("Set MB_LOCAL_PG_BIN to the PostgreSQL 17 bin directory");
  if (!fs.existsSync(path.join(data, "PG_VERSION"))) {
    run(path.join(pgBin, "initdb" + exe), [
      "-D",
      data,
      "-U",
      "mbtest",
      "--pwfile=" + path.join(root, "dbpass"),
      "--auth=scram-sha-256",
      "--encoding=UTF8",
      "--locale=C",
    ]);
  }
  if (
    spawnSync(pgctl, ["-D", data, "status"], { windowsHide: true }).status !== 0
  )
    run(pgctl, [
      "-D",
      data,
      "-l",
      path.join(root, "db.log"),
      "-o",
      "-h 127.0.0.1 -p 55439",
      "-w",
      "start",
    ]);
  const connect = async (database) => {
    const c = new pg.Client({
      host,
      port: 55439,
      database,
      user: "mbtest",
      password,
      ssl: false,
      connectionTimeoutMillis: 4000,
    });
    await c.connect();
    return c;
  };
  const admin = await connect("postgres");
  try {
    if (
      !(
        await admin.query("select 1 from pg_database where datname=$1", [
          database,
        ])
      ).rowCount
    )
      await admin.query("create database " + database);
  } finally {
    await admin.end();
  }
  const db = await connect(database);
  const key = secret("local-key");
  const derive = (name) => createHmac("sha256", key).update(name).digest("hex");
  const dbPassword = derive("runtime");
  const tokens = {};
  try {
    for (const file of [
      "001_bridge",
      "002_catalog",
      "003_runtime",
      "004_steps",
    ])
      await db.query(
        fs
          .readFileSync("migrations/" + file + ".sql", "utf8")
          .replaceAll("mb_runtime", runtime),
      );
    await db.query("begin");
    if (
      !(await db.query("select 1 from pg_roles where rolname=$1", [login]))
        .rowCount
    )
      await db.query("create role " + login + " login in role " + runtime);
    await db.query("alter role " + login + " password '" + dbPassword + "'");
    const sales = [
      "sales.customer_month",
      "crm.customer_note_update",
      "procurement.supplier_month",
    ];
    const roles = {
      admin: [
        ...sales,
        "approve",
        "operate",
        "resolve",
        "catalog",
        "publish",
        "audit",
      ],
      sales,
      finance: [...sales, "approve", "publish", "audit"],
    };
    for (const [name, scopes] of Object.entries(roles)) {
      const token = derive("user:" + name);
      tokens["MB_LOCAL_" + name.toUpperCase()] = token;
      await db.query(
        "insert into bridge.bindings as b(subject,department,client,token_hash,person_scopes,client_scopes,agent_scopes,valid_until) values($1,'sales-east','console',sha256(convert_to($2,'UTF8')),$3,$3,$3,'infinity') " +
          "on conflict(subject,client,agent) do update set token_hash=excluded.token_hash,person_scopes=excluded.person_scopes,client_scopes=excluded.client_scopes,agent_scopes=excluded.agent_scopes " +
          "where b.token_hash is distinct from excluded.token_hash or b.person_scopes is distinct from excluded.person_scopes",
        [name, token, scopes],
      );
    }
    await db.query(
      "create schema if not exists sandbox; " +
        "create table if not exists sandbox.samples(source text primary key,payload jsonb not null); " +
        "create table if not exists sandbox.customer(id int primary key,version int not null,note text not null); " +
        "create table if not exists sandbox.receipts(id text primary key,receipt jsonb not null); " +
        "insert into sandbox.customer values (1,7,'每月末对账') on conflict do nothing; " +
        "grant usage on schema sandbox to mb_local_runtime; grant select on all tables in schema sandbox to mb_local_runtime; " +
        "grant update on sandbox.customer to mb_local_runtime; grant insert on sandbox.receipts to mb_local_runtime;",
    );
    const { rows } = YAML.parse(
      fs.readFileSync("docs/design/erp-pilot.yaml", "utf8"),
    );
    rows.purchases = [
      {
        supplierId: "V-102",
        department: "sales-east",
        purchaseId: "P1",
        state: "CONFIRMED",
        orderedAt: rows.orders[0].placedAt,
      },
    ];
    for (const [source, items] of Object.entries(rows))
      await db.query(
        "insert into sandbox.samples values($1,$2) on conflict(source) do update set payload=excluded.payload",
        [source, JSON.stringify(items)],
      );
    await db.query("commit");
  } finally {
    await db.end();
  }
  return { tokens, dbPassword };
}
function stop() {
  for (const child of children)
    if (child.exitCode === null && !child.killed) child.kill();
}
async function health() {
  try {
    return await (
      await fetch(origin + "/health", { signal: AbortSignal.timeout(1200) })
    ).json();
  } catch {
    return null;
  }
}
async function main() {
  if (env.MB_MODE === "production")
    throw Error("Local demo disabled in production. Use deploy/README.md");
  const existing = await health();
  if (existing?.localDemo && existing?.service === "MoonBridge Native") {
    if (process.argv.includes("--smoke")) {
      const { smoke } = await import("./local-smoke.mjs");
      await smoke(origin);
    }
    console.log("MoonBridge Native already running at " + origin);
    return;
  }
  await new Promise((resolve, reject) => {
    const probe = net.createServer();
    probe.once("error", () =>
      reject(
        Error(
          "Port " +
            port +
            " is occupied. Stop the old server or choose a different PORT.",
        ),
      ),
    );
    probe.listen(port, host, () => probe.close(resolve));
  });
  for (const k of Object.keys(env)) if (/^(PG|MB_)/i.test(k)) delete env[k];
  fs.mkdirSync(root, { recursive: true, mode: 0o700 });
  if (fs.existsSync(path.join(root, "moon", "bin", "moon" + exe)))
    env.MOON_HOME = path.join(root, "moon");
  if (env.MOON_HOME)
    env.PATH = path.join(env.MOON_HOME, "bin") + path.delimiter + env.PATH;
  const moon = env.MOON || "moon";
  if (process.argv.includes("--test")) {
    run(moon, ["check", "--target", "native", "--deny-warn"]);
    run(moon, ["test", "--target", "native", "kernel", "backend"]);
    run(moon, ["test", "--target", "wasm", "kernel"]);
  }
  run(moon, [
    "build",
    "--target",
    "native",
    "--release",
    "apps/api",
    "apps/worker",
  ]);
  if (!fs.existsSync("apps/console/node_modules/.bin/vite"))
    npm("ci", "--include=dev", "--no-audit", "--no-fund");
  npm("run", "build");
  const index = fs.readFileSync("apps/console/dist/index.html", "utf8");
  const js = index.match(/src="(\/assets\/[\w-]+\.js)"/)?.[1],
    css = index.match(/href="(\/assets\/[\w-]+\.css)"/)?.[1];
  if (!js || !css) throw Error("Missing console build assets");
  const { tokens, dbPassword } = await provision();
  const shared = {
    ...env,
    PGHOST: host,
    PGPORT: "55439",
    PGDATABASE: database,
    PGUSER: login,
    PGPASSWORD: dbPassword,
    MB_LIBPQ: path.join(pgBin, "libpq.dll"),
    MB_MODE: "test",
    MB_LOCAL_DEMO: "1",
    MB_LISTEN: host + ":" + port,
    MB_ORIGIN: origin,
    MB_ERP_ID: "local",
    MB_WRITE_CONTRACT: "verified",
  };
  const launch = (name, extra = {}) => {
    const child = spawn(
      path.resolve("_build/native/release/build/apps", name, name + exe),
      [],
      { windowsHide: true, stdio: "inherit", env: { ...shared, ...extra } },
    );
    children.push(child);
    child.on("error", (err) => {
      console.error(err.message);
      process.exitCode = 1;
      stop();
    });
    child.on("exit", (code) => {
      if (!child.killed) {
        console.error(name + " exited " + code);
        process.exitCode = 1;
        stop();
      }
    });
  };
  process.once("SIGINT", stop);
  process.once("SIGTERM", stop);
  launch("api", {
    ...tokens,
    MB_LOCAL_PASSWORD: "Demo@12345",
    MB_LOCAL_JS: js,
    MB_LOCAL_CSS: css,
  });
  for (let i = 0; i < 60; i++) {
    if (children.some((c) => c.killed || c.exitCode !== null))
      throw Error("Native API exited");
    if ((await health())?.localDemo && (await fetch(origin + "/ready")).ok) {
      launch("worker");
      console.log(
        "MoonBridge Native | " +
          origin +
          " | local demo: admin / Demo@12345 | Ctrl+C to stop",
      );
      if (process.argv.includes("--smoke")) {
        const { smoke } = await import("./local-smoke.mjs");
        await smoke(origin);
        stop();
      }
      return;
    }
    await wait(150);
  }
  throw Error("Native readiness timeout");
}
main().catch((error) => {
  stop();
  console.error(error.message);
  process.exitCode = 1;
});
