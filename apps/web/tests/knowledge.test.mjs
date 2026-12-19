import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { parseKnowledgeDocument } from '../domain/knowledge/knowledge-chunker.mjs';
import { PDFDocument, StandardFonts } from 'pdf-lib';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-knowledge-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'knowledge.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; let embeddingServer; const tokens = {};
function embedding(input) {
  const vector = new Array(8).fill(0); const digest = createHash('sha256').update(input).digest();
  for (let index = 0; index < vector.length; index++) vector[index] = (digest[index] - 128) / 128;
  const norm = Math.sqrt(vector.reduce((sum, value) => sum + value * value, 0)) || 1;
  return vector.map(value => value / norm);
}
before(async () => {
  embeddingServer = http.createServer((request, response) => {
    let raw = ''; request.on('data', chunk => raw += chunk); request.on('end', () => {
      response.writeHead(200, { 'content-type': 'application/json' });
      if (request.url === '/v1/models') return response.end(JSON.stringify({ data: [{ id: 'bge-m3' }] }));
      if (request.url === '/v1/embeddings') {
        const body = JSON.parse(raw); const inputs = Array.isArray(body.input) ? body.input : [body.input];
        return response.end(JSON.stringify({ data: inputs.map((input, index) => ({ index, embedding: embedding(input) })) }));
      }
      response.writeHead(404); response.end('{}');
    });
  });
  await new Promise(resolve => embeddingServer.listen(9003, '127.0.0.1', resolve));
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  for (const username of ['admin', 'sales']) {
    const login = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username }) });
    tokens[username] = (await login.json()).data.token;
  }
});
after(async () => { if (app) await app.close(); if (embeddingServer) await new Promise(resolve => embeddingServer.close(resolve)); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, method = 'GET', body, user = 'admin') {
  const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${tokens[user]}` }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, body: await response.json() };
}
async function waitJob(jobId) {
  for (let index = 0; index < 120; index++) { const result = await api(`/api/knowledge-ingest-jobs/${jobId}`); if (['completed', 'failed'].includes(result.body.data.status)) return result.body.data; await new Promise(resolve => setTimeout(resolve, 30)); }
  assert.fail('knowledge job timeout');
}
const documentBody = {
  fileName: '员工制度.md', mimeType: 'text/markdown', encoding: 'utf8',
  content: '# 请假制度\n\n员工请假需要提前在系统中提交申请。请假流程包括直属主管审批和人事备案。\n\n# 报销制度\n\n费用报销需要提交真实发票。报销流程包括部门审批和财务复核，超过限额需要再次审批。',
  chunk: { strategy: 'fixed', maxChars: 60, overlapChars: 10 },
};
let knowledgeBaseId;
test('knowledge base supports fixed and semantic ingestion, vector search and tenant isolation', async () => {
  const provider = await api('/api/model-providers', 'POST', { name: '知识 Embedding 服务', providerType: 'custom', baseUrl: 'http://127.0.0.1:9003/v1', apiKey: 'test-key', defaultModel: 'bge-m3', allowedModels: ['bge-m3'], settings: { modelDiscovery: true } });
  assert.equal(provider.status, 201);
  const created = await api('/api/knowledge-bases', 'POST', { name: '人事制度知识库', description: '请假和报销制度', departmentId: 'dept-finance', embeddingProviderId: provider.body.data.id, embeddingModel: 'bge-m3' });
  assert.equal(created.status, 201); assert.equal(created.body.data.embeddingDimension, 8); knowledgeBaseId = created.body.data.id;

  const preview = await api(`/api/knowledge-bases/${knowledgeBaseId}/chunk-preview`, 'POST', documentBody);
  assert.equal(preview.status, 200); assert.ok(preview.body.data.total >= 2);
  const started = await api(`/api/knowledge-bases/${knowledgeBaseId}/ingest-jobs`, 'POST', documentBody);
  assert.equal(started.status, 202, JSON.stringify(started.body)); const job = await waitJob(started.body.data.id); assert.equal(job.status, 'completed', job.error); assert.equal(job.processedChunks, job.totalChunks);
  const detail = await api(`/api/knowledge-bases/${knowledgeBaseId}`); assert.equal(detail.body.data.documents[0].status, 'ready');
  const documentId = detail.body.data.documents[0].id;
  const original = await api(`/api/knowledge-documents/${documentId}/preview`);
  assert.equal(original.status, 200); assert.ok(original.body.data.text.includes('请假'));
  const deniedPreview = await api(`/api/knowledge-documents/${documentId}/preview`, 'GET', undefined, 'sales'); assert.equal(deniedPreview.status, 403);
  const raw = await fetch(`${base}/api/knowledge-documents/${documentId}/raw`, { headers: { authorization: `Bearer ${tokens.admin}` } });
  assert.equal(raw.status, 200); assert.ok(raw.headers.get('content-disposition').includes('attachment')); await raw.arrayBuffer();
  const chunks = await api(`/api/knowledge-documents/${documentId}/chunks?page=1&pageSize=50`);
  assert.equal(chunks.body.data.total, job.totalChunks);
  const vectorCount = Number((await app.store.get('SELECT COUNT(*) AS count FROM knowledge_vectors')).count); assert.equal(vectorCount, job.totalChunks);
  const found = await api(`/api/knowledge-bases/${knowledgeBaseId}/search`, 'POST', { query: '请假流程需要什么审批' });
  assert.equal(found.status, 200); assert.ok(found.body.data.items.length > 0); assert.equal(found.body.data.rerankStatus, 'degraded');
  const denied = await api(`/api/knowledge-bases/${knowledgeBaseId}/search`, 'POST', { query: '请假' }, 'sales'); assert.equal(denied.status, 403);

  const semanticBody = { ...documentBody, fileName: '费用制度.md', chunk: { strategy: 'semantic', minChars: 40, maxChars: 100, similarityThreshold: 0.99 } };
  const semanticPreview = await api(`/api/knowledge-bases/${knowledgeBaseId}/chunk-preview`, 'POST', semanticBody);
  assert.equal(semanticPreview.status, 200); assert.ok(semanticPreview.body.data.total > 0);
  const semanticStarted = await api(`/api/knowledge-bases/${knowledgeBaseId}/ingest-jobs`, 'POST', semanticBody);
  const semanticJob = await waitJob(semanticStarted.body.data.id); assert.equal(semanticJob.status, 'completed', semanticJob.error);
  const duplicate = await api(`/api/knowledge-bases/${knowledgeBaseId}/ingest-jobs`, 'POST', semanticBody); assert.equal(duplicate.status, 409);
  const listed = await api('/api/knowledge-bases'); assert.equal(listed.body.data.items[0].documentCount, 2); assert.ok(listed.body.data.items[0].chunkCount > 0);
});

test('PDF documents are parsed into knowledge text', async () => {
  const document = await PDFDocument.create(); const page = document.addPage([612, 792]); const font = await document.embedFont(StandardFonts.Helvetica); page.drawText('Hello MoonBridge', { x: 72, y: 720, size: 18, font }); const parsed = await parseKnowledgeDocument({ fileName: 'hello.pdf', buffer: Buffer.from(await document.save({ useObjectStreams: false })) });
  assert.equal(parsed.parser, 'pdf'); assert.ok(parsed.content.includes('Hello MoonBridge'));
});
