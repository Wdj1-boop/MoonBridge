import { MIDDLEWARE_CONFIG_SCHEMAS } from '../../domain/configuration/runtime-config-service.mjs';
import { normalizeJsonSchema } from '../../domain/interfaces/json-schema.mjs';
import { requireAdmin } from '../../domain/identity/security.mjs';
import { readBody, tokenFrom, send, listResult, includesQuery, decisionPublic } from '../http/response.mjs';
import { ApiError, assert, id, json, now, publicAgent, publicBaseData, publicInterface, publicPermission, publicUser, redact, safeJson, text } from '../../common/utils.mjs';

export function createApiRouter(services) {
  const { config, store, middleware, access, security, iam, industrial, permissions, auth, gateway, operations, providerRegistry, knowledge, models, tools, context: conversationContext, importer, registry, orchestrator, router, mcp, capabilities, integrations, integrationAuth, conversation, runtimeConfig, databaseStatus, interfaceAdmin, logs, setupProgress } = services;
  const guard = security ?? access;
  const context = conversationContext;

  async function api(request, response, url, requestId) {
    const pathname = url.pathname;
    if (pathname === '/api/ready' && request.method === 'GET') { try { await store.health(); return send(response, 200, { ok: true, data: { status: 'ready', worker: orchestrator.status() }, requestId }); } catch { return send(response, 503, { ok: false, error: { code: 'NOT_READY', message: '服务尚未就绪', requestId } }, requestId); } }
    if (pathname === '/api/health' && request.method === 'GET') return send(response, 200, { ok: true, data: { service: 'MoonBridge Control', version: '0.5.2', time: now(), database: databaseStatus, middleware: middleware.status(), worker: orchestrator.status() }, requestId });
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
    if (pathname === '/api/setup/progress' && request.method === 'GET') { await guard.requireCapability(user, 'guide.read'); return send(response, 200, { ok: true, data: await setupProgress.get(user), requestId }); }
    const permit = (permissionCode, target = {}) => guard.requireCapability(user, permissionCode, target);
    const accessView = async () => {
      const effective = await guard.effectivePermissions(user);
      return effective.allowed ? effective.access : { roles: [], permissions: [], visibleMenus: [], departmentIds: [], isDepartmentManager: false, effectiveInterfaces: [] };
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

    if (pathname === '/api/auth/me' && request.method === 'GET') return send(response, 200, { ok: true, data: { user, demoMode: config.auth.demoMode, setup: await setupProgress.get(user), access: await accessView() }, requestId });
    if (pathname === '/api/auth/logout' && request.method === 'POST') { await auth.logout(tokenFrom(request)); return send(response, 200, { ok: true, data: { loggedOut: true }, requestId }); }
    if (pathname === '/api/metrics' && request.method === 'GET') { await permit('middleware.read'); return send(response, 200, { ok: true, data: { worker: orchestrator.status(), runs: await store.statusCounts('agent_runs'), operations: await store.statusCounts('operations'), outbox: await store.statusCounts('outbox_events'), audit: await store.verifyAuditChain(user.tenantId) }, requestId }); }
    const body = ['POST', 'PUT', 'PATCH'].includes(request.method) ? await readBody(request, pathname === '/api/interfaces/import/preview' ? Math.ceil(config.legacy.importMaxBytes * 1.5) : pathname.startsWith('/api/knowledge-bases/') ? Math.ceil(config.knowledge.maxFileBytes * 1.5) : config.server.requestBodyLimit) : {};

    const baseDataScope = pathname === '/api/bootstrap' && request.method === 'GET' ? await interfaceAdmin.scopedBaseData(user) : null;
    if (pathname === '/api/bootstrap' && request.method === 'GET') return send(response, 200, { ok: true, data: { user, departments: await store.departments(), users: (await store.users()).map(publicUser), interfaces: (await store.interfaces()).map(publicInterface), agents: await registry.list(), modelProviders: models.catalog(), providerConfigs: (await access.authorize(user, 'model.provider.read')).allowed ? await providerRegistry.list(await access.systemAdmin(user)) : [], services: await interfaceAdmin.serviceCatalog(), baseData: baseDataScope.items, baseDataScope: baseDataScope.kind, demoMode: config.auth.demoMode, setup: await setupProgress.get(user), access: await accessView() }, requestId });
    if (pathname === '/api/overview' && request.method === 'GET') { await permit('workspace.overview.read'); return send(response, 200, { ok: true, data: { stats: await store.overview(), database: databaseStatus, middleware: middleware.status(), recentAudits: (await store.audits({ limit: 8 })).filter(row => user.role === 'admin' || row.actor_id === user.id), effective: (await permissions.effective(user)).filter(item => item.effect === 'allow').length }, requestId }); }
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
    if (iamUserRolesMatch && request.method === 'POST') { assert(config.environment !== 'production' || !await industrial.roleSensitive(body.roleId), 409, 'IAM_APPROVAL_REQUIRED', '生产环境敏感角色授权必须通过 /api/iam/batch-grants 审批'); return send(response, 201, { ok: true, data: await iam.assignRole(user, iamUserRolesMatch[1], body), requestId }); }
    const iamAssignmentMatch = pathname.match(/^\/api\/iam\/assignments\/([^/]+)$/);
    if (iamAssignmentMatch && request.method === 'DELETE') return send(response, 200, { ok: true, data: await iam.revokeRole(user, iamAssignmentMatch[1]), requestId });
    if (pathname === '/api/iam/department-managers' && request.method === 'POST') return send(response, 201, { ok: true, data: await iam.assignManager(user, body), requestId });
    if (pathname === '/api/iam/changes' && request.method === 'GET') { await permit('iam.department.manage'); return send(response, 200, { ok: true, data: { items: await iam.changes(user) }, requestId }); }
    if (pathname === '/api/iam/orgs' && request.method === 'GET') { await permit('iam.user.read'); return send(response, 200, { ok: true, data: { items: await industrial.orgs() }, requestId }); }
    if (pathname === '/api/iam/orgs' && request.method === 'POST') { await permit('iam.department.manage'); return send(response, 201, { ok: true, data: await industrial.createOrg(user, body), requestId }); }
    const orgEditMatch = pathname.match(/^\/api\/iam\/orgs\/([^/]+)$/);
    if (orgEditMatch && request.method === 'PATCH') { await permit('iam.department.manage'); return send(response, 200, { ok: true, data: await industrial.updateOrg(user, orgEditMatch[1], body), requestId }); }
    const orgMoveMatch = pathname.match(/^\/api\/iam\/orgs\/([^/]+)\/move$/);
    if (orgMoveMatch && request.method === 'POST') { await permit('iam.department.manage'); return send(response, 200, { ok: true, data: await industrial.moveOrg(user, orgMoveMatch[1], body), requestId }); }
    if (pathname === '/api/iam/positions' && request.method === 'GET') { await permit('iam.user.read'); return send(response, 200, { ok: true, data: { items: await industrial.positions() }, requestId }); }
    if (pathname === '/api/iam/positions' && request.method === 'POST') { await permit('iam.user.assign_role'); return send(response, 201, { ok: true, data: await industrial.createPosition(user, body), requestId }); }
    if (pathname === '/api/iam/position-roles' && request.method === 'POST') { await permit('iam.user.assign_role'); return send(response, 201, { ok: true, data: await industrial.bindPositionRole(user, body), requestId }); }
    if (pathname === '/api/iam/org-assignments' && request.method === 'GET') { await permit('iam.user.read'); return send(response, 200, { ok: true, data: { items: await industrial.orgAssignments(url.searchParams.get('userId')) }, requestId }); }
    if (pathname === '/api/iam/org-assignments' && request.method === 'POST') { await permit('iam.user.assign_role'); return send(response, 201, { ok: true, data: await industrial.assignOrg(user, body), requestId }); }
    const orgAssignmentMatch = pathname.match(/^\/api\/iam\/org-assignments\/([^/]+)$/);
    if (orgAssignmentMatch && request.method === 'DELETE') { await permit('iam.user.assign_role'); return send(response, 200, { ok: true, data: await industrial.revokeOrgAssignment(user, orgAssignmentMatch[1]), requestId }); }
    if (pathname === '/api/iam/batch-grants' && request.method === 'POST') { await permit('iam.user.assign_role'); return send(response, 201, { ok: true, data: await industrial.batchGrant(user, body), requestId }); }
    if (pathname === '/api/iam/role-interface-grants' && request.method === 'GET') { await permit('iam.permission.read'); return send(response, 200, { ok: true, data: { items: await store.all('SELECT * FROM role_interface_grants ORDER BY role_id, interface_code') }, requestId }); }
    if (pathname === '/api/iam/role-interface-grants' && request.method === 'POST') { await permit('iam.permission.assign'); return send(response, 201, { ok: true, data: await industrial.grantInterface(user, body), requestId }); }
    if (pathname === '/api/iam/change-requests' && request.method === 'GET') { await permit('iam.role.read'); return send(response, 200, { ok: true, data: { items: await industrial.requests() }, requestId }); }
    const changeRequestMatch = pathname.match(/^\/api\/iam\/change-requests\/([^/]+)\/approve$/);
    if (changeRequestMatch && request.method === 'POST') { await permit('iam.role.manage'); return send(response, 200, { ok: true, data: await industrial.approveRequest(user, changeRequestMatch[1], body), requestId }); }
    if (pathname === '/api/iam/sod-rules' && request.method === 'GET') { await permit('iam.role.read'); return send(response, 200, { ok: true, data: { items: await industrial.sodRules() }, requestId }); }
    if (pathname === '/api/iam/sod-rules' && request.method === 'POST') { await permit('iam.role.manage'); return send(response, 201, { ok: true, data: await industrial.addSodRule(user, body), requestId }); }
    const effectiveMatch = pathname.match(/^\/api\/iam\/effective\/([^/]+)$/);
    if (effectiveMatch && request.method === 'GET') { await permit('iam.permission.read'); assert(effectiveMatch[1] === user.id || await access.systemAdmin(user), 403, 'ACCESS_DENIED', '只能查询本人有效权限'); return send(response, 200, { ok: true, data: await industrial.effective(effectiveMatch[1]), requestId }); }

    if (pathname === '/api/iam/evaluate' && request.method === 'POST') {
      await permit('iam.permission.read');
      const checked = body.userId && user.role === 'admin' ? publicUser(await store.user(body.userId)) : user;
      return send(response, 200, { ok: true, data: await guard.authorizeCapability(checked, body.permission, body.target ?? {}), requestId });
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

    if (pathname === '/api/knowledge-embedding-profiles' && request.method === 'GET') { await permit('knowledge.base.read'); return send(response, 200, { ok: true, data: { items: await knowledge.profiles() }, requestId }); }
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

    if (pathname === '/api/services' && request.method === 'GET') return send(response, 200, { ok: true, data: { items: await interfaceAdmin.serviceCatalog() }, requestId });
    if (pathname === '/api/services' && request.method === 'POST') { await permit('interface.manage'); const serviceId = await interfaceAdmin.upsertService(body); return send(response, 201, { ok: true, data: { serviceId }, requestId }); }
    if (pathname === '/api/modules' && request.method === 'POST') { await permit('interface.manage'); const moduleId = await interfaceAdmin.upsertModule(body); return send(response, 201, { ok: true, data: { moduleId }, requestId }); }

    if (pathname === '/api/base-data' && request.method === 'GET') { const scope = await interfaceAdmin.scopedBaseData(user); const all = scope.items; const query = url.searchParams.get('query')?.toLowerCase(); const category = url.searchParams.get('category'); const status = url.searchParams.get('status'); if (category && category !== 'all') assert(scope.categories.some(item => item.code === category), 403, 'BASE_DATA_CATEGORY_DENIED', '当前身份无权查看该基础信息分类'); const result = listResult(all, url, item => (!category || category === 'all' || item.category === category) && includesQuery(item, query, ['code', 'name', 'description']) && (!status || status === 'all' || (status === 'active' ? item.active : !item.active))); const categoryCounts = Object.fromEntries(scope.categories.map(item => [item.code, all.filter(row => row.category === item.code).length])); return send(response, 200, { ok: true, data: { ...result, scope: scope.kind, categoryCounts, categories: scope.categories }, requestId }); }
    if (pathname === '/api/base-data' && request.method === 'POST') { await permit('base_data.manage'); return send(response, 201, { ok: true, data: await interfaceAdmin.upsertBaseData(body, user.id), requestId }); }
    const baseDataMatch = pathname.match(/^\/api\/base-data\/([^/]+)$/);
    if (baseDataMatch && request.method === 'PATCH') {
      await permit('base_data.manage'); const existing = await store.baseDataById(decodeURIComponent(baseDataMatch[1]));
      assert(existing, 404, 'BASE_DATA_NOT_FOUND', '基础信息不存在');
      return send(response, 200, { ok: true, data: await interfaceAdmin.upsertBaseData(body, user.id, existing), requestId });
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

    if (pathname === '/api/operations:dry-run' && request.method === 'POST') { await permit('operation.dry_run'); return send(response, 201, { ok: true, data: await operations.dryRun(user, body), requestId }); }
    if (pathname === '/api/operations' && request.method === 'GET') { await permit('operation.read'); return send(response, 200, { ok: true, data: listResult(await operations.list(user, { status: url.searchParams.get('status') }), url), requestId }); }
    const operationReconcileMatch = pathname.match(/^\/api\/operations\/([^/]+):reconcile$/);
    if (operationReconcileMatch && request.method === 'POST') { await permit('operation.reconcile'); return send(response, 200, { ok: true, data: await operations.reconcile(user, operationReconcileMatch[1]), requestId }); }
    const operationCompensateMatch = pathname.match(/^\/api\/operations\/([^/]+):compensate$/);
    if (operationCompensateMatch && request.method === 'POST') { await permit('operation.compensate'); return send(response, 201, { ok: true, data: await operations.compensate(user, operationCompensateMatch[1]), requestId }); }
    const operationApprovalMatch = pathname.match(/^\/api\/operations\/([^/]+)\/approvals$/);
    if (operationApprovalMatch && request.method === 'POST') { await permit('operation.approve'); return send(response, 200, { ok: true, data: await operations.approve(user, operationApprovalMatch[1], body), requestId }); }
    const operationCommitMatch = pathname.match(/^\/api\/operations\/([^/]+):commit$/);
    if (operationCommitMatch && request.method === 'POST') { await permit('operation.commit'); return send(response, 200, { ok: true, data: await operations.commit(user, operationCommitMatch[1], body), requestId }); }
    const operationMatch = pathname.match(/^\/api\/operations\/([^/]+)$/);
    if (operationMatch && request.method === 'GET') { await permit('operation.read'); return send(response, 200, { ok: true, data: await operations.view(user, operationMatch[1]), requestId }); }

    if (pathname === '/api/interfaces/import/preview' && request.method === 'POST') { await permit('interface.manage'); return send(response, 200, { ok: true, data: await importer.preview(user, body), requestId }); }
    if (pathname === '/api/interfaces/import/commit' && request.method === 'POST') { await permit('interface.manage'); return send(response, 200, { ok: true, data: await importer.commit(user, body.importId, body.selectedCodes, body.onDuplicate, (...args) => interfaceAdmin.upsertInterface(...args), (...args) => interfaceAdmin.upsertBaseData(...args), (...args) => interfaceAdmin.upsertService(...args), (...args) => interfaceAdmin.upsertModule(...args)), requestId }); }    if (pathname === '/api/interfaces' && request.method === 'GET') {
      let items = (await store.interfaces()).map(publicInterface);
      if (user.role !== 'admin') { const allowed = new Set((await permissions.effective(user)).filter(item => item.effect === 'allow').map(item => item.interfaceCode)); items = items.filter(item => allowed.has(item.code)); }
      const query = url.searchParams.get('query')?.toLowerCase(); const result = listResult(items, url, item => includesQuery(item, query, ['code', 'name', 'path', 'resourceType']) && (!url.searchParams.get('serviceId') || url.searchParams.get('serviceId') === 'all' || item.serviceId === url.searchParams.get('serviceId')) && (!url.searchParams.get('moduleId') || url.searchParams.get('moduleId') === 'all' || item.moduleId === url.searchParams.get('moduleId')) && (!url.searchParams.get('resourceType') || url.searchParams.get('resourceType') === 'all' || item.resourceType === url.searchParams.get('resourceType')) && (!url.searchParams.get('action') || url.searchParams.get('action') === 'all' || item.action === url.searchParams.get('action')) && (!url.searchParams.get('connector') || url.searchParams.get('connector') === 'all' || item.connector.type === url.searchParams.get('connector')) && (!url.searchParams.get('risk') || url.searchParams.get('risk') === 'all' || item.risk === url.searchParams.get('risk')) && (!url.searchParams.get('status') || url.searchParams.get('status') === 'all' || (['enabled', 'active'].includes(url.searchParams.get('status')) ? item.enabled : !item.enabled)));
      return send(response, 200, { ok: true, data: result, requestId });
    }
    if (pathname === '/api/interfaces' && request.method === 'POST') { await permit('interface.manage'); return send(response, 201, { ok: true, data: await interfaceAdmin.upsertInterface(body, user.id), requestId }); }
    const interfaceMatch = pathname.match(/^\/api\/interfaces\/([^/]+)$/);
    if (interfaceMatch && request.method === 'PATCH') {
      await permit('interface.manage'); const current = await store.interfaceByCode(decodeURIComponent(interfaceMatch[1]));
      assert(current, 404, 'INTERFACE_NOT_FOUND', '接口不存在，无法编辑');
      const connector = { ...json(current.connector_json, {}), ...(body.connector ?? {}) };
      const input = { ...publicInterface(current), ...body, code: current.code, connector };
      const updated = await interfaceAdmin.upsertInterface(input, user.id);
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
      const requestedInterface = await store.interfaceByCode(body.interfaceCode); assert(config.environment !== 'production' || !['R2', 'R3'].includes(requestedInterface?.risk), 409, 'IAM_APPROVAL_REQUIRED', '生产环境敏感接口授权必须通过 /api/iam/role-interface-grants 审批');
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
      let decision = await guard.authorizeInterface(checkedUser, body.interfaceCode, { agent });
      if (decision.allowed && body.recordId) { const record = await store.record(body.recordId); if (record) decision = await guard.authorizeInterface(checkedUser, body.interfaceCode, { agent, record }); }
      return send(response, 200, { ok: true, data: decisionPublic(decision), requestId });
    }
    if (pathname === '/api/permissions/effective' && request.method === 'GET') {
      await permit('iam.permission.read');
      const agent = url.searchParams.get('agentId') ? publicAgent(await store.agent(url.searchParams.get('agentId'))) : null;
      return send(response, 200, { ok: true, data: { items: await guard.effective(user, agent) }, requestId });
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

    if (pathname === '/api/audit/verify' && request.method === 'GET') { await permit('audit.read'); return send(response, 200, { ok: true, data: await store.verifyAuditChain(user.tenantId), requestId }); }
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

  return api;
}
