import { ApiError } from '../../common/utils.mjs';

export function valueAt(root, path) {
  if (!path || path === '$') return root;
  return String(path).replace(/^\$\.?/, '').split('.').filter(Boolean).reduce((value, key) => value?.[key], root);
}

export function resolveTemplates(value, context) {
  if (typeof value === 'string') {
    const exact = value.match(/^\{\{([^}]+)\}\}$/);
    if (exact) return valueAt(context, exact[1].trim());
    return value.replace(/\{\{([^}]+)\}\}/g, (_match, path) => {
      const resolved = valueAt(context, path.trim());
      return resolved == null ? '' : String(resolved);
    });
  }
  if (Array.isArray(value)) return value.map(item => resolveTemplates(item, context));
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, resolveTemplates(item, context)]));
  return value;
}

export function normalizeResponse(output, mapping = {}) {
  let items = valueAt(output, mapping.itemsPath ?? 'data.items');
  if (!Array.isArray(items)) items = Array.isArray(output) ? output : items == null ? [] : [items];
  const fields = mapping.fields ?? {};
  const normalized = items.filter(item => item && typeof item === 'object').map(item => {
    if (!Object.keys(fields).length) return { ...item };
    const row = {};
    for (const [target, source] of Object.entries(fields)) row[target] = typeof source === 'string' ? valueAt(item, source) : source;
    return row;
  });
  return { items: normalized, total: normalized.length, selected: null };
}

function names(row) {
  return [row.name, row.customerName, row.title, ...(Array.isArray(row.aliases) ? row.aliases : [])].filter(Boolean).map(value => String(value).trim().toLowerCase());
}

export function selectEntity(normalized, strategy = 'first', goal = {}) {
  if (!normalized.items.length) throw new ApiError(404, 'INTEGRATION_EMPTY_RESULT', '未查询到符合条件的客户，请核对名称或调整查询条件', { matchStrategy: strategy });
  if (normalized.items.length === 1) return { ...normalized, selected: normalized.items[0], match: { strategy, exact: true } };
  if (strategy === 'first') return { ...normalized, selected: normalized.items[0], match: { strategy, ambiguous: true } };
  const expected = String(goal.customerName ?? '').trim().toLowerCase();
  const exact = normalized.items.filter(row => names(row).includes(expected));
  if (exact.length === 1) return { ...normalized, selected: exact[0], match: { strategy: 'exact', exact: true, candidates: normalized.items.length } };
  if (exact.length > 1) throw new ApiError(409, 'INTEGRATION_AMBIGUOUS_RESULT', '客户名称匹配到多条同名记录，请补充客户编码或更精确的名称', { candidates: exact.map(row => ({ id: row.id ?? row.customerId, name: row.name ?? row.customerName })) });
  if (strategy === 'unique') {
    const fuzzy = normalized.items.filter(row => names(row).some(name => name.includes(expected) || expected.includes(name)));
    if (fuzzy.length === 1) return { ...normalized, selected: fuzzy[0], match: { strategy: 'unique', exact: false, candidates: normalized.items.length } };
  }
  throw new ApiError(409, 'INTEGRATION_AMBIGUOUS_RESULT', `客户“${goal.customerName}”匹配到 ${normalized.items.length} 条记录，请补充客户编码或完整名称`, { candidates: normalized.items.slice(0, 10).map(row => ({ id: row.id ?? row.customerId, name: row.name ?? row.customerName })) });
}

export function sanitizeEvidence(value, key = '') {
  if (/password|passwd|token|secret|authorization|api[-_]?key|credential/i.test(key)) return '[REDACTED]';
  if (typeof value === 'string') return value.slice(0, 5000);
  if (Array.isArray(value)) return value.slice(0, 100).map(item => sanitizeEvidence(item));
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).slice(0, 150).map(([name, item]) => [name, sanitizeEvidence(item, name)]));
  return value;
}
