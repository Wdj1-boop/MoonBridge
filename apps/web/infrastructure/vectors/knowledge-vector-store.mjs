import { QdrantVectors, cosine } from '../middleware/manager.mjs';
import { HttpVectorModel } from '../../models/vector-model-adapters.mjs';
import { assert, json } from '../../common/utils.mjs';

export class EmbeddingService {
  constructor(middleware, providerRegistry, config) { this.middleware = middleware; this.providerRegistry = providerRegistry; this.config = config; }
  async profiles() {
    const current = { providerId: 'configured', model: this.middleware.vectorModel.model, label: `当前向量模型 · ${this.middleware.vectorModel.model}`, dimension: this.config.vectorModel.dimension };
    const providers = this.providerRegistry.listSync().flatMap(provider => {
      const models = [...new Set([...provider.allowedModels, ...provider.availableModels])].filter(model => /^bge[-_:]|embed|nomic|text-embedding/i.test(model));
      return models.map(model => ({ providerId: provider.id, model, label: `${provider.name} · ${model}`, dimension: null }));
    });
    return [current, ...providers];
  }
  async resolve(providerId = 'configured', model) {
    if (providerId === 'configured') return { client: this.middleware.vectorModel, model: this.middleware.vectorModel.model, providerId, dimension: this.config.vectorModel.dimension };
    const { client } = await this.providerRegistry.clientById(providerId);
    const selectedModel = model || client.config.model;
    return { client: new HttpVectorModel({ ...client.config, model: selectedModel, dimension: 0 }), model: selectedModel, providerId, dimension: null };
  }
  async embed(profile, inputs) {
    const values = (Array.isArray(inputs) ? inputs : [inputs]).map(value => String(value ?? ''));
    if (!values.length) return { vectors: [], dimension: profile.dimension };
    const vectors = await profile.client.embed(values);
    assert(vectors.length === values.length && vectors.every(vector => Array.isArray(vector) && vector.length), 502, 'EMBEDDING_RESPONSE_INVALID', '向量模型返回数量或格式不正确');
    const dimension = vectors[0].length;
    assert(vectors.every(vector => vector.length === dimension), 502, 'EMBEDDING_DIMENSION_INVALID', '同一批次向量维度不一致');
    if (profile.dimension) assert(dimension === Number(profile.dimension), 502, 'EMBEDDING_DIMENSION_MISMATCH', `向量维度 ${dimension} 与配置 ${profile.dimension} 不一致`);
    return { vectors, dimension };
  }
}

export class KnowledgeVectorStore {
  constructor(store, middleware, config) { this.store = store; this.middleware = middleware; this.config = config; this.drivers = new Map(); }
  async driver(dimension) {
    if (this.middleware.components.vectorStore.active !== 'qdrant') return null;
    if (!this.drivers.has(dimension)) {
      const driver = new QdrantVectors({ ...this.config.vectorStore, collection: `moonbridge_kb_${dimension}` }, { dimension });
      await driver.init(); this.drivers.set(dimension, driver);
    }
    return this.drivers.get(dimension);
  }
  async upsert(chunkId, model, vector, dimension) {
    const driver = await this.driver(dimension);
    if (driver) return driver.upsert(chunkId, model, vector);
    return this.store.upsert('knowledge_vectors', { chunk_id: chunkId, tenant_id: 'default', model, dimension, vector_json: JSON.stringify(vector), updated_at: new Date().toISOString() }, 'chunk_id');
  }
  async search(model, vector, candidateIds, limit, dimension) {
    if (!candidateIds.length) return [];
    const driver = await this.driver(dimension);
    if (driver) return driver.search(model, vector, candidateIds, limit);
    const allowed = new Set(candidateIds);
    const rows = await this.store.all('SELECT * FROM knowledge_vectors WHERE tenant_id=? AND model=? AND dimension=?', ['default', model, dimension]);
    return rows.filter(row => allowed.has(row.chunk_id)).map(row => ({ id: row.chunk_id, score: cosine(vector, json(row.vector_json, [])) })).sort((a, b) => b.score - a.score).slice(0, limit);
  }
  async close() { for (const driver of this.drivers.values()) await driver.close(); this.drivers.clear(); }
}
