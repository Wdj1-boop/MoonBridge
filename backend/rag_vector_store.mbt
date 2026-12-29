///| External vector store (Qdrant) integration with PostgreSQL fallback.

const RAG_VECTOR_CLEANUP_INTERVAL_MS : Int32 = 3000

fn rag_string_list(items : Array[String]) -> Array[Json] {
  items.map(item => Json::string(item))
}

///|
fn rag_embedding_group_key(row : Json) -> String {
  let configId = s(row, "embedding_config_id")
  if configId == "local" { return "local" }
  if !configId.is_empty() {
    return "cfg:" + configId
  }
  let model = s(row, "embedding_model")
  if model.is_empty() || model == "local-keywords-v1" || model == "legacy-lexical-v1" {
    return "local"
  }
  "model:" + model
}

fn hex_char_from_nibble(value : Int) -> Char {
  let nibble = value & 15
  if nibble < 10 {
    (48 + nibble).to_char().unwrap_or('0')
  } else {
    (87 + nibble).to_char().unwrap_or('a')
  }
}

///|
/// Deterministic point UUID derived from the document UUID nibbles XORed with
/// the chunk sequence (bijective per seq within a document, zero DB dependency).
/// Set version=5 and variant=8 nibbles to form a valid UUID for Qdrant.
///
/// Qdrant-backed retrieval derives one point id per candidate chunk and the
/// indexer derives one per stored chunk, so this runs thousands of times per
/// request. Parse the first 32 lowercase hex digits straight into a fixed
/// nibble array and format once with a pre-sized builder: no per-call digit
/// table, intermediate slice arrays or string concatenations.
fn rag_point_id(documentId : String, seq : Int32) -> String {
  let nibbles : FixedArray[Int] = FixedArray::make(32, 0)
  let mut count = 0
  for c in documentId {
    if count >= 32 {
      break
    }
    let code = c.to_int()
    if code >= 48 && code <= 57 {
      nibbles[count] = code - 48
      count += 1
    } else if code >= 97 && code <= 102 {
      nibbles[count] = code - 87
      count += 1
    }
  }
  let seqCode = seq.to_int() & 0xffff
  for k in 0..<4 {
    let position = 28 + k
    let shift = (3 - k) * 4
    nibbles[position] = nibbles[position] ^ ((seqCode >> shift) & 15)
  }
  nibbles[12] = 5
  nibbles[16] = 8
  let out = StringBuilder(capacity=36)
  for i in 0..<32 {
    if i == 8 || i == 12 || i == 16 || i == 20 {
      out.write_char('-')
    }
    out.write_char(hex_char_from_nibble(nibbles[i]))
  }
  out.to_string()
}

///|
fn qdrant_collection_base_sanitize(raw : String) -> String {
  let chars : Array[Char] = []
  for c in raw.trim().to_array() {
    let code = c.to_int()
    let ok = (code >= 'a'.to_int() && code <= 'z'.to_int()) ||
      (code >= 'A'.to_int() && code <= 'Z'.to_int()) ||
      (code >= '0'.to_int() && code <= '9'.to_int()) || c == '_' || c == '-'
    if ok {
      chars.push(c)
    } else if !chars.is_empty() && chars[chars.length() - 1] != '_' {
      chars.push('_')
    }
    if chars.length() >= 48 { break }
  }
  let mut start = 0
  while start < chars.length() && chars[start] == '_' { start += 1 }
  let mut end = chars.length()
  while end > start && chars[end - 1] == '_' { end -= 1 }
  if end <= start { return "moonbridge_kb" }
  String::from_array(chars[start:end].to_owned())
}

///|
fn qdrant_collection_name(base : String, dim : Int32) -> String {
  qdrant_collection_base_sanitize(base) + "_" + dim.to_string()
}

///|
fn valid_qdrant_collection_name(name : String) -> Bool {
  if name.is_empty() || name.length() > 80 { return false }
  for c in name.to_array() {
    let code = c.to_int()
    let ok = (code >= 'a'.to_int() && code <= 'z'.to_int()) ||
      (code >= 'A'.to_int() && code <= 'Z'.to_int()) ||
      (code >= '0'.to_int() && code <= '9'.to_int()) || c == '_' || c == '-'
    if !ok { return false }
  }
  true
}

///|
fn qdrant_payload_filter(department : String, scopes : Array[String], systemAdmin : Bool) -> Json {
  let must : Array[Json] = [{ "key": "department", "match": { "value": department } }]
  if !systemAdmin && !scopes.is_empty() {
    must.push({ "key": "scope", "match": { "any": rag_string_list(scopes) } })
  }
  { "must": Json::array(must) }
}

///|
fn rag_score_double(value : Json) -> Double {
  match value {
    Number(x, ..) => x
    _ => 0.0
  }
}

///|
fn qdrant_config_row_sql() -> String {
  "jsonb_build_object('id',m.id,'provider',m.provider,'url',m.url,'model',m.model,'settings',m.settings,'token',case when m.secret_encrypted is null then '' else public.pgp_sym_decrypt(m.secret_encrypted,$1::jsonb->>'key') end)"
}

///|
fn qdrant_config_by_id(id : String) -> Json raise {
  if id.is_empty() { return @json.null }
  db(
    "select " + qdrant_config_row_sql() + " from bridge.middleware_configs m where m.kind='qdrant' and m.enabled and m.id=$1::jsonb->>'id' limit 1",
    args={ "id": id, "key": model_config_key() },
  )
}

///|
fn qdrant_default_config() -> Json raise {
  db(
    "select " + qdrant_config_row_sql() + " from bridge.middleware_configs m where m.kind='qdrant' and m.enabled order by m.updated desc limit 1",
    args={ "key": model_config_key() },
  )
}

///|
async fn qdrant_http(
  config : Json,
  httpMethod : String,
  pathSuffix : String,
  body : Json,
  timeoutMs : Int32,
) -> (Int32, String) {
  let base = s(config, "url")
  let trimmed = if base.has_suffix("/") { base[:base.length() - 1].to_owned() } else { base }
  let url = trimmed + pathSuffix
  let token = s(config, "token")
  outbound_guarded("service", url, async fn() {
    @async.with_timeout(timeoutMs, () => {
      let proxy = outbound_proxy(OutboundService, url)
      let headers : @http.Headers = { "Content-Type": "application/json" }
      if !token.is_empty() { headers["api-key"] = token }
      let conn = @http.request_stream(@http.RequestMethod::Extension(httpMethod), url, headers~, proxy~)
      defer conn.close()
      if httpMethod != "GET" && body != @json.null {
        conn.write(@utf8.encode(body.stringify()))
      }
      let response = conn.end_request()
      let buf = @buffer.Buffer()
      while conn.read() is Some(part) {
        check(buf.length() + part.length() <= 4194304, 502, "VECTOR_STORE_LIMIT")
        buf.write_bytesview(part)
      }
      if response.code >= 500 || response.code == 429 {
        raise Reject(502, "VECTOR_STORE_UPSTREAM")
      }
      (response.code, @utf8.decode(buf.to_bytes()))
    })
  })
}

fn qdrant_collection_path(collection : String) -> String raise {
  check(valid_qdrant_collection_name(collection), 422, "VECTOR_STORE_INVALID")
  "/collections/" + collection
}

async fn qdrant_ensure_collection(config : Json, collection : String, dim : Int32) -> Unit {
  let path = qdrant_collection_path(collection)
  let (getCode, _) = qdrant_http(config, "GET", path, @json.null, 5000)
  if getCode >= 200 && getCode < 300 { return }
  if getCode != 404 { raise Reject(502, "VECTOR_STORE_UPSTREAM") }
  let body : Json = { "vectors": { "size": dim, "distance": "Cosine" } }
  let (putCode, _) = qdrant_http(config, "PUT", path, body, 8000)
  check((putCode >= 200 && putCode < 300) || putCode == 409, 502, "VECTOR_STORE_UPSTREAM")
}

async fn qdrant_upsert_batch(config : Json, collection : String, points : Array[Json]) -> Unit {
  let path = qdrant_collection_path(collection) + "/points?wait=true"
  let body : Json = { "points": Json::array(points) }
  let (code, text) = qdrant_http(config, "PUT", path, body, 6000)
  check(code >= 200 && code < 300, 502, "VECTOR_STORE_UPSTREAM")
  if !text.is_empty() {
    let payload = @json.parse(text, reject_duplicate_keys=true) catch { _ => @json.null }
    if payload != @json.null {
      let opState = s(get(payload, "result"), "status")
      check(opState == "completed" || opState == "acknowledged", 502, "VECTOR_STORE_UPSTREAM")
    }
  }
}

///|
async fn qdrant_search_points(
  config : Json,
  collection : String,
  vector : Json,
  department : String,
  scopes : Array[String],
  systemAdmin : Bool,
  limit : Int32,
) -> Array[Json] {
  let path = qdrant_collection_path(collection) + "/points/search"
  let body : Json = {
    "vector": vector,
    "limit": limit,
    "with_payload": false,
    "filter": qdrant_payload_filter(department, scopes, systemAdmin),
  }
  let (code, text) = qdrant_http(config, "POST", path, body, 5000)
  check(code >= 200 && code < 300, 502, "VECTOR_STORE_UPSTREAM")
  let payload = @json.parse(text, reject_duplicate_keys=true)
  arr(get(payload, "result"))
}

async fn qdrant_delete_document_points(config : Json, collection : String, documentId : String) -> Unit {
  let path = qdrant_collection_path(collection) + "/points/delete?wait=true"
  let filter : Json = {
    "must": [{ "key": "documentId", "match": { "value": documentId } }],
  }
  let body : Json = { "filter": filter }
  let (code, _) = qdrant_http(config, "POST", path, body, 6000)
  check(code >= 200 && code < 300, 502, "VECTOR_STORE_UPSTREAM")
}

///|
/// Runs after the authoritative PostgreSQL chunk transaction has committed.
/// External vector store failures never fail the document; they fall back to
/// the already persisted PG vectors and record a human-readable reason.
async fn rag_sync_qdrant_after_index(documentId : String) -> String {
  let doc = db("select to_jsonb(d) from bridge.rag_documents d where id=($1::jsonb->>'id')::uuid", args={ "id": documentId })
  if doc == @json.null { return "postgres" }
  let requested = s(doc, "vector_store_id")
  if requested.is_empty() || requested == "postgres" {
    ignore(db("update bridge.rag_documents set vector_status='postgres',vector_error='' where id=($1::jsonb->>'id')::uuid", args={ "id": documentId }))
    return "postgres"
  }
  let config = if requested == "auto" { qdrant_default_config() } else { qdrant_config_by_id(requested) }
  if config == @json.null {
    let status = if requested == "auto" { "postgres" } else { "postgres_fallback" }
    let message = if requested == "auto" { "" } else { "所选向量库配置未启用或已删除，已自动使用内置向量存储，不影响检索" }
    ignore(db(
      "update bridge.rag_documents set vector_store_id='postgres',vector_status=$1::jsonb->>'status',vector_error=$1::jsonb->>'message' where id=($1::jsonb->>'id')::uuid",
      args={ "id": documentId, "status": status, "message": message },
    ))
    return status
  }
  let targetId = s(config, "id")
  try {
    let chunkRows = arr(db(
      "select coalesce(jsonb_agg(jsonb_build_object('seq',seq,'embedding',embedding) order by seq),'[]') from bridge.rag_chunks where document_id=($1::jsonb->>'id')::uuid",
      args={ "id": documentId },
    ))
    check(!chunkRows.is_empty(), 502, "EMBEDDING_COUNT")
    let dim = arr(get(chunkRows[0], "embedding")).length()
    check(dim > 0, 502, "EMBEDDING_RESPONSE_INVALID")
    let baseName = if !s(config, "model").is_empty() {
      s(config, "model")
    } else if !s(get(config, "settings"), "collection").is_empty() {
      s(get(config, "settings"), "collection")
    } else {
      "moonbridge_kb"
    }
    let collection = qdrant_collection_name(baseName, dim)
    let started = @env.now()
    qdrant_ensure_collection(config, collection, dim)
    let mut offset = 0
    while offset < chunkRows.length() {
      check(@env.now() - started < 22000, 502, "VECTOR_STORE_TIMEOUT")
      let points : Array[Json] = []
      for i in offset..<chunkRows.length() {
        if points.length() >= 64 { break }
        let row = chunkRows[i]
        let seq = n(row, "seq")
        points.push({
          "id": rag_point_id(documentId, seq),
          "vector": get(row, "embedding"),
          "payload": {
            "documentId": documentId,
            "seq": seq,
            "department": s(doc, "department"),
            "scope": s(doc, "scope"),
            "model": s(doc, "embedding_model"),
          },
        })
      }
      qdrant_upsert_batch(config, collection, points)
      offset += points.length()
    }
    let info : Json = {
      "collection": collection,
      "dimension": dim,
      "pointCount": chunkRows.length(),
      "embeddingKey": rag_embedding_group_key(doc),
      "model": s(doc, "embedding_model"),
    }
    ignore(db(
      "update bridge.rag_documents set vector_store_id=$1::jsonb->>'store',vector_status='qdrant',vector_error='',vector_info=$1::jsonb->'info' where id=($1::jsonb->>'id')::uuid",
      args={ "id": documentId, "store": targetId, "info": info },
    ))
    event("worker", documentId, "rag.vector.synced", details={ "storeId": targetId, "collection": collection, "points": chunkRows.length() })
    "qdrant"
  } catch {
    _ => {
      let message = "向量库连接或写入失败，已自动回退到内置向量存储，文档仍可正常检索"
      ignore(db(
        "update bridge.rag_documents set vector_store_id=$1::jsonb->>'store',vector_status='postgres_fallback',vector_error=$1::jsonb->>'message' where id=($1::jsonb->>'id')::uuid",
        args={ "id": documentId, "store": targetId, "message": message },
      ))
      event("worker", documentId, "rag.vector.fallback", details={ "storeId": targetId })
      "postgres_fallback"
    }
  }
}

///|
/// Worker coroutine task: physically removes vector points of revoked documents
/// outside any request transaction. PostgreSQL `status='revoked'` already hides
/// the document immediately; this task only handles external storage hygiene.
async fn rag_vector_maintenance_tick() -> Unit {
  let rows = arr(db(
    "select coalesce(jsonb_agg(to_jsonb(d)),'[]') from (select * from bridge.rag_documents where status='revoked' and vector_status='cleanup_pending' order by created desc limit 4) d",
  ))
  for row in rows {
    let documentId = s(row, "id")
    let collection = s(get(row, "vector_info"), "collection")
    let storeId = s(row, "vector_store_id")
    let config = if valid_qdrant_collection_name(collection) { qdrant_config_by_id(storeId) catch { _ => @json.null } } else { @json.null }
    if config == @json.null {
      ignore(db("update bridge.rag_documents set vector_status='cleanup_skipped' where id=($1::jsonb->>'id')::uuid and vector_status='cleanup_pending'", args={ "id": documentId }))
      continue
    }
    let removed = try {
      qdrant_delete_document_points(config, collection, documentId)
      true
    } catch {
      _ => false
    }
    if removed {
      ignore(db("update bridge.rag_documents set vector_status='qdrant_deleted',vector_error='' where id=($1::jsonb->>'id')::uuid and status='revoked'", args={ "id": documentId }))
      event("worker", documentId, "rag.vector.cleaned", details={ "storeId": storeId })
    } else {
      ignore(db(
        "update bridge.rag_documents set vector_info=vector_info||jsonb_build_object('cleanupAttempts',coalesce((vector_info->>'cleanupAttempts')::int,0)+1),vector_status=case when coalesce((vector_info->>'cleanupAttempts')::int,0)>=7 then 'cleanup_failed' else 'cleanup_pending' end where id=($1::jsonb->>'id')::uuid and vector_status='cleanup_pending'",
        args={ "id": documentId },
      ))
    }
  }
}
