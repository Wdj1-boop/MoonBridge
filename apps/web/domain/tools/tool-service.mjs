import { assert, id, json, now, publicAgent, safeJson, sha256, text } from '../../common/utils.mjs';

export class ToolService {
  constructor(store, gateway, config, access = null) { this.store = store; this.gateway = gateway; this.config = config; this.access = access; }
  async publicTool(row) {
    const stats = await this.store.get('SELECT * FROM tool_usage_stats WHERE tool_id=?', [row.id]);
    return { id: row.id, projectId: row.project_id, toolKey: row.tool_key, version: row.version, name: row.name, description: row.description,
      manifest: json(row.manifest_json, {}), manifestHash: row.manifest_hash, inputSchema: json(row.input_schema_json, {}), outputSchema: json(row.output_schema_json, {}),
      connector: json(row.connector_json, {}), riskLevel: row.risk_level, scope: row.scope, status: row.status, createdByAgentId: row.created_by_agent_id,
      createdByUserId: row.created_by_user_id, approvedBy: row.approved_by, approvedAt: row.approved_at, createdAt: row.created_at, updatedAt: row.updated_at,
      stats: stats ? { callCount: stats.call_count, successCount: stats.success_count, failureCount: stats.failure_count, deniedCount: stats.denied_count,
        distinctSessionCount: stats.distinct_session_count, distinctUserCount: stats.distinct_user_count, avgLatencyMs: stats.avg_latency_ms, lastUsedAt: stats.last_used_at } : null };
  }
  async list(user, projectId) {
    const rows = projectId ? await this.store.all('SELECT * FROM tool_definitions WHERE project_id=? ORDER BY created_at DESC', [projectId]) : await this.store.all('SELECT * FROM tool_definitions ORDER BY created_at DESC');
    const admin = await this.access.systemAdmin(user);
    return Promise.all(rows.filter(row => admin || ['project_active', 'pending_approval'].includes(row.status) || row.created_by_user_id === user.id).map(row => this.publicTool(row)));
  }
  async get(toolId) { const row = await this.store.get('SELECT * FROM tool_definitions WHERE id=?', [toolId]); assert(row, 404, 'TOOL_NOT_FOUND', '工具不存在'); return row; }
  async create(user, input, agent = null) {
    if (!agent) await this.access.require(user, 'tool.create', { projectId: input.projectId ?? 'project-default' });
    const manifest = input.manifest ?? { type: 'interface', interfaceCode: input.interfaceCode };
    assert(manifest.type === 'interface' && text(manifest.interfaceCode, 190), 400, 'TOOL_MANIFEST_INVALID', '当前仅支持登记已注册接口工具');
    assert(await this.store.interfaceByCode(manifest.interfaceCode), 400, 'TOOL_INTERFACE_NOT_FOUND', '工具引用的接口未注册');
    const toolKey = text(input.toolKey, 190) || `tool_${manifest.interfaceCode.replace(/\W/g, '_')}`;
    assert(/^[a-zA-Z][a-zA-Z0-9_.-]{2,189}$/.test(toolKey), 400, 'TOOL_KEY_INVALID', '工具标识格式不正确');
    const version = Math.max(1, Number(input.version) || 1); const projectId = text(input.projectId, 128) || 'project-default';
    const hash = sha256(safeJson({ projectId, toolKey, version, manifest, inputSchema: input.inputSchema ?? {}, outputSchema: input.outputSchema ?? {} }));
    const duplicate = await this.store.get('SELECT * FROM tool_definitions WHERE project_id=? AND tool_key=? AND version=? AND manifest_hash=?', [projectId, toolKey, version, hash]);
    if (duplicate) return this.publicTool(duplicate);
    const risk = text(input.riskLevel, 32) || 'R1'; const timestamp = now(); const toolId = id('tool');
    const status = ['R3', 'critical', 'high'].includes(risk) ? 'pending_approval' : 'temporary_active';
    await this.store.insert('tool_definitions', { id: toolId, tenant_id: 'default', project_id: projectId, tool_key: toolKey, version,
      name: text(input.name, 190) || toolKey, description: text(input.description, 2000), manifest_json: safeJson(manifest), manifest_hash: hash,
      input_schema_json: safeJson(input.inputSchema ?? {}), output_schema_json: safeJson(input.outputSchema ?? {}), connector_json: safeJson(manifest),
      risk_level: risk, scope: 'temporary', status, created_by_agent_id: agent?.id ?? input.agentId ?? null, created_by_user_id: user.id,
      approved_by: null, approved_at: null, created_at: timestamp, updated_at: timestamp });
    if (status === 'pending_approval') await this.store.insert('tool_upgrade_records', { id: id('tup'), tenant_id: 'default', tool_id: toolId,
      from_status: 'temporary_review', to_status: 'pending_approval', from_version: version, to_version: version, trigger_snapshot_json: safeJson({ reason: 'HIGH_RISK_TOOL' }),
      requested_by: agent?.id ?? user.id, reviewed_by: null, review_comment: null, created_at: timestamp, reviewed_at: null });
    return this.publicTool(await this.get(toolId));
  }
  async createVersion(user, toolId, input) {
    const current = await this.get(toolId); await this.access.require(user, 'tool.manage', { projectId: current.project_id });
    const latest = await this.store.get('SELECT MAX(version) AS version FROM tool_definitions WHERE project_id=? AND tool_key=?', [current.project_id, current.tool_key]);
    return this.create(user, { ...input, projectId: current.project_id, toolKey: current.tool_key, version: Number(latest.version) + 1, agentId: current.created_by_agent_id });
  }
  async transition(user, toolId, target, comment = '') {
    const action = target;
    await this.access.require(user, action === 'approve' ? 'tool.approve' : 'tool.manage');
    const current = await this.get(toolId);
    const allowed = { approve: ['pending_approval'], reject: ['pending_approval'], suspend: ['temporary_active', 'project_active', 'pending_approval'], deprecate: ['project_active'] }; const expected = allowed[action]; assert(expected?.includes(current.status), 409, 'TOOL_STATE_INVALID', `当前状态 ${current.status} 不允许执行 ${action}`);
    const status = { approve: 'project_active', reject: 'rejected', suspend: 'suspended', deprecate: 'deprecated' }[action]; const timestamp = now();
    await this.store.update('tool_definitions', toolId, { status, scope: action === 'approve' ? 'project' : current.scope,
      approved_by: action === 'approve' ? user.id : current.approved_by, approved_at: action === 'approve' ? timestamp : current.approved_at, updated_at: timestamp });
    await this.store.insert('tool_upgrade_records', { id: id('tup'), tenant_id: 'default', tool_id: toolId, from_status: current.status, to_status: status,
      from_version: current.version, to_version: current.version, trigger_snapshot_json: safeJson({ manual: true }), requested_by: current.created_by_user_id,
      reviewed_by: user.id, review_comment: text(comment, 1000), created_at: timestamp, reviewed_at: timestamp });
    return this.publicTool(await this.get(toolId));
  }
  async refreshStats(toolId) {
    const tool = await this.get(toolId); const since = new Date(Date.now() - this.config.toolLifecycle.windowDays * 86400000).toISOString();
    const stats = await this.store.get(`SELECT COUNT(*) AS calls, SUM(CASE WHEN status='succeeded' THEN 1 ELSE 0 END) AS succeeded,
      SUM(CASE WHEN status='failed' THEN 1 ELSE 0 END) AS failed, SUM(CASE WHEN status='denied' THEN 1 ELSE 0 END) AS denied,
      COUNT(DISTINCT session_id) AS sessions, COUNT(DISTINCT user_id) AS users, AVG(latency_ms) AS latency, MAX(created_at) AS last_used
      FROM tool_usage_events WHERE tool_id=? AND created_at>=?`, [toolId, since]);
    const values = { tool_id: toolId, tenant_id: 'default', project_id: tool.project_id, window_start: since,
      call_count: Number(stats.calls ?? 0), success_count: Number(stats.succeeded ?? 0), failure_count: Number(stats.failed ?? 0), denied_count: Number(stats.denied ?? 0),
      distinct_session_count: Number(stats.sessions ?? 0), distinct_user_count: Number(stats.users ?? 0), avg_latency_ms: Number(stats.latency ?? 0), last_used_at: stats.last_used ?? now() };
    await this.store.upsert('tool_usage_stats', values, 'tool_id'); return values;
  }
  async checkPromotion(toolId, actorId) {
    const tool = await this.get(toolId); if (tool.status !== 'temporary_active') return null;
    const stats = await this.refreshStats(toolId); const config = this.config.toolLifecycle;
    const successRate = stats.call_count ? stats.success_count / stats.call_count : 0;
    const eligible = stats.success_count >= config.successCalls && stats.distinct_session_count >= config.distinctSessions && stats.distinct_user_count >= config.distinctUsers && successRate >= config.minSuccessRate;
    if (!eligible) return null;
    await this.store.update('tool_definitions', toolId, { status: 'pending_approval', updated_at: now() });
    const timestamp = now();
    await this.store.insert('tool_upgrade_records', { id: id('tup'), tenant_id: 'default', tool_id: toolId, from_status: 'temporary_active', to_status: 'pending_approval',
      from_version: tool.version, to_version: tool.version, trigger_snapshot_json: safeJson({ stats, successRate }), requested_by: actorId, reviewed_by: null, review_comment: null, created_at: timestamp, reviewed_at: null });
    return this.publicTool(await this.get(toolId));
  }
  async execute(user, toolId, agentId, input, context = {}) {
    const tool = await this.get(toolId); const agent = publicAgent(await this.store.agent(agentId));
    assert(agent && agent.status === 'active', 404, 'AGENT_NOT_FOUND', '执行 Agent 不存在或已停用');
    assert(['temporary_active', 'project_active'].includes(tool.status), 409, 'TOOL_NOT_ACTIVE', '工具当前状态不可调用');
    if (tool.status === 'temporary_active') assert(tool.created_by_agent_id === agentId, 403, 'TEMP_TOOL_SCOPE_DENIED', '临时工具仅允许创建它的 Agent 使用');
    const started = Date.now(); const runId = context.runId ?? null; const sessionId = context.sessionId ?? null;
    try {
      const manifest = json(tool.manifest_json, {});
      const output = await this.gateway.execute({ user, agent, interfaceCode: manifest.interfaceCode, input: input ?? {}, requestId: context.requestId ?? id('toolreq'), runId, stepId: context.stepId, idempotencyKey: context.idempotencyKey ?? id('toolcall') });
      await this.recordUsage(toolId, { sessionId, runId, agentId, userId: user.id, status: 'succeeded', latency: Date.now() - started });
      return output;
    } catch (error) {
      await this.recordUsage(toolId, { sessionId, runId, agentId, userId: user.id, status: [401, 403].includes(error.status) ? 'denied' : 'failed', latency: Date.now() - started, errorCode: error.code });
      throw error;
    }
  }
  async recordUsage(toolId, event) {
    await this.store.insert('tool_usage_events', { id: id('tue'), tenant_id: 'default', tool_id: toolId, session_id: event.sessionId,
      run_id: event.runId, agent_id: event.agentId, user_id: event.userId, status: event.status, latency_ms: event.latency,
      idempotency_key: event.idempotencyKey ?? null, error_code: event.errorCode ?? null, created_at: now() });
    await this.refreshStats(toolId); await this.checkPromotion(toolId, event.agentId);
  }
  async upgrades(toolId) { await this.get(toolId); return (await this.store.all('SELECT * FROM tool_upgrade_records WHERE tool_id=? ORDER BY created_at DESC', [toolId])).map(row => ({ id: row.id, fromStatus: row.from_status, toStatus: row.to_status, fromVersion: row.from_version, toVersion: row.to_version, trigger: json(row.trigger_snapshot_json, {}), requestedBy: row.requested_by, reviewedBy: row.reviewed_by, reviewComment: row.review_comment, createdAt: row.created_at, reviewedAt: row.reviewed_at })); }
  async available(projectId, agentId) { return (await this.store.all("SELECT * FROM tool_definitions WHERE project_id=? AND status IN ('temporary_active','project_active')", [projectId])).filter(tool => tool.status === 'project_active' || tool.created_by_agent_id === agentId).map(tool => ({ id: tool.id, toolKey: tool.tool_key, version: tool.version, description: tool.description, status: tool.status })); }
}
