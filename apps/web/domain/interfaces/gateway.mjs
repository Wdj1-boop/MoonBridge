import { ApiError, assert, id, json, now, publicRecord, safeJson, sha256, text } from '../../common/utils.mjs';
import { HttpLegacyConnector } from '../../infrastructure/connectors/http-legacy-connector.mjs';
import { effectiveFieldRestrictions } from '../identity/security.mjs';
import { validateJsonSchema, validateResponseSchema } from './json-schema.mjs';
function project(value, fields) {
  if (value == null || !fields?.length) return value;
  if (Array.isArray(value)) return value.map(item => project(item, fields));
  if (typeof value !== 'object') return value;
  const output = {};
  for (const field of fields) if (Object.hasOwn(value, field)) output[field] = value[field];
  if (Object.hasOwn(value, 'score')) output.score = value.score;
  return output;
}

export class GatewayService {
  constructor(store, permissions, vector, config) {
    this.store = store; this.permissions = permissions; this.vector = vector; this.config = config;
    this.http = new HttpLegacyConnector(config.legacy);
  }

  async execute(options) {
    const { user, agent = null, interfaceCode, input = {}, requestId = id('req'), runId = null, stepId = null, idempotencyKey = null, dryRun = false } = options;
    const actorId = agent ? `${user.id}:${agent.id}` : user.id;
    let base; let operationId = options.operationId ?? null; let action = input.action;
    try {
      base = await this.permissions.baseCheck(user, interfaceCode, agent);
      if (!base.allowed) throw new ApiError(403, base.reason, this.denialMessage(base), { interfaceCode, detail: base.detail });
      const iface = base.interface;
      validateJsonSchema(input, json(iface.request_schema_json, {}));
      action = iface.action;
      const fields = action === 'permission' ? [] : this.outputFields(iface, base);
      const write = ['create', 'update', 'delete', 'restore'].includes(action);
      assert(!(write && !dryRun && !operationId && this.config.operations?.enforcePreparedWrites && ['R2', 'R3'].includes(iface.risk)), 409, 'APPROVAL_REQUIRED', '生产策略要求 R2/R3 写操作先完成 Dry Run 和审批，禁止直接提交');
      const requestHash = sha256(safeJson(input));
      if (write && !dryRun && idempotencyKey) {
        const existing = await this.store.idempotency(actorId, interfaceCode, idempotencyKey, user.tenantId ?? user.tenant_id ?? 'default');
        if (existing) {
          assert(existing.request_hash === requestHash, 409, 'IDEMPOTENCY_CONFLICT', '相同幂等键对应了不同请求参数');
          const response = json(existing.response_json, {});
          if (response.record?.id) {
            const current = await this.store.record(response.record.id);
            if (current && current.deleted_at == null) {
              const row = await this.permissions.checkRecord(user, interfaceCode, current, agent, base);
              if (!row.allowed) throw new ApiError(403, row.reason, '权限或数据范围已变化，不能重放历史结果');
            }
          }
          await this.store.audit({ requestId, tenantId: user.tenantId ?? user.tenant_id ?? 'default', actorId: user.id, agentId: agent?.id, runId, stepId, interfaceCode, action, resourceId: response.record?.id, decision: 'ALLOW', reason: 'IDEMPOTENT_REPLAY', details: { operationId: response.operationId } });
          return { ...response, idempotentReplay: true, requestId };
        }
      }
      if (write && !dryRun && !operationId) operationId = await this.store.createOperation(interfaceCode, input, user.tenantId ?? user.tenant_id ?? 'default');
      let result;
      if (json(iface.connector_json, {}).type === 'http') {
        try {
          if (write && dryRun) {
            const preview = await this.http.dryRun(iface, input, { requestId, scope: base.scope, user, agent, headers: options.headers ?? {} });
            assert(preview?.after && Number.isInteger(Number(preview.baseVersion ?? input.expectedVersion)), 400, 'DRY_RUN_RESPONSE_INVALID', 'Dry Run 必须返回 after 记录和 baseVersion');
            if (input.expectedVersion !== undefined) assert(Number(preview.baseVersion) === Number(input.expectedVersion), 409, 'DRY_RUN_VERSION_MISMATCH', 'Dry Run 返回版本与请求版本不一致');
            const before = preview.before ? await this.secureExternal(preview.before, { iface, input, user, agent, base }) : null;
            const after = await this.secureExternal(preview.after, { iface, input, user, agent, base });
            validateResponseSchema(after, json(iface.response_schema_json, {}));
            result = { preview: { action, before: this.projectExternal(before, fields), after: this.projectExternal(after, fields) }, commitInput: input, baseVersion: Number(preview.baseVersion ?? input.expectedVersion), operationId: null };
          } else {
            const data = await this.http.invoke(iface, input, { requestId, scope: base.scope, user, agent, headers: options.headers ?? {} });
            const secured = await this.secureExternal(data, { iface, input, user, agent, base });
            result = { data: this.projectExternal(secured, fields), operationId };
          }
        } catch (error) {
          if (String(error.code ?? '').startsWith('DRY_RUN_')) throw error;
          if (error.name === 'TimeoutError' || error.name === 'AbortError') throw new ApiError(202, 'OPERATION_UNKNOWN', '老系统提交结果未知，请对账；禁止自动重试', { operationId });
          throw new ApiError(502, 'LEGACY_UNAVAILABLE', `老系统接口暂不可用：${error.message}`);
        }
      } else result = await this.internal({ iface, input, user, agent, base, operationId, dryRun });
      const responseTarget = result.record ?? (Array.isArray(result.items) ? result.items : Array.isArray(result.data) ? result.data : result.data?.items ?? result.data);
      validateResponseSchema(responseTarget, json(iface.response_schema_json, {}));
      if (operationId) await this.store.updateOperation(operationId, 'SUCCEEDED', result);
      if (write && !dryRun && idempotencyKey) await this.store.saveIdempotency(actorId, interfaceCode, idempotencyKey, requestHash, result, user.tenantId ?? user.tenant_id ?? 'default');
      await this.store.audit({ requestId, tenantId: user.tenantId ?? user.tenant_id ?? 'default', actorId: user.id, agentId: agent?.id, runId, stepId, interfaceCode, action, resourceId: result.record?.id ?? input.id, decision: 'ALLOW', reason: dryRun ? 'DRY_RUN_SUCCEEDED' : agent ? 'USER_AND_AGENT_ALLOWED' : 'USER_ALLOWED', details: { operationId, scope: base.scope, count: result.items?.length } });
      return { ...result, requestId, operationId, dryRun };
    } catch (error) {
      if (operationId) await this.store.updateOperation(operationId, error.code === 'OPERATION_UNKNOWN' ? 'UNKNOWN' : 'FAILED', null, error.code ?? error.message);
      await this.store.audit({ requestId, tenantId: user.tenantId ?? user.tenant_id ?? 'default', actorId: user.id, agentId: agent?.id, runId, stepId, interfaceCode, action, resourceId: input.id, decision: error.code === 'OPERATION_UNKNOWN' ? 'UNKNOWN' : 'DENY', reason: error.code ?? 'INTERNAL_ERROR', details: { operationId, message: error.message, detail: error.details } });
      throw error;
    }
  }

  async secureExternal(data, { iface, input, user, agent, base }) {
    const connector = json(iface.connector_json, {});
    if (iface.action === 'permission' || connector.responseMode === 'passthrough') return data;
    const isList = Array.isArray(data) || Array.isArray(data?.items);
    const rows = Array.isArray(data) ? data : Array.isArray(data?.items) ? data.items : data?.record ? [data.record] : data && typeof data === 'object' && (data.id || data.departmentId || data.department_id) ? [data] : [];
    if (!rows.length) {
      if (isList) return Array.isArray(data) ? [] : { ...data, items: [], total: 0 };
      throw new ApiError(502, 'UPSTREAM_ROW_METADATA_REQUIRED', '老系统响应缺少可校验的行级记录；请返回记录元数据或显式配置 responseMode=passthrough');
    }
    const allowed = [];
    for (const row of rows) {
      if (!row || typeof row !== 'object' || (!row.departmentId && !row.department_id && !row.createdBy && !row.created_by)) {
        if (base.scope === 'tenant') { allowed.push(row); continue; }
        throw new ApiError(502, 'UPSTREAM_ROW_METADATA_REQUIRED', '老系统记录缺少 departmentId/createdBy，Gateway 无法验证行级权限');
      }
      const decision = await this.permissions.checkRecord(user, iface.code, row, agent, base);
      if (decision.allowed) allowed.push(row);
      else if (!isList || input.id) throw new ApiError(403, decision.reason, '老系统返回了超出当前数据范围的记录，Gateway 已拦截');
    }
    if (Array.isArray(data)) return allowed;
    if (Array.isArray(data?.items)) return { ...data, items: allowed, total: allowed.length, upstreamTotal: data.total };
    if (data?.record) return { ...data, record: allowed[0] };
    return allowed[0];
  }

  projectExternal(data, fields) {
    if (Array.isArray(data)) return project(data, fields);
    if (Array.isArray(data?.items)) return { ...data, items: project(data.items, fields) };
    if (data?.record) return { ...data, record: project(data.record, fields) };
    return project(data, fields);
  }
  outputFields(iface, base) {
    const decision = effectiveFieldRestrictions(base.fields ?? [], json(iface.fields_json, []));
    if (!decision.allowed) throw new ApiError(403, 'FIELD_PERMISSION_DENIED', '当前权限与接口字段范围没有交集');
    return decision.fields;
  }
  denialMessage(decision) {
    if (decision.reason === 'AGENT_PERMISSION_DENIED') return `Agent 未被授予 ${decision.interfaceCode}，调用已在 Gateway 拦截`;
    if (decision.reason === 'USER_PERMISSION_DENIED') return `当前人员未被授予 ${decision.interfaceCode}`;
    return '权限策略拒绝此次调用';
  }

  async internal({ iface, input, user, agent, base, operationId, dryRun = false }) {
    if (iface.action === 'permission') return { items: await this.permissions.effective(user, agent), operationId };
    const fields = this.outputFields(iface, base);
    const type = iface.resource_type;
    if (iface.action === 'read') {
      if (input.id) {
        const record = await this.store.record(input.id);
        assert(record && !record.deleted_at && record.resource_type === type, 404, 'RECORD_NOT_FOUND', `记录不存在：${input.id}`);
        const row = await this.permissions.checkRecord(user, iface.code, record, agent, base);
        if (!row.allowed) throw new ApiError(403, row.reason, '当前人员或 Agent 的数据范围不允许访问该记录');
        return { record: project(publicRecord(record), fields), operationId };
      }
      let records = await this.permissions.filterRecords(user, iface.code, await this.store.records(type), agent, base);
      const keyword = text(input.query ?? input.keyword, 200).toLowerCase();
      if (keyword) records = records.filter(record => `${record.title} ${record.content} ${record.owner}`.toLowerCase().includes(keyword));
      if (input.departmentId && input.departmentId !== 'all') records = records.filter(record => (record.department_id ?? record.departmentId) === input.departmentId);
      if (input.status && input.status !== 'all') records = records.filter(record => record.status === input.status);
      if (input.page !== undefined) {
        const pageSize = Math.min(100, Math.max(1, Number(input.pageSize) || 12)); const pageCount = Math.max(1, Math.ceil(records.length / pageSize)); const page = Math.min(Math.max(1, Number(input.page) || 1), pageCount);
        const items = records.slice((page - 1) * pageSize, page * pageSize).map(record => project(publicRecord(record), fields)); return { items, total: records.length, page, pageSize, pageCount, scope: base.scope, operationId };
      }
      const items = records.slice(0, Math.min(Number(input.limit) || 100, 200)).map(record => project(publicRecord(record), fields));
      return { items, total: records.length, scope: base.scope, operationId };
    }
    if (iface.action === 'search') {
      const records = await this.permissions.filterRecords(user, iface.code, await this.store.records(type), agent, base);
      let candidates = records;
      if (input.departmentId && input.departmentId !== 'all') candidates = candidates.filter(record => (record.department_id ?? record.departmentId) === input.departmentId);
      if (input.status && input.status !== 'all') candidates = candidates.filter(record => record.status === input.status);
      const hits = await this.vector.search(candidates, text(input.query, 500), input.page !== undefined ? Math.max(1, candidates.length) : Number(input.limit) || 10);
      const projected = hits.map(record => project(publicRecord({ ...record, score: record.score }), fields));
      if (input.page !== undefined) { const pageSize = Math.min(100, Math.max(1, Number(input.pageSize) || 12)); const pageCount = Math.max(1, Math.ceil(projected.length / pageSize)); const page = Math.min(Math.max(1, Number(input.page) || 1), pageCount); return { items: projected.slice((page - 1) * pageSize, page * pageSize), total: projected.length, page, pageSize, pageCount, model: this.vector.middleware.vectorModel.model, operationId }; }
      return { items: projected, total: projected.length, model: this.vector.middleware.vectorModel.model, operationId };
    }
    if (iface.action === 'create') {
      assert(text(input.title, 200), 400, 'SCHEMA_INVALID', 'title 为必填项');
      const timestamp = now();
      const values = {
        id: input.id ? text(input.id, 100) : id(type === 'customer' ? 'CUS' : type.slice(0, 3).toUpperCase()),
        tenant_id: user.tenantId ?? user.tenant_id ?? 'default', resource_type: type, title: text(input.title, 200), content: text(input.content, 5000),
        department_id: input.departmentId ?? user.departmentId, status: text(input.status, 50) || 'active',
        owner: text(input.owner, 100) || user.displayName, version: 1, created_by: user.id,
        created_at: timestamp, updated_at: timestamp, deleted_at: null, last_operation_id: operationId,
      };
      const row = await this.permissions.checkRecord(user, iface.code, values, agent, base);
      if (!row.allowed) throw new ApiError(403, row.reason, '不能在当前数据范围内新增该记录');
      if (dryRun) return {
        preview: { action: 'create', before: null, after: project(publicRecord(values), fields) },
        commitInput: input.id ? input : { ...input, id: values.id }, baseVersion: 0, operationId: null,
      };
      await this.store.insert('records', values);
      const record = await this.store.record(values.id);
      await this.vector.indexRecord(record);
      return { record: project(publicRecord(record), fields), operationId };
    }
    if (iface.action === 'update') {
      const current = await this.store.record(input.id);
      assert(current && !current.deleted_at, 404, 'RECORD_NOT_FOUND', `记录不存在：${input.id}`);
      let row = await this.permissions.checkRecord(user, iface.code, current, agent, base);
      if (!row.allowed) throw new ApiError(403, row.reason, '不能修改当前数据范围外的记录');
      assert(input.expectedVersion == null || Number(input.expectedVersion) === Number(current.version), 409, 'PRECONDITION_FAILED', '记录版本已变化，请刷新后重试', { currentVersion: current.version });
      const patch = {};
      for (const [source, target] of Object.entries({ title: 'title', content: 'content', status: 'status', owner: 'owner', departmentId: 'department_id' })) if (input[source] !== undefined) patch[target] = text(input[source], target === 'content' ? 5000 : 200);
      const candidate = { ...current, ...patch };
      row = await this.permissions.checkRecord(user, iface.code, candidate, agent, base);
      if (!row.allowed) throw new ApiError(403, row.reason, '修改后会超出当前数据范围');
      if (dryRun) {
        const timestamp = now(); const after = { ...candidate, version: Number(current.version) + 1, updated_at: timestamp };
        return {
          preview: { action: 'update', before: project(publicRecord(current), fields), after: project(publicRecord(after), fields) },
          commitInput: input, baseVersion: Number(current.version), operationId: null,
        };
      }
      patch.last_operation_id = operationId; patch.version = Number(current.version) + 1; patch.updated_at = now();
      await this.store.update('records', current.id, patch);
      const record = await this.store.record(current.id); await this.vector.indexRecord(record);
      return { record: project(publicRecord(record), fields), operationId };
    }
    if (iface.action === 'delete') {
      const current = await this.store.record(input.id);
      assert(current && !current.deleted_at, 404, 'RECORD_NOT_FOUND', `记录不存在：${input.id}`);
      const row = await this.permissions.checkRecord(user, iface.code, current, agent, base);
      if (!row.allowed) throw new ApiError(403, row.reason, '不能删除当前数据范围外的记录，或 Agent 没有删除权限');
      assert(input.expectedVersion == null || Number(input.expectedVersion) === Number(current.version), 409, 'PRECONDITION_FAILED', '记录版本已变化，请刷新后重试', { currentVersion: current.version });
      if (dryRun) {
        const timestamp = now(); const after = { ...current, status: 'deleted', deleted_at: timestamp, updated_at: timestamp, version: Number(current.version) + 1 };
        return {
          preview: { action: 'delete', before: project(publicRecord(current), fields), after: project(publicRecord(after), fields) },
          commitInput: input, baseVersion: Number(current.version), operationId: null,
        };
      }
      await this.store.update('records', current.id, { status: 'deleted', deleted_at: now(), updated_at: now(), version: Number(current.version) + 1, last_operation_id: operationId, deleted_previous_status: current.status });
      return { record: { id: current.id, status: 'deleted', version: Number(current.version) + 1 }, operationId };
    }
    if (iface.action === 'restore') {
      const current = await this.store.record(input.id);
      assert(current && current.deleted_at, 409, 'RECORD_NOT_DELETED', '只有已软删除的记录可以恢复');
      assert(input.expectedVersion == null || Number(input.expectedVersion) === Number(current.version), 409, 'PRECONDITION_FAILED', '记录版本已变化，请刷新后重试', { currentVersion: current.version });
      const restoredStatus = current.deleted_previous_status ?? 'active'; const timestamp = now();
      const candidate = { ...current, status: restoredStatus, deleted_at: null, version: Number(current.version) + 1, updated_at: timestamp };
      let row = await this.permissions.checkRecord(user, iface.code, current, agent, base);
      if (!row.allowed) throw new ApiError(403, row.reason, '不能恢复当前数据范围外的记录');
      row = await this.permissions.checkRecord(user, iface.code, candidate, agent, base);
      if (!row.allowed) throw new ApiError(403, row.reason, '恢复后会超出当前数据范围');
      if (dryRun) return {
        preview: { action: 'restore', before: project(publicRecord(current), fields), after: project(publicRecord(candidate), fields) },
        commitInput: input, baseVersion: Number(current.version), operationId: null,
      };
      await this.store.update('records', current.id, { status: restoredStatus, deleted_at: null, updated_at: timestamp, version: Number(current.version) + 1, last_operation_id: operationId });
      const record = await this.store.record(current.id); await this.vector.indexRecord(record);
      return { record: project(publicRecord(record), fields), operationId };
    }
    throw new ApiError(400, 'ACTION_UNSUPPORTED', `不支持的接口动作：${iface.action}`);
  }
}
