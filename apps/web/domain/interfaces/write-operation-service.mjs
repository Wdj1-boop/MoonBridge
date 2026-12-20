import { ApiError, assert, id, json, now, safeJson, sha256, text } from '../../common/utils.mjs';

const riskNumber = risk => Number(String(risk ?? 'R0').match(/\d+/)?.[0] ?? 0);
const requiredApprovals = risk => riskNumber(risk) >= 3 ? 2 : riskNumber(risk) >= 2 ? 1 : 0;
const approved = approvals => approvals.filter(item => item.decision === 'approve');

function publicOperation(row, approvals = [], replay = false) {
  if (!row) return null;
  const required = requiredApprovals(row.risk_level);
  return {
    id: row.id, dryRunId: row.dry_run_id, tenantId: row.tenant_id, departmentId: row.department_id, interfaceCode: row.interface_code,
    state: row.state, risk: row.risk_level, input: json(row.request_json, {}), preview: json(row.preview_json, null),
    paramsHash: row.request_hash, baseVersion: row.base_version == null ? null : Number(row.base_version),
    contractVersion: row.contract_version, userId: row.user_id, agentId: row.agent_id,
    approvalRequired: required > 0, approvalsRequired: required, approvalCount: approved(approvals).length,
    approvals: approvals.map(item => ({ id: item.id, approverId: item.approver_id, decision: item.decision, comment: item.comment, createdAt: item.created_at })),
    result: json(row.response_json, null), reconciliation: json(row.reconciliation_json, null), error: row.error, expiresAt: row.expires_at,
    compensationOf: row.compensation_of ?? null, compensationId: row.compensation_id ?? null,
    idempotentReplay: replay, createdAt: row.created_at, updatedAt: row.updated_at,
  };
}

export class WriteOperationService {
  constructor(store, gateway, registry, access, config = {}) {
    this.store = store; this.gateway = gateway; this.registry = registry; this.access = access;
    this.approvalTtlSeconds = Number(config.approvalTtlSeconds ?? 600);
    this.commitUnknownAfterSeconds = Number(config.commitUnknownAfterSeconds ?? 300);
  }
  async load(operationId) {
    const operation = await this.store.operation(operationId);
    assert(operation, 404, 'OPERATION_NOT_FOUND', '写操作不存在');
    return operation;
  }
  assertTenant(user, operation) {
    assert(operation.tenant_id === (user.tenantId ?? user.tenant_id ?? 'default'), 403, 'TENANT_SCOPE_DENIED', '不能访问其他租户的写操作');
  }
  async canManage(user, operation) {
    if (this.access.isAdmin(user) || await this.access.systemAdmin(user)) return true;
    return Boolean(operation.department_id && await this.access.delegation(user.id, operation.department_id));
  }
  async assertManage(user, operation) {
    this.assertTenant(user, operation);
    assert(await this.canManage(user, operation), 403, 'OPERATION_APPROVAL_SCOPE_DENIED', '只能审批所辖部门的写操作');
  }
  async view(user, operationId, replay = false) {
    const operation = await this.load(operationId); this.assertTenant(user, operation);
    assert(operation.user_id === user.id || await this.canManage(user, operation), 403, 'OPERATION_ACCESS_DENIED', '不能查看其他人员的写操作');
    return publicOperation(operation, await this.store.operationApprovals(operationId), replay);
  }
  async list(user, filters = {}) {
    const status = filters.status && !['all', 'undefined'].includes(filters.status) ? String(filters.status).toUpperCase() : null;
    const rows = await this.store.operations(status); const output = [];
    for (const operation of rows) {
      if (operation.tenant_id !== (user.tenantId ?? user.tenant_id ?? 'default')) continue;
      if (operation.user_id === user.id || await this.canManage(user, operation)) output.push(publicOperation(operation, await this.store.operationApprovals(operation.id)));
    }
    return output;
  }
  assertBinding(operation, input) {
    assert(input.paramsHash === operation.request_hash && Number(input.baseVersion) === Number(operation.base_version), 409, 'APPROVAL_MISMATCH', '参数哈希或记录版本与预检结果不一致');
  }
  async assertActive(operation) {
    if (!operation.expires_at || Date.parse(operation.expires_at) > Date.now()) return;
    await this.store.transitionOperation(operation.id, ['APPROVAL_PENDING', 'APPROVED'], { state: 'EXPIRED', error: 'OPERATION_EXPIRED' });
    throw new ApiError(409, 'OPERATION_EXPIRED', '预检已过期，请重新执行 Dry Run');
  }
  async dryRun(user, input) {
    const iface = await this.store.interfaceByCode(input.interfaceCode);
    assert(iface, 404, 'INTERFACE_NOT_FOUND', '接口未注册');
    assert(['create', 'update', 'delete', 'restore'].includes(iface.action), 400, 'OPERATION_NOT_WRITE', '只有新增、修改、删除和恢复操作需要写预检');
    const writeInput = input.input ?? {};
    if (['update', 'delete', 'restore'].includes(iface.action)) assert(Number.isInteger(writeInput.expectedVersion), 400, 'EXPECTED_VERSION_REQUIRED', '修改和删除预检必须提供 expectedVersion');
    const agent = input.agentId ? await this.registry.get(input.agentId) : null;
    const result = await this.gateway.execute({ user, agent, interfaceCode: input.interfaceCode, input: writeInput, requestId: id('dry'), dryRun: true });
    assert(result.commitInput && result.preview, 400, 'DRY_RUN_UNSUPPORTED', '该接口不能生成可提交的预检结果');
    const operationId = id('op'); const dryRunId = id('dry'); const timestamp = now();
    const paramsHash = sha256(safeJson(result.commitInput)); const approvalsRequired = requiredApprovals(iface.risk);
    const preview = result.preview;
    await this.store.createWriteOperation({
      id: operationId, tenant_id: user.tenantId ?? user.tenant_id ?? 'default', interface_code: iface.code,
      request_json: safeJson(result.commitInput), state: approvalsRequired ? 'APPROVAL_PENDING' : 'APPROVED', response_json: null, error: null,
      dry_run_id: dryRunId, user_id: user.id, agent_id: agent?.id ?? null, request_hash: paramsHash,
      base_version: Number(result.baseVersion ?? 0), risk_level: iface.risk,
      department_id: preview.after?.departmentId ?? preview.before?.departmentId ?? user.departmentId,
      contract_version: iface.updated_at ?? '', auth_epoch: Number(user.authEpoch ?? user.auth_epoch ?? 1), agent_version: agent?.version ?? null,
      approval_id: null, expires_at: new Date(Date.now() + this.approvalTtlSeconds * 1000).toISOString(),
      preview_json: safeJson(preview), idempotency_key: `operation:${operationId}`, created_at: timestamp, updated_at: timestamp,
    });
    return this.view(user, operationId);
  }
  async approve(user, operationId, input) {
    const operation = await this.load(operationId); await this.assertManage(user, operation);
    assert(operation.state === 'APPROVAL_PENDING', 409, 'OPERATION_NOT_APPROVABLE', '当前状态不能审批');
    await this.assertActive(operation); this.assertBinding(operation, input);
    const decision = input.decision ?? 'approve';
    assert(['approve', 'reject'].includes(decision), 400, 'SCHEMA_INVALID', '审批决定仅支持 approve 或 reject');
    const required = requiredApprovals(operation.risk_level);
    assert(required > 0, 409, 'OPERATION_NOT_APPROVABLE', '该风险等级不需要人工审批');
    assert(!(decision === 'approve' && required >= 2 && operation.user_id === user.id), 403, 'SELF_APPROVAL_DENIED', 'R3 写操作禁止发起人自审');
    const existing = await this.store.operationApprovals(operationId);
    assert(!existing.some(item => item.approver_id === user.id), 409, 'APPROVAL_ALREADY_RECORDED', '当前审批人已处理过该操作');
    const approvalId = id('approval'); const timestamp = now();
    await this.store.transaction(async () => {
      await this.store.addOperationApproval({
        id: approvalId, tenant_id: operation.tenant_id, operation_id: operationId, approver_id: user.id,
        decision, params_hash: operation.request_hash, base_version: Number(operation.base_version),
        comment: text(input.comment, 1000), created_at: timestamp,
      });
      if (decision === 'reject') {
        assert(await this.store.transitionOperation(operationId, 'APPROVAL_PENDING', { state: 'REJECTED', approval_id: approvalId, error: 'OPERATION_REJECTED' }), 409, 'OPERATION_STATE_CONFLICT', '操作状态已变化，请刷新后重试');
      } else {
        const count = approved(existing).length + 1; const state = count >= required ? 'APPROVED' : 'APPROVAL_PENDING';
        assert(await this.store.transitionOperation(operationId, 'APPROVAL_PENDING', { state, approval_id: approvalId, error: null }), 409, 'OPERATION_STATE_CONFLICT', '操作状态已变化，请刷新后重试');
      }
    });
    await this.store.audit({
      requestId: id('req'), tenantId: operation.tenant_id, actorId: user.id, interfaceCode: operation.interface_code,
      action: 'approve', resourceId: operationId, decision: 'ALLOW', reason: decision === 'approve' ? 'OPERATION_APPROVED' : 'OPERATION_REJECTED',
      details: { operationId, approvalId, paramsHash: operation.request_hash, baseVersion: Number(operation.base_version) },
    });
    return this.view(user, operationId);
  }
  async reconcile(user, operationId) {
    const operation = await this.load(operationId); this.assertTenant(user, operation);
    assert(operation.user_id === user.id || await this.canManage(user, operation), 403, 'OPERATION_ACCESS_DENIED', '不能对账其他人员的写操作');
    assert(operation.state === 'UNKNOWN', 409, 'OPERATION_NOT_UNKNOWN', '只有 UNKNOWN 操作需要执行对账');
    assert(operation.dry_run_id && operation.user_id, 409, 'RECONCILIATION_UNSUPPORTED', '缺少预检身份，无法自动归因，请人工核对');
    const iface = await this.store.interfaceByCode(operation.interface_code);
    assert(iface && json(iface.connector_json, {}).type !== 'http', 409, 'RECONCILIATION_UNSUPPORTED', '该连接器需要登记专用只读对账适配器');
    const input = json(operation.request_json, {}); const record = input.id ? await this.store.record(input.id) : null;
    const baseVersion = Number(operation.base_version); let outcome = 'MANUAL_REQUIRED'; let result = null;
    if (iface.action === 'create') {
      if (!record) outcome = 'NOT_EXECUTED';
      else if (record.resource_type === iface.resource_type && record.last_operation_id === operationId) outcome = 'SUCCEEDED';
    } else if (record) {
      const expectedVersion = baseVersion + 1;
      if (record.last_operation_id === operationId && Number(record.version) === expectedVersion && (['update', 'restore'].includes(iface.action) ? !record.deleted_at : Boolean(record.deleted_at))) outcome = 'SUCCEEDED';
      else if (Number(record.version) === baseVersion && (['update', 'restore'].includes(iface.action) ? !record.deleted_at : !record.deleted_at)) outcome = 'NOT_EXECUTED';
    }
    if (outcome === 'SUCCEEDED') result = { record: json(operation.preview_json, {}).after ?? null, operationId, reconciled: true };
    const evidence = {
      outcome, observedAt: now(), interfaceCode: operation.interface_code, recordId: input.id ?? null,
      recordVersion: record ? Number(record.version) : null, lastOperationId: record?.last_operation_id ?? null,
    };
    const transitioned = await this.store.transitionOperation(operationId, 'UNKNOWN', {
      state: outcome, response_json: result ? safeJson(result) : null, error: outcome === 'MANUAL_REQUIRED' ? 'RECONCILIATION_MANUAL_REQUIRED' : null,
      reconciliation_json: safeJson(evidence),
    });
    assert(transitioned, 409, 'OPERATION_STATE_CONFLICT', '操作状态已变化，请刷新后重试');
    await this.store.audit({
      requestId: id('req'), tenantId: operation.tenant_id, actorId: user.id, interfaceCode: operation.interface_code,
      action: 'reconcile', resourceId: operationId, decision: 'ALLOW', reason: 'OPERATION_RECONCILED', details: evidence,
    });
    return this.view(user, operationId);
  }
  async compensate(user, operationId) {
    const original = await this.load(operationId); this.assertTenant(user, original);
    assert(original.user_id === user.id || await this.canManage(user, original), 403, 'OPERATION_ACCESS_DENIED', '不能补偿其他人员或其他部门的写操作');
    if (original.compensation_id && original.compensation_id !== 'PENDING') return this.view(user, original.compensation_id);
    assert(original.state === 'SUCCEEDED', 409, 'OPERATION_NOT_COMPENSABLE', '只有成功操作可以申请补偿');
    assert(!original.compensation_id, 409, 'COMPENSATION_IN_PROGRESS', '补偿操作正在创建');
    const iface = await this.store.interfaceByCode(original.interface_code);
    const contract = json(iface?.connector_json, {}).compensation;
    assert(contract?.interfaceCode && contract?.mode, 409, 'COMPENSATION_UNSUPPORTED', '该接口未登记补偿契约');
    const target = await this.store.interfaceByCode(contract.interfaceCode);
    assert(target && ['delete', 'update', 'restore'].includes(target.action), 409, 'COMPENSATION_CONTRACT_INVALID', '补偿目标接口或动作无效');
    const input = json(original.request_json, {}); const preview = json(original.preview_json, {});
    const recordId = original.result?.record?.id ?? preview.after?.id ?? input.id;
    assert(recordId, 409, 'COMPENSATION_CONFLICT', '无法确定补偿目标记录');
    const current = await this.store.record(recordId);
    assert(current && current.last_operation_id === original.id, 409, 'COMPENSATION_CONFLICT', '记录已被后续操作改变，不能执行过期补偿');
    let compensationInput;
    if (contract.mode === 'delete-created') {
      assert(iface.action === 'create' && target.action === 'delete' && !current.deleted_at, 409, 'COMPENSATION_CONTRACT_INVALID', '新增补偿契约与当前记录状态不匹配');
      compensationInput = { id: recordId, expectedVersion: Number(current.version) };
    } else if (contract.mode === 'restore-before') {
      assert(iface.action === 'update' && target.action === 'update' && !current.deleted_at, 409, 'COMPENSATION_CONTRACT_INVALID', '修改补偿契约与当前记录状态不匹配');
      const before = preview.before ?? {};
      compensationInput = { id: recordId, expectedVersion: Number(current.version) };
      for (const field of ['title', 'content', 'status', 'owner', 'departmentId']) if (before[field] !== undefined) compensationInput[field] = before[field];
    } else if (contract.mode === 'restore-deleted') {
      assert(iface.action === 'delete' && target.action === 'restore' && current.deleted_at, 409, 'COMPENSATION_CONTRACT_INVALID', '删除补偿契约与当前记录状态不匹配');
      compensationInput = { id: recordId, expectedVersion: Number(current.version) };
    } else assert(false, 409, 'COMPENSATION_CONTRACT_INVALID', '不支持的补偿模式');
    assert(await this.store.transitionOperation(operationId, 'SUCCEEDED', { compensation_id: 'PENDING' }), 409, 'COMPENSATION_IN_PROGRESS', '补偿操作正在创建');
    try {
      const prepared = await this.dryRun(user, { interfaceCode: target.code, input: compensationInput });
      await this.store.transaction(async () => {
        await this.store.update('operations', prepared.id, { compensation_of: operationId, updated_at: now() });
        await this.store.update('operations', operationId, { compensation_id: prepared.id, updated_at: now() });
      });
      await this.store.audit({ requestId: id('req'), tenantId: original.tenant_id, actorId: user.id, interfaceCode: original.interface_code, action: 'compensate', resourceId: operationId, decision: 'ALLOW', reason: 'COMPENSATION_PREPARED', details: { compensationId: prepared.id, mode: contract.mode } });
      return this.view(user, prepared.id);
    } catch (error) {
      await this.store.update('operations', operationId, { compensation_id: null, updated_at: now() }); throw error;
    }
  }
  async commit(user, operationId, input) {
    const operation = await this.load(operationId); this.assertTenant(user, operation);
    assert(operation.user_id === user.id, 403, 'OPERATION_COMMITTER_MISMATCH', '只有预检发起人可以提交该操作');
    this.assertBinding(operation, input);
    if (operation.state === 'SUCCEEDED') {
      const agent = operation.agent_id ? await this.registry.get(operation.agent_id) : null;
      const actorId = agent ? `${operation.user_id}:${agent.id}` : operation.user_id;
      const evidence = await this.store.idempotency(actorId, operation.interface_code, operation.idempotency_key, operation.tenant_id);
      assert(evidence && evidence.request_hash === operation.request_hash, 409, 'IDEMPOTENCY_EVIDENCE_MISSING', '幂等证据缺失或不匹配，禁止重放或重新执行');
      await this.gateway.execute({
        user, agent, interfaceCode: operation.interface_code, input: json(operation.request_json, {}), requestId: id('replay'),
        operationId, idempotencyKey: operation.idempotency_key,
      });
      return this.view(user, operationId, true);
    }
    if (operation.state === 'UNKNOWN') throw new ApiError(202, 'OPERATION_UNKNOWN', '操作结果未知，请先对账，禁止重复提交', { operationId });
    if (operation.state === 'COMMITTING') {
      const stale = Date.now() - Date.parse(operation.updated_at) >= this.commitUnknownAfterSeconds * 1000;
      if (stale) {
        await this.store.transitionOperation(operationId, 'COMMITTING', { state: 'UNKNOWN', error: 'COMMIT_INTERRUPTED' });
        throw new ApiError(202, 'OPERATION_UNKNOWN', '检测到超时中断的提交，已转为 UNKNOWN；请对账，禁止自动重放', { operationId });
      }
      throw new ApiError(202, 'OPERATION_IN_PROGRESS', '写操作正在提交，请查询状态，不要重复发起');
    }
    assert(operation.state === 'APPROVED', 409, operation.state === 'APPROVAL_PENDING' ? 'APPROVAL_REQUIRED' : 'OPERATION_NOT_COMMITTABLE', '写操作尚未获得有效审批或已不可提交');
    await this.assertActive(operation);
    const rawUser = await this.store.user(operation.user_id);
    assert(rawUser && Boolean(rawUser.active) && Number(rawUser.auth_epoch) === Number(operation.auth_epoch), 409, 'AUTH_EPOCH_CHANGED', '用户身份或授权版本已变化，请重新预检');
    const iface = await this.store.interfaceByCode(operation.interface_code);
    assert(iface && iface.enabled && (iface.updated_at ?? '') === (operation.contract_version ?? ''), 409, 'CONTRACT_CHANGED', '接口合同已变化，请重新预检');
    const agent = operation.agent_id ? await this.registry.get(operation.agent_id) : null;
    assert(!agent || Number(agent.version) === Number(operation.agent_version), 409, 'AGENT_VERSION_CHANGED', 'Agent 版本已变化，请重新预检');
    const approvals = approved(await this.store.operationApprovals(operationId));
    const required = requiredApprovals(operation.risk_level);
    assert(approvals.length >= required && approvals.every(item => item.params_hash === operation.request_hash && Number(item.base_version) === Number(operation.base_version)), 409, 'APPROVAL_MISMATCH', '审批证据不足或审批绑定不一致');
    assert(await this.store.transitionOperation(operationId, 'APPROVED', { state: 'COMMITTING', error: null }), 409, 'OPERATION_STATE_CONFLICT', '操作正在提交或已经结束');
    await this.gateway.execute({
      user, agent, interfaceCode: operation.interface_code, input: json(operation.request_json, {}), requestId: id('commit'),
      operationId, idempotencyKey: operation.idempotency_key,
    });
    return this.view(user, operationId);
  }
}
