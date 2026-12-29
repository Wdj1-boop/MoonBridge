import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import net from "node:net";
import { createServer } from "node:http";
import { spawn, spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { randomUUID } from "node:crypto";
import { applyMigrations, migrationFiles } from "./migrations.mjs";
import { scanSource, createRemoteWorker, remoteWorkerStartConfig, sshHostKeyTarget, parseSshHostKeyScan } from "../remote-worker/index.mjs";
import { t100AdapterStartConfig } from "../../examples/t100-adapter/index.mjs";

const require = createRequire(new URL("./package.json", import.meta.url));
const pg = require("pg");
const temp = fs.mkdtempSync(path.join(os.tmpdir(), "moonbridge-qa-regression-"));
const admin = new pg.Client({ database: "postgres" });
const databases = [], roles = [], children = [];
// Derive the expected migration set from the authoritative manifest so a new
// migration cannot silently drift away from this regression's assertions.
const expectedMigrations = migrationFiles("migrations").map(file => file.version);
const envBase = { ...process.env };
assert.equal(envBase.PGHOST, "127.0.0.1");
const results = [];
const pass = name => { results.push(name); console.log("PASS", name); };
const createDatabase = async prefix => {
  const name = `${prefix}_${randomUUID().replaceAll("-", "")}`;
  const role = `${name}_runtime`;
  await admin.query("create database " + name);
  databases.push(name); roles.push(role);
  return { name, role };
};
const freePort = async () => {
  const probe = net.createServer();
  await new Promise(resolve => probe.listen(0, "127.0.0.1", resolve));
  const port = probe.address().port;
  await new Promise(resolve => probe.close(resolve));
  return port;
};
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

try {
  await admin.connect();
  // First migration and its ledger must roll back together when the ledger insert fails.
  {
    const { name, role } = await createDatabase("mb_qa_atomic");
    const db = new pg.Client({ database: name });
    await db.connect();
    const original = db.query.bind(db);
    let injected = false;
    db.query = (...args) => {
      if (!injected && String(args[0]).includes("insert into public.moonbridge_migrations")) {
        injected = true;
        throw Error("simulated ledger interruption");
      }
      return original(...args);
    };
    await assert.rejects(applyMigrations(db, { runtimeRole: role }), /simulated ledger interruption/);
    const tables = await db.query("select to_regclass('bridge.settings') as present");
    assert.equal(tables.rows[0].present, null);
    const ledger = await db.query("select count(*)::int as count from public.moonbridge_migrations");
    assert.equal(ledger.rows[0].count, 0);
    db.query = original;
    const result = await applyMigrations(db, { runtimeRole: role });
    assert.deepEqual(result.applied.map(item => item.version), expectedMigrations);
    await db.end();
    pass("first migration rollback and retry");
  }
  // Controlled repair adopts a partially initialized database only with explicit database confirmation.
  {
    const { name, role } = await createDatabase("mb_qa_repair");
    const db = new pg.Client({ database: name });
    await db.connect();
    const baseMigration = migrationFiles("migrations").find(file => file.version === 1);
    await db.query(baseMigration.sql.replaceAll("mb_runtime", role));
    await db.end();
    const result = spawnSync(process.execPath, ["apps/console/migrate.mjs"], {
      env: { ...envBase, PGDATABASE: name, MB_MIGRATE_EXPECT_DATABASE: name, MB_MIGRATE_REPAIR: "1", MB_MIGRATE_RUNTIME_ROLE: role },
      encoding: "utf8", timeout: 30000,
    });
    assert.equal(result.status, 0, result.stderr);
    const check = new pg.Client({ database: name });
    await check.connect();
    const count = await check.query("select count(*)::int as count from public.moonbridge_migrations");
    assert.equal(count.rows[0].count, expectedMigrations.length);
    const versions = await check.query("select version from public.moonbridge_migrations order by version");
    assert.deepEqual(versions.rows.map(row => row.version), expectedMigrations);
    await check.end();
    pass("controlled baseline repair");
  }
  // Inactive legacy knowledge must stay archived after every backfill.
  {
    const { name, role } = await createDatabase("mb_qa_knowledge");
    const db = new pg.Client({ database: name });
    await db.connect();
    await applyMigrations(db, { runtimeRole: role });
    await db.query("insert into bridge.knowledge_documents(id,department,scope,title,content,active) values('inactive-doc','sales-east','model','停用旧知识','不得重新激活',false),('active-doc','sales-east','model','有效知识','允许检索',true)");
    await applyMigrations(db, { runtimeRole: role });
    const rows = await db.query("select source_ref,status from bridge.rag_documents order by source_ref");
    assert.deepEqual(rows.rows, [{ source_ref: "active-doc", status: "ready" }, { source_ref: "inactive-doc", status: "archived" }]);
    await db.end();
    pass("legacy knowledge active mapping");
  }
  // A later commit with a smaller sequence must still be archived.
  {
    const { name, role } = await createDatabase("mb_qa_audit");
    const db = new pg.Client({ database: name });
    await db.connect();
    await applyMigrations(db, { runtimeRole: role });
    const archive = path.join(temp, "audit");
    const env = { ...envBase, PGDATABASE: name, MB_EXPECT_DATABASE: name, MB_AUDIT_ARCHIVE_DIR: archive };
    const first = new pg.Client({ database: name });
    const second = new pg.Client({ database: name });
    await first.connect(); await second.connect();
    const lateId = randomUUID(), earlyId = randomUUID();
    await first.query("begin");
    await first.query("insert into bridge.events(eid,actor,ref,action,details) values($1,'qa','late','test', '{}')", [lateId]);
    await second.query("insert into bridge.events(eid,actor,ref,action,details) values($1,'qa','early','test', '{}')", [earlyId]);
    let result = spawnSync(process.execPath, ["deploy/audit-archive.mjs"], { env, encoding: "utf8", timeout: 30000 });
    assert.equal(result.status, 0, result.stderr);
    await first.query("commit");
    result = spawnSync(process.execPath, ["deploy/audit-archive.mjs"], { env, encoding: "utf8", timeout: 30000 });
    assert.equal(result.status, 0, result.stderr);
    const contents = fs.readdirSync(archive).filter(file => file.endsWith(".jsonl")).map(file => fs.readFileSync(path.join(archive, file), "utf8")).join("\n");
    assert.ok(contents.includes(lateId) && contents.includes(earlyId));
    await first.end(); await second.end(); await db.end();
    pass("out-of-order audit archive");
  }
  // SQL*Plus injection and secret leakage are blocked without a real Oracle instance.
  {
    const stub = path.join(temp, "sqlplus.c");
    fs.writeFileSync(stub, '#include <stdio.h>\nint main(void){char b[4096];size_t n=fread(b,1,sizeof b,stdin);fwrite(b,1,n,stderr);return 1;}\n');
    if (process.platform === "win32") {
      const vcvars = [
        process.env.ProgramFiles,
        process.env["ProgramFiles(x86)"],
      ].filter(Boolean).flatMap(root => ["BuildTools", "Community", "Professional", "Enterprise"].map(edition =>
        path.join(root, "Microsoft Visual Studio", "2022", edition, "VC", "Auxiliary", "Build", "vcvars64.bat"),
      )).find(candidate => fs.existsSync(candidate));
      assert.ok(vcvars, "Visual Studio 2022 C++ build environment is required for this regression");
      const output = path.join(temp, "sqlplus.exe");
      const compiled = spawnSync("cmd.exe", ["/d", "/c", "call", vcvars, "&&", "cl", "/nologo", `/Fe${output}`, `/Fo${path.join(temp, "sqlplus.obj")}`, stub], { encoding: "utf8", timeout: 30000 });
      assert.equal(compiled.status, 0, compiled.stderr || compiled.stdout);
    } else {
      const compiled = spawnSync("cc", ["-x", "c", "-o", path.join(temp, "sqlplus"), stub], { encoding: "utf8", timeout: 30000 });
      assert.equal(compiled.status, 0, compiled.stderr);
    }
    const previousPath = process.env.PATH;
    process.env.PATH = temp + path.delimiter + previousPath;
    process.env.MB_T100_SQLPLUS_ENABLED = "1";
    const source = { sourceType: "t100_metadata", rootPath: "ERPUSER", username: "ERPUSER", host: "db.internal", repository: "ORCL", port: 1521, baseUrl: "https://erp.example", privateKey: "QA_FAKE_SECRET_DO_NOT_USE" };
    await assert.rejects(scanSource({ ...source, privateKey: source.privateKey + "\nDELETE FROM ERP_ORDERS WHERE 1=1; --POC\nexit" }), error => {
      assert.match(error.message, /T100_CONNECTION_PARAMETER_INVALID:password/);
      return true;
    });
    await assert.rejects(scanSource(source), error => {
      assert.equal(error.message.includes(source.privateKey), false);
      assert.equal(error.message.includes("connect ERPUSER"), false);
      return true;
    });
    const token = randomUUID() + randomUUID();
    const worker = createRemoteWorker(token);
    const port = await freePort();
    await new Promise(resolve => worker.listen(port, "127.0.0.1", resolve));
    children.push(worker);
    const auth = { Authorization: `Bearer ${token}`, "Content-Type": "application/json" };
    let response = await fetch(`http://127.0.0.1:${port}/snapshot`, { method: "PUT", headers: auth });
    assert.equal(response.status, 405);
    response = await fetch(`http://127.0.0.1:${port}/snapshot`, { method: "POST", headers: auth, body: "{bad json" });
    assert.equal(response.status, 422);
    assert.equal((await response.json()).error, "REMOTE_WORKER_BODY_INVALID");
    response = await fetch(`http://127.0.0.1:${port}/snapshot`, { method: "POST", headers: auth, body: JSON.stringify({ sourceType: "unsupported", privateKey: source.privateKey }) });
    assert.equal(response.status, 422);
    assert.equal((await response.json()).error, "REMOTE_SOURCE_TYPE_INVALID");
    response = await fetch(`http://127.0.0.1:${port}/test`, { method: "POST", headers: auth, body: JSON.stringify(source) });
    assert.equal(response.status, 422);
    const failed = await response.json();
    assert.equal(failed.error.includes(source.privateKey), false);
    assert.equal(failed.error.includes("connect ERPUSER"), false);
    response = await fetch(`http://127.0.0.1:${port}/snapshot`, { method: "POST", headers: auth, body: "x".repeat(2 * 1024 * 1024 + 1) });
    assert.equal(response.status, 413);
    assert.equal((await response.json()).error, "REMOTE_WORKER_BODY_LIMIT");
    response = await fetch(`http://127.0.0.1:${port}/health`);
    assert.equal(response.status, 200);
    await new Promise(resolve => worker.close(resolve));
    process.env.PATH = previousPath;
    delete process.env.MB_T100_SQLPLUS_ENABLED;
    pass("SQLPlus injection, redaction and worker error handling");
  }
  // Remote worker startup config rejects malformed listener settings before binding.
  {
    const validToken = "t".repeat(32);
    assert.deepEqual(remoteWorkerStartConfig({ MB_REMOTE_WORKER_TOKEN: validToken }), { port: 3211, token: validToken });
    assert.deepEqual(remoteWorkerStartConfig({ MB_REMOTE_WORKER_TOKEN: validToken, MB_REMOTE_WORKER_PORT: "3212" }), { port: 3212, token: validToken });
    for (const badPort of ["0", "03211", "65536", "abc", " 3211", "3211.0", "3211\n"]) {
      assert.throws(() => remoteWorkerStartConfig({ MB_REMOTE_WORKER_TOKEN: validToken, MB_REMOTE_WORKER_PORT: badPort }), /MB_REMOTE_WORKER_PORT/);
    }
    for (const badToken of ["short", "t".repeat(513), validToken + " ", validToken + "\n", "中文".repeat(20)]) {
      assert.throws(() => remoteWorkerStartConfig({ MB_REMOTE_WORKER_TOKEN: badToken }), /MB_REMOTE_WORKER_TOKEN/);
    }
    assert.throws(() => remoteWorkerStartConfig({}), /MB_REMOTE_WORKER_TOKEN/);
    assert.throws(() => createRemoteWorker(validToken + " "), /MB_REMOTE_WORKER_TOKEN/);
    const badStart = spawnSync(process.execPath, ["apps/remote-worker/index.mjs"], {
      env: { ...envBase, MB_REMOTE_WORKER_TOKEN: validToken, MB_REMOTE_WORKER_PORT: "0" },
      encoding: "utf8", timeout: 10000,
    });
    assert.notEqual(badStart.status, 0);
    assert.match(badStart.stderr, /MB_REMOTE_WORKER_PORT/);
    pass("remote worker startup configuration validation");
  }
  // Remote metadata fetches enforce size/URL/connection error semantics.
  {
    const server = createServer((request, response) => {
      response.on("error", () => {});
      if (request.url === "/big") {
        response.writeHead(200, { "Content-Type": "application/xml" });
        const chunk = "x".repeat(64 * 1024);
        for (let index = 0; index < 70; index++) response.write(chunk);
        response.end();
        return;
      }
      if (request.url === "/abort") {
        response.writeHead(200, { "Content-Type": "application/xml" });
        response.write("<definitions");
        response.destroy();
        return;
      }
      if (request.url === "/wsdl") {
        response.writeHead(200, { "Content-Type": "application/xml" });
        response.end('<definitions><portType><operation name="queryOrders"/></portType></definitions>');
        return;
      }
      response.writeHead(404);
      response.end();
    });
    const port = await freePort();
    await new Promise(resolve => server.listen(port, "127.0.0.1", resolve));
    children.push(server);
    const base = `http://127.0.0.1:${port}`;
    const scan = url => scanSource({ sourceType: "t100_webservice", repository: url, name: "qa" });
    await assert.rejects(scan("file:///tmp/wsdl.xml"), /T100_URL_INVALID/);
    await assert.rejects(scan(`${base}/big`), /T100_METADATA_LIMIT/);
    await assert.rejects(scan(`${base}/abort`), /T100_CONNECTION_FAILED/);
    const scanned = await scan(`${base}/wsdl`);
    assert.equal(scanned.interfacesFound, 1);
    pass("remote metadata fetch limits and connection errors");
  }
  // SSH host-key discovery parses and fingerprints only the requested host's public keys.
  {
    assert.deepEqual(sshHostKeyTarget({ sourceType: "sftp", host: "server.example", port: 22 }), { host: "server.example", port: 22 });
    assert.deepEqual(sshHostKeyTarget({ sourceType: "git_ssh", repository: "git@example.com:group/project.git", port: 22 }), { host: "example.com", port: 22 });
    assert.deepEqual(sshHostKeyTarget({ sourceType: "git_ssh", repository: "ssh://git@example.com:2222/group/project.git", port: 22 }), { host: "example.com", port: 2222 });
    assert.throws(() => sshHostKeyTarget({ sourceType: "sftp", host: "-bad", port: 22 }), /REMOTE_HOST_INVALID/);
    assert.throws(() => sshHostKeyTarget({ sourceType: "t100_adapter" }), /REMOTE_HOST_KEY_SOURCE_UNSUPPORTED/);
    const publicKey = Buffer.from("moonbridge-test-host-public-key").toString("base64");
    const parsed = parseSshHostKeyScan(`# comment
server.example ssh-ed25519 ${publicKey}
`, { host: "server.example", port: 22 });
    assert.equal(parsed.keyType, "ssh-ed25519");
    assert.match(parsed.fingerprint, /^SHA256:/);
    assert.equal(parsed.knownHosts, `server.example ssh-ed25519 ${publicKey}
`);
    assert.equal(parsed.keys.length, 1);
    assert.throws(() => parseSshHostKeyScan(`other.example ssh-ed25519 ${publicKey}`, { host: "server.example", port: 22 }), /REMOTE_HOST_KEY_RESPONSE_INVALID/);
    assert.throws(() => parseSshHostKeyScan("server.example ssh-dss short", { host: "server.example", port: 22 }), /REMOTE_HOST_KEY_RESPONSE_INVALID/);
    assert.throws(() => parseSshHostKeyScan("# no keys", { host: "server.example", port: 22 }), /REMOTE_HOST_KEY_NOT_FOUND/);
    pass("SSH host-key target, parsing and SHA256 fingerprints");
  }

  // T100 adapter declares its real auth mode and validates the complete input schema.
  {
    const port = await freePort();
    const token = "qa-t100-token-1234567890abcdefgh";
    const child = spawn(process.execPath, ["examples/t100-adapter/index.mjs"], { env: { ...envBase, T100_ADAPTER_PORT: String(port), T100_ALLOW_DEMO: "0", T100_ADAPTER_TOKEN: token }, stdio: "ignore" });
    children.push(child);
    for (let i = 0; i < 50; i++) {
      try { if ((await fetch(`http://127.0.0.1:${port}/health`)).ok) break; } catch {}
      await wait(100);
    }
    let response = await fetch(`http://127.0.0.1:${port}/metadata`);
    assert.equal(response.status, 401);
    response = await fetch(`http://127.0.0.1:${port}/metadata`, { headers: { Authorization: `Bearer ${token}` } });
    const metadata = await response.json();
    assert.equal(metadata.service.authType, "bearer");
    response = await fetch(`http://127.0.0.1:${port}/operations/queryCustomerOrders`, { method: "POST", headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` }, body: JSON.stringify({ customerId: { bad: 1 }, month: "2026-11" }) });
    assert.equal(response.status, 422);
    child.kill();
    pass("T100 adapter auth and input contract");
  }
  // T100 adapter startup configuration fails closed before binding.
  {
    const validToken = "t".repeat(32);
    assert.deepEqual(t100AdapterStartConfig({ T100_ADAPTER_TOKEN: validToken }), { port: 3212, demo: false, token: validToken, publicUrl: "http://127.0.0.1:3212" });
    assert.deepEqual(t100AdapterStartConfig({ T100_ADAPTER_TOKEN: validToken, T100_ADAPTER_PORT: "3213", T100_PUBLIC_URL: "https://adapter.example.com" }), { port: 3213, demo: false, token: validToken, publicUrl: "https://adapter.example.com" });
    assert.deepEqual(t100AdapterStartConfig({ T100_ALLOW_DEMO: "1" }), { port: 3212, demo: true, token: "", publicUrl: "http://127.0.0.1:3212" });
    for (const badPort of ["0", "03212", "65536", "abc", " 3212", "3212.0", "3212\n"]) {
      assert.throws(() => t100AdapterStartConfig({ T100_ALLOW_DEMO: "1", T100_ADAPTER_PORT: badPort }), /T100_ADAPTER_PORT/);
    }
    for (const badToken of ["short", "t".repeat(513), validToken + " ", validToken + "\n", "中文".repeat(20)]) {
      assert.throws(() => t100AdapterStartConfig({ T100_ADAPTER_TOKEN: badToken }), /T100_ADAPTER_TOKEN/);
    }
    assert.throws(() => t100AdapterStartConfig({}), /T100_ADAPTER_TOKEN/);
    assert.throws(() => t100AdapterStartConfig({ T100_ADAPTER_TOKEN: validToken, T100_ALLOW_DEMO: "true" }), /T100_ALLOW_DEMO/);
    for (const badUrl of ["ftp://adapter.example.com", "http://adapter.example.com", "https://user:pass@adapter.example.com", "https://adapter.example.com/?x=1", "https://adapter.example.com/#frag", "https://169.254.169.254", "not a url"]) {
      assert.throws(() => t100AdapterStartConfig({ T100_ADAPTER_TOKEN: validToken, T100_PUBLIC_URL: badUrl }), /T100_PUBLIC_URL/);
    }
    assert.throws(() => t100AdapterStartConfig({ T100_ALLOW_DEMO: "1", T100_PUBLIC_URL: "https://adapter.example.com" }), /T100_PUBLIC_URL/);
    const badStart = spawnSync(process.execPath, ["examples/t100-adapter/index.mjs"], {
      env: { ...envBase, T100_ADAPTER_PORT: "0", T100_ALLOW_DEMO: "1" }, encoding: "utf8", timeout: 10000,
    });
    assert.notEqual(badStart.status, 0);
    assert.match(badStart.stderr, /T100_ADAPTER_PORT/);
    pass("T100 adapter startup configuration validation");
  }
  // Existing output directories fail before any build work starts (PowerShell-only test).
  const powershell = spawnSync("pwsh", ["-NoProfile", "-Command", "exit 0"], { encoding: "utf8" });
  if (powershell.error?.code === "ENOENT") {
    console.log("SKIP release output fast precheck (pwsh unavailable)");
  } else {
    const started = Date.now();
    const result = spawnSync("pwsh", ["-NoProfile", "-File", "deploy/build.ps1", "-OutputDirectory", temp], { encoding: "utf8", timeout: 5000 });
    assert.notEqual(result.status, 0);
    assert.ok(Date.now() - started < 5000);
    assert.match(result.stderr, /unused release directory/);
    pass("release output fast precheck");
  }
  console.log(JSON.stringify({ ok: true, results }, null, 2));
} finally {
  for (const child of children) {
    try {
      if (child.kill) child.kill();
      else if (child.close) child.close();
    } catch {}
  }
  for (const name of databases) await admin.query("drop database if exists " + name).catch(() => {});
  for (const role of roles) await admin.query("drop role if exists " + role).catch(() => {});
  await admin.end().catch(() => {});
  fs.rmSync(temp, { recursive: true, force: true });
}
