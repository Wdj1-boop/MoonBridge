///|
/// Controlled report export: current permissions are re-evaluated at export
/// time, CSV cells are neutralized against spreadsheet formula injection, and
/// downloads expire and remain permission-bound.

const REPORT_EXPORT_MAX_ROWS : Int32 = 50000

///|
/// Streams one CSV cell into `buf` with the same formula neutralization and
/// quoting rules as `report_csv_cell`, avoiding an intermediate cell string per
/// quoted or neutralized cell during report export.
fn report_csv_write_cell(buf : StringBuilder, value : String) -> Unit {
  if value.is_empty() {
    return
  }
  let neutral = match value.get_char(0) {
    Some(first) =>
      first == '=' || first == '+' || first == '-' || first == '@' ||
      first == '\t' || first == '\r'
    None => false
  }
  let mut needsQuote = false
  for c in value {
    if c == '"' || c == ',' || c == '\n' || c == '\r' {
      needsQuote = true
      break
    }
  }
  if !neutral && !needsQuote {
    buf.write_string(value)
    return
  }
  if needsQuote { buf.write_char('"') }
  if neutral { buf.write_char('\'') }
  if needsQuote {
    for c in value {
      if c == '"' {
        buf.write_string("\"\"")
      } else {
        buf.write_char(c)
      }
    }
    buf.write_char('"')
  } else {
    buf.write_string(value)
  }
}

///|
#warnings("-unused_value")
fn report_csv_cell(value : String) -> String {
  let out = StringBuilder(capacity=value.length() + 4)
  report_csv_write_cell(out, value)
  out.to_string()
}

///|
/// Appends one comma-separated CSV row straight into `buf`; callers streaming
/// large exports avoid a per-row `Array[String]` and intermediate line string.
fn report_csv_write_row(buf : StringBuilder, cells : Array[String]) -> Unit {
  for i in 0..<cells.length() {
    if i > 0 { buf.write_char(',') }
    report_csv_write_cell(buf, cells[i])
  }
  buf.write_string("\r\n")
}

///|
#warnings("-unused_value")
fn report_csv_line(cells : Array[String]) -> String {
  let line = StringBuilder()
  report_csv_write_row(line, cells)
  line.to_string()
}

///|
fn report_export_effective_status(
  storedStatus : String,
  expired : Bool,
) -> String {
  if expired && storedStatus == "READY" {
    "EXPIRED"
  } else {
    storedStatus
  }
}

///|
/// Effective export status is computed once in SQL so list filtering and
/// pagination operate on the same value that the public view displays. This
/// expression must mirror `report_export_effective_status`.
fn report_export_effective_status_sql() -> String {
  "case when file_status='READY' and (expires_at is null or expires_at<=now()) then 'EXPIRED' else file_status end"
}

///|
fn report_export_list_status_predicate() -> String {
  "department=$1::jsonb->>'department' and (requested_by=$1::jsonb->>'subject' or ($1::jsonb->>'auditor')::boolean) and ($1::jsonb->>'status'='' or (" +
  report_export_effective_status_sql() + ")=$1::jsonb->>'status')"
}

///|
fn report_export_status_filter_matches(
  storedStatus : String,
  expired : Bool,
  filter : String,
) -> Bool {
  filter.is_empty() ||
  report_export_effective_status(storedStatus, expired) == filter
}

///|
fn report_export_public_with_expired(row_ : Json, expired : Bool) -> Json {
  let storedStatus = s(row_, "file_status")
  let status = report_export_effective_status(storedStatus, expired)
  let downloadUrl = if status == "READY" {
    "/api/v1/report-exports/" + s(row_, "id") + "/download"
  } else {
    ""
  }
  {
    "id": s(row_, "id"),
    "exportId": s(row_, "id"),
    "runId": s(row_, "run_id"),
    "requestedBy": s(row_, "requested_by"),
    "department": s(row_, "department"),
    "policySnapshot": get(row_, "policy_snapshot"),
    "fileType": s(row_, "file_type"),
    "fileStatus": status,
    "status": status,
    "fileRef": if status == "READY" { s(row_, "file_ref") } else { "" },
    "filename": s(row_, "filename"),
    "rowCount": n(row_, "row_count"),
    "mimeType": report_export_mime(s(row_, "file_type")),
    "errorCode": s(row_, "error_code"),
    "expiresAt": s(row_, "expires_at"),
    "createdAt": s(row_, "created_at"),
    "completedAt": s(row_, "completed_at"),
    "downloadUrl": downloadUrl,
    "expired": expired,
    "storageBackend": s(row_, "storage_backend"),
    "objectSyncStatus": s(row_, "object_sync_status"),
    "objectSizeBytes": n(row_, "object_size_bytes"),
    "objectError": s(row_, "object_error"),
  }
}

///|
fn report_export_public(row_ : Json) -> Json raise {
  let expired = db(
    "select to_jsonb(coalesce(($1::jsonb->>'expires')::timestamptz<=now(),true))",
    args={ "expires": s(row_, "expires_at") },
  ) == Json::boolean(true)
  report_export_public_with_expired(row_, expired)
}

///|
fn report_export_row(id : String) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_EXPORT_NOT_FOUND")
  let row_ = db(
    "select to_jsonb(e) from bridge.report_exports e where e.id=($1::jsonb->>'id')::uuid",
    args={ "id": id },
  )
  check(row_ != @json.null, 404, "REPORT_EXPORT_NOT_FOUND")
  row_
}

///|
/// Resolves the exported columns and headers under the current context. Schema
/// columns are filtered by the same key set as row projection, and when no
/// schema exists the fallback derives columns from the first source row's
/// visible keys, so an export never exposes a field the requester cannot read.
fn report_export_columns(
  schema : Json,
  sourceRows : Array[Json],
  context : Json,
) -> (Array[String], Array[String], Map[String, Bool]) {
  let allowed = report_visible_dataset_key_set(context)
  let columns : Array[String] = []
  let header : Array[String] = []
  for column in arr(schema) {
    let key = s(column, "key")
    if !allowed.contains(key) {
      continue
    }
    columns.push(key)
    let label = s(column, "label")
    header.push(if label.is_empty() { key } else { label })
  }
  if columns.is_empty() && !sourceRows.is_empty() {
    for key, _ in obj(report_dataset_row_visible(sourceRows[0], allowed)) {
      columns.push(key)
      header.push(key)
    }
  }
  (columns, header, allowed)
}

///|
fn report_export_create(a : Json, runId : String, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["fileType", "note", "storageBackend"])
  let requestedFileType = report_request_text(
    b,
    "fileType",
    "REPORT_SPEC_INVALID",
  )
  let fileType = if requestedFileType.is_empty() {
    "CSV"
  } else {
    requestedFileType.to_upper()
  }
  check(["CSV", "XLSX", "PDF"].contains(fileType), 422, "REPORT_EXPORT_TYPE_UNSUPPORTED")
  let storageChoice = report_resolve_storage_choice(s(b, "storageBackend"))
  let note = report_request_text(b, "note", "REPORT_SPEC_INVALID")
  if !note.is_empty() {
    report_validate_text(note, 500)
  }
  let initial = report_run_view_row(runId)
  check(
    s(initial, "requested_by") == s(a, "subject") &&
    s(initial, "department") == s(a, "department"),
    403,
    "REPORT_RUN_FORBIDDEN",
  )
  let run_ = report_run_sync_job_state(runId, initial)
  let state = s(run_, "state")
  check(
    ["COMPLETED", "PARTIAL"].contains(state),
    409,
    report_run_not_ready_code(state),
  )
  let context = report_check_run_access(a, run_)
  check(report_context_export_allowed(context), 403, "REPORT_EXPORT_DENIED")
  let dataset = report_dataset_row(runId)
  check(dataset != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  if flag(dataset, "expired") {
    // The owner-only expiry transition is committed before this request
    // transaction by report_run_expire_before_request; raising here rolls the
    // request transaction back, so no UPDATE belongs in this branch.
    raise Reject(409, "REPORT_EXPIRED")
  }
  let sourceRows = arr(get(dataset, "rows"))
  // Field visibility filters keys, never rows, so the row limit can be checked
  // on the source rows before any per-row projection is materialized.
  if sourceRows.length() > REPORT_EXPORT_MAX_ROWS {
    raise Reject(413, "REPORT_EXPORT_LIMIT")
  }
  let spec = get(run_, "resolved_spec")
  let unitMeta = report_dataset_visible_unit_metadata(get(dataset, "unit_metadata"), context)
  let name = if !s(spec, "name").is_empty() {
    s(spec, "name")
  } else if !s(run_, "template_name").is_empty() {
    s(run_, "template_name")
  } else {
    "报表导出"
  }
  let generatedAt = s(run_, "completed_at")
  let dataAsOf = s(dataset, "data_as_of")
  let completeness = s(unitMeta, "completeness")
  let scope = get(unitMeta, "dataScope")
  let rowPolicy = s(scope, "rowPolicy")
  let partialErrors = arr(get(unitMeta, "partialErrors"))
  let metricsMeta = arr(get(unitMeta, "metrics"))
  let definitionParts : Array[String] = []
  for metric in metricsMeta {
    definitionParts.push(
      s(metric, "label") + "(" + s(metric, "code") + " " + s(metric, "aggregation") +
      " v" + s(metric, "formulaVersion") + ")",
    )
  }
  let wantCsv = fileType == "CSV"
  let csvBuf = StringBuilder()
  if wantCsv { csvBuf.write_string("\uFEFF") }
  let exportRows : Array[Array[Json]] = []
  let exportTime = str(db("select to_jsonb(now())"))
  let definitionText = definitionParts.join("；")
  let partialText = if partialErrors.is_empty() {
    "无"
  } else {
    partialErrors.map(item => s(item, "message")).join("；")
  }
  if wantCsv {
    report_csv_write_row(csvBuf, ["报表名称", name, "生成时间", generatedAt, "数据截止", dataAsOf])
    report_csv_write_row(csvBuf, ["完整性", completeness, "数据范围", rowPolicy, "导出时间", exportTime])
    report_csv_write_row(csvBuf, ["统计口径", definitionText])
    report_csv_write_row(csvBuf, ["部分成功说明", partialText, "导出说明", note])
    csvBuf.write_string("\r\n")
  } else {
    exportRows.push([Json::string("报表名称"), Json::string(name), Json::string("生成时间"), Json::string(generatedAt), Json::string("数据截止"), Json::string(dataAsOf)])
    exportRows.push([Json::string("完整性"), Json::string(completeness), Json::string("数据范围"), Json::string(rowPolicy), Json::string("导出时间"), Json::string(exportTime)])
    exportRows.push([Json::string("统计口径"), Json::string(definitionText)])
    exportRows.push([Json::string("部分成功说明"), Json::string(partialText), Json::string("导出说明"), Json::string(note)])
  }
  let (columns, header, allowed) = report_export_columns(
    get(dataset, "schema"),
    sourceRows,
    context,
  )
  if wantCsv {
    report_csv_write_row(csvBuf, header)
    for row_ in sourceRows {
      for i in 0..<columns.length() {
        if i > 0 { csvBuf.write_char(',') }
        // Every exported column key is already authorized, so reading it
        // straight from the source row matches the former projected row.
        let value = get(row_, columns[i])
        let text = if value == @json.null {
          ""
        } else if value is String(_) {
          str(value)
        } else if value is Number(_) || value is True || value is False {
          report_value_text(value)
        } else {
          value.stringify()
        }
        report_csv_write_cell(csvBuf, text)
      }
      csvBuf.write_string("\r\n")
    }
  } else {
    exportRows.push(header.map(item => Json::string(item)))
    // XLSX streams source rows by column key in `report_xlsx_table`; only the
    // single-page PDF materializes rows, and only up to the page cap.
    if fileType == "PDF" {
      for row_ in sourceRows {
        if exportRows.length() >= REPORT_PDF_MAX_ROWS {
          break
        }
        let visibleRow = report_dataset_row_visible(row_, allowed)
        let values : Array[Json] = []
        for column in columns {
          values.push(get(visibleRow, column))
        }
        exportRows.push(values)
      }
    }
  }
  let content = if fileType == "XLSX" {
    report_base64_encode(report_xlsx_table(exportRows, sourceRows, columns))
  } else if fileType == "PDF" {
    report_base64_encode(report_pdf_rows(exportRows, 5 + sourceRows.length(), name))
  } else {
    csvBuf.to_string()
  }
  let exportId = uuid()
  let policy = report_policy_snapshot(a)
  let row_ = db(
    "insert into bridge.report_exports(id,run_id,requested_by,binding,department,policy_snapshot,file_type,file_status,file_ref,filename,content,column_keys,row_count,expires_at,completed_at,object_store_id,object_sync_status) values(($1::jsonb->>'id')::uuid,($1::jsonb->>'run')::uuid,$1::jsonb->>'requestedBy',($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->'policy',$1::jsonb->>'fileType','READY',$1::jsonb->>'fileRef',$1::jsonb->>'filename',$1::jsonb->>'content',$1::jsonb->'columns',($1::jsonb->>'rowCount')::int,now()+interval '24 hours',now(),$1::jsonb->>'objectStoreId',$1::jsonb->>'objectSyncStatus') returning to_jsonb(report_exports)",
    args={
      "id": exportId,
      "run": runId,
      "requestedBy": s(a, "subject"),
      "binding": s(a, "id"),
      "department": s(a, "department"),
      "policy": policy,
      "fileType": fileType,
      "fileRef": "/api/v1/report-exports/" + exportId + "/download",
      "filename": "report-" + runId[:8].to_owned() + "." + report_export_extension(fileType),
      "content": content,
      "columns": Json::array(columns.map(x => Json::string(x))),
      "rowCount": sourceRows.length(),
      "objectStoreId": storageChoice.1,
      "objectSyncStatus": storageChoice.0,
    },
  )
  event(s(a, "subject"), runId, "report.export", details={
    "exportId": exportId,
    "fileType": fileType,
    "rowCount": sourceRows.length(),
    "fileStatus": "READY",
    "objectSyncStatus": storageChoice.0,
  })
  report_export_public(row_)
}

///|
/// Export rows belong to the requester in the same department. Auditors may
/// read them, but GET handlers only persist state transitions for rows the
/// caller owns so a read never writes another user's record.
fn report_export_owner_matches(a : Json, row_ : Json) -> Bool {
  s(row_, "requested_by") == s(a, "subject") &&
  s(row_, "department") == s(a, "department")
}

///|
/// Whether an expired export should persist the EXPIRED state transition.
/// Only the owner's READY export past its expiry is rewritten; non-owner reads
/// and non-READY or unexpired exports are never mutated.
fn report_export_should_persist_expired(
  owner : Bool,
  storedStatus : String,
  expired : Bool,
) -> Bool {
  owner && storedStatus == "READY" && expired
}

///|
/// Conditional expiry transition for a report export. Owner, status and expiry
/// guards are inside the UPDATE so it is safe both inside the request
/// transaction (GET view) and from the pre-request committed transaction used
/// before a 410 download rejection rolls the request transaction back.
fn report_export_expire_sql() -> String {
  "update bridge.report_exports set file_status='EXPIRED' where id=($1::jsonb->>'id')::uuid and requested_by=$1::jsonb->>'subject' and department=$1::jsonb->>'department' and file_status='READY' and (expires_at is null or expires_at<=now())"
}

///|
/// Persists the expired transition for one caller-owned export in its own
/// committed transaction. Called before the request transaction opens so the
/// download path's 410 rejection cannot roll the status update back. Missing,
/// malformed, non-owner, non-READY and unexpired rows are a no-op.
fn report_export_expire_state_committed(a : Json, id : String) -> Unit raise {
  if a == @json.null || !valid_uuid(id) || s(a, "subject").is_empty() ||
    s(a, "department").is_empty() {
    return
  }
  ignore(transaction(() => {
    ignore(db(report_export_expire_sql(), args={
      "id": id,
      "subject": s(a, "subject"),
      "department": s(a, "department"),
    }))
    @json.null
  }))
}

///|
fn report_export_expire_before_request(a : Json, id : String) -> Unit {
  if a == @json.null || !valid_uuid(id) || s(a, "subject").is_empty() ||
    s(a, "department").is_empty() {
    return
  }
  try {
    report_export_expire_state_committed(a, id)
  } catch {
    _ => ()
  }
}

///|
/// Extracts the export id from `/api/v1/report-exports/{id}/download` so the
/// expiry transition can be committed before the download request transaction
/// opens.
fn report_export_download_path_id(path : String) -> String {
  let prefix = "/api/v1/report-exports/"
  let suffix = "/download"
  if !path.has_prefix(prefix) || !path.has_suffix(suffix) {
    return ""
  }
  let middle = path[prefix.length():path.length() - suffix.length()].to_owned()
  if middle.contains("/") || !valid_uuid(middle) {
    return ""
  }
  middle
}

///|
/// Export metadata must not advertise a download address the viewer cannot
/// use. Only the owner of a READY export receives `downloadUrl`/`fileRef`; a
/// same-department auditor stays on the restricted metadata branch, and an
/// owner's expired or non-READY view also clears the stale file reference.
/// Every viewer gets an explicit `canDownload` flag matching the download gate.
fn report_export_viewer_view(a : Json, row_ : Json, view : Json) -> Json {
  let owner = report_export_owner_matches(a, row_)
  let ready = s(view, "fileStatus") == "READY"
  let downloadable = owner && ready
  let base = if downloadable {
    view
  } else {
    join(view, { "downloadUrl": "", "fileRef": "" })
  }
  join(base, { "canDownload": Json::boolean(downloadable) })
}

///|
/// Export list entries that would otherwise advertise a READY download must
/// pass the same source-run re-authorization as the detail and download paths.
/// Non-owner rows and non-READY exports never expose a download address, so
/// they need no source re-check.
fn report_export_list_needs_source_check(
  a : Json,
  row_ : Json,
  view : Json,
) -> Bool {
  report_export_owner_matches(a, row_) && s(view, "fileStatus") == "READY"
}

///|
/// Applies the list-time source re-authorization result to one export view.
/// A denied owner gets restricted metadata with no download address and an
/// explicit `sourceAccessDenied` flag instead of a stale `canDownload`; every
/// other viewer keeps the viewer-view behavior and reports the flag false.
fn report_export_list_item_view(
  a : Json,
  row_ : Json,
  view : Json,
  sourceAllowed : Bool,
) -> Json {
  let owner = report_export_owner_matches(a, row_)
  let base = report_export_viewer_view(a, row_, view)
  if owner && s(view, "fileStatus") == "READY" && !sourceAllowed {
    join(base, {
      "downloadUrl": "",
      "fileRef": "",
      "canDownload": Json::boolean(false),
      "sourceAccessDenied": Json::boolean(true),
    })
  } else {
    join(base, { "sourceAccessDenied": Json::boolean(false) })
  }
}

///|
fn report_export_view(a : Json, id : String) -> Json raise {
  console_only(a)
  let row_ = report_export_row(id)
  check(
    s(row_, "department") == s(a, "department") &&
    (report_export_owner_matches(a, row_) || report_auditor(a)),
    403,
    "REPORT_EXPORT_FORBIDDEN",
  )
  if report_export_view_needs_source_check(a, row_) {
    ignore(report_export_source_context(a, row_))
  }
  let view = report_export_viewer_view(a, row_, report_export_public(row_))
  if report_export_should_persist_expired(
    report_export_owner_matches(a, row_),
    s(row_, "file_status"),
    flag(view, "expired"),
  ) {
    ignore(db(report_export_expire_sql(), args={
      "id": id,
      "subject": s(a, "subject"),
      "department": s(a, "department"),
    }))
  }
  view
}

///|
/// One statement returns the export page together with the filtered total.
/// The shared `filtered` CTE is scanned once for both the ordered page and the
/// count, so the owner/auditor/department/status predicate is evaluated once
/// instead of twice per request. The effective status projection (`__expired`)
/// is computed only for the rows that survive pagination.
fn report_export_list_sql(predicate : String) -> String {
  "with filtered as (select * from bridge.report_exports where " + predicate +
  "),paged as (select * from filtered order by created_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int) select jsonb_build_object('rows',coalesce((select jsonb_agg((to_jsonb(e) || jsonb_build_object('__expired',coalesce(e.expires_at<=now(),true))) order by e.created_at desc) from paged e),'[]'::jsonb),'total',(select count(*) from filtered))"
}

///|
/// Extract the page rows and filtered total from the merged list statement,
/// keeping the same empty-page defaults as the previous two-query path.
fn report_export_list_rows_total(result : Json) -> (Array[Json], Int32) {
  (arr(get(result, "rows")), n(result, "total"))
}

///|
fn report_export_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_checked(query)
  let page = report_query_int(params, "page", 1)
  let requestedSize = report_query_int(params, "pageSize", 20)
  let pageSize = if requestedSize > 50 { 50 } else { requestedSize }
  let stateFilter = params.get("status").unwrap_or("")
  let args : Json = {
    "department": s(a, "department"), "subject": s(a, "subject"),
    "auditor": report_auditor(a), "status": stateFilter,
    "pageSize": pageSize, "offset": report_page_offset(page, pageSize),
  }
  let predicate = report_export_list_status_predicate()
  let (rows, total) = report_export_list_rows_total(
    db(report_export_list_sql(predicate), args=args),
  )
  let items : Array[Json] = []
  // A page has at most 50 rows; cache the per-run/column permission result so
  // multiple exports of the same run never repeat the full source re-check.
  let sourceCache : Map[String, Bool] = Map([])
  // One request-scoped memo shares resolver lookups and prefetched run/dataset
  // rows across every re-authorized export on this page.
  let memo : Map[String, Json] = Map([])
  report_export_prefetch_runs(memo, report_export_list_source_run_ids(a, rows))
  report_export_prefetch_datasets(
    memo,
    report_export_list_legacy_run_ids(a, rows),
  )
  for row_ in rows {
    let base = report_export_public_with_expired(row_, flag(row_, "__expired"))
    let mut sourceAllowed = true
    if report_export_list_needs_source_check(a, row_, base) {
      let key = s(row_, "run_id") + "|" +
        strings(get(row_, "column_keys")).join(",")
      sourceAllowed = match sourceCache.get(key) {
        Some(cached) => cached
        None => {
          let allowed = try {
            ignore(report_export_source_context_memo(a, row_, memo))
            true
          } catch {
            _ => false
          }
          sourceCache[key] = allowed
          allowed
        }
      }
    }
    let view = report_export_list_item_view(a, row_, base, sourceAllowed)
    if report_export_status_filter_matches(
      s(view, "fileStatus"),
      flag(view, "expired"),
      stateFilter,
    ) {
      items.push(view)
    }
  }
  report_page_envelope(items, total, page, pageSize, "exports")
}

///|
/// Preserve the documented `REPORT_SCOPE_CHANGED` contract when the source
/// run's data scope no longer covers its saved snapshot. Other access or
/// export-permission failures remain export-specific denials.
fn report_export_source_error_code(code : String) -> String {
  if code == "REPORT_SCOPE_CHANGED" {
    "REPORT_SCOPE_CHANGED"
  } else {
    "REPORT_EXPORT_DENIED"
  }
}

///|
/// Owners must pass the source-run re-authorization before the export view
/// exposes metadata or a download address; auditors reading other users'
/// records stay on the restricted metadata branch without triggering it.
fn report_export_view_needs_source_check(a : Json, row_ : Json) -> Bool {
  report_export_owner_matches(a, row_)
}

///|
/// Re-evaluates the source run's current authorization for the owner: run
/// access, export permission and the recorded column boundary (or legacy
/// dataset column boundary). Raises `REPORT_SCOPE_CHANGED` for a narrowed data
/// scope and `REPORT_EXPORT_DENIED` for every other denial.
fn report_export_source_context(a : Json, row_ : Json) -> Json raise {
  report_export_source_context_memo(a, row_, Map([]))
}

///|
/// Run row lookup for the export list memo; a prefetched null entry keeps the
/// same `404 REPORT_RUN_NOT_FOUND` contract as `report_run_view_row`.
fn report_export_run_view_memo(
  runId : String,
  memo : Map[String, Json],
) -> Json raise {
  check(valid_uuid(runId), 404, "REPORT_RUN_NOT_FOUND")
  let key = "runview:" + runId
  let row_ = match memo.get(key) {
    Some(row) => row
    None => {
      let row = report_run_view_row(runId)
      memo[key] = row
      row
    }
  }
  check(row_ != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  row_
}

///|
fn report_export_dataset_row_memo(
  runId : String,
  memo : Map[String, Json],
) -> Json raise {
  let key = "dataset:" + runId
  match memo.get(key) {
    Some(row) => row
    None => {
      let row = report_dataset_row(runId)
      memo[key] = row
      row
    }
  }
}

///|
/// Memo-aware source re-authorization: shares resolver lookups (agent,
/// interface, time context, data scope) and prefetched run/dataset rows across
/// all exports of one list page without changing authorization decisions.
fn report_export_source_context_memo(
  a : Json,
  row_ : Json,
  memo : Map[String, Json],
) -> Json raise {
  let runId = s(row_, "run_id")
  let run_ = report_export_run_view_memo(runId, memo)
  let mut context : Json = @json.null
  try {
    context = report_check_run_access_memo(a, run_, memo)
  } catch {
    Reject(_, code) => raise Reject(403, report_export_source_error_code(code))
    _ => raise Reject(403, "REPORT_EXPORT_DENIED")
  }
  check(report_context_export_allowed(context), 403, "REPORT_EXPORT_DENIED")
  let exportedColumns = strings(get(row_, "column_keys"))
  if !exportedColumns.is_empty() {
    check(
      report_columns_within_context(exportedColumns, context),
      403,
      "REPORT_EXPORT_DENIED",
    )
  } else {
    let dataset = report_export_dataset_row_memo(runId, memo)
    check(
      report_export_legacy_columns_within_context(dataset, context),
      403,
      "REPORT_EXPORT_DENIED",
    )
  }
  context
}

///|
/// Map the export's effective status to a download rejection. Only READY is
/// downloadable; an expired export keeps the 410 contract while pending and
/// failed exports report their own state instead of being mislabelled expired.
fn report_export_download_rejection(
  storedStatus : String,
  expired : Bool,
) -> (Int32, String) {
  match report_export_effective_status(storedStatus, expired) {
    "READY" => (0, "")
    "EXPIRED" => (410, "REPORT_EXPORT_EXPIRED")
    "FAILED" => (409, "REPORT_EXPORT_FAILED")
    "PENDING" => (409, "REPORT_EXPORT_NOT_READY")
    _ => (409, "REPORT_EXPORT_NOT_READY")
  }
}

///|
/// Exports created before column snapshots existed can only be released after
/// checking the source dataset still carries only currently allowed columns.
/// A missing/purged dataset cannot prove that, so it fails closed instead of
/// skipping the field boundary check.
fn report_export_legacy_columns_within_context(dataset : Json, context : Json) -> Bool {
  if dataset == @json.null {
    return false
  }
  report_dataset_rows_within_context(arr(get(dataset, "rows")), context) &&
  report_dataset_schema_within_context(get(dataset, "schema"), context)
}

///|
fn report_export_download(a : Json, id : String) -> Json raise {
  console_only(a)
  let row_ = report_export_row(id)
  check(
    report_export_owner_matches(a, row_),
    403,
    "REPORT_EXPORT_FORBIDDEN",
  )
  let expired = db(
    "select to_jsonb(coalesce(($1::jsonb->>'expires')::timestamptz<=now(),true))",
    args={ "expires": s(row_, "expires_at") },
  ) == Json::boolean(true)
  let (denyStatus, denyCode) = report_export_download_rejection(
    s(row_, "file_status"),
    expired,
  )
  if denyStatus != 0 {
    // The owner-only expiry transition is committed before this request
    // transaction by report_export_expire_before_request; raising here rolls
    // the request transaction back, so no UPDATE belongs in this branch.
    raise Reject(denyStatus, denyCode)
  }
  // Re-check the source run's current permission before releasing content.
  ignore(report_export_source_context(a, row_))
  let rawContent = s(row_, "content")
  let resolvedContent = if !rawContent.is_empty() {
    rawContent
  } else {
    let bytes = match report_object_cache_get(id) {
      Some(cached) => cached
      None => {
        if report_object_cache_error(id) == "REPORT_EXPORT_STORAGE_CORRUPT" {
          raise Reject(502, "REPORT_EXPORT_STORAGE_CORRUPT")
        }
        raise Reject(503, "REPORT_EXPORT_STORAGE_UNAVAILABLE")
      }
    }
    check(!s(row_, "object_sha256").is_empty() && @kernel.sha256_hex(bytes[:]) == s(row_, "object_sha256"), 502, "REPORT_EXPORT_STORAGE_CORRUPT")
    if s(row_, "file_type") == "CSV" { @utf8.decode(bytes) } else { report_base64_encode(bytes) }
  }
  check(!resolvedContent.is_empty(), 503, "REPORT_EXPORT_STORAGE_UNAVAILABLE")
  {
    "csv": if s(row_, "file_type") == "CSV" { resolvedContent } else { "" },
    "contentBase64": if s(row_, "file_type") == "CSV" { "" } else { resolvedContent },
    "mimeType": report_export_mime(s(row_, "file_type")),
    "filename": s(row_, "filename"),
    "rowCount": n(row_, "row_count"),
    "fileType": s(row_, "file_type"),
    "exportId": id,
    "runId": s(row_, "run_id"),
    "expiresAt": s(row_, "expires_at"),
    "storageBackend": s(row_, "storage_backend"),
    "objectSyncStatus": s(row_, "object_sync_status"),
  }
}

///|
/// Reuses an unexpired export for inline preview when possible and always
/// returns the exact export payload without performing a browser download.
fn report_export_preview(a : Json, runId : String, b : Json) -> Json raise {
  check(valid_uuid(runId), 404, "REPORT_RUN_NOT_FOUND")
  exact(b, ["fileType", "storageBackend"])
  let requested = report_request_text(b, "fileType", "REPORT_EXPORT_TYPE_UNSUPPORTED").to_upper()
  let fileType = if requested.is_empty() { "CSV" } else { requested }
  check(["CSV", "XLSX", "PDF"].contains(fileType), 422, "REPORT_EXPORT_TYPE_UNSUPPORTED")
  let storageBackend = s(b, "storageBackend")
  let mut exportId = ""
  if storageBackend.is_empty() || storageBackend == "auto" {
    let existing = db(report_export_reusable_preview_sql(), args={
      "run": runId, "subject": s(a, "subject"), "department": s(a, "department"), "fileType": fileType,
    })
    exportId = s(existing, "id")
    if !exportId.is_empty() && s(report_export_row(exportId), "content").is_empty() && report_object_cache_get(exportId) is None {
      exportId = ""
    }
  }
  if exportId.is_empty() {
    let created = report_export_create(a, runId, { "fileType": fileType, "note": "inline-preview", "storageBackend": storageBackend })
    exportId = s(created, "id")
  }
  let payload = report_export_download(a, exportId)
  event(s(a, "subject"), runId, "report.export.preview", details={ "exportId": exportId, "fileType": fileType })
  join(payload, {
    "preview": true,
    "downloadUrl": "/api/v1/report-exports/" + exportId + "/download",
  })
}

///|
/// Run ids whose source run must be re-authorized for this export list page:
/// owner rows whose effective status is READY, deduplicated in row order.
fn report_export_list_source_run_ids(
  a : Json,
  rows : Array[Json],
) -> Array[String] {
  let ids : Array[String] = []
  for row_ in rows {
    let status = report_export_effective_status(
      s(row_, "file_status"),
      flag(row_, "__expired"),
    )
    if report_export_owner_matches(a, row_) && status == "READY" {
      let runId = s(row_, "run_id")
      if !runId.is_empty() && !ids.contains(runId) {
        ids.push(runId)
      }
    }
  }
  ids
}

///|
/// Legacy exports without recorded column keys need the latest dataset row for
/// the column-boundary check; deduplicate their run ids for one batch query.
fn report_export_list_legacy_run_ids(
  a : Json,
  rows : Array[Json],
) -> Array[String] {
  let ids : Array[String] = []
  for row_ in rows {
    let status = report_export_effective_status(
      s(row_, "file_status"),
      flag(row_, "__expired"),
    )
    if report_export_owner_matches(a, row_) && status == "READY" &&
      strings(get(row_, "column_keys")).is_empty() {
      let runId = s(row_, "run_id")
      if !runId.is_empty() && !ids.contains(runId) {
        ids.push(runId)
      }
    }
  }
  ids
}

///|
fn report_export_prefetch_runs_sql() -> String {
  "select coalesce(jsonb_object_agg(r.id::text, to_jsonb(r)),'{}'::jsonb) from bridge.report_runs r where r.id in (select (jsonb_array_elements_text($1::jsonb->'ids'))::uuid)"
}

///|
fn report_export_prefetch_datasets_sql() -> String {
  "select coalesce(jsonb_object_agg(t.run_id, t.row),'{}'::jsonb) from (select distinct on (d.run_id) d.run_id::text as run_id, to_jsonb(d)||jsonb_build_object('expired',coalesce(d.expires_at<=now(),false)) as row from bridge.report_datasets d where d.run_id in (select (jsonb_array_elements_text($1::jsonb->'ids'))::uuid) order by d.run_id, d.created_at desc) t"
}

///|
/// Prefetch the source run rows of the page in one query and seed the memo keys
/// used by `report_export_run_view_memo`; ids missing from the result keep the
/// live lookup path (and its 404 contract) instead of caching a sentinel.
fn report_export_prefetch_runs(
  memo : Map[String, Json],
  ids : Array[String],
) -> Unit raise {
  let valid : Array[String] = []
  for id in ids {
    if valid_uuid(id) && !valid.contains(id) {
      valid.push(id)
    }
  }
  if valid.is_empty() {
    return
  }
  let fetched = obj(db(report_export_prefetch_runs_sql(), args={
    "ids": Json::array(valid.map(x => Json::string(x))),
  }))
  for id in valid {
    match fetched.get(id) {
      Some(value) => memo["runview:" + id] = value
      None => ()
    }
  }
}

///|
fn report_export_prefetch_datasets(
  memo : Map[String, Json],
  ids : Array[String],
) -> Unit raise {
  let valid : Array[String] = []
  for id in ids {
    if valid_uuid(id) && !valid.contains(id) {
      valid.push(id)
    }
  }
  if valid.is_empty() {
    return
  }
  let fetched = obj(db(report_export_prefetch_datasets_sql(), args={
    "ids": Json::array(valid.map(x => Json::string(x))),
  }))
  for id in valid {
    match fetched.get(id) {
      Some(value) => memo["dataset:" + id] = value
      None => ()
    }
  }
}