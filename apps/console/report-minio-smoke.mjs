// End-to-end report export MinIO object storage acceptance (isolated instance only).
if (process.env.MB_LOCAL_ISOLATED !== "1") {
  throw Error("MinIO report smoke requires an isolated instance (MB_LOCAL_ISOLATED=1).");
}
import assert from "node:assert/strict";
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { createHash, createHmac, timingSafeEqual, randomUUID } from "node:crypto";
import pg from "pg";

const origin = (process.env.MB_REPORT_ORIGIN || process.env.MB_REPORT_BASE || "http://127.0.0.1:3210").replace(/\/$/, "");
const password = process.env.MB_LOCAL_PASSWORD || "Demo@12345";
const ACCESS = "minio-ci-access-key-01";
const SECRET = "minio-ci-secret-key-0123456789abcdef";
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const sha256Hex = data => createHash("sha256").update(data).digest("hex");
const hmac = (key, data) => createHmac("sha256", key).update(data).digest();

const dbPassFile = path.join(process.env.MB_LOCAL_ROOT || "", "dbpass");
const pgClient = new pg.Client({
  host: "127.0.0.1",
  port: Number(process.env.MB_LOCAL_PG_PORT || 0),
  database: "moonbridge_local",
  user: "mbtest",
  password: fs.existsSync(dbPassFile) ? fs.readFileSync(dbPassFile, "utf8").trim() : "",
  ssl: false,
});

function verifySigV4(req, body) {
  const auth = String(req.headers.authorization || "");
  const match = auth.match(/^AWS4-HMAC-SHA256 Credential=([^/]+)\/(\d{8})\/([^/]+)\/s3\/aws4_request, SignedHeaders=([^,]+), Signature=([0-9a-f]{64})$/);
  if (!match) return false;
  const [, accessKey, dateStamp, region, signedHeaders, signature] = match;
  if (accessKey !== ACCESS || signedHeaders !== "host;x-amz-content-sha256;x-amz-date") return false;
  const amzDate = String(req.headers["x-amz-date"] || "");
  const payloadHash = String(req.headers["x-amz-content-sha256"] || "");
  if (sha256Hex(body) !== payloadHash) return false;
  const rawPath = (req.url || "").split("?")[0];
  const canonicalHeaders = `host:${req.headers.host}\nx-amz-content-sha256:${payloadHash}\nx-amz-date:${amzDate}\n`;
  const canonicalRequest = `${req.method}\n${rawPath}\n\n${canonicalHeaders}\n${signedHeaders}\n${payloadHash}`;
  const scope = `${dateStamp}/${region}/s3/aws4_request`;
  const stringToSign = `AWS4-HMAC-SHA256\n${amzDate}\n${scope}\n${sha256Hex(Buffer.from(canonicalRequest, "utf8"))}`;
  const kDate = hmac(Buffer.from("AWS4" + SECRET, "utf8"), dateStamp);
  const kRegion = hmac(kDate, region);
  const kService = hmac(kRegion, "s3");
  const kSigning = hmac(kService, "aws4_request");
  const expected = createHmac("sha256", kSigning).update(stringToSign).digest();
  const actual = Buffer.from(signature, "hex");
  return expected.length === actual.length && timingSafeEqual(expected, actual);
}

const buckets = new Set();
const objects = new Map();
const stats = { requests: 0, objectPuts: 0, objectGets: 0, deletes: 0, bucketHeads: 0, authFailures: 0, failPutCount: 0 };
let failPut = false;

function send(res, status, body = Buffer.alloc(0), type = "application/xml") {
  const buf = Buffer.isBuffer(body) ? body : Buffer.from(String(body));
  res.writeHead(status, { "Content-Type": type, "Content-Length": String(buf.length) });
  res.end(buf);
}

const minioServer = http.createServer(async (req, res) => {
  stats.requests += 1;
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  const body = Buffer.concat(chunks);
  if (!verifySigV4(req, body)) {
    stats.authFailures += 1;
    return send(res, 403, "<Error><Code>SignatureDoesNotMatch</Code></Error>");
  }
  const pathname = (req.url || "").split("?")[0];
  let segments = [];
  try { segments = pathname.split("/").filter(Boolean).map(part => decodeURIComponent(part)); }
  catch { return send(res, 400, "<Error><Code>InvalidURI</Code></Error>"); }
  const bucket = segments[0] || "";
  if (!bucket) return send(res, 400, "<Error><Code>InvalidBucketName</Code></Error>");

  if (req.method === "HEAD" && segments.length === 1) {
    stats.bucketHeads += 1;
    return send(res, buckets.has(bucket) ? 200 : 404);
  }
  if (req.method === "PUT" && segments.length === 1) {
    buckets.add(bucket);
    return send(res, 200);
  }
  const key = segments.slice(1).join("/");
  if (!key) return send(res, 400, "<Error><Code>InvalidObjectName</Code></Error>");
  const mapKey = `${bucket}/${key}`;
  if (req.method === "PUT") {
    if (failPut) {
      stats.failPutCount += 1;
      return send(res, 503, "<Error><Code>SlowDown</Code></Error>");
    }
    if (!buckets.has(bucket)) return send(res, 404, "<Error><Code>NoSuchBucket</Code></Error>");
    objects.set(mapKey, Buffer.from(body));
    stats.objectPuts += 1;
    res.setHeader("ETag", `"${sha256Hex(body)}"`);
    return send(res, 200);
  }
  if (req.method === "GET") {
    stats.objectGets += 1;
    const stored = objects.get(mapKey);
    if (!stored) return send(res, 404, "<Error><Code>NoSuchKey</Code></Error>");
    return send(res, 200, stored, "application/octet-stream");
  }
  if (req.method === "DELETE") {
    stats.deletes += 1;
    objects.delete(mapKey);
    return send(res, 204);
  }
  return send(res, 405, "<Error><Code>MethodNotAllowed</Code></Error>");
});

async function request(token, department, method, route, body, expected) {
  const headers = {
    Accept: "application/json",
    "Content-Type": "application/json",
    Origin: origin,
    ...(token ? { Authorization: `Bearer ${token}`, "X-MoonBridge-Department": department } : {}),
    ...(method === "POST" ? { "Idempotency-Key": randomUUID() } : {}),
  };
  const response = await fetch(`${origin}/api/v1/${route}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  const data = text ? JSON.parse(text) : {};
  if (expected !== undefined) assert.equal(response.status, expected, `${method} ${route}: expected ${expected}, got ${response.status} ${text}`);
  else assert.ok(response.status >= 200 && response.status < 300, `${method} ${route}: ${response.status} ${text}`);
  return data;
}

async function downloadExport(actor, id, expectedStatus = 200) {
  const response = await fetch(`${origin}/api/v1/report-exports/${id}/download`, {
    headers: { Authorization: `Bearer ${actor.token}`, "X-MoonBridge-Department": actor.department, Origin: origin },
  });
  const bytes = Buffer.from(await response.arrayBuffer());
  assert.equal(response.status, expectedStatus, `download ${id}: expected ${expectedStatus}, got ${response.status} ${bytes.toString("utf8").slice(0, 300)}`);
  return { bytes, headers: response.headers };
}

const login = async (username, dept = "") => {
  const headers = { "Content-Type": "application/json", Origin: origin, ...(dept ? { "X-MoonBridge-Department": dept } : {}) };
  const response = await fetch(`${origin}/api/v1/local-login`, {
    method: "POST",
    headers,
    body: JSON.stringify({ username, password }),
  });
  assert.equal(response.status, 200, "login failed for " + username);
  const body = await response.json();
  return { token: body.token, department: body.department };
};

async function waitRun(actor, runId, timeoutMs = 30000) {
  const deadline = Date.now() + timeoutMs;
  let run;
  while (Date.now() < deadline) {
    run = await request(actor.token, actor.department, "GET", `reports/runs/${runId}`);
    if (["COMPLETED", "PARTIAL", "FAILED", "PERMISSION_DENIED"].includes(run.state)) return run;
    await sleep(300);
  }
  throw new Error("report run did not complete: " + JSON.stringify(run?.state));
}

async function exportRow(exportId) {
  const r = await pgClient.query("select storage_backend,object_sync_status,content,object_bucket,object_key,object_sha256,object_size_bytes::text as object_size_bytes,object_attempts,object_error,file_status from bridge.report_exports where id=$1", [exportId]);
  assert.equal(r.rows.length, 1);
  return r.rows[0];
}

async function waitDbExport(exportId, predicate, timeoutMs = 30000, label = "") {
  const deadline = Date.now() + timeoutMs;
  let row;
  while (Date.now() < deadline) {
    row = await exportRow(exportId);
    if (predicate(row)) return row;
    await sleep(300);
  }
  throw new Error(`export ${exportId} did not reach expected state (${label}): ${JSON.stringify({ ...row, content: row?.content ? "<non-empty>" : row?.content })}`);
}

await pgClient.connect();
let createdMiddlewareIds = [];
let serverStarted = false;

try {
  await pgClient.query("delete from bridge.limits");
  await new Promise(resolve => minioServer.listen(0, "127.0.0.1", resolve));
  serverStarted = true;
  const minioUrl = `http://127.0.0.1:${minioServer.address().port}`;

  const admin = await login("admin");
  const sales = await login("sales");
  const finance = await login("finance");

  const gen = await request(sales.token, sales.department, "POST", "reports/assistant:generate", {
    question: "统计我今年每月开了多少单，按客户排名，展示趋势图和明细表",
    templateId: "",
    conversationId: "",
  }, 202);
  const run = await waitRun(sales, gen.runId);
  assert.equal(run.state, "COMPLETED", JSON.stringify(run.state));
  const runId = run.runId;

  // 1) No MinIO configured: defaults and legacy bodies remain database-backed.
  const options0 = await request(sales.token, sales.department, "GET", "report-storage-options", undefined, 200);
  assert.deepEqual(options0.backends.map(b => b.id), ["auto", "database"]);
  for (const b of options0.backends) assert.ok(!/(\d{1,3}\.){3}\d{1,3}|:\d+/.test(b.label), "storage label must not expose IP/port: " + b.label);

  const baseline = await request(sales.token, sales.department, "POST", `reports/runs/${runId}/export`, { fileType: "CSV", note: "baseline" }, 200);
  assert.equal(baseline.storageBackend, "database");
  assert.equal(baseline.objectSyncStatus, "local");
  const baselineDl = await downloadExport(sales, baseline.id, 200);
  assert.ok(baselineDl.bytes.toString("utf8").includes("报表名称"));

  await request(sales.token, sales.department, "POST", `reports/runs/${runId}/export`, { fileType: "CSV", note: "", storageBackend: "minio" }, 422);
  await request(sales.token, sales.department, "POST", `reports/runs/${runId}/export`, { fileType: "CSV", note: "", storageBackend: "missing-store-id" }, 422);

  // 2) Wrong secret key fails authenticated middleware health check (403, not false-positive).
  await request(admin.token, admin.department, "POST", "middleware/save", {
    id: "minio-ci-bad", kind: "minio", provider: "minio", url: minioUrl, model: "Bad_Bucket",
    username: ACCESS, secret: "wrong-secret-key-for-ci", settings: { region: "us-east-1" }, enabled: true,
  }, 200);
  createdMiddlewareIds.push("minio-ci-bad");
  const badHealth = await request(admin.token, admin.department, "POST", "middleware/test", { id: "minio-ci-bad" }, 200);
  assert.equal(badHealth.healthy, false, "wrong secret must fail MinIO health check");
  assert.ok(stats.authFailures >= 1, "mock MinIO must have rejected wrong signature");
  await request(admin.token, admin.department, "POST", "middleware/delete", { id: "minio-ci-bad" }, 200);
  createdMiddlewareIds = createdMiddlewareIds.filter(id => id !== "minio-ci-bad");

  // 3) Correct MinIO credentials pass signed HEAD even before bucket exists (404 after auth).
  await request(admin.token, admin.department, "POST", "middleware/save", {
    id: "minio-ci-good", kind: "minio", provider: "minio", url: minioUrl, model: "Reports_Bucket",
    username: ACCESS, secret: SECRET, settings: { region: "us-east-1" }, enabled: true,
  }, 200);
  createdMiddlewareIds.push("minio-ci-good");
  const goodHealth = await request(admin.token, admin.department, "POST", "middleware/test", { id: "minio-ci-good" }, 200);
  assert.equal(goodHealth.healthy, true, "valid credentials with auto-created bucket should be healthy");
  assert.equal(buckets.size, 0, "health check must be side-effect free and not create bucket");

  const options1 = await request(sales.token, sales.department, "GET", "report-storage-options", undefined, 200);
  const goodOption = options1.backends.find(b => b.id === "minio-ci-good");
  assert.ok(goodOption, "enabled MinIO must appear in report storage options");
  assert.ok(goodOption.label.includes("reports-bucket"), "bucket name should be normalized and shown: " + goodOption.label);
  assert.ok(!/(\d{1,3}\.){3}\d{1,3}|:\d+/.test(goodOption.label), "storage label must not expose endpoint host/port");

  // 4) Auto mode offloads CSV, XLSX and PDF asynchronously to MinIO and clears DB content.
  const synced = {};
  for (const fileType of ["CSV", "XLSX", "PDF"]) {
    const created = await request(sales.token, sales.department, "POST", `reports/runs/${runId}/export`, {
      fileType, note: "MinIO 端到端验收", storageBackend: "auto",
    }, 200);
    assert.notEqual(created.objectSyncStatus, "fallback");
    const row = await waitDbExport(created.id, r => r.storage_backend === "minio" && r.object_sync_status === "synced" && r.content === "", 25000, fileType + " offload");
    assert.equal(row.object_bucket, "reports-bucket");
    const mapKey = `${row.object_bucket}/${row.object_key}`;
    const stored = objects.get(mapKey);
    assert.ok(stored && stored.length > 0, "MinIO object must exist after offload");
    assert.equal(String(stored.length), row.object_size_bytes);
    assert.equal(sha256Hex(stored), row.object_sha256);
    if (fileType === "XLSX") assert.equal(stored.subarray(0, 2).toString("latin1"), "PK", "XLSX must start with PK zip magic");
    if (fileType === "PDF") assert.equal(stored.subarray(0, 5).toString("latin1"), "%PDF-", "PDF must start with %PDF- magic");

    const dl = await downloadExport(sales, created.id, 200);
    assert.ok(dl.bytes.equals(stored), `${fileType} downloaded bytes must be byte-identical to MinIO object`);
    synced[fileType] = { id: created.id, mapKey, bytes: stored, row };
  }

  // 5) Inline preview reuses the exact MinIO-only CSV via pre-request hydration cache.
  const getsBeforePreview = stats.objectGets;
  const preview = await request(sales.token, sales.department, "POST", `reports/runs/${runId}/export-preview`, {
    fileType: "CSV", storageBackend: "auto",
  }, 200);
  assert.equal(preview.exportId, synced.CSV.id, "preview must reuse the offloaded MinIO CSV export ID");
  assert.equal(preview.storageBackend, "minio");
  assert.equal(preview.objectSyncStatus, "synced");
  assert.equal(Buffer.from(preview.csv, "utf8").toString("utf8"), synced.CSV.bytes.toString("utf8"));
  assert.ok(stats.objectGets > getsBeforePreview, "preview of MinIO-only file must fetch bytes from MinIO, not regenerate");

  // Explicit database preview never writes MinIO.
  const putsBeforeDbPreview = stats.objectPuts;
  const dbPreview = await request(sales.token, sales.department, "POST", `reports/runs/${runId}/export-preview`, {
    fileType: "CSV", storageBackend: "database",
  }, 200);
  assert.equal(dbPreview.storageBackend, "database");
  assert.equal(dbPreview.objectSyncStatus, "local");
  assert.ok(dbPreview.csv.includes("报表名称"));
  assert.equal(stats.objectPuts, putsBeforeDbPreview, "database storage choice must not upload to MinIO");

  // 6) Non-owner forbidden BEFORE any MinIO fetch happens.
  const getsBeforeForbidden = stats.objectGets;
  await request(finance.token, finance.department, "GET", `report-exports/${synced.CSV.id}/download`, undefined, 403);
  assert.equal(stats.objectGets, getsBeforeForbidden, "forbidden download must never read bytes from MinIO");

  // 7) Tampered object bytes are rejected by SHA-256 integrity check, then recover after restore.
  const csvEntry = synced.CSV;
  const tampered = Buffer.from(csvEntry.bytes);
  const flipAt = Math.min(20, tampered.length - 1);
  tampered[flipAt] = tampered[flipAt] ^ 0x01;
  objects.set(csvEntry.mapKey, tampered);
  const corruptDl = await downloadExport(sales, csvEntry.id, 502);
  assert.equal(JSON.parse(corruptDl.bytes.toString("utf8")).code, "REPORT_EXPORT_STORAGE_CORRUPT");
  objects.set(csvEntry.mapKey, csvEntry.bytes);
  const restoredDl = await downloadExport(sales, csvEntry.id, 200);
  assert.ok(restoredDl.bytes.equals(csvEntry.bytes), "restored MinIO object downloads cleanly after tamper failure");

  // 8) Expired export objects are asynchronously removed from MinIO and download rejects 410.
  await pgClient.query("update bridge.report_exports set expires_at=now()-interval '1 minute' where id=$1", [synced.PDF.id]);
  await waitDbExport(synced.PDF.id, r => r.object_sync_status === "deleted", 20000, "expired MinIO cleanup");
  assert.equal(objects.has(synced.PDF.mapKey), false, "expired PDF object must be physically deleted from MinIO");
  assert.ok(!objects.has(synced.PDF.mapKey));
  await downloadExport(sales, synced.PDF.id, 410);
  const pdfRowAfter = await exportRow(synced.PDF.id);
  assert.equal(pdfRowAfter.file_status, "EXPIRED");

  // 9) Continuous MinIO 503 on upload falls back after 4 attempts while preserving DB content.
  failPut = true;
  const fallbackCreated = await request(sales.token, sales.department, "POST", `reports/runs/${runId}/export`, {
    fileType: "CSV", note: "fallback-verification", storageBackend: "minio-ci-good",
  }, 200);
  const fallbackRow = await waitDbExport(fallbackCreated.id, r => r.object_sync_status === "fallback", 35000, "upload failure fallback");
  failPut = false;
  assert.ok(fallbackRow.object_attempts >= 4, "expected >=4 attempts before fallback");
  assert.equal(fallbackRow.storage_backend, "database");
  assert.ok(fallbackRow.content.length > 0, "database copy must be preserved on fallback");
  assert.ok(fallbackRow.object_error.includes("内置数据库"), "fallback reason should be explained in Chinese");
  assert.ok(stats.failPutCount >= 4, "mock must have observed repeated failed PUT attempts");

  await pgClient.query("delete from bridge.limits");
  const fallbackDl = await downloadExport(sales, fallbackCreated.id, 200);
  assert.ok(fallbackDl.bytes.toString("utf8").includes("报表名称"), "fallback export still downloads from DB");

  console.log(JSON.stringify({
    ok: true,
    migration: "061_report_export_object_storage.sql",
    defaultWithoutMinio: "database/local unchanged",
    signedHealthCheck: { badKey: false, goodKeyBeforeBucketCreated: true },
    sigV4VerifiedByIndependentNodeCrypto: true,
    offloadedFormats: ["CSV", "XLSX", "PDF"],
    dbContentClearedAfterSync: true,
    previewReusedMinioExportId: preview.exportId === synced.CSV.id,
    nonOwnerBlockedBeforeMinioGet: true,
    sha256TamperRejected: "REPORT_EXPORT_STORAGE_CORRUPT",
    expiredObjectDeleted: true,
    uploadFailureFallbackPreservedDb: true,
    stats,
  }, null, 2));
} finally {
  failPut = false;
  for (const id of createdMiddlewareIds) {
    try { await request((await login("admin")).token, (await login("admin")).department, "POST", "middleware/delete", { id }); } catch {}
  }
  if (serverStarted) minioServer.close();
  await pgClient.end().catch(() => {});
}
