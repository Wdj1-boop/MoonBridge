import { ApiError, assert, id, now, safeJson } from '../../common/utils.mjs';
import { normalizeResponse, resolveTemplates, sanitizeEvidence, selectEntity } from './integration-normalizer.mjs';

const hasTemplate = value => typeof value === 'string' ? value.includes('{{') : Array.isArray(value) ? value.some(hasTemplate) : value && typeof value === 'object' ? Object.values(value).some(hasTemplate) : false;

export class IntegrationExecutor {
  constructor(store, gateway, auth, config = {}) { this.store = store; this.gateway = gateway; this.auth = auth; this.config = config; }
  inputFor(step, context) {
    const mapping = step.requestMapping ?? {};
    const resolved = resolveTemplates({ body: mapping.body ?? {}, query: mapping.query ?? {}, path: mapping.path ?? {} }, context);
    assert(!hasTemplate(resolved), 400, 'INTEGRATION_PARAMETER_UNRESOLVED', `${step.name}缺少必要的上游参数`, { stepId: step.id });
    if (step.definition.method === 'GET') return { ...(Object.keys(resolved.query).length ? { query: resolved.query } : {}), ...(Object.keys(resolved.path).length ? { path: resolved.path } : {}) };
    if (Object.keys(resolved.query).length || Object.keys(resolved.path).length) return { body: resolved.body, ...(Object.keys(resolved.query).length ? { query: resolved.query } : {}), ...(Object.keys(resolved.path).length ? { path: resolved.path } : {}) };
    return resolved.body;
  }
  async execute(run, plan, user, agent, onEvent = async () => {}) {
    const outputs = {}; const failures = []; const skipped = [];
    for (const level of plan.parallelGroups) {
      await Promise.all(level.map(async stepId => {
        const planStep = plan.steps.find(item => item.id === stepId); const databaseId = `${run.id}:${stepId}`;
        const blocked = planStep.dependsOn.find(dependency => failures.some(item => item.stepId === dependency) || skipped.includes(dependency));
        if (blocked) {
          skipped.push(stepId); await this.store.update('integration_steps', databaseId, { status: 'skipped', error: `依赖步骤 ${blocked} 未成功`, completed_at: now() });
          await onEvent('integration.step.skipped', { stepId, dependency: blocked }); return;
        }
        const startedAt = now();
        try {
          await this.store.update('integration_steps', databaseId, { status: 'running', attempts: 1, started_at: startedAt });
          await onEvent('integration.step.started', { stepId, interfaceCode: planStep.interfaceCode });
          const stepContext = Object.fromEntries(Object.entries(outputs).map(([key, value]) => [key, { output: value }]));
          const input = this.inputFor(planStep, { goal: plan.goalSpec, steps: stepContext });
          const profile = await this.auth.optionalProfile(planStep.serviceId);
          const headers = profile ? await this.auth.headers(user, planStep.serviceId) : {};
          const output = await this.gateway.execute({ user, agent, interfaceCode: planStep.interfaceCode, input, requestId: `${run.id}:${stepId}`, runId: run.id, stepId, headers });
          let normalized = normalizeResponse(output, planStep.responseMapping);
          if (planStep.entity === 'customer') normalized = selectEntity(normalized, planStep.matchStrategy, plan.goalSpec);
          outputs[stepId] = normalized;
          await this.store.update('integration_steps', databaseId, { input_json: safeJson(sanitizeEvidence(input)), status: 'succeeded', output_json: safeJson(normalized), error: null,
            request_evidence_json: safeJson({ interfaceCode: planStep.interfaceCode, method: planStep.definition.method, path: planStep.definition.path, input: sanitizeEvidence(input), authentication: profile ? { profileId: profile.id, type: profile.type, tokenAttached: true } : { required: false } }),
            response_evidence_json: safeJson(sanitizeEvidence(output)), completed_at: now() });
          await onEvent('integration.step.completed', { stepId, interfaceCode: planStep.interfaceCode, count: normalized.total, selected: normalized.selected ? { id: normalized.selected.customerId ?? normalized.selected.id, name: normalized.selected.name } : null });
        } catch (error) {
          const failure = { stepId, interfaceCode: planStep.interfaceCode, code: error.code ?? 'INTEGRATION_STEP_FAILED', message: error.message, status: error.status ?? 500 };
          failures.push(failure);
          await this.store.update('integration_steps', databaseId, { status: 'failed', error: safeJson(failure), response_evidence_json: safeJson(sanitizeEvidence(error.details ?? {})), completed_at: now() });
          await onEvent('integration.step.failed', failure);
        }
      }));
    }
    return { outputs, failures, skipped };
  }
}

export function decimalToCents(value) {
  const text = String(value ?? '0').trim().replaceAll(',', '');
  const match = text.match(/^(-?)(\d+)(?:\.(\d{1,2}))?$/);
  if (!match) throw new ApiError(502, 'MONEY_FORMAT_INVALID', `接口返回了无法识别的金额：${text.slice(0, 40)}`);
  return BigInt(match[1] + match[2]) * 100n + BigInt((match[3] ?? '').padEnd(2, '0') || 0) * (match[1] ? -1n : 1n);
}
export function centsToDecimal(value) { const negative = value < 0n; const absolute = negative ? -value : value; return `${negative ? '-' : ''}${absolute / 100n}.${String(absolute % 100n).padStart(2, '0')}`; }
