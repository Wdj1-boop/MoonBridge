import { createHash } from 'node:crypto';
import { safeJson } from '../common/utils.mjs';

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
