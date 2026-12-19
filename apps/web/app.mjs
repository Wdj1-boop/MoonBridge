import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { AgentRegistry, TaskOrchestrator } from './domain/agents.mjs';
import { loadConfig, projectRoot } from './config/loader.mjs';
import { GatewayService } from './domain/gateway.mjs';
import { AgentModelService } from './domain/model-service.mjs';
import { InterfaceImportService } from './domain/interface-import.mjs';
import { ModelProviderService } from './domain/model-providers.mjs';
import { KnowledgeService } from './domain/knowledge-service.mjs';
import { ContextService } from './domain/context-service.mjs';
import { ToolService } from './domain/tool-service.mjs';
import { ConversationService } from './domain/conversation-service.mjs';
import { AccessControlService } from './domain/access-control.mjs';
import { IamService } from './domain/iam-service.mjs';
import { AgentRoutingService } from './domain/agent-routing-service.mjs';
import { McpService } from './domain/mcp-service.mjs';
import { CapabilityService } from './domain/capability-service.mjs';
import { IntegrationAuthService } from './domain/integration-auth-service.mjs';
import { IntegrationService } from './domain/integration-service.mjs';
import { RuntimeConfigService, MIDDLEWARE_CONFIG_SCHEMAS } from './domain/runtime-config-service.mjs';
import { normalizeJsonSchema } from './domain/json-schema.mjs';
import { VectorService } from './infrastructure/vector-service.mjs';
import { MiddlewareManager } from './infrastructure/middleware.mjs';
import { AuthService, PermissionService, requireAdmin } from './domain/security.mjs';
import { createStore } from './infrastructure/store.mjs';
import { ApiError, assert, errorPayload, id, json, now, publicAgent, publicBaseData, publicInterface, publicPermission, publicUser, redact, safeJson, text, paginateItems } from './common/utils.mjs';

const mime = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.json': 'application/json; charset=utf-8', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon' };

async function readBody(request, limit) {
  const chunks = []; let size = 0;
  for await (const chunk of request) { size += chunk.length; if (size > limit) throw new ApiError(413, 'PAYLOAD_TOO_LARGE', '请求体超过大小限制'); chunks.push(chunk); }
  if (!size) return {};
  const raw = Buffer.concat(chunks).toString('utf8');
  try { return JSON.parse(raw); } catch { throw new ApiError(400, 'JSON_INVALID', '请求体必须是合法 JSON'); }
}

function tokenFrom(request) {
  const header = request.headers.authorization ?? '';
  return header.startsWith('Bearer ') ? header.slice(7) : null;
}

function send(response, status, payload, requestId = payload.requestId, headers = {}) {
  response.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', 'x-request-id': requestId, ...headers });
  response.end(safeJson(payload));
}

function listResult(items, url, filter = null) {
  const source = filter ? items.filter(filter) : items;
  if (!url.searchParams.has('page')) return { items: source };
  return paginateItems(source, url.searchParams.get('page'), url.searchParams.get('pageSize'));
}
function includesQuery(item, query, fields) { if (!query) return true; const normalized = query.toLowerCase(); return fields.map(field => item[field] ?? '').join(' ').toLowerCase().includes(normalized); }

function decisionPublic(decision) {
  return { allowed: decision.allowed, reason: decision.reason, detail: decision.detail, interfaceCode: decision.interfaceCode, scope: decision.scope, user: decision.userDecision ? { allowed: decision.userDecision.allowed, reason: decision.userDecision.reason, scope: decision.userDecision.scope } : null, agent: decision.agentDecision ? { allowed: decision.agentDecision.allowed, reason: decision.agentDecision.reason, scope: decision.agentDecision.scope } : null };
}

export async function createApplication(options = {}) {
  const loaded = options.loaded ?? loadConfig(options);
  const { config, bootstrap } = loaded; const runtimeConfig = new RuntimeConfigService(config, loaded.localConfigFile);
  let store; let databaseStatus;
  try {
    store = await createStore(config.database, bootstrap);
    databaseStatus = { configured: config.database.provider, active: store.provider, status: 'ready', detail: '' };
  } catch (error) {
    if (!config.database.fallback || config.database.fallback === config.database.provider) throw error;
    const fallbackConfig = { ...config.database, provider: config.database.fallback };
    store = await createStore(fallbackConfig, bootstrap);
    databaseStatus = { configured: config.database.provider, active: store.provider, status: 'degraded', detail: error.message };
  }
  const middleware = new MiddlewareManager(config, store);
  try { await middleware.init(); } catch (error) { await store.close(); throw error; }
  const access = new AccessControlService(store); await access.init();
  const iam = new IamService(store, access);
  const permissions = new PermissionService(store);
  const auth = new AuthService(store, middleware.cache, config.auth);
  const vector = new VectorService(store, middleware);
  const gateway = new GatewayService(store, permissions, vector, config);
  const providerRegistry = new ModelProviderService(store, config);
  await providerRegistry.ensureConfiguredProvider(config.agentModel);
  const knowledge = new KnowledgeService(store, middleware, providerRegistry, config, access);
  const models = new AgentModelService(config, middleware, store, providerRegistry);
  const tools = new ToolService(store, gateway, config, access);
  const context = new ContextService(store, config, models);
  const importer = new InterfaceImportService(store, config);
  const registry = new AgentRegistry(store, models);
  const orchestrator = new TaskOrchestrator(store, gateway, middleware, registry, models);
  const router = new AgentRoutingService(store, knowledge, access, config.orchestration);
  const mcp = new McpService(config, access);
  const capabilities = new CapabilityService(store, access, permissions, knowledge, mcp, tools, models);
  const integrationAuth = new IntegrationAuthService(store, providerRegistry, config); await integrationAuth.init();
  const integrations = new IntegrationService(store, gateway, integrationAuth, access, router, models, config);
  const conversation = new ConversationService(store, knowledge, context, tools, registry, models, gateway, config, access, router, mcp, capabilities, integrations);
  const logs = [];
  const log = (entry) => { logs.push({ at: now(), ...entry }); if (logs.length > 100) logs.shift(); if (!options.silent) console.log(`[moonbridge] ${entry.message}`, entry.detail ?? ''); };
  middleware.registry.on('change', payload => {
    if (Array.isArray(payload.interfaces)) Promise.all(payload.interfaces.map(item => upsertInterface(item, 'nacos'))).then(() => log({ message: 'Nacos interfaces synchronized', detail: payload.interfaces.length })).catch(error => log({ message: 'Nacos sync failed', detail: error.message }));
  });
  middleware.registry.on('error', error => log({ message: 'Registry polling failed', detail: error.message }));
  const initialRegistryConfig = await middleware.registry.getConfig();
  if (Array.isArray(initialRegistryConfig.interfaces)) for (const item of initialRegistryConfig.interfaces) await upsertInterface(item, 'nacos');
  try { await vector.indexAll(); } catch (error) { log({ message: 'Vector index initialization degraded', detail: error.message }); databaseStatus.vectorIndexError = error.message; }
  for (const run of await store.runs(200)) if (['queued', 'running', 'cancelling'].includes(run.status)) await store.updateRun(run.id, { status: 'unknown', error: '服务进程重启；为防止重复写，任务未自动重放', currentStep: null });

  const baseDataCategories = {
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
  async function serviceCatalog() {
    const [services, modules, interfaces] = await Promise.all([store.services(), store.modules(), store.interfaces()]);
    return services.map(service => publicService(service, modules, interfaces));
  }
  async function upsertService(input) {
    const code = text(input.code, 60);
    assert(/^[a-z][a-z0-9_-]{1,59}$/.test(code), 400, 'SCHEMA_INVALID', '服务编码需以字母开头，仅含小写字母、数字、下划线和连字符');
    assert(text(input.name, 100), 400, 'SCHEMA_INVALID', '服务名称不能为空');
    const serviceId = input.id ?? `service-${code}`;
    const current = await store.serviceById(serviceId);
    assert(!current, 409, 'SERVICE_EXISTS', `服务编码已存在：${code}`);
    const timestamp = now();
    await store.upsert('services', { id: serviceId, tenant_id: 'default', code, name: text(input.name, 100), description: text(input.description, 500), base_url: text(input.baseUrl, 500), status: input.status === 'disabled' ? 'disabled' : 'active', sort_order: Number(input.sortOrder ?? 100), created_at: timestamp, updated_at: timestamp });
    return serviceId;
  }
  async function upsertModule(input) {
    const parent = await store.serviceById(input.serviceId);
    assert(parent && parent.status === 'active', 400, 'SERVICE_INVALID', '所属服务不存在或已停用');
    const code = text(input.code, 60);
    assert(/^[a-z][a-z0-9_-]{1,59}$/.test(code), 400, 'SCHEMA_INVALID', '模块编码需以字母开头，仅含小写字母、数字、下划线和连字符');
    assert(text(input.name, 100), 400, 'SCHEMA_INVALID', '模块名称不能为空');
    const moduleId = input.id ?? `module-${parent.code}-${code}`;
    assert(!await store.moduleById(moduleId), 409, 'MODULE_EXISTS', `模块编码已存在：${code}`);
    const timestamp = now();
    await store.upsert('service_modules', { id: moduleId, tenant_id: 'default', service_id: parent.id, code, name: text(input.name, 100), description: text(input.description, 500), sort_order: Number(input.sortOrder ?? 100), status: input.status === 'disabled' ? 'disabled' : 'active', created_at: timestamp, updated_at: timestamp });
    return moduleId;
  }

  async function upsertBaseData(input, actorId, existing = null) {
    const category = existing?.category ?? input.category;
    const definition = baseDataCategories[category];
    assert(definition, 400, 'BASE_CATEGORY_INVALID', '基础信息分类不受支持');
    const code = existing?.code ?? text(input.code, 60);
    assert(/^[a-zA-Z][a-zA-Z0-9_-]{1,59}$/.test(code), 400, 'SCHEMA_INVALID', '基础信息编码需以字母开头，仅含字母、数字、下划线和连字符');
    if (!existing) assert(definition.allowCustom, 400, 'BASE_CODE_SYSTEM_DEFINED', `${definition.name}由系统执行器定义，只能编辑现有标签，不能新增编码`);
    assert(text(input.name, 100), 400, 'SCHEMA_INVALID', '基础信息名称不能为空');
    if (!existing) assert(!await store.baseDataValue(category, code), 409, 'BASE_DATA_EXISTS', `编码已存在：${code}`);
    const itemId = existing?.id ?? `base_${category}_${code}`;
    const timestamp = now();
    await store.upsert('base_data', {
      id: itemId, tenant_id: 'default', category, code, name: text(input.name, 100),
      description: text(input.description, 500), sort_order: Number(input.sortOrder ?? existing?.sort_order ?? 100),
      active: input.active === undefined ? (existing?.active ?? 1) : (input.active ? 1 : 0),
      built_in: existing?.built_in ?? 0, metadata_json: safeJson({ ...(existing ? json(existing.metadata_json, {}) : {}), ...(input.metadata ?? {}) }),
      created_at: existing?.created_at ?? timestamp, updated_at: timestamp,
    });
    await store.audit({ requestId: id('req'), actorId, interfaceCode: 'base_data.manage', action: existing ? 'update' : 'create', resourceId: itemId, decision: 'ALLOW', reason: 'BASE_DATA_CHANGED', details: { category, code } });
    return publicBaseData(await store.baseDataById(itemId));
  }
  async function upsertInterface(input, actorId) {
    assert(['create', 'read', 'update', 'delete', 'search', 'permission'].includes(input.action), 400, 'SCHEMA_INVALID', '接口 action 不受支持');
    const resourceType = await store.baseDataValue('business_type', input.resourceType);
    assert(resourceType && resourceType.active, 400, 'BASE_DATA_INVALID', '业务类型未登记或已停用，请先在基础信息中配置');
    const riskLevel = await store.baseDataValue('risk_level', input.risk ?? 'R0');
    assert(riskLevel && riskLevel.active, 400, 'BASE_DATA_INVALID', '风险等级未登记或已停用，请先在基础信息中配置');
    assert(['GET', 'POST', 'PUT', 'PATCH', 'DELETE'].includes(input.method), 400, 'SCHEMA_INVALID', 'HTTP method 不受支持');
    const current = input.code ? await store.interfaceByCode(input.code) : null;
    const defaultService = input.resourceType === 'permission' ? 'service-governance' : ['customer', 'asset'].includes(input.resourceType) ? 'service-core' : 'service-legacy';
    const serviceId = input.serviceId ?? current?.service_id ?? defaultService;
    const defaultModule = input.serviceId ? (await store.modules(serviceId)).find(item => item.status === 'active')?.id : (['customer', 'asset', 'permission'].includes(input.resourceType) ? `module-${input.resourceType}` : 'module-general');
    const moduleId = input.moduleId ?? current?.module_id ?? defaultModule;
    const [service, module] = await Promise.all([store.serviceById(serviceId), store.moduleById(moduleId)]);
    assert(service && service.status === 'active', 400, 'SERVICE_INVALID', '所属服务不存在或已停用，请先在服务与模块中配置');
    assert(module && module.status === 'active' && module.service_id === serviceId, 400, 'MODULE_INVALID', '所属模块不存在、已停用或不属于该服务');
    let interfaceCode = current?.code ?? text(input.code, 101);
    if (!interfaceCode) {
      const slug = value => String(value).toLowerCase().replace(/[^a-z0-9_.-]+/g, '-').replace(/^[.-]+|[.-]+$/g, '').replace(/\.{2,}/g, '.');
      const internal = (input.connector?.type ?? 'internal') === 'internal'; const entity = input.entity || input.resourceType;
      const base = slug(internal ? `${input.resourceType}.${input.action}` : `${service.code}.${module.code}.${entity}.${input.action}`);
      let sequence = 1; interfaceCode = base; while (await store.interfaceByCode(interfaceCode)) { sequence += 1; interfaceCode = `${base}.${sequence}`; }
    }
    assert(/^[a-z][a-z0-9_.-]{2,100}$/.test(interfaceCode), 400, 'SCHEMA_INVALID', '无法生成合法的接口能力编码，请检查服务、模块和实体名称');
    const connector = input.connector ?? (current ? json(current.connector_json, {}) : { type: 'internal' });
    assert(['internal', 'http'].includes(connector.type), 400, 'CONNECTOR_INVALID', 'connector.type 仅支持 internal/http');
    if (connector.type === 'http') { const origin = new URL(connector.baseUrl).origin; assert(config.legacy.allowedOrigins.includes(origin), 403, 'CONNECTOR_ORIGIN_DENIED', 'connector.baseUrl 必须加入 legacy.allowedOrigins'); }
    await store.upsert('interfaces', {
      id: current?.id ?? `if_${interfaceCode}`, tenant_id: 'default', code: interfaceCode, name: text(input.name, 150),
      resource_type: text(input.resourceType, 80), action: input.action, method: input.method,
      path: text(input.path, 500), risk: input.risk ?? 'R0', enabled: input.enabled === false ? 0 : 1,
      fields_json: safeJson(input.fields ?? []), request_schema_json: safeJson(normalizeJsonSchema(input.requestSchema)), response_schema_json: safeJson(normalizeJsonSchema(input.responseSchema)), connector_json: safeJson(connector), updated_at: now(), service_id: serviceId, module_id: moduleId,
      entity: text(input.entity ?? current?.entity, 64) || null, operation: text(input.operation ?? current?.operation, 64) || null, request_mapping_json: safeJson(input.requestMapping ?? json(current?.request_mapping_json, {})), response_mapping_json: safeJson(input.responseMapping ?? json(current?.response_mapping_json, {})), match_strategy: text(input.matchStrategy ?? current?.match_strategy, 64) || 'first', integration_enabled: input.integrationEnabled === undefined ? Number(current?.integration_enabled ?? 0) : input.integrationEnabled ? 1 : 0,
    });
    permissions.invalidate();
    return publicInterface(await store.interfaceByCode(interfaceCode));
  }

  async function scopedBaseData(user) {
    const all = (await store.baseData()).map(publicBaseData); const systemAdmin = await access.systemAdmin(user);
    if (systemAdmin) return { kind: 'system', items: all, categories: Object.entries(baseDataCategories).map(([code, item]) => ({ code, ...item })) };
    const roleView = await access.access(user); const manager = roleView.isDepartmentManager; const auditor = roleView.roles.some(role => role.code === 'auditor');
    const categoryCodes = manager
      ? ['business_type', 'risk_level', 'interface_action', 'http_method', 'record_status', 'agent_role', 'permission_scope', 'permission_effect', 'subject_type', 'enabled_status', 'run_status', 'audit_decision', 'actor_type']
      : auditor ? ['business_type', 'risk_level', 'interface_action', 'record_status', 'agent_role', 'enabled_status', 'run_status', 'audit_decision', 'actor_type']
      : ['business_type', 'record_status', 'enabled_status'];
    const allowedInterfaces = new Set((await permissions.effective(user)).filter(item => item.effect === 'allow').map(item => item.interfaceCode));
    const readableTypes = new Set((await store.interfaces()).filter(item => item.enabled && allowedInterfaces.has(item.code) && item.action === 'read').map(item => item.resource_type));
    const items = all.filter(item => categoryCodes.includes(item.category) && (item.category !== 'business_type' || readableTypes.has(item.code)));
    return { kind: manager ? 'department' : auditor ? 'audit' : 'restricted', items, categories: Object.entries(baseDataCategories).filter(([code]) => categoryCodes.includes(code)).map(([code, item]) => ({ code, ...item })) };
  }

  async function api(request, response, url, requestId) {
    const pathname = url.pathname;
    if (pathname === '/api/health' && request.method === 'GET') return send(response, 200, { ok: true, data: { service: 'MoonBridge Control', version: '0.2.0', time: now(), database: databaseStatus, middleware: middleware.status() }, requestId });
    if (pathname === '/api/auth/login' && request.method === 'POST') {
      const body = await readBody(request, config.server.requestBodyLimit); const result = await auth.login(body.username, body.password, false);
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/auth/demo' && request.method === 'POST') {
      assert(config.auth.demoMode, 403, 'DEMO_MODE_DISABLED', '演示免密登录已关闭');
      const body = await readBody(request, config.server.requestBodyLimit); const result = await auth.login(body.username, null, true);
      return send(response, 200, { ok: true, data: result, requestId });
    }
    const user = await auth.me(tokenFrom(request));
    const permit = (permissionCode, target = {}) => access.require(user, permissionCode, target);
    const accessView = async () => {
      const view = await access.access(user);
      view.effectiveInterfaces = (await permissions.effective(user)).filter(item => item.effect === 'allow').map(item => item.interfaceCode);
      return view;
    };

    const assertPermissionSubject = async input => {
      if (access.isAdmin(user)) return;
      assert(['own', 'department'].includes(input.recordScope), 403, 'SCOPE_EXCEEDED', '部门负责人只能配置本人或本部门范围');
      if (input.subjectType === 'user') return iam.delegatedTarget(user, input.subjectId);
      if (input.subjectType === 'department') {
        await permit('iam.permission.assign', { departmentId: input.subjectId });
        assert(await access.delegation(user.id, input.subjectId), 403, 'DEPARTMENT_SCOPE_DENIED', '不能配置其他部门');
        return;
      }
      if (input.subjectType === 'agent') {
        const agent = await store.agent(input.subjectId); assert(agent && agent.status !== 'deleted', 404, 'AGENT_NOT_FOUND', 'Agent 不存在');
        await permit('iam.permission.assign', { departmentId: agent.department_id });
        assert(await access.delegation(user.id, agent.department_id), 403, 'DEPARTMENT_SCOPE_DENIED', '不能配置其他部门 Agent');
      }
    };

    if (pathname === '/api/auth/me' && request.method === 'GET') return send(response, 200, { ok: true, data: { user, demoMode: config.auth.demoMode, access: await accessView() }, requestId });
    if (pathname === '/api/auth/logout' && request.method === 'POST') { await auth.logout(tokenFrom(request)); return send(response, 200, { ok: true, data: { loggedOut: true }, requestId }); }
    const body = ['POST', 'PUT', 'PATCH'].includes(request.method) ? await readBody(request, pathname === '/api/interfaces/import/preview' ? Math.ceil(config.legacy.importMaxBytes * 1.5) : pathname.startsWith('/api/knowledge-bases/') ? Math.ceil(config.knowledge.maxFileBytes * 1.5) : config.server.requestBodyLimit) : {};

    const baseDataScope = pathname === '/api/bootstrap' && request.method === 'GET' ? await scopedBaseData(user) : null;
    if (pathname === '/api/bootstrap' && request.method === 'GET') return send(response, 200, { ok: true, data: { user, departments: await store.departments(), users: (await store.users()).map(publicUser), interfaces: (await store.interfaces()).map(publicInterface), agents: await registry.list(), modelProviders: models.catalog(), providerConfigs: (await access.authorize(user, 'model.provider.read')).allowed ? await providerRegistry.list(await access.systemAdmin(user)) : [], services: await serviceCatalog(), baseData: baseDataScope.items, baseDataScope: baseDataScope.kind, demoMode: config.auth.demoMode, access: await accessView() }, requestId });
    if (pathname === '/api/overview' && request.method === 'GET') return send(response, 200, { ok: true, data: { stats: await store.overview(), database: databaseStatus, middleware: middleware.status(), recentAudits: (await store.audits({ limit: 8 })).filter(row => user.role === 'admin' || row.actor_id === user.id), effective: (await permissions.effective(user)).filter(item => item.effect === 'allow').length }, requestId });
    if (pathname === '/api/middleware' && request.method === 'GET') { await permit('middleware.read'); return send(response, 200, { ok: true, data: { database: { ...databaseStatus, health: await store.health() }, components: await middleware.health(), config: redact(config), configSchema: MIDDLEWARE_CONFIG_SCHEMAS, runtime: runtimeConfig.status(), logs }, requestId }); }

    const middlewareConfigMatch = pathname.match(/^\/api\/middleware\/([^/]+)$/);
    if (middlewareConfigMatch && request.method === 'PUT') { await permit('middleware.manage'); const result = runtimeConfig.update(middlewareConfigMatch[1], body); await store.audit({ requestId, actorId: user.id, interfaceCode: 'middleware.manage', action: 'update', decision: 'ALLOW', reason: 'MIDDLEWARE_CONFIG_SAVED', details: { section: middlewareConfigMatch[1], restartRequired: true } }); return send(response, 200, { ok: true, data: result, requestId }); }
    if (middlewareConfigMatch && request.method === 'DELETE') { await permit('middleware.manage'); const result = runtimeConfig.remove(middlewareConfigMatch[1]); await store.audit({ requestId, actorId: user.id, interfaceCode: 'middleware.manage', action: 'delete', decision: 'ALLOW', reason: 'MIDDLEWARE_CONFIG_DELETED', details: { section: middlewareConfigMatch[1], deleted: result.deleted, restartRequired: true } }); return send(response, 200, { ok: true, data: result, requestId }); }

    if (pathname === '/api/iam/permissions' && request.method === 'GET') { await permit('iam.role.read'); return send(response, 200, { ok: true, data: { items: await store.all('SELECT * FROM permission_definitions ORDER BY domain, resource, action') }, requestId }); }
    if (pathname === '/api/iam/roles' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await iam.listRoles(user) }, requestId });
    if (pathname === '/api/iam/roles' && request.method === 'POST') return send(response, 201, { ok: true, data: await iam.createRole(user, body), requestId });
    const iamRoleMatch = pathname.match(/^\/api\/iam\/roles\/([^/]+)$/);
    if (iamRoleMatch && request.method === 'PATCH') return send(response, 200, { ok: true, data: await iam.updateRole(user, iamRoleMatch[1], body), requestId });
    if (iamRoleMatch && request.method === 'DELETE') return send(response, 200, { ok: true, data: await iam.deprecateRole(user, iamRoleMatch[1]), requestId });
    if (pathname === '/api/iam/users' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await iam.listUsers(user) }, requestId });
    const iamUserRolesMatch = pathname.match(/^\/api\/iam\/users\/([^/]+)\/roles$/);
    if (iamUserRolesMatch && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await iam.userRoles(user, iamUserRolesMatch[1]) }, requestId });
    if (iamUserRolesMatch && request.method === 'POST') return send(response, 201, { ok: true, data: await iam.assignRole(user, iamUserRolesMatch[1], body), requestId });
    const iamAssignmentMatch = pathname.match(/^\/api\/iam\/assignments\/([^/]+)$/);
    if (iamAssignmentMatch && request.method === 'DELETE') return send(response, 200, { ok: true, data: await iam.revokeRole(user, iamAssignmentMatch[1]), requestId });
    if (pathname === '/api/iam/department-managers' && request.method === 'POST') return send(response, 201, { ok: true, data: await iam.assignManager(user, body), requestId });
    if (pathname === '/api/iam/changes' && request.method === 'GET') { await permit('iam.department.manage'); return send(response, 200, { ok: true, data: { items: await iam.changes(user) }, requestId }); }
    if (pathname === '/api/iam/evaluate' && request.method === 'POST') {
      const checked = body.userId && user.role === 'admin' ? publicUser(await store.user(body.userId)) : user;
      return send(response, 200, { ok: true, data: await access.authorize(checked, body.permission, body.target ?? {}), requestId });
    }

    if (pathname === '/api/model-providers' && request.method === 'GET') { await permit('model.provider.read'); const query = url.searchParams.get('query')?.toLowerCase(); const status = url.searchParams.get('status'); const result = listResult(await providerRegistry.list(await access.systemAdmin(user)), url, item => includesQuery(item, query, ['name', 'id', 'providerType', 'defaultModel', 'baseUrl']) && (!status || status === 'all' || item.status === status || item.healthStatus === status || status === 'default' && item.isDefault)); return send(response, 200, { ok: true, data: result, requestId }); }
    if (pathname === '/api/model-providers' && request.method === 'POST') { await permit('model.provider.manage'); return send(response, 201, { ok: true, data: await providerRegistry.create(body), requestId }); }
    if (pathname === '/api/model-providers/discover' && request.method === 'POST') { await permit('model.provider.manage'); return send(response, 200, { ok: true, data: await providerRegistry.discover(body), requestId }); }
    const modelProviderMatch = pathname.match(/^\/api\/model-providers\/([^/]+)(?:\/(test|default|models))?$/);
    if (modelProviderMatch && modelProviderMatch[2] === 'test' && request.method === 'POST') { await permit('model.provider.manage'); return send(response, 200, { ok: true, data: await providerRegistry.test(modelProviderMatch[1]), requestId }); }
    if (modelProviderMatch && modelProviderMatch[2] === 'default' && request.method === 'POST') { await permit('model.provider.manage'); return send(response, 200, { ok: true, data: await providerRegistry.setDefault(modelProviderMatch[1]), requestId }); }
    if (modelProviderMatch && modelProviderMatch[2] === 'models' && request.method === 'GET') { await permit('model.provider.manage'); return send(response, 200, { ok: true, data: await providerRegistry.test(modelProviderMatch[1]), requestId }); }
    if (modelProviderMatch && request.method === 'PATCH') { await permit('model.provider.manage'); return send(response, 200, { ok: true, data: await providerRegistry.update(modelProviderMatch[1], body), requestId }); }
    if (modelProviderMatch && request.method === 'DELETE') { await permit('model.provider.manage'); return send(response, 200, { ok: true, data: await providerRegistry.remove(modelProviderMatch[1]), requestId }); }

    if (pathname === '/api/knowledge-embedding-profiles' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await knowledge.profiles() }, requestId });
    if (pathname === '/api/knowledge-bases' && request.method === 'GET') { const query = url.searchParams.get('query')?.toLowerCase(); const status = url.searchParams.get('status'); const result = listResult(await knowledge.list(user), url, item => includesQuery(item, query, ['name', 'description', 'id']) && (!status || status === 'all' || status === 'running' && item.runningJobs > 0 || status === 'ready' && item.chunkCount > 0 && !item.runningJobs || status === 'empty' && !item.chunkCount && !item.runningJobs)); return send(response, 200, { ok: true, data: result, requestId }); }
    if (pathname === '/api/knowledge-bases' && request.method === 'POST') { await permit('knowledge.base.manage', { departmentId: body.departmentId }); return send(response, 201, { ok: true, data: await knowledge.create(user, body), requestId }); }
    const knowledgeBaseMatch = pathname.match(/^\/api\/knowledge-bases\/([^/]+)(?:\/(chunk-preview|ingest-jobs|search))?$/);
    if (knowledgeBaseMatch && !knowledgeBaseMatch[2] && request.method === 'GET') return send(response, 200, { ok: true, data: await knowledge.detail(knowledgeBaseMatch[1], user), requestId });
    if (knowledgeBaseMatch?.[2] === 'chunk-preview' && request.method === 'POST') return send(response, 200, { ok: true, data: await knowledge.preview(user, knowledgeBaseMatch[1], body), requestId });
    if (knowledgeBaseMatch?.[2] === 'ingest-jobs' && request.method === 'POST') { await permit('knowledge.document.ingest'); return send(response, 202, { ok: true, data: await knowledge.startIngest(user, knowledgeBaseMatch[1], body), requestId }); }
    if (knowledgeBaseMatch?.[2] === 'search' && request.method === 'POST') return send(response, 200, { ok: true, data: await knowledge.search(knowledgeBaseMatch[1], user, body), requestId });
    const knowledgeJobMatch = pathname.match(/^\/api\/knowledge-ingest-jobs\/([^/]+)$/);
    if (knowledgeJobMatch && request.method === 'GET') return send(response, 200, { ok: true, data: await knowledge.job(knowledgeJobMatch[1], user), requestId });
    const knowledgeDocumentPreviewMatch = pathname.match(/^\/api\/knowledge-documents\/([^/]+)\/preview$/);
    if (knowledgeDocumentPreviewMatch && request.method === 'GET') return send(response, 200, { ok: true, data: await knowledge.previewDocument(knowledgeDocumentPreviewMatch[1], user), requestId });
    const knowledgeDocumentRawMatch = pathname.match(/^\/api\/knowledge-documents\/([^/]+)\/raw$/);
    if (knowledgeDocumentRawMatch && request.method === 'GET') {
      const raw = await knowledge.rawDocument(knowledgeDocumentRawMatch[1], user); const pdf = raw.parser === 'pdf';
      response.writeHead(200, { 'content-type': pdf ? 'application/pdf' : (raw.mimeType || 'application/octet-stream'), 'content-length': raw.buffer.length,
        'content-disposition': `${pdf ? 'inline' : 'attachment'}; filename*=UTF-8''${encodeURIComponent(raw.fileName).replace(/'/g, '%27')}`,
        'cache-control': 'private, no-store', 'x-frame-options': 'SAMEORIGIN', 'content-security-policy': "default-src 'self'; frame-ancestors 'self'" });
      return response.end(raw.buffer);
    }
    const knowledgeDocumentMatch = pathname.match(/^\/api\/knowledge-documents\/([^/]+)\/chunks$/);
    if (knowledgeDocumentMatch && request.method === 'GET') return send(response, 200, { ok: true, data: await knowledge.chunks(knowledgeDocumentMatch[1], user, url.searchParams.get('page'), url.searchParams.get('pageSize')), requestId });

    if (pathname === '/api/ai/sessions' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await conversation.list(user) }, requestId });
    if (pathname === '/api/ai/sessions' && request.method === 'POST') return send(response, 201, { ok: true, data: await conversation.create(user, body), requestId });
    const aiSessionMatch = pathname.match(/^\/api\/ai\/sessions\/([^/]+)(?:\/(messages|memory|compress))?$/);
    if (aiSessionMatch?.[2] === 'messages' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await conversation.messages(aiSessionMatch[1], user) }, requestId });
    if (aiSessionMatch?.[2] === 'messages' && request.method === 'POST') return send(response, 202, { ok: true, data: await conversation.send(user, aiSessionMatch[1], body.content), requestId });
    if (aiSessionMatch?.[2] === 'memory' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await conversation.memory(aiSessionMatch[1], user) }, requestId });
    if (aiSessionMatch && !aiSessionMatch[2] && request.method === 'DELETE') return send(response, 200, { ok: true, data: await conversation.deleteSession(user, aiSessionMatch[1]), requestId });
    const aiMemoryMatch = pathname.match(/^\/api\/ai\/sessions\/([^/]+)\/memory\/([^/]+)$/);
    if (aiMemoryMatch && request.method === 'DELETE') return send(response, 200, { ok: true, data: await conversation.deleteMemory(aiMemoryMatch[1], aiMemoryMatch[2], user), requestId });
    const aiRunMatch = pathname.match(/^\/api\/ai\/runs\/([^/]+)(?:\/(evidence|cancel))?$/);
    if (aiRunMatch && !aiRunMatch[2] && request.method === 'GET') return send(response, 200, { ok: true, data: await conversation.getRun(user, aiRunMatch[1]), requestId });
    if (aiRunMatch?.[2] === 'evidence' && request.method === 'GET') return send(response, 200, { ok: true, data: await conversation.evidence(user, aiRunMatch[1]), requestId });
    if (aiRunMatch?.[2] === 'cancel' && request.method === 'POST') return send(response, 200, { ok: true, data: await conversation.cancel(user, aiRunMatch[1]), requestId });

    if (pathname === '/api/integration/catalog' && request.method === 'GET') { const catalog = await integrations.catalog(user); const query = url.searchParams.get('query')?.toLowerCase(); const status = url.searchParams.get('status'); const result = listResult(catalog.items, url, item => (!query || `${item.capability} ${item.name} ${item.service.name} ${item.module.name} ${item.code}`.toLowerCase().includes(query)) && (!status || status === 'all' || status === 'allowed' && item.allowed || status === 'credential' && item.credential.configured)); return send(response, 200, { ok: true, data: { ...catalog, ...result }, requestId }); }
    if (pathname === '/api/integration/plans:preview' && request.method === 'POST') return send(response, 200, { ok: true, data: await integrations.preview(user, body.goal), requestId });
    if (pathname === '/api/integration/runs' && request.method === 'POST') return send(response, 201, { ok: true, data: await integrations.run(user, body.goal), requestId });
    const integrationRunMatch = pathname.match(/^\/api\/integration\/runs\/([^/]+)(?:\/(evidence))?$/);
    if (integrationRunMatch && !integrationRunMatch[2] && request.method === 'GET') return send(response, 200, { ok: true, data: await integrations.get(user, integrationRunMatch[1]), requestId });
    if (integrationRunMatch?.[2] === 'evidence' && request.method === 'GET') return send(response, 200, { ok: true, data: await integrations.evidence(user, integrationRunMatch[1]), requestId });
    const credentialMatch = pathname.match(/^\/api\/integration\/services\/([^/]+)\/credential(?:\/(test))?$/);
    if (credentialMatch && !credentialMatch[2] && request.method === 'GET') { await permit('integration.credential.manage'); return send(response, 200, { ok: true, data: await integrationAuth.status(user, credentialMatch[1]), requestId }); }
    if (credentialMatch && !credentialMatch[2] && request.method === 'PUT') { await permit('integration.credential.manage'); return send(response, 200, { ok: true, data: await integrationAuth.saveCredential(user, credentialMatch[1], body), requestId }); }
    if (credentialMatch?.[2] === 'test' && request.method === 'POST') { await permit('integration.credential.manage'); return send(response, 200, { ok: true, data: await integrationAuth.test(user, credentialMatch[1]), requestId }); }
    if (credentialMatch && !credentialMatch[2] && request.method === 'DELETE') { await permit('integration.credential.manage'); return send(response, 200, { ok: true, data: await integrationAuth.remove(user, credentialMatch[1]), requestId }); }

    if (pathname === '/api/tools' && request.method === 'GET') { const query = url.searchParams.get('query')?.toLowerCase(); const status = url.searchParams.get('status'); const scope = url.searchParams.get('scope'); const result = listResult(await tools.list(user, url.searchParams.get('projectId')), url, item => includesQuery(item, query, ['name', 'toolKey', 'projectId', 'description']) && (!status || status === 'all' || item.status === status) && (!scope || scope === 'all' || item.scope === scope)); return send(response, 200, { ok: true, data: result, requestId }); }
    if (pathname === '/api/tools' && request.method === 'POST') { await permit('tool.create'); return send(response, 201, { ok: true, data: await tools.create(user, body), requestId }); }
    const toolMatch = pathname.match(/^\/api\/tools\/([^/]+)(?:\/(execute|versions|approve|reject|suspend|deprecate|upgrades))?$/);
    if (toolMatch && !toolMatch[2] && request.method === 'GET') { await permit('tool.read'); return send(response, 200, { ok: true, data: await tools.publicTool(await tools.get(toolMatch[1])), requestId }); }
    if (toolMatch?.[2] === 'execute' && request.method === 'POST') { await permit('tool.execute'); return send(response, 200, { ok: true, data: await tools.execute(user, toolMatch[1], body.agentId, body.input, { sessionId: body.sessionId, idempotencyKey: body.idempotencyKey }), requestId }); }
    if (toolMatch?.[2] === 'versions' && request.method === 'POST') { await permit('tool.manage'); return send(response, 201, { ok: true, data: await tools.createVersion(user, toolMatch[1], body), requestId }); }
    if (['approve', 'reject', 'suspend', 'deprecate'].includes(toolMatch?.[2]) && request.method === 'POST') { await permit(toolMatch[2] === 'approve' ? 'tool.approve' : 'tool.manage'); return send(response, 200, { ok: true, data: await tools.transition(user, toolMatch[1], toolMatch[2], body.comment), requestId }); }
    if (toolMatch?.[2] === 'upgrades' && request.method === 'GET') { await permit('tool.read'); return send(response, 200, { ok: true, data: { items: await tools.upgrades(toolMatch[1]) }, requestId }); }

    if (pathname === '/api/services' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await serviceCatalog() }, requestId });
    if (pathname === '/api/services' && request.method === 'POST') { await permit('interface.manage'); const serviceId = await upsertService(body); return send(response, 201, { ok: true, data: { serviceId }, requestId }); }
    if (pathname === '/api/modules' && request.method === 'POST') { await permit('interface.manage'); const moduleId = await upsertModule(body); return send(response, 201, { ok: true, data: { moduleId }, requestId }); }

    if (pathname === '/api/base-data' && request.method === 'GET') { const scope = await scopedBaseData(user); const all = scope.items; const query = url.searchParams.get('query')?.toLowerCase(); const category = url.searchParams.get('category'); const status = url.searchParams.get('status'); if (category && category !== 'all') assert(scope.categories.some(item => item.code === category), 403, 'BASE_DATA_CATEGORY_DENIED', '当前身份无权查看该基础信息分类'); const result = listResult(all, url, item => (!category || category === 'all' || item.category === category) && includesQuery(item, query, ['code', 'name', 'description']) && (!status || status === 'all' || (status === 'active' ? item.active : !item.active))); const categoryCounts = Object.fromEntries(scope.categories.map(item => [item.code, all.filter(row => row.category === item.code).length])); return send(response, 200, { ok: true, data: { ...result, scope: scope.kind, categoryCounts, categories: scope.categories }, requestId }); }
    if (pathname === '/api/base-data' && request.method === 'POST') { await permit('base_data.manage'); return send(response, 201, { ok: true, data: await upsertBaseData(body, user.id), requestId }); }
    const baseDataMatch = pathname.match(/^\/api\/base-data\/([^/]+)$/);
    if (baseDataMatch && request.method === 'PATCH') {
      await permit('base_data.manage'); const existing = await store.baseDataById(decodeURIComponent(baseDataMatch[1]));
      assert(existing, 404, 'BASE_DATA_NOT_FOUND', '基础信息不存在');
      return send(response, 200, { ok: true, data: await upsertBaseData(body, user.id, existing), requestId });
    }
    if (baseDataMatch && request.method === 'DELETE') {
      await permit('base_data.manage'); const existing = await store.baseDataById(decodeURIComponent(baseDataMatch[1]));
      assert(existing, 404, 'BASE_DATA_NOT_FOUND', '基础信息不存在');
      assert(!existing.built_in, 409, 'BASE_DATA_SYSTEM_DEFINED', '系统默认基础信息不可删除，可停用');
      if (existing.category === 'business_type') {
        const interfaceUse = await store.get('SELECT COUNT(*) AS count FROM interfaces WHERE resource_type=?', [existing.code]);
        const recordUse = await store.get('SELECT COUNT(*) AS count FROM records WHERE resource_type=?', [existing.code]);
        assert(!Number(interfaceUse.count) && !Number(recordUse.count), 409, 'BASE_DATA_IN_USE', '该业务类型已被接口或记录使用，不能删除，可停用');
      }
      if (existing.category === 'risk_level') {
        const usage = await store.get('SELECT COUNT(*) AS count FROM interfaces WHERE risk=?', [existing.code]);
        assert(!Number(usage.count), 409, 'BASE_DATA_IN_USE', '该风险等级已被接口使用，不能删除，可停用');
      }
      await store.execute('DELETE FROM base_data WHERE id=?', [existing.id]);
      await store.audit({ requestId: id('req'), actorId: user.id, interfaceCode: 'base_data.manage', action: 'delete', resourceId: existing.id, decision: 'ALLOW', reason: 'BASE_DATA_CHANGED', details: { category: existing.category, code: existing.code } });
      return send(response, 200, { ok: true, data: { deleted: true }, requestId });
    }
    if (pathname === '/api/records' && request.method === 'GET') {
      const type = url.searchParams.get('resourceType') ?? 'customer';
      const paged = url.searchParams.has('page');
      const result = await gateway.execute({ user, interfaceCode: `${type}.read`, input: { query: url.searchParams.get('query') ?? '', departmentId: url.searchParams.get('departmentId') ?? undefined, status: url.searchParams.get('status') ?? undefined, page: paged ? url.searchParams.get('page') : undefined, pageSize: url.searchParams.get('pageSize') ?? undefined, limit: url.searchParams.get('limit') ?? (paged ? undefined : 100) }, requestId, idempotencyKey: null });
      if (paged && !result.items && result.data) { const external = Array.isArray(result.data) ? result.data : result.data?.items ?? []; return send(response, 200, { ok: true, data: { ...result, ...paginateItems(external, url.searchParams.get('page'), url.searchParams.get('pageSize')) }, requestId }); }
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/records' && request.method === 'POST') {
      const type = body.resourceType ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.create`, input: body, requestId, idempotencyKey: request.headers['idempotency-key'] ?? id('ui') });
      return send(response, 201, { ok: true, data: result, requestId });
    }
    const recordMatch = pathname.match(/^\/api\/records\/([^/]+)$/);
    if (recordMatch && request.method === 'GET') {
      const type = url.searchParams.get('resourceType') ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.read`, input: { id: decodeURIComponent(recordMatch[1]) }, requestId });
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (recordMatch && request.method === 'PATCH') {
      const result = await gateway.execute({ user, interfaceCode: `${body.resourceType ?? 'customer'}.update`, input: { ...body, id: decodeURIComponent(recordMatch[1]) }, requestId, idempotencyKey: request.headers['idempotency-key'] ?? id('ui') });
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (recordMatch && request.method === 'DELETE') {
      const type = url.searchParams.get('resourceType') ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.delete`, input: { id: decodeURIComponent(recordMatch[1]) }, requestId, idempotencyKey: request.headers['idempotency-key'] ?? id('ui') });
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/search' && request.method === 'POST') {
      const type = body.resourceType ?? 'customer';
      const result = await gateway.execute({ user, interfaceCode: `${type}.search`, input: body, requestId });
      return send(response, 200, { ok: true, data: result, requestId });
    }

    if (pathname === '/api/interfaces/import/preview' && request.method === 'POST') { await permit('interface.manage'); return send(response, 200, { ok: true, data: await importer.preview(user, body), requestId }); }
    if (pathname === '/api/interfaces/import/commit' && request.method === 'POST') { await permit('interface.manage'); return send(response, 200, { ok: true, data: await importer.commit(user, body.importId, body.selectedCodes, body.onDuplicate, upsertInterface, upsertBaseData, upsertService, upsertModule), requestId }); }    if (pathname === '/api/interfaces' && request.method === 'GET') {
      let items = (await store.interfaces()).map(publicInterface);
      if (user.role !== 'admin') { const allowed = new Set((await permissions.effective(user)).filter(item => item.effect === 'allow').map(item => item.interfaceCode)); items = items.filter(item => allowed.has(item.code)); }
      const query = url.searchParams.get('query')?.toLowerCase(); const result = listResult(items, url, item => includesQuery(item, query, ['code', 'name', 'path', 'resourceType']) && (!url.searchParams.get('serviceId') || url.searchParams.get('serviceId') === 'all' || item.serviceId === url.searchParams.get('serviceId')) && (!url.searchParams.get('moduleId') || url.searchParams.get('moduleId') === 'all' || item.moduleId === url.searchParams.get('moduleId')) && (!url.searchParams.get('resourceType') || url.searchParams.get('resourceType') === 'all' || item.resourceType === url.searchParams.get('resourceType')) && (!url.searchParams.get('action') || url.searchParams.get('action') === 'all' || item.action === url.searchParams.get('action')) && (!url.searchParams.get('connector') || url.searchParams.get('connector') === 'all' || item.connector.type === url.searchParams.get('connector')) && (!url.searchParams.get('risk') || url.searchParams.get('risk') === 'all' || item.risk === url.searchParams.get('risk')) && (!url.searchParams.get('status') || url.searchParams.get('status') === 'all' || (['enabled', 'active'].includes(url.searchParams.get('status')) ? item.enabled : !item.enabled)));
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/interfaces' && request.method === 'POST') { await permit('interface.manage'); return send(response, 201, { ok: true, data: await upsertInterface(body, user.id), requestId }); }
    const interfaceMatch = pathname.match(/^\/api\/interfaces\/([^/]+)$/);
    if (interfaceMatch && request.method === 'PATCH') {
      await permit('interface.manage'); const current = await store.interfaceByCode(decodeURIComponent(interfaceMatch[1]));
      assert(current, 404, 'INTERFACE_NOT_FOUND', '接口不存在，无法编辑');
      const connector = { ...json(current.connector_json, {}), ...(body.connector ?? {}) };
      const input = { ...publicInterface(current), ...body, code: current.code, connector };
      const updated = await upsertInterface(input, user.id);
      await store.audit({ requestId, actorId: user.id, interfaceCode: current.code, action: 'update', decision: 'ALLOW', reason: 'INTERFACE_UPDATED', details: { serviceId: updated.serviceId, moduleId: updated.moduleId } });
      return send(response, 200, { ok: true, data: updated, requestId });
    }

    if (pathname === '/api/permissions' && request.method === 'GET') {
      await permit('iam.permission.read'); const all = (await store.permissions()).map(publicPermission); const scope = await access.departmentScope(user, 'iam.permission.read');
      let items = all;
      const canAdminister = (await access.authorize(user, 'iam.user.assign_role')).allowed;
      if (!canAdminister) items = all.filter(rule => rule.subjectType === 'user' && rule.subjectId === user.id);
      else if (scope.type === 'departments') {
        const users = await store.users(); const agents = await store.agents(); const userDepartments = new Map(users.map(item => [item.id, item.department_id])); const agentDepartments = new Map(agents.map(item => [item.id, item.department_id]));
        items = all.filter(rule => rule.subjectType === 'department' ? scope.ids.includes(rule.subjectId) : rule.subjectType === 'user' ? scope.ids.includes(userDepartments.get(rule.subjectId)) : scope.ids.includes(agentDepartments.get(rule.subjectId)));
      } else if (scope.type === 'own') items = all.filter(rule => rule.subjectType === 'user' && rule.subjectId === user.id);
      else if (scope.type === 'none' && canAdminister) items = [];
      return send(response, 200, { ok: true, data: { items }, requestId });
    }
    if (pathname === '/api/permissions' && request.method === 'POST') {
      await assertPermissionSubject(body);
      assert(await store.interfaceByCode(body.interfaceCode), 400, 'SCHEMA_INVALID', '接口未注册');
      assert(['user', 'department', 'agent'].includes(body.subjectType), 400, 'SCHEMA_INVALID', 'subjectType 仅支持 user/department/agent');
      assert(['allow', 'deny'].includes(body.effect), 400, 'SCHEMA_INVALID', 'effect 仅支持 allow/deny');
      assert(['own', 'department', 'department_tree', 'tenant'].includes(body.recordScope), 400, 'SCHEMA_INVALID', 'recordScope 不受支持');
      const subject = body.subjectType === 'user' ? await store.user(body.subjectId) : body.subjectType === 'agent' ? await store.agent(body.subjectId) : await store.department(body.subjectId);
      assert(subject, 400, 'SCHEMA_INVALID', '授权主体不存在');
      const existing = (await store.permissions()).find(rule => rule.interface_code === body.interfaceCode && rule.subject_type === body.subjectType && rule.subject_id === body.subjectId);
      if (existing) {
        await store.execute('UPDATE permissions SET effect=?, record_scope=?, fields_json=?, created_by=?, created_at=? WHERE id=?', [body.effect, body.recordScope, safeJson(body.fields ?? []), user.id, now(), existing.id]);
        permissions.invalidate();
        return send(response, 200, { ok: true, data: { ...publicPermission(await store.permission(existing.id)), updated: true }, requestId });
      }
      const permissionId = id('perm');
      await store.insert('permissions', { id: permissionId, tenant_id: 'default', interface_code: body.interfaceCode, subject_type: body.subjectType, subject_id: body.subjectId, effect: body.effect, record_scope: body.recordScope, fields_json: safeJson(body.fields ?? []), created_by: user.id, created_at: now() });
      permissions.invalidate();
      return send(response, 201, { ok: true, data: { ...publicPermission(await store.permission(permissionId)), updated: false }, requestId });
    }
    const permissionMatch = pathname.match(/^\/api\/permissions\/([^/]+)$/);
    if (permissionMatch && request.method === 'DELETE') { const rule = publicPermission(await store.permission(permissionMatch[1])); assert(rule, 404, 'PERMISSION_NOT_FOUND', '权限规则不存在'); await assertPermissionSubject(rule); await store.execute('DELETE FROM permissions WHERE id=?', [permissionMatch[1]]); permissions.invalidate(); return send(response, 200, { ok: true, data: { deleted: true }, requestId }); }
    if (pathname === '/api/permissions/check' && request.method === 'POST') {
      const checkedRaw = body.userId ? await store.user(body.userId) : null; if (body.userId) await permit('iam.permission.read', { departmentId: checkedRaw?.department_id, targetUserId: body.userId }); const checkedUser = body.userId ? publicUser(checkedRaw) : user;
      assert(checkedUser, 404, 'USER_NOT_FOUND', '人员不存在');
      const agent = body.agentId ? publicAgent(await store.agent(body.agentId)) : null;
      let decision = await permissions.baseCheck(checkedUser, body.interfaceCode, agent);
      if (decision.allowed && body.recordId) { const record = await store.record(body.recordId); if (record) decision = await permissions.checkRecord(checkedUser, body.interfaceCode, record, agent, decision); }
      return send(response, 200, { ok: true, data: decisionPublic(decision), requestId });
    }
    if (pathname === '/api/permissions/effective' && request.method === 'GET') {
      const agent = url.searchParams.get('agentId') ? publicAgent(await store.agent(url.searchParams.get('agentId'))) : null;
      return send(response, 200, { ok: true, data: { items: await permissions.effective(user, agent) }, requestId });
    }

    if (pathname === '/api/agents' && request.method === 'GET') { const query = url.searchParams.get('query')?.toLowerCase(); const role = url.searchParams.get('role'); const department = url.searchParams.get('department'); const status = url.searchParams.get('status'); const result = listResult(await registry.list(), url, item => includesQuery(item, query, ['name', 'id', 'description', 'role']) && (!role || role === 'all' || item.role === role) && (!department || department === 'all' || item.departmentId === department) && (!status || status === 'all' || item.status === status)); return send(response, 200, { ok: true, data: result, requestId }); }
    if (pathname === '/api/agents' && request.method === 'POST') { await permit('agent.manage'); return send(response, 201, { ok: true, data: await registry.upsert(body, user.id), requestId }); }
    const agentMatch = pathname.match(/^\/api\/agents\/([^/]+)$/);
    if (agentMatch && request.method === 'PATCH') { await permit('agent.manage'); return send(response, 200, { ok: true, data: await registry.update(decodeURIComponent(agentMatch[1]), body, user.id), requestId }); }
    if (agentMatch && request.method === 'DELETE') { await permit('agent.manage'); const result = await registry.remove(decodeURIComponent(agentMatch[1])); permissions.invalidate(); return send(response, 200, { ok: true, data: result, requestId }); }
    if (pathname === '/api/agent-runs' && request.method === 'GET') { const query = url.searchParams.get('query')?.toLowerCase(); const template = url.searchParams.get('template'); const status = url.searchParams.get('status'); const initiatedBy = url.searchParams.get('initiatedBy'); const result = listResult(await orchestrator.list(user), url, item => includesQuery(item, query, ['id', 'template', 'status', 'initiatedBy']) && (!template || template === 'all' || item.template === template) && (!status || status === 'all' || item.status === status) && (!initiatedBy || initiatedBy === 'all' || item.initiatedBy === initiatedBy)); return send(response, 200, { ok: true, data: result, requestId }); }
    if (pathname === '/api/agent-runs' && request.method === 'POST') { await permit('agent.invoke'); const run = await orchestrator.start(user, body); return send(response, 202, { ok: true, data: run, requestId }); }
    const runMatch = pathname.match(/^\/api\/agent-runs\/([^/]+)$/);
    if (runMatch && request.method === 'GET') return send(response, 200, { ok: true, data: await orchestrator.get(user, runMatch[1]), requestId });
    const cancelMatch = pathname.match(/^\/api\/agent-runs\/([^/]+)\/cancel$/);
    if (cancelMatch && request.method === 'POST') return send(response, 200, { ok: true, data: await orchestrator.cancel(user, cancelMatch[1]), requestId });
    const evidenceMatch = pathname.match(/^\/api\/agent-runs\/([^/]+)\/evidence$/);
    if (evidenceMatch && request.method === 'GET') {
      const run = await orchestrator.get(user, evidenceMatch[1]); assert(run.evidenceKey, 404, 'EVIDENCE_NOT_READY', '任务证据尚未生成');
      const content = await middleware.objectStore.get(run.evidenceKey);
      response.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'content-disposition': `attachment; filename="${run.id}.json"` }); return response.end(content);
    }

    if (pathname === '/api/audit' && request.method === 'GET') {
      const boundary = (value, end = false) => {
        if (!value) return null;
        const parsed = new Date(`${value}T${end ? '23:59:59.999' : '00:00:00.000'}`);
        assert(!Number.isNaN(parsed.getTime()), 400, 'AUDIT_DATE_INVALID', '审计日期格式无效');
        return parsed.toISOString();
      };
      await permit('audit.read'); if ((await access.departmentScope(user, 'audit.read')).type === 'none') return send(response, 200, { ok: true, data: { items: [], total: 0, page: 1, pageSize: 20, pageCount: 1 }, requestId });
      const result = await store.auditPage({
        actorId: (await access.departmentScope(user, 'audit.read')).type === 'own' ? user.id : null,
        actorDepartmentIds: (await access.departmentScope(user, 'audit.read')).type === 'departments' ? (await access.departmentScope(user, 'audit.read')).ids : null,
        page: url.searchParams.get('page'), pageSize: url.searchParams.get('pageSize'),
        query: url.searchParams.get('query'), decision: url.searchParams.get('decision'), actorType: url.searchParams.get('actorType'),
        interfaceQuery: url.searchParams.get('interfaceQuery'), agentId: url.searchParams.get('agentId'), runId: url.searchParams.get('runId'),
        from: boundary(url.searchParams.get('from')), to: boundary(url.searchParams.get('to'), true),
      });
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/demo/scenario' && request.method === 'POST') { await permit('agent.invoke');
      if (body.name === 'cross-department') {
        const checkedUser = user.role === 'admin' ? publicUser(await store.user('user-sales')) : user;
        try { await gateway.execute({ user: checkedUser, interfaceCode: 'customer.read', input: { id: 'CUS-003' }, requestId }); }
        catch (error) { return send(response, 200, { ok: true, data: { blocked: true, code: error.code, message: error.message, requestId }, requestId }); }
        return send(response, 200, { ok: true, data: { blocked: false, message: '当前身份有权访问该记录；请切换 sales 演示身份验证' }, requestId });
      }
      if (body.name === 'delete-check') return send(response, 202, { ok: true, data: await orchestrator.start(user, { template: 'delete-check', input: { id: body.id ?? 'CUS-001' } }), requestId });
      if (body.name === 'inspect') return send(response, 202, { ok: true, data: await orchestrator.start(user, { template: 'inspect', input: { query: body.query ?? '老系统 权限' } }), requestId });
      if (body.name === 'controlled-create') return send(response, 202, { ok: true, data: await orchestrator.start(user, { template: 'controlled-create', input: { record: { title: body.title ?? `多 Agent 接入客户 ${new Date().toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit' })}`, content: body.content ?? '由业务办理 Agent 新增、信息检索 Agent 回读、权限复核 Agent 汇总的真实演示记录。', owner: user.displayName, departmentId: 'dept-sales' } } }), requestId });
      throw new ApiError(400, 'SCENARIO_NOT_FOUND', '未知演示场景');
    }
    throw new ApiError(404, 'API_NOT_FOUND', `接口不存在：${request.method} ${pathname}`);
  }

  const publicRoot = path.join(projectRoot, 'apps', 'web', 'public');
  const server = http.createServer(async (request, response) => {
    const requestId = id('req');
    response.setHeader('x-content-type-options', 'nosniff');
    response.setHeader('x-frame-options', 'DENY');
    response.setHeader('referrer-policy', 'no-referrer');
    response.setHeader('content-security-policy', "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-src 'self' blob:; object-src 'self' blob:; connect-src 'self'; font-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'");
    try {
      const url = new URL(request.url, 'http://localhost');
      if (url.pathname.startsWith('/api/')) await api(request, response, url, requestId);
      else {
        assert(['GET', 'HEAD'].includes(request.method), 405, 'METHOD_NOT_ALLOWED', '静态资源仅支持 GET/HEAD');
        const requested = url.pathname === '/' ? 'index.html' : decodeURIComponent(url.pathname.slice(1));
        const file = path.resolve(publicRoot, requested);
        assert(file.startsWith(publicRoot + path.sep) && fs.existsSync(file) && fs.statSync(file).isFile(), 404, 'NOT_FOUND', '页面或资源不存在');
        response.writeHead(200, { 'content-type': mime[path.extname(file)] ?? 'application/octet-stream', 'cache-control': path.extname(file) === '.html' ? 'no-cache' : 'public, max-age=300' });
        if (request.method === 'HEAD') response.end(); else fs.createReadStream(file).pipe(response);
      }
    } catch (error) {
      if (!options.silent && !(error instanceof ApiError)) console.error(error);
      if (!response.headersSent) send(response, error.status ?? 500, errorPayload(error, requestId), requestId);
      else response.end();
    }
  });
  return {
    server, config, runtimeConfig, store, middleware, permissions, access, iam, gateway, registry, orchestrator, knowledge, conversation, tools, router, mcp, capabilities, integrations, integrationAuth, databaseStatus,
    async start() { await new Promise((resolve, reject) => { server.once('error', reject); server.listen(config.server.port, config.server.host, resolve); }); return server.address(); },
    async close() { for (const timer of orchestrator.active.values()) clearImmediate(timer); await conversation.close(); await knowledge.close(); await new Promise(resolve => server.listening ? server.close(resolve) : resolve()); await middleware.close(); await store.close(); },
  };
}
