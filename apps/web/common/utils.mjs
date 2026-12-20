import { createHash, randomUUID, scryptSync, timingSafeEqual } from 'node:crypto';

export const now = () => new Date().toISOString();
export const id = (prefix = 'mb') => `${prefix}_${randomUUID().replaceAll('-', '').slice(0, 20)}`;
export const clone = (value) => structuredClone(value);
export const asArray = (value) => Array.isArray(value) ? value : [];
export const json = (value, fallback = {}) => {
  if (value == null) return fallback;
  if (typeof value !== 'string') return value;
  try { return JSON.parse(value); } catch { return fallback; }
};
export const safeJson = (value) => JSON.stringify(value ?? null);
export const text = (value, max = 2000) => String(value ?? '').trim().slice(0, max);
export const sha256 = (value) => createHash('sha256').update(String(value)).digest('hex');

export class ApiError extends Error {
  constructor(status, code, message, details = undefined) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.code = code;
    this.details = details;
  }
}

export function assert(condition, status, code, message, details) {
  if (!condition) throw new ApiError(status, code, message, details);
}

export function hashPassword(password, salt = randomUUID()) {
  const derived = scryptSync(String(password), salt, 32).toString('hex');
  return `scrypt:${salt}:${derived}`;
}

export function verifyPassword(password, encoded) {
  try {
    const [scheme, salt, expected] = String(encoded).split(':');
    if (scheme !== 'scrypt' || !salt || !expected) return false;
    const actual = scryptSync(String(password), salt, 32);
    const target = Buffer.from(expected, 'hex');
    return target.length === actual.length && timingSafeEqual(actual, target);
  } catch { return false; }
}

export function publicUser(user) {
  if (!user) return null;
  return {
    id: user.id,
    username: user.username,
    displayName: user.display_name ?? user.displayName,
    departmentId: user.department_id ?? user.departmentId,
    role: user.role,
    tenantId: user.tenant_id ?? user.tenantId,
    active: Boolean(user.active),
    authEpoch: Number(user.auth_epoch ?? user.authEpoch ?? 1),
  };
}

export function publicAgent(agent) {
  if (!agent) return null;
  return {
    id: agent.id,
    name: agent.name,
    role: agent.role,
    description: agent.description,
    departmentId: agent.department_id ?? agent.departmentId,
    ownerUserId: agent.owner_user_id ?? agent.ownerUserId,
    tenantId: agent.tenant_id ?? agent.tenantId,
    status: agent.status,
    version: Number(agent.version ?? 1),
    config: json(agent.config_json ?? agent.config, {}),
    createdAt: agent.created_at ?? agent.createdAt,
    updatedAt: agent.updated_at ?? agent.updatedAt,
  };
}

export function publicPermission(rule) {
  return {
    id: rule.id,
    interfaceCode: rule.interface_code ?? rule.interfaceCode,
    subjectType: rule.subject_type ?? rule.subjectType,
    subjectId: rule.subject_id ?? rule.subjectId,
    effect: rule.effect,
    recordScope: rule.record_scope ?? rule.recordScope ?? 'own',
    fields: json(rule.fields_json ?? rule.fields, []),
    customScope: json(rule.custom_scope_json ?? rule.customScope, null),
    createdBy: rule.created_by ?? rule.createdBy,
    createdAt: rule.created_at ?? rule.createdAt,
  };
}

export function publicBaseData(item) {
  return {
    id: item.id,
    category: item.category,
    code: item.code,
    name: item.name,
    description: item.description,
    sortOrder: Number(item.sort_order ?? 100),
    active: Boolean(item.active),
    builtIn: Boolean(item.built_in),
    metadata: json(item.metadata_json ?? item.metadata, {}),
    updatedAt: item.updated_at ?? item.updatedAt,
  };
}
export function publicInterface(item) {
  return {
    id: item.id,
    code: item.code,
    name: item.name,
    resourceType: item.resource_type ?? item.resourceType,
    serviceId: item.service_id ?? item.serviceId ?? null,
    moduleId: item.module_id ?? item.moduleId ?? null,
    action: item.action,
    method: item.method,
    path: item.path,
    risk: item.risk,
    enabled: Boolean(item.enabled),
    fields: json(item.fields_json ?? item.fields, []),
    requestSchema: json(item.request_schema_json ?? item.requestSchema, {}),
    responseSchema: json(item.response_schema_json ?? item.responseSchema, {}),
    entity: item.entity,
    operation: item.operation,
    requestMapping: json(item.request_mapping_json ?? item.requestMapping, {}),
    responseMapping: json(item.response_mapping_json ?? item.responseMapping, {}),
    matchStrategy: item.match_strategy ?? item.matchStrategy ?? 'first',
    integrationEnabled: Boolean(item.integration_enabled ?? item.integrationEnabled),
    connector: redact(json(item.connector_json ?? item.connector, { type: 'internal' })),
    updatedAt: item.updated_at ?? item.updatedAt,
  };
}

export function publicRecord(record) {
  if (!record) return null;
  return {
    id: record.id,
    resourceType: record.resource_type ?? record.resourceType,
    title: record.title,
    content: record.content,
    departmentId: record.department_id ?? record.departmentId,
    status: record.status,
    owner: record.owner,
    version: Number(record.version ?? 1),
    createdBy: record.created_by ?? record.createdBy,
    createdAt: record.created_at ?? record.createdAt,
    updatedAt: record.updated_at ?? record.updatedAt,
    deletedAt: record.deleted_at ?? record.deletedAt ?? null,
    ...(record.score !== undefined ? { score: record.score } : {}),
  };
}

export function mergeDeep(base, patch) {
  const output = clone(base);
  for (const [key, value] of Object.entries(patch ?? {})) {
    if (value && typeof value === 'object' && !Array.isArray(value) && output[key] && typeof output[key] === 'object' && !Array.isArray(output[key])) {
      output[key] = mergeDeep(output[key], value);
    } else {
      output[key] = clone(value);
    }
  }
  return output;
}

export function interpolateEnv(value) {
  if (typeof value === 'string') {
    const exact = value.match(/^\$\{([A-Z0-9_]+)(?::-(.*))?\}$/i);
    if (exact) return process.env[exact[1]] ?? exact[2] ?? '';
    return value.replace(/\$\{([A-Z0-9_]+)(?::-([^}]*))?\}/gi, (_, key, fallback) => process.env[key] ?? fallback ?? '');
  }
  if (Array.isArray(value)) return value.map(interpolateEnv);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([key, child]) => [key, interpolateEnv(child)]));
  }
  return value;
}

export function redact(value) {
  const secretKey = /password|secret|api[-_]?key|access[-_]?key|token|credential|authorization|proxy-authorization|cookie|set-cookie/i;
  const visit = (input) => {
    if (Array.isArray(input)) return input.map(visit);
    if (input && typeof input === 'object') {
      return Object.fromEntries(Object.entries(input).map(([key, child]) => [key, secretKey.test(key) ? (child ? '••••••••' : '') : visit(child)]));
    }
    return input;
  };
  return visit(value);
}

export function paginateItems(items, page = 1, pageSize = 12) {
  const size = Math.min(100, Math.max(1, Number(pageSize) || 12)); const total = items.length; const pageCount = Math.max(1, Math.ceil(total / size)); const current = Math.min(Math.max(1, Number(page) || 1), pageCount);
  return { items: items.slice((current - 1) * size, current * size), total, page: current, pageSize: size, pageCount };
}

export function parseCookies(header = '') {
  return Object.fromEntries(header.split(';').map(part => part.trim().split('=')).filter(parts => parts.length === 2));
}

export function errorPayload(error, requestId) {
  const status = error instanceof ApiError ? error.status : 500;
  return {
    ok: false,
    error: {
      code: error.code ?? 'INTERNAL_ERROR',
      message: status === 500 ? '服务内部错误，请查看服务日志' : error.message,
      details: error.details,
      requestId,
    },
  };
}
