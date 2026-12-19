import { createHash } from 'node:crypto';
import { ApiError, assert, id, json, now, safeJson, text } from '../../common/utils.mjs';
import { parseKnowledgeDocument, chunkKnowledgeDocument } from './knowledge-chunker.mjs';
import { EmbeddingService, KnowledgeVectorStore } from '../../infrastructure/vectors/knowledge-vector-store.mjs';
import { RerankService } from './knowledge-rerank.mjs';

const checksumOf = buffer => createHash('sha256').update(buffer).digest('hex');
const round = value => Number(Number(value ?? 0).toFixed(4));

export class KnowledgeService {
  constructor(store, middleware, providerRegistry, config, access = null) {
    this.store = store; this.middleware = middleware; this.config = config; this.access = access;
    this.embedding = new EmbeddingService(middleware, providerRegistry, config);
    this.vectors = new KnowledgeVectorStore(store, middleware, config);
    this.reranker = new RerankService(config.knowledge.reranker);
    this.timers = new Set();
  }
  async canRead(user, base) { return await this.access.systemAdmin(user) || (await this.access.authorize(user, 'knowledge.base.read', { departmentId: base.department_id, ownerUserId: base.owner_user_id })).allowed; }
  canReadAgent(agent, base) { return agent.departmentId === base.department_id; }
  async base(baseId, user = null, agent = null) {
    const row = await this.store.get('SELECT * FROM knowledge_bases WHERE id=? AND tenant_id=?', [baseId, 'default']);
    assert(row, 404, 'KNOWLEDGE_BASE_NOT_FOUND', '知识库不存在');
    if (user) assert(await this.canRead(user, row), 403, 'KNOWLEDGE_ACCESS_DENIED', '无权访问该知识库');
    if (agent) assert(this.canReadAgent(agent, row), 403, 'AGENT_KNOWLEDGE_ACCESS_DENIED', 'Agent 无权访问该知识库');
    return row;
  }
  async publicBase(row) {
    const documents = Number((await this.store.get('SELECT COUNT(*) AS count FROM knowledge_documents WHERE knowledge_base_id=?', [row.id])).count);
    const chunks = Number((await this.store.get('SELECT COUNT(*) AS count FROM knowledge_chunks c JOIN knowledge_documents d ON d.active_chunk_set_id=c.chunk_set_id WHERE c.knowledge_base_id=?', [row.id])).count);
    const running = Number((await this.store.get("SELECT COUNT(*) AS count FROM knowledge_ingest_jobs WHERE knowledge_base_id=? AND status IN ('queued','running')", [row.id])).count);
    return { id: row.id, name: row.name, description: row.description, departmentId: row.department_id, ownerUserId: row.owner_user_id,
      embeddingProviderId: row.embedding_provider_id, embeddingModel: row.embedding_model, embeddingDimension: row.embedding_dimension,
      vectorProvider: row.vector_provider, status: row.status, remoteContentPolicy: row.remote_content_policy,
      documentCount: documents, chunkCount: chunks, runningJobs: running, createdAt: row.created_at, updatedAt: row.updated_at };
  }
  async list(user) {
    const rows = await this.store.all('SELECT * FROM knowledge_bases WHERE tenant_id=? ORDER BY created_at DESC', ['default']);
    const allowed = []; for (const row of rows) if (await this.canRead(user, row)) allowed.push(row); return Promise.all(allowed.map(row => this.publicBase(row)));
  }
  async create(user, input) {
    await this.access.require(user, 'knowledge.base.manage', { departmentId: input.departmentId });
    assert(text(input.name, 190), 400, 'SCHEMA_INVALID', '知识库名称不能为空');
    assert(await this.store.department(input.departmentId), 400, 'SCHEMA_INVALID', '所属部门不存在');
    const profile = await this.embedding.resolve(input.embeddingProviderId || 'configured', input.embeddingModel);
    if (input.embeddingProviderId && input.embeddingProviderId !== 'configured') {
      const probe = await this.embedding.embed(profile, ['MoonBridge embedding capability check']);
      profile.dimension = probe.dimension;
    }
    const timestamp = now(); const baseId = id('kb');
    await this.store.insert('knowledge_bases', { id: baseId, tenant_id: 'default', name: text(input.name, 190), description: text(input.description, 2000),
      department_id: input.departmentId, owner_user_id: user.id, embedding_provider_id: profile.providerId, embedding_model: profile.model,
      embedding_dimension: profile.dimension, vector_provider: this.middleware.components.vectorStore.active, status: 'active',
      remote_content_policy: ['local_only', 'approved_only', 'allow'].includes(input.remoteContentPolicy) ? input.remoteContentPolicy : 'approved_only',
      created_at: timestamp, updated_at: timestamp });
    await this.store.audit({ requestId: id('req'), actorId: user.id, interfaceCode: 'knowledge.manage', action: 'create', decision: 'ALLOW', reason: 'KNOWLEDGE_BASE_CREATED', resourceId: baseId, details: { model: profile.model } });
    return this.publicBase(await this.base(baseId));
  }
  async profiles() { return this.embedding.profiles(); }
  fileInput(input) {
    const fileName = text(input.fileName, 500); assert(fileName, 400, 'SCHEMA_INVALID', '上传文件名不能为空');
    const buffer = input.encoding === 'base64' ? Buffer.from(String(input.content ?? ''), 'base64') : Buffer.from(String(input.content ?? ''), 'utf8');
    const max = this.config.knowledge.maxFileBytes;
    assert(buffer.length && buffer.length <= max, 413, 'DOCUMENT_TOO_LARGE', `文档不能超过 ${max} 字节或内容为空`);
    return { fileName, buffer, mimeType: text(input.mimeType, 190) || 'application/octet-stream' };
  }
  chunkOptions(input = {}) {
    return { strategy: input.strategy === 'semantic' ? 'semantic' : 'fixed', maxChars: Number(input.maxChars) || 800,
      overlapChars: Number(input.overlapChars) || 120, minChars: Number(input.minChars) || 200, similarityThreshold: Number(input.similarityThreshold) || 0.62 };
  }
  async preview(user, baseId, input) {
    const base = await this.base(baseId, user); const { buffer, fileName } = this.fileInput(input); const parsed = await parseKnowledgeDocument({ buffer, fileName });
    const options = this.chunkOptions(input.chunk); const profile = await this.embedding.resolve(base.embedding_provider_id, base.embedding_model);
    const embed = async values => (await this.embedding.embed(profile, values)).vectors;
    const chunks = await chunkKnowledgeDocument(parsed, options, embed);
    return { parser: parsed.parser, strategy: options.strategy, total: chunks.length, items: chunks.slice(0, 50), textLength: parsed.content.length };
  }
  async startIngest(user, baseId, input) {
    const base = await this.base(baseId, user);
    await this.access.require(user, 'knowledge.document.ingest', { departmentId: base.department_id }); const { buffer, fileName, mimeType } = this.fileInput(input);
    const options = this.chunkOptions(input.chunk); const checksum = checksumOf(buffer); const configJson = safeJson(options);
    const duplicate = await this.store.get(`SELECT d.id FROM knowledge_documents d JOIN knowledge_chunk_sets s ON s.document_id=d.id
      WHERE d.knowledge_base_id=? AND d.checksum=? AND s.strategy=? AND s.strategy_config_json=? AND s.status != 'failed'`, [baseId, checksum, options.strategy, configJson]);
    assert(!duplicate, 409, 'DOCUMENT_DUPLICATE', '相同文档和切分配置已经导入，请勿重复提交');
    const timestamp = now(); const documentId = id('kdoc'); const jobId = id('kjob');
    const safeName = fileName.replace(/[^a-zA-Z0-9_.-]/g, '_'); const storageKey = `knowledge/${baseId}/${documentId}/${safeName}`;
    await this.middleware.objectStore.put(storageKey, buffer, mimeType);
    await this.store.insert('knowledge_documents', { id: documentId, tenant_id: 'default', knowledge_base_id: baseId, file_name: fileName,
      mime_type: mimeType, file_size: buffer.length, checksum, storage_key: storageKey, parser: null, parser_status: 'uploaded', active_chunk_set_id: null,
      created_by: user.id, created_at: timestamp, updated_at: timestamp });
    await this.store.insert('knowledge_ingest_jobs', { id: jobId, tenant_id: 'default', knowledge_base_id: baseId, document_id: documentId,
      chunk_set_id: null, status: 'queued', current_stage: 'queued', total_chunks: 0, processed_chunks: 0, error: null,
      created_by: user.id, created_at: timestamp, started_at: null, completed_at: null });
    await this.store.audit({ requestId: id('req'), actorId: user.id, interfaceCode: 'knowledge.ingest', action: 'create', decision: 'ALLOW', reason: 'KNOWLEDGE_INGEST_QUEUED', resourceId: documentId, details: { jobId, strategy: options.strategy, model: base.embedding_model } });
    const timer = setImmediate(() => this.runJob(jobId, { buffer, fileName, mimeType, options }).catch(async error => {
      await this.failJob(jobId, error);
    }).finally(() => this.timers.delete(timer)));
    this.timers.add(timer);
    return this.job(jobId, user);
  }
  async failJob(jobId, error) {
    const job = await this.store.get('SELECT * FROM knowledge_ingest_jobs WHERE id=?', [jobId]); if (!job) return;
    const timestamp = now();
    await this.store.update('knowledge_ingest_jobs', jobId, { status: 'failed', current_stage: 'failed', error: error.message, completed_at: timestamp });
    await this.store.update('knowledge_documents', job.document_id, { parser_status: 'failed', updated_at: timestamp });
    if (job.chunk_set_id) await this.store.update('knowledge_chunk_sets', job.chunk_set_id, { status: 'failed', error: error.message });
  }
  async runJob(jobId, input) {
    const job = await this.store.get('SELECT * FROM knowledge_ingest_jobs WHERE id=?', [jobId]); assert(job, 404, 'INGEST_JOB_NOT_FOUND', '导入任务不存在');
    const document = await this.store.get('SELECT * FROM knowledge_documents WHERE id=?', [job.document_id]);
    const base = await this.base(job.knowledge_base_id); const timestamp = now();
    await this.store.update('knowledge_ingest_jobs', jobId, { status: 'running', current_stage: 'parsing', started_at: timestamp });
    const buffer = await this.middleware.objectStore.get(document.storage_key);
    const parsed = await parseKnowledgeDocument({ buffer, fileName: document.file_name });
    await this.store.update('knowledge_documents', document.id, { parser: parsed.parser, parser_status: 'parsed', updated_at: now() });
    await this.store.update('knowledge_ingest_jobs', jobId, { current_stage: 'chunking' });
    const profile = await this.embedding.resolve(base.embedding_provider_id, base.embedding_model); profile.dimension = base.embedding_dimension ?? profile.dimension;
    const embed = async values => (await this.embedding.embed(profile, values)).vectors;
    const chunks = await chunkKnowledgeDocument(parsed, input.options, embed);
    const chunkSetId = id('kcs'); const createdAt = now();
    await this.store.insert('knowledge_chunk_sets', { id: chunkSetId, tenant_id: 'default', document_id: document.id, knowledge_base_id: base.id,
      strategy: input.options.strategy, strategy_config_json: safeJson(input.options), embedding_provider_id: base.embedding_provider_id,
      embedding_model: base.embedding_model, embedding_dimension: profile.dimension, status: 'staging', chunk_count: chunks.length, vector_count: 0,
      error: null, created_at: createdAt, activated_at: null });
    await this.store.update('knowledge_ingest_jobs', jobId, { chunk_set_id: chunkSetId, current_stage: 'embedding', total_chunks: chunks.length });
    for (const chunk of chunks) await this.store.insert('knowledge_chunks', { id: id('kchunk'), tenant_id: 'default', chunk_set_id: chunkSetId,
      document_id: document.id, knowledge_base_id: base.id, ordinal: chunk.ordinal, content: chunk.content, content_hash: chunk.contentHash,
      heading_path: chunk.headingPath, char_count: chunk.charCount, created_at: createdAt });
    const rows = await this.store.all('SELECT * FROM knowledge_chunks WHERE chunk_set_id=? ORDER BY ordinal', [chunkSetId]);
    let dimension = profile.dimension;
    for (let offset = 0; offset < rows.length; offset += this.config.knowledge.embeddingBatchSize) {
      const batch = rows.slice(offset, offset + this.config.knowledge.embeddingBatchSize);
      const result = await this.embedding.embed(profile, batch.map(row => row.content)); dimension = result.dimension;
      if (base.embedding_dimension) assert(dimension === Number(base.embedding_dimension), 502, 'EMBEDDING_DIMENSION_MISMATCH', '向量维度与知识库不一致');
      for (let index = 0; index < batch.length; index++) await this.vectors.upsert(batch[index].id, base.embedding_model, result.vectors[index], dimension);
      await this.store.update('knowledge_ingest_jobs', jobId, { processed_chunks: offset + batch.length });
      await this.store.update('knowledge_chunk_sets', chunkSetId, { vector_count: offset + batch.length, embedding_dimension: dimension });
    }
    assert(rows.length === 0 || dimension, 500, 'EMBEDDING_DIMENSION_UNKNOWN', '无法确定向量维度');
    await this.store.update('knowledge_bases', base.id, { embedding_dimension: dimension, updated_at: now() });
    await this.store.update('knowledge_chunk_sets', chunkSetId, { status: 'active', embedding_dimension: dimension, activated_at: now() });
    await this.store.update('knowledge_documents', document.id, { parser_status: 'ready', active_chunk_set_id: chunkSetId, updated_at: now() });
    await this.store.update('knowledge_ingest_jobs', jobId, { status: 'completed', current_stage: 'completed', completed_at: now(), error: null });
    await this.store.audit({ requestId: id('req'), actorId: job.created_by, interfaceCode: 'knowledge.ingest', action: 'index', decision: 'ALLOW', reason: 'KNOWLEDGE_INGEST_COMPLETED', resourceId: document.id, details: { jobId, chunks: rows.length, dimension } });
  }
  publicJob(row) { return { id: row.id, knowledgeBaseId: row.knowledge_base_id, documentId: row.document_id, chunkSetId: row.chunk_set_id,
    status: row.status, currentStage: row.current_stage, totalChunks: row.total_chunks, processedChunks: row.processed_chunks,
    progress: row.total_chunks ? Math.round(row.processed_chunks / row.total_chunks * 100) : ['completed'].includes(row.status) ? 100 : 0,
    error: row.error, createdAt: row.created_at, startedAt: row.started_at, completedAt: row.completed_at }; }
  async job(jobId, user) {
    const row = await this.store.get('SELECT * FROM knowledge_ingest_jobs WHERE id=?', [jobId]); assert(row, 404, 'INGEST_JOB_NOT_FOUND', '导入任务不存在');
    await this.base(row.knowledge_base_id, user); return this.publicJob(row);
  }
  async detail(baseId, user) {
    const base = await this.base(baseId, user);
    const documents = await this.store.all('SELECT * FROM knowledge_documents WHERE knowledge_base_id=? ORDER BY created_at DESC', [baseId]);
    const jobs = await this.store.all('SELECT * FROM knowledge_ingest_jobs WHERE knowledge_base_id=? ORDER BY created_at DESC LIMIT 20', [baseId]);
    return { base: await this.publicBase(base), documents: documents.map(row => ({ id: row.id, fileName: row.file_name, mimeType: row.mime_type,
      fileSize: row.file_size, checksum: row.checksum, parser: row.parser, status: row.parser_status, activeChunkSetId: row.active_chunk_set_id, createdAt: row.created_at })),
      jobs: jobs.map(row => this.publicJob(row)) };
  }
  async previewDocument(documentId, user) {
    const document = await this.store.get('SELECT * FROM knowledge_documents WHERE id=?', [documentId]); assert(document, 404, 'DOCUMENT_NOT_FOUND', '文档不存在');
    await this.base(document.knowledge_base_id, user);
    const buffer = await this.middleware.objectStore.get(document.storage_key); const parsed = await parseKnowledgeDocument({ buffer, fileName: document.file_name });
    return { document: { id: document.id, fileName: document.file_name, mimeType: document.mime_type, fileSize: document.file_size, parser: parsed.parser }, text: parsed.content };
  }
  async rawDocument(documentId, user) {
    const document = await this.store.get('SELECT * FROM knowledge_documents WHERE id=?', [documentId]); assert(document, 404, 'DOCUMENT_NOT_FOUND', '文档不存在');
    await this.base(document.knowledge_base_id, user);
    return { buffer: await this.middleware.objectStore.get(document.storage_key), fileName: document.file_name, mimeType: document.mime_type, parser: document.parser };
  }
  async chunks(documentId, user, page = 1, pageSize = 20) {
    const document = await this.store.get('SELECT * FROM knowledge_documents WHERE id=?', [documentId]); assert(document, 404, 'DOCUMENT_NOT_FOUND', '文档不存在');
    await this.base(document.knowledge_base_id, user); const size = Math.min(100, Math.max(1, Number(pageSize) || 20));
    const total = Number((await this.store.get('SELECT COUNT(*) AS count FROM knowledge_chunks WHERE document_id=?', [documentId])).count);
    const pageCount = Math.max(1, Math.ceil(total / size)); const current = Math.min(Math.max(1, Number(page) || 1), pageCount);
    const items = await this.store.all('SELECT * FROM knowledge_chunks WHERE document_id=? ORDER BY ordinal LIMIT ? OFFSET ?', [documentId, size, (current - 1) * size]);
    return { items: items.map(row => ({ id: row.id, ordinal: row.ordinal, content: row.content, headingPath: row.heading_path, charCount: row.char_count, chunkSetId: row.chunk_set_id })), total, page: current, pageSize: size, pageCount };
  }
  async search(baseId, user, input, agent = null) {
    const base = await this.base(baseId, user, agent);
    await this.access.require(user, 'knowledge.search.execute', { departmentId: base.department_id }); const query = text(input.query, 2000); assert(query, 400, 'SCHEMA_INVALID', '检索内容不能为空');
    const rows = await this.store.all(`SELECT c.*, d.file_name FROM knowledge_chunks c JOIN knowledge_documents d ON d.active_chunk_set_id=c.chunk_set_id
      WHERE c.knowledge_base_id=?`, [baseId]);
    if (!rows.length) return { items: [], totalCandidates: 0, rerankStatus: 'disabled', model: base.embedding_model };
    const profile = await this.embedding.resolve(base.embedding_provider_id, base.embedding_model); profile.dimension = base.embedding_dimension;
    const embedded = await this.embedding.embed(profile, [query]);
    const candidateLimit = Math.min(rows.length, this.config.knowledge.candidateLimit);
    const hits = await this.vectors.search(base.embedding_model, embedded.vectors[0], rows.map(row => row.id), candidateLimit, embedded.dimension);
    const byId = new Map(rows.map(row => [row.id, row])); const tokens = query.toLowerCase().match(/[a-z0-9_]+|[\u3400-\u9fff]/g) ?? [];
    const candidates = hits.map(hit => {
      const row = byId.get(hit.id); const content = row.content.toLowerCase(); const matched = new Set(tokens.filter(token => content.includes(token)));
      const keywordScore = tokens.length ? matched.size / tokens.length : 0;
      return { chunkId: row.id, documentId: row.document_id, documentName: row.file_name, ordinal: row.ordinal,
        headingPath: row.heading_path, content: row.content, vectorScore: round(hit.score), keywordScore: round(keywordScore),
        rerankScore: round(hit.score * 0.75 + keywordScore * 0.25) };
    }).filter(Boolean);
    const reranked = await this.reranker.rerank(query, candidates);
    const ranked = reranked.items.slice(0, this.config.knowledge.rerankLimit);
    await this.store.audit({ requestId: id('req'), actorId: user.id, interfaceCode: 'knowledge.search', action: 'search', decision: 'ALLOW', reason: 'KNOWLEDGE_SEARCHED', resourceId: baseId, details: { candidates: hits.length, returned: ranked.length } });
    return { items: ranked, totalCandidates: hits.length, rerankStatus: reranked.status, reranker: reranked.reranker, rerankError: reranked.error, model: base.embedding_model };
  }
  async close() { for (const timer of this.timers) clearImmediate(timer); this.timers.clear(); await this.vectors.close(); }
}
