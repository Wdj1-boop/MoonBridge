import { ApiError, assert, id, json, now, publicAgent, safeJson, text } from '../../common/utils.mjs';
import { IntegrationPlanner, isIntegrationTask, parseGoal } from './integration-planner.mjs';
import { IntegrationExecutor } from './integration-executor.mjs';
import { IntegrationAggregator } from './integration-aggregator.mjs';
import { sanitizeEvidence } from './integration-normalizer.mjs';

export class IntegrationService {
  constructor(store, gateway, auth, access, router, models = null, config = {}) {
    this.store = store; this.gateway = gateway; this.auth = auth; this.access = access; this.router = router; this.config = config;
    this.planner = new IntegrationPlanner(store, gateway.permissions, models); this.executor = new IntegrationExecutor(store, gateway, auth); this.aggregator = new IntegrationAggregator();
  }
  async isIntegrationTask(goal) { return isIntegrationTask(goal, await this.planner.capabilities()); }
  async resolveAgent(user, goal, supplied = null) {
    if (supplied) return publicAgent(supplied);
    const routed = publicAgent((await this.router.route(user, goal)).agent); const capabilities = await this.planner.capabilities(); const goalSpec = parseGoal(goal, capabilities);
    const relevant = capabilities.filter(item => item.requestMapping?.semantic?.root || (item.requestMapping?.semantic?.metrics ?? []).some(metric => goalSpec.metrics.includes(metric.code)) || (!item.requestMapping?.semantic && ['customer', 'order', 'shipment', 'finance'].includes(item.entity))); const agents = (await this.store.agents()).filter(item => item.status === 'active' && (user.role === 'admin' || item.department_id === user.departmentId));
    const candidates = [routed, ...agents.map(publicAgent).filter(item => item.id !== routed.id)]; const scored = [];
    for (const agent of candidates) {
      let allowedCount = 0; for (const capability of relevant) if ((await this.gateway.permissions.baseCheck(user, capability.code, agent)).allowed) allowedCount++;
      scored.push({ agent, allowedCount, routed: agent.id === routed.id ? 1 : 0, taskScore: this.router.agentScore(agent, goal) });
    }
    scored.sort((a, b) => b.allowedCount - a.allowedCount || b.routed - a.routed || b.taskScore - a.taskScore || a.agent.id.localeCompare(b.agent.id));
    return scored[0]?.agent ?? routed;
  }
  async catalog(user) {
    await this.access.require(user, 'integration.read');
    const items = await this.planner.capabilities(); const result = [];
    for (const item of items) {
      const permission = await this.gateway.permissions.baseCheck(user, item.code);
      result.push({ ...item, allowed: permission.allowed, permissionReason: permission.reason, credential: await this.auth.status(user, item.service.id) });
    }
    return { services: await this.store.services(), items: result };
  }
  async preview(user, goal, options = {}) {
    await this.access.require(user, 'integration.run'); const agent = await this.resolveAgent(user, goal, options.agent);
    const plan = await this.planner.plan(user, agent, text(goal, 12000));
    assert(plan.steps.length <= Number(this.config.integration?.maxSteps ?? 12), 400, 'INTEGRATION_PLAN_TOO_LARGE', '执行计划超过 integration.maxSteps 限制'); return plan;
  }
  publicRun(row, includePlan = true) {
    if (!row) return null;
    return { id: row.id, aiRunId: row.ai_run_id ?? null, userId: row.user_id, agentId: row.agent_id, goal: row.goal, goalSpec: json(row.goal_spec_json, {}), ...(includePlan ? { plan: json(row.plan_json, {}) } : {}), status: row.status, result: json(row.result_json, null), error: row.error, createdAt: row.created_at, startedAt: row.started_at, completedAt: row.completed_at };
  }
  async ownedRun(user, runId) {
    const row = await this.store.get('SELECT * FROM integration_runs WHERE id=?', [runId]); assert(row, 404, 'INTEGRATION_RUN_NOT_FOUND', '集成任务不存在');
    assert(row.user_id === user.id || await this.access.systemAdmin(user), 403, 'INTEGRATION_RUN_ACCESS_DENIED', '无权查看该集成任务'); return row;
  }
  async run(user, goal, options = {}) {
    const agent = await this.resolveAgent(user, goal, options.agent); const plan = await this.preview(user, goal, { agent });
    const blocked = plan.steps.filter(step => !step.allowed);
    if (blocked.length) throw new ApiError(403, 'INTEGRATION_PERMISSION_DENIED', `当前人员或 Agent 缺少接口权限：${blocked.map(step => step.interfaceCode).join('、')}。请联系部门负责人或系统管理员授权。`, { steps: blocked.map(step => ({ interfaceCode: step.interfaceCode, reason: step.permissionReason })) });
    const runId = id('intrun'); const timestamp = now();
    await this.store.insert('integration_runs', { id: runId, tenant_id: 'default', user_id: user.id, agent_id: agent.id, ai_run_id: options.aiRunId ?? null, goal: text(goal, 12000), goal_spec_json: safeJson(plan.goalSpec), plan_json: safeJson(plan), status: 'running', result_json: null, error: null, created_at: timestamp, started_at: timestamp, completed_at: null });
    for (const step of plan.steps) await this.store.insert('integration_steps', { id: `${runId}:${step.id}`, tenant_id: 'default', run_id: runId, capability_id: step.capability, service_id: step.serviceId, interface_code: step.interfaceCode, name: step.name, depends_on_json: safeJson(step.dependsOn), input_json: '{}', status: 'pending', attempts: 0, output_json: null, error: null, request_evidence_json: null, response_evidence_json: null, started_at: null, completed_at: null });
    const executionResult = await this.executor.execute({ id: runId }, plan, user, agent, options.onEvent);
    const result = this.aggregator.aggregate(plan, executionResult); result.evidenceRunId = runId;
    const status = result.status; await this.store.update('integration_runs', runId, { status, result_json: safeJson(result), error: status === 'failed' ? result.failures.map(item => item.message).join('；') : null, completed_at: now() });
    await this.store.audit({ requestId: runId, actorId: user.id, agentId: agent.id, runId: options.aiRunId ?? runId, interfaceCode: 'integration.run', action: 'execute', decision: status === 'failed' ? 'DENY' : 'ALLOW', reason: `INTEGRATION_${status.toUpperCase()}`, details: { integrationRunId: runId, failures: result.failures.map(item => item.code) } });
    return this.publicRun(await this.ownedRun(user, runId));
  }
  async get(user, runId) { await this.access.require(user, 'integration.read'); return this.publicRun(await this.ownedRun(user, runId)); }
  async evidence(user, runId) {
    await this.access.require(user, 'integration.read'); const run = await this.ownedRun(user, runId);
    const steps = await this.store.all('SELECT * FROM integration_steps WHERE run_id=? ORDER BY started_at, id', [runId]);
    return { run: this.publicRun(run), steps: steps.map(step => ({ id: step.id, capability: step.capability_id, serviceId: step.service_id, interfaceCode: step.interface_code, name: step.name, dependsOn: json(step.depends_on_json, []), input: json(step.input_json, {}), status: step.status, attempts: step.attempts, output: json(step.output_json, null), error: json(step.error, step.error), request: json(step.request_evidence_json, null), response: sanitizeEvidence(json(step.response_evidence_json, null)), startedAt: step.started_at, completedAt: step.completed_at })) };
  }
}
