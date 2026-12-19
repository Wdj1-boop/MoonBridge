import { assert, id, json, now, publicAgent, safeJson, sha256, text } from '../../common/utils.mjs';

const safe = (value, max = 1200) => text(value, max);
const tokens = value => Math.ceil(String(value ?? '').length / 2);
const sensitive = value => /password|api[ _-]?key|secret|token|密码|密钥|访问令牌/i.test(String(value));

export class ContextService {
  constructor(store, config, models) { this.store = store; this.config = config; this.models = models; }
  async session(sessionId) { const row = await this.store.get("SELECT * FROM ai_sessions WHERE id=? AND status != 'deleted'", [sessionId]); assert(row, 404, 'SESSION_NOT_FOUND', '会话不存在'); return row; }
  async budgetFor(session) {
    const fallback = { modelContextWindow: this.config.context.maxInputTokens + this.config.context.outputReserveTokens, inputLimit: this.config.context.maxInputTokens, outputReserveTokens: this.config.context.outputReserveTokens };
    try {
      const agent = publicAgent(await this.store.agent(session.agent_id)); const execution = this.models.executionFor(agent); const client = await this.models.remoteClient(execution);
      const settings = client?.config?.settings ?? {};
      const modelContextWindow = Number(settings.contextWindowTokens ?? settings.maxContextTokens ?? fallback.modelContextWindow);
      const outputReserveTokens = Number(settings.outputReserveTokens ?? fallback.outputReserveTokens);
      return { modelContextWindow, outputReserveTokens, inputLimit: Math.max(256, modelContextWindow - outputReserveTokens) };
    } catch { return fallback; }
  }
  async compressIfNeeded(sessionId, requiredTokens = 0) {
    const session = await this.session(sessionId);
    const last = session.last_compressed_message_id ? await this.store.get('SELECT created_at FROM ai_messages WHERE id=?', [session.last_compressed_message_id]) : null;
    const messages = await this.store.all(`SELECT * FROM ai_messages WHERE session_id=? ${last ? 'AND created_at>?' : ''} ORDER BY created_at`, last ? [sessionId, last.created_at] : [sessionId]);
    const totalTokens = messages.reduce((sum, message) => sum + message.token_count, 0);
    const recentCount = this.config.context.recentMessages; const budget = await this.budgetFor(session);
    const softLimit = Math.min(this.config.context.compressThresholdTokens, Math.floor(budget.inputLimit * 0.8));
    if (messages.length <= recentCount || (totalTokens + requiredTokens < softLimit && messages.length < this.config.context.compressMessageLimit)) return null;
    const candidates = messages.slice(0, -recentCount); if (!candidates.length) return null;
    const timestamp = now(); const segmentId = id('cseg');
    await this.store.insert('context_segments', { id: segmentId, tenant_id: 'default', session_id: sessionId,
      start_message_id: candidates[0].id, end_message_id: candidates.at(-1).id, message_count: candidates.length,
      original_token_count: candidates.reduce((sum, message) => sum + message.token_count, 0), status: 'compressing', created_at: timestamp });
    try {
      const sourceHash = sha256(candidates.map(message => `${message.id}:${message.content}`).join('\n'));
      const summary = await this.summarize(session, candidates); const summaryId = id('csum');
      await this.store.insert('context_summaries', { id: summaryId, tenant_id: 'default', segment_id: segmentId, session_id: sessionId,
        level: 1, summary_text: summary.text, key_facts_json: safeJson(summary.keyFacts), open_tasks_json: safeJson(summary.openTasks), citations_json: safeJson(summary.citations),
        token_count: tokens(summary.text), summary_model: summary.model, source_hash: sourceHash, created_at: now() });
      await this.store.update('context_segments', segmentId, { status: 'ready' });
      await this.store.update('ai_sessions', sessionId, { latest_summary_id: summaryId, last_compressed_message_id: candidates.at(-1).id, context_version: Number(session.context_version) + 1, updated_at: now() });
      return summaryId;
    } catch (error) { await this.store.update('context_segments', segmentId, { status: 'failed' }); throw error; }
  }
  async summarize(session, messages) {
    const rawAgent = await this.store.agent(session.agent_id); const agent = publicAgent(rawAgent);
    const source = messages.map(message => `${message.role === 'user' ? '用户' : '助手'}：${safe(message.content, 500)}`).join('\n');
    if (this.config.agentModel.allowRemoteContent && agent) {
      try {
        const execution = this.models.executionFor(agent); const client = await this.models.remoteClient(execution);
        if (client) {
          const content = await client.chat([{ role: 'system', content: '你是会话压缩器。保留用户目标、已确认事实、决定、未完成事项和引用，不新增事实，不保留密钥。用300字以内中文输出。' }, { role: 'user', content: source }], 0, execution.model);
          return { text: safe(content, 1800), model: execution.model, keyFacts: [], openTasks: [], citations: [] };
        }
      } catch { /* deterministic compression remains available */ }
    }
    const users = messages.filter(message => message.role === 'user'); const first = users[0]?.content ?? ''; const last = users.at(-1)?.content ?? '';
    const facts = messages.slice(-6).map(message => `${message.role === 'user' ? '用户' : '助手'}：${safe(message.content, 180)}`);
    return { text: safe(`历史对话共 ${messages.length} 条。初始目标：${safe(first, 240)}\n近期事实：\n${facts.join('\n')}\n最新用户目标：${safe(last, 240)}`, 1800), model: 'deterministic-extractive-v1',
      keyFacts: facts, openTasks: last ? [safe(last, 240)] : [], citations: messages.filter(message => message.run_id).map(message => message.run_id) };
  }
  async remember(session, input) {
    const valueText = safe(input.value?.text ?? JSON.stringify(input.value ?? ''), 1600); if (sensitive(valueText)) return null;
    const key = text(input.canonicalKey, 500); if (!key) return null;
    const existing = await this.store.get('SELECT * FROM memory_objects WHERE session_id=? AND canonical_key=?', [session.id, key]); const timestamp = now();
    const expires = new Date(Date.now() + this.config.context.memoryTtlSeconds * 1000).toISOString();
    const sourceIds = [...new Set([...(existing ? json(existing.source_message_ids_json, []) : []), input.messageId].filter(Boolean))].slice(-20);
    if (existing) {
      const occurrences = Number(existing.occurrence_count) + 1;
      await this.store.update('memory_objects', existing.id, { value_json: safeJson({ text: valueText, ...(input.value ?? {}) }), source_message_ids_json: safeJson(sourceIds),
        occurrence_count: occurrences, status: occurrences >= 2 || input.explicit ? 'active' : existing.status, last_seen_at: timestamp, expires_at: expires, version: Number(existing.version) + 1 });
      return existing.id;
    }
    const memoryId = id('mem');
    await this.store.insert('memory_objects', { id: memoryId, tenant_id: 'default', session_id: session.id, project_id: session.project_id,
      object_type: input.objectType ?? 'fact', canonical_key: key, aliases_json: safeJson(input.aliases ?? []), value_json: safeJson({ text: valueText, ...(input.value ?? {}) }),
      source_message_ids_json: safeJson(sourceIds), confidence: input.confidence ?? 0.95, sensitivity: 'normal', status: input.explicit ? 'active' : 'candidate',
      occurrence_count: 1, hit_count: 0, first_seen_at: timestamp, last_seen_at: timestamp, expires_at: expires, version: 1 });
    return memoryId;
  }
  async extractMemory(session, message) {
    if (message.role !== 'user' || sensitive(message.content)) return [];
    const writes = []; const identifiers = message.content.match(/\b(?:CUS|ORD|PRJ|DOC|KB|EMP|ASSET|TASK)-[A-Z0-9-]+\b/g) ?? [];
    for (const identifier of new Set(identifiers)) writes.push(await this.remember(session, { canonicalKey: identifier, objectType: 'entity', value: { text: identifier }, messageId: message.id }));
    const explicit = message.content.match(/(?:请记住|记住)(?:一下|下)?[：:，,\s]*(.{2,500})/);
    if (explicit) writes.push(await this.remember(session, { canonicalKey: `fact:${sha256(explicit[1])}`, objectType: 'preference', value: { text: explicit[1] }, messageId: message.id, explicit: true }));
    return writes.filter(Boolean);
  }
  async buildSnapshot(session, run, policy, retrievalItems, toolVersions) {
    const budget = await this.budgetFor(session);
    const requiredTokens = retrievalItems.reduce((sum, item) => sum + tokens(item.content), 0) + toolVersions.reduce((sum, tool) => sum + tokens(tool.description), 0);
    await this.compressIfNeeded(session.id, requiredTokens); const refreshed = await this.session(session.id);
    const recent = await this.store.all('SELECT * FROM ai_messages WHERE session_id=? ORDER BY created_at DESC LIMIT ?', [session.id, this.config.context.recentMessages]);
    const summaries = await this.store.all("SELECT * FROM context_summaries WHERE session_id=? ORDER BY created_at DESC LIMIT 3", [session.id]);
    const memories = await this.store.all("SELECT * FROM memory_objects WHERE session_id=? AND status='active' ORDER BY last_seen_at DESC LIMIT 12", [session.id]);
    const timestamp = Date.now(); const fresh = memories.filter(memory => Date.parse(memory.expires_at) > timestamp);
    for (const memory of fresh) if (run.messageContent?.includes(memory.canonical_key)) await this.store.execute('UPDATE memory_objects SET hit_count=hit_count+1 WHERE id=?', [memory.id]);
    const sections = [
      `【当前任务】\n${run.messageContent}`,
      summaries.length ? `【历史摘要】\n${summaries.reverse().map(item => item.summary_text).join('\n---\n')}` : '',
      fresh.length ? `【会话记忆】\n${fresh.map(memory => `${memory.canonical_key}: ${json(memory.value_json, {}).text ?? ''}`).join('\n')}` : '',
      retrievalItems.length ? `【知识库精排内容】\n${retrievalItems.map((item, index) => `[知识 ${index + 1}] 来源：${item.documentName}\n${item.content}`).join('\n\n')}` : '',
      toolVersions.length ? `【可用工具】\n${toolVersions.map(tool => `${tool.toolKey ?? tool.tool_key}: ${tool.description ?? ''}`).join('\n')}` : '',
      recent.length ? `【最近对话】\n${recent.reverse().map(message => `${message.role === 'user' ? '用户' : '助手'}：${message.content}`).join('\n')}` : '',
    ].filter(Boolean);
    const maxChars = budget.inputLimit * 2; let prompt = sections.join('\n\n');
    if (prompt.length > maxChars) prompt = `${prompt.slice(0, maxChars - 80)}\n【上下文已按模型预算裁剪】`;
    const snapshotId = id('ctx');
    await this.store.insert('context_snapshots', { id: snapshotId, tenant_id: 'default', run_id: run.id, session_id: session.id,
      policy_snapshot_json: safeJson(policy), recent_message_ids_json: safeJson(recent.map(message => message.id)), summary_ids_json: safeJson(summaries.map(item => item.id)),
      memory_object_ids_json: safeJson(fresh.map(item => item.id)), retrieval_item_ids_json: safeJson(retrievalItems.map(item => item.chunkId ?? item.id)),
      tool_versions_json: safeJson(toolVersions.map(tool => ({ id: tool.id, version: tool.version }))), token_budget_json: safeJson({ modelContextWindow: budget.modelContextWindow, maxInputTokens: budget.inputLimit, estimatedTokens: tokens(prompt), outputReserveTokens: budget.outputReserveTokens, automaticCompression: true }),
      prompt_text: prompt, context_hash: sha256(prompt), created_at: now() });
    await this.store.update('ai_runs', run.id, { context_snapshot_id: snapshotId });
    return { snapshotId, prompt, summaries, memories: fresh };
  }
}
