///| Report notification persistence and recipient-owned subscription controls.

///|
/// Only emit the notification audit event when the insert actually created a
/// row. The `(run_id, recipient, kind)` dedupe constraint makes repeated or
/// retried completion/failure callbacks a no-op for the notification row, so
/// they must not append duplicate `report.notification.created` events either.
fn report_notification_should_emit_event(inserted : Json) -> Bool {
  inserted != @json.null
}

///|
fn report_notification_schedule_matches(run_ : Json, scheduleId : String) -> Bool {
  s(run_, "schedule_id") == scheduleId
}

///|
fn report_notification_create(scheduleId : String, runId : String, kind : String, title : String, content : String, payload : Json) -> Unit raise {
  let run_ = db("select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid", args={ "id": runId })
  check(run_ != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  check(
    report_notification_schedule_matches(run_, scheduleId),
    409,
    "REPORT_NOTIFICATION_SCHEDULE_MISMATCH",
  )
  let inserted = db(
    "insert into bridge.report_notifications(schedule_id,run_id,recipient,binding,department,kind,title,content,payload) select ($1::jsonb->>'schedule')::uuid,($1::jsonb->>'run')::uuid,$1::jsonb->>'recipient',($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->>'kind',$1::jsonb->>'title',$1::jsonb->>'content',$1::jsonb->'payload' on conflict(run_id,recipient,kind) do nothing returning to_jsonb(id)",
    args={
      "schedule": scheduleId, "run": runId, "recipient": s(run_, "requested_by"),
      "binding": s(run_, "binding"), "department": s(run_, "department"),
      "kind": kind, "title": title, "content": content, "payload": payload,
    },
  )
  if report_notification_should_emit_event(inserted) {
    event("worker", runId, "report.notification.created", details={ "scheduleId": scheduleId, "kind": kind, "recipient": s(run_, "requested_by") })
  }
}

///|
///|
/// Caller-visible notification predicate: only the current console binding's
/// rows in the current department, optionally filtered by status.
fn report_notification_list_predicate() -> String {
  "n.binding=($1::jsonb->>'binding')::uuid and n.department=$1::jsonb->>'department' and ($1::jsonb->>'status'='' or n.status=$1::jsonb->>'status')"
}

///|
/// One statement returns the notification page together with the filtered
/// total and the caller's unread count. The previous implementation issued
/// three separate round trips and evaluated the filtered predicate twice; the
/// shared `filtered` CTE serves both the page and the total so the request now
/// costs one round trip while the response envelope stays identical.
fn report_notification_list_sql() -> String {
  "with filtered as (select * from bridge.report_notifications n where " +
  report_notification_list_predicate() +
  "),paged as (select n.*,s.name as schedule_name,coalesce(o.enabled,true) as subscribed from filtered n left join bridge.report_schedules s on s.id=n.schedule_id left join bridge.report_subscription_overrides o on o.schedule_id=n.schedule_id and o.binding=n.binding order by n.created_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int),counts as (select (select count(*) from filtered) as total,(select count(*) from bridge.report_notifications n where n.binding=($1::jsonb->>'binding')::uuid and n.department=$1::jsonb->>'department' and n.status='UNREAD') as unread) select jsonb_build_object('rows',coalesce((select jsonb_agg(jsonb_build_object('id',id,'notificationId',id,'scheduleId',schedule_id,'scheduleName',schedule_name,'runId',run_id,'kind',kind,'title',title,'content',content,'payload',payload,'status',status,'createdAt',created_at,'readAt',read_at,'subscribed',subscribed) order by created_at desc) from paged),'[]'::jsonb),'total',(select total from counts),'unread',(select unread from counts))"
}

///|
fn report_notification_list_payload(
  result : Json,
  page : Int32,
  pageSize : Int32,
) -> Json {
  let rows = arr(get(result, "rows"))
  let total = n(result, "total")
  let unread = n(result, "unread")
  join(
    report_page_envelope(rows, total, page, pageSize, "notifications"),
    { "unread": unread },
  )
}

///|
fn report_notification_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_checked(query)
  let page = report_query_int(params, "page", 1)
  let requestedSize = report_query_int(params, "pageSize", 20)
  let pageSize = if requestedSize > 50 { 50 } else { requestedSize }
  let status = params.get("status").unwrap_or("")
  let args : Json = {
    "binding": s(a, "id"), "department": s(a, "department"), "status": status,
    "pageSize": pageSize, "offset": report_page_offset(page, pageSize),
  }
  report_notification_list_payload(
    db(report_notification_list_sql(), args=args),
    page,
    pageSize,
  )
}

///|
fn report_notification_read_sql() -> String {
  "update bridge.report_notifications set status='READ',read_at=coalesce(read_at,now()) where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' returning to_jsonb(id)"
}

///|
fn report_notification_read(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["id", "notificationId"])
  let id = report_request_id(
    b,
    "id",
    "notificationId",
    "REPORT_SPEC_INVALID",
  )
  check(valid_uuid(id), 404, "REPORT_NOTIFICATION_NOT_FOUND")
  let updated = db(
    report_notification_read_sql(),
    args={ "id": id, "binding": s(a, "id"), "department": s(a, "department") },
  )
  check(updated != @json.null, 404, "REPORT_NOTIFICATION_NOT_FOUND")
  { "read": true, "notificationId": id }
}

///|
/// Mark every unread row owned by the current console binding in one statement.
/// The SQL helper is kept separate so the recipient boundary can be regression
/// tested without opening a database.
fn report_notification_read_all_sql() -> String {
  "with changed as (update bridge.report_notifications set status='READ',read_at=coalesce(read_at,now()) where binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' and status='UNREAD' returning id) select jsonb_build_object('readCount',count(*)) from changed"
}

///|
fn report_notification_read_all(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, [])
  let updated = db(
    report_notification_read_all_sql(),
    args={ "binding": s(a, "id"), "department": s(a, "department") },
  )
  let count = n(updated, "readCount")
  if count > 0 {
    event(s(a, "subject"), "notifications", "report.notification.read_all", details={ "count": count })
  }
  { "read": true, "readCount": count }
}

///|
/// Subscription updates must state the target state explicitly: a missing or
/// non-boolean `enabled` fails closed instead of silently unsubscribing.
fn report_notification_subscription_enabled(b : Json) -> Bool raise {
  let value = get(b, "enabled")
  check(
    value == Json::boolean(true) || value == Json::boolean(false),
    422,
    "REPORT_SUBSCRIPTION_INVALID",
  )
  value == Json::boolean(true)
}

///|
/// A subscription preference belongs to the schedule owner, its configured
/// recipients, or a schedule manager. Other department users must not create
/// override rows or audit entries for unrelated schedules.
fn report_subscription_allowed(a : Json, schedule : Json) -> Bool {
  let subject = s(a, "subject")
  s(schedule, "owner") == subject ||
  strings(get(schedule, "recipients")).contains(subject) ||
  report_schedule_can_manage(a)
}

///|
fn report_notification_subscription(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["scheduleId", "enabled"])
  let scheduleId = report_request_required_text(
    b,
    "scheduleId",
    128,
    "REPORT_SPEC_INVALID",
  )
  check(valid_uuid(scheduleId), 404, "REPORT_SCHEDULE_NOT_FOUND")
  let enabled = report_notification_subscription_enabled(b)
  let schedule = db("select to_jsonb(s) from bridge.report_schedules s where s.id=($1::jsonb->>'id')::uuid and s.department=$1::jsonb->>'department'", args={ "id": scheduleId, "department": s(a, "department") })
  check(schedule != @json.null, 404, "REPORT_SCHEDULE_NOT_FOUND")
  check(report_subscription_allowed(a, schedule), 403, "REPORT_SCHEDULE_FORBIDDEN")
  ignore(db(
    "insert into bridge.report_subscription_overrides(schedule_id,binding,enabled,updated_by) select ($1::jsonb->>'schedule')::uuid,($1::jsonb->>'binding')::uuid,($1::jsonb->>'enabled')::boolean,$1::jsonb->>'actor' on conflict(schedule_id,binding) do update set enabled=excluded.enabled,updated_by=excluded.updated_by,updated_at=now()",
    args={ "schedule": scheduleId, "binding": s(a, "id"), "enabled": enabled, "actor": s(a, "subject") },
  ))
  event(s(a, "subject"), scheduleId, "report.subscription.update", details={ "enabled": enabled })
  { "scheduleId": scheduleId, "subscribed": enabled }
}

///|
fn report_subscription_enabled(scheduleId : String, binding : String) -> Bool raise {
  db(
    "select to_jsonb(coalesce((select enabled from bridge.report_subscription_overrides where schedule_id=($1::jsonb->>'schedule')::uuid and binding=($1::jsonb->>'binding')::uuid),true))",
    args={ "schedule": scheduleId, "binding": binding },
  ) == Json::boolean(true)
}
///|
/// Failed scheduled/anomaly runs must stay visible to the recipient instead of
/// only leaving an audit event row. The notification reuses the task kind so
/// the existing subscription, dedupe key and console history keep working.
fn report_schedule_failure_kind(scheduleKind : String) -> String {
  if scheduleKind == "ANOMALY" {
    "ANOMALY"
  } else {
    "SCHEDULE"
  }
}

///|
fn report_schedule_failure_code(errorCode : String) -> String {
  if errorCode.is_empty() { "REPORT_EXECUTION_FAILED" } else { errorCode }
}

///|
fn report_schedule_failure_title(kind : String) -> String {
  if kind == "ANOMALY" { "异常检查未完成" } else { "定时报表未完成" }
}

///|
fn report_schedule_failure_content(
  name : String,
  kind : String,
  errorCode : String,
) -> String {
  let label = if kind == "ANOMALY" { "异常检查" } else { "定时报表" }
  name +
  " 本次" +
  label +
  "未完成：" +
  report_error_message_for(report_schedule_failure_code(errorCode))
}

///|
fn report_schedule_failure_payload(
  scheduleId : String,
  runId : String,
  errorCode : String,
) -> Json {
  let code = report_schedule_failure_code(errorCode)
  {
    "scheduleId": scheduleId,
    "runId": runId,
    "status": "FAILED",
    "errorCode": code,
    "errorMessage": report_error_message_for(code),
  }
}

///|
/// Failure notifications persist the in-app notification row and its audit
/// event in one transaction: a mid-write failure rolls both back instead of
/// leaving a notification without its `report.notification.created` event.
/// The schedule and run lookups run in the same transaction so the row is
/// validated against the same snapshot that inserts it.
fn report_schedule_failure_notification_create(
  runId : String,
  scheduleId : String,
  errorCode : String,
) -> Unit raise {
  if scheduleId.is_empty() {
    return
  }
  ignore(transaction(() => {
    let schedule = db(
      "select to_jsonb(s) from bridge.report_schedules s where s.id=($1::jsonb->>'id')::uuid",
      args={ "id": scheduleId },
    )
    if schedule == @json.null {
      return @json.null
    }
    let run_ = db(
      "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'run')::uuid and r.schedule_id=($1::jsonb->>'schedule')::uuid",
      args={ "run": runId, "schedule": scheduleId },
    )
    let definition = if run_ == @json.null {
      report_schedule_definition_snapshot(schedule)
    } else {
      report_schedule_effective_definition(run_, schedule)
    }
    let kind = report_schedule_failure_kind(s(definition, "kind"))
    report_notification_create(
      scheduleId,
      runId,
      kind,
      report_schedule_failure_title(kind),
      report_schedule_failure_content(s(definition, "name"), kind, errorCode),
      report_schedule_failure_payload(scheduleId, runId, errorCode),
    )
    @json.null
  }))
}

///|
/// Best-effort wrapper for failure paths: notification persistence must never
/// mask the run failure that is already being persisted and reported.
fn report_schedule_notify_failure(
  runId : String,
  scheduleId : String,
  errorCode : String,
) -> Unit {
  if scheduleId.is_empty() {
    return
  }
  report_schedule_failure_notification_create(runId, scheduleId, errorCode) catch {
    Reject(_, code) => log_event("report.schedule.failure_notify.error", code)
    _ => log_event("report.schedule.failure_notify.error", "INTERNAL")
  }
}
