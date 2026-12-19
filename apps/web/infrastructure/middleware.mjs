import fs from 'node:fs';
import path from 'node:path';
import { EventEmitter } from 'node:events';
import { createHash } from 'node:crypto';
import { resolveProjectFile } from '../config/loader.mjs';
import { id, json, now, safeJson, sha256 } from '../common/utils.mjs';

class LocalCache {
  constructor() { this.values = new Map(); }
  async init() {}
  async get(key) { const item = this.values.get(key); if (!item) return null; if (item.expires < Date.now()) { this.values.delete(key); return null; } return item.value; }
  async set(key, value, ttl = 60) { this.values.set(key, { value, expires: Date.now() + ttl * 1000 }); }
  async del(key) { this.values.delete(key); }
  async health() { return { keys: this.values.size }; }
  async close() { this.values.clear(); }
}
class RedisCache {
  constructor(config) { this.config = config; }
  async init() {
    let redis; try { redis = await import('redis'); } catch { throw new Error('Redis provider 需要安装可选依赖：npm install redis'); }
    this.client = redis.createClient({ url: this.config.url, socket: { connectTimeout: this.config.connectionTimeoutMillis, reconnectStrategy: false } });
    this.client.on('error', () => {});
    await this.client.connect();
  }
  key(key) { return `${this.config.prefix}${key}`; }
  async get(key) { const value = await this.client.get(this.key(key)); return value ? json(value, null) : null; }
  async set(key, value, ttl = 60) { await this.client.set(this.key(key), safeJson(value), { EX: ttl }); }
  async del(key) { await this.client.del(this.key(key)); }
  async health() { return { pong: await this.client.ping() }; }
  async close() { await this.client?.quit(); }
}

class LocalObjects {
  constructor(config) { this.directory = resolveProjectFile(config.directory); }
  async init() { fs.mkdirSync(this.directory, { recursive: true }); }
  file(key) {
    if (!/^[a-zA-Z0-9_./-]+$/.test(key) || key.includes('..')) throw new Error('非法对象键');
    const file = path.resolve(this.directory, key);
    if (!file.startsWith(path.resolve(this.directory) + path.sep)) throw new Error('对象键越过根目录');
    return file;
  }
  async put(key, value, contentType = 'application/json') { const file = this.file(key); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, Buffer.isBuffer(value) ? value : String(value)); return { key, size: fs.statSync(file).size, contentType }; }
  async get(key) { return fs.readFileSync(this.file(key)); }
  async health() { return { directory: this.directory, files: fs.readdirSync(this.directory, { recursive: true }).length }; }
  async close() {}
}
class MinioObjects {
  constructor(config) { this.config = config; }
  async init() {
    let minio; try { minio = await import('minio'); } catch { throw new Error('MinIO provider 需要安装可选依赖：npm install minio'); }
    this.client = new minio.Client({ endPoint: this.config.endPoint, port: Number(this.config.port), useSSL: Boolean(this.config.useSSL), accessKey: this.config.accessKey, secretKey: this.config.secretKey });
    if (!await this.client.bucketExists(this.config.bucket)) await this.client.makeBucket(this.config.bucket);
  }
  async put(key, value, contentType = 'application/json') { const buffer = Buffer.isBuffer(value) ? value : Buffer.from(String(value)); await this.client.putObject(this.config.bucket, key, buffer, buffer.length, { 'Content-Type': contentType }); return { key, size: buffer.length, contentType }; }
  async get(key) { const stream = await this.client.getObject(this.config.bucket, key); const chunks = []; for await (const chunk of stream) chunks.push(chunk); return Buffer.concat(chunks); }
  async health() { return { bucket: this.config.bucket, exists: await this.client.bucketExists(this.config.bucket) }; }
  async close() {}
}

class LocalQueue extends EventEmitter {
  constructor() { super(); this.messages = []; }
  async init() {}
  async publish(routingKey, payload) { const message = { id: id('evt'), routingKey, payload, occurredAt: now() }; this.messages.push(message); if (this.messages.length > 200) this.messages.shift(); this.emit(routingKey, message); return message; }
  async health() { return { recentMessages: this.messages.length, durable: false }; }
  async close() { this.removeAllListeners(); }
}
class RabbitQueue {
  constructor(config) { this.config = config; }
  async init() {
    let amqp; try { amqp = await import('amqplib'); } catch { throw new Error('RabbitMQ provider 需要安装可选依赖：npm install amqplib'); }
    this.connection = await amqp.connect(this.config.url, { timeout: this.config.connectionTimeoutMillis });
    this.channel = await this.connection.createChannel();
    await this.channel.assertExchange(this.config.exchange, 'topic', { durable: true });
  }
  async publish(routingKey, payload) { const message = Buffer.from(safeJson({ id: id('evt'), payload, occurredAt: now() })); this.channel.publish(this.config.exchange, routingKey, message, { persistent: true, contentType: 'application/json' }); }
  async health() { await this.channel.checkExchange(this.config.exchange); return { exchange: this.config.exchange }; }
  async close() { await this.channel?.close(); await this.connection?.close(); }
}

function normalizeVector(vector) {
  const norm = Math.sqrt(vector.reduce((sum, value) => sum + value * value, 0)) || 1;
  return vector.map(value => Number((value / norm).toFixed(8)));
}
export class LocalVectorModel {
  constructor(config) { this.config = config; this.model = 'local-hash-v1'; }
  async init() {}
  async embed(input) {
    const values = (Array.isArray(input) ? input : [input]).map(value => String(value ?? '').toLowerCase());
    return values.map(value => {
      const vector = new Array(this.config.dimension).fill(0);
      const tokens = value.match(/[a-z0-9_]+|[\u3400-\u9fff]/g) ?? [];
      for (const token of tokens) {
        const digest = createHash('sha256').update(token).digest();
        const index = digest.readUInt32BE(0) % vector.length;
        vector[index] += digest[4] % 2 ? 1 : -1;
      }
      return normalizeVector(vector);
    });
  }
  async health() { return { model: this.model, dimension: this.config.dimension, type: 'deterministic lexical hash' }; }
  async close() {}
}
export class HttpVectorModel extends LocalVectorModel {
  constructor(config) { super(config); this.model = config.model; }
  async init() { await this.embed(['MoonBridge connection check']); }
  async embed(input) {
    const inputs = Array.isArray(input) ? input : [input];
    const base = this.config.baseUrl.replace(/\/$/, '');
    const endpoint = base.endsWith('/v1') ? `${base}/embeddings` : `${base}/v1/embeddings`;
    const response = await fetch(endpoint, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${this.config.apiKey}` }, body: safeJson({ model: this.config.model, input: inputs }), signal: AbortSignal.timeout(this.config.timeoutMillis) });
    if (!response.ok) throw new Error(`向量模型 HTTP ${response.status}`);
    const payload = await response.json();
    if (!Array.isArray(payload.data) || payload.data.length !== inputs.length) throw new Error('向量模型响应格式不正确');
    return payload.data.sort((a, b) => a.index - b.index).map(item => item.embedding);
  }
}

export const cosine = (a, b) => a.reduce((sum, value, index) => sum + value * (b[index] ?? 0), 0);
class SqliteVectors {
  constructor(store) { this.store = store; }
  async init() {}
  async upsert(recordId, model, vector) { await this.store.putVector(recordId, model, vector); }
  async search(model, vector, candidateIds, limit = 10) {
    if (!candidateIds.length) return [];
    const allowed = new Set(candidateIds); const rows = await this.store.vectors();
    return rows.filter(row => allowed.has(row.record_id) && row.model === model).map(row => ({ id: row.record_id, score: cosine(vector, json(row.vector_json, [])) })).sort((a, b) => b.score - a.score).slice(0, limit);
  }
  async health() { return { vectors: (await this.store.vectors()).length }; }
  async close() {}
}
export class QdrantVectors {
  constructor(config, modelConfig) { this.config = config; this.modelConfig = modelConfig; }
  async request(pathname, options = {}) {
    const response = await fetch(`${this.config.url.replace(/\/$/, '')}${pathname}`, { ...options, headers: { 'content-type': 'application/json', ...(this.config.apiKey ? { 'api-key': this.config.apiKey } : {}), ...(options.headers ?? {}) }, signal: AbortSignal.timeout(this.config.timeoutMillis) });
    if (!response.ok) throw new Error(`Qdrant HTTP ${response.status}: ${(await response.text()).slice(0, 200)}`);
    return response.status === 204 ? {} : response.json();
  }
  async init() { await this.request(`/collections/${this.config.collection}`, { method: 'PUT', body: safeJson({ vectors: { size: this.modelConfig.dimension, distance: 'Cosine' } }) }); }
  async upsert(recordId, model, vector) { await this.request(`/collections/${this.config.collection}/points?wait=true`, { method: 'PUT', body: safeJson({ points: [{ id: sha256(recordId).slice(0, 32).replace(/(.{8})(.{4})(.{4})(.{4})(.{12})/, '$1-$2-$3-$4-$5'), vector, payload: { recordId, model, tenantId: 'default' } }] }) }); }
  async search(model, vector, candidateIds, limit = 10) {
    if (!candidateIds.length) return [];
    const response = await this.request(`/collections/${this.config.collection}/points/search`, { method: 'POST', body: safeJson({ vector, limit, with_payload: true, filter: { must: [{ key: 'recordId', match: { any: candidateIds } }, { key: 'model', match: { value: model } }] } }) });
    return (response.result ?? []).map(item => ({ id: item.payload.recordId, score: item.score }));
  }
  async health() { return this.request(`/collections/${this.config.collection}`); }
  async close() {}
}

class StaticRegistry extends EventEmitter { async init() {} async getConfig() { return {}; } async health() { return { mode: 'static-file' }; } async close() {} }
class NacosRegistry extends EventEmitter {
  constructor(config) { super(); this.config = config; this.current = {}; }
  async request(pathname, options = {}) {
    const base = this.config.serverAddr.replace(/\/$/, '');
    const separator = pathname.includes('?') ? '&' : '?';
    const auth = this.accessToken ? `${separator}accessToken=${encodeURIComponent(this.accessToken)}` : '';
    const response = await fetch(`${base}${pathname}${auth}`, { ...options, signal: AbortSignal.timeout(this.config.timeoutMillis) });
    if (response.status === 404) return null;
    if (!response.ok) throw new Error(`Nacos HTTP ${response.status}`);
    return response;
  }
  async init() {
    if (this.config.username) {
      const response = await this.request('/nacos/v1/auth/login', { method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({ username: this.config.username, password: this.config.password }) });
      const payload = await response.json(); this.accessToken = payload.accessToken;
    }
    await this.refresh();
    this.timer = setInterval(() => this.refresh().catch(error => this.emit('error', error)), this.config.refreshIntervalMs);
    this.timer.unref();
  }
  async refresh() {
    const query = new URLSearchParams({ dataId: this.config.dataId, group: this.config.group, tenant: this.config.namespace });
    const response = await this.request(`/nacos/v1/cs/configs?${query}`);
    if (!response) { this.current = {}; return; }
    const content = await response.text(); if (!content) return;
    const next = JSON.parse(content); const serialized = safeJson(next);
    if (serialized !== safeJson(this.current)) { this.current = next; this.emit('change', next); }
  }
  async getConfig() { return this.current; }
  async health() { await this.refresh(); return { dataId: this.config.dataId, group: this.config.group, keys: Object.keys(this.current) }; }
  async close() { clearInterval(this.timer); }
}

class DeterministicAgentModel {
  constructor(config) { this.config = config; this.provider = 'deterministic'; this.model = 'deterministic-dag'; }
  async init() {}
  async health() { return { provider: this.provider, model: this.model, externalLLM: false, capabilities: ['permission-constrained tool planning', 'deterministic summary'] }; }
  async close() {}
}
export class OpenAICompatibleAgentModel {
  constructor(config) { this.config = config; this.provider = 'openai-compatible'; this.model = config.model; }
  endpoint(pathname) { const base = this.config.baseUrl.replace(/\/$/, ''); const root = base.endsWith('/v1') ? base : `${base}/v1`; const version = this.config.settings?.apiVersion ? `?api-version=${encodeURIComponent(this.config.settings.apiVersion)}` : ''; return `${root}${pathname}${version}`; }
  async request(pathname, options = {}) {
    const response = await fetch(this.endpoint(pathname), { ...options, headers: { 'content-type': 'application/json', authorization: `Bearer ${this.config.apiKey}`, ...(this.config.settings?.headers ?? {}), ...(options.headers ?? {}) }, signal: AbortSignal.timeout(this.config.timeoutMillis) });
    if (!response.ok) throw new Error(`Agent model HTTP ${response.status}: ${(await response.text()).slice(0, 200)}`);
    return response.json();
  }
  async listModels(applyAllowed = true) {
    const payload = await this.request('/models');
    const available = (payload.data ?? []).map(item => item.id).filter(Boolean);
    const allowed = String(this.config.allowedModels ?? '').split(',').map(value => value.trim()).filter(Boolean);
    return applyAllowed && allowed.length ? available.filter(model => allowed.includes(model)) : available;
  }
  configuredModels() { return String(this.config.allowedModels ?? this.config.model).split(',').map(value => value.trim()).filter(Boolean); }
  async init() { this.models = this.config.modelDiscovery === false ? this.configuredModels() : await this.listModels(); }
  async chat(messages, temperature = 0, model = this.model) {
    const payload = await this.request('/chat/completions', { method: 'POST', body: safeJson({ model, messages, temperature, max_tokens: 700 }) });
    const content = payload.choices?.[0]?.message?.content;
    if (typeof content !== 'string' || !content.trim()) throw new Error('Agent 模型返回了空内容或兼容格式不正确');
    return content.trim();
  }
  async health() { const models = this.config.modelDiscovery === false ? this.configuredModels() : await this.listModels(); return { provider: this.provider, model: this.model, modelsEndpoint: this.config.modelDiscovery !== false, availableModels: models, remoteContentAllowed: this.config.allowRemoteContent === true, modelListed: models.includes(this.model) }; }
  async close() {}
}

export class MiddlewareManager {
  constructor(config, store) { this.config = config; this.store = store; this.components = {}; }
  async setup(name, configuredProvider, fallbackProvider, factory, fallbackFactory) {
    let provider; let active = configuredProvider; let status = 'ready'; let detail = '';
    try { provider = factory(); await provider.init(); }
    catch (error) {
      detail = error.message;
      if (!fallbackProvider || fallbackProvider === configuredProvider) throw new Error(`${name} 初始化失败：${error.message}`);
      provider = fallbackFactory(); await provider.init(); active = fallbackProvider; status = 'degraded';
    }
    this.components[name] = { provider, configured: configuredProvider, active, status, detail };
    return provider;
  }
  async init() {
    this.cache = await this.setup('cache', this.config.cache.provider, this.config.cache.fallback, () => this.config.cache.provider === 'redis' ? new RedisCache(this.config.cache) : new LocalCache(), () => new LocalCache());
    this.vectorModel = await this.setup('vectorModel', this.config.vectorModel.provider, this.config.vectorModel.fallback, () => this.config.vectorModel.provider === 'local' ? new LocalVectorModel(this.config.vectorModel) : new HttpVectorModel(this.config.vectorModel), () => new LocalVectorModel(this.config.vectorModel));
    this.agentModel = await this.setup('agentModel', this.config.agentModel.provider, this.config.agentModel.fallback, () => this.config.agentModel.provider === 'openai-compatible' ? new OpenAICompatibleAgentModel(this.config.agentModel) : new DeterministicAgentModel(this.config.agentModel), () => new DeterministicAgentModel(this.config.agentModel));
    this.vectorStore = await this.setup('vectorStore', this.config.vectorStore.provider, this.config.vectorStore.fallback, () => this.config.vectorStore.provider === 'qdrant' ? new QdrantVectors(this.config.vectorStore, this.config.vectorModel) : new SqliteVectors(this.store), () => new SqliteVectors(this.store));
    this.objectStore = await this.setup('objectStore', this.config.objectStore.provider, this.config.objectStore.fallback, () => this.config.objectStore.provider === 'minio' ? new MinioObjects(this.config.objectStore) : new LocalObjects(this.config.objectStore), () => new LocalObjects(this.config.objectStore));
    this.queue = await this.setup('queue', this.config.queue.provider, this.config.queue.fallback, () => this.config.queue.provider === 'rabbitmq' ? new RabbitQueue(this.config.queue) : new LocalQueue(), () => new LocalQueue());
    this.registry = await this.setup('registry', this.config.registry.provider, this.config.registry.fallback, () => this.config.registry.provider === 'nacos' ? new NacosRegistry(this.config.registry) : new StaticRegistry(), () => new StaticRegistry());
  }
  status() { return Object.fromEntries(Object.entries(this.components).map(([name, item]) => [name, { configured: item.configured, active: item.active, status: item.status, detail: item.detail }])); }
  async health() {
    const output = {};
    for (const [name, item] of Object.entries(this.components)) {
      const started = Date.now();
      try { output[name] = { ...this.status()[name], latencyMs: Date.now() - started, health: await item.provider.health() }; }
      catch (error) { output[name] = { ...this.status()[name], status: 'error', latencyMs: Date.now() - started, error: error.message }; }
    }
    return output;
  }
  async close() { for (const item of Object.values(this.components).reverse()) await item.provider.close?.(); }
}
