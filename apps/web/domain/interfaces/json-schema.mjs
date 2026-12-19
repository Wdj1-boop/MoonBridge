import { ApiError, json } from '../../common/utils.mjs';

export function normalizeJsonSchema(value, fallback = {}) {
  const schema = json(value, fallback); if (schema == null || Array.isArray(schema) || typeof schema !== 'object') throw new ApiError(400, 'SCHEMA_INVALID', 'JSON Schema 必须是对象');
  if (schema.type && !['object', 'array', 'string', 'number', 'integer', 'boolean', 'null'].includes(schema.type)) throw new ApiError(400, 'SCHEMA_INVALID', `不支持的 Schema 类型：${schema.type}`);
  if (schema.required && (!Array.isArray(schema.required) || schema.required.some(item => typeof item !== 'string'))) throw new ApiError(400, 'SCHEMA_INVALID', 'required 必须是字符串数组');
  return schema;
}
const typeOf = value => value === null ? 'null' : Array.isArray(value) ? 'array' : typeof value;
export function validateJsonSchema(value, schema, path = '$') {
  if (!schema || typeof schema !== 'object' || !Object.keys(schema).length) return;
  if (schema.type) {
    const actual = typeOf(value); const expected = schema.type === 'number' && actual === 'integer' ? 'number' : schema.type;
    if (actual !== expected && !(schema.type === 'number' && actual === 'integer') && !(schema.type === 'integer' && actual === 'number' && Number.isInteger(value))) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 类型应为 ${schema.type}，实际为 ${actual}`, { path, expected: schema.type, actual });
  }
  if (schema.enum && !schema.enum.some(item => JSON.stringify(item) === JSON.stringify(value))) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 不在允许的枚举值范围内`, { path, allowed: schema.enum });
  if (typeof value === 'string') {
    if (schema.minLength !== undefined && value.length < schema.minLength) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 长度不能小于 ${schema.minLength}`, { path });
    if (schema.maxLength !== undefined && value.length > schema.maxLength) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 长度不能超过 ${schema.maxLength}`, { path });
    if (schema.pattern && !(new RegExp(schema.pattern).test(value))) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 不符合格式要求`, { path, pattern: schema.pattern });
  }
  if (typeof value === 'number') {
    if (schema.minimum !== undefined && value < schema.minimum) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 不能小于 ${schema.minimum}`, { path });
    if (schema.maximum !== undefined && value > schema.maximum) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 不能大于 ${schema.maximum}`, { path });
  }
  if (Array.isArray(value)) {
    if (schema.minItems !== undefined && value.length < schema.minItems) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 数组长度不能小于 ${schema.minItems}`, { path });
    if (schema.maxItems !== undefined && value.length > schema.maxItems) throw new ApiError(400, 'SCHEMA_INVALID', `${path} 数组长度不能超过 ${schema.maxItems}`, { path });
    if (schema.items) for (let index = 0; index < value.length; index++) validateJsonSchema(value[index], schema.items, `${path}[${index}]`);
  }
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    for (const required of schema.required ?? []) if (value[required] === undefined || value[required] === null || value[required] === '') throw new ApiError(400, 'SCHEMA_INVALID', `${path}.${required} 为必填项`, { path: `${path}.${required}` });
    if (schema.additionalProperties === false && schema.properties) for (const key of Object.keys(value)) if (!Object.hasOwn(schema.properties, key)) throw new ApiError(400, 'SCHEMA_INVALID', `${path}.${key} 不在请求格式允许范围内`, { path: `${path}.${key}` });
    for (const [key, definition] of Object.entries(schema.properties ?? {})) if (value[key] !== undefined) validateJsonSchema(value[key], definition, `${path}.${key}`);
  }
}
export function validateResponseSchema(value, schema) {
  try { if (Array.isArray(value) && schema?.type !== 'array') for (const item of value) validateJsonSchema(item, schema); else validateJsonSchema(value, schema); } catch (error) { throw new ApiError(502, 'RESPONSE_SCHEMA_INVALID', `老系统响应不符合登记格式：${error.message}`, error.details); }
}
