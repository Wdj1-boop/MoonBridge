import { assert } from '../../common/utils.mjs';
export class VectorService {
  constructor(store, middleware) { this.store = store; this.middleware = middleware; }
  async indexRecord(record) {
    const input = `${record.title}\n${record.content}\n${record.owner ?? ''}`;
    const [vector] = await this.middleware.vectorModel.embed(input);
    await this.middleware.vectorStore.upsert(record.id, this.middleware.vectorModel.model, vector);
  }
  async indexAll() { for (const type of await this.store.resourceTypes()) for (const record of await this.store.records(type)) await this.indexRecord(record); }
  async search(records, query, limit = 10) {
    assert(query, 400, 'SCHEMA_INVALID', '语义检索 query 不能为空');
    if (!records.length) return [];
    const [vector] = await this.middleware.vectorModel.embed(query);
    const hits = await this.middleware.vectorStore.search(this.middleware.vectorModel.model, vector, records.map(record => record.id), Math.min(limit, records.length));
    const byId = new Map(records.map(record => [record.id, record]));
    return hits.map(hit => ({ ...byId.get(hit.id), score: Number(hit.score.toFixed(4)) })).filter(Boolean);
  }
}
