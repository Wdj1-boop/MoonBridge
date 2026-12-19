import { ApiError, safeJson } from '../../common/utils.mjs';

export class RerankService {
  constructor(config = {}) { this.config = config; }
  lexical(query, candidates) {
    return candidates.map(item => ({ ...item, rerankScore: Number((item.vectorScore * 0.75 + item.keywordScore * 0.25).toFixed(4)) })).sort((a, b) => b.rerankScore - a.rerankScore);
  }
  async rerank(query, candidates) {
    if (!candidates.length) return { items: [], status: 'disabled', reranker: 'none' };
    if (this.config.provider !== 'http') return { items: this.lexical(query, candidates), status: 'degraded', reranker: 'vector_keyword_v1' };
    try {
      const response = await fetch(this.config.baseUrl, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${this.config.apiKey ?? ''}` },
        body: safeJson({ model: this.config.model, query, documents: candidates.map(item => item.content), top_n: candidates.length }), signal: AbortSignal.timeout(this.config.timeoutMillis ?? 10000) });
      if (!response.ok) throw new Error(`Reranker HTTP ${response.status}`);
      const payload = await response.json(); const results = payload.results ?? payload.data ?? [];
      if (!Array.isArray(results) || !results.length) throw new Error('精排响应缺少 results');
      const items = results.map(result => {
        const candidate = candidates[result.index]; if (!candidate) return null;
        return { ...candidate, rerankScore: Number(Number(result.relevance_score ?? result.score ?? 0).toFixed(4)) };
      }).filter(Boolean).sort((a, b) => b.rerankScore - a.rerankScore);
      return { items, status: 'ready', reranker: this.config.model };
    } catch (error) {
      if (this.config.fallback !== 'lexical') throw new ApiError(502, 'RERANK_FAILED', `精排失败：${error.message}`);
      return { items: this.lexical(query, candidates), status: 'degraded', reranker: 'vector_keyword_v1', error: error.message };
    }
  }
}
