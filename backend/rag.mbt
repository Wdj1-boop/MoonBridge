///|
let embedding_keywords : ReadOnlyArray[String] = ["订单", "出货", "利润", "客户", "供应商", "权限", "模型", "备注", "采购", "财务", "合同", "库存", "员工", "部门", "任务", "知识"]

///|
fn keyword_embedding(text : String) -> Json {
  let vectors : Array[Json] = []
  for keyword in embedding_keywords {
    vectors.push(Json::number(if text.contains(keyword) { 1000.0 } else { 0.0 }))
  }
  Json::array(vectors)
}

///|
fn vector_int(value : Json) -> Int32 {
  match value {
    Number(x, ..) => (x * 1000.0).to_int()
    _ => 0
  }
}

///|
/// Query vector parsed once into integers together with its Euclidean norm.
/// Retrieval scores hundreds to thousands of chunks against the same query,
/// so reparsing the query vector per row wastes most of the scoring time.
priv struct PreparedVector {
  values : Array[Int32]
  norm : Double
}

///|
fn prepare_vector(value : Json) -> PreparedVector {
  let values : Array[Int32] = []
  let mut normSq = 0L
  for item in arr(value) {
    let number = vector_int(item)
    values.push(number)
    normSq += (number * number).to_int64()
  }
  { values: values, norm: @math.pow(normSq.to_double(), 0.5) }
}

///|
/// Single-pass cosine similarity against a prepared query vector. The chunk
/// embedding is parsed once while accumulating both the dot product and its
/// squared norm. Output matches the former two-norm implementation exactly.
fn similarity_score_prepared(query : PreparedVector, right : Json, lexical : Bool) -> Int32 {
  let items = arr(right)
  let left = query.values
  let qlen = left.length()
  let size = if items.length() < qlen { items.length() } else { qlen }
  let mut dot = 0L
  let mut rightNormSq = 0L
  for i in 0..<size {
    let y = vector_int(items[i])
    dot += (left[i] * y).to_int64()
    rightNormSq += (y * y).to_int64()
  }
  for i in size..<items.length() {
    let y = vector_int(items[i])
    rightNormSq += (y * y).to_int64()
  }
  let norm = query.norm * @math.pow(rightNormSq.to_double(), 0.5)
  let semantic = if norm == 0.0 { 0 } else { (dot.to_double() / norm * 80.0).to_int() }
  let score = semantic + (if lexical { 20 } else { 0 })
  if score < 0 { 0 } else if score > 100 { 100 } else { score }
}

///|
fn fixed_chunks(text : String) -> Array[String] {
  let output : Array[String] = []
  let mut start = 0
  while start < text.length() {
    let end = if start + 900 < text.length() { start + 900 } else { text.length() }
    let part = text[start:end].trim().to_owned()
    if !part.is_empty() { output.push(part) }
    if end == text.length() { break }
    start += 700
  }
  output
}

///|

///|
fn overlap_suffix(text : String, size : Int32) -> String {
  if text.length() <= size { text } else { text[text.length() - size:].to_owned() }
}

///|
///|
/// Normalizes line endings and sentence boundaries in one pass over the
/// payload. The former chain of full-document `replace_all` merges copied the
/// whole upload text once per rule before chunking even started.
fn chunk_normalized_text(text : String, hybrid : Bool) -> String {
  let len = text.length()
  let out = StringBuilder(capacity=len + len / 8 + 16)
  let mut i = 0
  let mut runStart = 0
  while i < len {
    let c = text[i]
    if c == '\r' && (hybrid || (i + 1 < len && text[i + 1] == '\n')) {
      out.write_substring(text, runStart, i - runStart)
      out.write_char('\n')
      if i + 1 < len && text[i + 1] == '\n' {
        i += 2
      } else {
        i += 1
      }
      runStart = i
    } else if c == '。' || c == '；' || (hybrid && (c == '！' || c == '？')) {
      out.write_substring(text, runStart, i + 1 - runStart)
      out.write_char('\n')
      i += 1
      runStart = i
    } else if hybrid && c == '.' && i + 1 < len && text[i + 1] == ' ' {
      out.write_substring(text, runStart, i - runStart)
      out.write_char('.')
      out.write_char(' ')
      out.write_char('\n')
      i += 2
      runStart = i
    } else {
      i += 1
    }
  }
  if runStart < len {
    out.write_substring(text, runStart, len - runStart)
  }
  out.to_string()
}

///|
fn hybrid_chunks(text : String) -> Array[String] {
  let normalized = chunk_normalized_text(text, true)
  let output : Array[String] = []
  let current = StringBuilder(capacity=1024)
  let mut currentLen = 0
  for raw in normalized.split("\n") {
    let unit = raw.trim()
    let unitLen = unit.length()
    if unitLen == 0 { continue }
    if unitLen > 900 {
      if currentLen > 0 {
        output.push(current.to_string())
        current.reset()
        currentLen = 0
      }
      let unitText = unit.to_owned()
      for piece in fixed_chunks(unitText) { output.push(piece) }
      continue
    }
    if currentLen > 0 && currentLen + unitLen + 1 > 900 {
      let previous = current.to_string()
      output.push(previous)
      let available = 900 - unitLen - 1
      let overlapSize = if available < 0 { 0 } else if available < 150 { available } else { 150 }
      let overlap = overlap_suffix(previous, overlapSize)
      current.reset()
      if overlap.is_empty() {
        current.write_view(unit)
        currentLen = unitLen
      } else {
        current.write_string(overlap)
        current.write_char('\n')
        current.write_view(unit)
        currentLen = overlap.length() + 1 + unitLen
      }
    } else if currentLen > 0 {
      current.write_char('\n')
      current.write_view(unit)
      currentLen += unitLen + 1
    } else {
      current.write_view(unit)
      currentLen = unitLen
    }
  }
  if currentLen > 0 { output.push(current.to_string()) }
  if output.is_empty() { fixed_chunks(text) } else { output }
}

///|
fn split_chunks(text : String, splitMethod : String) -> Array[String] {
  if splitMethod == "fixed" { return fixed_chunks(text) }
  if splitMethod == "hybrid" { return hybrid_chunks(text) }
  let normalized = chunk_normalized_text(text, false)
  let output : Array[String] = []
  let current = StringBuilder(capacity=1024)
  let mut currentLen = 0
  for raw in normalized.split("\n") {
    let part = raw.trim()
    let partLen = part.length()
    if partLen == 0 { continue }
    if partLen > 900 {
      if currentLen > 0 {
        output.push(current.to_string())
        current.reset()
        currentLen = 0
      }
      let partText = part.to_owned()
      for chunk in fixed_chunks(partText) { output.push(chunk) }
    } else if currentLen > 0 && currentLen + partLen > 700 {
      output.push(current.to_string())
      current.reset()
      current.write_view(part)
      currentLen = partLen
    } else if currentLen > 0 {
      current.write_char('\n')
      current.write_view(part)
      currentLen += partLen + 1
    } else {
      current.write_view(part)
      currentLen = partLen
    }
  }
  if currentLen > 0 { output.push(current.to_string()) }
  if output.is_empty() { fixed_chunks(text) } else { output }
}

///|
fn embedding_endpoint(url : String) -> String {
  let base = if url.has_suffix("/") { url[:url.length() - 1].to_owned() } else { url }
  if base.has_suffix("/chat/completions") {
    base[:base.length() - 17].to_owned() + "embeddings"
  } else if base.has_suffix("/v1") {
    base + "/embeddings"
  } else if base.has_suffix("/embeddings") {
    base
  } else {
    base + "/v1/embeddings"
  }
}

///|
fn embedding_config_by_model_name(model : String) -> Json raise {
  if model.is_empty() { return @json.null }
  db(
    "select jsonb_build_object('id',id,'provider',provider,'url',url,'model',model,'token',case when secret_encrypted is null then '' else public.pgp_sym_decrypt(secret_encrypted,$1::jsonb->>'key') end) from bridge.middleware_configs where kind='embedding' and enabled and model=$1::jsonb->>'model' order by updated desc limit 1",
    args={ "model": model, "key": model_config_key() },
  )
}

fn validate_embedding_vectors(vectors : Array[Json], expectedCount : Int32) -> Int32 raise {
  check(vectors.length() == expectedCount, 502, "EMBEDDING_COUNT")
  let mut dim = 0
  for vector in vectors {
    check(vector is Array(_), 502, "EMBEDDING_RESPONSE_INVALID")
    let items = arr(vector)
    if dim == 0 { dim = items.length() }
    check(dim > 0 && items.length() == dim, 502, "EMBEDDING_RESPONSE_INVALID")
    for item in items {
      match item {
        Number(x, ..) => check(x.is_finite(), 502, "EMBEDDING_RESPONSE_INVALID")
        _ => raise Reject(502, "EMBEDDING_RESPONSE_INVALID")
      }
    }
  }
  dim
}

fn local_keyword_embed_result(texts : Array[String]) -> Json {
  {
    "model": "local-keywords-v1",
    "configId": "local",
    "vectors": Json::array(texts.map(keyword_embedding)),
  }
}

async fn embed_texts_for(texts : Array[String], configId : String) -> Json {
  if texts.is_empty() { return local_keyword_embed_result(texts) }
  if configId == "local" { return local_keyword_embed_result(texts) }
  let config = embedding_config(configId = configId) catch {
    _ => raise Reject(503, "EMBEDDING_CONFIGURATION")
  }
  if config == @json.null {
    if !configId.is_empty() { raise Reject(422, "EMBEDDING_MODEL_INVALID") }
    return local_keyword_embed_result(texts)
  }
  let token = s(config, "token")
  let url = embedding_endpoint(s(config, "url"))
  check(valid_model_url(url, "openai-compatible"), 503, "EMBEDDING_CONFIGURATION")
  let allVectors : Array[Json] = []
  let mut expectedDim = 0
  let mut offset = 0
  while offset < texts.length() {
    let end = if offset + 32 < texts.length() { offset + 32 } else { texts.length() }
    let batch = texts[offset:end].to_owned()
    let batchVectors : Array[Json] = try {
      outbound_guarded("model", url, async fn() {
        @async.with_timeout(20000, () => {
          let proxy = outbound_proxy(OutboundModel, url)
          let headers : @http.Headers = { "Content-Type": "application/json" }
          if !token.is_empty() { headers["Authorization"] = "Bearer " + token }
          let conn = @http.post_stream(url, headers~, proxy~)
          defer conn.close()
          conn.write(@utf8.encode(({ "model": s(config, "model"), "input": batch } : Json).stringify()))
          let response = conn.end_request()
          let buf = @buffer.Buffer()
          while conn.read() is Some(part) {
            check(buf.length() + part.length() <= 4194304, 502, "EMBEDDING_UPSTREAM_LIMIT")
            buf.write_bytesview(part)
          }
          check(response.code == 200, 502, "EMBEDDING_UPSTREAM")
          let payload = @json.parse(@utf8.decode(buf.to_bytes()), reject_duplicate_keys=true)
          arr(get(payload, "data")).map(item => get(item, "embedding"))
        })
      })
    } catch {
      Reject(_, code) => {
        if code == "MODEL_BUDGET_EXCEEDED" { raise Reject(503, code) }
        if code == "EMBEDDING_COUNT" || code == "EMBEDDING_UPSTREAM_LIMIT" { raise Reject(502, code) }
        raise Reject(502, "EMBEDDING_UPSTREAM")
      }
      _ => raise Reject(502, "EMBEDDING_UPSTREAM")
    }
    let dim = validate_embedding_vectors(batchVectors, batch.length())
    if expectedDim == 0 { expectedDim = dim } else { check(expectedDim == dim, 502, "EMBEDDING_RESPONSE_INVALID") }
    for v in batchVectors { allVectors.push(v) }
    offset = end
  }
  { "model": s(config, "model"), "configId": s(config, "id"), "vectors": Json::array(allVectors) }
}

fn rag_error_message(code : String) -> String {
  match code {
    "EMBEDDING_UPSTREAM" | "EMBEDDING_UPSTREAM_LIMIT" | "OUTBOUND_CONNECT_FAILED" => "向量模型服务调用失败（服务异常、超时或网络不通），请检查向量模型地址、API Key 与模型名称（如 bge-m3）后重试"
    "EMBEDDING_COUNT" => "向量模型返回的向量数量与文档分块数量不一致，请检查向量模型服务响应"
    "EMBEDDING_RESPONSE_INVALID" => "向量模型返回的向量格式无效（非数值数组或各块维度不一致）"
    "EMBEDDING_MODEL_INVALID" => "所选向量模型不存在、已停用或已被删除，请在基础组件中启用该向量模型或更换模型后重试"
    "EMBEDDING_CONFIGURATION" => "向量模型连接地址无效，远程向量模型需使用 HTTPS（本机回环开发地址可用 HTTP）"
    "MODEL_BUDGET_EXCEEDED" => "模型月度预算已超出上限，已暂停向量模型调用，请联系管理员调整预算或改用本地向量"
    "OUTBOUND_CIRCUIT_OPEN" => "向量模型服务连续失败进入熔断保护，请稍后重试或改用本地向量"
    _ => "知识索引失败，请检查向量模型服务与文档内容后重试"
  }
}

fn mark_rag_index_failed(documentId : String, uploadId : String, code : String) -> Unit raise {
  ignore(db(
    "update bridge.rag_documents set status='failed',error=$1::jsonb->>'error' where id=($1::jsonb->>'id')::uuid and status='processing'",
    args={ "id": documentId, "error": rag_error_message(code) },
  ))
  ignore(db("update bridge.rag_uploads set state='FAILED' where id=($1::jsonb->>'id')::uuid and state='QUEUED'", args={ "id": uploadId }))
}

fn rag_documents(a : Json) -> Json raise {
  console_only(a)
  let rows = arr(db(
    "select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'title',d.title,'fileName',d.file_name,'scope',d.scope,'sourceRef',d.source_ref,'splitMethod',d.split_method,'embeddingModel',d.embedding_model,'vectorStoreId',d.vector_store_id,'vectorStatus',d.vector_status,'vectorError',d.vector_error,'vectorCollection',coalesce(d.vector_info->>'collection',''),'status',d.status,'revision',d.revision,'indexVersion',d.index_version,'error',d.error,'created',d.created,'chunkCount',(select count(*) from bridge.rag_chunks c where c.document_id=d.id)) order by created desc),'[]') from bridge.rag_documents d where department=$1::jsonb->>'department'",
    args={ "department": s(a, "department") },
  ))
  Json::array(rows.filter(row => allowed(a, s(row, "scope"))))
}

///|
fn url_host_label(url : String) -> String {
  let parts = url.split("://").to_array()
  let rest = if parts.length() == 2 { parts[1].to_owned() } else { url }
  match rest.split("/").to_array().get(0) {
    Some(value) => value.to_owned()
    None => ""
  }
}

fn rag_options(a : Json) -> Json raise {
  console_only(a)
  let rows = arr(db("select coalesce(jsonb_agg(to_jsonb(m) order by m.updated desc),'[]'::jsonb) from bridge.middleware_configs m where m.kind='embedding' and m.enabled"))
  let models : Array[Json] = [{
    "id": "local", "model": "local-keywords-v1", "provider": "local",
    "label": "本地关键词向量（离线兜底，不调用外部服务）", "health": "ready", "endpoint": "",
  }]
  for row in rows {
    models.push({
      "id": s(row, "id"), "model": s(row, "model"), "provider": s(row, "provider"),
      "label": s(row, "model") + "（" + s(row, "provider") + "）",
      "health": s(row, "health"), "endpoint": url_host_label(s(row, "url")),
    })
  }
  let qRows = arr(db("select coalesce(jsonb_agg(to_jsonb(m) order by m.updated desc),'[]'::jsonb) from bridge.middleware_configs m where m.kind='qdrant' and m.enabled"))
  let stores : Array[Json] = []
  for row in qRows {
    let suffix = if s(row, "model").is_empty() { "" } else { "（集合前缀 " + s(row, "model") + "）" }
    stores.push({
      "id": s(row, "id"), "provider": s(row, "provider"),
      "label": "Qdrant · " + url_host_label(s(row, "url")) + suffix,
      "health": s(row, "health"), "endpoint": url_host_label(s(row, "url")),
    })
  }
  {
    "embeddingModels": Json::array(models),
    "vectorStores": Json::array(stores),
    "defaultEmbeddingId": if rows.is_empty() { "local" } else { s(rows[0], "id") },
  }
}

fn rag_validate_embedding_choice(embeddingConfigId : String) -> Unit raise {
  if embeddingConfigId.is_empty() || embeddingConfigId == "local" { return }
  check(control_free(embeddingConfigId) && embeddingConfigId.length() <= 128, 422, "EMBEDDING_MODEL_INVALID")
  let row = embedding_config(configId = embeddingConfigId) catch { _ => @json.null }
  check(row != @json.null, 422, "EMBEDDING_MODEL_INVALID")
}

fn rag_validate_vector_choice(raw : String) -> String raise {
  let value = if raw.is_empty() { "postgres" } else { raw }
  if value == "postgres" || value == "auto" { return value }
  check(control_free(value) && value.length() <= 128, 422, "VECTOR_STORE_INVALID")
  let config = qdrant_config_by_id(value) catch { _ => @json.null }
  check(config != @json.null, 422, "VECTOR_STORE_INVALID")
  value
}

fn rag_document_content(a : Json, id : String) -> Json raise {
  console_only(a)
  let row = db("select to_jsonb(d) from bridge.rag_documents d where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'", args={ "id": id, "department": s(a, "department") })
  check(row != @json.null, 404, "NOT_FOUND")
  need(a, s(row, "scope"))
  let uploaded = str(db("select to_jsonb(coalesce((select string_agg(c.content,'' order by c.seq) from bridge.rag_upload_chunks c join bridge.rag_uploads u on u.id=c.upload_id where u.document_id=($1::jsonb->>'id')::uuid),''))", args={ "id": id }))
  let legacy = if uploaded.is_empty() {
    str(db("select to_jsonb(coalesce((select k.content from bridge.knowledge_documents k where k.id=(select source_ref from bridge.rag_documents where id=($1::jsonb->>'id')::uuid)),''))", args={ "id": id }))
  } else { "" }
  let reconstructed = uploaded.is_empty() && legacy.is_empty()
  let content = if !uploaded.is_empty() { uploaded } else if !legacy.is_empty() { legacy } else {
    str(db("select to_jsonb(coalesce((select string_agg(c.content,E'\\n' order by c.seq) from bridge.rag_chunks c where c.document_id=($1::jsonb->>'id')::uuid),''))", args={ "id": id }))
  }
  check(!content.is_empty(), 404, "DOCUMENT_CONTENT_NOT_FOUND")
  {
    "id": id,
    "title": s(row, "title"),
    "fileName": s(row, "file_name"),
    "scope": s(row, "scope"),
    "status": s(row, "status"),
    "content": content,
    "contentSource": if !uploaded.is_empty() { "upload" } else if !legacy.is_empty() { "legacy" } else { "chunks" },
    "reconstructed": reconstructed,
  }
}

///|
fn content_sha256(content : String) -> String raise {
  str(db("select to_jsonb(encode(sha256(convert_to($1::jsonb->>'content','UTF8')),'hex'))", args={ "content": content }))
}

///|
fn valid_sha256(value : String) -> Bool {
  value.length() == 64 && value.to_lower() == value && value.iter().all(c => (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
}

///|
fn public_rag_upload(row : Json) -> Json {
  join(select_fields(row, ["id", "scope", "title", "file_name", "split_method", "total_chunks", "total_bytes", "state", "document_id", "execution_id", "created", "expires"]), {
    "embeddingConfigId": s(row, "embedding_config_id"),
    "vectorStoreId": s(row, "vector_store_id"),
  })
}

///|
fn rag_upload_view(a : Json, id : String) -> Json raise {
  console_only(a)
  let row = db("select to_jsonb(u) from bridge.rag_uploads u where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department'", args={ "id": id, "binding": s(a, "id"), "department": s(a, "department") })
  check(row != @json.null, 404, "NOT_FOUND")
  join(public_rag_upload(row), {
    "chunks": db("select coalesce(jsonb_agg(jsonb_build_object('seq',seq,'sha256',sha256,'bytes',octet_length(content),'created',created) order by seq),'[]') from bridge.rag_upload_chunks where upload_id=($1::jsonb->>'id')::uuid", args={ "id": id }),
  })
}

///|
fn create_rag_upload(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["title", "fileName", "splitMethod", "scope", "totalChunks", "totalBytes", "embeddingConfigId", "vectorStoreId"])
  let scope = required(b, "scope")
  let embeddingConfigId = s(b, "embeddingConfigId")
  rag_validate_embedding_choice(embeddingConfigId)
  let vectorStoreId = rag_validate_vector_choice(s(b, "vectorStoreId"))
  need(a, scope)
  ignore(required(b, "title", limit=300))
  ignore(required(b, "fileName", limit=300))
  let splitMethod = required(b, "splitMethod", limit=20)
  check(["fixed", "semantic", "hybrid"].contains(splitMethod), 422, "CHUNK_METHOD_INVALID")
  let chunks = n(b, "totalChunks")
  let bytes = n(b, "totalBytes")
  check(chunks >= 1 && chunks <= 256 && bytes >= 1 && bytes <= 1048576, 422, "UPLOAD_LIMIT")
  let row = db(
    "insert into bridge.rag_uploads as u(binding,department,scope,title,file_name,split_method,total_chunks,total_bytes,embedding_config_id,vector_store_id) select ($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->>'scope',$1::jsonb->>'title',$1::jsonb->>'fileName',$1::jsonb->>'splitMethod',($1::jsonb->>'totalChunks')::int,($1::jsonb->>'totalBytes')::int,$1::jsonb->>'embeddingConfigId',$1::jsonb->>'vectorStoreId' returning to_jsonb(u)",
    args=join(b, { "binding": s(a, "id"), "department": s(a, "department"), "embeddingConfigId": embeddingConfigId, "vectorStoreId": vectorStoreId }),
  )
  event(s(a, "subject"), s(row, "id"), "rag.upload.create", details={ "chunks": chunks, "bytes": bytes })
  public_rag_upload(row)
}

///|
fn save_rag_upload_chunk(a : Json, id : String, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["seq", "content", "sha256"])
  let upload = db("select to_jsonb(u) from bridge.rag_uploads u where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' for update", args={ "id": id, "binding": s(a, "id"), "department": s(a, "department") })
  check(upload != @json.null, 404, "NOT_FOUND")
  need(a, s(upload, "scope"))
  check(s(upload, "state") == "OPEN", 409, "UPLOAD_NOT_OPEN")
  check(db("select to_jsonb(now()<($1::jsonb->>'expires')::timestamptz)", args={ "expires": s(upload, "expires") }) == Json::boolean(true), 410, "UPLOAD_EXPIRED")
  let seq = n(b, "seq")
  check(seq >= 0 && seq < n(upload, "total_chunks"), 422, "UPLOAD_CHUNK_SEQUENCE")
  let content = required(b, "content", limit=65536)
  let supplied = required(b, "sha256", limit=64)
  check(valid_sha256(supplied) && content_sha256(content) == supplied, 422, "UPLOAD_CHUNK_DIGEST")
  ignore(db(
    "insert into bridge.rag_upload_chunks(upload_id,seq,content,sha256) values(($1::jsonb->>'id')::uuid,($1::jsonb->>'seq')::int,$1::jsonb->>'content',$1::jsonb->>'sha256') on conflict(upload_id,seq) do update set content=excluded.content,sha256=excluded.sha256,created=now()",
    args={ "id": id, "seq": seq, "content": content, "sha256": supplied },
  ))
  check(db("select to_jsonb((coalesce(sum(octet_length(content)),0)<=($1::jsonb->>'totalBytes')::int)) from bridge.rag_upload_chunks where upload_id=($1::jsonb->>'id')::uuid", args={ "id": id, "totalBytes": n(upload, "total_bytes") }) == Json::boolean(true), 413, "UPLOAD_TOTAL_LIMIT")
  event(s(a, "subject"), id, "rag.upload.chunk", details={ "seq": seq, "sha256": supplied })
  rag_upload_view(a, id)
}

///|
fn complete_rag_upload(a : Json, id : String, b : Json) -> Json raise {
  console_only(a)
  exact(b, [])
  let upload = db("select to_jsonb(u) from bridge.rag_uploads u where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' for update", args={ "id": id, "binding": s(a, "id"), "department": s(a, "department") })
  check(upload != @json.null, 404, "NOT_FOUND")
  need(a, s(upload, "scope"))
  check(s(upload, "state") == "OPEN", 409, "UPLOAD_NOT_OPEN")
  check(db("select to_jsonb(now()<($1::jsonb->>'expires')::timestamptz)", args={ "expires": s(upload, "expires") }) == Json::boolean(true), 410, "UPLOAD_EXPIRED")
  let valid = db(
    "select to_jsonb(count(*)=($1::jsonb->>'totalChunks')::int and min(seq)=0 and max(seq)=($1::jsonb->>'totalChunks')::int-1 and sum(octet_length(content))=($1::jsonb->>'totalBytes')::int and bool_and(sha256=encode(sha256(convert_to(content,'UTF8')),'hex'))) from bridge.rag_upload_chunks where upload_id=($1::jsonb->>'id')::uuid",
    args={ "id": id, "totalChunks": n(upload, "total_chunks"), "totalBytes": n(upload, "total_bytes") },
  )
  check(valid == Json::boolean(true), 422, "UPLOAD_INCOMPLETE")
  let document = db(
    "insert into bridge.rag_documents(department,scope,title,file_name,split_method,embedding_model,status,embedding_config_id,vector_store_id) select u.department,u.scope,u.title,u.file_name,u.split_method,'pending','processing',u.embedding_config_id,u.vector_store_id from bridge.rag_uploads u where u.id=($1::jsonb->>'id')::uuid returning jsonb_build_object('id',id,'title',title)",
    args={ "id": id, "department": s(a, "department"), "scope": s(upload, "scope"), "title": s(upload, "title"), "file_name": s(upload, "file_name"), "split_method": s(upload, "split_method") },
  )
  let documentId = s(document, "id")
  ignore(db("update bridge.rag_uploads set state='QUEUED',document_id=($1::jsonb->>'document')::uuid where id=($1::jsonb->>'id')::uuid", args={ "id": id, "document": documentId }))
  let execution = create_resource(a, definition("knowledge.index", department=s(a, "department")), "runs", "QUEUED", documentId, { "input": { "uploadId": id, "documentId": documentId } }, scope=s(upload, "scope"))
  ignore(db("update bridge.rag_uploads set execution_id=($1::jsonb->>'execution')::uuid where id=($1::jsonb->>'id')::uuid", args={ "id": id, "execution": s(execution, "id") }))
  event(s(a, "subject"), documentId, "rag.document.queued", details={ "uploadId": id, "executionId": s(execution, "id") })
  join(public_resource(execution), { "runId": s(execution, "id"), "uploadId": id, "documentId": documentId })
}

///|
fn rag_import(req : @http.RequestHeader, input : Json) -> Json raise {
  exact(input, ["title", "fileName", "content", "splitMethod", "scope", "embeddingConfigId", "vectorStoreId"])
  transaction(() => {
    let a = authenticate(req)
    once(a, api_path(req), header(req, "Idempotency-Key"), input, () => {
      let content = required(input, "content", limit=1000000)
      let bytes = n(db("select jsonb_build_object('value',octet_length($1::jsonb->>'content'))", args={ "content": content }), "value")
      check(bytes >= 1 && bytes <= 1048576, 413, "UPLOAD_TOTAL_LIMIT")
      let upload = create_rag_upload(a, {
        "title": get(input, "title"), "fileName": get(input, "fileName"),
        "splitMethod": get(input, "splitMethod"), "scope": get(input, "scope"),
        "totalChunks": 1, "totalBytes": bytes,
        "embeddingConfigId": s(input, "embeddingConfigId"), "vectorStoreId": s(input, "vectorStoreId"),
      })
      ignore(save_rag_upload_chunk(a, s(upload, "id"), { "seq": 0, "content": content, "sha256": content_sha256(content) }))
      complete_rag_upload(a, s(upload, "id"), {})
    })
  })
}

///|
fn knowledge_authorized_rows(a : Json, scope : String) -> Array[Json] raise {
  let granted = strings(get(a, "person_scopes")).filter(item => allowed(a, item))
  arr(db(
    "select coalesce(jsonb_agg(to_jsonb(x)),'[]') from (select c.document_id,c.seq,c.content,c.embedding,d.title,d.file_name,d.scope,d.embedding_model,d.embedding_config_id,d.vector_status,d.vector_store_id,d.vector_info,d.created,d.revision,d.index_version,(d.created<now()-interval '365 days') as stale from bridge.rag_chunks c join bridge.rag_documents d on d.id=c.document_id where d.department=$1::jsonb->>'department' and d.status='ready' and ($1::jsonb->>'systemAdmin'='true' or d.scope in (select jsonb_array_elements_text($1::jsonb->'granted'))) and ($1::jsonb->>'scope'='' or d.scope=$1::jsonb->>'scope') order by d.id,c.seq limit 5000)x",
    args={ "department": s(a, "department"), "granted": granted, "scope": scope, "systemAdmin": system_admin(a) },
  ))
}

fn knowledge_query(a : Json, query : String, scope : String, limit : Int32, queryVector~ : Json = @json.null, queryModel~ : String = "local-keywords-v1") -> Array[Json] raise {
  let rows = knowledge_authorized_rows(a, scope)

  let vector = if queryVector == @json.null { keyword_embedding(query) } else { queryVector }
  let preparedVector = prepare_vector(vector)
  let queryKeywords = rag_query_keywords(query)
  let contentVariants : Map[String, Array[String]] = Map([])
  let seenDocuments : Map[String, Bool] = Map([])
  for row in rows {
    let key = s(row, "scope") + "\n" + s(row, "title")
    let documentKey = key + "\n" + s(row, "document_id")
    if !seenDocuments.get(documentKey).unwrap_or(false) {
      seenDocuments[documentKey] = true
      let variants = contentVariants.get(key).unwrap_or([])
      let content = s(row, "content")
      if !variants.contains(content) { variants.push(content) }
      contentVariants[key] = variants
    }
  }
  let scored : Array[Json] = []
  for row in rows {
    let conflict = contentVariants.get(s(row, "scope") + "\n" + s(row, "title")).unwrap_or([]).length() > 1
    let lexical = rag_lexical_hit_keywords(row, queryKeywords)
    let score = if s(row, "embedding_model") == queryModel {
      similarity_score_prepared(preparedVector, get(row, "embedding"), lexical)
    } else if lexical {
      20
    } else {
      0
    }
    if score >= 20 {
      scored.push(join(select_fields(row, ["document_id", "seq", "content", "title", "file_name", "scope", "embedding_model", "created", "revision", "index_version", "stale"]), { "id": s(row, "document_id") + "#" + n(row, "seq").to_string(), "score": score, "conflict": conflict }))
    }
  }
  scored.sort_by((left, right) => n(right, "score") - n(left, "score"))
  let output : Array[Json] = []
  for item in scored {
    if output.length() >= limit { break }
    output.push(item)
  }
  output
}

///|
/// Keywords present in the query, computed once per retrieval instead of
/// rescanning the whole query for every candidate chunk.
fn rag_query_keywords(query : String) -> Array[String] {
  let matched : Array[String] = []
  for keyword in embedding_keywords {
    if query.contains(keyword) { matched.push(keyword) }
  }
  matched
}

///|
/// Tests whether `needle` occurs in `left + right` without materializing the
/// concatenated string. Matches wholly inside one side take the normal fast
/// path; only a match straddling the join needs a short suffix/prefix compare.
fn rag_joined_contains(left : String, right : String, needle : String) -> Bool {
  if left.contains(needle) || right.contains(needle) { return true }
  let n = needle.length()
  if n <= 1 { return false }
  let leftLen = left.length()
  let rightLen = right.length()
  if n > leftLen + rightLen { return false }
  let minLeft = if n > rightLen { n - rightLen } else { 1 }
  let maxLeft = if leftLen < n - 1 { leftLen } else { n - 1 }
  if minLeft > maxLeft { return false }
  for split in minLeft..<(maxLeft + 1) {
    if left[leftLen - split:] == needle[:split] &&
      right[:n - split] == needle[split:] {
      return true
    }
  }
  false
}

///|
fn rag_lexical_hit_keywords(row : Json, keywords : Array[String]) -> Bool {
  if keywords.is_empty() { return false }
  let title = s(row, "title")
  let content = s(row, "content")
  for keyword in keywords {
    if rag_joined_contains(title, content, keyword) { return true }
  }
  false
}

fn rag_cosine_qdrant_score(cosine : Double, lexical : Bool) -> Int32 {
  let raw = (cosine * 80.0).to_int()
  let base = if raw < 0 { 0 } else if raw > 80 { 80 } else { raw }
  let score = base + (if lexical { 20 } else { 0 })
  if score > 100 { 100 } else if score < 0 { 0 } else { score }
}

fn chunk_row_key(row : Json) -> String {
  s(row, "document_id") + "#" + n(row, "seq").to_string()
}

async fn knowledge_query_with_stores(
  a : Json,
  query : String,
  scope : String,
  limit : Int32,
  queryEmbedded : Json,
  queryConfigId : String,
) -> (Array[Json], String) {
  let rows = knowledge_authorized_rows(a, scope)
  let groupVectors : Map[String, Json] = Map([])
  groupVectors["local"] = keyword_embedding(query)
  let qVector = arr(get(queryEmbedded, "vectors"))[0]
  let primaryKey = rag_embedding_group_key({ "embedding_config_id": queryConfigId, "embedding_model": s(queryEmbedded, "model") })
  groupVectors[primaryKey] = qVector
  if !queryConfigId.is_empty() && queryConfigId != "local" {
    let modelKey = "model:" + s(queryEmbedded, "model")
    if !groupVectors.contains(modelKey) { groupVectors[modelKey] = qVector }
  }

  let groupKeys : Array[String] = []
  for row in rows {
    let key = rag_embedding_group_key(row)
    if !groupKeys.contains(key) { groupKeys.push(key) }
  }
  let mut extraEmbeds = 0
  for key in groupKeys {
    if groupVectors.contains(key) || key == "local" || extraEmbeds >= 3 { continue }
    let mut resolvedConfigId = ""
    if key.has_prefix("cfg:") {
      resolvedConfigId = key[4:].to_owned()
    } else if key.has_prefix("model:") {
      let cfg = embedding_config_by_model_name(key[6:].to_owned()) catch { _ => @json.null }
      resolvedConfigId = s(cfg, "id")
    }
    if resolvedConfigId.is_empty() { continue }
    extraEmbeds += 1
    let embedded = embed_texts_for([query], resolvedConfigId) catch { _ => @json.null }
    if embedded != @json.null && !arr(get(embedded, "vectors")).is_empty() {
      groupVectors[key] = arr(get(embedded, "vectors"))[0]
    }
  }

  let queryKeywords = rag_query_keywords(query)
  let groupPrepared : Map[String, PreparedVector] = Map([])
  for gKey, gVector in groupVectors {
    groupPrepared[gKey] = prepare_vector(gVector)
  }
  let rowMap : Map[String, Json] = Map([])
  let scoreMap : Map[String, Int32] = Map([])
  let lexicalMap : Map[String, Bool] = Map([])
  let pointToChunk : Map[String, String] = Map([])
  let collectionOrder : Array[String] = []
  let collectionGroup : Map[String, String] = Map([])
  let collectionStore : Map[String, String] = Map([])
  for row in rows {
    let key = chunk_row_key(row)
    rowMap[key] = row
    let gKey = rag_embedding_group_key(row)
    let lexical = rag_lexical_hit_keywords(row, queryKeywords)
    lexicalMap[key] = lexical
    let pgScore = match groupPrepared.get(gKey) {
      Some(prepared) => similarity_score_prepared(prepared, get(row, "embedding"), lexical)
      None => if lexical { 20 } else { 0 }
    }
    scoreMap[key] = pgScore
    let storeId = s(row, "vector_store_id")
    let collection = s(get(row, "vector_info"), "collection")
    if s(row, "vector_status") == "qdrant" && storeId != "postgres" && valid_qdrant_collection_name(collection) {
      pointToChunk[rag_point_id(s(row, "document_id"), n(row, "seq"))] = key
      let ck = storeId + "\n" + collection
      if !collectionGroup.contains(ck) {
        collectionOrder.push(ck)
        collectionGroup[ck] = gKey
        collectionStore[ck] = storeId
      }
    }
  }

  let qdrantHit : Map[String, Bool] = Map([])
  let mut qdrantFailed = false
  let mut qdrantSucceeded = false
  let searchLimit = if limit * 8 > 32 { if limit * 8 > 256 { 256 } else { limit * 8 } } else { 32 }
  let grantedScopes = strings(get(a, "person_scopes")).filter(item => allowed(a, item))
  for i in 0..<collectionOrder.length() {
    if i >= 2 { break }
    let ck = collectionOrder[i]
    let storeId = collectionStore.get(ck).unwrap_or("")
    let parts = ck.split("\n").to_array()
    let collection = if parts.length() > 1 { parts[1].to_owned() } else { "" }
    let config = qdrant_config_by_id(storeId) catch { _ => @json.null }
    if config == @json.null { qdrantFailed = true; continue }
    let vector = match groupVectors.get(collectionGroup.get(ck).unwrap_or("")) {
      Some(v) => v
      None => continue
    }
    let searchOutcome = try {
      (true, qdrant_search_points(config, collection, vector, s(a, "department"), grantedScopes, system_admin(a), searchLimit))
    } catch {
      _ => (false, [])
    }
    if !searchOutcome.0 { qdrantFailed = true; continue }
    qdrantSucceeded = true
    for item in searchOutcome.1 {
      let pointId = s(item, "id")
      let chunkKey = pointToChunk.get(pointId).unwrap_or("")
      if chunkKey.is_empty() || !rowMap.contains(chunkKey) { continue }
      let qScore = rag_cosine_qdrant_score(rag_score_double(get(item, "score")), lexicalMap.get(chunkKey).unwrap_or(false))
      if qScore > scoreMap.get(chunkKey).unwrap_or(0) { scoreMap[chunkKey] = qScore }
      qdrantHit[chunkKey] = true
    }
  }

  let contentVariants : Map[String, Array[String]] = Map([])
  let seenDocuments : Map[String, Bool] = Map([])
  for row in rows {
    let key = s(row, "scope") + "\n" + s(row, "title")
    let documentKey = key + "\n" + s(row, "document_id")
    if !seenDocuments.get(documentKey).unwrap_or(false) {
      seenDocuments[documentKey] = true
      let variants = contentVariants.get(key).unwrap_or([])
      let content = s(row, "content")
      if !variants.contains(content) { variants.push(content) }
      contentVariants[key] = variants
    }
  }
  let scored : Array[Json] = []
  for chunkKey, row in rowMap {
    let score = scoreMap.get(chunkKey).unwrap_or(0)
    if score < 20 { continue }
    let conflict = contentVariants.get(s(row, "scope") + "\n" + s(row, "title")).unwrap_or([]).length() > 1
    scored.push(join(select_fields(row, ["document_id", "seq", "content", "title", "file_name", "scope", "embedding_model", "created", "revision", "index_version", "stale"]), {
      "id": chunkKey,
      "score": score,
      "conflict": conflict,
      "vectorSource": if qdrantHit.get(chunkKey).unwrap_or(false) { "qdrant" } else { "postgres" },
    }))
  }
  scored.sort_by((left, right) => n(right, "score") - n(left, "score"))
  let output : Array[Json] = []
  for item in scored {
    if output.length() >= limit { break }
    output.push(item)
  }
  let backend = if qdrantFailed || (!collectionOrder.is_empty() && !qdrantSucceeded) {
    "postgres-fallback"
  } else if qdrantSucceeded {
    "qdrant"
  } else {
    "postgres"
  }
  (output, backend)
}

async fn knowledge_query_remote(a : Json, query : String, scope : String, limit : Int32) -> (Array[Json], String, String) {
  let embedded = try {
    embed_texts_for([query], "")
  } catch {
    _ => local_keyword_embed_result([query])
  }
  let (items, backend) = knowledge_query_with_stores(a, query, scope, limit, embedded, s(embedded, "configId"))
  (items, s(embedded, "model"), backend)
}

async fn rag_search(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["query", "scope"])
  let a = transaction(() => authenticate(req))
  console_only(a)
  let query = required(input, "query", limit=3000)
  let scope = s(input, "scope")
  if !scope.is_empty() { need(a, scope) }
  let (output, model, vectorBackend) = knowledge_query_remote(a, query, scope, 6)
  {
    "items": Json::array(output),
    "embeddingModel": model,
    "vectorBackend": vectorBackend,
    "rerank": "权限复核 + 向量语义匹配 + 关键词加权精排",
  }
}

fn delete_rag_document(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  ignore(db("update bridge.rag_documents set status='revoked',vector_status=case when vector_status='qdrant' then 'cleanup_pending' else vector_status end where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'", args={ "id": id, "department": s(a, "department") }))
  event(s(a, "subject"), id, "rag.document.revoke")
  rag_documents(a)
}

///|
/// Chunk rows per INSERT statement. A document can split into up to 500
/// chunks; one statement per chunk meant up to 500 synchronous round trips on
/// the shared connection. Bounded batches keep each JSON parameter small while
/// replacing the per-chunk loop with a handful of set-based inserts.
const RAG_CHUNK_INSERT_BATCH : Int32 = 100

///|
fn rag_chunk_insert_sql() -> String {
  "insert into bridge.rag_chunks(document_id,seq,content,embedding) select ($1::jsonb->>'document')::uuid,(value->>'seq')::int,value->>'content',value->'embedding' from jsonb_array_elements($1::jsonb->'chunks') as e(value)"
}

///|
/// Split indexed chunks into bounded INSERT payloads, preserving `seq` order
/// and the exact content/embedding values produced by the indexer.
fn rag_chunk_insert_batches(
  documentId : String,
  chunks : Array[String],
  vectors : Array[Json],
) -> Array[Json] {
  let count = chunks.length()
  let batches : Array[Json] = []
  let mut offset = 0
  while offset < count {
    let end = if offset + RAG_CHUNK_INSERT_BATCH < count {
      offset + RAG_CHUNK_INSERT_BATCH
    } else {
      count
    }
    let rows : Array[Json] = []
    for i in offset..<end {
      let row : Json = {
        "seq": i,
        "content": chunks[i],
        "embedding": vectors[i],
      }
      rows.push(row)
    }
    let batch : Json = { "document": documentId, "chunks": Json::array(rows) }
    batches.push(batch)
    offset = end
  }
  batches
}

///|
fn rag_insert_chunks(
  documentId : String,
  chunks : Array[String],
  vectors : Array[Json],
) -> Unit raise {
  let sql = rag_chunk_insert_sql()
  for payload in rag_chunk_insert_batches(documentId, chunks, vectors) {
    ignore(db(sql, args=payload))
  }
}

///|
fn validate_chunk_count(chunks : Array[String]) -> Unit raise {
  check(!chunks.is_empty() && chunks.length() <= 500, 422, "CHUNK_LIMIT")
}

///|
async fn execute_rag_import(r : Json) -> Json {
  ignore(authorized(r))
  let input = get(get(r, "data"), "input")
  let uploadId = s(input, "uploadId")
  let documentId = s(input, "documentId")
  let upload = db("select to_jsonb(u) from bridge.rag_uploads u where id=($1::jsonb->>'id')::uuid and document_id=($1::jsonb->>'document')::uuid", args={ "id": uploadId, "document": documentId })
  check(upload != @json.null && s(upload, "binding") == s(r, "binding") && s(upload, "department") == s(r, "department"), 404, "UPLOAD_NOT_FOUND")
  errdefer {
    ignore(db("update bridge.rag_documents set status='failed',error='INDEXING_FAILED' where id=($1::jsonb->>'document')::uuid and status='processing'", args={ "document": documentId }) catch { _ => @json.null })
    ignore(db("update bridge.rag_uploads set state='FAILED' where id=($1::jsonb->>'id')::uuid and state='QUEUED'", args={ "id": uploadId }) catch { _ => @json.null })
  }
  let parts = strings(db("select coalesce(jsonb_agg(c.content order by c.seq),'[]') from bridge.rag_upload_chunks c where upload_id=($1::jsonb->>'id')::uuid", args={ "id": uploadId }))
  check(parts.length() == n(upload, "total_chunks"), 422, "UPLOAD_INCOMPLETE")
  let chunks = split_chunks(parts.join("\n"), s(upload, "split_method"))
  validate_chunk_count(chunks)
  let modelName = try {
    let embedded = embed_texts_for(chunks, s(upload, "embedding_config_id"))
    let resultModel = s(embedded, "model")
    let vectors = arr(get(embedded, "vectors"))
    ignore(validate_embedding_vectors(vectors, chunks.length()))
    ignore(transaction(() => {
      ignore(authorized(r))
      let current = db("select to_jsonb(d) from bridge.rag_documents d where id=($1::jsonb->>'document')::uuid and status='processing' for update", args={ "document": documentId })
      check(current != @json.null, 409, "DOCUMENT_STATE_CHANGED")
      ignore(db("delete from bridge.rag_chunks where document_id=($1::jsonb->>'document')::uuid", args={ "document": documentId }))
      rag_insert_chunks(documentId, chunks, vectors)
      ignore(db(
        "update bridge.rag_documents set status='ready',embedding_model=$1::jsonb->>'model',embedding_config_id=$1::jsonb->>'configId',vector_status='postgres',vector_error='',index_version=gen_random_uuid(),error='' where id=($1::jsonb->>'document')::uuid",
        args={ "document": documentId, "model": s(embedded, "model"), "configId": if s(embedded, "configId") == "local" { "" } else { s(embedded, "configId") } },
      ))
      ignore(db("update bridge.rag_uploads set state='COMPLETED' where id=($1::jsonb->>'id')::uuid", args={ "id": uploadId }))
      event("worker", documentId, "rag.document.indexed", details={ "chunks": chunks.length(), "embeddingModel": s(embedded, "model"), "uploadId": uploadId })
      @json.null
    }))
    resultModel
  } catch {
    Reject(_, code) => {
      mark_rag_index_failed(documentId, uploadId, code)
      raise Reject(502, code)
    }
    _ => {
      mark_rag_index_failed(documentId, uploadId, "RAG_INDEX_FAILED")
      raise Reject(502, "RAG_INDEX_FAILED")
    }
  }
  let vectorStatus = rag_sync_qdrant_after_index(documentId) catch { _ => "postgres_fallback" }
  {
    "status": "COMPLETED",
    "documentId": documentId,
    "uploadId": uploadId,
    "chunks": chunks.length(),
    "embeddingModel": modelName,
    "vectorStatus": vectorStatus,
  }
}
