import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';
import { publicUser } from '../common/utils.mjs';

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'moonbridge-auto-'));
const loaded = loadConfig({ databaseFile: path.join(temp, 'auto.db'), objectDirectory: path.join(temp, 'objects') });
loaded.config.server.port = 0;
let app; let base; let mcpServer; let token; let salesToken;
before(async () => {
  mcpServer = http.createServer((request, response) => {
    let raw = ''; request.on('data', chunk => raw += chunk); request.on('end', () => {
      const body = JSON.parse(raw); response.writeHead(200, { 'content-type': 'application/json' });
      if (body.method === 'tools/list') return response.end(JSON.stringify({ result: { tools: [{ name: 'leave.lookup', description: '查询请假余额', inputSchema: { type: 'object' } }] } }));
      if (body.method === 'tools/call') return response.end(JSON.stringify({ result: { content: [{ type: 'text', text: '剩余年假 5 天' }] } }));
      response.writeHead(400); response.end('{}');
    });
  });
  await new Promise(resolve => mcpServer.listen(0, '127.0.0.1', resolve));
  loaded.config.capabilities.mcpServers = [{ id: 'hr', baseUrl: `http://127.0.0.1:${mcpServer.address().port}/mcp`, allowedTools: ['leave.lookup'], projectId: 'project-default' }];
  app = await createApplication({ loaded, silent: true }); const address = await app.start(); base = `http://127.0.0.1:${address.port}`;
  for (const username of ['admin', 'sales']) {
    const login = await fetch(`${base}/api/auth/demo`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username }) });
    const value = (await login.json()).data.token; if (username === 'admin') token = value; else salesToken = value;
  }
});
after(async () => { if (app) await app.close(); if (mcpServer) await new Promise(resolve => mcpServer.close(resolve)); fs.rmSync(temp, { recursive: true, force: true }); });
async function api(pathname, method = 'GET', body, auth = token) { const response = await fetch(`${base}${pathname}`, { method, headers: { 'content-type': 'application/json', authorization: `Bearer ${auth}` }, body: body === undefined ? undefined : JSON.stringify(body) }); return { status: response.status, body: await response.json() }; }
async function waitRun(runId) { for (let index = 0; index < 100; index++) { const result = await api(`/api/ai/runs/${runId}`); if (['completed', 'failed'].includes(result.body.data.status)) return result.body.data; await new Promise(resolve => setTimeout(resolve, 20)); } assert.fail('run timeout'); }
async function waitJob(jobId) { for (let index = 0; index < 100; index++) { const result = await api(`/api/knowledge-ingest-jobs/${jobId}`); if (['completed', 'failed'].includes(result.body.data.status)) return result.body.data; await new Promise(resolve => setTimeout(resolve, 20)); } assert.fail('job timeout'); }

test('automatic router selects authorized knowledge and task agents without user selection', async () => {
  const kb = await api('/api/knowledge-bases', 'POST', { name: '请假制度库', description: '请假审批流程与员工制度', departmentId: 'dept-sales' });
  const kbId = kb.body.data.id;
  const job = await api(`/api/knowledge-bases/${kbId}/ingest-jobs`, 'POST', { fileName: '请假.md', content: '员工请假需要直属主管审批和人事备案。', encoding: 'utf8', chunk: { strategy: 'fixed', maxChars: 80, overlapChars: 10 } });
  assert.equal((await waitJob(job.body.data.id)).status, 'completed');
  const sales = publicUser(await app.store.user('user-sales')); const finance = publicUser(await app.store.user('user-finance'));
  const route = await app.router.route(sales, '请假需要哪些审批？');
  assert.equal(route.agent.id, 'agent-reader'); assert.deepEqual(route.knowledgeBaseIds, [kbId]); assert.equal(route.routingMode, 'auto');
  const financeRoute = await app.router.route(finance, '请假需要哪些审批？'); assert.equal(financeRoute.knowledgeBaseIds.length, 0);
  const toolRoute = await app.router.route(sales, '删除客户 CUS-001'); assert.equal(toolRoute.agent.id, 'agent-writer'); assert.equal(toolRoute.knowledgeBaseIds.length, 0);
  const session = await api('/api/ai/sessions', 'POST', { title: '请假制度咨询' }, salesToken);
  assert.equal(session.status, 201); assert.equal(session.body.data.routingMode, 'auto'); assert.deepEqual(session.body.data.knowledgeBaseIds, [kbId]);
  const helpSession = await api('/api/ai/sessions', 'POST', { title: '能力咨询' }, salesToken);
  const help = await api(`/api/ai/sessions/${helpSession.body.data.id}/messages`, 'POST', { content: '你能做什么？' }, salesToken);
  const helpRun = await waitRun(help.body.data.id); assert.equal(helpRun.status, 'completed', helpRun.error);
  const messages = await api(`/api/ai/sessions/${helpSession.body.data.id}/messages`, 'GET', undefined, salesToken);
  const answer = messages.body.data.items.at(-1).content; assert.ok(answer.includes('业务查询与办理')); assert.ok(answer.includes('部门负责人')); assert.ok(!answer.includes('当前没有可检索知识或权限内工具'));
  const modelSession = await api('/api/ai/sessions', 'POST', { title: '模型咨询' }, salesToken);
  const modelQuestion = await api(`/api/ai/sessions/${modelSession.body.data.id}/messages`, 'POST', { content: '你现在使用的是什么大模型？' }, salesToken);
  const modelRun = await waitRun(modelQuestion.body.data.id); assert.equal(modelRun.status, 'completed');
  const modelMessages = await api(`/api/ai/sessions/${modelSession.body.data.id}/messages`, 'GET', undefined, salesToken);
  const modelAnswer = modelMessages.body.data.items.at(-1).content; assert.ok(modelAnswer.includes('本地确定性规则执行器')); assert.ok(!/claude|anthropic/i.test(modelAnswer));
  const guidance = await app.capabilities.accessDenied(sales, { code: 'TEST_DENIED' }); assert.ok(guidance.includes('系统管理员')); assert.ok(!guidance.includes('模型配置页'));
  const financeUser = publicUser(await app.store.user('user-finance')); const financeDescription = await app.capabilities.describe(finance); assert.ok(!financeDescription.includes('调整本部门普通成员')); assert.ok(!financeDescription.includes('配置模型供应商'));
});

test('MCP tools are discovered and executed through the permission-aware adapter', async () => {
  const admin = publicUser(await app.store.user('user-admin')); const tools = await app.mcp.available(admin);
  assert.equal(tools.length, 1); assert.equal(tools[0].id, 'mcp:hr:leave.lookup');
  const result = await app.mcp.execute(admin, tools[0], { employeeId: 'EMP-001' });
  assert.equal(result.content[0].text, '剩余年假 5 天');
});
