import fs from 'node:fs';
import path from 'node:path';
import { ApiError, assert, mergeDeep, redact } from '../../common/utils.mjs';
import { validateConfig } from '../../config/loader.mjs';

const field = (type, label, options = {}) => ({ type, label, ...options });
export const MIDDLEWARE_CONFIG_SCHEMAS = {
  database: { label: '数据库', fields: { provider: field('select', 'Provider', { options: ['sqlite', 'postgres', 'mysql'] }), file: field('text', 'SQLite 文件'), fallback: field('select', '回退 Provider', { options: ['sqlite', 'postgres', 'mysql'] }), host: field('text', '主机'), port: field('number', '端口'), database: field('text', '数据库名'), user: field('text', '用户名'), password: field('secret', '密码'), ssl: field('boolean', '启用 SSL'), connectionTimeoutMillis: field('number', '连接超时（毫秒）') } },
  cache: { label: '缓存', fields: { provider: field('select', 'Provider', { options: ['memory', 'redis'] }), fallback: field('select', '回退 Provider', { options: ['memory', 'redis'] }), url: field('text', 'Redis URL'), prefix: field('text', 'Key 前缀'), connectionTimeoutMillis: field('number', '连接超时（毫秒）') } },
  vectorModel: { label: '向量模型', fields: { provider: field('select', 'Provider', { options: ['local', 'openai-compatible'] }), fallback: field('select', '回退 Provider', { options: ['local', 'openai-compatible'] }), model: field('text', '模型'), dimension: field('number', '向量维度'), baseUrl: field('text', 'API Base URL'), apiKey: field('secret', 'API Key'), timeoutMillis: field('number', '超时（毫秒）') } },
  agentModel: { label: 'Agent 模型', fields: { provider: field('select', 'Provider', { options: ['deterministic', 'openai-compatible'] }), fallback: field('select', '回退 Provider', { options: ['deterministic', 'openai-compatible'] }), model: field('text', '模型'), baseUrl: field('text', 'API Base URL'), apiKey: field('secret', 'API Key'), timeoutMillis: field('number', '超时（毫秒）'), allowRemoteContent: field('boolean', '允许远程内容'), allowedModels: field('text', '允许的模型（逗号分隔）'), modelDiscovery: field('boolean', '启用模型发现') } },
  vectorStore: { label: '向量库', fields: { provider: field('select', 'Provider', { options: ['sqlite', 'qdrant'] }), fallback: field('select', '回退 Provider', { options: ['sqlite', 'qdrant'] }), url: field('text', 'Qdrant URL'), apiKey: field('secret', 'API Key'), collection: field('text', 'Collection'), timeoutMillis: field('number', '超时（毫秒）') } },
  objectStore: { label: '对象存储', fields: { provider: field('select', 'Provider', { options: ['local', 'minio'] }), fallback: field('select', '回退 Provider', { options: ['local', 'minio'] }), directory: field('text', '本地目录'), endPoint: field('text', 'MinIO Endpoint'), port: field('number', '端口'), useSSL: field('boolean', '启用 SSL'), accessKey: field('secret', 'Access Key'), secretKey: field('secret', 'Secret Key'), bucket: field('text', 'Bucket') } },
  queue: { label: '消息队列', fields: { provider: field('select', 'Provider', { options: ['local', 'rabbitmq'] }), fallback: field('select', '回退 Provider', { options: ['local', 'rabbitmq'] }), url: field('text', 'RabbitMQ URL'), exchange: field('text', 'Exchange'), routingKey: field('text', 'Routing Key'), connectionTimeoutMillis: field('number', '连接超时（毫秒）') } },
  registry: { label: '配置中心', fields: { provider: field('select', 'Provider', { options: ['static', 'nacos'] }), fallback: field('select', '回退 Provider', { options: ['static', 'nacos'] }), serverAddr: field('text', 'Nacos 地址'), namespace: field('text', 'Namespace'), group: field('text', 'Group'), dataId: field('text', 'Data ID'), username: field('text', '用户名'), password: field('secret', '密码'), refreshIntervalMs: field('number', '刷新间隔（毫秒）'), timeoutMillis: field('number', '超时（毫秒）') } },
};

export class RuntimeConfigService {
  constructor(config, localConfigFile) { this.config = config; this.localConfigFile = localConfigFile; this.pending = new Set(); }
  read() {
    if (!fs.existsSync(this.localConfigFile)) return {};
    const value = JSON.parse(fs.readFileSync(this.localConfigFile, 'utf8'));
    assert(value && typeof value === 'object' && !Array.isArray(value), 500, 'LOCAL_CONFIG_INVALID', '本地配置必须是 JSON 对象'); return value;
  }
  write(overrides) {
    fs.mkdirSync(path.dirname(this.localConfigFile), { recursive: true }); const temporary = `${this.localConfigFile}.${process.pid}.tmp`;
    fs.writeFileSync(temporary, `${JSON.stringify(overrides, null, 2)}\n`, { encoding: 'utf8', mode: 0o600 });
    try { fs.renameSync(temporary, this.localConfigFile); } finally { if (fs.existsSync(temporary)) fs.rmSync(temporary); }
  }
  definition(section) { const definition = MIDDLEWARE_CONFIG_SCHEMAS[section]; assert(definition, 400, 'MIDDLEWARE_SECTION_INVALID', '不支持修改该配置分组'); return definition; }
  normalize(section, input) {
    const definition = this.definition(section); assert(input && typeof input === 'object' && !Array.isArray(input), 400, 'CONFIG_INVALID', '配置内容必须是对象');
    const patch = {};
    for (const [key, value] of Object.entries(input)) {
      const fieldDefinition = definition.fields[key]; assert(fieldDefinition, 400, 'CONFIG_FIELD_INVALID', `${section}.${key} 不在允许修改的字段范围内`);
      if (fieldDefinition.type === 'secret' && (!value || value === '••••••••')) continue;
      if (fieldDefinition.type === 'boolean') { assert(value === true || value === false || value === 'true' || value === 'false', 400, 'CONFIG_INVALID', `${section}.${key} 必须是布尔值`); patch[key] = value === true || value === 'true'; }
      else if (fieldDefinition.type === 'number') { const number = Number(value); assert(Number.isFinite(number), 400, 'CONFIG_INVALID', `${section}.${key} 必须是数字`); patch[key] = number; }
      else if (fieldDefinition.type === 'select') { assert(fieldDefinition.options.includes(value), 400, 'CONFIG_INVALID', `${section}.${key} 不是受支持的 Provider`); patch[key] = value; }
      else patch[key] = fieldDefinition.type === 'secret' ? String(value) : String(value ?? '').trim();
    }
    assert(Object.keys(patch).length, 400, 'CONFIG_EMPTY', '没有可保存的配置变更；留空的敏感字段会保持原值'); return patch;
  }
  update(section, input) {
    const patch = this.normalize(section, input); const candidate = mergeDeep(this.config[section], patch);
    try { validateConfig(structuredClone({ ...this.config, [section]: candidate })); } catch (error) { if (error.code === 'CONFIG_INVALID') throw new ApiError(400, 'CONFIG_INVALID', error.message); throw error; }
    const overrides = this.read(); overrides[section] = mergeDeep(overrides[section] ?? {}, patch); this.write(overrides); this.pending.add(section);
    return { saved: true, section, restartRequired: true, overridden: true, config: redact(candidate) };
  }
  remove(section) {
    this.definition(section); const overrides = this.read(); const deleted = Object.hasOwn(overrides, section); delete overrides[section]; this.write(overrides); this.pending.add(section);
    return { deleted, section, restoredToBase: true, restartRequired: true, message: deleted ? '本地覆盖已删除，重启后恢复基础配置' : '当前没有本地覆盖，仍使用基础配置' };
  }
  status() { const overrides = this.read(); return { localConfigFile: 'config/app.local.json', overrides: Object.keys(overrides).filter(key => MIDDLEWARE_CONFIG_SCHEMAS[key]), pendingRestart: [...this.pending], lifecycle: 'restart-required' }; }
}
