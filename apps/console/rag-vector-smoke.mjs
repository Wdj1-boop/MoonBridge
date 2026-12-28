// End-to-end RAG vector model & Qdrant integration smoke (isolated DB only).
if (process.env.MB_LOCAL_ISOLATED !== "1") {
  throw Error("RAG vector smoke requires an isolated instance (MB_LOCAL_ISOLATED=1).");
}
import assert from "node:assert/strict";
import http from "node:http";
import net from "node:net";
import { createHash, randomUUID } from "node:crypto";

const origin = (process.env.MB_RAG_ORIGIN || process.env.MB_REPORT_ORIGIN || "http://127.0.0.1:3210").replace(/\/$/, "");
const password = "Demo@12345";
const sleep = ms => new Promise(r => setTimeout(r, ms));
const KW = ["订单", "客户", "利润", "制度", "休假", "供应商", "报销", "质量"];

const api = async (token, dept, method, route, body, expected) => {
  const res = await fetch(`${origin}/api/v1/${route}`, {
    method,
    headers: {
      "Content-Type": "application/json",
      Origin: origin,
      ...(token ? { Authorization: `Bearer ${token}`, "X-MoonBridge-Department": dept } : {}),
      ...(method === "POST" ? { "Idempotency-Key": randomUUID() } : {}),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await res.json().catch(() => ({}));
  if (expected !== undefined) assert.equal(res.status, expected, `${method} ${route}: ${res.status} ${JSON.stringify(data)}`);
  else assert.ok(res.status >= 200 && res.status < 300, `${method} ${route}: ${res.status} ${JSON.stringify(data)}`);
  return data;
};
const login = async username => {
  const r = await api("", "", "POST", "local-login", { username, password });
  return { token: r.token, department: r.department };
};
const readBody = async req => { let t = ""; for await (const c of req) t += c; return t ? JSON.parse(t) : {}; };
const sendJson = (res, code, obj) => { res.writeHead(code, { "Content-Type": "application/json" }); res.end(JSON.stringify(obj)); };

const cosine = (a, b) => {
  let dot = 0, na = 0, nb = 0;
  for (let i = 0; i < a.length; i++) { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i]; }
  return na && nb ? dot / (Math.sqrt(na) * Math.sqrt(nb)) : 0;
};

// Mock embedding API (8-dim keyword vectors + explicit failure model)
let embCalls = 0;
const embeddingServer = http.createServer(async (req, res) => {
  if (req.method !== "POST" || !req.url.endsWith("/embeddings")) return sendJson(res, 404, {});
  if (req.headers.authorization !== "Bearer emb-secret-key-123456") return sendJson(res, 401, { error: "bad key" });
  const body = await readBody(req);
  embCalls += 1;
  if (body.model === "bge-m3-broken") return sendJson(res, 503, { error: { message: "simulated embedding outage" } });
  const input = Array.isArray(body.input) ? body.input : [body.input];
  const vectors = input.map(text => KW.map(k => (String(text).includes(k) ? 1 : 0.02)));
  return sendJson(res, 200, { data: vectors.map((embedding, index) => ({ object: "embedding", index, embedding })), model: body.model });
});

// Mock Qdrant REST API with api-key auth
const collections = new Map();
const qdrantStats = { searches: 0, upserts: 0, deletes: 0, authFailures: 0 };
const matchFilter = (payload, filter) => {
  if (!filter || !Array.isArray(filter.must)) return true;
  return filter.must.every(cond => {
    const val = payload[cond.key];
    if (cond.match?.value !== undefined) return val === cond.match.value;
    if (Array.isArray(cond.match?.any)) return cond.match.any.includes(val);
    return true;
  });
};
const qdrantServer = http.createServer(async (req, res) => {
  const urlPath = (req.url || "").split("?")[0];
  if (req.headers["api-key"] !== "qdrant-secret-key-123") {
    qdrantStats.authFailures += 1;
    return sendJson(res, 401, { status: { error: "forbidden" } });
  }
  const body = await readBody(req);
  if (req.method === "GET" && urlPath === "/collections") {
    return sendJson(res, 200, { result: { collections: [...collections.keys()].map(name => ({ name })) }, status: "ok" });
  }
  if (urlPath.startsWith("/collections/")) {
    const rest = urlPath.slice("/collections/".length);
    const [name, action] = rest.split("/");
    if (!name || name.includes("..")) return sendJson(res, 400, { status: "bad name" });
    if (req.method === "GET" && !action) {
      const c = collections.get(name);
      if (!c) return sendJson(res, 404, { status: { error: "collection not found" } });
      return sendJson(res, 200, { result: { config: { params: { vectors: { size: c.size } } } }, status: "ok" });
    }
    if (req.method === "PUT" && !action) {
      const size = body.vectors?.size;
      if (!Number.isInteger(size) || size <= 0) return sendJson(res, 400, { status: "bad size" });
      if (!collections.has(name)) collections.set(name, { size, points: new Map() });
      return sendJson(res, 200, { result: true, status: "ok" });
    }
    const c = collections.get(name);
    if (!c) return sendJson(res, 404, { status: { error: "no collection" } });
    if (req.method === "PUT" && action === "points") {
      for (const p of body.points || []) {
        if (!/^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$/.test(p.id)) return sendJson(res, 400, { status: "bad point id" });
        if (!Array.isArray(p.vector) || p.vector.length !== c.size) return sendJson(res, 400, { status: "dim mismatch" });
        c.points.set(p.id, { vector: p.vector, payload: p.payload || {} });
        qdrantStats.upserts += 1;
      }
      return sendJson(res, 200, { result: { operation_id: 1, status: "completed" }, status: "ok" });
    }
    if (req.method === "POST" && action === "points" && req.url.includes("/search")) {
      qdrantStats.searches += 1;
      const scored = [];
      for (const [id, p] of c.points) {
        if (!matchFilter(p.payload, body.filter)) continue;
        scored.push({ id, score: cosine(body.vector, p.vector) });
      }
      scored.sort((a, b) => b.score - a.score);
      return sendJson(res, 200, { result: scored.slice(0, body.limit || 10), status: "ok" });
    }
    if (req.method === "POST" && urlPath.endsWith("/points/delete")) {
      qdrantStats.deletes += 1;
      for (const [id, p] of [...c.points]) {
        if (matchFilter(p.payload, body.filter)) c.points.delete(id);
      }
      return sendJson(res, 200, { result: { operation_id: 2, status: "completed" }, status: "ok" });
    }
  }
  return sendJson(res, 404, { status: "unknown route" });
});

const listen = server => new Promise(resolve => server.listen(0, "127.0.0.1", () => resolve(`http://127.0.0.1:${server.address().port}`)));
const embUrl = await listen(embeddingServer);
const qdrantUrl = await listen(qdrantServer);
// Reserve a closed loopback port for unreachable vector store fallback test
const deadPort = await new Promise(resolve => {
  const srv = net.createServer();
  srv.listen(0, "127.0.0.1", () => { const p = srv.address().port; srv.close(() => resolve(p)); });
});

const admin = await login("admin");
const sales = await login("sales");
const middlewareIds = [];
const saveMiddleware = async spec => {
  const list = await api(admin.token, admin.department, "POST", "middleware/save", {
    id: "", username: "", settings: {}, enabled: true, secret: "", ...spec,
  });
  const found = (Array.isArray(list) ? list : list.items || []).find(m => m.kind === spec.kind && m.model === spec.model && m.url === spec.url);
  assert.ok(found, `middleware saved not found: ${spec.kind} ${spec.model}`);
  middlewareIds.push(found.id);
  return found.id;
};

const waitRun = async runId => {
  const deadline = Date.now() + 60000;
  let current;
  while (Date.now() < deadline) {
    current = await api(admin.token, admin.department, "GET", `runs/${runId}`);
    if (["COMPLETED", "FAILED", "CANCELLED", "INVALIDATED", "PERMISSION_DENIED", "MANUAL_REQUIRED"].includes(current.state)) return current;
    await sleep(300);
  }
  throw Error(`resource run timeout: ${JSON.stringify(current)}`);
};
const findDoc = async id => (await api(admin.token, admin.department, "GET", "rag/documents")).find(d => d.id === id);

try {
  // Broken model first, good bge-m3 second (so latest/default embedding is healthy).
  const brokenEmbId = await saveMiddleware({ kind: "embedding", provider: "openai-compatible", url: `${embUrl}/v1`, model: "bge-m3-broken", secret: "emb-secret-key-123456" });
  const goodEmbId = await saveMiddleware({ kind: "embedding", provider: "openai-compatible", url: `${embUrl}/v1`, model: "bge-m3", secret: "emb-secret-key-123456" });
  const goodQdrantId = await saveMiddleware({ kind: "qdrant", provider: "qdrant", url: qdrantUrl, model: "kb_main", secret: "qdrant-secret-key-123" });
  const deadQdrantId = await saveMiddleware({ kind: "qdrant", provider: "qdrant", url: `http://127.0.0.1:${deadPort}`, model: "kb_dead", secret: "qdrant-secret-key-123" });

  const opts = await api(admin.token, admin.department, "GET", "rag/options");
  assert.ok(opts.embeddingModels.some(m => m.id === goodEmbId && m.model === "bge-m3"));
  assert.ok(opts.embeddingModels.some(m => m.id === "local"));
  assert.ok(opts.vectorStores.some(v => v.id === goodQdrantId));
  const optsText = JSON.stringify(opts);
  assert.ok(!optsText.includes("emb-secret-key-123456") && !optsText.includes("qdrant-secret-key-123"), "options must never leak secrets");

  const health = await api(admin.token, admin.department, "POST", "middleware/test", { id: goodQdrantId });
  assert.equal(health.healthy, true, "qdrant health check should pass with api-key auth");

  // Invalid model/store ids rejected before queueing
  await api(admin.token, admin.department, "POST", "rag/documents", { title: "x", fileName: "x.txt", content: "订单", splitMethod: "semantic", scope: "sales.customer_month", embeddingConfigId: "missing-emb", vectorStoreId: "postgres" }, 422);
  await api(admin.token, admin.department, "POST", "rag/documents", { title: "x", fileName: "x.txt", content: "订单", splitMethod: "semantic", scope: "sales.customer_month", embeddingConfigId: goodEmbId, vectorStoreId: "missing-store" }, 422);

  // 1) Explicit bge-m3 + Qdrant end-to-end index & search
  const importA = await api(admin.token, admin.department, "POST", "rag/documents", {
    title: "订单利润口径说明", fileName: "orders.md",
    content: "客户月度订单与已入账利润统计口径：订单按确认状态汇总，利润按财务过账金额核算。",
    splitMethod: "semantic", scope: "sales.customer_month", embeddingConfigId: goodEmbId, vectorStoreId: goodQdrantId,
  });
  const runA = await waitRun(importA.runId);
  assert.equal(runA.state, "COMPLETED", JSON.stringify(runA));
  assert.equal(runA.result?.vectorStatus, "qdrant", JSON.stringify(runA.result));
  const docA = await findDoc(importA.documentId);
  assert.equal(docA.status, "ready");
  assert.equal(docA.embeddingModel, "bge-m3");
  assert.equal(docA.vectorStatus, "qdrant");
  assert.ok(docA.vectorCollection.startsWith("kb_main_"), docA.vectorCollection);
  assert.ok(qdrantStats.upserts >= 1 && qdrantStats.authFailures === 0);

  const search1 = await api(sales.token, sales.department, "POST", "rag/search", { query: "客户订单利润口径", scope: "" });
  assert.equal(search1.vectorBackend, "qdrant", JSON.stringify(search1));
  assert.ok(search1.items.some(i => i.content.includes("订单") && i.vectorSource === "qdrant"), JSON.stringify(search1.items));
  assert.ok(search1.items[0].content.length > 5, "content is served from authoritative PG chunks");
  assert.ok(qdrantStats.searches >= 1, "query actually hit Qdrant vector search");

  // Revoke immediately hides from PG-backed permission check, then async cleanup removes Qdrant points
  const pointsBeforeRevoke = [...collections.values()].reduce((n, c) => n + c.points.size, 0);
  assert.ok(pointsBeforeRevoke >= 1);
  await api(admin.token, admin.department, "POST", "rag/documents/delete", { id: docA.id });
  const searchAfterRevoke = await api(sales.token, sales.department, "POST", "rag/search", { query: "客户订单利润口径", scope: "" });
  assert.ok(!searchAfterRevoke.items.some(i => i.document_id === docA.id), "revoked doc must not be retrievable immediately");
  const cleanupDeadline = Date.now() + 20000;
  let cleanedDoc = docA;
  while (Date.now() < cleanupDeadline && cleanedDoc.vectorStatus !== "qdrant_deleted") {
    await sleep(500);
    cleanedDoc = await findDoc(docA.id);
  }
  assert.equal(cleanedDoc.vectorStatus, "qdrant_deleted", JSON.stringify(cleanedDoc));
  const pointsAfterCleanup = [...collections.values()].reduce((n, c) => n + c.points.size, 0);
  assert.ok(pointsAfterCleanup < pointsBeforeRevoke, "Qdrant points physically removed after revoke");

  // 2) Unreachable external vector store auto-falls back to built-in store
  const importB = await api(admin.token, admin.department, "POST", "rag/documents", {
    title: "客户休假制度说明", fileName: "leave.md",
    content: "员工休假制度规定：年假与事假申请需提前提交并由部门负责人审批。",
    splitMethod: "hybrid", scope: "sales.customer_month", embeddingConfigId: goodEmbId, vectorStoreId: deadQdrantId,
  });
  const runB = await waitRun(importB.runId);
  assert.equal(runB.state, "COMPLETED", JSON.stringify(runB));
  const docB = await findDoc(importB.documentId);
  assert.equal(docB.status, "ready");
  assert.equal(docB.vectorStatus, "postgres_fallback");
  assert.ok(docB.vectorError.includes("内置向量存储"), docB.vectorError);
  const searchB = await api(sales.token, sales.department, "POST", "rag/search", { query: "休假审批制度", scope: "" });
  assert.ok(searchB.items.some(i => i.document_id === docB.id), "fallback document must remain searchable in built-in store");

  // 3) Explicit embedding model outage fails visibly, never silently writes local-keywords vectors
  const importC = await api(admin.token, admin.department, "POST", "rag/documents", {
    title: "供应商质量要求", fileName: "quality.md",
    content: "供应商质量管理要求与入库检验标准。",
    splitMethod: "fixed", scope: "sales.customer_month", embeddingConfigId: brokenEmbId, vectorStoreId: "postgres",
  });
  const runC = await waitRun(importC.runId);
  assert.notEqual(runC.state, "COMPLETED", "broken explicit embedding model must fail resource run");
  const docC = await findDoc(importC.documentId);
  assert.equal(docC.status, "failed");
  assert.ok(docC.error.includes("向量模型服务调用失败") && docC.embeddingModel !== "local-keywords-v1", JSON.stringify(docC));

  // 4) Fixed-length chunking choice is honored
  const longText = "客户订单与利润口径说明。".repeat(180);
  const importD = await api(admin.token, admin.department, "POST", "rag/documents", {
    title: "长文档固定切分", fileName: "long.txt", content: longText,
    splitMethod: "fixed", scope: "sales.customer_month", embeddingConfigId: goodEmbId, vectorStoreId: "postgres",
  });
  const runD = await waitRun(importD.runId);
  assert.equal(runD.state, "COMPLETED");
  const docD = await findDoc(importD.documentId);
  assert.equal(docD.splitMethod, "fixed");
  assert.ok(docD.chunkCount >= 3, `fixed chunking should produce >=3 chunks, got ${docD.chunkCount}`);

  console.log(JSON.stringify({
    ok: true,
    migrationVersions: "bundle 1..59 + standalone 060,061",
    qdrantVectorSearch: search1.vectorBackend,
    qdrantCleanupAfterRevoke: cleanedDoc.vectorStatus,
    fallbackStatus: docB.vectorStatus,
    explicitEmbeddingFailure: docC.status,
    fixedChunkCount: docD.chunkCount,
    embeddingCalls: embCalls,
  }, null, 2));
} finally {
  for (const id of middlewareIds) {
    try { await api(admin.token, admin.department, "POST", "middleware/delete", { id }); } catch {}
  }
  embeddingServer.close();
  qdrantServer.close();
}
