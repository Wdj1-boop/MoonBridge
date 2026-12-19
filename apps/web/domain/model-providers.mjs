import { createCipheriv, createDecipheriv, createHash, randomBytes } from 'node:crypto';
import { ApiError, assert, id, json, now, redact, safeJson, text } from '../common/utils.mjs';
import { OpenAICompatibleAgentModel } from '../infrastructure/middleware.mjs';

const PROVIDER_TYPES = ['openai-compatible', 'ollama', 'deepseek', 'qwen', 'doubao', 'azure-openai', 'custom'];

export class ModelProviderService {
  constructor(store, config = {}) {
    this.store = store;
    const secret = config.security?.configEncryptionKey ?? process.env.MODEL_CONFIG_ENCRYPTION_KEY ?? 'moonbridge-local-demo-key-change-in-production';
    this.key = createHash('sha256').update(secret).digest();
    this.config = config;
    this.cache = [];
  }
  encrypt(value) {
    const iv = randomBytes(12); const cipher = createCipheriv('aes-256-gcm', this.key, iv);
    const encrypted = Buffer.concat([cipher.update(String(value), 'utf8'), cipher.final()]);
    return `v1:${iv.toString('base64url')}:${cipher.getAuthTag().toString('base64url')}:${encrypted.toString('base64url')}`;
  }
  decrypt(value) {
    const [, iv, tag, encrypted] = value.split(':');
    const decipher = createDecipheriv('aes-256-gcm', this.key, Buffer.from(iv, 'base64url'));
    decipher.setAuthTag(Buffer.from(tag, 'base64url'));
    return Buffer.concat([decipher.update(Buffer.from(encrypted, 'base64url')), decipher.final()]).toString('utf8');
  }
  publicProvider(row) {
    return {
      id: row.id, name: row.name, providerType: row.provider_type, baseUrl: row.base_url,
      defaultModel: row.default_model, allowedModels: json(row.allowed_models_json, []), availableModels: json(row.available_models_json, []),
      settings: redact(json(row.settings_json, {})), status: row.status, isDefault: Boolean(row.is_default),
      apiKeyConfigured: Boolean(row.api_key_encrypted), healthStatus: row.health_status ?? 'unknown', healthError: row.health_error,
      healthAt: row.health_at, updatedAt: row.updated_at,
    };
  }
  async list(includeInactive = true) { const items = (await this.store.modelProviders()).filter(row => includeInactive || row.status === 'active').map(row => this.publicProvider(row)); this.cache = items; return items; }
  listSync() { return this.cache; }
  async ensureConfiguredProvider(config) {
    if (!config || config.provider !== 'openai-compatible') { await this.list(false); return; }
    if (await this.store.modelProvider('provider-default')) { await this.list(false); return; }
    const hasDefault = (await this.store.modelProviders()).some(row => row.is_default);
    await this.store.upsert('model_providers', {
      id: 'provider-default', tenant_id: 'default', name: '默认模型供应商', provider_type: 'custom', base_url: config.baseUrl,
      api_key_encrypted: this.encrypt(config.apiKey), default_model: config.model,
      allowed_models_json: safeJson(String(config.allowedModels ?? config.model).split(',').map(value => value.trim()).filter(Boolean)),
      available_models_json: safeJson([]), settings_json: safeJson({ modelDiscovery: config.modelDiscovery !== false, timeoutMillis: config.timeoutMillis ?? 60000, allowRemoteContent: config.allowRemoteContent === true }),
      status: 'active', is_default: hasDefault ? 0 : 1, health_status: 'unknown', health_error: null, health_at: null, created_at: now(), updated_at: now(),
    });
    await this.list(false);
  }
  normalizeBaseUrl(value) {
    let baseUrl;
    try { baseUrl = new URL(value); } catch { throw new ApiError(400, 'SCHEMA_INVALID', 'baseUrl 必须是有效的 HTTP/HTTPS 地址'); }
    assert(['http:', 'https:'].includes(baseUrl.protocol), 400, 'SCHEMA_INVALID', 'baseUrl 必须是 HTTP/HTTPS');
    return baseUrl.toString().replace(/\/$/, '');
  }
  async create(input) {
    assert(PROVIDER_TYPES.includes(input.providerType), 400, 'MODEL_PROVIDER_INVALID', '模型供应商类型不受支持');
    assert(text(input.name, 100), 400, 'SCHEMA_INVALID', '供应商名称不能为空');
    const baseUrl = this.normalizeBaseUrl(input.baseUrl);
    assert(text(input.defaultModel, 190), 400, 'SCHEMA_INVALID', '默认模型不能为空');
    assert(input.apiKey, 400, 'API_KEY_REQUIRED', '新供应商必须配置 API Key');
    const providerId = input.id ?? id('provider');
    assert(!await this.store.modelProvider(providerId), 409, 'MODEL_PROVIDER_EXISTS', '供应商 ID 已存在');
    const timestamp = now();
    await this.store.upsert('model_providers', {
      id: providerId, tenant_id: 'default', name: text(input.name, 100), provider_type: input.providerType,
      base_url: baseUrl, api_key_encrypted: this.encrypt(input.apiKey),
      default_model: text(input.defaultModel, 190), allowed_models_json: safeJson(this.modelList(input.allowedModels)),
      available_models_json: safeJson(this.modelList(input.availableModels)), settings_json: safeJson(input.settings ?? {}), status: input.status === 'disabled' ? 'disabled' : 'active',
      is_default: input.isDefault ? 1 : 0, health_status: 'unknown', health_error: null, health_at: null,
      created_at: timestamp, updated_at: timestamp,
    });
    if (input.isDefault) await this.setDefault(providerId);
    await this.list(false);
    return this.publicProvider(await this.store.modelProvider(providerId));
  }
  modelList(value) { return (Array.isArray(value) ? value : String(value ?? '').split(',')).map(item => String(item).trim()).filter(Boolean); }
  async update(providerId, input) {
    const current = await this.store.modelProvider(providerId); assert(current, 404, 'MODEL_PROVIDER_NOT_FOUND', '模型供应商不存在');
    const baseUrl = this.normalizeBaseUrl(input.baseUrl ?? current.base_url);
    const timestamp = now();
    await this.store.upsert('model_providers', {
      id: providerId, tenant_id: 'default', name: text(input.name ?? current.name, 100), provider_type: input.providerType ?? current.provider_type,
      base_url: baseUrl, api_key_encrypted: input.apiKey ? this.encrypt(input.apiKey) : current.api_key_encrypted,
      default_model: text(input.defaultModel ?? current.default_model, 190),
      allowed_models_json: safeJson(input.allowedModels === undefined ? json(current.allowed_models_json, []) : this.modelList(input.allowedModels)),
      available_models_json: input.availableModels === undefined ? current.available_models_json : safeJson(this.modelList(input.availableModels)),
      settings_json: safeJson(input.settings ?? json(current.settings_json, {})), status: input.status ?? current.status,
      is_default: input.isDefault === undefined ? current.is_default : (input.isDefault ? 1 : 0), health_status: current.health_status,
      health_error: current.health_error, health_at: current.health_at, created_at: current.created_at, updated_at: timestamp,
    });
    if (input.isDefault) await this.setDefault(providerId);
    await this.list(false);
    return this.publicProvider(await this.store.modelProvider(providerId));
  }
  async setDefault(providerId) {
    const target = await this.store.modelProvider(providerId); assert(target && target.status === 'active', 400, 'MODEL_PROVIDER_INVALID', '默认供应商必须处于启用状态');
    await this.store.transaction(async () => {
      await this.store.execute('UPDATE model_providers SET is_default=0');
      await this.store.execute('UPDATE model_providers SET is_default=1, updated_at=? WHERE id=?', [now(), providerId]);
    });
    await this.list(false);
    return this.publicProvider(await this.store.modelProvider(providerId));
  }
  async remove(providerId) {
    const current = await this.store.modelProvider(providerId); assert(current, 404, 'MODEL_PROVIDER_NOT_FOUND', '模型供应商不存在');
    assert(!current.is_default, 409, 'MODEL_PROVIDER_DEFAULT', '默认供应商不可删除，请先切换默认供应商或改为停用');
    const used = (await this.store.agents()).filter(agent => agent.status !== 'deleted').some(agent => String(agent.config_json).includes(`\"providerId\":\"${providerId}\"`) || String(agent.config_json).includes(providerId));
    assert(!used, 409, 'MODEL_PROVIDER_IN_USE', '该供应商仍被 Agent 使用，不能删除');
    await this.store.execute('DELETE FROM model_providers WHERE id=?', [providerId]);
    await this.list(false);
    return { deleted: true };
  }
  async discover(input) {
    const current = input.providerId ? await this.store.modelProvider(input.providerId) : null;
    if (input.providerId) assert(current, 404, 'MODEL_PROVIDER_NOT_FOUND', '模型供应商不存在');
    const providerType = input.providerType ?? current?.provider_type ?? 'custom';
    assert(PROVIDER_TYPES.includes(providerType), 400, 'MODEL_PROVIDER_INVALID', '模型供应商类型不受支持');
    const baseUrl = this.normalizeBaseUrl(input.baseUrl ?? current?.base_url);
    const apiKey = input.apiKey || (current?.api_key_encrypted ? this.decrypt(current.api_key_encrypted) : '');
    assert(apiKey || providerType === 'ollama', 400, 'API_KEY_REQUIRED', '获取模型目录前必须配置 API Key');
    const settings = input.settings ?? json(current?.settings_json, {});
    const client = new OpenAICompatibleAgentModel({ baseUrl, apiKey, model: '', allowedModels: '', modelDiscovery: true, timeoutMillis: settings.timeoutMillis ?? 60000, settings });
    try {
      const models = await client.listModels(false);
      return { models, baseUrl, fetchedAt: now() };
    } catch (error) {
      throw new ApiError(502, 'MODEL_PROVIDER_DISCOVERY_FAILED', `模型目录获取失败：${error.message}`);
    }
  }
  clientFor(row) {
    const settings = json(row.settings_json, {});
    return new OpenAICompatibleAgentModel({ baseUrl: row.base_url, apiKey: this.decrypt(row.api_key_encrypted), model: row.default_model,
      allowedModels: json(row.allowed_models_json, []).join(','), modelDiscovery: settings.modelDiscovery !== false,
      timeoutMillis: settings.timeoutMillis ?? 60000, allowRemoteContent: settings.allowRemoteContent === true, settings });
  }
  async clientById(providerId) {
    const row = await this.store.modelProvider(providerId); assert(row && row.status === 'active', 400, 'MODEL_PROVIDER_UNAVAILABLE', '模型供应商不存在或已停用');
    return { client: this.clientFor(row), provider: this.publicProvider(row) };
  }
  async defaultClient() {
    const rows = await this.store.modelProviders(); const row = rows.find(item => item.is_default && item.status === 'active') ?? rows.find(item => item.status === 'active');
    return row ? this.clientById(row.id) : null;
  }
  async test(providerId) {
    const { client, provider } = await this.clientById(providerId);
    const timestamp = now();
    try {
      const models = await client.listModels(false);
      await this.store.execute('UPDATE model_providers SET available_models_json=?, health_status=?, health_error=NULL, health_at=?, updated_at=? WHERE id=?', [safeJson(models), 'ready', timestamp, timestamp, providerId]);
    } catch (error) {
      await this.store.execute('UPDATE model_providers SET health_status=?, health_error=?, health_at=?, updated_at=? WHERE id=?', ['error', error.message, timestamp, timestamp, providerId]);
      throw new ApiError(502, 'MODEL_PROVIDER_UNHEALTHY', `连接测试失败：${error.message}`);
    }
    return this.publicProvider(await this.store.modelProvider(providerId));
  }
}
