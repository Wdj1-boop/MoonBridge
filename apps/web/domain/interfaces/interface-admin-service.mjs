import { assert, id, json, now, publicBaseData, publicInterface, safeJson, text } from '../../common/utils.mjs';
import { normalizeJsonSchema } from './json-schema.mjs';

export const BASE_DATA_CATEGORIES = {
    business_type: { name: '业务类型', allowCustom: true, description: '业务记录和资源分类，可配置是否启用业务页签' },
    risk_level: { name: '风险等级', allowCustom: true, description: '能力风险等级及展示语义' },
    interface_action: { name: '接口动作', allowCustom: false, description: '由内置执行器提供的动作语义' },
    http_method: { name: 'HTTP 方法', allowCustom: false, description: '接口允许的 HTTP 请求方法' },
    connector_type: { name: '连接器类型', allowCustom: false, description: '内部 Repository 或外部 HTTP 连接器' },
    record_status: { name: '业务状态', allowCustom: false, description: '业务记录生命周期状态' },
    agent_role: { name: 'Agent 角色', allowCustom: false, description: 'Agent 协作职责' },
    permission_scope: { name: '数据范围', allowCustom: false, description: '行级数据授权范围' },
    permission_effect: { name: '授权决策', allowCustom: false, description: '允许或显式拒绝' },
    subject_type: { name: '主体类型', allowCustom: false, description: '部门、人员或 Agent' },
    enabled_status: { name: '启用状态', allowCustom: false, description: '基础信息、接口和 Agent 的启停状态' },
    run_status: { name: '任务状态', allowCustom: false, description: 'Agent 任务运行状态' },
    health_status: { name: '健康状态', allowCustom: false, description: '中间件健康状态' },
    audit_decision: { name: '审计决策', allowCustom: false, description: '审计允许、拒绝或未知' },
    import_format: { name: '导入格式', allowCustom: false, description: '支持的接口文档导入格式' },
    duplicate_strategy: { name: '重复处理策略', allowCustom: false, description: '导入时遇到已有接口编码的处理方式' },
    model_provider_type: { name: '模型供应商类型', allowCustom: false, description: 'OpenAI 兼容协议及常见供应商预设' },
    actor_type: { name: '调用主体', allowCustom: false, description: '人员或 Agent 调用' },
  };


function publicService(service, modules, interfaces) {
    return { id: service.id, code: service.code, name: service.name, description: service.description, baseUrl: service.base_url, status: service.status, sortOrder: service.sort_order,
      modules: modules.filter(module => module.service_id === service.id).map(module => ({ id: module.id, serviceId: module.service_id, code: module.code, name: module.name, description: module.description, status: module.status, sortOrder: module.sort_order, interfaceCount: interfaces.filter(item => item.module_id === module.id).length })),
      interfaceCount: interfaces.filter(item => item.service_id === service.id).length };
  }

export class InterfaceAdminService {
  constructor(store, permissions, config, access) { this.store = store; this.permissions = permissions; this.config = config; this.access = access; this.baseDataCategories = BASE_DATA_CATEGORIES; }

  async serviceCatalog() {
    const [services, modules, interfaces] = await Promise.all([this.store.services(), this.store.modules(), this.store.interfaces()]);
    return services.map(service => publicService(service, modules, interfaces));
  }
  async upsertService(input) {
    const code = text(input.code, 60);
    assert(/^[a-z][a-z0-9_-]{1,59}$/.test(code), 400, 'SCHEMA_INVALID', '服务编码需以字母开头，仅含小写字母、数字、下划线和连字符');
    assert(text(input.name, 100), 400, 'SCHEMA_INVALID', '服务名称不能为空');
    const serviceId = input.id ?? `service-${code}`;
    const current = await this.store.serviceById(serviceId);
    assert(!current, 409, 'SERVICE_EXISTS', `服务编码已存在：${code}`);
    const timestamp = now();
    await this.store.upsert('services', { id: serviceId, tenant_id: 'default', code, name: text(input.name, 100), description: text(input.description, 500), base_url: text(input.baseUrl, 500), status: input.status === 'disabled' ? 'disabled' : 'active', sort_order: Number(input.sortOrder ?? 100), created_at: timestamp, updated_at: timestamp });
    return serviceId;
  }
  async upsertModule(input) {
    const parent = await this.store.serviceById(input.serviceId);
    assert(parent && parent.status === 'active', 400, 'SERVICE_INVALID', '所属服务不存在或已停用');
    const code = text(input.code, 60);
    assert(/^[a-z][a-z0-9_-]{1,59}$/.test(code), 400, 'SCHEMA_INVALID', '模块编码需以字母开头，仅含小写字母、数字、下划线和连字符');
    assert(text(input.name, 100), 400, 'SCHEMA_INVALID', '模块名称不能为空');
    const moduleId = input.id ?? `module-${parent.code}-${code}`;
    assert(!await this.store.moduleById(moduleId), 409, 'MODULE_EXISTS', `模块编码已存在：${code}`);
    const timestamp = now();
    await this.store.upsert('service_modules', { id: moduleId, tenant_id: 'default', service_id: parent.id, code, name: text(input.name, 100), description: text(input.description, 500), sort_order: Number(input.sortOrder ?? 100), status: input.status === 'disabled' ? 'disabled' : 'active', created_at: timestamp, updated_at: timestamp });
    return moduleId;
  }

  async upsertBaseData(input, actorId, existing = null) {
    const category = existing?.category ?? input.category;
    const definition = this.baseDataCategories[category];
    assert(definition, 400, 'BASE_CATEGORY_INVALID', '基础信息分类不受支持');
    const code = existing?.code ?? text(input.code, 60);
    assert(/^[a-zA-Z][a-zA-Z0-9_-]{1,59}$/.test(code), 400, 'SCHEMA_INVALID', '基础信息编码需以字母开头，仅含字母、数字、下划线和连字符');
    if (!existing) assert(definition.allowCustom, 400, 'BASE_CODE_SYSTEM_DEFINED', `${definition.name}由系统执行器定义，只能编辑现有标签，不能新增编码`);
    assert(text(input.name, 100), 400, 'SCHEMA_INVALID', '基础信息名称不能为空');
    if (!existing) assert(!await this.store.baseDataValue(category, code), 409, 'BASE_DATA_EXISTS', `编码已存在：${code}`);
    const itemId = existing?.id ?? `base_${category}_${code}`;
    const timestamp = now();
    await this.store.upsert('base_data', {
      id: itemId, tenant_id: 'default', category, code, name: text(input.name, 100),
      description: text(input.description, 500), sort_order: Number(input.sortOrder ?? existing?.sort_order ?? 100),
      active: input.active === undefined ? (existing?.active ?? 1) : (input.active ? 1 : 0),
      built_in: existing?.built_in ?? 0, metadata_json: safeJson({ ...(existing ? json(existing.metadata_json, {}) : {}), ...(input.metadata ?? {}) }),
      created_at: existing?.created_at ?? timestamp, updated_at: timestamp,
    });
    await this.store.audit({ requestId: id('req'), actorId, interfaceCode: 'base_data.manage', action: existing ? 'update' : 'create', resourceId: itemId, decision: 'ALLOW', reason: 'BASE_DATA_CHANGED', details: { category, code } });
    return publicBaseData(await this.store.baseDataById(itemId));
  }
  async upsertInterface(input, actorId) {
    assert(['create', 'read', 'update', 'delete', 'restore', 'search', 'permission'].includes(input.action), 400, 'SCHEMA_INVALID', '接口 action 不受支持');
    const resourceType = await this.store.baseDataValue('business_type', input.resourceType);
    assert(resourceType && resourceType.active, 400, 'BASE_DATA_INVALID', '业务类型未登记或已停用，请先在基础信息中配置');
    const riskLevel = await this.store.baseDataValue('risk_level', input.risk ?? 'R0');
    assert(riskLevel && riskLevel.active, 400, 'BASE_DATA_INVALID', '风险等级未登记或已停用，请先在基础信息中配置');
    assert(['GET', 'POST', 'PUT', 'PATCH', 'DELETE'].includes(input.method), 400, 'SCHEMA_INVALID', 'HTTP method 不受支持');
    const current = input.code ? await this.store.interfaceByCode(input.code) : null;
    const defaultService = input.resourceType === 'permission' ? 'service-governance' : ['customer', 'asset'].includes(input.resourceType) ? 'service-core' : 'service-legacy';
    const serviceId = input.serviceId ?? current?.service_id ?? defaultService;
    const defaultModule = input.serviceId ? (await this.store.modules(serviceId)).find(item => item.status === 'active')?.id : (['customer', 'asset', 'permission'].includes(input.resourceType) ? `module-${input.resourceType}` : 'module-general');
    const moduleId = input.moduleId ?? current?.module_id ?? defaultModule;
    const [service, module] = await Promise.all([this.store.serviceById(serviceId), this.store.moduleById(moduleId)]);
    assert(service && service.status === 'active', 400, 'SERVICE_INVALID', '所属服务不存在或已停用，请先在服务与模块中配置');
    assert(module && module.status === 'active' && module.service_id === serviceId, 400, 'MODULE_INVALID', '所属模块不存在、已停用或不属于该服务');
    let interfaceCode = current?.code ?? text(input.code, 101);
    if (!interfaceCode) {
      const slug = value => String(value).toLowerCase().replace(/[^a-z0-9_.-]+/g, '-').replace(/^[.-]+|[.-]+$/g, '').replace(/\.{2,}/g, '.');
      const internal = (input.connector?.type ?? 'internal') === 'internal'; const entity = input.entity || input.resourceType;
      const base = slug(internal ? `${input.resourceType}.${input.action}` : `${service.code}.${module.code}.${entity}.${input.action}`);
      let sequence = 1; interfaceCode = base; while (await this.store.interfaceByCode(interfaceCode)) { sequence += 1; interfaceCode = `${base}.${sequence}`; }
    }
    assert(/^[a-z][a-z0-9_.-]{2,100}$/.test(interfaceCode), 400, 'SCHEMA_INVALID', '无法生成合法的接口能力编码，请检查服务、模块和实体名称');
    const connector = input.connector ?? (current ? json(current.connector_json, {}) : { type: 'internal' });
    assert(['internal', 'http'].includes(connector.type), 400, 'CONNECTOR_INVALID', 'connector.type 仅支持 internal/http');
    if (connector.type === 'http') { const origin = new URL(connector.baseUrl).origin; assert(this.config.legacy.allowedOrigins.includes(origin), 403, 'CONNECTOR_ORIGIN_DENIED', 'connector.baseUrl 必须加入 legacy.allowedOrigins'); }
    await this.store.upsert('interfaces', {
      id: current?.id ?? `if_${interfaceCode}`, tenant_id: 'default', code: interfaceCode, name: text(input.name, 150),
      resource_type: text(input.resourceType, 80), action: input.action, method: input.method,
      path: text(input.path, 500), risk: input.risk ?? 'R0', enabled: input.enabled === false ? 0 : 1,
      fields_json: safeJson(input.fields ?? []), request_schema_json: safeJson(normalizeJsonSchema(input.requestSchema)), response_schema_json: safeJson(normalizeJsonSchema(input.responseSchema)), connector_json: safeJson(connector), updated_at: now(), service_id: serviceId, module_id: moduleId,
      entity: text(input.entity ?? current?.entity, 64) || null, operation: text(input.operation ?? current?.operation, 64) || null, request_mapping_json: safeJson(input.requestMapping ?? json(current?.request_mapping_json, {})), response_mapping_json: safeJson(input.responseMapping ?? json(current?.response_mapping_json, {})), match_strategy: text(input.matchStrategy ?? current?.match_strategy, 64) || 'first', integration_enabled: input.integrationEnabled === undefined ? Number(current?.integration_enabled ?? 0) : input.integrationEnabled ? 1 : 0,
    });
    this.permissions.invalidate();
    return publicInterface(await this.store.interfaceByCode(interfaceCode));
  }

  async scopedBaseData(user) {
    const all = (await this.store.baseData()).map(publicBaseData); const systemAdmin = await this.access.systemAdmin(user);
    if (systemAdmin) return { kind: 'system', items: all, categories: Object.entries(this.baseDataCategories).map(([code, item]) => ({ code, ...item })) };
    const roleView = await this.access.access(user); const manager = roleView.isDepartmentManager; const auditor = roleView.roles.some(role => role.code === 'auditor');
    const categoryCodes = manager
      ? ['business_type', 'risk_level', 'interface_action', 'http_method', 'record_status', 'agent_role', 'permission_scope', 'permission_effect', 'subject_type', 'enabled_status', 'run_status', 'audit_decision', 'actor_type']
      : auditor ? ['business_type', 'risk_level', 'interface_action', 'record_status', 'agent_role', 'enabled_status', 'run_status', 'audit_decision', 'actor_type']
      : ['business_type', 'record_status', 'enabled_status'];
    const allowedInterfaces = new Set((await this.permissions.effective(user)).filter(item => item.effect === 'allow').map(item => item.interfaceCode));
    const readableTypes = new Set((await this.store.interfaces()).filter(item => item.enabled && allowedInterfaces.has(item.code) && item.action === 'read').map(item => item.resource_type));
    const items = all.filter(item => categoryCodes.includes(item.category) && (item.category !== 'business_type' || readableTypes.has(item.code)));
    return { kind: manager ? 'department' : auditor ? 'audit' : 'restricted', items, categories: Object.entries(this.baseDataCategories).filter(([code]) => categoryCodes.includes(code)).map(([code, item]) => ({ code, ...item })) };
  }

}
