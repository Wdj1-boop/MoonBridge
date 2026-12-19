import { parse as parseYaml } from 'yaml';
import { unzipSync, strFromU8 } from 'fflate';
import { parse as parseHtml } from 'node-html-parser';
import { ApiError, assert, id, now, text } from '../../common/utils.mjs';

const METHODS = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE'];
const DEFAULT_FIELDS = ['id', 'resourceType', 'title', 'content', 'departmentId', 'status', 'owner', 'version', 'createdBy', 'createdAt', 'updatedAt'];
const xmlUnescape = value => value.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&apos;', "'").replaceAll('&amp;', '&');
const singular = value => {
  if (value === 'permissions') return 'permission';
  if (value.endsWith('ies') && value.length > 3) return `${value.slice(0, -3)}y`;
  if (value.endsWith('s') && !value.endsWith('ss') && value.length > 3) return value.slice(0, -1);
  return value;
};
const cleanPath = value => {
  const path = String(value || '/').trim().replaceAll('\\', '/');
  const segments = path.split('/').map(segment => segment.replace(/^\{[^}]+\}$/, ':id'));
  return segments.join('/').replace(/\/+/g, '/') || '/';
};
const actionFor = (method, path) => {
  if (/permission/i.test(path)) return 'permission';
  if (method === 'GET') return 'read';
  if (method === 'POST') return /search/i.test(path) ? 'search' : 'create';
  if (method === 'PUT' || method === 'PATCH') return 'update';
  if (method === 'DELETE') return 'delete';
  return 'read';
};
const riskFor = action => action === 'delete' ? 'R2' : ['create', 'update'].includes(action) ? 'R1' : 'R0';
const resourceFor = path => {
  const parts = cleanPath(path).split('/').filter(Boolean).filter(part => !['api', 'rest', 'v1', 'v2', 'v3'].includes(part.toLowerCase()) && !part.startsWith(':'));
  return singular((parts[0] ?? 'record').replace(/[^a-zA-Z0-9_-]/g, '').toLowerCase()) || 'record';
};
const responseFields = operation => {
  const responses = operation.responses ?? {};
  const success = responses['200'] ?? responses['201'] ?? responses.default ?? Object.values(responses)[0];
  const schema = success?.content?.['application/json']?.schema ?? success?.schema;
  const target = schema?.items?.properties ? schema.items : schema;
  return target?.properties ? Object.keys(target.properties) : DEFAULT_FIELDS;
};

function makeEndpoint({ method, path, name, server = null, fields = DEFAULT_FIELDS, description = '' }) {
  method = method.toUpperCase();
  if (!METHODS.includes(method) || !path) return null;
  let baseUrl = null; let normalizedPath = String(path || '/').trim();
  if (/^https?:\/\//i.test(normalizedPath)) {
    const url = new URL(normalizedPath); baseUrl = url.origin; normalizedPath = cleanPath(url.pathname);
  } else if (server && /^https?:\/\//i.test(server)) {
    const url = new URL(server); baseUrl = url.origin;
    const basePath = url.pathname.replace(/\/$/, '');
    if (basePath && basePath !== '/') normalizedPath = `${basePath}${normalizedPath}`.replace(/\/+/g, '/');
  }
  const action = actionFor(method, normalizedPath);
  const resourceType = resourceFor(normalizedPath);
  const byId = normalizedPath.includes(':id');
  const code = action === 'permission' ? 'permission.info.read' : `${resourceType}.${action}${byId && action !== 'create' ? '.by_id' : ''}`;
  return {
    code, name: text(name || `${method} ${normalizedPath}`, 150), resourceType, action, method,
    path: normalizedPath, risk: riskFor(action), fields: fields?.length ? fields : DEFAULT_FIELDS,
    connector: baseUrl ? { type: 'http', baseUrl } : { type: 'internal' }, description: text(description, 500),
  };
}

function parseOpenApi(document) {
  const output = [];
  const defaultServer = document.servers?.[0]?.url ?? (document.host ? `${document.schemes?.[0] ?? 'http'}://${document.host}${document.basePath ?? ''}` : null);
  for (const [path, operations] of Object.entries(document.paths ?? {})) {
    for (const method of METHODS) {
      const operation = operations?.[method.toLowerCase()];
      if (!operation) continue;
      output.push(makeEndpoint({ method, path, name: operation.summary ?? operation.operationId, description: operation.description, server: operation.servers?.[0]?.url ?? defaultServer, fields: responseFields(operation) }));
    }
  }
  return output.filter(Boolean);
}

function parsePostman(document) {
  const output = [];
  const variables = Object.fromEntries((document.variable ?? []).map(item => [item.key, item.value]));
  const visit = items => {
    for (const item of items ?? []) {
      if (item.item) { visit(item.item); continue; }
      if (!item.request) continue;
      const method = item.request.method ?? 'GET';
      let raw = item.request.url?.raw ?? item.request.url ?? '/';
      for (const [key, value] of Object.entries(variables)) raw = raw.replaceAll(`{{${key}}}`, value);
      output.push(makeEndpoint({ method, path: raw, name: item.name, description: item.request.description }));
    }
  };
  visit(document.item);
  return output.filter(Boolean);
}

function parseTextEndpoints(text) {
  const output = []; const seen = new Set();
  for (const line of text.split(/\r?\n/).map(line => line.trim()).filter(Boolean)) {
    const match = line.replaceAll('`', '').match(/\b(GET|POST|PUT|PATCH|DELETE)\b[\s|]*(\/[a-zA-Z0-9_./:{}-]+)/i);
    if (!match) continue;
    const [_, method, path] = match; const key = `${method.toUpperCase()} ${path}`;
    if (seen.has(key)) continue; seen.add(key);
    const cells = line.split('|').map(value => value.trim()).filter(Boolean);
    const pathIndex = cells.findIndex(cell => cell.includes(path));
    const name = cells[pathIndex + 1] || line.replace(match[0], '').replace(/^[#*\s|-]+|[#*\s|-]+$/g, '').trim();
    output.push(makeEndpoint({ method, path, name }));
  }
  return output.filter(Boolean);
}

function parseWord(buffer) {
  const archive = unzipSync(buffer);
  const document = archive['word/document.xml'];
  assert(document, 400, 'IMPORT_WORD_INVALID', 'Word 文件缺少 word/document.xml');
  const xml = strFromU8(document);
  const paragraphs = [...xml.matchAll(/<w:p\b[\s\S]*?<\/w:p>/g)].map(match => [...match[0].matchAll(/<w:t[^>]*>([\s\S]*?)<\/w:t>/g)].map(part => xmlUnescape(part[1])).join(''));
  return parseTextEndpoints(paragraphs.join('\n'));
}

function detectFormat(format, fileName, buffer) {
  if (format && format !== 'auto') return format;
  const extension = fileName.toLowerCase().split('.').at(-1);
  if (extension === 'docx') return 'word';
  if (['md', 'markdown'].includes(extension)) return 'markdown';
  if (['html', 'htm'].includes(extension)) return 'html';
  const content = buffer.toString('utf8').trimStart();
  if (content.startsWith('{')) {
    const document = JSON.parse(content);
    if (document.info?._postman_id || document.item) return 'postman';
    if (document.apifox || document['x-apifox']) return 'apifox';
    if (document.openapi || document.swagger || document.apiCollection) return 'openapi';
  }
  if (/^(openapi|swagger)\s*[:=]/m.test(content)) return 'openapi';
  throw new ApiError(400, 'IMPORT_FORMAT_UNKNOWN', '无法识别导入格式，请手动选择 OpenAPI、Postman、Apifox、Markdown、HTML 或 Word');
}

export class InterfaceImportService {
  constructor(store, config) { this.store = store; this.config = config; this.sessions = new Map(); }
  decode(content, encoding) {
    const buffer = encoding === 'base64' ? Buffer.from(content, 'base64') : Buffer.from(content, 'utf8');
    assert(buffer.length > 0, 400, 'IMPORT_EMPTY', '导入内容不能为空');
    assert(buffer.length <= this.config.legacy.importMaxBytes, 413, 'IMPORT_TOO_LARGE', `导入文件不能超过 ${this.config.legacy.importMaxBytes} 字节`);
    return buffer;
  }
  parse(format, buffer) {
    const text = buffer.toString('utf8');
    if (format === 'word') return parseWord(buffer);
    if (format === 'markdown') return parseTextEndpoints(text);
    if (format === 'html') {
    const root = parseHtml(text); root.querySelectorAll('script,style').forEach(node => node.remove());
    const lines = root.querySelectorAll('tr,p,h1,h2,h3,h4,h5,h6,li,pre').map(node => {
      const cells = node.querySelectorAll('td,th');
      return cells.length ? cells.map(cell => cell.textContent.trim()).join(' | ') : node.textContent;
    });
    return parseTextEndpoints(lines.length ? lines.join('\n') : root.textContent);
  }
    const document = ['openapi', 'apifox'].includes(format) ? parseYaml(text) : JSON.parse(text);
    if (format === 'postman') return parsePostman(document);
    if (document.apiCollection) return document.apiCollection.map(entry => { const api = entry.api ?? entry; return makeEndpoint({ method: api.method, path: api.path, name: api.name ?? api.summary, description: api.description, server: api.serverUrl ?? document.serverUrl }); }).filter(Boolean);
    return parseOpenApi(document);
  }
  async preview(user, input) {
    const buffer = this.decode(input.content, input.encoding ?? 'utf8');
    const format = detectFormat(input.format ?? 'auto', input.fileName ?? '', buffer);
    let endpoints;
    try { endpoints = this.parse(format, buffer); }
    catch (error) { throw new ApiError(400, 'IMPORT_PARSE_FAILED', `${format} 解析失败：${error.message}`); }
    assert(endpoints.length > 0, 400, 'IMPORT_NO_ENDPOINTS', '没有识别到可导入的接口，请检查文档格式和接口定义');
    const options = { createMissingBaseTypes: input.options?.createMissingBaseTypes !== false, onDuplicate: input.options?.onDuplicate ?? 'skip', importMode: input.options?.importMode ?? 'module', serviceId: input.options?.serviceId ?? 'service-legacy', moduleId: input.options?.moduleId ?? 'module-general', newServiceCode: text(input.options?.newServiceCode, 60), newServiceName: text(input.options?.newServiceName, 100), newModuleCode: text(input.options?.newModuleCode, 60), newModuleName: text(input.options?.newModuleName, 100) };
    const target = await this.resolveTarget(options);
    const items = [];
    for (const endpoint of endpoints) {
      const existing = await this.store.interfaceByCode(endpoint.code);
      const baseType = await this.store.baseDataValue('business_type', endpoint.resourceType);
      const risk = await this.store.baseDataValue('risk_level', endpoint.risk);
      const errors = []; const warnings = [];
      if (!baseType) {
        if (options.createMissingBaseTypes) warnings.push(`将自动创建业务类型 ${endpoint.resourceType}`);
        else errors.push(`业务类型 ${endpoint.resourceType} 未登记`);
      } else if (!baseType.active) errors.push(`业务类型 ${endpoint.resourceType} 已停用`);
      if (!risk) errors.push(`风险等级 ${endpoint.risk} 未登记`);
      if (endpoint.connector.type === 'http' && !this.config.legacy.allowedOrigins.includes(endpoint.connector.baseUrl ? new URL(endpoint.connector.baseUrl).origin : '') ) errors.push(`origin 未加入 allowlist：${endpoint.connector.baseUrl}`);
      if (existing) warnings.push(`接口编码已存在，将按“${options.onDuplicate}”策略处理`);
      items.push({ ...endpoint, duplicate: Boolean(existing), missingBaseType: !baseType, selected: options.importMode === 'service' ? !errors.length : !existing && !errors.length, errors, warnings });
    }
    const importId = id('import');
    this.sessions.set(importId, { userId: user.id, items, options, format, fileName: input.fileName, createdAt: now(), expiresAt: Date.now() + 10 * 60 * 1000 });
    return { importId, sourceFormat: format, fileName: input.fileName, options, target, items, summary: { total: items.length, selected: items.filter(item => item.selected).length, duplicates: items.filter(item => item.duplicate).length, missingBaseTypes: items.filter(item => item.missingBaseType).length, errors: items.filter(item => item.errors.length).length } };
  }
  async resolveTarget(options, upsertService = null, upsertModule = null) {
    let serviceId = options.serviceId;
    if (serviceId === 'new') {
      assert(options.newServiceCode && options.newServiceName, 400, 'IMPORT_SERVICE_REQUIRED', '按服务导入并创建新服务时，必须提供服务编码和名称');
      serviceId = `service-${options.newServiceCode}`;
      if (upsertService) { if (!await this.store.serviceById(serviceId)) await upsertService({ id: serviceId, code: options.newServiceCode, name: options.newServiceName, description: '由接口导入创建的服务', baseUrl: options.baseUrl ?? '' }); } else assert(!await this.store.serviceById(serviceId), 409, 'SERVICE_EXISTS', `服务编码已存在：${options.newServiceCode}`);
    } else {
      const service = await this.store.serviceById(serviceId);
      assert(service && service.status === 'active', 400, 'SERVICE_INVALID', '目标服务不存在或已停用，请先创建服务');
    }
    let moduleId = options.moduleId;
    if (options.importMode === 'service') moduleId = 'auto';
    if (options.importMode === 'module' && moduleId === 'new') {
      assert(options.newModuleCode && options.newModuleName, 400, 'IMPORT_MODULE_REQUIRED', '创建新模块时，必须提供模块编码和名称');
      const service = await this.store.serviceById(serviceId);
      moduleId = `module-${service.code}-${options.newModuleCode}`;
      if (upsertModule) { if (!await this.store.moduleById(moduleId)) await upsertModule({ id: moduleId, serviceId, code: options.newModuleCode, name: options.newModuleName, description: '由接口导入创建的模块' }); } else assert(!await this.store.moduleById(moduleId), 409, 'MODULE_EXISTS', `模块编码已存在：${options.newModuleCode}`);
    } else if (options.importMode === 'module') {
      const module = await this.store.moduleById(moduleId);
      assert(module && module.status === 'active' && module.service_id === serviceId, 400, 'MODULE_INVALID', '目标模块不存在、已停用或不属于目标服务');
    }
    const service = options.serviceId === 'new' ? { name: options.newServiceName } : await this.store.serviceById(serviceId);
    return { serviceId, moduleId, serviceName: service.name, moduleName: options.importMode === 'service' ? '按业务类型自动分模块' : options.moduleId === 'new' ? options.newModuleName : (await this.store.moduleById(moduleId))?.name };
  }
  async moduleForResource(serviceId, resourceType, upsertModule) {
    const existing = (await this.store.modules(serviceId)).find(module => module.code === resourceType);
    if (existing) { assert(existing.status === 'active', 400, 'MODULE_INVALID', `模块 ${resourceType} 已停用`); return existing.id; }
    return upsertModule({ serviceId, code: resourceType, name: `${resourceType} 模块`, description: '按服务导入时按业务类型自动创建' });
  }

  async commit(user, importId, selectedCodes, onDuplicate, upsertInterface, upsertBaseData, upsertService, upsertModule) {
    const session = this.sessions.get(importId);
    assert(session && session.userId === user.id && session.expiresAt > Date.now(), 400, 'IMPORT_SESSION_EXPIRED', '导入预览已过期，请重新解析');
    const strategy = onDuplicate ?? session.options.onDuplicate;
    assert(['skip', 'update', 'error'].includes(strategy), 400, 'IMPORT_DUPLICATE_STRATEGY', '重复接口处理策略不受支持');
    const selected = session.items.filter(item => selectedCodes?.length ? selectedCodes.includes(item.code) : item.selected);
    assert(selected.length, 400, 'IMPORT_NOTHING_SELECTED', '请至少选择一个可导入接口');
    for (const item of selected) {
      assert(!item.errors.length, 400, 'IMPORT_VALIDATION_FAILED', `${item.code}：${item.errors.join('；')}`);
      if (item.duplicate && strategy === 'error') throw new ApiError(409, 'IMPORT_DUPLICATE', `接口编码已存在：${item.code}`);
      if (item.missingBaseType && !session.options.createMissingBaseTypes) throw new ApiError(400, 'IMPORT_BASE_TYPE_MISSING', `业务类型未登记：${item.resourceType}`);
    }
    const results = [];
    const createdTypes = new Set();
    await this.store.transaction(async () => {
      const target = await this.resolveTarget(session.options, upsertService, upsertModule);
      for (const item of selected) {
        if (item.missingBaseType && !createdTypes.has(item.resourceType)) { createdTypes.add(item.resourceType); await upsertBaseData({ category: 'business_type', code: item.resourceType, name: `${item.resourceType} 信息`, description: '由接口导入自动创建', metadata: { recordEnabled: true } }, user.id); }
        if (item.duplicate && strategy === 'skip') { results.push({ code: item.code, status: 'skipped' }); continue; }
        const moduleId = session.options.importMode === 'service' ? await this.moduleForResource(target.serviceId, item.resourceType, upsertModule) : target.moduleId;
        const saved = await upsertInterface({ ...item, enabled: true, serviceId: target.serviceId, moduleId }, user.id);
        results.push({ code: item.code, status: item.duplicate ? 'updated' : 'imported', item: saved });
      }
      await this.store.audit({ requestId: id('req'), actorId: user.id, interfaceCode: 'interface.import', action: 'import', decision: 'ALLOW', reason: 'INTERFACES_IMPORTED', details: { importId, format: session.format, results: results.map(item => ({ code: item.code, status: item.status })) } });
    });
    this.sessions.delete(importId);
    return { results, summary: { imported: results.filter(item => item.status === 'imported').length, updated: results.filter(item => item.status === 'updated').length, skipped: results.filter(item => item.status === 'skipped').length }, permissionRequired: true };
  }
}
