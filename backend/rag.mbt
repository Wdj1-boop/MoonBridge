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
  while start < text.length() && output.length() < 500 {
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
      let conn = @http.post_stream(url, headers={
        "Content-Type": "application/json",
        "Authorization": "Bearer " + token,
      })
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
    "select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'title',d.title,'fileName',d.file_name,'scope',d.scope,'splitMethod',d.split_method,'embeddingModel',d.embedding_model,'status',d.status,'created',d.created,'chunkCount',(select count(*) from bridge.rag_chunks c where c.document_id=d.id)) order by created desc),'[]') from bridge.rag_documents d where department=$1::jsonb->>'department'",
    args={ "department": s(a, "department") },
  ))
  Json::array(rows.filter(row => allowed(a, s(row, "scope"))))
}

///|
async fn rag_import(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["title", "fileName", "content", "splitMethod", "scope"])
  let a = transaction(() => authenticate(req))
  console_only(a)
  let scope = required(input, "scope")
  need(a, scope)
  let title = required(input, "title", limit=300)
  let fileName = required(input, "fileName", limit=300)
  let content = required(input, "content", limit=1000000)
  let splitMethod = required(input, "splitMethod", limit=20)
  check(["fixed", "semantic", "hybrid"].contains(splitMethod), 422, "CHUNK_METHOD_INVALID")
  let chunks = split_chunks(content, splitMethod)
  check(!chunks.is_empty() && chunks.length() <= 500, 422, "CHUNK_LIMIT")
  let embedded = embed_texts(chunks)
  let vectors = arr(get(embedded, "vectors"))
  check(vectors.length() == chunks.length(), 502, "EMBEDDING_COUNT")
  transaction(() => {
    let fresh = authenticate(req)
    need(fresh, scope)
    let document = db(
      "insert into bridge.rag_documents(department,scope,title,file_name,split_method,embedding_model) select $1::jsonb->>'department',$1::jsonb->>'scope',$1::jsonb->>'title',$1::jsonb->>'fileName',$1::jsonb->>'splitMethod',$1::jsonb->>'model' returning jsonb_build_object('id',id,'title',title)",
      args={ "department": s(fresh, "department"), "scope": scope, "title": title, "fileName": fileName, "splitMethod": splitMethod, "model": s(embedded, "model") },
    )
    let id = s(document, "id")
    for i in 0..<chunks.length() {
      ignore(db(
        "insert into bridge.rag_chunks(document_id,seq,content,embedding) select ($1::jsonb->>'document')::uuid,($1::jsonb->>'seq')::int,$1::jsonb->>'content',$1::jsonb->'embedding'",
        args={ "document": id, "seq": i, "content": chunks[i], "embedding": vectors[i] },
      ))
    }
    event(s(fresh, "subject"), id, "rag.document.import", details={ "chunks": chunks.length(), "splitMethod": splitMethod, "embeddingModel": s(embedded, "model") })
    join(document, { "chunks": chunks.length(), "embeddingModel": s(embedded, "model") })
  })
}

///|
async fn rag_search(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["query", "scope"])
  let a = transaction(() => authenticate(req))
  console_only(a)
  let query = required(input, "query", limit=3000)
  let scope = s(input, "scope")
  if !scope.is_empty() { need(a, scope) }
  let embedded = embed_texts([query])
  let vector = arr(get(embedded, "vectors"))[0]
  let rows = arr(db(
    "select coalesce(jsonb_agg(to_jsonb(x)),'[]') from (select c.id,c.document_id,c.seq,c.content,c.embedding,d.title,d.file_name,d.scope from bridge.rag_chunks c join bridge.rag_documents d on d.id=c.document_id where d.department=$1::jsonb->>'department' and d.status='ready')x",
    args={ "department": s(a, "department") },
  ))
  let scored : Array[Json] = []
  for row in rows {
    if !scope.is_empty() && s(row, "scope") != scope { continue }
    if !allowed(a, s(row, "scope")) { continue }
    let lexical = embedding_keywords.iter().any(keyword => query.contains(keyword) && s(row, "content").contains(keyword))
    let score = similarity_score(vector, get(row, "embedding"), lexical)
    scored.push(join(select_fields(row, ["document_id", "seq", "content", "title", "file_name", "scope"]), { "score": score }))
  }
  scored.sort_by((left, right) => n(right, "score") - n(left, "score"))
  let output : Array[Json] = []
  for item in scored {
    if output.length() >= 6 { break }
    output.push(item)
  }
  { "items": output, "embeddingModel": s(embedded, "model"), "rerank": "vector-dot + lexical-exact" }
}

///|
fn delete_rag_document(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  ignore(db("delete from bridge.rag_documents where id=($1::jsonb->>'id')::uuid", args={ "id": id }))
  event(s(a, "subject"), id, "rag.document.delete")
  rag_documents(a)
}
