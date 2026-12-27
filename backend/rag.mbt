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

///|
fn vector_norm_sq(value : Json) -> Int64 {
  let mut total = 0L
  for item in arr(value) {
    let number = vector_int(item)
    total += (number * number).to_int64()
  }
  total
}

///|
fn similarity_score(left : Json, right : Json, lexical : Bool) -> Int32 {
  let norm = @math.pow(vector_norm_sq(left).to_double(), 0.5) * @math.pow(vector_norm_sq(right).to_double(), 0.5)
  let semantic = if norm == 0.0 { 0 } else { (vector_dot(left, right).to_double() / norm * 80.0).to_int() }
  let score = semantic + (if lexical { 20 } else { 0 })
  if score < 0 { 0 } else if score > 100 { 100 } else { score }
}

fn vector_dot(a : Json, b : Json) -> Int64 {
  let left = arr(a)
  let right = arr(b)
  let mut total = 0L
  let size = if left.length() < right.length() { left.length() } else { right.length() }
  for i in 0..<size {
    total += (vector_int(left[i]) * vector_int(right[i])).to_int64()
  }
  total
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
fn hybrid_chunks(text : String) -> Array[String] {
  let normalized = text
    .replace(old="\r\n", new="\n")
    .replace(old="\r", new="\n")
    .replace(old="。", new="。\n")
    .replace(old="！", new="！\n")
    .replace(old="？", new="？\n")
    .replace(old="；", new="；\n")
    .replace(old=". ", new=". \n")
  let output : Array[String] = []
  let mut current = ""
  for raw in normalized.split("\n").to_array() {
    let unit = raw.trim().to_owned()
    if unit.is_empty() { continue }
    if unit.length() > 900 {
      if !current.is_empty() {
        output.push(current)
        current = ""
      }
      for piece in fixed_chunks(unit) { output.push(piece) }
      continue
    }
    if !current.is_empty() && current.length() + unit.length() + 1 > 900 {
      output.push(current)
      let available = 900 - unit.length() - 1
      let overlapSize = if available < 0 { 0 } else if available < 150 { available } else { 150 }
      let overlap = overlap_suffix(current, overlapSize)
      current = if overlap.is_empty() { unit } else { overlap + "\n" + unit }
    } else {
      current = if current.is_empty() { unit } else { current + "\n" + unit }
    }
  }
  if !current.is_empty() { output.push(current) }
  if output.is_empty() { fixed_chunks(text) } else { output }
}

///|
fn split_chunks(text : String, splitMethod : String) -> Array[String] {
  if splitMethod == "fixed" { return fixed_chunks(text) }
  if splitMethod == "hybrid" { return hybrid_chunks(text) }
  let normalized = text.replace(old="\r\n", new="\n").replace(old="。", new="。\n").replace(old="；", new="；\n")
  let output : Array[String] = []
  let mut current = ""
  for raw in normalized.split("\n").to_array() {
    let part = raw.trim().to_owned()
    if part.is_empty() { continue }
    if part.length() > 900 {
      if !current.is_empty() { output.push(current); current = "" }
      for chunk in fixed_chunks(part) { output.push(chunk) }
    } else if current.length() + part.length() > 700 && !current.is_empty() {
      output.push(current)
      current = part
    } else {
      current = if current.is_empty() { part } else { current + "\n" + part }
    }
  }
  if !current.is_empty() { output.push(current) }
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
async fn embed_texts(texts : Array[String]) -> Json {
  let config = try { embedding_config() } catch { _ => @json.null }
  if config != @json.null {
    try {
      let token = s(config, "token")
      let url = embedding_endpoint(s(config, "url"))
      check(valid_model_url(url, "openai-compatible"), 503, "EMBEDDING_CONFIGURATION")
      let proxy = outbound_proxy(OutboundModel, url)
      let conn = @http.post_stream(url, headers={
        "Content-Type": "application/json",
        "Authorization": "Bearer " + token,
      }, proxy~)
      defer conn.close()
      conn.write(@utf8.encode(({ "model": s(config, "model"), "input": texts } : Json).stringify()))
      let response = conn.end_request()
      check(response.code == 200, 502, "EMBEDDING_UPSTREAM")
      let buf = @buffer.Buffer()
      while conn.read() is Some(part) {
        check(buf.length() + part.length() <= 4194304, 502, "EMBEDDING_LIMIT")
        buf.write_bytesview(part)
      }
      let payload = @json.parse(@utf8.decode(buf.to_bytes()), reject_duplicate_keys=true)
      let data = arr(get(payload, "data"))
      check(data.length() == texts.length(), 502, "EMBEDDING_COUNT")
      return {
        "model": s(config, "model"),
        "vectors": Json::array(data.map(item => get(item, "embedding"))),
      }
    } catch {
      _ => ()
    }
  }
  {
    "model": "local-keywords-v1",
    "vectors": Json::array(texts.map(keyword_embedding)),
  }
}

///|
fn rag_documents(a : Json) -> Json raise {
  console_only(a)
  let rows = arr(db(
    "select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'title',d.title,'fileName',d.file_name,'scope',d.scope,'sourceRef',d.source_ref,'splitMethod',d.split_method,'embeddingModel',d.embedding_model,'status',d.status,'revision',d.revision,'indexVersion',d.index_version,'error',d.error,'created',d.created,'chunkCount',(select count(*) from bridge.rag_chunks c where c.document_id=d.id)) order by created desc),'[]') from bridge.rag_documents d where department=$1::jsonb->>'department'",
    args={ "department": s(a, "department") },
  ))
  Json::array(rows.filter(row => allowed(a, s(row, "scope"))))
}

///|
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
  select_fields(row, ["id", "scope", "title", "file_name", "split_method", "total_chunks", "total_bytes", "state", "document_id", "execution_id", "created", "expires"])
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
  exact(b, ["title", "fileName", "splitMethod", "scope", "totalChunks", "totalBytes"])
  let scope = required(b, "scope")
  need(a, scope)
  ignore(required(b, "title", limit=300))
  ignore(required(b, "fileName", limit=300))
  let splitMethod = required(b, "splitMethod", limit=20)
  check(["fixed", "semantic", "hybrid"].contains(splitMethod), 422, "CHUNK_METHOD_INVALID")
  let chunks = n(b, "totalChunks")
  let bytes = n(b, "totalBytes")
  check(chunks >= 1 && chunks <= 256 && bytes >= 1 && bytes <= 1048576, 422, "UPLOAD_LIMIT")
  let row = db(
    "insert into bridge.rag_uploads as u(binding,department,scope,title,file_name,split_method,total_chunks,total_bytes) select ($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->>'scope',$1::jsonb->>'title',$1::jsonb->>'fileName',$1::jsonb->>'splitMethod',($1::jsonb->>'totalChunks')::int,($1::jsonb->>'totalBytes')::int returning to_jsonb(u)",
    args=join(b, { "binding": s(a, "id"), "department": s(a, "department") }),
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
    "insert into bridge.rag_documents(department,scope,title,file_name,split_method,embedding_model,status) select $1::jsonb->>'department',$1::jsonb->>'scope',$1::jsonb->>'title',$1::jsonb->>'file_name',$1::jsonb->>'split_method','pending','processing' from bridge.rag_uploads where id=($1::jsonb->>'id')::uuid returning jsonb_build_object('id',id,'title',title)",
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
  exact(input, ["title", "fileName", "content", "splitMethod", "scope"])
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
      })
      ignore(save_rag_upload_chunk(a, s(upload, "id"), { "seq": 0, "content": content, "sha256": content_sha256(content) }))
      complete_rag_upload(a, s(upload, "id"), {})
    })
  })
}

///|
fn knowledge_query(a : Json, query : String, scope : String, limit : Int32, queryVector~ : Json = @json.null, queryModel~ : String = "local-keywords-v1") -> Array[Json] raise {
  let granted = strings(get(a, "person_scopes")).filter(item => allowed(a, item))
  let rows = arr(db(
    "select coalesce(jsonb_agg(to_jsonb(x)),'[]') from (select c.document_id,c.seq,c.content,c.embedding,d.title,d.file_name,d.scope,d.embedding_model,d.created,d.revision,d.index_version,(d.created<now()-interval '365 days') as stale from bridge.rag_chunks c join bridge.rag_documents d on d.id=c.document_id where d.department=$1::jsonb->>'department' and d.status='ready' and ($1::jsonb->>'systemAdmin'='true' or d.scope in (select jsonb_array_elements_text($1::jsonb->'granted'))) and ($1::jsonb->>'scope'='' or d.scope=$1::jsonb->>'scope') limit 5000)x",
    args={ "department": s(a, "department"), "granted": granted, "scope": scope, "systemAdmin": system_admin(a) },
  ))
  let vector = if queryVector == @json.null { keyword_embedding(query) } else { queryVector }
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
    let haystack = s(row, "title") + s(row, "content")
    let conflict = contentVariants.get(s(row, "scope") + "\n" + s(row, "title")).unwrap_or([]).length() > 1
    let lexical = embedding_keywords.iter().any(keyword => query.contains(keyword) && haystack.contains(keyword))
    let score = if s(row, "embedding_model") == queryModel {
      similarity_score(vector, get(row, "embedding"), lexical)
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
async fn knowledge_query_remote(a : Json, query : String, scope : String, limit : Int32) -> (Array[Json], String) {
  let embedded = embed_texts([query])
  let vector = arr(get(embedded, "vectors"))[0]
  let model = s(embedded, "model")
  (knowledge_query(a, query, scope, limit, queryVector=vector, queryModel=model), model)
}

///|
async fn rag_search(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["query", "scope"])
  let a = transaction(() => authenticate(req))
  console_only(a)
  let query = required(input, "query", limit=3000)
  let scope = s(input, "scope")
  if !scope.is_empty() { need(a, scope) }
  let (output, model) = knowledge_query_remote(a, query, scope, 6)
  { "items": output, "embeddingModel": model, "rerank": "authorized-filter + compatible-vector + lexical-exact" }
}

///|
fn delete_rag_document(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  ignore(db("update bridge.rag_documents set status='revoked' where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'", args={ "id": id, "department": s(a, "department") }))
  event(s(a, "subject"), id, "rag.document.revoke")
  rag_documents(a)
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
  let embedded = embed_texts(chunks)
  let vectors = arr(get(embedded, "vectors"))
  check(vectors.length() == chunks.length(), 502, "EMBEDDING_COUNT")
  ignore(transaction(() => {
    ignore(authorized(r))
    let current = db("select to_jsonb(d) from bridge.rag_documents d where id=($1::jsonb->>'document')::uuid and status='processing' for update", args={ "document": documentId })
    check(current != @json.null, 409, "DOCUMENT_STATE_CHANGED")
    ignore(db("delete from bridge.rag_chunks where document_id=($1::jsonb->>'document')::uuid", args={ "document": documentId }))
    for i in 0..<chunks.length() {
      ignore(db("insert into bridge.rag_chunks(document_id,seq,content,embedding) select ($1::jsonb->>'document')::uuid,($1::jsonb->>'seq')::int,$1::jsonb->>'content',$1::jsonb->'embedding'", args={ "document": documentId, "seq": i, "content": chunks[i], "embedding": vectors[i] }))
    }
    ignore(db("update bridge.rag_documents set status='ready',embedding_model=$1::jsonb->>'model',index_version=gen_random_uuid(),error='' where id=($1::jsonb->>'document')::uuid", args={ "document": documentId, "model": s(embedded, "model") }))
    ignore(db("update bridge.rag_uploads set state='COMPLETED' where id=($1::jsonb->>'id')::uuid", args={ "id": uploadId }))
    event("worker", documentId, "rag.document.indexed", details={ "chunks": chunks.length(), "embeddingModel": s(embedded, "model"), "uploadId": uploadId })
    @json.null
  }))
  { "status": "COMPLETED", "documentId": documentId, "uploadId": uploadId, "chunks": chunks.length(), "embeddingModel": s(embedded, "model") }
}
