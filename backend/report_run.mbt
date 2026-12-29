///|
/// Report run lifecycle, saved reports, dataset pagination and drilldown.
/// Every read/export/drilldown path re-computes effective permissions.

fn report_auditor(a : Json) -> Bool {
  system_admin(a) || allowed(a, "audit") || allowed(a, "catalog")
}

///|
fn report_run_row(id : String) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_RUN_NOT_FOUND")
  let row_ = db(
    "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid for update",
    args={ "id": id },
  )
  check(row_ != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  row_
}

///|
fn report_run_view_row(id : String) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_RUN_NOT_FOUND")
  let row_ = db(
    "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid",
    args={ "id": id },
  )
  check(row_ != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  row_
}

///|
/// Request-scoped memo variant of `report_run_view_row`. Callers seed
/// `runview:<id>` from a batch prefetch; a seeded `null` keeps the same
/// `404 REPORT_RUN_NOT_FOUND` contract as the live lookup.
fn report_run_view_row_memo(
  id : String,
  memo : Map[String, Json],
) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_RUN_NOT_FOUND")
  let key = "runview:" + id
  let row_ = match memo.get(key) {
    Some(row) => row
    None => {
      let row = db(
        "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid",
        args={ "id": id },
      )
      memo[key] = row
      row
    }
  }
  check(row_ != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  row_
}

///|
/// Request-scoped memo variant of the linked job lookup (`bridge.resources`),
/// seeded by batch prefetch under `job:<id>`.
fn report_run_job_row_memo(
  jobId : String,
  memo : Map[String, Json],
) -> Json raise {
  let key = "job:" + jobId
  match memo.get(key) {
    Some(job) => job
    None => {
      let job = db(
        "select to_jsonb(r) from bridge.resources r where r.id=($1::jsonb->>'id')::uuid",
        args={ "id": jobId },
      )
      memo[key] = job
      job
    }
  }
}

///|
/// A report run may only transition while it is still active. Cancellation or
/// another terminal state must never be overwritten by a late Worker result.
fn report_run_active_state(state : String) -> Bool {
  state == "QUEUED" || state == "RUNNING"
}

///|
fn report_run_active_sql_predicate() -> String {
  "state in ('QUEUED','RUNNING')"
}

///|
fn report_run_current_state(runId : String) -> String raise {
  let row_ = db(
    "select jsonb_build_object('state',state) from bridge.report_runs where id=($1::jsonb->>'id')::uuid",
    args={ "id": runId },
  )
  s(row_, "state")
}

///|
/// States an explicit user/admin cancellation may transition. `DRAFT` and
/// `VALIDATING` are included for older queued runs; terminal states must never
/// be rewritten by a late cancel request.
fn report_run_cancelable_state(state : String) -> Bool {
  state == "QUEUED" || state == "RUNNING" || state == "DRAFT" || state == "VALIDATING"
}

///|
fn report_run_cancelable_sql_predicate() -> String {
  "state in ('QUEUED','RUNNING','DRAFT','VALIDATING')"
}

///|
/// Conditional cancel statement. The active-state predicate is the
/// cross-process guard (the row lookup is not held in a transaction);
/// `returning to_jsonb(id)` lets the caller distinguish a matched run from a
/// run that reached a terminal state concurrently.
fn report_run_cancel_sql() -> String {
  "update bridge.report_runs set state='CANCELLED',error_code='REPORT_CANCELLED',error_message='报表生成已取消',completed_at=now(),updated_at=now() where id=($1::jsonb->>'id')::uuid and " +
  report_run_cancelable_sql_predicate() +
  " and (job_id is null or not exists(select 1 from bridge.resources j where j.id=report_runs.job_id and j.state in ('INVALIDATED','EXPIRED','CANCELLED','FAILED'))) returning to_jsonb(id)"
}

///|
/// Job-state sync on the run detail read path. A terminal run must not be
/// downgraded to CANCELLED/FAILED by a stale job row observed after another
/// process already completed it.
fn report_run_job_sync_sql() -> String {
  "update bridge.report_runs set state=$1::jsonb->>'state',error_code=$1::jsonb->>'code',error_message=coalesce(nullif(error_message,''),$1::jsonb->>'message'),completed_at=coalesce(completed_at,now()),updated_at=now() where id=($1::jsonb->>'id')::uuid and " +
  report_run_active_sql_predicate() + " returning to_jsonb(id)"
}

///|
/// Maps a terminal job state to the report run state and stable error code
/// written by the read-path sync. Non-terminal job states return `None`.
fn report_run_job_sync_transition(
  jobState : String,
) -> (String, String)? {
  match jobState {
    "INVALIDATED" | "EXPIRED" =>
      Some(("PERMISSION_DENIED", "REPORT_PERMISSION_CHANGED"))
    "CANCELLED" => Some(("CANCELLED", "REPORT_CANCELLED"))
    "FAILED" => Some(("FAILED", "REPORT_EXECUTION_FAILED"))
    _ => None
  }
}

///|
/// Whether a loaded run row should consult its linked job row for a terminal
/// state. Only active runs with a job binding are eligible; terminal runs must
/// never be rewritten by a stale job row.
fn report_run_sync_required(state : String, jobId : String) -> Bool {
  report_run_active_state(state) && !jobId.is_empty()
}

///|
/// Read-only projection of a terminal linked job onto an active run row. Used
/// for non-owner (auditor) detail reads that must not write another user's row
/// but still see the same effective state, error code and message as the owner
/// read path and the list/metric projections.
fn report_run_projected_job_state(run_ : Json, job : Json) -> Json {
  if !report_run_sync_required(s(run_, "state"), s(run_, "job_id")) ||
    job == @json.null {
    return run_
  }
  let currentState = s(run_, "state")
  let nextState = report_run_effective_job_state(currentState, s(job, "state"))
  if nextState == currentState {
    return run_
  }
  let errorCode = match report_run_job_sync_transition(s(job, "state")) {
    Some((_, code)) => code
    None => ""
  }
  let message = report_error_message_for(errorCode)
  join(run_, {
    "state": nextState,
    "error_code": errorCode,
    "error_message": if s(run_, "error_message").is_empty() {
      message
    } else {
      s(run_, "error_message")
    },
  })
}

///|
/// Memo-aware read-only job projection; reuses a prefetched job row instead of
/// issuing one query per run on list pages. Callers must have verified
/// visibility first.
fn report_run_projected_job_view_memo(
  run_ : Json,
  memo : Map[String, Json],
) -> Json raise {
  if !report_run_sync_required(s(run_, "state"), s(run_, "job_id")) {
    return run_
  }
  let job = report_run_job_row_memo(s(run_, "job_id"), memo)
  report_run_projected_job_state(run_, job)
}

///|
/// Stable 409 error code returned by read/export paths when a run is not
/// ready. Terminal failure states surface their persisted cause instead of the
/// generic "still generating" message.
fn report_run_not_ready_code(state : String) -> String {
  match state {
    "EXPIRED" => "REPORT_EXPIRED"
    "FAILED" => "REPORT_EXECUTION_FAILED"
    "CANCELLED" => "REPORT_CANCELLED"
    "PERMISSION_DENIED" => "REPORT_PERMISSION_CHANGED"
    _ => "REPORT_RUN_NOT_READY"
  }
}

///|
/// Synchronizes a terminal job state into an active report run and returns
/// the persisted row. Shared by detail, dataset pagination, drilldown,
/// comparison and export creation so a run whose job already
/// failed/cancelled/invalidated does not stay "not ready" on one endpoint
/// while the detail endpoint reports a terminal state. Callers must verify
/// visibility/ownership before calling so reads cannot trigger cross-user
/// mutations.
fn report_run_sync_job_state(id : String, run_ : Json) -> Json raise {
  if !report_run_sync_required(s(run_, "state"), s(run_, "job_id")) {
    return run_
  }
  let job = db(
    "select to_jsonb(r) from bridge.resources r where r.id=($1::jsonb->>'id')::uuid",
    args={ "id": s(run_, "job_id") },
  )
  if job == @json.null {
    return run_
  }
  match report_run_job_sync_transition(s(job, "state")) {
    Some((nextState, errorCode)) => {
      ignore(db(report_run_job_sync_sql(), args={
        "id": id,
        "state": nextState,
        "code": errorCode,
        "message": report_error_message_for(errorCode),
      }))
      // Reload even when the conditional update lost a race so response
      // metadata always reflects the persisted terminal row.
      let fresh = report_run_view_row(id) catch { _ => @json.null }
      if fresh != @json.null {
        fresh
      } else {
        run_
      }
    }
    None => run_
  }
}

///|
/// Memo-aware variant of `report_run_sync_job_state`: reads the linked job from
/// the request memo (`job:<id>`) and refreshes the prefetched run row after a
/// persisted transition. Same terminal mapping and owner-only call contract.
fn report_run_sync_job_state_memo(
  id : String,
  run_ : Json,
  memo : Map[String, Json],
) -> Json raise {
  if !report_run_sync_required(s(run_, "state"), s(run_, "job_id")) {
    return run_
  }
  let job = report_run_job_row_memo(s(run_, "job_id"), memo)
  if job == @json.null {
    return run_
  }
  match report_run_job_sync_transition(s(job, "state")) {
    Some((nextState, errorCode)) => {
      ignore(db(report_run_job_sync_sql(), args={
        "id": id,
        "state": nextState,
        "code": errorCode,
        "message": report_error_message_for(errorCode),
      }))
      let fresh = report_run_view_row(id) catch { _ => @json.null }
      if fresh != @json.null {
        memo["runview:" + id] = fresh
        fresh
      } else {
        run_
      }
    }
    None => run_
  }
}

///|
/// Whether the caller owns the report run (same requester and department).
/// Read paths that persist job-state syncs must be owner-only: an auditor
/// visible to the department may read another user's run, but reads must
/// never write rows owned by someone else.
fn report_run_owner_matches(a : Json, run_ : Json) -> Bool {
  s(run_, "requested_by") == s(a, "subject") &&
  s(run_, "department") == s(a, "department")
}

///|
/// Persists a terminal job state for one run in its own transaction. Read paths
/// that raise a 409 after syncing must still leave the persisted terminal row
/// behind, and a request transaction rolls that write back, so the sync is run
/// through a separate committed transaction instead. Only the owner's run is
/// synced; an unauthenticated or non-owner lookup is a no-op.
fn report_run_sync_job_state_committed(a : Json, id : String) -> Unit raise {
  let run_ = db(
    "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid",
    args={ "id": id },
  )
  if run_ == @json.null ||
    !report_run_sync_required(s(run_, "state"), s(run_, "job_id")) {
    return
  }
  if !report_run_owner_matches(a, run_) {
    return
  }
  let job = db(
    "select to_jsonb(r) from bridge.resources r where r.id=($1::jsonb->>'id')::uuid",
    args={ "id": s(run_, "job_id") },
  )
  if job == @json.null { return }
  match report_run_job_sync_transition(s(job, "state")) {
    Some((nextState, errorCode)) => {
      ignore(transaction(() => {
        ignore(db(report_run_job_sync_sql(), args={
          "id": id,
          "state": nextState,
          "code": errorCode,
          "message": report_error_message_for(errorCode),
        }))
        @json.null
      }))
    }
    None => ()
  }
}

///|
/// Terminal job-state sync for a report run path. Safe to call before the
/// request transaction opens so a later rejection cannot roll the persisted
/// row back. The caller identity is resolved read-only up front so only an
/// authenticated owner persists the sync; missing/invalid credentials and
/// non-owner callers leave this a no-op and the request transaction below
/// reports the standard auth/permission error contract.
fn report_run_sync_before_request(a : Json, id : String) -> Unit {
  if a == @json.null || !valid_uuid(id) { return }
  try {
    report_run_sync_job_state_committed(a, id)
  } catch {
    _ => ()
  }
  // A dataset expiry transition must commit even when the request below
  // rejects with 409 and rolls the request transaction back.
  report_run_expire_before_request(a, id)
}

///|
/// Extracts a report run id from a report run subresource path so the terminal
/// job sync can be persisted before the request transaction opens.
fn report_run_path_sync_id(path : String) -> String {
  let prefix = "/api/v1/reports/runs/"
  if !path.has_prefix(prefix) { return "" }
  let id = path[prefix.length():path.length()].to_owned()
  let rest = id.split("/").to_array()
  if rest.is_empty() || !valid_uuid(rest[0].to_owned()) { return "" }
  rest[0].to_owned()
}

///|
/// Extracts the run id from the `POST /api/v1/reports/cancel` body so the
/// body-identified cancel form shares the same committed terminal-state and
/// expiry sync as `/api/v1/reports/runs/{id}/cancel` before its request
/// transaction opens. Mirrors `report_run_cancel` id precedence (`id` then
/// `runId`) and returns an empty string for malformed or missing identifiers.
fn report_run_cancel_body_id(b : Json) -> String {
  if !(b is Object(_)) { return "" }
  let id = if !s(b, "id").is_empty() { s(b, "id") } else { s(b, "runId") }
  if valid_uuid(id) { id } else { "" }
}

///|
/// Report-run ids whose committed terminal-state and expiry sync must run
/// before the request transaction opens. Covers the path/body-addressed run
/// itself plus the optional compare baseline, so a compare rejection (409)
/// cannot roll a baseline's terminal job-state sync or expiry update back.
fn report_run_pre_request_sync_ids(
  path : String,
  query : String,
  b : Json,
) -> Array[String] {
  let ids : Array[String] = []
  let syncId = if path == "/api/v1/reports/cancel" {
    report_run_cancel_body_id(b)
  } else {
    report_run_path_sync_id(path)
  }
  if !syncId.is_empty() {
    ids.push(syncId)
  }
  let baseId = report_run_compare_base_id(path, query)
  if !baseId.is_empty() && baseId != syncId {
    ids.push(baseId)
  }
  ids
}

///|
/// Batch job-state sync for list/summary endpoints. Updates every active run
/// whose linked job already reached a terminal state in one statement, using
/// the same state/code mapping and active-state guard as the single-run read
/// path. Callers append a visibility predicate qualified with `r.` and pass
/// `report_run_batch_sync_messages()` merged into the query args.
fn report_run_batch_sync_sql() -> String {
  "update bridge.report_runs r set state=case j.state when 'INVALIDATED' then 'PERMISSION_DENIED' when 'EXPIRED' then 'PERMISSION_DENIED' when 'CANCELLED' then 'CANCELLED' when 'FAILED' then 'FAILED' else r.state end,error_code=case j.state when 'INVALIDATED' then 'REPORT_PERMISSION_CHANGED' when 'EXPIRED' then 'REPORT_PERMISSION_CHANGED' when 'CANCELLED' then 'REPORT_CANCELLED' when 'FAILED' then 'REPORT_EXECUTION_FAILED' else r.error_code end,error_message=coalesce(nullif(r.error_message,''),case j.state when 'INVALIDATED' then $1::jsonb->>'syncPermissionDeniedMessage' when 'EXPIRED' then $1::jsonb->>'syncPermissionDeniedMessage' when 'CANCELLED' then $1::jsonb->>'syncCancelledMessage' when 'FAILED' then $1::jsonb->>'syncFailedMessage' else r.error_message end),completed_at=coalesce(r.completed_at,now()),updated_at=now() from bridge.resources j where r.job_id=j.id and r.state in ('QUEUED','RUNNING') and j.state in ('INVALIDATED','EXPIRED','CANCELLED','FAILED')"
}

///|
fn report_run_batch_sync_messages() -> Json {
  {
    "syncPermissionDeniedMessage": report_error_message_for(
      "REPORT_PERMISSION_CHANGED",
    ),
    "syncCancelledMessage": report_error_message_for("REPORT_CANCELLED"),
    "syncFailedMessage": report_error_message_for("REPORT_EXECUTION_FAILED"),
  }
}

///|
fn report_dataset_row(runId : String) -> Json raise {
  db(
    "select to_jsonb(d)||jsonb_build_object('expired',coalesce(d.expires_at<=now(),false)) from bridge.report_datasets d where d.run_id=($1::jsonb->>'id')::uuid order by d.created_at desc limit 1",
    args={ "id": runId },
  )
}

///|
/// Return only the requested page to the API process. Visibility projection
/// preserves row order and cardinality, so it is still applied in MoonBit after
/// this bounded SQL page instead of shipping every dataset row on each request.
fn report_dataset_page_sql() -> String {
  "select (to_jsonb(d)-'rows')||jsonb_build_object('expired',coalesce(d.expires_at<=now(),false),'rows',coalesce((select jsonb_agg(page.item order by page.ord) from (select item,ord from jsonb_array_elements(d.rows) with ordinality as entries(item,ord) order by ord limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int) page),'[]'::jsonb),'totalRows',jsonb_array_length(d.rows)) from bridge.report_datasets d where d.run_id=($1::jsonb->>'id')::uuid order by d.created_at desc limit 1"
}

///|
fn report_dataset_page_row(
  runId : String,
  page : Int32,
  pageSize : Int32,
) -> Json raise {
  db(
    report_dataset_page_sql(),
    args={
      "id": runId,
      "pageSize": pageSize,
      "offset": report_page_offset(page, pageSize),
    },
  )
}

///|
/// Memo-aware preview page lookup: a prefetched `datasetpage:<id>` entry (even a
/// `null` entry for runs without a dataset) avoids one query per run on list
/// pages; other page sizes keep the live SQL path.
fn report_dataset_page_row_memo(
  runId : String,
  page : Int32,
  pageSize : Int32,
  memo : Map[String, Json],
) -> Json raise {
  if page == 1 && pageSize == REPORT_PREVIEW_ROW_LIMIT {
    let key = "datasetpage:" + runId
    if memo.get(key) is Some(dataset) {
      return dataset
    }
  }
  report_dataset_page_row(runId, page, pageSize)
}

///|
/// Comparison needs KPI metadata and expiry only, never detail rows. Avoid
/// detaching and decoding both full datasets for this read-only operation.
fn report_dataset_metadata_sql() -> String {
  "select (to_jsonb(d)-'rows')||jsonb_build_object('expired',coalesce(d.expires_at<=now(),false)) from bridge.report_datasets d where d.run_id=($1::jsonb->>'id')::uuid order by d.created_at desc limit 1"
}

///|
fn report_dataset_metadata_row(runId : String) -> Json raise {
  db(report_dataset_metadata_sql(), args={ "id": runId })
}

///|
/// Default retention window for generated report datasets (one hour).
const REPORT_DATASET_TTL_DEFAULT_SECONDS : Int32 = 3600

///|
/// Smallest allowed report dataset retention window.
const REPORT_DATASET_TTL_MIN_SECONDS : Int32 = 60

///|
/// Largest allowed report dataset retention window (24 hours).
const REPORT_DATASET_TTL_MAX_SECONDS : Int32 = 86400

///|
/// Validates a dataset retention window so a malformed or out-of-range value
/// never reaches the SQL interval or silently extends dataset retention.
fn report_dataset_ttl_checked(ttlSeconds : Int32) -> Int32 raise {
  check(
    ttlSeconds >= REPORT_DATASET_TTL_MIN_SECONDS &&
    ttlSeconds <= REPORT_DATASET_TTL_MAX_SECONDS,
    503,
    "REPORT_DATASET_TTL_INVALID",
  )
  ttlSeconds
}

///|
/// Dataset retention window in seconds. The optional
/// `MB_REPORT_DATASET_TTL_SECONDS` must be an integer within 60..86400;
/// malformed or out-of-range values fail closed at API/Worker startup and at
/// report completion instead of silently reverting to the default window.
fn report_dataset_ttl_seconds() -> Int32 raise {
  match @env.get_env_var("MB_REPORT_DATASET_TTL_SECONDS") {
    None => REPORT_DATASET_TTL_DEFAULT_SECONDS
    Some(raw) => {
      let text = raw.trim().to_owned()
      check(!text.is_empty(), 503, "REPORT_DATASET_TTL_INVALID")
      let value : Int32 = @string.from_str(text) catch {
        _ => raise Reject(503, "REPORT_DATASET_TTL_INVALID")
      }
      report_dataset_ttl_checked(value)
    }
  }
}

///|
fn report_run_visible(a : Json, run : Json) -> Bool {
  s(run, "department") == s(a, "department") &&
  (s(run, "requested_by") == s(a, "subject") || report_auditor(a))
}

///|
fn report_check_run_access(a : Json, run : Json) -> Json raise {
  report_check_run_access_memo(a, run, Map([]))
}

///|
/// Memo-aware variant used when one request re-authorizes several runs (the
/// export list source pass). The memo must be scoped to one request and one
/// acting identity; authorization checks and error codes are unchanged.
fn report_check_run_access_memo(
  a : Json,
  run : Json,
  memo : Map[String, Json],
) -> Json raise {
  check(
    s(run, "requested_by") == s(a, "subject") &&
    s(run, "department") == s(a, "department"),
    403,
    "REPORT_RUN_FORBIDDEN",
  )
  let spec = get(run, "resolved_spec")
  check(spec is Object(_) && !obj(spec).is_empty(), 409, "REPORT_RUN_NOT_READY")
  let context = report_resolve_spec_memo(a, spec, memo)
  // A historical dataset keeps the row scope it was generated with. Once the
  // current data scope no longer covers that snapshot (narrowed subordinate
  // set, lost department scope or changed identity), fail closed instead of
  // serving rows this identity may no longer see.
  check(
    report_data_scope_covers(
      get(run, "data_scope_snapshot"),
      get(context, "dataScope"),
    ),
    403,
    "REPORT_SCOPE_CHANGED",
  )
  context
}

///|
/// Re-check the bound template at execution time: a queued run must not keep
/// generating after its template is disabled/archived or the recipient loses
/// template USE permission. Runs without a template skip this gate.
fn report_run_template_usable(a : Json, run : Json) -> Unit raise {
  let templateId = s(run, "template_id")
  if templateId.is_empty() {
    return
  }
  check(valid_uuid(templateId), 404, "REPORT_TEMPLATE_NOT_FOUND")
  let template = db(
    "select to_jsonb(t) from bridge.report_templates t where t.id=($1::jsonb->>'id')::uuid",
    args={ "id": templateId },
  )
  if template == @json.null {
    raise Reject(409, "REPORT_TEMPLATE_INACTIVE")
  }
  report_template_require_usable(template, a)
}

///|
/// Effective run state mirrors the detail view and the export list: a
/// COMPLETED/PARTIAL run whose latest dataset expired is reported as EXPIRED
/// even before the maintenance sweep persists the transition. Failed, running
/// and other states are unaffected.
fn report_run_effective_state(storedState : String, datasetExpired : Bool) -> String {
  if storedState == "EXPIRED" {
    "EXPIRED"
  } else if (storedState == "COMPLETED" || storedState == "PARTIAL") &&
    datasetExpired {
    "EXPIRED"
  } else {
    storedState
  }
}

///|
/// Read-only effective state for an active run whose linked job already
/// reached a terminal state. Mirrors `report_run_job_sync_transition` and
/// `report_run_effective_state_sql` without writing the row.
fn report_run_effective_job_state(state : String, jobState : String) -> String {
  if !report_run_active_state(state) {
    return state
  }
  match report_run_job_sync_transition(jobState) {
    Some((nextState, _)) => nextState
    None => state
  }
}

///|
/// Whether an owner's run should persist the expiry transition. Only a
/// COMPLETED/PARTIAL run whose latest dataset has expired is eligible, matching
/// `report_run_effective_state`; terminal failure, active and already-EXPIRED
/// runs are never rewritten.
fn report_run_should_persist_expired(
  owner : Bool,
  storedState : String,
  datasetExpired : Bool,
) -> Bool {
  owner &&
  (storedState == "COMPLETED" || storedState == "PARTIAL") &&
  datasetExpired
}

///|
/// Conditional expiry transition. The state and latest-dataset expiry checks
/// are part of the UPDATE so a concurrent cancellation, failure or refresh can
/// never be overwritten, and the statement is safe to run from the pre-request
/// committed transaction before a 409 response rolls the request transaction
/// back.
fn report_run_expire_sql() -> String {
  "update bridge.report_runs r set state='EXPIRED',updated_at=now() where r.id=($1::jsonb->>'id')::uuid and r.state in ('COMPLETED','PARTIAL') and coalesce((select d.expires_at<=now() from bridge.report_datasets d where d.run_id=r.id order by d.created_at desc limit 1),false)"
}

///|
/// Persists the expired transition for one owned run in its own committed
/// transaction. Call before the request transaction opens: dataset pagination,
/// drilldown, compare and export creation reject with 409 right after checking
/// expiry, which would otherwise roll the UPDATE back with the request.
/// Non-owner, missing or invalid ids are a no-op.
fn report_run_expire_state_committed(a : Json, id : String) -> Unit raise {
  if a == @json.null || !valid_uuid(id) { return }
  let run_ = db(
    "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid",
    args={ "id": id },
  )
  if run_ == @json.null {
    return
  }
  if !report_run_owner_matches(a, run_) {
    return
  }
  let state = s(run_, "state")
  if !(state == "COMPLETED" || state == "PARTIAL") {
    return
  }
  let dataset = report_dataset_row(id)
  let expired = dataset != @json.null && flag(dataset, "expired")
  if !report_run_should_persist_expired(true, state, expired) {
    return
  }
  ignore(transaction(() => {
    ignore(db(report_run_expire_sql(), args={ "id": id }))
    @json.null
  }))
}

///|
/// Pre-request expiry sync for a report run path. Uses the same read-only
/// identity resolution as the terminal job sync so unauthenticated callers
/// leave this a no-op and the request still returns the standard auth error.
fn report_run_expire_before_request(a : Json, id : String) -> Unit {
  if a == @json.null || !valid_uuid(id) { return }
  try {
    report_run_expire_state_committed(a, id)
  } catch {
    _ => ()
  }
}

///|
/// Extracts an optional `baseRunId` from a run compare query so an expired
/// baseline run is persisted owner-only before the compare request transaction
/// rejects with 409.
fn report_run_compare_base_id(path : String, query : String) -> String {
  if !path.has_suffix("/compare") {
    return ""
  }
  let id = report_query_map(query).get("baseRunId").unwrap_or("")
  if valid_uuid(id) {
    id
  } else {
    ""
  }
}

///|
/// SQL projection of an active run's linked terminal job state, using alias
/// `r`. Mirrors `report_run_job_sync_transition` and
/// `report_run_projected_job_state` without mutating rows, so auditor reads
/// and metrics see the same effective state as the owner read path.
fn report_run_job_effective_state_sql() -> String {
  "coalesce((select case j.state when 'INVALIDATED' then 'PERMISSION_DENIED' when 'EXPIRED' then 'PERMISSION_DENIED' when 'CANCELLED' then 'CANCELLED' when 'FAILED' then 'FAILED' else r.state end from bridge.resources j where j.id=r.job_id and j.state in ('INVALIDATED','EXPIRED','CANCELLED','FAILED') limit 1),r.state)"
}

///|
/// SQL expression for the effective expiry state, using alias `r`. Mirrors
/// `report_run_effective_state` and the latest-dataset lookup used by the
/// detail view.
fn report_run_expiry_state_sql() -> String {
  "case when r.state='EXPIRED' or (r.state in ('COMPLETED','PARTIAL') and coalesce((select d.expires_at<=now() from bridge.report_datasets d where d.run_id=r.id order by d.created_at desc limit 1),false)) then 'EXPIRED' else r.state end"
}

///|
/// SQL expression for the effective run state, using alias `r`. It combines
/// the terminal job projection for active runs with the expiry projection for
/// completed runs, mirroring `report_run_effective_state`,
/// `report_run_effective_job_state` and the list/metric read paths.
fn report_run_effective_state_sql() -> String {
  "case when r.state in ('QUEUED','RUNNING') then " +
  report_run_job_effective_state_sql() +
  " else " +
  report_run_expiry_state_sql() +
  " end"
}

///|
/// Shared list predicate so filtering and total counting use the same
/// effective state as the returned rows instead of the stale stored state.
fn report_run_list_predicate() -> String {
  "r.department=$1::jsonb->>'department' and (r.requested_by=$1::jsonb->>'subject' or ($1::jsonb->>'auditor')::boolean) and ($1::jsonb->>'state'='' or (" +
  report_run_effective_state_sql() +
  ")=$1::jsonb->>'state') and ($1::jsonb->>'keyword'='%%' or lower(r.question) like $1::jsonb->>'keyword' or lower(r.template_name) like $1::jsonb->>'keyword' or lower(r.id::text) like $1::jsonb->>'keyword')"
}

///|
fn report_run_summary(row_ : Json) -> Json {
  let state = match s(row_, "__effective_state") {
    "" => s(row_, "state")
    value => value
  }
  {
    "id": s(row_, "id"),
    "runId": s(row_, "id"),
    "templateId": s(row_, "template_id"),
    "templateVersion": n(row_, "template_version"),
    "templateName": s(row_, "template_name"),
    "reportId": s(row_, "report_id"),
    "scheduleId": s(row_, "schedule_id"),
    "trigger": s(row_, "trigger"),
    "requestedBy": s(row_, "requested_by"),
    "department": s(row_, "department"),
    "question": s(row_, "question"),
    "state": state,
    "status": state,
    "errorCode": s(row_, "error_code"),
    "errorMessage": s(row_, "error_message"),
    "message": s(row_, "message"),
    "createdAt": s(row_, "created_at"),
    "completedAt": s(row_, "completed_at"),
    "updatedAt": s(row_, "updated_at"),
    "expiresAt": s(row_, "expires_at"),
    "agentExecutionIds": get(row_, "agent_execution_ids"),
    "hasDataset": s(row_, "dataset_id") != "",
    "draftId": s(row_, "draft_id"),
    "plannerMode": s(row_, "planner_mode"),
    "failureDetails": get(row_, "failure_details"),
  }
}

///|
fn report_insert_run(a : Json, fields : Json) -> Json raise {
  let id = if s(fields, "id").is_empty() { uuid() } else { s(fields, "id") }
  let payload = join(fields, {
    "id": id,
    "requestedBy": s(a, "subject"),
    "binding": s(a, "id"),
    "department": s(a, "department"),
  })
  db(
    (
      #|insert into bridge.report_runs(
      #| id,template_id,template_version,template_name,report_id,schedule_id,schedule_snapshot,
      #| trigger,requested_by,binding,department,question,resolved_spec,
      #| data_scope_snapshot,policy_snapshot,agent_execution_ids,dataset_id,
      #| state,error_code,error_message,message,cache_key,job_id,completed_at,expires_at
      #|)
      #|select ($1::jsonb->>'id')::uuid,
      #| nullif($1::jsonb->>'templateId','')::uuid,
      #| coalesce(($1::jsonb->>'templateVersion')::int,0),
      #| coalesce($1::jsonb->>'templateName',''),
      #| nullif($1::jsonb->>'reportId','')::uuid,
      #| nullif($1::jsonb->>'scheduleId','')::uuid,
      #| coalesce($1::jsonb->'scheduleSnapshot','{}'::jsonb),
      #| coalesce(nullif($1::jsonb->>'trigger',''),'USER'),
      #| $1::jsonb->>'requestedBy',
      #| ($1::jsonb->>'binding')::uuid,
      #| $1::jsonb->>'department',
      #| coalesce($1::jsonb->>'question',''),
      #| coalesce($1::jsonb->'resolvedSpec','{}'::jsonb),
      #| coalesce($1::jsonb->'dataScopeSnapshot','{}'::jsonb),
      #| coalesce($1::jsonb->'policySnapshot','{}'::jsonb),
      #| coalesce($1::jsonb->'agentExecutionIds','[]'::jsonb),
      #| nullif($1::jsonb->>'dataset_id','')::uuid,
      #| $1::jsonb->>'state',
      #| coalesce($1::jsonb->>'errorCode',''),
      #| coalesce($1::jsonb->>'errorMessage',''),
      #| coalesce($1::jsonb->>'message',''),
      #| coalesce($1::jsonb->>'cacheKey',''),
      #| nullif($1::jsonb->>'jobId','')::uuid,
      #| case when nullif($1::jsonb->>'completedAt','') is not null then ($1::jsonb->>'completedAt')::timestamptz else null end,
      #| case when nullif($1::jsonb->>'expiresAt','') is not null then ($1::jsonb->>'expiresAt')::timestamptz else null end
      #|returning to_jsonb(report_runs)
    ),
    args=payload,
  )
}

///|
/// Terminal failure runs still need to carry why they were created: the
/// trigger source and, for scheduled failures, the originating schedule so the
/// run stays traceable in schedule history instead of looking like a manual run.
fn report_terminal_run_links(
  trigger : String,
  scheduleId : String,
  reportId : String,
) -> Json {
  {
    "trigger": if trigger.is_empty() { "USER" } else { trigger },
    "scheduleId": scheduleId,
    "reportId": reportId,
  }
}

///|
/// A schedule-triggered run records the saved report its schedule was linked
/// to as provenance. The schedule owner already validated the saved-report
/// reference and template binding at save time, and every recipient is checked
/// against the frozen schedule/template, so the recipient does not need to own
/// the saved report. An explicit request-level saved report reference still
/// wins, and malformed legacy links are dropped instead of breaking run
/// creation on the UUID column.
fn report_run_report_link(report_id : String, report_link : String) -> String {
  if !report_id.is_empty() {
    report_id
  } else if report_link.is_empty() || !valid_uuid(report_link) {
    ""
  } else {
    report_link
  }
}

///|
fn report_terminal_run(
  a : Json,
  state : String,
  errorCode : String,
  message : String,
  question~ : String = "",
  spec~ : Json = @json.null,
  templateId~ : String = "",
  templateVersion~ : Int32 = 0,
  templateName~ : String = "",
  report_id~ : String = "",
  schedule_id~ : String = "",
  schedule_snapshot~ : Json = @json.null,
  trigger~ : String = "USER",
) -> Json raise {
  let safeSpec = if spec is Object(_) {
    spec
  } else {
    {
      "schemaVersion": REPORT_SCHEMA_VERSION,
      "name": if question.is_empty() { "报表请求" } else { question[:80].to_owned() },
      "description": "",
      "agentBindings": [],
      "dataScope": { "type": "CURRENT_USER" },
      "filters": [],
      "metrics": [],
      "dimensions": [],
      "visualizations": [],
    }
  }
  let (boundVersion, boundName) = report_template_meta_for_binding(
    templateId,
    templateVersion,
    templateName,
  )
  let row_ = report_insert_run(a, join(report_terminal_run_links(trigger, schedule_id, report_id), {
    "templateId": templateId,
    "templateVersion": boundVersion,
    "templateName": boundName,
    "scheduleSnapshot": schedule_snapshot,
    "question": question,
    "resolvedSpec": safeSpec,
    "dataScopeSnapshot": {},
    "policySnapshot": report_policy_snapshot(a),
    "state": state,
    "errorCode": errorCode,
    "errorMessage": message,
    "message": message,
    "completedAt": str(db("select to_jsonb(now())")),
  }))
  event(s(a, "subject"), s(row_, "id"), "report.run." + state, details={
    "errorCode": errorCode,
  })
  report_run_summary(row_)
}

///|
/// Best-effort compensation used when a queued report run cannot be inserted
/// after its job resource was created: the provisional job is cancelled so a
/// caught rejection never leaves an orphan QUEUED task behind.
fn report_queue_run_cancel_job(jobId : String) -> Unit {
  if !valid_uuid(jobId) {
    return
  }
  try {
    ignore(db(
      "update bridge.resources set state='CANCELLED',result=jsonb_build_object('errorCode','REPORT_QUEUE_FAILED'),rev=rev+1,updated=clock_timestamp() where id=($1::jsonb->>'id')::uuid and kind='runs' and state='QUEUED'",
      args={ "id": jobId },
    ))
  } catch {
    _ => ()
  }
}

///|
/// Template metadata recorded on a queued run must describe the spec that run
/// actually executes. A saved report freezes its template version/name with
/// its own spec snapshot, so a run reusing that spec keeps the frozen metadata;
/// an explicit or merged different spec refreshes to the current template
/// metadata. Legacy rows with a missing version or name still fall back for
/// only the missing field. Mirrors the schedule save rule so runs, schedules
/// and saved reports never pair a historical or new spec with the wrong
/// template snapshot.
fn report_run_template_meta(
  saved : Json,
  savedTemplateId : String,
  templateId : String,
  spec : Json,
  template : Json,
) -> (Int32, String) {
  if templateId.is_empty() || template == @json.null {
    return (0, "")
  }
  if saved != @json.null && savedTemplateId == templateId &&
    get(saved, "spec") == spec {
    return report_saved_report_template_meta(
      n(saved, "template_version"),
      s(saved, "template_name"),
      template,
    )
  }
  (n(template, "version"), s(template, "name"))
}

///|
fn report_queue_run(
  a : Json,
  spec : Json,
  question~ : String = "",
  template_id~ : String = "",
  template_version~ : Int32 = 0,
  template_name~ : String = "",
  report_id~ : String = "",
  report_link~ : String = "",
  schedule_id~ : String = "",
  schedule_snapshot~ : Json = @json.null,
  trigger~ : String = "USER",
) -> Json raise {
  let mut runTemplateId = template_id
  let mut runTemplateVersion = template_version
  let mut runTemplateName = template_name
  let mut templateChecked = false
  if !report_id.is_empty() {
    let saved = report_saved_report_row(a, report_id)
    let savedTemplateId = s(saved, "template_id")
    runTemplateId = report_saved_template_binding(template_id, savedTemplateId)
    if !savedTemplateId.is_empty() {
      let template = report_template_view_row(savedTemplateId)
      report_template_require_usable(template, a)
      let (version, name_) = report_run_template_meta(
        saved,
        savedTemplateId,
        runTemplateId,
        spec,
        template,
      )
      runTemplateVersion = version
      runTemplateName = name_
      templateChecked = true
    }
  }
  if !runTemplateId.is_empty() && !templateChecked {
    check(valid_uuid(runTemplateId), 404, "REPORT_TEMPLATE_NOT_FOUND")
    report_template_require_usable(report_template_view_row(runTemplateId), a)
  }
  let (normalizedTemplateVersion, normalizedTemplateName) =
    report_template_meta_for_binding(
      runTemplateId,
      runTemplateVersion,
      runTemplateName,
    )
  runTemplateVersion = normalizedTemplateVersion
  runTemplateName = normalizedTemplateName
  if !schedule_id.is_empty() {
    check(valid_uuid(schedule_id), 404, "REPORT_SCHEDULE_NOT_FOUND")
  }
  let context = report_resolve_spec(a, spec)
  if trigger == "SCHEDULE" {
    check(report_context_schedule_allowed(context), 403, "REPORT_SCHEDULE_DENIED")
  }
  let resolvedSpec = get(context, "spec")
  let cacheKey = hash({
    "subject": s(a, "subject"),
    "department": s(a, "department"),
    "epoch": n(a, "epoch"),
    "agents": get(context, "agents"),
    "spec": resolvedSpec,
    "dataScope": get(context, "dataScope"),
    "policy": get(context, "policy"),
  })
  let runId = uuid()
  // Create the job resource before persisting the run row: callers catch a
  // rejection here and record a terminal run in the same transaction, so a
  // provisional QUEUED run must not exist yet or it would be committed as an
  // orphan alongside the terminal row.
  let job = create_resource(
    a,
    definition("report.generate", department=s(a, "department")),
    "runs",
    "QUEUED",
    runId,
    { "input": { "reportRunId": runId } },
    scope=planning_scope(a),
  )
  let mut runInserted = false
  errdefer (
    if !runInserted {
      // The job was created but the run row could not be persisted: cancel the
      // provisional job so a caught rejection leaves no orphan QUEUED task.
      report_queue_run_cancel_job(s(job, "id"))
    }
  )
  let persistedReportId = report_run_report_link(report_id, report_link)
  let run_ = report_insert_run(a, {
    "id": runId,
    "templateId": runTemplateId,
    "templateVersion": runTemplateVersion,
    "templateName": runTemplateName,
    "reportId": persistedReportId,
    "scheduleId": schedule_id,
    "scheduleSnapshot": schedule_snapshot,
    "trigger": trigger,
    "question": question,
    "resolvedSpec": resolvedSpec,
    "dataScopeSnapshot": get(context, "dataScope"),
    "policySnapshot": get(context, "policy"),
    "state": "QUEUED",
    "cacheKey": cacheKey,
    "jobId": s(job, "id"),
  })
  runInserted = true
  event(s(a, "subject"), runId, "report.run.queued", details={
    "templateId": runTemplateId,
    "trigger": trigger,
    "cacheKey": cacheKey,
  })
  let fresh = report_run_view_row(runId)
  ignore(run_)
  join(report_run_summary(fresh), {
    "spec": resolvedSpec,
    "dataScopeSnapshot": get(context, "dataScope"),
    "policySnapshot": get(context, "policy"),
    "result": {
      "state": "QUEUED",
      "message": "报表任务已提交，正在按当前权限生成数据。",
    },
    "jobId": s(job, "id"),
  })
}

///|
fn report_error_message_for(code : String) -> String {
  match code {
    "REPORT_NO_AGENT" => "当前账号没有可用于报表的 Agent，请联系部门负责人授权。"
    "REPORT_AGENT_DENIED" => "当前账号无权使用该报表 Agent，请联系部门负责人确认授权。"
    "REPORT_METRIC_DENIED" => "当前账号无权查看所选指标，请联系部门负责人确认指标权限。"
    "REPORT_DIMENSION_DENIED" => "当前账号无权使用所选分析维度，请联系部门负责人确认权限。"
    "REPORT_FILTER_DENIED" => "当前账号无权按所选字段筛选，请调整筛选条件或联系部门负责人。"
    "REPORT_DATA_SCOPE_DENIED" => "当前账号的数据范围不支持该报表请求，请改为本人范围或申请授权。"
    "REPORT_METRIC_UNAVAILABLE" => "当前已授权的 Agent 缺少所需指标能力，请联系部门负责人调整 Agent 报表能力。"
    "REPORT_DIMENSION_UNAVAILABLE" => "当前已授权的 Agent 缺少所需维度能力，请联系部门负责人调整 Agent 报表能力。"
    "REPORT_SPEC_FORBIDDEN" => "报表定义包含不允许的内容（SQL、URL、脚本或未知表达式），已拒绝执行。"
    "REPORT_SPEC_INVALID" => "报表定义不完整或字段不受支持，请检查后重试。"
    "REPORT_INPUT_MISSING" => "报表缺少必要的查询条件，请补充业务对象或时间范围后重试。"
    "REPORT_SCOPE_MISMATCH" => "来源数据未通过部门隔离校验，已停止展示。"
    "REPORT_SOURCE_UNAVAILABLE" => "来源 Agent 暂时无法返回数据，请稍后重试。"
    "REPORT_SCHEDULE_DENIED" => "该 Agent 未开放定时报表能力，请联系部门负责人调整 Agent 报表能力。"
    "REPORT_SCHEDULE_RECIPIENT_INVALID" => "定时任务接收人不存在、未启用或不在当前部门，请检查用户名后重试。"
    "REPORT_TEMPLATE_INACTIVE" => "该报表模板已停用或归档，无法继续生成。"
    "REPORT_TEMPLATE_FORBIDDEN" => "当前账号无权使用该报表模板，请联系部门负责人确认授权。"
    "REPORT_TEMPLATE_IN_USE" => "该模板仍被保存报表或定时任务引用，请先解除引用或改为归档。"
    "REPORT_IN_USE" => "该保存报表仍被定时任务引用，请先解除定时任务关联或删除定时任务。"
    "REPORT_SUBSCRIPTION_INVALID" => "订阅设置缺少有效的启用状态，请刷新后重试。"
    "REPORT_TEMPLATE_MISMATCH" => "保存报表与所选模板不一致，请重新选择对应模板或保存后再试。"
    "REPORT_SCOPE_CHANGED" => "数据范围权限已变化，原报表数据不可继续查看，请重新生成报表。"
    "REPORT_EXPIRED" => "报表数据集已过期，请重新生成。"
    "REPORT_DRAFT_NOT_FOUND" => "模板草案不存在或已过期。"
    "REPORT_DRAFT_FORBIDDEN" => "当前账号无权访问该模板草案。"
    "REPORT_DRAFT_INVALID" => "模板草案参数无效。"
    "REPORT_DRAFT_INPUT_REQUIRED" => "请补充本轮修改要求。"
    "REPORT_DRAFT_NOT_READY" => "模板草案尚未生成完成。"
    "REPORT_DRAFT_PREVIEW_INCOMPLETE" => "预览未完整成功，不能作为正式模板应用。"
    "REPORT_DRAFT_SPEC_CHANGED" => "草案内容已变化，请重新预览后再应用。"
    "REPORT_TEMPLATE_NAME_EXISTS" => "同一归属范围下已存在同名有效模板。"
    _ => "报表生成未成功，请稍后重试或联系部门负责人。"
  }
}

///|
fn report_safe_error_state(status : Int32, code : String) -> String {
  if status == 403 || code.contains("DENIED") || code.contains("FORBIDDEN") ||
    code.contains("UNAVAILABLE") {
    "PERMISSION_DENIED"
  } else if code.contains("INPUT_MISSING") || code.contains("NEEDS_INPUT") {
    "NEEDS_INPUT"
  } else {
    "FAILED"
  }
}

///|
fn report_assistant_generate(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["question", "templateId", "conversationId"])
  let question = report_request_required_text(
    b,
    "question",
    3000,
    "REPORT_SPEC_INVALID",
  )
  report_validate_text(question, 3000)
  let templateId = report_request_text(b, "templateId", "REPORT_SPEC_INVALID")
  let conversationId = report_request_text(
    b,
    "conversationId",
    "REPORT_SPEC_INVALID",
  )
  if !conversationId.is_empty() {
    ignore(conversation_row(a, conversationId))
  }
  if !templateId.is_empty() {
    let template = report_template_view_row(templateId)
    report_template_require_usable(template, a)
    return try {
      report_queue_run(
        a,
        get(template, "spec"),
        question~,
        template_id=templateId,
        template_version=n(template, "version"),
        template_name=s(template, "name"),
        trigger="TEMPLATE",
      )
    } catch {
      Reject(status, code) => {
        let errorState = report_safe_error_state(status, code)
        report_terminal_run(
          a,
          errorState,
          code,
          report_error_message_for(code),
          question~,
          spec=get(template, "spec"),
          templateId=templateId,
          templateVersion=n(template, "version"),
          templateName=s(template, "name"),
          trigger="TEMPLATE",
        )
      }
      _ => {
        report_terminal_run(
          a,
          "FAILED",
          "REPORT_EXECUTION_FAILED",
          report_error_message_for("REPORT_EXECUTION_FAILED"),
          question~,
          spec=get(template, "spec"),
          templateId=templateId,
          templateVersion=n(template, "version"),
          templateName=s(template, "name"),
          trigger="TEMPLATE",
        )
      }
    }
  }
  report_assistant_generate_plan(
    a,
    b,
    join(report_plan_from_question(a, question), { "plannerMode": "rules" }),
  )
}

///|
/// Keep dual-mode provenance consistent for queued, clarification, denied and
/// failed outcomes. Clients must be able to tell a model plan from a degraded
/// rules fallback even when no dataset is produced.
fn report_assistant_plan_metadata(plan : Json) -> Json {
  {
    "plannerMessage": s(plan, "message"),
    "plannerMode": s(plan, "plannerMode"),
    "matchedAgents": get(plan, "matchedAgents"),
    "degraded": flag(plan, "degraded"),
    "degradationReason": s(plan, "degradationReason"),
  }
}

///|
fn report_assistant_generate_plan(a : Json, b : Json, plan : Json) -> Json raise {
  console_only(a)
  let question = report_request_required_text(
    b,
    "question",
    3000,
    "REPORT_SPEC_INVALID",
  )
  report_validate_text(question, 3000)
  let conversationId = report_request_text(
    b,
    "conversationId",
    "REPORT_SPEC_INVALID",
  )
  if !conversationId.is_empty() {
    ignore(conversation_row(a, conversationId))
  }
  let planState = s(plan, "state")
  let metadata = report_assistant_plan_metadata(plan)
  if planState != "READY" {
    return join(
      report_terminal_run(
        a,
        planState,
        s(plan, "errorCode"),
        s(plan, "message"),
        question~,
        trigger="ASSISTANT",
      ),
      metadata,
    )
  }
  let spec = get(plan, "spec")
  try {
    let result = report_queue_run(a, spec, question~, trigger="ASSISTANT")
    join(result, metadata)
  } catch {
    Reject(status, code) => {
      let errorState = report_safe_error_state(status, code)
      join(
        report_terminal_run(
          a,
          errorState,
          code,
          report_error_message_for(code),
          question~,
          spec~,
          trigger="ASSISTANT",
        ),
        metadata,
      )
    }
    _ => {
      join(
        report_terminal_run(
          a,
          "FAILED",
          "REPORT_EXECUTION_FAILED",
          report_error_message_for("REPORT_EXECUTION_FAILED"),
          question~,
          spec~,
          trigger="ASSISTANT",
        ),
        metadata,
      )
    }
  }
}

///|
async fn report_assistant_generate_api(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["question", "templateId", "conversationId"])
  let a = transaction(() => {
    let actor = authenticate(req)
    console_only(actor)
    actor
  })
  let templateId = report_request_text(
    input,
    "templateId",
    "REPORT_SPEC_INVALID",
  )
  ignore(report_request_text(input, "conversationId", "REPORT_SPEC_INVALID"))
  if !templateId.is_empty() {
    return transaction(() => once(a, api_path(req), header(req, "Idempotency-Key"), input, () => report_assistant_generate(a, input)))
  }
  let question = report_request_required_text(
    input,
    "question",
    3000,
    "REPORT_SPEC_INVALID",
  )
  let key = header(req, "Idempotency-Key")
  // Reserve the idempotency key before the model call so concurrent retries
  // share one model invocation and one queued run. Failed calls release the
  // reservation so the caller can retry with the same key.
  let ticket = transaction(() => idempotency_begin(a, api_path(req), key, input))
  if !flag(ticket, "accepted") {
    return get(ticket, "response")
  }
  let reservation = s(ticket, "ticket")
  errdefer ignore(transaction(() => idempotency_abort(a, api_path(req), key, reservation)))
  let plan = report_plan_with_model(a, question)
  transaction(() => {
    let current = identity_revalidate(req, a)
    console_only(current)
    let created = report_assistant_generate_plan(current, input, plan)
    idempotency_finish(a, api_path(req), key, input, reservation, created)
  })
}

///|
fn report_preview_run(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, [
    "templateId", "reportId", "spec", "question", "filters", "metrics",
    "dimensions", "visualizations", "dataScope", "name",
  ])
  let templateId = report_request_text(b, "templateId", "REPORT_SPEC_INVALID")
  let reportId = report_request_text(b, "reportId", "REPORT_SPEC_INVALID")
  let question = report_request_text(b, "question", "REPORT_SPEC_INVALID")
  let mut template : Json = @json.null
  if !templateId.is_empty() {
    template = report_template_view_row(templateId)
    report_template_require_usable(template, a)
  }
  let mut spec = report_request_object(b, "spec", @json.null, "REPORT_SPEC_INVALID")
  report_request_object_or_null(b, "filters", "REPORT_SPEC_INVALID")
  report_request_object_or_null(b, "dataScope", "REPORT_SPEC_INVALID")
  report_request_array_or_null(b, "metrics", "REPORT_SPEC_INVALID")
  report_request_array_or_null(b, "dimensions", "REPORT_SPEC_INVALID")
  report_request_array_or_null(b, "visualizations", "REPORT_SPEC_INVALID")
  ignore(report_request_text(b, "name", "REPORT_SPEC_INVALID"))
  let savedReport = if !reportId.is_empty() {
    report_saved_report_row(a, reportId)
  } else {
    @json.null
  }
  if !(spec is Object(_)) {
    if savedReport != @json.null {
      spec = get(savedReport, "spec")
    } else if template != @json.null {
      spec = get(template, "spec")
    } else if !question.is_empty() {
      let plan = report_plan_from_question(
        a,
        report_request_required_text(b, "question", 3000, "REPORT_SPEC_INVALID"),
      )
      if s(plan, "state") != "READY" {
        return report_terminal_run(
          a,
          s(plan, "state"),
          s(plan, "errorCode"),
          s(plan, "message"),
          question~,
          trigger="PREVIEW",
        )
      }
      spec = get(plan, "spec")
    } else {
      raise Reject(422, "REPORT_SPEC_INVALID")
    }
  } else if template != @json.null {
    let base = get(template, "spec")
    if base is Object(_) {
      let merged = obj(spec).copy()
      if !merged.contains("schemaVersion") {
        merged["schemaVersion"] = get(base, "schemaVersion")
      }
      if !merged.contains("agentBindings") {
        merged["agentBindings"] = get(base, "agentBindings")
      }
      if !merged.contains("filters") {
        merged["filters"] = get(base, "filters")
      }
      if !merged.contains("metrics") {
        merged["metrics"] = get(base, "metrics")
      }
      if !merged.contains("dimensions") {
        merged["dimensions"] = get(base, "dimensions")
      }
      if !merged.contains("visualizations") {
        merged["visualizations"] = get(base, "visualizations")
      }
      if !merged.contains("dataScope") {
        merged["dataScope"] = get(base, "dataScope")
      }
      if !merged.contains("name") {
        merged["name"] = get(base, "name")
      }
      if !merged.contains("description") {
        merged["description"] = get(base, "description")
      }
      spec = Json::object(merged)
    }
  }
  report_queue_run(
    a,
    spec,
    question~,
    template_id=templateId,
    template_version=if template == @json.null { 0 } else { n(template, "version") },
    template_name=if template == @json.null { "" } else { s(template, "name") },
    report_id=reportId,
    trigger="PREVIEW",
  )
}

///|
fn report_create_run(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, [
    "templateId", "reportId", "spec", "question", "filters", "metrics",
    "dimensions", "visualizations", "dataScope", "name",
  ])
  let templateId = report_request_text(b, "templateId", "REPORT_SPEC_INVALID")
  let reportId = report_request_text(b, "reportId", "REPORT_SPEC_INVALID")
  let question = report_request_text(b, "question", "REPORT_SPEC_INVALID")
  let mut template : Json = @json.null
  if !templateId.is_empty() {
    template = report_template_view_row(templateId)
    report_template_require_usable(template, a)
  }
  let mut spec = report_request_object(b, "spec", @json.null, "REPORT_SPEC_INVALID")
  report_request_object_or_null(b, "filters", "REPORT_SPEC_INVALID")
  report_request_object_or_null(b, "dataScope", "REPORT_SPEC_INVALID")
  report_request_array_or_null(b, "metrics", "REPORT_SPEC_INVALID")
  report_request_array_or_null(b, "dimensions", "REPORT_SPEC_INVALID")
  report_request_array_or_null(b, "visualizations", "REPORT_SPEC_INVALID")
  ignore(report_request_text(b, "name", "REPORT_SPEC_INVALID"))
  let savedReport = if !reportId.is_empty() {
    report_saved_report_row(a, reportId)
  } else {
    @json.null
  }
  if !(spec is Object(_)) {
    if savedReport != @json.null {
      spec = get(savedReport, "spec")
    } else if template != @json.null {
      spec = get(template, "spec")
    } else {
      raise Reject(422, "REPORT_SPEC_INVALID")
    }
  }
  let result = report_queue_run(
    a,
    spec,
    question~,
    template_id=templateId,
    template_version=if template == @json.null { 0 } else { n(template, "version") },
    template_name=if template == @json.null { "" } else { s(template, "name") },
    report_id=reportId,
    trigger="USER",
  )
  if !reportId.is_empty() {
    report_saved_last_run_link(reportId, a, s(result, "runId"))
  }
  result
}

///|
fn report_run_view(a : Json, id : String) -> Json raise {
  report_run_view_memo(a, id, Map([]))
}

///|
/// Memo-aware run detail view used by the report center draft list: reuses
/// prefetched run rows/jobs/dataset preview pages and a request-scoped resolver
/// memo instead of querying per row. Visibility, owner-only sync, expiry, access
/// checks and the response shape are unchanged.
fn report_run_view_memo(
  a : Json,
  id : String,
  memo : Map[String, Json],
) -> Json raise {
  console_only(a)
  let original = report_run_view_row_memo(id, memo)
  if !report_run_visible(a, original) {
    raise Reject(403, "REPORT_RUN_FORBIDDEN")
  }
  // Sync after visibility so a non-owner read cannot mutate another user's
  // run, and only when the caller owns the run: an auditor reading someone
  // else's detail sees the persisted row without triggering a cross-owner
  // write. The helper reloads the row after any terminal job-state sync so
  // summary and evidence never expose the pre-sync QUEUED/RUNNING snapshot.
  let run_ = if report_run_owner_matches(a, original) {
    report_run_sync_job_state_memo(id, original, memo)
  } else {
    report_run_projected_job_view_memo(original, memo)
  }
  let mut state = s(run_, "state")
  let owner = report_run_owner_matches(a, run_)
  // The detail response includes only a bounded preview. Reuse the SQL page
  // query so polling a completed run never ships the full dataset to the API.
  let dataset = report_dataset_page_row_memo(
    id,
    1,
    REPORT_PREVIEW_ROW_LIMIT,
    memo,
  )
  // Effective state mirrors the list view and maintenance sweep: only a
  // COMPLETED/PARTIAL run whose latest dataset expired becomes EXPIRED, and a
  // persisted EXPIRED run stays expired even after its dataset is purged.
  let datasetExpired = dataset != @json.null && flag(dataset, "expired")
  let effectiveState = report_run_effective_state(state, datasetExpired)
  let expired = effectiveState == "EXPIRED"
  let mut accessDenied = false
  let mut dataRestricted = false
  let mut context : Json = @json.null
  if dataset != @json.null {
    if effectiveState == "EXPIRED" {
      if state != "EXPIRED" {
        // Persist the expiry transition only for the run owner: an auditor
        // reading another user's run gets the computed EXPIRED view without
        // triggering a cross-owner write (maintenance settles expired rows).
        if owner {
          ignore(db(report_run_expire_sql(), args={ "id": id }))
        }
        state = "EXPIRED"
      }
    } else if ["COMPLETED", "PARTIAL"].contains(state) {
      if owner {
        context = try {
          report_check_run_access_memo(a, run_, memo)
        } catch {
          Reject(_, _) => {
            accessDenied = true
            @json.null
          }
          _ => {
            accessDenied = true
            @json.null
          }
        }
      } else {
        dataRestricted = true
      }
    }
  }
  if owner && !expired && !accessDenied &&
    !["NEEDS_INPUT", "PERMISSION_DENIED", "FAILED", "CANCELLED", "EXPIRED", "QUEUED", "RUNNING"].contains(state) &&
    context == @json.null && get(run_, "resolved_spec") is Object(_) &&
    !obj(get(run_, "resolved_spec")).is_empty() {
    context = report_check_run_access_memo(a, run_, memo) catch {
      _ => {
        accessDenied = true
        @json.null
      }
    }
  }
  let stateView = if accessDenied { "PERMISSION_DENIED" } else { state }
  let mut datasetView : Json = @json.null
  let mut resultView : Json = @json.null
  if dataset != @json.null && !expired && !accessDenied && !dataRestricted && owner {
    let preview = report_dataset_rows_visible(arr(get(dataset, "rows")), context)
    let unitMetaBase = report_dataset_visible_unit_metadata(get(dataset, "unit_metadata"), context)
    let unitMeta = join(unitMetaBase, {
      "detailDatasets": report_detail_datasets_visible(get(unitMetaBase, "detailDatasets"), context),
    })
    let visibleSchema = report_dataset_schema_visible(get(dataset, "schema"), context)
    datasetView = {
      "id": s(dataset, "id"),
      "datasetId": s(dataset, "id"),
      "runId": id,
      "schema": visibleSchema,
      "columns": visibleSchema,
      "rows": Json::array(preview),
      "rowCount": n(dataset, "total_rows"),
      "totalRows": n(dataset, "total_rows"),
      "previewLimit": 100,
      "unitMetadata": unitMeta,
      "sourceExecutions": get(dataset, "source_executions"),
      "detailDatasets": get(unitMeta, "detailDatasets"),
      "dataAsOf": s(dataset, "data_as_of"),
      "sensitivity": s(dataset, "sensitivity"),
      "expiresAt": s(dataset, "expires_at"),
      "createdAt": s(dataset, "created_at"),
    }
    resultView = {
      "kpi": get(unitMeta, "kpi"),
      "kpiList": get(unitMeta, "kpiList"),
      "aggregatedRows": get(unitMeta, "aggregatedRows"),
      "comparisons": get(unitMeta, "comparisons"),
      "dimensions": get(unitMeta, "dimensions"),
      "metrics": get(unitMeta, "metrics"),
      "filters": get(unitMeta, "filters"),
      "dataScope": get(unitMeta, "dataScope"),
      "partialErrors": get(unitMeta, "partialErrors"),
      "failedMetricCodes": get(unitMeta, "failedMetricCodes"),
      "empty": get(unitMeta, "empty"),
      "truncated": get(unitMeta, "truncated"),
      "completeness": get(unitMeta, "completeness"),
      "dataAsOf": s(dataset, "data_as_of"),
      "generatedAt": s(run_, "completed_at"),
      "spec": get(run_, "resolved_spec"),
      "visualizations": get(unitMeta, "visualizations"),
      "detailDatasets": get(unitMeta, "detailDatasets"),
    }
  } else if dataset != @json.null && dataRestricted {
    datasetView = {
      "id": s(dataset, "id"),
      "datasetId": s(dataset, "id"),
      "runId": id,
      // Restricted viewers get only run metadata and evidence; historical
      // schema keys are withheld because their current field permissions are
      // not established for these runs.
      "schema": Json::array([]),
      "rowCount": n(dataset, "total_rows"),
      "totalRows": n(dataset, "total_rows"),
      "dataAsOf": s(dataset, "data_as_of"),
      "expiresAt": s(dataset, "expires_at"),
      "restricted": true,
    }
  }
  let evidence : Json = {
    "runId": id,
    "templateId": s(run_, "template_id"),
    "templateVersion": n(run_, "template_version"),
    "templateName": s(run_, "template_name"),
    "agentExecutionIds": get(run_, "agent_execution_ids"),
    "policySnapshot": get(run_, "policy_snapshot"),
    "dataScopeSnapshot": get(run_, "data_scope_snapshot"),
    "sourceExecutions": if datasetView == @json.null { [] } else { get(datasetView, "sourceExecutions") },
    "generatedAt": s(run_, "completed_at"),
    "dataAsOf": if datasetView == @json.null { "" } else { s(datasetView, "dataAsOf") },
    "cacheKey": s(run_, "cache_key"),
    "completeness": if resultView == @json.null { "" } else { s(resultView, "completeness") },
    "message": s(run_, "message"),
    "errorCode": s(run_, "error_code"),
    "errorMessage": s(run_, "error_message"),
  }
  let specView = report_run_detail_spec_view(
    get(run_, "resolved_spec"),
    owner,
    accessDenied,
  )
  let base = report_run_summary(run_)
  join(base, {
    "state": stateView,
    "status": stateView,
    "originalState": state,
    "spec": specView,
    "resolvedSpec": specView,
    "dataScopeSnapshot": get(run_, "data_scope_snapshot"),
    "policySnapshot": get(run_, "policy_snapshot"),
    "dataset": datasetView,
    "result": resultView,
    "evidence": evidence,
    "expired": expired,
    "accessRevoked": accessDenied,
    "dataRestricted": dataRestricted,
    "partial": state == "PARTIAL",
    "empty": if resultView == @json.null { false } else { flag(resultView, "empty") },
    "canExport": owner && !expired && !accessDenied &&
      ["COMPLETED", "PARTIAL"].contains(state) && dataset != @json.null &&
      context != @json.null && report_context_export_allowed(context),
    "canDrilldown": owner && !expired && !accessDenied &&
      ["COMPLETED", "PARTIAL"].contains(state) && dataset != @json.null &&
      context != @json.null && report_context_has_drilldown(context),
  })
}

///|
fn report_run_dataset_page(a : Json, id : String, query : String) -> Json raise {
  console_only(a)
  let initial = report_run_view_row(id)
  if !report_run_visible(a, initial) {
    raise Reject(403, "REPORT_RUN_FORBIDDEN")
  }
  check(
    s(initial, "requested_by") == s(a, "subject") &&
    s(initial, "department") == s(a, "department"),
    403,
    "REPORT_RUN_FORBIDDEN",
  )
  let run_ = report_run_sync_job_state(id, initial)
  let params = report_query_checked(query)
  let page = report_query_int(params, "page", 1)
  let requestedSize = report_query_int(params, "pageSize", 100)
  let pageSize = if requestedSize > 100 { 100 } else { requestedSize }
  let state = s(run_, "state")
  check(
    ["COMPLETED", "PARTIAL"].contains(state),
    409,
    report_run_not_ready_code(state),
  )
  let dataset = report_dataset_page_row(id, page, pageSize)
  check(dataset != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  if flag(dataset, "expired") {
    // The owner-only expiry transition is committed before this request
    // transaction by report_run_expire_before_request; raising here rolls the
    // request transaction back, so no UPDATE belongs in this branch.
    raise Reject(409, "REPORT_EXPIRED")
  }
  let context = report_check_run_access(a, run_)
  let total = n(dataset, "totalRows")
  let pageRows = report_dataset_rows_visible(arr(get(dataset, "rows")), context)
  let pageCount = report_page_count(total, pageSize)
  let visibleSchema = report_dataset_schema_visible(get(dataset, "schema"), context)
  {
    "runId": id,
    "datasetId": s(dataset, "id"),
    "page": page,
    "pageSize": pageSize,
    "totalRows": total,
    "totalPages": pageCount,
    "pageCount": pageCount,
    "rows": Json::array(pageRows),
    "schema": visibleSchema,
    "columns": visibleSchema,
    "unitMetadata": report_dataset_visible_unit_metadata(get(dataset, "unit_metadata"), context),
    "sourceExecutions": get(dataset, "source_executions"),
    "dataAsOf": s(dataset, "data_as_of"),
    "expiresAt": s(dataset, "expires_at"),
    "partial": state == "PARTIAL",
    "completeness": if state == "PARTIAL" { "PARTIAL" } else { "COMPLETE" },
  }
}

///|
fn report_run_drilldown(a : Json, id : String, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["dimension", "value", "metric", "page", "pageSize", "filters"])
  let initial = report_run_view_row(id)
  check(
    s(initial, "requested_by") == s(a, "subject") &&
    s(initial, "department") == s(a, "department"),
    403,
    "REPORT_RUN_FORBIDDEN",
  )
  let run_ = report_run_sync_job_state(id, initial)
  let state = s(run_, "state")
  check(
    ["COMPLETED", "PARTIAL"].contains(state),
    409,
    report_run_not_ready_code(state),
  )
  let context = report_check_run_access(a, run_)
  let dataset = report_dataset_row(id)
  check(dataset != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  if flag(dataset, "expired") {
    raise Reject(409, "REPORT_EXPIRED")
  }
  let dimension = report_request_text(b, "dimension", "REPORT_SPEC_INVALID")
  check(!dimension.is_empty(), 422, "REPORT_FIELD_DENIED")
  check(report_safe_id(dimension), 422, "REPORT_SPEC_INVALID")
  let spec = get(run_, "resolved_spec")
  let exists = arr(get(spec, "dimensions")).iter().any(item => str(item) == dimension)
  check(exists, 422, "REPORT_FIELD_DENIED")
  let mut dimensionDef : Json = @json.null
  for item in arr(get(context, "dimensions")) {
    if s(item, "code") == dimension {
      dimensionDef = get(item, "dimension")
    }
  }
  check(dimensionDef != @json.null, 422, "REPORT_FIELD_DENIED")
  check(
    get(dimensionDef, "drilldownAllowed") != Json::boolean(false),
    403,
    "REPORT_DIMENSION_DENIED",
  )
  ignore(report_request_text(b, "metric", "REPORT_SPEC_INVALID"))
  report_request_object_or_null(b, "filters", "REPORT_SPEC_INVALID")
  let value = report_request_text(b, "value", "REPORT_SPEC_INVALID")
  let page = report_request_int(b, "page", 1, "REPORT_SPEC_INVALID")
  let requestedSize = report_request_int(b, "pageSize", 100, "REPORT_SPEC_INVALID")
  let pageSize = if requestedSize < 1 {
    100
  } else if requestedSize > 100 {
    100
  } else {
    requestedSize
  }
  let rows = arr(get(dataset, "rows"))
  let normalizedPage = if page < 1 { 1 } else { page }
  let (total, pageRows) = report_dataset_rows_visible_page(
    rows, context, dimension, value, normalizedPage, pageSize,
  )
  let pageCount = report_page_count(total, pageSize)
  {
    "runId": id,
    "datasetId": s(dataset, "id"),
    "dimension": dimension,
    "value": value,
    "page": normalizedPage,
    "pageSize": pageSize,
    "totalRows": total,
    "totalPages": pageCount,
    "rows": Json::array(pageRows),
    "schema": report_dataset_schema_visible(get(dataset, "schema"), context),
    "dataAsOf": s(dataset, "data_as_of"),
    "partial": state == "PARTIAL",
  }
}

///|
fn report_run_cancel(a : Json, b : Json, routeId~ : String = "") -> Json raise {
  console_only(a)
  exact(b, ["id", "runId"])
  let id = if !routeId.is_empty() {
    routeId
  } else {
    report_request_id(b, "id", "runId", "REPORT_SPEC_INVALID")
  }
  check(valid_uuid(id), 404, "REPORT_RUN_NOT_FOUND")
  let run_ = report_run_row(id)
  check(
    s(run_, "requested_by") == s(a, "subject") &&
    s(run_, "department") == s(a, "department"),
    403,
    "REPORT_RUN_FORBIDDEN",
  )
  check(
    report_run_cancelable_state(s(run_, "state")),
    409,
    "REPORT_RUN_STATE_CONFLICT",
  )
  let cancelled = db(report_run_cancel_sql(), args={ "id": id })
  if cancelled == @json.null {
    raise Reject(409, "REPORT_RUN_STATE_CONFLICT")
  }
  if !s(run_, "job_id").is_empty() {
    ignore(db(
      "update bridge.resources set state='CANCELLED',rev=rev+1,updated=clock_timestamp() where id=($1::jsonb->>'id')::uuid and state in ('QUEUED','RUNNING')",
      args={ "id": s(run_, "job_id") },
    ))
  }
  event(s(a, "subject"), id, "report.run.cancel")
  let fresh = report_run_view_row(id)
  report_run_summary(fresh)
}

///|
/// Single-statement run list query: the `filtered` CTE is evaluated once and
/// shared by the page rows and the total count, instead of issuing a second
/// round trip that repeats the visibility, keyword and effective-state
/// filters. The effective-state projection still runs only for returned page
/// rows (at most 50).
fn report_run_list_sql() -> String {
  "with filtered as (select r.* from bridge.report_runs r where " +
  report_run_list_predicate() +
  "), paged as (select r.* from filtered r order by r.created_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int) select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(r)||jsonb_build_object('__effective_state'," +
  report_run_effective_state_sql() +
  ") order by r.created_at desc) from paged r),'[]'::jsonb),'total',(select count(*) from filtered))"
}

///|
/// Maps the combined run list result to the existing response envelope.
fn report_run_list_payload(
  result : Json,
  page : Int32,
  pageSize : Int32,
) -> Json {
  let rows = arr(get(result, "rows"))
  let total = n(result, "total")
  let items = rows.map(report_run_summary)
  report_page_envelope(items, total, page, pageSize, "runs")
}

///|
fn report_run_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_checked(query)
  let page = report_query_int(params, "page", 1)
  let requestedSize = report_query_int(params, "pageSize", 20)
  let pageSize = if requestedSize > 50 { 50 } else { requestedSize }
  let stateFilter = params.get("state").unwrap_or("")
  let keyword = report_keyword_pattern(params.get("q").unwrap_or(""))
  let args : Json = {
    "department": s(a, "department"), "subject": s(a, "subject"),
    "auditor": report_auditor(a), "state": stateFilter, "keyword": keyword,
    "pageSize": pageSize, "offset": report_page_offset(page, pageSize),
  }
  ignore(db(
    report_run_batch_sync_sql() +
    " and r.requested_by=$1::jsonb->>'subject' and r.department=$1::jsonb->>'department'",
    args=join(args, report_run_batch_sync_messages()),
  ))
  let result = db(report_run_list_sql(), args=args)
  report_run_list_payload(result, page, pageSize)
}

///|
fn report_my_report_row(id : String) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_NOT_FOUND")
  let row_ = db(
    "select to_jsonb(r) from bridge.reports r where r.id=($1::jsonb->>'id')::uuid for update",
    args={ "id": id },
  )
  check(row_ != @json.null, 404, "REPORT_NOT_FOUND")
  row_
}

///|
/// A saved report freezes the template version/name it was saved against
/// together with its own spec snapshot. Refreshes keep that stored metadata so
/// a historical spec is never paired with a newer template name; rows saved
/// before the name snapshot (empty name or version 0) fall back to the current
/// active template metadata. A report without a template binding has no
/// template metadata: legacy stale columns are normalized to 0 / empty instead
/// of leaking into new runs.
fn report_saved_report_template_meta(
  storedVersion : Int32,
  storedName : String,
  template : Json,
) -> (Int32, String) {
  if template == @json.null {
    (0, "")
  } else {
    let version = if storedVersion > 0 { storedVersion } else { n(template, "version") }
    let name = if storedName.is_empty() { s(template, "name") } else { storedName }
    (version, name)
  }
}

///|
/// Template metadata on a run must be empty when there is no template binding;
/// normalizes stale legacy values carried by saved reports or schedules.
fn report_template_meta_for_binding(
  templateId : String,
  version : Int32,
  name : String,
) -> (Int32, String) {
  if templateId.is_empty() {
    (0, "")
  } else {
    (version, name)
  }
}

///|
/// Resolves the template a run, schedule or saved-report write actually binds
/// to when a saved report is referenced: an explicit template id must match
/// the saved report's frozen binding, while an omitted id inherits it so a
/// template-bound saved report can never skip its template gate.
fn report_saved_template_binding(
  explicitTemplateId : String,
  savedTemplateId : String,
) -> String raise {
  if savedTemplateId.is_empty() {
    return explicitTemplateId
  }
  if !explicitTemplateId.is_empty() && explicitTemplateId != savedTemplateId {
    raise Reject(422, "REPORT_TEMPLATE_MISMATCH")
  }
  savedTemplateId
}

///|
/// A saved report snapshots the template version and name it is saved against.
/// The snapshot is always derived from the bound template row; client supplied
/// template metadata is ignored so an unbound report never carries a template
/// version or name.
fn report_saved_save_template_meta(template : Json) -> (Int32, String) {
  if template == @json.null {
    (0, "")
  } else {
    (n(template, "version"), s(template, "name"))
  }
}

///|
fn report_my_report_public(row_ : Json) -> Json {
  join(
    select_fields(row_, [
      "id", "name", "description", "business_type", "owner", "department",
      "template_id", "template_version", "template_name", "spec", "filters",
      "status", "rev", "last_run_id", "created_at", "updated_at",
    ]),
    {
      "reportId": s(row_, "id"),
      "businessType": s(row_, "business_type"),
      "templateId": s(row_, "template_id"),
      "templateVersion": n(row_, "template_version"),
      "templateName": s(row_, "template_name"),
      "lastRunId": s(row_, "last_run_id"),
      "createdAt": s(row_, "created_at"),
      "updatedAt": s(row_, "updated_at"),
    },
  )
}

///|
/// A saved report's last-run summary is only visible to the same identity that
/// owns the saved report row. The ownership predicate is re-checked in SQL so a
/// stale or tampered `last_run_id` cannot surface another user's run summary.
fn report_my_last_run_predicate() -> String {
  "r.id=p.last_run_id and r.requested_by=p.owner and r.department=p.department"
}

///|
/// A saved report's `last_run_id` pointer is written only for a run requested
/// by the report owner in the same department. Schedule recipients other than
/// the owner may keep the saved-report link as run provenance, but must never
/// replace the owner's `lastRun` pointer with their own run, and malformed
/// legacy links stay a no-op instead of corrupting the UUID column.
fn report_saved_last_run_update_sql() -> String {
  "update bridge.reports set last_run_id=($1::jsonb->>'run')::uuid,updated_at=now() where id=($1::jsonb->>'id')::uuid and owner=$1::jsonb->>'owner' and department=$1::jsonb->>'department'"
}

///|
/// Record a run as the saved report's latest run only when the caller is the
/// saved report owner in the same department. Invalid or missing ids are a
/// no-op; a non-owner schedule recipient updates zero rows by design.
fn report_saved_last_run_link(
  reportId : String,
  actor : Json,
  runId : String,
) -> Unit raise {
  if reportId.is_empty() || !valid_uuid(reportId) || !valid_uuid(runId) {
    return
  }
  ignore(db(report_saved_last_run_update_sql(), args={
    "id": reportId,
    "owner": s(actor, "subject"),
    "department": s(actor, "department"),
    "run": runId,
  }))
}

///|
/// Keep saved-report list reads bounded to the summary contract. In particular,
/// resolved specs, policy snapshots and execution payloads can be large and are
/// not needed by `report_run_summary`. The caller's own active runs are batch
/// synced to terminal job states before this query, so the projection only
/// needs the expiry expression and never references the non-projected job id.
fn report_my_last_run_projection() -> String {
  "jsonb_build_object(" +
  "'id',r.id,'template_id',r.template_id,'template_version',r.template_version," +
  "'template_name',r.template_name,'report_id',r.report_id,'schedule_id',r.schedule_id," +
  "'trigger',r.trigger,'requested_by',r.requested_by,'department',r.department," +
  "'question',r.question,'state',r.state,'error_code',r.error_code," +
  "'error_message',r.error_message,'message',r.message,'created_at',r.created_at," +
  "'completed_at',r.completed_at,'updated_at',r.updated_at,'expires_at',r.expires_at," +
  "'agent_execution_ids',r.agent_execution_ids,'dataset_id',r.dataset_id," +
  "'__effective_state'," + report_run_expiry_state_sql() + ")"
}

///|
/// Single-statement saved-report list query: the `filtered` CTE is evaluated
/// once and shared by the page rows (joined to each owner's latest run) and the
/// total count, instead of issuing a second round trip that repeats the
/// owner/department/businessType/status/keyword predicate.
fn report_my_list_sql(predicate : String) -> String {
  "with filtered as (select * from bridge.reports where " +
  predicate +
  "), paged as (select * from filtered order by updated_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int) select jsonb_build_object('rows',coalesce((select jsonb_agg(jsonb_build_object('report',to_jsonb(p),'lastRun',case when r.id is null then null else " +
  report_my_last_run_projection() +
  " end) order by p.updated_at desc) from paged p left join bridge.report_runs r on " +
  report_my_last_run_predicate() +
  "),'[]'::jsonb),'total',(select count(*) from filtered))"
}

///|
/// Maps the combined saved-report list result to the existing page envelope.
fn report_my_list_payload(
  result : Json,
  page : Int32,
  pageSize : Int32,
) -> Json {
  let rows = arr(get(result, "rows"))
  let total = n(result, "total")
  let items : Array[Json] = []
  for row_ in rows {
    let item = report_my_report_public(get(row_, "report"))
    let lastRun = get(row_, "lastRun")
    let lastSummary = if lastRun == @json.null {
      @json.null
    } else {
      report_run_summary(lastRun)
    }
    items.push(join(item, { "lastRun": lastSummary }))
  }
  report_page_envelope(items, total, page, pageSize, "reports")
}

///|
fn report_my_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_checked(query)
  let page = report_query_int(params, "page", 1)
  let requestedSize = report_query_int(params, "pageSize", 12)
  let pageSize = if requestedSize > 100 { 100 } else { requestedSize }
  let keyword = report_keyword_pattern(params.get("q").unwrap_or(""))
  let businessType = params.get("businessType").unwrap_or("")
  let status = params.get("status").unwrap_or("")
  let args : Json = {
    "owner": s(a, "subject"), "department": s(a, "department"),
    "businessType": businessType, "status": status, "keyword": keyword,
    "pageSize": pageSize, "offset": report_page_offset(page, pageSize),
  }
  let predicate = "owner=$1::jsonb->>'owner' and department=$1::jsonb->>'department' and ($1::jsonb->>'businessType'='' or business_type=$1::jsonb->>'businessType') and ($1::jsonb->>'status'='' or status=$1::jsonb->>'status') and ($1::jsonb->>'keyword'='%%' or lower(name) like $1::jsonb->>'keyword' or lower(description) like $1::jsonb->>'keyword')"
  ignore(db(
    report_run_batch_sync_sql() +
    " and r.requested_by=$1::jsonb->>'owner' and r.department=$1::jsonb->>'department'",
    args=join(args, report_run_batch_sync_messages()),
  ))
  let result = db(report_my_list_sql(predicate), args=args)
  report_my_list_payload(result, page, pageSize)
}

///|
fn report_my_save(a : Json, b : Json, etag : String) -> Json raise {
  console_only(a)
  exact(b, [
    "id", "reportId", "name", "description", "businessType", "templateId",
    "templateVersion", "spec", "filters",
  ])
  let rawId = report_request_id(b, "id", "reportId", "REPORT_SPEC_INVALID")
  let name = report_request_required_text(
    b,
    "name",
    120,
    "REPORT_SPEC_INVALID",
  )
  report_validate_text(name, 120)
  let description = report_request_text(b, "description", "REPORT_SPEC_INVALID")
  report_validate_text(description, 1000)
  let businessType = report_request_text(b, "businessType", "REPORT_SPEC_INVALID")
  if !businessType.is_empty() {
    report_validate_text(businessType, 60)
  }
  ignore(report_request_int(b, "templateVersion", 0, "REPORT_SPEC_INVALID"))
  let mut existing : Json = @json.null
  let mut expectedRev = 0
  if !rawId.is_empty() {
    check(valid_uuid(rawId), 404, "REPORT_NOT_FOUND")
    existing = report_my_report_row(rawId)
    check(
      s(existing, "owner") == s(a, "subject") &&
      s(existing, "department") == s(a, "department"),
      403,
      "REPORT_RUN_FORBIDDEN",
    )
    expectedRev = report_my_save_expected_rev(etag, n(existing, "rev"))
  }
  let savedTemplateId = if existing == @json.null {
    ""
  } else {
    s(existing, "template_id")
  }
  // Editing a saved report keeps its template binding unless another template
  // is chosen. The binding is re-checked and re-frozen on every save so an
  // archived, revoked or renamed template can never pair a new spec with stale
  // template metadata, and client supplied metadata is never trusted.
  let templateId = report_saved_template_binding(
    report_request_text(b, "templateId", "REPORT_SPEC_INVALID"),
    savedTemplateId,
  )
  let mut template : Json = @json.null
  if !templateId.is_empty() {
    template = report_template_view_row(templateId)
    report_template_require_usable(template, a)
  }
  let mut spec = report_request_object(b, "spec", @json.null, "REPORT_SPEC_INVALID")
  if !(spec is Object(_)) {
    if template != @json.null {
      spec = get(template, "spec")
    } else {
      raise Reject(422, "REPORT_SPEC_INVALID")
    }
  }
  report_validate_spec_shape(spec)
  ignore(report_resolve_spec(a, spec))
  let (templateVersion, templateName) = report_saved_save_template_meta(template)
  let filters = report_request_object(
    b,
    "filters",
    Json::empty_object(),
    "REPORT_SPEC_INVALID",
  )
  if rawId.is_empty() {
    let created = db(
      "insert into bridge.reports(name,description,business_type,owner,binding,department,template_id,template_version,template_name,spec,filters,status,rev) values($1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->>'businessType',$1::jsonb->>'owner',($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',nullif($1::jsonb->>'templateId','')::uuid,($1::jsonb->>'templateVersion')::int,$1::jsonb->>'templateName',$1::jsonb->'spec',$1::jsonb->'filters','ACTIVE',1) returning to_jsonb(reports)",
      args={
        "name": name,
        "description": description,
        "businessType": businessType,
        "owner": s(a, "subject"),
        "binding": s(a, "id"),
        "department": s(a, "department"),
        "templateId": templateId,
        "templateVersion": templateVersion,
        "templateName": templateName,
        "spec": spec,
        "filters": filters,
      },
    )
    event(s(a, "subject"), s(created, "id"), "report.save", details={ "name": name })
    return report_my_report_public(created)
  }
  let updated = db(
    "update bridge.reports set name=$1::jsonb->>'name',description=$1::jsonb->>'description',business_type=$1::jsonb->>'businessType',template_id=nullif($1::jsonb->>'templateId','')::uuid,template_version=($1::jsonb->>'templateVersion')::int,template_name=$1::jsonb->>'templateName',spec=$1::jsonb->'spec',filters=$1::jsonb->'filters',rev=rev+1,updated_at=now() where id=($1::jsonb->>'id')::uuid and rev=($1::jsonb->>'expectedRev')::int returning to_jsonb(reports)",
    args={
      "id": rawId,
      "expectedRev": expectedRev,
      "name": name,
      "description": description,
      "businessType": businessType,
      "templateId": templateId,
      "templateVersion": templateVersion,
      "templateName": templateName,
      "spec": spec,
      "filters": filters,
    },
  )
  check(updated != @json.null, 412, "REVISION_CHANGED")
  event(s(a, "subject"), rawId, "report.save.update", details={
    "name": name,
    "templateId": templateId,
    "templateVersion": templateVersion,
  })
  report_my_report_public(updated)
}

///|
/// Saved-report deletion uses the same `If-Match` revision guard as updates so
/// a stale editor cannot delete a report that was concurrently renamed or
/// rebound to a new template snapshot.
fn report_my_delete(a : Json, b : Json, etag : String) -> Json raise {
  console_only(a)
  exact(b, ["id", "reportId"])
  let id = report_request_id(b, "id", "reportId", "REPORT_SPEC_INVALID")
  check(valid_uuid(id), 404, "REPORT_NOT_FOUND")
  let existing = report_my_report_row(id)
  check(
    s(existing, "owner") == s(a, "subject") &&
    s(existing, "department") == s(a, "department"),
    403,
    "REPORT_NOT_FOUND",
  )
  let expectedRev = report_write_expected_rev(etag, n(existing, "rev"))
  let refs = db(
    "select jsonb_build_object('schedules',(select count(*) from bridge.report_schedules where report_id=($1::jsonb->>'id')::uuid))",
    args={ "id": id },
  )
  report_saved_report_delete_guard(n(refs, "schedules"))
  let deleted = db(
    "delete from bridge.reports where id=($1::jsonb->>'id')::uuid and " +
    report_revision_guard_predicate() +
    " returning to_jsonb(id)",
    args={ "id": id, "expectedRev": expectedRev },
  )
  if deleted == @json.null {
    raise Reject(412, "REVISION_CHANGED")
  }
  event(s(a, "subject"), id, "report.delete", details={ "name": s(existing, "name") })
  { "deleted": true, "id": id, "reportId": id }
}

///|
/// Deleting a saved report referenced by a schedule would silently clear the
/// schedule's frozen provenance via the old ON DELETE SET NULL foreign key, so
/// deletion fails closed with a conflict instead.
fn report_saved_report_delete_guard(scheduleRefs : Int32) -> Unit raise {
  check(scheduleRefs == 0, 409, "REPORT_IN_USE")
}

///|
fn report_my_refresh(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["id", "reportId", "filters"])
  ignore(
    report_request_object(
      b,
      "filters",
      Json::empty_object(),
      "REPORT_SPEC_INVALID",
    ),
  )
  let id = report_request_id(b, "id", "reportId", "REPORT_SPEC_INVALID")
  check(valid_uuid(id), 404, "REPORT_NOT_FOUND")
  let existing = report_my_report_row(id)
  check(
    s(existing, "owner") == s(a, "subject") &&
    s(existing, "department") == s(a, "department"),
    403,
    "REPORT_NOT_FOUND",
  )
  check(s(existing, "status") == "ACTIVE", 409, "REPORT_RUN_STATE_CONFLICT")
  let templateId = s(existing, "template_id")
  let template = if templateId.is_empty() {
    @json.null
  } else {
    report_template_view_row(templateId)
  }
  if template != @json.null {
    report_template_require_usable(template, a)
  }
  let (runTemplateVersion, runTemplateName) = report_saved_report_template_meta(
    n(existing, "template_version"),
    s(existing, "template_name"),
    template,
  )
  let result = report_queue_run(
    a,
    get(existing, "spec"),
    template_id=templateId,
    template_version=runTemplateVersion,
    template_name=runTemplateName,
    report_id=id,
    trigger="REFRESH",
  )
  report_saved_last_run_link(id, a, s(result, "runId"))
  result
}

///|
/// Extracts a numeric KPI value from a metric entry. Missing entries, null
/// values and non-numeric values return None so a comparison never treats a
/// failed or absent metric as a real zero.
fn report_compare_metric_value(item : Json) -> Double? {
  if item is Object(_) {
    match get(item, "value") {
      Number(x, ..) => Some(x)
      _ => None
    }
  } else {
    None
  }
}

///|
/// Builds the metric comparison table from the current and base KPI maps.
/// Metrics present in only one run, or whose value is not numeric, are marked
/// unavailable with a stable reason instead of silently defaulting to zero.
fn report_compare_metrics(currentKpi : Json, baseKpi : Json) -> Array[Json] {
  let metrics : Array[Json] = []
  let currentMap : Map[String, Json] = if currentKpi is Object(_) {
    obj(currentKpi)
  } else {
    Map([])
  }
  let baseMap : Map[String, Json] = if baseKpi is Object(_) {
    obj(baseKpi)
  } else {
    Map([])
  }
  let seen : Map[String, Bool] = Map([])
  for code, currentItem in currentMap {
    seen[code] = true
    let baseItem = match baseMap.get(code) {
      Some(item) => item
      None => @json.null
    }
    let cvOpt = report_compare_metric_value(currentItem)
    let bvOpt = report_compare_metric_value(baseItem)
    let available = match (cvOpt, bvOpt) {
      (Some(_), Some(_)) => true
      _ => false
    }
    let reason = if available {
      ""
    } else {
      match cvOpt {
        None => "CURRENT_METRIC_MISSING"
        Some(_) =>
          if baseItem is Object(_) {
            "BASE_METRIC_INVALID"
          } else {
            "BASE_METRIC_MISSING"
          }
      }
    }
    let baseJson = match bvOpt {
      Some(value) => @json.to_json(value)
      None => @json.null
    }
    let currentJson = match cvOpt {
      Some(value) => @json.to_json(value)
      None => @json.null
    }
    let deltaJson : Json = match (cvOpt, bvOpt) {
      (Some(cv), Some(bv)) => @json.to_json(cv - bv)
      _ => @json.null
    }
    let pct = match (cvOpt, bvOpt) {
      (Some(cv), Some(bv)) =>
        if bv == 0.0 {
          ""
        } else {
          report_format_number((cv - bv) / bv * 100.0, 2) + "%"
        }
      _ => ""
    }
    metrics.push({
      "code": code,
      "label": s(currentItem, "label"),
      "unit": s(currentItem, "unit"),
      "currency": s(currentItem, "currency"),
      "available": Json::boolean(available),
      "reason": reason,
      "base": baseJson,
      "current": currentJson,
      "delta": deltaJson,
      "deltaPercent": pct,
    })
  }
  for code, baseItem in baseMap {
    if !seen.contains(code) {
      let bvOpt = report_compare_metric_value(baseItem)
      let baseJson = match bvOpt {
        Some(value) => @json.to_json(value)
        None => @json.null
      }
      metrics.push({
        "code": code,
        "label": s(baseItem, "label"),
        "unit": s(baseItem, "unit"),
        "currency": s(baseItem, "currency"),
        "available": Json::boolean(false),
        "reason": "CURRENT_METRIC_MISSING",
        "base": baseJson,
        "current": @json.null,
        "delta": @json.null,
        "deltaPercent": "",
      })
    }
  }
  metrics
}

///|
fn report_run_compare(a : Json, id : String, query : String) -> Json raise {
  console_only(a)
  let current = report_run_view_row(id)
  if !report_run_visible(a, current) {
    raise Reject(403, "REPORT_RUN_FORBIDDEN")
  }
  let params = report_query_checked(query)
  let baseId = params.get("baseRunId").unwrap_or("")
  check(valid_uuid(baseId), 422, "REPORT_SPEC_INVALID")
  let base = report_run_view_row(baseId)
  if !report_run_visible(a, base) {
    raise Reject(403, "REPORT_RUN_FORBIDDEN")
  }
  // Comparison requires ownership of both runs; verify before syncing so a
  // non-owner cannot mutate job states through compare.
  check(
    s(current, "requested_by") == s(a, "subject") &&
    s(current, "department") == s(a, "department"),
    403,
    "REPORT_RUN_FORBIDDEN",
  )
  check(
    s(base, "requested_by") == s(a, "subject") &&
    s(base, "department") == s(a, "department"),
    403,
    "REPORT_RUN_FORBIDDEN",
  )
  let currentRun = report_run_sync_job_state(id, current)
  let baseRun = report_run_sync_job_state(baseId, base)
  let currentState = s(currentRun, "state")
  let baseState = s(baseRun, "state")
  check(
    ["COMPLETED", "PARTIAL"].contains(currentState),
    409,
    report_run_not_ready_code(currentState),
  )
  check(
    ["COMPLETED", "PARTIAL"].contains(baseState),
    409,
    report_run_not_ready_code(baseState),
  )
  ignore(report_check_run_access(a, currentRun))
  ignore(report_check_run_access(a, baseRun))
  let currentDataset = report_dataset_metadata_row(id)
  let baseDataset = report_dataset_metadata_row(baseId)
  check(currentDataset != @json.null && baseDataset != @json.null, 409, "REPORT_RUN_NOT_READY")
  if flag(currentDataset, "expired") || flag(baseDataset, "expired") {
    raise Reject(409, "REPORT_EXPIRED")
  }
  let currentKpi = get(get(currentDataset, "unit_metadata"), "kpi")
  let baseKpi = get(get(baseDataset, "unit_metadata"), "kpi")
  let metrics = report_compare_metrics(currentKpi, baseKpi)
  {
    "baseRunId": baseId,
    "currentRunId": id,
    "specChanged": get(currentRun, "resolved_spec") != get(baseRun, "resolved_spec"),
    "metrics": Json::array(metrics),
  }
}

///|
/// Terminal failure update SQL for a Worker-executed report run. Every
/// transition stays guarded by the active-state predicate so a stale Worker
/// can never overwrite a cancelled or already-terminal run. The optional
/// execution-id projection is only included by the final-result failure path.
fn report_run_failure_update_sql(includeExecutionIds : Bool) -> String {
  "update bridge.report_runs set state=$1::jsonb->>'state',error_code=$1::jsonb->>'code',error_message=$1::jsonb->>'message',failure_details=$1::jsonb->'failureDetails',completed_at=now(),updated_at=now()" +
  (if includeExecutionIds {
    ",agent_execution_ids=$1::jsonb->'executionIds'"
  } else {
    ""
  }) +
  " where id=($1::jsonb->>'id')::uuid and " +
  report_run_active_sql_predicate() +
  " returning to_jsonb(id)"
}

///|
/// Record a terminal failure for a Worker-executed run atomically with its
/// audit event. A mid-write event failure rolls the state update back instead
/// of leaving a failed run without `report.run.failed`/`permission_denied`
/// evidence, and a lost race (run already terminal) returns false without
/// emitting an event.
fn report_run_record_failure(
  runId : String,
  state : String,
  code : String,
  message : String,
  eventAction : String,
  includeExecutionIds~ : Bool = false,
  executionIds~ : Json = @json.null,
  failureDetails~ : Json = Json::array([]),
) -> Bool raise {
  transaction(() => {
    let updated = db(report_run_failure_update_sql(includeExecutionIds), args={
      "id": runId,
      "state": state,
      "code": code,
      "message": message,
      "executionIds": executionIds,
      "failureDetails": failureDetails,
    })
    if updated == @json.null {
      return Json::boolean(false)
    }
    event("worker", runId, eventAction, details={ "error": code })
    Json::boolean(true)
  }) == Json::boolean(true)
}

///|
async fn execute_report_run_job(r : Json) -> Json {
  let input = get(get(r, "data"), "input")
  if !s(input, "templateDraftId").is_empty() {
    return execute_template_draft_job(r)
  }
  let runId = if !s(input, "reportRunId").is_empty() {
    s(input, "reportRunId")
  } else {
    s(r, "target")
  }
  let a = authorized(r)
  let run_ = db(
    "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid",
    args={ "id": runId },
  )
  if run_ == @json.null || s(run_, "binding") != s(r, "binding") {
    return { "status": "FAILED", "errorCode": "REPORT_RUN_NOT_FOUND", "reportRunId": runId }
  }
  if ["CANCELLED", "COMPLETED", "PARTIAL", "FAILED", "PERMISSION_DENIED", "EXPIRED"].contains(s(run_, "state")) {
    return { "status": s(run_, "state"), "reportRunId": runId }
  }
  let started = db(
    "update bridge.report_runs set state='RUNNING',updated_at=now() where id=($1::jsonb->>'id')::uuid and " +
    report_run_active_sql_predicate() + " returning to_jsonb(id)",
    args={ "id": runId },
  )
  if started == @json.null {
    return {
      "status": report_run_current_state(runId) catch { _ => "FAILED" },
      "reportRunId": runId,
    }
  }
  let context = try {
    report_run_template_usable(a, run_)
    report_check_run_access(a, run_)
  } catch {
    Reject(_, code) => {
      let updated = report_run_record_failure(
        runId,
        "PERMISSION_DENIED",
        code,
        report_error_message_for(code),
        "report.run.permission_denied",
      )
      if updated {
        report_schedule_notify_failure(runId, s(run_, "schedule_id"), code)
      }
      return { "status": "FAILED", "errorCode": code, "reportRunId": runId }
    }
    _ => {
      let updated = report_run_record_failure(
        runId,
        "PERMISSION_DENIED",
        "REPORT_PERMISSION_DENIED",
        report_error_message_for("REPORT_PERMISSION_DENIED"),
        "report.run.permission_denied",
      )
      if updated {
        report_schedule_notify_failure(runId, s(run_, "schedule_id"), "REPORT_PERMISSION_DENIED")
      }
      return { "status": "FAILED", "errorCode": "REPORT_PERMISSION_DENIED", "reportRunId": runId }
    }
  }
  let spec = get(context, "spec")
  let result : Json = try {
    report_execute_context(a, context, spec)
  } catch {
    Reject(_, code) => {
      let updated = report_run_record_failure(
        runId,
        "FAILED",
        code,
        report_error_message_for(code),
        "report.run.failed",
      )
      if !updated {
        return {
          "status": report_run_current_state(runId) catch { _ => "CANCELLED" },
          "errorCode": code,
          "reportRunId": runId,
        }
      }
      report_schedule_notify_failure(runId, s(run_, "schedule_id"), code)
      return { "status": "FAILED", "errorCode": code, "reportRunId": runId }
    }
    _ => {
      let updated = report_run_record_failure(
        runId,
        "FAILED",
        "REPORT_EXECUTION_FAILED",
        report_error_message_for("REPORT_EXECUTION_FAILED"),
        "report.run.failed",
      )
      if !updated {
        return {
          "status": report_run_current_state(runId) catch { _ => "CANCELLED" },
          "errorCode": "REPORT_EXECUTION_FAILED",
          "reportRunId": runId,
        }
      }
      report_schedule_notify_failure(runId, s(run_, "schedule_id"), "REPORT_EXECUTION_FAILED")
      return { "status": "FAILED", "errorCode": "REPORT_EXECUTION_FAILED", "reportRunId": runId }
    }
  }
  let state = s(result, "state")
  let errorCode = s(result, "errorCode")
  let errorMessage = s(result, "errorMessage")
  if state == "FAILED" {
    let failedCode = if errorCode.is_empty() { "REPORT_SOURCE_UNAVAILABLE" } else { errorCode }
    let updated = report_run_record_failure(
      runId,
      "FAILED",
      failedCode,
      if errorMessage.is_empty() { report_error_message_for(errorCode) } else { errorMessage },
      "report.run.failed",
      includeExecutionIds=true,
      executionIds=get(result, "executionIds"),
      failureDetails=get(result, "partialErrors"),
    )
    if !updated {
      return {
        "status": report_run_current_state(runId) catch { _ => "CANCELLED" },
        "errorCode": failedCode,
        "reportRunId": runId,
      }
    }
    report_schedule_notify_failure(runId, s(run_, "schedule_id"), failedCode)
    return { "status": "FAILED", "errorCode": errorCode, "reportRunId": runId }
  }
  let dimensionsMeta : Array[Json] = []
  for item in arr(get(context, "dimensions")) {
    let descriptor = get(item, "dimension")
    dimensionsMeta.push({
      "code": s(item, "code"),
      "label": s(descriptor, "label"),
      "dataType": s(descriptor, "dataType"),
      "transform": s(descriptor, "transform"),
      "sourceField": s(descriptor, "sourceField"),
      "sourceFields": get(descriptor, "sourceFields"),
      "defaultSort": s(descriptor, "defaultSort"),
      "drilldownAllowed": get(descriptor, "drilldownAllowed") != Json::boolean(false),
      "permissionScope": s(descriptor, "permissionScope"),
    })
  }
  let metricsMeta : Array[Json] = []
  for item in arr(get(context, "metrics")) {
    let metric = get(item, "metric")
    metricsMeta.push({
      "code": s(item, "code"),
      "label": s(metric, "label"),
      "description": s(metric, "description"),
      "unit": s(metric, "unit"),
      "currency": s(metric, "currency"),
      "aggregation": s(metric, "aggregation"),
      "formulaVersion": s(metric, "formulaVersion"),
      "permissionScope": s(metric, "permissionScope"),
      "exportable": get(metric, "exportable") != Json::boolean(false),
      "agentId": s(item, "agentId"),
      "interfaceId": s(item, "interfaceId"),
    })
  }
  let unitMeta : Json = {
    "kpi": get(result, "kpi"),
    "kpiList": get(result, "kpiList"),
    "aggregatedRows": get(result, "aggregatedRows"),
    "comparisons": get(result, "comparisons"),
    "partialErrors": get(result, "partialErrors"),
    "failedMetricCodes": get(result, "failedMetricCodes"),
    "filters": get(spec, "filters"),
    "dataScope": get(context, "dataScope"),
    "dimensions": Json::array(dimensionsMeta),
    "metrics": Json::array(metricsMeta),
    "allowedFields": get(context, "allowedFields"),
    "empty": get(result, "empty"),
    "truncated": get(result, "truncated"),
    "completeness": get(result, "completeness"),
    "executionIds": get(result, "executionIds"),
    "visualizations": get(spec, "visualizations"),
    "detailDatasets": get(result, "detailDatasets"),
  }
  let datasetId = uuid()
  let ttl = report_dataset_ttl_seconds()
  let expiresAt = str(db(
    "select to_jsonb(now()+make_interval(secs=>($1::jsonb->>'ttl')::int))",
    args={ "ttl": ttl },
  ))
  // Completion races with explicit cancellation: lock the run row, verify it
  // is still active, and only then persist the dataset and final state in the
  // same transaction so a cancelled run is never resurrected or left with an
  // orphaned dataset.
  let committed = transaction(() => {
    let locked = db(
      "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid for update",
      args={ "id": runId },
    )
    if locked == @json.null {
      return { "state": "FAILED", "committed": false, "datasetId": "" }
    }
    let currentState = s(locked, "state")
    if !report_run_active_state(currentState) {
      return { "state": currentState, "committed": false, "datasetId": "" }
    }
    ignore(db(
      "insert into bridge.report_datasets(id,run_id,schema,rows,total_rows,unit_metadata,source_executions,data_as_of,cache_key,expires_at) values(($1::jsonb->>'id')::uuid,($1::jsonb->>'run')::uuid,$1::jsonb->'schema',$1::jsonb->'rows',($1::jsonb->>'totalRows')::int,$1::jsonb->'unitMetadata',$1::jsonb->'sourceExecutions',($1::jsonb->>'dataAsOf')::timestamptz,$1::jsonb->>'cacheKey',($1::jsonb->>'expiresAt')::timestamptz)",
      args={
        "id": datasetId,
        "run": runId,
        "schema": get(result, "schema"),
        "rows": get(result, "rows"),
        "totalRows": n(result, "totalRows"),
        "unitMetadata": unitMeta,
        "sourceExecutions": get(result, "sourceExecutions"),
        "dataAsOf": s(result, "dataAsOf"),
        "cacheKey": s(locked, "cache_key"),
        "expiresAt": expiresAt,
      },
    ))
    ignore(db(
      "update bridge.report_runs set state=$1::jsonb->>'state',dataset_id=($1::jsonb->>'dataset')::uuid,agent_execution_ids=$1::jsonb->'executionIds',error_code=$1::jsonb->>'code',error_message=$1::jsonb->>'message',completed_at=now(),updated_at=now(),expires_at=($1::jsonb->>'expiresAt')::timestamptz where id=($1::jsonb->>'id')::uuid and " +
      report_run_active_sql_predicate(),
      args={
        "id": runId,
        "state": state,
        "dataset": datasetId,
        "executionIds": get(result, "executionIds"),
        "code": errorCode,
        "message": errorMessage,
        "expiresAt": expiresAt,
      },
    ))
    // The completion audit event shares the dataset/state transaction: if the
    // event insert fails, the terminal transition and dataset roll back
    // together instead of persisting a completed run with no audit evidence.
    event("worker", runId, "report.run.complete", details={
      "state": state,
      "datasetId": datasetId,
      "metrics": arr(get(result, "kpiList")).length(),
      "executionIds": get(result, "executionIds"),
      "completeness": s(result, "completeness"),
    })
    { "state": state, "committed": true, "datasetId": datasetId }
  })
  if !flag(committed, "committed") {
    event("worker", runId, "report.run.complete_skipped", details={
      "state": s(committed, "state"),
      "resultState": state,
    }) catch {
      Reject(_, code) => log_event("report.run.complete_skipped.error", code)
      _ => log_event("report.run.complete_skipped.error", "INTERNAL")
    }
    return {
      "status": s(committed, "state"),
      "reportRunId": runId,
    }
  }
  if !s(run_, "schedule_id").is_empty() {
    report_schedule_after_run(runId, s(run_, "schedule_id"), result) catch {
      Reject(_, code) => log_event("report.schedule.after.error", code)
      _ => log_event("report.schedule.after.error", "INTERNAL")
    }
  }
  if get(result, "empty") == Json::boolean(true) {
    { "status": state, "reportRunId": runId, "datasetId": datasetId, "empty": true }
  } else {
    { "status": state, "reportRunId": runId, "datasetId": datasetId }
  }
}
///|
/// Client supplied saved-report ids must resolve to a report owned by the
/// current actor. Preview, run and future callers share this check so another
/// user's report cannot be associated with new runs or have its last run
/// reference overwritten.
fn report_saved_report_row(a : Json, reportId : String) -> Json raise {
  check(valid_uuid(reportId), 404, "REPORT_NOT_FOUND")
  let saved = db(
    "select to_jsonb(r) from bridge.reports r where r.id=($1::jsonb->>'id')::uuid and r.owner=$1::jsonb->>'owner' and r.department=$1::jsonb->>'department'",
    args={
      "id": reportId,
      "owner": s(a, "subject"),
      "department": s(a, "department"),
    },
  )
  check(saved != @json.null, 404, "REPORT_NOT_FOUND")
  saved
}

///|
/// Saved-report updates require the caller's `If-Match` revision header and
/// must match the stored row. Absent headers fail closed (428) instead of
/// skipping the optimistic lock check, and the update statement re-checks the
/// expected revision so a concurrent writer from another process cannot cause
/// a silent lost update.
fn report_my_save_expected_rev(etag : String, existingRev : Int32) -> Int32 raise {
  check(etag != "", 428, "IF_MATCH_REQUIRED")
  check(etag == "\"" + existingRev.to_string() + "\"", 412, "REVISION_CHANGED")
  existingRev
}

///|
/// Restricted viewers (non-owners/auditors) may only see generation records
/// and evidence. Historical field keys from filters, dimensions,
/// visualizations and metric bindings are withheld so revoked or unavailable
/// field permissions cannot be bypassed through the run detail view.
fn report_restricted_spec_view(spec : Json) -> Json {
  if !(spec is Object(_)) {
    return Json::empty_object()
  }
  let scope : Json = match get(spec, "dataScope") {
    Object(_) => get(spec, "dataScope")
    _ => Json::empty_object()
  }
  {
    "schemaVersion": s(spec, "schemaVersion"),
    "name": s(spec, "name"),
    "description": s(spec, "description"),
    "dataScope": scope,
  }
}
///|
/// Run detail spec projection: only the run owner sees the full resolved spec;
/// every non-owner (restricted/auditor) viewer receives safe metadata without
/// historical field keys in any run state or dataset state.
fn report_run_spec_view(spec : Json, owner : Bool) -> Json {
  if owner {
    spec
  } else {
    report_restricted_spec_view(spec)
  }
}
///|
/// Detail projection for a run's resolved spec: an owner whose current access
/// was revoked must receive the same restricted metadata as a non-owner, so
/// historical metric/dimension/filter/visualization field keys cannot bypass
/// revoked permissions through the run detail response.
fn report_run_detail_spec_view(
  spec : Json,
  owner : Bool,
  accessDenied : Bool,
) -> Json {
  report_run_spec_view(spec, owner && !accessDenied)
}
