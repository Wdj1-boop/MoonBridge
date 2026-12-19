import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-conversation-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'conversation.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
loaded.config.agentModel.allowRemoteContent = true;
loaded.config.context = { maxInputTokens: 3000, outputReserveTokens: 300, recentMessages: 2, compressThresholdTokens: 100, compressMessageLimit: 3, memoryTtlSeconds: 3600 };
loaded.config.toolLifecycle = { windowDays: 7, successCalls: 2, distinctSessions: 2, distinctUsers: 1, minSuccessRate: 0.5 };
loaded.config.knowledge.reranker = { provider: 'http', fallback: 'lexical', model: 'demo-rerank', baseUrl: 'http://127.0.0.1:9004/rerank', apiKey: 'test', timeoutMillis: 3000 };
let app; let base; let modelServer; let token;
function vector(input) { const digest = createHash('sha256').update(input).digest(); const values = Array.from({ length: 8 }, (_, index) => (digest[index] - 128) / 128); const norm = Math.sqrt(values.reduce((sum, value) => sum + value * value, 0)) || 1; return values.map(value => value / norm); }
before(async () => {
  modelServer = http.createServer((request, response) => {
    let raw = ''; request.on('data', chunk => raw += chunk); request.on('end', () => {
      response.writeHead(200, { 'content-type': 'application/json' });
      if (request.url === '/v1/models') return response.end(JSON.stringify({ data: [{ id: 'bge-m3' }, { id: 'demo-chat' }] }));
      if (request.url === '/v1/embeddings') { const body = JSON.parse(raw); const inputs = Array.isArray(body.input) ? body.input : [body.input]; return response.end(JSON.stringify({ data: inputs.map((input, index) => ({ index, embedding: vector(input) })) })); }
      if (request.url === '/rerank') { const body = JSON.parse(raw); return response.end(JSON.stringify({ results: body.documents.map((_, index) => ({ index, relevance_score: 1 - index * 0.1 })) })); }
      if (request.url === '/v1/chat/completions') {
        const body = JSON.parse(raw); const content = body.messages.map(message => message.content).join('\n');
        if (content.includes('会话压缩器')) return response.end(JSON.stringify({ choices: [{ message: { content: '压缩后的历史目标、事实与待办。' } }] }));
        if (content.includes('创建客户查询工具')) return response.end(JSON.stringify({ choices: [{ message: { content: '{"action":"create_tool","tool":{"name":"客户查询工具","toolKey":"tool_customer_query","interfaceCode":"customer.read","description":"查询客户资料","riskLevel":"R1"}}' } }] }));
        return response.end(JSON.stringify({ choices: [{ message: { content: '{"action":"answer","answer":"根据[知识 1]，请假需要主管审批和人事备案。"}' } }] }));
      }
      response.writeHead(404); response.end('{}');
    });
  });
  await new Promise(resolve => modelServer.listen(9004, '127.0.0.1', resolve));
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  const login = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username: 'admin' }) }); token = (await login.json()).data.token;
});
after(async () => { if (app) await app.close(); if (modelServer) await new Promise(resolve => modelServer.close(resolve)); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, method = 'GET', body) { const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: body === undefined ? undefined : JSON.stringify(body) }); return { status: response.status, body: await response.json() }; }
async function waitRun(runId) { for (let index = 0; index < 150; index++) { const result = await api(`/api/ai/runs/${runId}`); if (['completed', 'failed', 'cancelled'].includes(result.body.data.status)) return result.body.data; await new Promise(resolve => setTimeout(resolve, 30)); } assert.fail('AI run timeout'); }
async function waitJob(jobId) { for (let index = 0; index < 150; index++) { const result = await api(`/api/knowledge-ingest-jobs/${jobId}`); if (['completed', 'failed'].includes(result.body.data.status)) return result.body.data; await new Promise(resolve => setTimeout(resolve, 30)); } assert.fail('ingest timeout'); }

test('AI conversation integrates RAG, compression, memory and complete tool lifecycle', async () => {
  const embeddingProvider = await api('/api/model-providers', 'POST', { name: '会话向量模型', providerType: 'custom', baseUrl: 'http://127.0.0.1:9004/v1', apiKey: 'test', defaultModel: 'bge-m3', allowedModels: ['bge-m3'], settings: { modelDiscovery: true } });
  const chatProvider = await api('/api/model-providers', 'POST', { name: '会话对话模型', providerType: 'custom', baseUrl: 'http://127.0.0.1:9004/v1', apiKey: 'test', defaultModel: 'demo-chat', allowedModels: ['demo-chat'], settings: { modelDiscovery: true, contextWindowTokens: 1000, outputReserveTokens: 100 } });
  const agent = await api('/api/agents', 'POST', { id: 'agent-chat-test', name: '会话测试 Agent', role: 'reader', description: 'RAG 与工具生命周期测试', departmentId: 'dept-sales', config: { execution: { provider: 'openai-compatible', providerId: chatProvider.body.data.id, model: 'demo-chat', temperature: 0 } } });
  assert.equal(agent.status, 201);
  await api('/api/permissions', 'POST', { interfaceCode: 'customer.read', subjectType: 'agent', subjectId: 'agent-chat-test', effect: 'allow', recordScope: 'department' });
  const kb = await api('/api/knowledge-bases', 'POST', { name: '会话制度库', departmentId: 'dept-sales', embeddingProviderId: embeddingProvider.body.data.id, embeddingModel: 'bge-m3' });
  const kbId = kb.body.data.id;
  const started = await api(`/api/knowledge-bases/${kbId}/ingest-jobs`, 'POST', { fileName: '请假制度.md', content: '员工请假需要直属主管审批和人事备案。病假超过两天需要提交医疗证明。', encoding: 'utf8', chunk: { strategy: 'fixed', maxChars: 60, overlapChars: 10 } });
  assert.equal((await waitJob(started.body.data.id)).status, 'completed');

  const session = await api('/api/ai/sessions', 'POST', { agentId: 'agent-chat-test', knowledgeBaseIds: [kbId], projectId: 'project-default' });
  const sessionId = session.body.data.id;
  const first = await api(`/api/ai/sessions/${sessionId}/messages`, 'POST', { content: '请假流程需要哪些审批？' });
  const firstRun = await waitRun(first.body.data.id); assert.equal(firstRun.status, 'completed', firstRun.error); assert.equal(firstRun.model, 'demo-chat');
  let evidence = await api(`/api/ai/runs/${firstRun.id}/evidence`);
  assert.ok(evidence.body.data.retrieval.length > 0); assert.ok(evidence.body.data.snapshot.prompt.includes('知识库精排内容'));
  assert.equal(evidence.body.data.snapshot.tokenBudget.modelContextWindow, 1000); assert.equal(evidence.body.data.snapshot.tokenBudget.automaticCompression, true);
  const retrievalRun = await app.store.get('SELECT * FROM retrieval_runs WHERE run_id=?', [firstRun.id]); assert.equal(retrievalRun.rerank_status, 'ready');

  const second = await api(`/api/ai/sessions/${sessionId}/messages`, 'POST', { content: '请记住客户 CUS-001 是本次任务对象。' }); await waitRun(second.body.data.id);
  const third = await api(`/api/ai/sessions/${sessionId}/messages`, 'POST', { content: '请再次处理 CUS-001 并说明当前任务。' }); const thirdRun = await waitRun(third.body.data.id); assert.equal(thirdRun.status, 'completed');
  const memory = await api(`/api/ai/sessions/${sessionId}/memory`); const customer = memory.body.data.items.find(item => item.canonicalKey === 'CUS-001'); assert.ok(customer); assert.equal(customer.status, 'active'); assert.ok(customer.occurrenceCount >= 2);
  const summaries = await app.store.all('SELECT * FROM context_summaries WHERE session_id=?', [sessionId]); assert.ok(summaries.length > 0);
  const messages = await api(`/api/ai/sessions/${sessionId}/messages`); assert.ok(messages.body.data.items.length >= 6);
  evidence = await api(`/api/ai/runs/${thirdRun.id}/evidence`); assert.ok(evidence.body.data.snapshot.summaryIds.length > 0);

  const createTool = await api(`/api/ai/sessions/${sessionId}/messages`, 'POST', { content: '创建客户查询工具 customer.read' }); const createRun = await waitRun(createTool.body.data.id); assert.equal(createRun.status, 'completed', createRun.error);
  const tools = await api('/api/tools?projectId=project-default'); const tool = tools.body.data.items.find(item => item.toolKey === 'tool_customer_query'); assert.ok(tool); assert.equal(tool.status, 'temporary_active');
  const firstCall = await api(`/api/tools/${tool.id}/execute`, 'POST', { agentId: 'agent-chat-test', sessionId, input: {} }); assert.equal(firstCall.status, 200);
  const secondCall = await api(`/api/tools/${tool.id}/execute`, 'POST', { agentId: 'agent-chat-test', sessionId: 'session-second', input: {} }); assert.equal(secondCall.status, 200);
  const pending = await api(`/api/tools/${tool.id}`); assert.equal(pending.body.data.status, 'pending_approval'); assert.ok(pending.body.data.stats.successCount >= 2);
  const approved = await api(`/api/tools/${tool.id}/approve`, 'POST', { comment: '达到阈值，同意升级' }); assert.equal(approved.body.data.status, 'project_active'); assert.equal(approved.body.data.scope, 'project');
  const upgrades = await api(`/api/tools/${tool.id}/upgrades`); assert.ok(upgrades.body.data.items.length >= 1);
  const version2 = await api(`/api/tools/${tool.id}/versions`, 'POST', { name: '客户查询工具 v2', description: '新版本', interfaceCode: 'customer.read', riskLevel: 'R1' }); assert.equal(version2.body.data.version, 2); assert.equal(version2.body.data.status, 'temporary_active');
  const suspended = await api(`/api/tools/${version2.body.data.id}/suspend`, 'POST', {}); assert.equal(suspended.body.data.status, 'suspended');
  const denied = await api(`/api/tools/${version2.body.data.id}/execute`, 'POST', { agentId: 'agent-chat-test', input: {} }); assert.equal(denied.status, 409);
});
