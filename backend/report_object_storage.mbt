///| Report export offload to MinIO object storage with database fallback.

const REPORT_OBJECT_STORAGE_INTERVAL_MS : Int32 = 2000
// Keep offloaded objects comfortably below the 32MB transport/cache cap so any
// offloaded export can always be hydrated and verified on download.
const REPORT_OBJECT_OFFLOAD_MAX_BYTES : Int32 = 25165824

fn minio_storage_config_by_id(id : String) -> Json raise {
  if id.is_empty() { return @json.null }
  db(
    "select jsonb_build_object('id',m.id,'provider',m.provider,'url',m.url,'username',m.username,'model',m.model,'settings',m.settings,'token',case when m.secret_encrypted is null then '' else public.pgp_sym_decrypt(m.secret_encrypted,$1::jsonb->>'key') end) from bridge.middleware_configs m where m.kind='minio' and m.enabled and m.id=$1::jsonb->>'id' limit 1",
    args={ "id": id, "key": model_config_key() },
  )
}

fn minio_storage_default_config() -> Json raise {
  db(
    "select jsonb_build_object('id',m.id,'provider',m.provider,'url',m.url,'username',m.username,'model',m.model,'settings',m.settings,'token',case when m.secret_encrypted is null then '' else public.pgp_sym_decrypt(m.secret_encrypted,$1::jsonb->>'key') end) from bridge.middleware_configs m where m.kind='minio' and m.enabled order by m.updated desc limit 1",
    args={ "key": model_config_key() },
  )
}

fn minio_config_bucket(config : Json) -> String raise {
  let fromSettings = s(get(config, "settings"), "bucket")
  let raw = if !fromSettings.is_empty() { fromSettings } else if !s(config, "model").is_empty() { s(config, "model") } else { "moonbridge" }
  let bucket = s3_normalize_bucket_name(raw)
  check(s3_valid_bucket_name(bucket), 422, "REPORT_EXPORT_STORAGE_INVALID")
  bucket
}

fn minio_config_region(config : Json) -> String {
  let r = s(get(config, "settings"), "region")
  if r.is_empty() || r.contains(" ") || r.contains("/") || !control_free(r) || r.length() > 32 { "us-east-1" } else { r }
}

fn report_object_safe_segment(raw : String) -> String {
  let out : Array[Char] = []
  for c in raw.to_array() {
    let code = c.to_int()
    let ok = (code >= 'a'.to_int() && code <= 'z'.to_int()) || (code >= 'A'.to_int() && code <= 'Z'.to_int()) || (code >= '0'.to_int() && code <= '9'.to_int()) || c == '_' || c == '-'
    if ok { out.push(c) } else { out.push('_') }
    if out.length() >= 48 { break }
  }
  if out.is_empty() { "dept" } else { String::from_array(out) }
}

fn report_object_key_for(exportId : String, runId : String, department : String, fileType : String) -> String {
  "exports/" + report_object_safe_segment(department) + "/" + runId + "/" + exportId + "." + report_export_extension(fileType)
}

async fn minio_s3_ensure_bucket(config : Json, region : String, bucket : String) -> Unit {
  let (code, _) = minio_s3_request(config, region, "PUT", bucket, "", Default::default(), "")
  check((code >= 200 && code < 300) || code == 409, 502, "REPORT_EXPORT_STORAGE_UPSTREAM")
}

async fn minio_s3_put_object(config : Json, region : String, bucket : String, key : String, data : Bytes, mime : String) -> Unit {
  let (code, _) = minio_s3_request(config, region, "PUT", bucket, key, data, mime)
  check(code >= 200 && code < 300, 502, "REPORT_EXPORT_STORAGE_UPSTREAM")
}

async fn minio_s3_get_object(config : Json, region : String, bucket : String, key : String) -> Bytes {
  let (code, bytes) = minio_s3_request(config, region, "GET", bucket, key, Default::default(), "")
  check(code >= 200 && code < 300, 503, "REPORT_EXPORT_STORAGE_UNAVAILABLE")
  bytes
}

async fn minio_s3_delete_object(config : Json, region : String, bucket : String, key : String) -> Unit {
  let (code, _) = minio_s3_request(config, region, "DELETE", bucket, key, Default::default(), "")
  check((code >= 200 && code < 300) || code == 404, 502, "REPORT_EXPORT_STORAGE_UPSTREAM")
}

///|
/// Resolve requested storageBackend option to (objectSyncStatus, minioConfigId).
fn report_resolve_storage_choice(requested : String) -> (String, String) raise {
  if requested == "database" { return ("local", "") }
  if requested.is_empty() || requested == "auto" {
    let cfg = minio_storage_default_config()
    return if cfg == @json.null { ("local", "") } else { ("pending", s(cfg, "id")) }
  }
  if requested == "minio" {
    let cfg = minio_storage_default_config()
    check(cfg != @json.null, 422, "REPORT_EXPORT_STORAGE_INVALID")
    return ("pending", s(cfg, "id"))
  }
  let cfg = minio_storage_config_by_id(requested)
  check(cfg != @json.null, 422, "REPORT_EXPORT_STORAGE_INVALID")
  ("pending", requested)
}

fn report_storage_options(a : Json) -> Json raise {
  console_only(a)
  let rows = arr(db("select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'model',m.model,'settings',m.settings)),'[]'::jsonb) from (select id,model,settings from bridge.middleware_configs where kind='minio' and enabled order by updated desc limit 20) m"))
  let backends : Array[Json] = [
    { "id": "auto", "label": "自动存储（优先对象存储）" },
    { "id": "database", "label": "内置存储（数据库）" },
  ]
  for row in rows {
    let bucket = minio_config_bucket(row)
    backends.push({
      "id": s(row, "id"),
      "label": "MinIO 对象存储 · " + bucket,
    })
  }
  { "backends": Json::array(backends) }
}

///|
/// Shared candidate selector for inline preview reuse and async MinIO
/// pre-hydration. Both callers MUST use this exact predicate and ordering so
/// the hydrated export ID is the one `report_export_preview` later downloads.
fn report_export_reusable_preview_sql() -> String {
  "select jsonb_build_object('id',e.id::text) from bridge.report_exports e where e.run_id=($1::jsonb->>'run')::uuid and e.requested_by=$1::jsonb->>'subject' and e.department=$1::jsonb->>'department' and e.file_type=$1::jsonb->>'fileType' and e.file_status='READY' and e.expires_at>now() and (e.content<>'' or (e.storage_backend='minio' and e.object_sync_status='synced')) order by e.created_at desc limit 1"
}

///|
/// Short-lived bounded cache bridging async pre-request hydration to the
/// synchronous in-transaction download serializer. Never crosses user IDs
/// because keys are export UUIDs populated only after owner/source checks.
let report_object_cache_box : Array[Array[(String, Bytes, UInt64)]] = [[]]
let report_object_error_box : Array[Array[(String, String, UInt64)]] = [[]]

fn report_object_error_put(exportId : String, code : String) -> Unit {
  let now = @env.now()
  let kept = report_object_error_box[0].filter(entry => entry.2 > now && entry.0 != exportId)
  kept.push((exportId, code, now + 120000UL))
  while kept.length() > 16 { ignore(kept.remove(0)) }
  report_object_error_box[0] = kept
}

fn report_object_cache_error(exportId : String) -> String {
  let now = @env.now()
  for entry in report_object_error_box[0] {
    if entry.0 == exportId && entry.2 > now { return entry.1 }
  }
  ""
}

fn report_object_cache_put(exportId : String, data : Bytes) -> Unit {
  let now = @env.now()
  let kept = report_object_cache_box[0].filter(entry => entry.2 > now && entry.0 != exportId)
  if data.length() > 33554432 { return }
  kept.push((exportId, data, now + 120000UL))
  let mut totalBytes = 0
  for entry in kept { totalBytes += entry.1.length() }
  while kept.length() > 8 || totalBytes > 134217728 {
    let removed = kept[0].1.length()
    totalBytes -= removed
    ignore(kept.remove(0))
  }
  report_object_cache_box[0] = kept
  report_object_error_put(exportId, "")
}

fn report_object_cache_evict(exportId : String) -> Unit {
  report_object_cache_box[0] = report_object_cache_box[0].filter(entry => entry.0 != exportId)
}

fn report_object_cache_get(exportId : String) -> Bytes? {
  let now = @env.now()
  for entry in report_object_cache_box[0] {
    if entry.0 == exportId && entry.2 > now { return Some(entry.1) }
  }
  None
}

///|
async fn report_minio_hydrate_before_request(a : Json, exportId : String) -> Unit {
  try {
    if a == @json.null || !valid_uuid(exportId) { return }
    let row = db("select to_jsonb(e) from bridge.report_exports e where e.id=($1::jsonb->>'id')::uuid", args={ "id": exportId })
    if row == @json.null || !report_export_owner_matches(a, row) { return }
    if s(row, "file_status") != "READY" || s(row, "storage_backend") != "minio" ||
      s(row, "object_sync_status") != "synced" || !s(row, "content").is_empty() { return }
    let unexpired = db("select to_jsonb(expires_at>now()) from bridge.report_exports where id=($1::jsonb->>'id')::uuid", args={ "id": exportId })
    if unexpired != Json::boolean(true) { return }
    // Authoritative source-run/column permission check before touching MinIO.
    ignore(report_export_source_context(a, row))
    // Always evict any previously cached copy before re-reading MinIO: a failed
    // fetch or failed integrity check must never fall back to stale bytes.
    report_object_cache_evict(exportId)
    report_object_error_put(exportId, "")
    if n(row, "object_size_bytes") > 33554432 { return }
    let config = minio_storage_config_by_id(s(row, "object_store_id"))
    if config == @json.null {
      report_object_error_put(exportId, "REPORT_EXPORT_STORAGE_UNAVAILABLE")
      return
    }
    let bytes = minio_s3_get_object(config, minio_config_region(config), s(row, "object_bucket"), s(row, "object_key"))
    check(bytes.length() == n(row, "object_size_bytes") && @kernel.sha256_hex(bytes[:]) == s(row, "object_sha256"), 502, "REPORT_EXPORT_STORAGE_CORRUPT")
    report_object_cache_put(exportId, bytes)
  } catch {
    Reject(_, code) if code == "REPORT_EXPORT_STORAGE_CORRUPT" => {
      report_object_error_put(exportId, "REPORT_EXPORT_STORAGE_CORRUPT")
      log_event("report.export.object_hydrate_failed", exportId)
    }
    _ => {
      report_object_error_put(exportId, "REPORT_EXPORT_STORAGE_UNAVAILABLE")
      log_event("report.export.object_hydrate_failed", exportId)
    }
  }
}

fn report_export_preview_path_id(path : String, isPost : Bool) -> String {
  if !isPost { return "" }
  let prefix = "/api/v1/reports/runs/"
  let suffix = "/export-preview"
  if !path.has_prefix(prefix) || !path.has_suffix(suffix) { return "" }
  let middle = path[prefix.length():path.length() - suffix.length()].to_owned()
  if middle.contains("/") || !valid_uuid(middle) { return "" }
  middle
}

fn report_minio_preview_candidate_id(runId : String, fileType : String, a : Json) -> String raise {
  if !valid_uuid(runId) { return "" }
  let normalizedType = if fileType.is_empty() { "CSV" } else { fileType.to_upper() }
  let row = db(report_export_reusable_preview_sql(), args={
    "run": runId,
    "fileType": normalizedType,
    "subject": s(a, "subject"),
    "department": s(a, "department"),
  })
  let id = s(row, "id")
  if id.is_empty() { return "" }
  let full = report_export_row(id)
  if s(full, "storage_backend") == "minio" && s(full, "object_sync_status") == "synced" && s(full, "content").is_empty() {
    id
  } else {
    ""
  }
}

///|
/// Worker background task: async MinIO object deletion for expired exports and
/// async offload of pending database-backed exports. DB content is cleared ONLY
/// after MinIO confirms PUT and only if the export is still READY and unexpired.
async fn report_object_storage_tick() -> Unit {
  // 1) Delete expired MinIO objects.
  let expired = arr(db("select coalesce(jsonb_agg(to_jsonb(e)),'[]') from (select * from bridge.report_exports where storage_backend='minio' and object_bucket<>'' and object_key<>'' and object_sync_status='synced' and (expires_at<=now() or file_status='EXPIRED') order by expires_at limit 3) e"))
  for row in expired {
    let exportId = s(row, "id")
    let config = (try { minio_storage_config_by_id(s(row, "object_store_id")) } catch { _ => @json.null })
    if config == @json.null {
      ignore(db("update bridge.report_exports set object_sync_status='cleanup_skipped',object_error='对象存储配置已移除，外部对象请按桶生命周期策略清理' where id=($1::jsonb->>'id')::uuid and object_sync_status='synced'", args={ "id": exportId }))
      continue
    }
    let deleted = try {
      minio_s3_delete_object(config, minio_config_region(config), s(row, "object_bucket"), s(row, "object_key"))
      true
    } catch { _ => false }
    if deleted {
      ignore(db("update bridge.report_exports set object_sync_status='deleted',object_error='' where id=($1::jsonb->>'id')::uuid and object_sync_status='synced'", args={ "id": exportId }))
      event("worker", s(row, "run_id"), "report.export.object_deleted", details={ "exportId": exportId })
    } else {
      ignore(db("update bridge.report_exports set object_error='过期对象清理暂未成功，后台将继续重试' where id=($1::jsonb->>'id')::uuid", args={ "id": exportId }))
    }
  }

  // 2) Offload pending database exports to MinIO.
  let pending = arr(db("select coalesce(jsonb_agg(to_jsonb(e)),'[]') from (select * from bridge.report_exports where object_sync_status in ('pending','retry') and object_attempts<4 and file_status='READY' and expires_at>now() and content<>'' order by created_at limit 2) e"))
  for row in pending {
    let exportId = s(row, "id")
    let targetId = s(row, "object_store_id")
    let config = (try { if targetId.is_empty() { minio_storage_default_config() } else { minio_storage_config_by_id(targetId) } } catch { _ => @json.null })
    if config == @json.null {
      ignore(db("update bridge.report_exports set object_sync_status='fallback',object_error='对象存储配置未启用或已删除，导出文件已保留在内置数据库，不影响下载' where id=($1::jsonb->>'id')::uuid and object_sync_status in ('pending','retry')", args={ "id": exportId }))
      continue
    }
    let uploaded = try {
      let content = s(row, "content")
      let bytes = if s(row, "file_type") == "CSV" { @utf8.encode(content) } else { @base64.decode(content) }
      check(bytes.length() > 0, 502, "REPORT_EXPORT_STORAGE_INVALID")
      if bytes.length() > REPORT_OBJECT_OFFLOAD_MAX_BYTES {
        ignore(db("update bridge.report_exports set object_sync_status='local',object_store_id='',object_error='文件体积较大，已保留在内置存储以保证稳定预览与下载' where id=($1::jsonb->>'id')::uuid and object_sync_status in ('pending','retry')", args={ "id": exportId }))
        continue
      }
      let region = minio_config_region(config)
      let bucket = minio_config_bucket(config)
      let objectKey = report_object_key_for(exportId, s(row, "run_id"), s(row, "department"), s(row, "file_type"))
      minio_s3_ensure_bucket(config, region, bucket)
      minio_s3_put_object(config, region, bucket, objectKey, bytes, report_export_mime(s(row, "file_type")))
      let sha = @kernel.sha256_hex(bytes[:])
      let size = bytes.length()
      let storeId = s(config, "id")
      let updated = db(
        "update bridge.report_exports set storage_backend='minio',object_store_id=$1::jsonb->>'store',object_bucket=$1::jsonb->>'bucket',object_key=$1::jsonb->>'key',object_sha256=$1::jsonb->>'sha',object_size_bytes=($1::jsonb->>'size')::bigint,object_sync_status='synced',object_error='',content='' where id=($1::jsonb->>'id')::uuid and file_status='READY' and content<>'' and expires_at>now() returning to_jsonb(id)",
        args={ "id": exportId, "store": storeId, "bucket": bucket, "key": objectKey, "sha": sha, "size": size },
      )
      if updated != @json.null {
        event("worker", s(row, "run_id"), "report.export.object_synced", details={ "exportId": exportId, "storeId": storeId, "bucket": bucket, "sizeBytes": size })
      } else {
        // Export expired concurrently while uploading: remove orphan object.
        ignore(minio_s3_delete_object(config, region, bucket, objectKey) catch { _ => () })
      }
      true
    } catch {
      _ => false
    }
    if !uploaded {
      let statusRow = db(
        "update bridge.report_exports set object_attempts=object_attempts+1,object_sync_status=case when object_attempts+1>=4 then 'fallback' else 'retry' end,object_error=case when object_attempts+1>=4 then '对象存储连续上传失败，导出文件已保留在内置数据库，不影响下载与预览' else '对象存储上传暂未成功，系统将自动重试，当前文件保留在内置数据库' end where id=($1::jsonb->>'id')::uuid and object_sync_status in ('pending','retry') returning to_jsonb(object_sync_status)",
        args={ "id": exportId },
      )
      if str(statusRow) == "fallback" {
        event("worker", s(row, "run_id"), "report.export.object_fallback", details={ "exportId": exportId })
      }
    }
  }
}
