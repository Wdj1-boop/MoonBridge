import { ApiError, assert, id, json, now, publicRecord, safeJson, sha256, text } from '../../common/utils.mjs';
import { HttpLegacyConnector } from '../../infrastructure/connectors/http-legacy-connector.mjs';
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
    const { user, agent = null, interfaceCode, input = {}, requestId = id('req'), runId = null, stepId = null, idempotencyKey = null } = options;
    const actorId = agent ? `${user.id}:${agent.id}` : user.id;
    let base; let operationId = null; let action = input.action;
    try {
      base = await this.permissions.baseCheck(user, interfaceCode, agent);
      if (!base.allowed) throw new ApiError(403, base.reason, this.denialMessage(base), { interfaceCode, detail: base.detail });
      const iface = base.interface;
      validateJsonSchema(input, json(iface.request_schema_json, {}));
      action = iface.action;
      const write = ['create', 'update', 'delete'].includes(action);
      const requestHash = sha256(safeJson(input));
      if (write && idempotencyKey) {
        const existing = await this.store.idempotency(actorId, interfaceCode, idempotencyKey);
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
          await this.store.audit({ requestId, actorId: user.id, agentId: agent?.id, runId, stepId, interfaceCode, action, resourceId: response.record?.id, decision: 'ALLOW', reason: 'IDEMPOTENT_REPLAY', details: { operationId: response.operationId } });
          return { ...response, idempotentReplay: true, requestId };
        }
      }
      if (write) operationId = await this.store.createOperation(interfaceCode, input);
      let result;
      if (json(iface.connector_json, {}).type === 'http') {
        try {
          const data = await this.http.invoke(iface, input, { requestId, scope: base.scope, user, agent, headers: options.headers ?? {} });
          const secured = await this.secureExternal(data, { iface, input, user, agent, base });
          result = { data: this.projectExternal(secured, json(iface.fields_json, [])), operationId };
        } catch (error) {
          if (error.name === 'TimeoutError' || error.name === 'AbortError') throw new ApiError(202, 'OPERATION_UNKNOWN', '老系统提交结果未知，请对账；禁止自动重试', { operationId });
          throw new ApiError(502, 'LEGACY_UNAVAILABLE', `老系统接口暂不可用：${error.message}`);
        }
      } else result = await this.internal({ iface, input, user, agent, base, operationId });
      const responseTarget = result.record ?? (Array.isArray(result.items) ? result.items : Array.isArray(result.data) ? result.data : result.data?.items ?? result.data);
      validateResponseSchema(responseTarget, json(iface.response_schema_json, {}));
      if (operationId) await this.store.updateOperation(operationId, 'SUCCEEDED', result);
      if (write && idempotencyKey) await this.store.saveIdempotency(actorId, interfaceCode, idempotencyKey, requestHash, result);
      await this.store.audit({ requestId, actorId: user.id, agentId: agent?.id, runId, stepId, interfaceCode, action, resourceId: result.record?.id ?? input.id, decision: 'ALLOW', reason: agent ? 'USER_AND_AGENT_ALLOWED' : 'USER_ALLOWED', details: { operationId, scope: base.scope, count: result.items?.length } });
      return { ...result, requestId, operationId };
    } catch (error) {
      if (operationId) await this.store.updateOperation(operationId, error.code === 'OPERATION_UNKNOWN' ? 'UNKNOWN' : 'FAILED', null, error.code ?? error.message);
      await this.store.audit({ requestId, actorId: user.id, agentId: agent?.id, runId, stepId, interfaceCode, action, resourceId: input.id, decision: error.code === 'OPERATION_UNKNOWN' ? 'UNKNOWN' : 'DENY', reason: error.code ?? 'INTERNAL_ERROR', details: { operationId, message: error.message, detail: error.details } });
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
  denialMessage(decision) {
    if (decision.reason === 'AGENT_PERMISSION_DENIED') return `Agent 未被授予 ${decision.interfaceCode}，调用已在 Gateway 拦截`;
    if (decision.reason === 'USER_PERMISSION_DENIED') return `当前人员未被授予 ${decision.interfaceCode}`;
    return '权限策略拒绝此次调用';
  }

  async internal({ iface, input, user, agent, base, operationId }) {
    const fields = json(iface.fields_json, []);
    const type = iface.resource_type;
    if (iface.action === 'permission') return { items: await this.permissions.effective(user, agent), operationId };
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
        tenant_id: 'default', resource_type: type, title: text(input.title, 200), content: text(input.content, 5000),
        department_id: input.departmentId ?? user.departmentId, status: text(input.status, 50) || 'active',
        owner: text(input.owner, 100) || user.displayName, version: 1, created_by: user.id,
        created_at: timestamp, updated_at: timestamp, deleted_at: null,
      };
      const row = await this.permissions.checkRecord(user, iface.code, values, agent, base);
      if (!row.allowed) throw new ApiError(403, row.reason, '不能在当前数据范围内新增该记录');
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
      patch.version = Number(current.version) + 1; patch.updated_at = now();
      await this.store.update('records', current.id, patch);
      const record = await this.store.record(current.id); await this.vector.indexRecord(record);
      return { record: project(publicRecord(record), fields), operationId };
    }
    if (iface.action === 'delete') {
      const current = await this.store.record(input.id);
      assert(current && !current.deleted_at, 404, 'RECORD_NOT_FOUND', `记录不存在：${input.id}`);
      const row = await this.permissions.checkRecord(user, iface.code, current, agent, base);
      if (!row.allowed) throw new ApiError(403, row.reason, '不能删除当前数据范围外的记录，或 Agent 没有删除权限');
      await this.store.update('records', current.id, { status: 'deleted', deleted_at: now(), updated_at: now(), version: Number(current.version) + 1 });
      return { record: { id: current.id, status: 'deleted', version: Number(current.version) + 1 }, operationId };
    }
    throw new ApiError(400, 'ACTION_UNSUPPORTED', `不支持的接口动作：${iface.action}`);
  }
}
