///|
/// Phase 3: scheduled reports and anomaly-check Agents. Scheduled work always
/// runs under each recipient's current binding, Agent permissions and data
/// scope; it never reuses the schedule creator's data permissions.

fn report_schedule_row(id : String) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_SCHEDULE_NOT_FOUND")
  let row_ = db(
    "select to_jsonb(s) from bridge.report_schedules s where s.id=($1::jsonb->>'id')::uuid for update",
    args={ "id": id },
  )
  check(row_ != @json.null, 404, "REPORT_SCHEDULE_NOT_FOUND")
  row_
}

///|
fn report_schedule_public(row_ : Json) -> Json {
  {
    "id": s(row_, "id"),
    "scheduleId": s(row_, "id"),
    "name": s(row_, "name"),
    "kind": s(row_, "kind"),
    "templateId": s(row_, "template_id"),
    "templateVersion": n(row_, "template_version"),
    "templateName": s(row_, "template_name"),
    "reportId": s(row_, "report_id"),
    "spec": get(row_, "spec"),
    "owner": s(row_, "owner"),
    "department": s(row_, "department"),
    "recipients": get(row_, "recipients"),
    "cadence": s(row_, "cadence"),
    "hour": n(row_, "hour"),
    "dayOfWeek": n(row_, "day_of_week"),
    "dayOfMonth": n(row_, "day_of_month"),
    "enabled": flag(row_, "enabled"),
    "nextRunAt": s(row_, "next_run_at"),
    "lastRunAt": s(row_, "last_run_at"),
    "anomaly": get(row_, "anomaly"),
    "lastState": s(row_, "last_state"),
    "rev": n(row_, "rev"),
    "createdBy": s(row_, "created_by"),
    "createdAt": s(row_, "created_at"),
    "updatedAt": s(row_, "updated_at"),
  }
}

///|
fn report_schedule_can_manage(a : Json) -> Bool {
  system_admin(a) || allowed(a, "catalog") || allowed(a, "org.manage")
}

///|
/// Schedule management is restricted to department managers (`catalog` /
/// `org.manage` or system administrators) of the schedule's department. Being
/// the recorded owner does not grant read, update or delete access: a former
/// manager loses access once the role is revoked, matching the manager-only
/// console workbench.
fn report_schedule_manage_allowed(a : Json, row_ : Json) -> Bool {
  s(row_, "department") == s(a, "department") && report_schedule_can_manage(a)
}

///|
/// SQL predicate for schedule listing: only department managers can read
/// schedules in their department. Owner-only rows remain hidden after a
/// manager role is revoked instead of leaking stored task configuration.
fn report_schedule_list_predicate() -> String {
  "department=$1::jsonb->>'department' and ($1::jsonb->>'manager')::boolean"
}

///|
/// A schedule bound to a template must stop generating once the template is no
/// longer ACTIVE (and fail closed if the referenced template row is missing),
/// even when every recipient still holds the Agent and data permissions.
fn report_schedule_template_skip_reason(template : Json) -> String {
  if template == @json.null {
    "TEMPLATE_MISSING"
  } else if s(template, "status") != "ACTIVE" {
    "TEMPLATE_INACTIVE"
  } else {
    ""
  }
}

///|
/// Per-recipient template gate used by scheduled runs. A schedule may have
/// been created by a manager who can use the template, but every recipient
/// must still be able to USE the same ACTIVE template under their own identity
/// and template grants before a run is queued or a notification is created.
fn report_schedule_template_recipient_skip_reason_with_grants(
  template : Json,
  actor : Json,
  grants : Array[String],
) -> String {
  if template == @json.null {
    "TEMPLATE_MISSING"
  } else if s(template, "status") != "ACTIVE" {
    "TEMPLATE_INACTIVE"
  } else if !report_template_decision(template, actor, "USE", grants) {
    "TEMPLATE_FORBIDDEN"
  } else {
    ""
  }
}

///|
fn report_schedule_template_recipient_skip_reason(
  template : Json,
  actor : Json,
) -> String raise {
  if template == @json.null {
    return "TEMPLATE_MISSING"
  }
  if s(template, "status") != "ACTIVE" {
    return "TEMPLATE_INACTIVE"
  }
  report_schedule_template_recipient_skip_reason_with_grants(
    template,
    actor,
    report_template_grants_actions(s(template, "id"), actor),
  )
}

///|
/// A schedule freezes the template version/name it was saved against together
/// with its spec snapshot. Runs reuse that stored metadata even after the
/// template changes, so a historical run never pairs an old spec snapshot with
/// a newer template version. Legacy rows created before the snapshot columns
/// fall back per field to the current active template metadata, so a partial
/// row missing only the name (or only the version) keeps the stored field.
fn report_schedule_run_template_meta(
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
/// Template metadata written by a schedule save must describe the frozen spec
/// snapshot it is stored with. Creating a schedule from a saved report keeps
/// that report's frozen template version/name only while the stored spec is
/// still the report's saved spec; an explicit different spec refreshes to the
/// current template metadata. A metadata-only edit (same template binding and
/// unchanged frozen spec) keeps the schedule's own snapshot, and a rewritten
/// spec or a new binding refreshes to the current template metadata.
fn report_schedule_save_template_meta(
  updating : Bool,
  existing : Json,
  templateId : String,
  spec : Json,
  saved : Json,
  template : Json,
) -> (Int32, String) {
  if templateId.is_empty() || template == @json.null {
    return (0, "")
  }
  if !updating {
    if saved != @json.null && s(saved, "template_id") == templateId &&
      get(saved, "spec") == spec {
      return report_saved_report_template_meta(
        n(saved, "template_version"),
        s(saved, "template_name"),
        template,
      )
    }
    return (n(template, "version"), s(template, "name"))
  }
  // Only an unchanged saved-report binding may keep the schedule's own
  // snapshot: relinking to another report with the same spec must adopt that
  // report's frozen template version/name instead of the previous binding's.
  let reportRelinked = saved != @json.null &&
    s(existing, "report_id") != s(saved, "id")
  if !reportRelinked && s(existing, "template_id") == templateId &&
    get(existing, "spec") == spec {
    report_schedule_run_template_meta(
      n(existing, "template_version"),
      s(existing, "template_name"),
      template,
    )
  } else if saved != @json.null && s(saved, "template_id") == templateId &&
    get(saved, "spec") == spec {
    report_saved_report_template_meta(
      n(saved, "template_version"),
      s(saved, "template_name"),
      template,
    )
  } else {
    (n(template, "version"), s(template, "name"))
  }
}

///|
/// Whether a schedule save must re-check that its bound template is ACTIVE
/// and usable by the caller. Creating a schedule, changing its template
/// binding, rewriting the frozen spec or re-enabling a disabled schedule all
/// require a usable template; metadata-only edits (rename, recipients, cadence,
/// disabling) stay available after the template is disabled, archived or
/// unshared, with execution-time gates still rechecking every recipient.
fn report_schedule_requires_template_usable(
  updating : Bool,
  existing : Json,
  templateId : String,
  spec : Json,
  enabled : Bool,
) -> Bool {
  if !updating {
    return true
  }
  if s(existing, "template_id") != templateId {
    return true
  }
  if get(existing, "spec") != spec {
    return true
  }
  enabled && !flag(existing, "enabled")
}

///|
/// Reject duplicate recipients so one schedule cannot create duplicate runs
/// and duplicate notifications for the same identity in a single tick.
fn report_schedule_recipients_unique(recipients : Array[String]) -> Bool {
  let seen : Map[String, Bool] = Map([])
  for recipient in recipients {
    if seen.contains(recipient) {
      return false
    }
    seen[recipient] = true
  }
  true
}

///|
/// Returns the recipients that have no active console binding in the schedule
/// department, preserving request order. Save-time validation rejects typos or
/// users outside the department instead of silently skipping them at tick time.
fn report_schedule_missing_recipients(
  recipients : Array[String],
  bound : Array[String],
) -> Array[String] {
  let known : Map[String, Bool] = Map([])
  for subject in bound {
    known[subject] = true
  }
  let missing : Array[String] = []
  for recipient in recipients {
    if !known.contains(recipient) {
      missing.push(recipient)
    }
  }
  missing
}

///|
/// Active console bindings in the schedule department for the requested
/// recipient subjects. Mirrors the resolution used by the scheduler tick.
fn report_schedule_active_recipient_subjects(
  department : String,
  recipients : Array[String],
) -> Array[String] raise {
  if recipients.is_empty() {
    return []
  }
  let row = db(
    "select jsonb_build_object('subjects', coalesce(jsonb_agg(distinct b.subject),'[]'::jsonb)) from bridge.bindings b where b.department=$1::jsonb->>'department' and b.client='console' and b.agent='' and b.active and b.valid_until>clock_timestamp() and b.subject in (select jsonb_array_elements_text($1::jsonb->'recipients'))",
    args={
      "department": department,
      "recipients": Json::array(recipients.map(x => Json::string(x))),
    },
  )
  strings(get(row, "subjects"))
}

///|
/// Treat an absent or empty anomaly column as "no rule". Stored schedules use
/// `{}` when no rule is configured while validated requests use `null`.
fn report_schedule_anomaly_absent(anomaly : Json) -> Bool {
  match anomaly {
    Object(map) => map.is_empty()
    _ => anomaly == @json.null
  }
}

///|
/// Compare two normalized anomaly rules, treating a missing severity as the
/// default `warning` so legacy rows do not trigger spurious baseline resets.
fn report_schedule_same_anomaly(existing : Json, next : Json) -> Bool {
  let existingAbsent = report_schedule_anomaly_absent(existing)
  let nextAbsent = report_schedule_anomaly_absent(next)
  if existingAbsent || nextAbsent {
    return existingAbsent && nextAbsent
  }
  let existingSeverity = s(existing, "severity")
  let nextSeverity = s(next, "severity")
  s(existing, "metric") == s(next, "metric") &&
  s(existing, "comparator") == s(next, "comparator") &&
  report_json_double(get(existing, "threshold")) ==
  report_json_double(get(next, "threshold")) &&
  (if existingSeverity.is_empty() { "warning" } else { existingSeverity }) ==
    (if nextSeverity.is_empty() { "warning" } else { nextSeverity })
}

///|
/// Per-recipient anomaly baselines stay valid across metadata-only schedule
/// edits (rename, recipients, cadence, enable/disable). Only a change to the
/// schedule kind, frozen template/spec or anomaly rule invalidates stored
/// previous values and makes the next run establish a fresh baseline.
fn report_schedule_baseline_reset(
  existing : Json,
  kind : String,
  templateId : String,
  spec : Json,
  anomaly : Json,
) -> Bool {
  s(existing, "kind") != kind ||
  s(existing, "template_id") != templateId ||
  get(existing, "spec") != spec ||
  !report_schedule_same_anomaly(get(existing, "anomaly"), anomaly)
}

///|
/// An anomaly rule must reference a metric declared by the schedule spec;
/// otherwise the rule would silently never evaluate after the run completes.
fn report_anomaly_metric_in_spec(anomaly : Json, spec : Json) -> Bool {
  if anomaly == @json.null {
    return true
  }
  let metric = s(anomaly, "metric")
  arr(get(spec, "metrics")).iter().any(item => s(item, "code") == metric)
}

///|
fn report_validate_anomaly(input : Json) -> Json raise {
  if input == @json.null {
    return @json.null
  }
  check(input is Object(_), 422, "REPORT_SPEC_INVALID")
  if obj(input).is_empty() {
    return @json.null
  }
  exact(input, ["metric", "comparator", "threshold", "severity"])
  let metric = s(input, "metric")
  check(report_safe_id(metric), 422, "REPORT_SPEC_INVALID")
  check(
    ["ABOVE", "BELOW", "CHANGE_PCT_ABOVE", "CHANGE_PCT_BELOW"].contains(
      s(input, "comparator"),
    ),
    422,
    "REPORT_SPEC_INVALID",
  )
  check(get(input, "threshold") is Number(_), 422, "REPORT_SPEC_INVALID")
  let severityValue = get(input, "severity")
  check(
    severityValue == @json.null || severityValue is String(_),
    422,
    "REPORT_SPEC_INVALID",
  )
  let severity = s(input, "severity")
  if !severity.is_empty() {
    check(["info", "warning", "critical"].contains(severity), 422, "REPORT_SPEC_INVALID")
  }
  {
    "metric": metric,
    "comparator": s(input, "comparator"),
    "threshold": get(input, "threshold"),
    "severity": if severity.is_empty() { "warning" } else { severity },
  }
}

///|
/// Single-statement schedule list read: the department/manager predicate is
/// evaluated once in `filtered` and shared by the paged rows (with the current
/// binding's `last_state`) and the total count. The paged query limits rows
/// before joining schedule states, mirroring the previous two-query read.
fn report_schedule_list_sql(predicate : String) -> String {
  "with filtered as (select * from bridge.report_schedules where " +
  predicate +
  ") select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(s) || jsonb_build_object('last_state',coalesce(st.last_state,'')) order by s.updated_at desc) from (select * from filtered order by updated_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int)s left join bridge.report_schedule_states st on st.schedule_id=s.id and st.binding=($1::jsonb->>'binding')::uuid),'[]'),'total',(select count(*) from filtered))"
}

///|
fn report_schedule_list_payload(
  result : Json,
  page : Int32,
  pageSize : Int32,
) -> Json {
  let rows = arr(get(result, "rows"))
  let total = n(result, "total")
  let items = rows.map(report_schedule_public)
  report_page_envelope(items, total, page, pageSize, "schedules")
}

///|
fn report_schedule_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_checked(query)
  let page = report_query_int(params, "page", 1)
  let requestedSize = report_query_int(params, "pageSize", 20)
  let pageSize = if requestedSize > 50 { 50 } else { requestedSize }
  let manager = report_schedule_can_manage(a)
  let args : Json = {
    "department": s(a, "department"), "subject": s(a, "subject"),
    "manager": manager, "binding": s(a, "id"),
    "pageSize": pageSize, "offset": report_page_offset(page, pageSize),
  }
  let result = db(
    report_schedule_list_sql(report_schedule_list_predicate()),
    args=args,
  )
  report_schedule_list_payload(result, page, pageSize)
}

///|
/// Resolves the template a schedule write binds to. A schedule edit keeps its
/// frozen template binding, and a schedule linked to a saved report also
/// inherits that report's binding. An omitted `templateId` inherits; a
/// conflicting explicit template or a saved report whose binding conflicts with
/// the existing schedule fails closed so neither path can silently drop the
/// template ACTIVE/USE gate on re-save.
fn report_schedule_template_binding(
  explicitTemplateId : String,
  existingTemplateId : String,
  savedReportTemplateId : String,
) -> String raise {
  let inherited = if savedReportTemplateId.is_empty() {
    existingTemplateId
  } else {
    report_saved_template_binding(savedReportTemplateId, existingTemplateId)
  }
  report_saved_template_binding(explicitTemplateId, inherited)
}

///|
/// Resolves which owner's saved report an existing schedule reference may use.
/// Keeping a schedule's frozen `reportId` resolves that reference under the
/// schedule owner so a department manager can edit or toggle someone else's
/// schedule without owning its saved report; linking a new or different report
/// still requires the caller to own it.
fn report_schedule_saved_report_owner(
  reportId : String,
  existingReportId : String,
  existingOwner : String,
  actorSubject : String,
) -> String {
  if !reportId.is_empty() && reportId == existingReportId &&
    !existingOwner.is_empty() {
    existingOwner
  } else {
    actorSubject
  }
}

///|
/// Editing an existing schedule keeps its saved-report reference when the
/// request omits `reportId`, matching the template binding inheritance rule so
/// a partial edit cannot silently unlink the saved report (and its template
/// gate). A new schedule has no existing reference and uses the request value.
fn report_schedule_effective_report_id(
  requestedReportId : String,
  existingReportId : String,
) -> String {
  if requestedReportId.is_empty() {
    existingReportId
  } else {
    requestedReportId
  }
}

///|
/// A schedule-triggered run keeps the saved report linkage frozen on the
/// schedule as provenance. Values are restricted to valid UUIDs so corrupt
/// legacy rows cannot break scheduled run creation on the UUID column.
fn report_schedule_report_link(schedule : Json) -> String {
  let reportId = s(schedule, "report_id")
  if valid_uuid(reportId) {
    reportId
  } else {
    ""
  }
}

///|
/// True when a save request explicitly carries `key`. Partial schedule updates
/// rely on presence rather than value, so `0` (midnight / Sunday), `false`,
/// `[]` and `null` are treated as explicit values while omitted keys inherit.
fn report_schedule_request_has(b : Json, key : String) -> Bool {
  obj(b).contains(key)
}

///|
/// Schedule writes accept typed JSON fields only: wrong types fail closed with
/// 422 instead of being coerced into defaults (for example a string `enabled`
/// silently enabling a task or a fractional `hour` truncating to an integer).
/// Shared report request parsers live in `report_request.mbt`.
fn report_schedule_request_text(b : Json, key : String) -> String raise {
  report_request_text(b, key, "REPORT_SPEC_INVALID")
}

///|
fn report_schedule_request_int(b : Json, key : String) -> Int32 raise {
  match get(b, key) {
    Number(value, ..) => {
      check(
        value >= -2147483648.0 && value <= 2147483647.0,
        422,
        "REPORT_SPEC_INVALID",
      )
      let converted = value.to_int()
      check(value == converted.to_double(), 422, "REPORT_SPEC_INVALID")
      converted
    }
    _ => {
      check(false, 422, "REPORT_SPEC_INVALID")
      0
    }
  }
}

///|
fn report_schedule_request_bool(b : Json, key : String) -> Bool raise {
  let value = get(b, key)
  check(
    value == Json::boolean(true) || value == Json::boolean(false),
    422,
    "REPORT_SPEC_INVALID",
  )
  value == Json::boolean(true)
}

///|
fn report_schedule_request_recipients(
  b : Json,
  key : String,
) -> Array[String] raise {
  match get(b, key) {
    Array(values) => {
      let names : Array[String] = []
      for item in values {
        match item {
          String(name) => names.push(name)
          _ => check(false, 422, "REPORT_SPEC_INVALID")
        }
      }
      names
    }
    _ => {
      check(false, 422, "REPORT_SPEC_INVALID")
      []
    }
  }
}

///|
/// Omitted or blank option text inherits the stored value on update; creation
/// keeps the fallback default so new schedules behave exactly as before.
fn report_schedule_effective_text(
  updating : Bool,
  requested : String,
  existing : String,
  fallback : String,
) -> String {
  if !requested.is_empty() {
    requested
  } else if updating && !existing.is_empty() {
    existing
  } else {
    fallback
  }
}

///|
fn report_schedule_effective_int(
  updating : Bool,
  requested_present : Bool,
  requested : Int32,
  existing : Int32,
  fallback : Int32,
) -> Int32 {
  if updating && !requested_present {
    existing
  } else if requested_present {
    requested
  } else {
    fallback
  }
}

///|
/// Resolve the monthly day field: an explicit request must be within 1-28 and
/// an explicit `0` is rejected instead of silently becoming `1`. Legacy stored
/// rows may still carry `day_of_month = 0`; when the field is omitted from an
/// update they keep the historical normalization to the first day.
fn report_schedule_resolve_day_of_month(
  updating : Bool,
  requested_present : Bool,
  requested : Int32,
  existing : Int32,
) -> Int32 raise {
  if requested_present {
    check(requested >= 1 && requested <= 28, 422, "REPORT_SPEC_INVALID")
  }
  let value = report_schedule_effective_int(
    updating,
    requested_present,
    requested,
    existing,
    1,
  )
  if value == 0 {
    1
  } else {
    value
  }
}

///|
fn report_schedule_effective_bool(
  updating : Bool,
  requested_present : Bool,
  requested : Bool,
  existing : Bool,
) -> Bool {
  if updating && !requested_present {
    existing
  } else {
    requested
  }
}

///|
fn report_schedule_effective_recipients(
  updating : Bool,
  requested_present : Bool,
  requested : Array[String],
  existing : Array[String],
) -> Array[String] {
  if updating && !requested_present {
    existing
  } else {
    requested
  }
}

///|
fn report_schedule_effective_anomaly(
  updating : Bool,
  requested_present : Bool,
  requested : Json,
  existing : Json,
) -> Json {
  if updating && !requested_present {
    existing
  } else {
    requested
  }
}

///|
fn report_schedule_effective_spec(
  updating : Bool,
  requested : Json,
  existing : Json,
) -> Json {
  if updating && !(requested is Object(_)) && existing != @json.null {
    get(existing, "spec")
  } else {
    requested
  }
}

///|
/// A schedule relinked to a different saved report adopts that report's frozen
/// spec when the request omits `spec`; keeping the previous schedule's spec
/// would pair the new report/template binding with an unrelated definition.
/// Metadata-only edits that keep the same reference still inherit the stored
/// spec so renaming or toggling never rewrites the frozen definition.
fn report_schedule_update_spec(
  updating : Bool,
  requested : Json,
  existing : Json,
  reportChanged : Bool,
) -> Json {
  if updating && reportChanged && !(requested is Object(_)) {
    @json.null
  } else {
    report_schedule_effective_spec(updating, requested, existing)
  }
}

///|
/// Resolve the frozen spec a schedule save stores: an explicit request spec
/// wins, otherwise a referenced saved report keeps its saved spec snapshot
/// ahead of the template's current spec. Mirrors run preview/create so a
/// template-bound saved report schedule never silently swaps the report's
/// definition for the template's newer one.
fn report_schedule_fallback_spec(
  current : Json,
  saved : Json,
  template : Json,
) -> Json {
  if current is Object(_) {
    return current
  }
  if saved != @json.null {
    let savedSpec = get(saved, "spec")
    if savedSpec is Object(_) {
      return savedSpec
    }
  }
  if template != @json.null {
    let templateSpec = get(template, "spec")
    if templateSpec is Object(_) {
      return templateSpec
    }
  }
  current
}

///|
fn report_schedule_save(a : Json, b : Json, etag : String) -> Json raise {
  console_only(a)
  exact(b, [
    "id", "scheduleId", "name", "kind", "templateId", "reportId", "spec",
    "recipients", "cadence", "hour", "dayOfWeek", "dayOfMonth", "enabled",
    "anomaly",
  ])
  check(report_schedule_can_manage(a), 403, "REPORT_SCHEDULE_FORBIDDEN")
  let requestId = report_schedule_request_text(b, "id")
  let rawId = if !requestId.is_empty() {
    requestId
  } else {
    report_schedule_request_text(b, "scheduleId")
  }
  let updating = !rawId.is_empty()
  let name = report_request_required_text(
    b,
    "name",
    120,
    "REPORT_SPEC_INVALID",
  )
  report_validate_text(name, 120)
  let mut existing : Json = @json.null
  let mut existingTemplateId = ""
  let mut existingReportId = ""
  let mut existingOwner = ""
  if updating {
    check(valid_uuid(rawId), 404, "REPORT_SCHEDULE_NOT_FOUND")
    existing = report_schedule_row(rawId)
    check(
      report_schedule_manage_allowed(a, existing),
      403,
      "REPORT_SCHEDULE_FORBIDDEN",
    )
    existingTemplateId = s(existing, "template_id")
    existingReportId = s(existing, "report_id")
    existingOwner = s(existing, "owner")
  }
  let kind = report_schedule_effective_text(
    updating,
    report_schedule_request_text(b, "kind"),
    if updating { s(existing, "kind") } else { "" },
    "SCHEDULE",
  )
  check(["SCHEDULE", "ANOMALY"].contains(kind), 422, "REPORT_SPEC_INVALID")
  let cadence = report_schedule_effective_text(
    updating,
    report_schedule_request_text(b, "cadence"),
    if updating { s(existing, "cadence") } else { "" },
    "DAILY",
  )
  check(["DAILY", "WEEKLY", "MONTHLY"].contains(cadence), 422, "REPORT_SPEC_INVALID")
  let hasHour = report_schedule_request_has(b, "hour")
  let hour = report_schedule_effective_int(
    updating,
    hasHour,
    if hasHour { report_schedule_request_int(b, "hour") } else { 0 },
    if updating { n(existing, "hour") } else { 0 },
    0,
  )
  let hasDayOfWeek = report_schedule_request_has(b, "dayOfWeek")
  let dayOfWeek = report_schedule_effective_int(
    updating,
    hasDayOfWeek,
    if hasDayOfWeek {
      report_schedule_request_int(b, "dayOfWeek")
    } else {
      0
    },
    if updating { n(existing, "day_of_week") } else { 0 },
    0,
  )
  let hasDayOfMonth = report_schedule_request_has(b, "dayOfMonth")
  let dayOfMonth = report_schedule_resolve_day_of_month(
    updating,
    hasDayOfMonth,
    if hasDayOfMonth {
      report_schedule_request_int(b, "dayOfMonth")
    } else {
      1
    },
    if updating { n(existing, "day_of_month") } else { 1 },
  )
  check(hour >= 0 && hour <= 23 && dayOfWeek >= 0 && dayOfWeek <= 6 &&
    dayOfMonth >= 1 && dayOfMonth <= 28, 422, "REPORT_SPEC_INVALID")
  let hasRecipients = report_schedule_request_has(b, "recipients")
  let recipients = report_schedule_effective_recipients(
    updating,
    hasRecipients,
    if hasRecipients {
      report_schedule_request_recipients(b, "recipients")
    } else {
      []
    },
    if updating { strings(get(existing, "recipients")) } else { [] },
  )
  check(recipients.length() <= 50, 422, "REPORT_SPEC_INVALID")
  check(report_schedule_recipients_unique(recipients), 422, "REPORT_SPEC_INVALID")
  for recipient in recipients {
    check(!recipient.is_empty() && recipient.length() <= 120 &&
      control_free(recipient), 422, "REPORT_SPEC_INVALID")
  }
  // Explicitly supplied recipients must resolve to active console bindings in
  // this department now; partial updates that omit recipients keep the stored
  // list so a departed recipient never blocks renaming or disabling a schedule.
  if hasRecipients && !recipients.is_empty() {
    let bound = report_schedule_active_recipient_subjects(
      s(a, "department"),
      recipients,
    )
    check(
      report_schedule_missing_recipients(recipients, bound).is_empty(),
      422,
      "REPORT_SCHEDULE_RECIPIENT_INVALID",
    )
  }
  let reportId = report_schedule_effective_report_id(
    report_schedule_request_text(b, "reportId"),
    existingReportId,
  )
  // An update that omits `spec` keeps the schedule's own frozen spec while the
  // saved report reference is unchanged. This must happen before the template
  // and saved-report fallbacks: otherwise a metadata-only rename re-resolves to
  // the current template spec, silently rewriting the schedule and resetting
  // every recipient anomaly baseline. Relinking to a different saved report
  // does resolve to that report's frozen spec instead of keeping the old one.
  let reportChanged = updating && reportId != existingReportId
  if report_schedule_request_has(b, "spec") {
    let requestedSpec = get(b, "spec")
    check(
      requestedSpec == @json.null || requestedSpec is Object(_),
      422,
      "REPORT_SPEC_INVALID",
    )
  }
  let mut spec = report_schedule_update_spec(
    updating,
    get(b, "spec"),
    existing,
    reportChanged,
  )
  let mut saved : Json = @json.null
  if !reportId.is_empty() {
    check(valid_uuid(reportId), 404, "REPORT_NOT_FOUND")
    let savedOwner = report_schedule_saved_report_owner(
      reportId,
      existingReportId,
      existingOwner,
      s(a, "subject"),
    )
    saved = db(
      "select to_jsonb(r) from bridge.reports r where r.id=($1::jsonb->>'id')::uuid and r.owner=$1::jsonb->>'owner' and r.department=$1::jsonb->>'department'",
      args={ "id": reportId, "owner": savedOwner, "department": s(a, "department") },
    )
    check(saved != @json.null, 404, "REPORT_NOT_FOUND")
  }
  let savedTemplateId = if saved == @json.null {
    ""
  } else {
    s(saved, "template_id")
  }
  // A schedule created from a saved report inherits that report's template
  // binding; edits keep the schedule's frozen binding, and naming a different
  // template is rejected so a schedule can never silently unbind or attribute
  // its frozen spec to an unrelated template.
  let templateId = report_schedule_template_binding(
    report_schedule_request_text(b, "templateId"),
    existingTemplateId,
    savedTemplateId,
  )
  let hasEnabled = report_schedule_request_has(b, "enabled")
  let enabled = report_schedule_effective_bool(
    updating,
    hasEnabled,
    if hasEnabled { report_schedule_request_bool(b, "enabled") } else { true },
    if updating { flag(existing, "enabled") } else { true },
  )
  let mut templateVersion : Int32 = 0
  let mut templateName = ""
  let mut template : Json = @json.null
  if !templateId.is_empty() {
    template = report_template_view_row(templateId)
  }
  // A saved report's frozen spec takes precedence over the bound template's
  // current spec, matching report preview/create. Resolve it before metadata
  // selection so templateVersion/templateName stay paired with the stored spec.
  spec = report_schedule_fallback_spec(spec, saved, template)
  if !templateId.is_empty() {
    if report_schedule_requires_template_usable(
      updating,
      existing,
      templateId,
      spec,
      enabled,
    ) {
      report_template_require_usable(template, a)
    }
    let (version, name_) = report_schedule_save_template_meta(
      updating,
      existing,
      templateId,
      spec,
      saved,
      template,
    )
    templateVersion = version
    templateName = name_
  }
  check(spec is Object(_), 422, "REPORT_SPEC_INVALID")
  report_validate_spec_shape(spec)
  let context = report_resolve_spec(a, spec)
  let hasAnomaly = report_schedule_request_has(b, "anomaly")
  let requestedAnomaly = if hasAnomaly {
    report_validate_anomaly(get(b, "anomaly"))
  } else {
    @json.null
  }
  let existingAnomaly = if updating {
    report_validate_anomaly(get(existing, "anomaly"))
  } else {
    @json.null
  }
  let anomaly = report_schedule_effective_anomaly(
    updating,
    hasAnomaly,
    requestedAnomaly,
    existingAnomaly,
  )
  if kind == "ANOMALY" {
    check(anomaly != @json.null, 422, "REPORT_SPEC_INVALID")
  }
  if anomaly != @json.null {
    check(report_anomaly_metric_in_spec(anomaly, spec), 422, "REPORT_SPEC_INVALID")
  }
  if enabled {
    check(report_context_schedule_allowed(context), 403, "REPORT_SCHEDULE_DENIED")
  }
  let nextRunAt = report_schedule_next_epoch(
    report_schedule_now_epoch(),
    cadence,
    hour,
    dayOfWeek,
    dayOfMonth,
  ).to_string()
  if rawId.is_empty() {
    let created = db(
      "insert into bridge.report_schedules(name,kind,template_id,template_version,template_name,report_id,spec,owner,department,recipients,cadence,hour,day_of_week,day_of_month,enabled,next_run_at,anomaly,created_by) select $1::jsonb->>'name',$1::jsonb->>'kind',nullif($1::jsonb->>'templateId','')::uuid,($1::jsonb->>'templateVersion')::int,$1::jsonb->>'templateName',nullif($1::jsonb->>'reportId','')::uuid,$1::jsonb->'spec',$1::jsonb->>'owner',$1::jsonb->>'department',$1::jsonb->'recipients',$1::jsonb->>'cadence',($1::jsonb->>'hour')::int,($1::jsonb->>'dayOfWeek')::int,($1::jsonb->>'dayOfMonth')::int,($1::jsonb->>'enabled')::boolean,to_timestamp(($1::jsonb->>'nextRunAt')::double precision),coalesce($1::jsonb->'anomaly','{}'::jsonb),$1::jsonb->>'createdBy' returning to_jsonb(report_schedules)",
      args={
        "name": name,
        "kind": kind,
        "templateId": templateId,
        "templateVersion": templateVersion,
        "templateName": templateName,
        "reportId": reportId,
        "spec": spec,
        "owner": s(a, "subject"),
        "department": s(a, "department"),
        "recipients": Json::array(recipients.map(x => Json::string(x))),
        "cadence": cadence,
        "hour": hour,
        "dayOfWeek": dayOfWeek,
        "dayOfMonth": dayOfMonth,
        "enabled": enabled,
        "nextRunAt": nextRunAt,
        "anomaly": if anomaly == @json.null { Json::empty_object() } else { anomaly },
        "createdBy": s(a, "subject"),
      },
    )
    event(s(a, "subject"), s(created, "id"), "report.schedule.create", details={
      "kind": kind,
      "cadence": cadence,
      "recipients": recipients.length(),
    })
    return report_schedule_public(created)
  }
  let expectedRev = report_schedule_save_expected_rev(etag, n(existing, "rev"))
  let updated = db(
    "update bridge.report_schedules set name=$1::jsonb->>'name',kind=$1::jsonb->>'kind',template_id=nullif($1::jsonb->>'templateId','')::uuid,template_version=($1::jsonb->>'templateVersion')::int,template_name=$1::jsonb->>'templateName',report_id=nullif($1::jsonb->>'reportId','')::uuid,spec=$1::jsonb->'spec',recipients=$1::jsonb->'recipients',cadence=$1::jsonb->>'cadence',hour=($1::jsonb->>'hour')::int,day_of_week=($1::jsonb->>'dayOfWeek')::int,day_of_month=($1::jsonb->>'dayOfMonth')::int,enabled=($1::jsonb->>'enabled')::boolean,next_run_at=case when ($1::jsonb->>'enabled')::boolean then to_timestamp(($1::jsonb->>'nextRunAt')::double precision) else next_run_at end,anomaly=coalesce($1::jsonb->'anomaly','{}'::jsonb),rev=rev+1,updated_at=now() where id=($1::jsonb->>'id')::uuid and rev=($1::jsonb->>'expectedRev')::int returning to_jsonb(report_schedules)",
    args={
      "id": rawId,
      "expectedRev": expectedRev,
      "name": name,
      "kind": kind,
      "templateId": templateId,
      "templateVersion": templateVersion,
      "templateName": templateName,
      "reportId": reportId,
      "spec": spec,
      "recipients": Json::array(recipients.map(x => Json::string(x))),
      "cadence": cadence,
      "hour": hour,
      "dayOfWeek": dayOfWeek,
      "dayOfMonth": dayOfMonth,
      "enabled": enabled,
      "nextRunAt": nextRunAt,
      "anomaly": if anomaly == @json.null { Json::empty_object() } else { anomaly },
    },
  )
  check(updated != @json.null, 412, "REVISION_CHANGED")
  if report_schedule_baseline_reset(existing, kind, templateId, spec, anomaly) {
    ignore(db(
      "delete from bridge.report_schedule_states where schedule_id=($1::jsonb->>'id')::uuid",
      args={ "id": rawId },
    ))
  }
  event(s(a, "subject"), rawId, "report.schedule.update", details={ "kind": kind })
  report_schedule_public(updated)
}

///|
/// Schedule updates require the caller's `If-Match` revision header and must
/// match the stored row. Absent headers fail closed (428) instead of skipping
/// the optimistic lock check, and the update statement re-checks the expected
/// revision so a concurrent writer from another process cannot cause a silent
/// lost update.
fn report_schedule_save_expected_rev(etag : String, existingRev : Int32) -> Int32 raise {
  check(etag != "", 428, "IF_MATCH_REQUIRED")
  check(etag == "\"" + existingRev.to_string() + "\"", 412, "REVISION_CHANGED")
  existingRev
}

///|
/// Deleting a schedule is a destructive write on the same revision as updates:
/// it requires the caller's `If-Match` revision header and only deletes the row
/// while it still carries that revision and the ownership check still holds.
fn report_schedule_delete(a : Json, b : Json, etag : String) -> Json raise {
  console_only(a)
  exact(b, ["id", "scheduleId"])
  let id = report_request_id(b, "id", "scheduleId", "REPORT_SPEC_INVALID")
  check(valid_uuid(id), 404, "REPORT_SCHEDULE_NOT_FOUND")
  let existing = report_schedule_row(id)
  check(
    report_schedule_manage_allowed(a, existing),
    403,
    "REPORT_SCHEDULE_FORBIDDEN",
  )
  let expectedRev = report_write_expected_rev(etag, n(existing, "rev"))
  let deleted = db(
    "delete from bridge.report_schedules where id=($1::jsonb->>'id')::uuid and " +
    report_revision_guard_predicate() +
    " returning to_jsonb(id)",
    args={ "id": id, "expectedRev": expectedRev },
  )
  if deleted == @json.null {
    raise Reject(412, "REVISION_CHANGED")
  }
  event(s(a, "subject"), id, "report.schedule.delete", details={
    "name": s(existing, "name"),
  })
  { "deleted": true, "id": id, "scheduleId": id }
}

///|
/// One scheduler pass. Claiming due schedules, advancing their `next_run_at`
/// and creating every recipient's run (or terminal failure run) all happen in
/// a single transaction: if the Worker crashes mid-pass or a statement fails,
/// PostgreSQL rolls the whole pass back and the schedules stay due for the
/// next tick instead of silently skipping the occurrence. Failure
/// notifications are best-effort and dispatched only after COMMIT so a
/// notification write failure can never poison the scheduling transaction.
fn report_scheduler_tick() -> Unit raise {
  let failureNotifications = arr(transaction(() => {
    let nowEpoch = report_schedule_now_epoch()
    let due = arr(db(
      "select coalesce(jsonb_agg(to_jsonb(s) order by s.next_run_at),'[]') from (select * from bridge.report_schedules where enabled and next_run_at<=now() order by next_run_at limit 10 for update skip locked) s",
    ))
    let pendingFailureNotifications : Array[Json] = []
    for schedule in due {
      let nextEpoch = report_schedule_next_epoch(
        nowEpoch,
        s(schedule, "cadence"),
        n(schedule, "hour"),
        n(schedule, "day_of_week"),
        n(schedule, "day_of_month"),
      )
      ignore(db(
        "update bridge.report_schedules set next_run_at=to_timestamp(($1::jsonb->>'next')::double precision),last_run_at=now(),updated_at=now() where id=($1::jsonb->>'id')::uuid",
        args={ "id": s(schedule, "id"), "next": nextEpoch.to_string() },
      ))
      let scheduleId = s(schedule, "id")
    let scheduleSnapshot = report_schedule_definition_snapshot(schedule)
    let scheduleReportId = report_schedule_report_link(schedule)
    let spec = get(schedule, "spec")
    let recipients = strings(get(schedule, "recipients"))
    if recipients.is_empty() {
      recipients.push(s(schedule, "owner"))
    }
    let templateId = s(schedule, "template_id")
    let mut templateName = ""
    let mut templateVersion = 0
    let mut templateSkip = ""
    let mut templateRow : Json = @json.null
    if !templateId.is_empty() {
      templateName = s(schedule, "template_name")
      templateVersion = n(schedule, "template_version")
      let template = db(
        "select to_jsonb(t) from bridge.report_templates t where t.id=($1::jsonb->>'id')::uuid",
        args={ "id": templateId },
      )
      templateRow = template
      templateSkip = report_schedule_template_skip_reason(template)
      if templateSkip.is_empty() {
        let (version, name_) = report_schedule_run_template_meta(
          templateVersion,
          templateName,
          template,
        )
        templateVersion = version
        templateName = name_
      }
    }
    if !templateSkip.is_empty() {
      event("worker", scheduleId, "report.schedule.skipped", details={
        "scheduleId": scheduleId,
        "reason": templateSkip,
        "templateId": templateId,
      })
      continue
    }
    for recipient in recipients {
      let bound = try {
        actor("subject", recipient, department=s(schedule, "department"))
      } catch {
        Reject(401, _) => @json.null
        e => raise e
      }
      if bound == @json.null {
        event("worker", scheduleId, "report.schedule.skipped", details={
          "scheduleId": scheduleId,
          "recipient": recipient,
          "reason": "BINDING_MISSING",
        })
        continue
      }
      if !report_subscription_enabled(scheduleId, s(bound, "id")) {
        event("worker", scheduleId, "report.schedule.skipped", details={
          "scheduleId": scheduleId,
          "recipient": recipient,
          "reason": "UNSUBSCRIBED",
        })
        continue
      }
      if !templateId.is_empty() {
        let recipientSkip = report_schedule_template_recipient_skip_reason(
          templateRow,
          bound,
        )
        if !recipientSkip.is_empty() {
          event("worker", scheduleId, "report.schedule.skipped", details={
            "scheduleId": scheduleId,
            "recipient": recipient,
            "reason": recipientSkip,
            "templateId": templateId,
          })
          continue
        }
      }
      try {
        let runResult = report_queue_run(
          bound,
          spec,
          question="定时报表：" + s(schedule, "name"),
          template_id=templateId,
          template_version=templateVersion,
          template_name=templateName,
          report_link=scheduleReportId,
          schedule_id=scheduleId,
          schedule_snapshot=scheduleSnapshot,
          trigger="SCHEDULE",
        )
        event("worker", scheduleId, "report.schedule.triggered", details={
          "recipient": recipient,
          "runId": s(runResult, "runId"),
          "kind": s(schedule, "kind"),
        })
        report_saved_last_run_link(
          scheduleReportId,
          bound,
          s(runResult, "runId"),
        )
      } catch {
        Reject(status, code) => {
          let terminal = report_terminal_run(
            bound,
            report_safe_error_state(status, code),
            code,
            report_error_message_for(code),
            question="定时报表：" + s(schedule, "name"),
            spec~,
            templateId=templateId,
            templateVersion=templateVersion,
            templateName=templateName,
            report_id=scheduleReportId,
            trigger="SCHEDULE",
            schedule_id=scheduleId,
            schedule_snapshot=scheduleSnapshot,
          )
          event("worker", scheduleId, "report.schedule.denied", details={
            "recipient": recipient,
            "runId": s(terminal, "runId"),
            "error": code,
          })
          report_saved_last_run_link(
            scheduleReportId,
            bound,
            s(terminal, "runId"),
          )
          pendingFailureNotifications.push({
            "runId": s(terminal, "runId"),
            "scheduleId": scheduleId,
            "errorCode": code,
          })
        }
        e => raise e
      }
    }
  }
    Json::array(pendingFailureNotifications)
  }))
  for notification in failureNotifications {
    report_schedule_notify_failure(
      s(notification, "runId"),
      s(notification, "scheduleId"),
      s(notification, "errorCode"),
    )
  }
}

///|
fn report_anomaly_triggered(comparator : String, value : Double, threshold : Double, previous : Double) -> Bool {
  match comparator {
    "ABOVE" => value > threshold
    "BELOW" => value < threshold
    "CHANGE_PCT_ABOVE" => previous != 0.0 &&
      ((value - previous) / (if previous < 0.0 { -previous } else { previous }) * 100.0) > threshold
    "CHANGE_PCT_BELOW" => previous != 0.0 &&
      ((value - previous) / (if previous < 0.0 { -previous } else { previous }) * 100.0) < threshold
    _ => false
  }
}

///|
/// Anomaly side effects (detected/alert/notification events, in-app
/// notification and the recipient baseline) commit atomically in one
/// transaction. Locking the schedule row serializes run completions for the
/// same schedule, and a mid-way write failure rolls back every earlier write
/// instead of persisting an alert with a stale baseline or a baseline update
/// without its alert.
fn report_schedule_after_run(runId : String, scheduleId : String, result : Json) -> Unit raise {
  ignore(transaction(() => {
    let schedule = db(
      "select to_jsonb(s) from bridge.report_schedules s where s.id=($1::jsonb->>'id')::uuid for update",
      args={ "id": scheduleId },
    )
    if schedule == @json.null {
      return @json.null
    }
    let run_ = db(
      "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'run')::uuid and r.schedule_id=($1::jsonb->>'schedule')::uuid and r.department=($1::jsonb->>'department')",
      args={
        "run": runId,
        "schedule": scheduleId,
        "department": s(schedule, "department"),
      },
    )
    if run_ == @json.null {
      return @json.null
    }
    let snapshot = report_run_schedule_snapshot(run_)
    if !report_schedule_snapshot_matches(snapshot, schedule) {
      // The schedule definition changed while this run was in flight (save
      // already cleared baselines). Do not apply the old definition's alert,
      // notification or baseline to the new rule; the run itself stays done.
      event("worker", scheduleId, "report.schedule.skipped", details={
        "scheduleId": scheduleId,
        "runId": runId,
        "reason": "DEFINITION_CHANGED",
      })
      return @json.null
    }
    let definition = report_schedule_effective_definition(run_, schedule)
    if s(definition, "kind") == "SCHEDULE" {
      report_notification_create(scheduleId, runId, "SCHEDULE", "定时报表已生成", s(definition, "name") + " 已按您的当前权限生成，可打开报表中心查看。", { "scheduleId": scheduleId, "runId": runId })
      return @json.null
    }
    if s(definition, "kind") != "ANOMALY" {
      return @json.null
    }
    let anomaly = get(definition, "anomaly")
    if !(anomaly is Object(_)) {
      return @json.null
    }
    let metric = s(anomaly, "metric")
    let kpi = get(get(result, "kpi"), metric)
    if kpi == @json.null {
      return @json.null
    }
    let binding = s(run_, "binding")
    if !valid_uuid(binding) {
      return @json.null
    }
    let recipient = s(run_, "requested_by")
    let previousRaw = str(db(
      "select to_jsonb(coalesce((select last_state from bridge.report_schedule_states where schedule_id=($1::jsonb->>'schedule')::uuid and binding=($1::jsonb->>'binding')::uuid),''))",
      args={ "schedule": scheduleId, "binding": binding },
    ))
    let value = report_json_double(get(kpi, "value"))
    let threshold = report_json_double(get(anomaly, "threshold"))
    let comparator = s(anomaly, "comparator")
    let previous = report_parse_double(previousRaw)
    let triggered = report_anomaly_triggered(comparator, value, threshold, previous)
    let severity = if s(anomaly, "severity").is_empty() { "warning" } else { s(anomaly, "severity") }
    if triggered {
      let message = s(definition, "name") + " 检测到异常：" + s(kpi, "label") +
        " 当前值 " + report_format_number(value, if s(kpi, "currency").is_empty() { 0 } else { 2 }) +
        s(kpi, "unit") + "，触发规则 " + comparator
      let details : Json = {
        "scheduleId": scheduleId, "runId": runId, "metric": metric,
        "recipient": recipient, "value": @json.to_json(value),
        "threshold": get(anomaly, "threshold"),
        "comparator": comparator, "severity": severity, "message": message,
      }
      event("worker", runId, "report.anomaly.detected", details=details)
      event("worker", scheduleId, "report.anomaly.alert", details=details)
      report_notification_create(scheduleId, runId, "ANOMALY", "发现报表异常", message, details)
    }
    ignore(db(
      "insert into bridge.report_schedule_states(schedule_id,binding,recipient,department,last_state,updated_at) values(($1::jsonb->>'schedule')::uuid,($1::jsonb->>'binding')::uuid,$1::jsonb->>'recipient',$1::jsonb->>'department',$1::jsonb->>'value',now()) on conflict(schedule_id,binding) do update set recipient=excluded.recipient,department=excluded.department,last_state=excluded.last_state,updated_at=now()",
      args={
        "schedule": scheduleId,
        "binding": binding,
        "recipient": recipient,
        "department": s(run_, "department"),
        "value": report_format_number(value, 6),
      },
    ))
    @json.null
  }))
}

///|
/// Freezes the definition that created a scheduled run so late completion or
/// failure side effects keep the original kind, name, template binding, spec
/// and anomaly rule even if the schedule is edited while the run is in flight.
fn report_schedule_definition_snapshot(schedule : Json) -> Json {
  {
    "kind": s(schedule, "kind"),
    "name": s(schedule, "name"),
    "templateId": s(schedule, "template_id"),
    "spec": get(schedule, "spec"),
    "anomaly": get(schedule, "anomaly"),
  }
}

///|
fn report_run_schedule_snapshot(run_ : Json) -> Json {
  let snapshot = get(run_, "schedule_snapshot")
  if snapshot is Object(_) && !obj(snapshot).is_empty() {
    snapshot
  } else {
    @json.null
  }
}

///|
/// A run snapshot matches the current schedule when every baseline-relevant
/// field is unchanged; metadata-only edits (name/recipients/cadence/enabled)
/// preserve existing baselines and side effects. Legacy runs without a
/// snapshot fall back to the current schedule definition.
fn report_schedule_snapshot_matches(
  snapshot : Json,
  schedule : Json,
) -> Bool {
  if snapshot == @json.null {
    return true
  }
  s(snapshot, "kind") == s(schedule, "kind") &&
  s(snapshot, "templateId") == s(schedule, "template_id") &&
  get(snapshot, "spec") == get(schedule, "spec") &&
  report_schedule_same_anomaly(
    get(snapshot, "anomaly"),
    get(schedule, "anomaly"),
  )
}

///|
fn report_schedule_effective_definition(run_ : Json, schedule : Json) -> Json {
  let snapshot = report_run_schedule_snapshot(run_)
  if snapshot != @json.null {
    snapshot
  } else {
    report_schedule_definition_snapshot(schedule)
  }
}

///|
/// Scheduled report wall-clock times use the same business timezone as report
/// date variables (Asia/Shanghai, fixed UTC+8 without DST).
const REPORT_SCHEDULE_TZ_OFFSET_SECONDS : Int64 = 28800L

///|
const REPORT_SCHEDULE_DAY_SECONDS : Int64 = 86400L

///|
fn report_schedule_floor_div(value : Int64, divisor : Int64) -> Int64 {
  let quotient = value / divisor
  let remainder = value % divisor
  if remainder != 0L && ((remainder < 0L) != (divisor < 0L)) {
    quotient - 1L
  } else {
    quotient
  }
}

///|
/// Days since 1970-01-01 for a proleptic Gregorian calendar date.
fn report_schedule_days_from_civil(
  year : Int64,
  month : Int32,
  day : Int32,
) -> Int64 {
  let adjustedYear = if month <= 2 { year - 1L } else { year }
  let era = report_schedule_floor_div(adjustedYear, 400L)
  let yearOfEra = adjustedYear - era * 400L
  let adjustedMonth = if month > 2 { month - 3 } else { month + 9 }
  let dayOfYear = (153 * adjustedMonth + 2) / 5 + day - 1
  let dayOfEra = yearOfEra * 365L + yearOfEra / 4L - yearOfEra / 100L +
    dayOfYear.to_int64()
  era * 146097L + dayOfEra - 719468L
}

///|
/// Proleptic Gregorian calendar date for days since 1970-01-01.
fn report_schedule_civil_from_days(days : Int64) -> (Int64, Int32, Int32) {
  let shifted = days + 719468L
  let era = report_schedule_floor_div(shifted, 146097L)
  let dayOfEra = shifted - era * 146097L
  let yearOfEra = (dayOfEra - dayOfEra / 1460L + dayOfEra / 36524L -
    dayOfEra / 146096L) / 365L
  let year = yearOfEra + era * 400L
  let dayOfYear = dayOfEra - (365L * yearOfEra + yearOfEra / 4L - yearOfEra / 100L)
  let monthPrime = (5L * dayOfYear + 2L) / 153L
  let day = dayOfYear - (153L * monthPrime + 2L) / 5L + 1L
  let month = monthPrime + (if monthPrime < 10L { 3L } else { -9L })
  let calendarYear = if month <= 2L { year + 1L } else { year }
  (calendarYear, month.to_int(), day.to_int())
}

///|
/// Next scheduled run epoch (seconds) strictly after `nowEpoch`, aligned to the
/// configured hourly/daily/weekly/monthly cadence in Asia/Shanghai time and to
/// the stored hour, day-of-week (0=Sunday) or day-of-month (1-28).
fn report_schedule_next_epoch(
  nowEpoch : Int64,
  cadence : String,
  hour : Int32,
  dayOfWeek : Int32,
  dayOfMonth : Int32,
) -> Int64 {
  let safeHour = if hour < 0 { 0 } else if hour > 23 { 23 } else { hour }
  let targetSecond = safeHour.to_int64() * 3600L
  let localNow = nowEpoch + REPORT_SCHEDULE_TZ_OFFSET_SECONDS
  let localDay = report_schedule_floor_div(localNow, REPORT_SCHEDULE_DAY_SECONDS)
  let secondOfDay = localNow - localDay * REPORT_SCHEDULE_DAY_SECONDS
  let nextLocal = match cadence {
    "WEEKLY" => {
      let targetDow = ((dayOfWeek % 7) + 7) % 7
      let weekday = ((localDay + 4L) % 7L + 7L) % 7L
      let mut delta = (targetDow.to_int64() - weekday + 7L) % 7L
      if delta == 0L && secondOfDay >= targetSecond {
        delta = 7L
      }
      (localDay + delta) * REPORT_SCHEDULE_DAY_SECONDS + targetSecond
    }
    "MONTHLY" => {
      let safeDay = if dayOfMonth < 1 {
        1
      } else if dayOfMonth > 28 {
        28
      } else {
        dayOfMonth
      }
      let (year, month, _) = report_schedule_civil_from_days(localDay)
      let mut candidateDay = report_schedule_days_from_civil(year, month, safeDay)
      let mut candidate = candidateDay * REPORT_SCHEDULE_DAY_SECONDS + targetSecond
      if candidate <= localNow {
        let nextMonth = if month == 12 { 1 } else { month + 1 }
        let nextYear = if month == 12 { year + 1L } else { year }
        candidateDay = report_schedule_days_from_civil(nextYear, nextMonth, safeDay)
        candidate = candidateDay * REPORT_SCHEDULE_DAY_SECONDS + targetSecond
      }
      candidate
    }
    _ => {
      let day = if secondOfDay >= targetSecond { localDay + 1L } else { localDay }
      day * REPORT_SCHEDULE_DAY_SECONDS + targetSecond
    }
  }
  nextLocal - REPORT_SCHEDULE_TZ_OFFSET_SECONDS
}

///|
fn report_schedule_now_epoch() -> Int64 raise {
  let row_ = db("select jsonb_build_object('epoch',extract(epoch from now()))")
  match get(row_, "epoch") {
    Number(value, ..) => value.to_int64()
    _ => 0L
  }
}
