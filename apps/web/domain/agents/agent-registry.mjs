import { ApiError, assert, clone, id, json, publicAgent, publicUser, safeJson, text } from '../../common/utils.mjs';

export class AgentRegistry {
  constructor(store, models) { this.store = store; this.models = models; }
  async list() { return (await this.store.agents()).filter(agent => agent.status !== 'deleted').map(publicAgent); }
  async get(agentId) { const agent = publicAgent(await this.store.agent(agentId)); assert(agent && agent.status !== 'deleted', 404, 'AGENT_NOT_FOUND', `Agent 不存在：${agentId}`); return agent; }
  async upsert(input, actorId) {
    const agentId = input.id ?? id('agent');
    assert(/^[a-zA-Z0-9_-]{3,80}$/.test(agentId), 400, 'SCHEMA_INVALID', 'Agent ID 仅允许字母、数字、下划线和连字符');
    assert(text(input.name, 100), 400, 'SCHEMA_INVALID', 'Agent 名称不能为空');
    assert(await this.store.department(input.departmentId), 400, 'SCHEMA_INVALID', 'Agent 所属部门不存在');
    const current = await this.store.agent(agentId); const timestamp = new Date().toISOString();
    assert(current?.status !== 'deleted', 409, 'AGENT_DELETED', '已删除的 Agent 不能恢复或覆盖，请使用新的 Agent ID');
    const role = text(input.role, 50) || 'worker';
    const roleDefinition = await this.store.baseDataValue('agent_role', role);
    assert(roleDefinition && roleDefinition.active, 400, 'BASE_DATA_INVALID', 'Agent 角色未登记或已停用，请先在基础信息中配置');
    const config = input.config ?? { tools: ['record.query'] };
    const execution = config.execution ?? { provider: 'deterministic', model: 'deterministic-dag', temperature: 0 };
    this.models.validateExecution(execution);
    config.execution = { ...execution, temperature: Math.min(1, Math.max(0, Number(execution.temperature ?? 0))) };
    await this.store.upsert('agents', {
      id: agentId, tenant_id: 'default', name: text(input.name, 100), role,
      description: text(input.description, 1000), department_id: input.departmentId,
      owner_user_id: input.ownerUserId ?? actorId, status: ['active', 'disabled'].includes(input.status) ? input.status : 'active',
      version: current ? Number(current.version) + 1 : 1, config_json: safeJson(config),
      created_at: current?.created_at ?? timestamp, updated_at: timestamp,
    });
    return this.get(agentId);
  }
  async update(agentId, input, actorId) {
    const current = await this.get(agentId);
    return this.upsert({ ...current, ...input, id: agentId, departmentId: input.departmentId ?? current.departmentId, ownerUserId: current.ownerUserId, config: input.config ?? current.config }, actorId);
  }
  async remove(agentId) {
    const current = await this.get(agentId);
    const active = await this.store.get("SELECT COUNT(*) AS count FROM agent_runs WHERE (agent_id=? OR plan_json LIKE ?) AND status IN ('queued','running','cancelling')", [agentId, `%\"agentId\":\"${agentId}\"%`]);
    assert(!Number(active.count), 409, 'AGENT_RUN_ACTIVE', '该 Agent 仍有运行中的任务，请等待结束或取消后再删除');
    const timestamp = new Date().toISOString();
    await this.store.transaction(async () => {
      await this.store.execute("UPDATE agents SET status='deleted', version=?, updated_at=? WHERE id=?", [Number(current.version) + 1, timestamp, agentId]);
      await this.store.execute("DELETE FROM permissions WHERE subject_type='agent' AND subject_id=?", [agentId]);
    });
    return { deleted: true, id: agentId, mode: 'soft', deletedAt: timestamp };
  }
}

function planFor(template, agentId, input) {
  if (template === 'inspect') return [
    { id: 'collect', name: '权限内信息采集', agentId: 'agent-reader', interfaceCode: 'customer.read', input: { query: input.query ?? '' }, dependsOn: [] },
    { id: 'semantic', name: '语义关联分析', agentId: 'agent-reader', interfaceCode: 'customer.search', input: { query: input.query || '老系统 权限', limit: 5 }, dependsOn: [] },
    { id: 'policy', name: '有效权限复核', agentId: 'agent-auditor', interfaceCode: 'permission.info.read', input: {}, dependsOn: [] },
    { id: 'summary', name: '协作结果汇总', agentId: 'agent-coordinator', action: 'summary', dependsOn: ['collect', 'semantic', 'policy'] },
  ];
  if (template === 'controlled-create') return [
    { id: 'create', name: '受控新增客户信息', agentId: 'agent-writer', interfaceCode: 'customer.create', input: input.record ?? { title: input.title, content: input.content, owner: input.owner }, dependsOn: [] },
    { id: 'verify', name: '独立 Agent 回读验证', agentId: 'agent-reader', interfaceCode: 'customer.read', input: { id: '{{steps.create.output.record.id}}' }, dependsOn: ['create'] },
    { id: 'policy', name: '权限证据复核', agentId: 'agent-auditor', interfaceCode: 'permission.info.read', input: {}, dependsOn: ['create'] },
    { id: 'summary', name: '业务闭环结果汇总', agentId: 'agent-coordinator', action: 'summary', dependsOn: ['create', 'verify', 'policy'] },
  ];
  if (template === 'delete-check') return [
    { id: 'delete', name: '验证 Agent 删除权限边界', agentId: 'agent-writer', interfaceCode: 'customer.delete', input: { id: input.id ?? 'CUS-001' }, dependsOn: [] },
    { id: 'verify', name: '独立核验记录状态', agentId: 'agent-reader', interfaceCode: 'customer.read', input: { id: input.id ?? 'CUS-001' }, dependsOn: ['delete'], allowErrorCodes: ['RECORD_NOT_FOUND'] },
    { id: 'summary', name: '拦截结果汇总', agentId: 'agent-coordinator', action: 'summary', dependsOn: ['delete', 'verify'] },
  ];
  if (template === 'single') return [{ id: 'invoke', name: input.name ?? '单 Agent 工具调用', agentId, action: !input.interfaceCode && input.task ? 'model-tool' : undefined, task: input.task, interfaceCode: input.interfaceCode, input: input.input ?? {}, dependsOn: [] }];
  if (template === 'custom') return input.plan;
  throw new ApiError(400, 'TEMPLATE_NOT_FOUND', `未知任务模板：${template}`);
}

function resolvePath(root, path) { return path.split('.').reduce((value, key) => value?.[key], root); }
function interpolate(value, state) {
  if (typeof value === 'string') {
    const exact = value.match(/^\{\{([^}]+)\}\}$/);
    if (exact) return resolvePath(state, exact[1]);
    return value.replace(/\{\{([^}]+)\}\}/g, (_, path) => String(resolvePath(state, path) ?? ''));
  }
  if (Array.isArray(value)) return value.map(item => interpolate(item, state));
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([key, child]) => [key, interpolate(child, state)]));
  return value;
}

export function publicRun(row) {
  if (!row) return null;
  return { id: row.id, tenantId: row.tenant_id ?? 'default', agentId: row.agent_id, initiatedBy: row.initiated_by, template: row.template, input: json(row.input_json, {}), plan: json(row.plan_json, []), sharedState: json(row.shared_state_json, {}), status: row.status, currentStep: row.current_step, error: row.error, evidenceKey: row.evidence_key, attempt: Number(row.attempt ?? 0), leaseExpiresAt: row.lease_expires_at ?? null, createdAt: row.created_at, updatedAt: row.updated_at, completedAt: row.completed_at };
}

export class TaskOrchestrator {
  constructor(store, gateway, middleware, registry, models, worker = {}) {
    this.store = store; this.gateway = gateway; this.middleware = middleware; this.registry = registry; this.models = models;
    this.worker = { enabled: true, leaseMs: 15000, heartbeatMs: 5000, pollMs: 1000, recoveryBatchSize: 100, outboxMaxAttempts: 10, outboxLeaseMs: 10000, outboxRetryBaseMs: 100, maxReadOnlyAttempts: 3, ...worker };
    this.workerId = this.worker.workerId ?? id('worker'); this.active = new Map(); this.timers = new Set(); this.closing = false; this.recovering = null; this.publishingOutbox = null; this.outboxKick = null;
    this.onError = () => {};
  }
  async init() {
    if (this.worker.enabled === false) return;
    await this.recover(); await this.publishOutbox();
    const poll = setInterval(() => this.recover().then(() => this.publishOutbox()).catch(this.onError), this.worker.pollMs); poll.unref();
    const heartbeat = setInterval(() => this.heartbeat().catch(this.onError), this.worker.heartbeatMs); heartbeat.unref();
    this.timers.add(poll); this.timers.add(heartbeat);
  }
  scheduleOutbox() {
    if (this.worker.enabled === false || this.closing || this.outboxKick) return;
    this.outboxKick = setImmediate(async () => { this.outboxKick = null; if (!this.closing) await this.publishOutbox().catch(this.onError); });
  }
  async publishOutbox() {
    if (this.publishingOutbox) return this.publishingOutbox;
    const pending = this.performOutboxPublish(); this.publishingOutbox = pending;
    try { await pending; } finally { if (this.publishingOutbox === pending) this.publishingOutbox = null; }
  }
  async performOutboxPublish() {
    const timestamp = new Date().toISOString();
    for (const candidate of await this.store.outboxReady(timestamp, this.worker.recoveryBatchSize)) {
      const event = await this.store.claimOutboxEvent(candidate.id, this.workerId, new Date(Date.now() + this.worker.outboxLeaseMs).toISOString(), timestamp);
      if (!event) continue;
      if (Number(event.attempts) > this.worker.outboxMaxAttempts) { await this.store.deadLetterOutbox(event.id, this.workerId, 'OUTBOX_MAX_ATTEMPTS'); continue; }
      try {
        await this.middleware.queue.publish(event.event_type, { ...json(event.payload_json, {}), eventId: event.id, outboxAttempt: Number(event.attempts) });
        await this.store.completeOutboxEvent(event.id, this.workerId);
      } catch (error) {
        if (Number(event.attempts) >= this.worker.outboxMaxAttempts) await this.store.deadLetterOutbox(event.id, this.workerId, error.message);
        else {
          const delay = Math.min(this.worker.outboxRetryBaseMs * 2 ** Math.min(Number(event.attempts) - 1, 10), 30000);
          await this.store.failOutboxEvent(event.id, this.workerId, new Date(Date.now() + delay).toISOString(), error.message);
        }
      }
    }
  }
  leaseExpiry() { return new Date(Date.now() + this.worker.leaseMs).toISOString(); }
  status() { return { workerId: this.workerId, enabled: this.worker.enabled !== false, activeRuns: this.active.size, closing: this.closing, leaseMs: this.worker.leaseMs, heartbeatMs: this.worker.heartbeatMs, pollMs: this.worker.pollMs }; }
  async recover() {
    if (this.closing) return;
    if (this.recovering) return this.recovering;
    const pending = this.performRecovery(); this.recovering = pending;
    try { await pending; } finally { if (this.recovering === pending) this.recovering = null; }
  }
  async performRecovery() {
    const timestamp = new Date().toISOString();
    for (const run of await this.store.expiredRuns(timestamp, this.worker.recoveryBatchSize)) {
      if (await this.readOnlyRecoverable(run)) await this.store.requeueExpiredRun(run.id, Number(run.fencing_token), timestamp);
      else await this.store.expireRun(run.id, Number(run.fencing_token), timestamp);
    }
    if (this.closing) return;
    for (const run of await this.store.queuedRuns(this.worker.recoveryBatchSize)) this.schedule(run.id);
  }
  async readOnlyRecoverable(run) {
    if (Number(run.attempt ?? 0) >= this.worker.maxReadOnlyAttempts) return false;
    const plan = json(run.plan_json, []);
    if (!plan.length) return false;
    for (const step of plan) {
      if (step.action === 'summary') continue;
      if (step.action || !step.interfaceCode) return false;
      const iface = await this.store.interfaceByCode(step.interfaceCode);
      if (!iface || !['read', 'search', 'permission'].includes(iface.action)) return false;
    }
    return true;
  }
  schedule(runId) {
    if (this.closing || this.active.has(runId)) return this.active.get(runId);
    let finish;
    const promise = new Promise(resolve => { finish = resolve; }); this.active.set(runId, promise);
    setImmediate(async () => {
      try { await this.execute(runId); }
      catch (error) { this.onError(error); }
      finally { this.active.delete(runId); finish(); }
    });
    return promise;
  }
  async drain() { while (this.active.size) await Promise.allSettled([...this.active.values()]); }
  async heartbeat() {
    for (const runId of this.active.keys()) {
      const run = await this.store.run(runId);
      if (run?.status === 'running' && run.worker_id === this.workerId) {
        await this.store.renewRunLease(runId, this.workerId, Number(run.fencing_token), this.leaseExpiry());
      }
    }
  }
  async close() {
    this.closing = true;
    for (const timer of this.timers) clearInterval(timer);
    this.timers.clear(); await this.drain(); await this.publishOutbox();
  }
  async updateOwned(runId, patch, fencing, event = null) {
    const updated = event ? await this.store.updateRunWithOutbox(runId, patch, fencing, event) : await this.store.updateRun(runId, patch, fencing);
    if (event) this.scheduleOutbox();
    assert(updated, 409, 'RUN_FENCED', '任务租约已失效，旧 Worker 的状态写入已被拒绝');
  }
  async validatePlan(plan) {
    assert(Array.isArray(plan) && plan.length > 0 && plan.length <= 12, 400, 'PLAN_INVALID', '任务计划必须包含 1–12 个步骤');
    const ids = new Set();
    for (const step of plan) {
      assert(/^[a-zA-Z0-9_-]{2,60}$/.test(step.id) && !ids.has(step.id), 400, 'PLAN_INVALID', '步骤 ID 重复或格式不正确'); ids.add(step.id);
      assert(step.agentId && (step.action === 'summary' || step.action === 'model-tool' || step.interfaceCode), 400, 'PLAN_INVALID', `步骤 ${step.id} 缺少 Agent 或接口`);
      if (step.interfaceCode) assert(await this.store.interfaceByCode(step.interfaceCode), 400, 'PLAN_INVALID', `步骤 ${step.id} 引用了未登记接口`);
      for (const dependency of step.dependsOn ?? []) assert(ids.has(dependency), 400, 'PLAN_INVALID', `步骤 ${step.id} 的依赖必须在其之前定义：${dependency}`);
    }
    return plan.map(step => ({ ...step, dependsOn: step.dependsOn ?? [], input: step.input ?? {} }));
  }
  async start(user, options) {
    assert(!this.closing, 503, 'WORKER_STOPPING', '任务服务正在停止，暂不接受新任务');
    const template = options.template ?? 'inspect'; const input = options.input ?? {};
    const agentId = options.agentId ?? (template === 'single' ? 'agent-reader' : 'agent-coordinator');
    const primaryAgent = await this.registry.get(agentId);
    assert(primaryAgent.status === 'active', 409, 'AGENT_DISABLED', 'Agent 已停用，不能发起新任务');
    const plan = await this.validatePlan(clone(planFor(template, agentId, input)));
    for (const step of plan) { const agent = await this.registry.get(step.agentId); assert(agent.status === 'active', 409, 'AGENT_DISABLED', `Agent 已停用：${step.agentId}`); }
    const runId = id('run');
    await this.store.createRun({ id: runId, tenantId: user.tenantId ?? user.tenant_id ?? 'default', agentId, userId: user.id, template, input, plan }, { type: 'agent.run.queued', payload: { runId, template, userId: user.id } });
    this.scheduleOutbox();
    if (this.worker.enabled !== false) this.schedule(runId);
    return publicRun(await this.store.run(runId));
  }
  async execute(runId) {
    const initial = await this.store.claimQueuedRun(runId, this.workerId, this.leaseExpiry());
    if (!initial) return false;
    const fencing = { workerId: this.workerId, token: Number(initial.fencing_token), tenantId: initial.tenant_id ?? 'default' };
    try { await this.executeClaimed(initial, fencing); }
    catch (error) {
      if (error.code !== 'RUN_FENCED') {
        const updated = await this.store.updateRun(runId, {
          status: 'failed', error: error.message, currentStep: null, completedAt: new Date().toISOString(), workerId: null, leaseExpiresAt: null,
        }, fencing, { type: 'agent.run.completed', payload: { runId, status: 'failed', error: error.message } }).catch(() => false);
        this.scheduleOutbox();
        if (updated) this.onError(error);
      }
    }
    return true;
  }
  async executeClaimed(initial, fencing) {
    const runId = initial.id; const plan = json(initial.plan_json, []); const state = json(initial.shared_state_json, { steps: {} });
    await this.updateOwned(runId, { status: 'running' }, fencing, { type: 'agent.run.started', payload: { runId } });
    let hasDenial = Object.values(state.steps ?? {}).some(step => step.status === 'denied');
    let hasUnknown = Object.values(state.steps ?? {}).some(step => step.status === 'unknown');
    let hasFailure = Object.values(state.steps ?? {}).some(step => step.status === 'failed');
    for (const step of plan) {
      const current = await this.store.run(runId);
      if (['cancelling', 'cancelled'].includes(current?.status)) {
        await this.updateOwned(runId, { status: 'cancelled', currentStep: null, completedAt: new Date().toISOString(), workerId: null, leaseExpiresAt: null }, fencing, { type: 'agent.run.completed', payload: { runId, status: 'cancelled' } });
        return;
      }
      assert(current?.status === 'running', 409, 'RUN_FENCED', '任务已不由当前 Worker 执行');
      if (state.steps[step.id]?.status === 'succeeded') continue;
      state.steps[step.id] = { status: 'running', name: step.name, agentId: step.agentId, dependsOn: step.dependsOn };
      await this.updateOwned(runId, { currentStep: step.id, sharedState: state }, fencing, { type: 'agent.run.step.started', payload: { runId, stepId: step.id, agentId: step.agentId } });
      try {
        const rawUser = await this.store.user(initial.initiated_by);
        assert(rawUser && Boolean(rawUser.active), 401, 'AUTH_REVOKED', '任务发起人已失效');
        const user = publicUser(rawUser); const agent = await this.registry.get(step.agentId);
        assert(agent.status === 'active', 409, 'AGENT_DISABLED', `Agent 已停用：${step.agentId}`);
        state.steps[step.id].execution = this.models.describe(agent);
        if (step.action === 'summary') {
          const outputs = Object.entries(state.steps).filter(([, value]) => value.output).map(([key, value]) => ({ step: key, ...value.output }));
          const allowed = Object.values(state.steps).filter(value => value.status === 'succeeded').length;
          const denied = Object.values(state.steps).filter(value => value.status === 'denied').length;
          const modelSummary = await this.models.summarize(agent, state);
          state.steps[step.id].output = { summary: modelSummary.text, allowedSteps: allowed, deniedSteps: denied, inputs: outputs, planner: modelSummary.execution.provider, model: modelSummary.execution.model, modelExecution: modelSummary.execution };
        } else {
          let interfaceCode = step.interfaceCode; let toolInput = interpolate(step.input, state);
          if (step.action === 'model-tool') {
            const candidates = await this.models.candidates(user, agent, this.gateway.permissions);
            const decision = await this.models.plan(agent, step.task, candidates);
            interfaceCode = decision.interfaceCode; toolInput = decision.input;
            state.steps[step.id].modelDecision = decision.execution;
            state.steps[step.id].interfaceCode = interfaceCode;
          }
          const output = await this.gateway.execute({ user, agent, interfaceCode, input: toolInput, requestId: `${runId}:${step.id}`, runId, stepId: step.id, idempotencyKey: `${runId}:${step.id}` });
          state.steps[step.id].output = output;
        }
        state.steps[step.id].status = 'succeeded';
      } catch (error) {
        if (step.allowErrorCodes?.includes(error.code)) {
          state.steps[step.id].status = 'succeeded';
          state.steps[step.id].output = { verified: true, expectedError: error.code, message: '独立回读确认记录已删除' };
        } else {
          const status = error.code === 'OPERATION_UNKNOWN' ? 'unknown' : error.status === 403 || error.status === 401 ? 'denied' : 'failed';
          state.steps[step.id].status = status;
          state.steps[step.id].output = { error: { code: error.code ?? 'INTERNAL_ERROR', message: error.message, details: error.details } };
          hasDenial ||= status === 'denied'; hasUnknown ||= status === 'unknown'; hasFailure ||= status === 'failed';
        }
      }
      state.steps[step.id].finishedAt = new Date().toISOString();
      await this.updateOwned(runId, { sharedState: state }, fencing, { type: 'agent.run.step.finished', payload: { runId, stepId: step.id, status: state.steps[step.id].status } });
    }
    const status = hasFailure ? 'failed' : hasUnknown ? 'unknown' : hasDenial ? 'completed_with_denials' : 'completed';
    const completedAt = new Date().toISOString(); state.summary = { status, completedAt };
    await this.updateOwned(runId, { status, sharedState: state, currentStep: null, completedAt }, fencing);
    const finalRun = publicRun(await this.store.run(runId));
    const evidenceKey = `runs/${runId}/result.json`;
    await this.middleware.objectStore.put(evidenceKey, JSON.stringify(finalRun, null, 2));
    await this.updateOwned(runId, { evidenceKey, workerId: null, leaseExpiresAt: null }, fencing, { type: 'agent.run.completed', payload: { runId, status, evidenceKey } });
  }
  async get(user, runId) {
    const row = await this.store.run(runId); assert(row, 404, 'RUN_NOT_FOUND', '任务不存在');
    assert(row.tenant_id === (user.tenantId ?? user.tenant_id ?? 'default'), 403, 'TENANT_SCOPE_DENIED', '不能查看其他租户的任务');
    assert(user.role === 'admin' || row.initiated_by === user.id, 403, 'RUN_ACCESS_DENIED', '不能查看其他人员的 Agent 任务');
    return publicRun(row);
  }
  async list(user) {
    const tenantId = user.tenantId ?? user.tenant_id ?? 'default';
    return (await this.store.runs()).filter(row => row.tenant_id === tenantId && (user.role === 'admin' || row.initiated_by === user.id)).map(publicRun);
  }
  async cancel(user, runId) {
    const run = await this.get(user, runId);
    assert(!['completed', 'completed_with_denials', 'failed', 'cancelled', 'unknown'].includes(run.status), 409, 'RUN_ALREADY_FINISHED', '任务已结束或正在等待对账，不能取消');
    if (run.status === 'queued') await this.store.updateRunWithOutbox(runId, { status: 'cancelled', completedAt: new Date().toISOString(), workerId: null, leaseExpiresAt: null }, null, { type: 'agent.run.completed', payload: { runId, status: 'cancelled' } }, run.tenantId);
    else await this.store.updateRunWithOutbox(runId, { status: 'cancelling' }, null, { type: 'agent.run.cancelling', payload: { runId } }, run.tenantId);
    this.scheduleOutbox();
    return this.get(user, runId);
  }
}
