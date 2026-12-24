import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { createApiRouter } from './interfaces/routes/api-router.mjs';
import { send } from './interfaces/http/response.mjs';
import { AgentRegistry, TaskOrchestrator } from './domain/agents/agent-registry.mjs';
import { loadConfig, projectRoot } from './config/loader.mjs';
import { GatewayService } from './domain/interfaces/gateway.mjs';
import { WriteOperationService } from './domain/interfaces/write-operation-service.mjs';
import { AgentModelService } from './models/agent-model-service.mjs';
import { InterfaceImportService } from './domain/interfaces/interface-import.mjs';
import { ModelProviderService } from './models/model-provider-service.mjs';
import { KnowledgeService } from './domain/knowledge/knowledge-service.mjs';
import { ContextService } from './domain/conversations/context-service.mjs';
import { ToolService } from './domain/tools/tool-service.mjs';
import { ConversationService } from './domain/conversations/conversation-service.mjs';
import { AccessControlService } from './domain/identity/access-control.mjs';
import { SecurityFacade } from './domain/identity/security-facade.mjs';
import { IamService } from './domain/identity/iam-service.mjs';
import { IndustrialIamService } from './domain/identity/industrial-iam-service.mjs';
import { AgentRoutingService } from './domain/agents/agent-routing-service.mjs';
import { McpService } from './domain/agents/mcp-service.mjs';
import { InterfaceAdminService } from './domain/interfaces/interface-admin-service.mjs';
import { CapabilityService } from './domain/agents/capability-service.mjs';
import { IntegrationAuthService } from './domain/integrations/integration-auth-service.mjs';
import { IntegrationService } from './domain/integrations/integration-service.mjs';
import { RuntimeConfigService } from './domain/configuration/runtime-config-service.mjs';
import { SetupProgressService } from './domain/configuration/setup-progress-service.mjs';
import { VectorService } from './infrastructure/vectors/vector-service.mjs';
import { MiddlewareManager } from './infrastructure/middleware/manager.mjs';
import { AuthService, PermissionService } from './domain/identity/security.mjs';
import { createStore } from './infrastructure/persistence/store.mjs';
import { ApiError, assert, errorPayload, id, now } from './common/utils.mjs';

const mime = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.json': 'application/json; charset=utf-8', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon' };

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
  const permissions = new PermissionService(store);
  const security = new SecurityFacade({ store, access, permissions, tenantId: config.security.tenantId ?? 'default' });
  // All management and data-plane authorization goes through the canonical facade;
  // domain services receive it in place of the raw policy engines.
  const iam = new IamService(store, security);
  const industrial = new IndustrialIamService(store, security, security, iam); security.industrial = industrial; await industrial.init();
  const interfaceAdmin = new InterfaceAdminService(store, security, config, security);
  const auth = new AuthService(store, middleware.cache, { ...config.auth, tenantMode: config.security.tenantMode, tenantId: config.security.tenantId });
  const vector = new VectorService(store, middleware);
  const gateway = new GatewayService(store, security, vector, config);
  const providerRegistry = new ModelProviderService(store, config);
  await providerRegistry.ensureConfiguredProvider(config.agentModel);
  const knowledge = new KnowledgeService(store, middleware, providerRegistry, config, security);
  const models = new AgentModelService(config, middleware, store, providerRegistry);
  const tools = new ToolService(store, gateway, config, security);
  const context = new ContextService(store, config, models);
  const importer = new InterfaceImportService(store, config);
  const registry = new AgentRegistry(store, models);
  const operations = new WriteOperationService(store, gateway, registry, security, config.operations);
  const orchestrator = new TaskOrchestrator(store, gateway, middleware, registry, models, config.orchestration.worker);
  const router = new AgentRoutingService(store, knowledge, security, config.orchestration);
  const mcp = new McpService(config, security);
  const capabilities = new CapabilityService(store, security, security, knowledge, mcp, tools, models);
  const integrationAuth = new IntegrationAuthService(store, providerRegistry, config); await integrationAuth.init();
  const integrations = new IntegrationService(store, gateway, integrationAuth, security, router, models, config);
  const setupProgress = new SetupProgressService(store, middleware, databaseStatus);
  const conversation = new ConversationService(store, knowledge, context, tools, registry, models, gateway, config, security, router, mcp, capabilities, integrations);
  const logs = [];
  const log = (entry) => { logs.push({ at: now(), ...entry }); if (logs.length > 100) logs.shift(); if (!options.silent) console.log(`[moonbridge] ${entry.message}`, entry.detail ?? ''); };
  orchestrator.onError = error => log({ message: 'Durable worker execution failed', detail: error.message });
  middleware.registry.on('change', payload => {
    if (Array.isArray(payload.interfaces)) Promise.all(payload.interfaces.map(item => interfaceAdmin.upsertInterface(item, 'nacos'))).then(() => log({ message: 'Nacos interfaces synchronized', detail: payload.interfaces.length })).catch(error => log({ message: 'Nacos sync failed', detail: error.message }));
  });
  middleware.registry.on('error', error => log({ message: 'Registry polling failed', detail: error.message }));
  const initialRegistryConfig = await middleware.registry.getConfig();
  if (Array.isArray(initialRegistryConfig.interfaces)) for (const item of initialRegistryConfig.interfaces) await interfaceAdmin.upsertInterface(item, 'nacos');
  try { await vector.indexAll(); } catch (error) { log({ message: 'Vector index initialization degraded', detail: error.message }); databaseStatus.vectorIndexError = error.message; }
  await orchestrator.init();

  const api = createApiRouter({ config, store, middleware, access: security, iam, industrial, permissions: security, security, auth, gateway, operations, providerRegistry, knowledge, models, tools, context, importer, registry, orchestrator, router, mcp, capabilities, integrations, integrationAuth, conversation, runtimeConfig, databaseStatus, interfaceAdmin, logs, setupProgress });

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
    server, config, runtimeConfig, store, middleware, security, permissions: security, interfaceAdmin, access: security, iam, industrial, gateway, operations, registry, orchestrator, knowledge, conversation, tools, router, mcp, capabilities, integrations, integrationAuth, databaseStatus, setupProgress,
    async start() { await new Promise((resolve, reject) => { server.once('error', reject); server.listen(config.server.port, config.server.host, resolve); }); return server.address(); },
    async close() { await new Promise(resolve => server.listening ? server.close(resolve) : resolve()); await orchestrator.close(); await conversation.close(); await knowledge.close(); await middleware.close(); await store.close(); },
  };
}
