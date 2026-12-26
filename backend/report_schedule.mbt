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
/// a newer template version. Schedules created before the snapshot columns
/// (version 0) fall back to the current active template metadata.
fn report_schedule_run_template_meta(
  storedVersion : Int32,
  storedName : String,
  template : Json,
) -> (Int32, String) {
  if template == @json.null || storedVersion > 0 {
    (storedVersion, storedName)
  } else {
    (n(template, "version"), s(template, "name"))
  }
}

///|
fn report_validate_anomaly(input : Json) -> Json raise {
  if input == @json.null || !(input is Object(_)) || obj(input).is_empty() {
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
fn report_schedule_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_map(query)
  let page = report_query_int(params, "page", 1)
  let pageSize = if report_query_int(params, "pageSize", 20) > 50 { 50 } else { report_query_int(params, "pageSize", 20) }
  let manager = report_schedule_can_manage(a)
  let args : Json = {
    "department": s(a, "department"), "subject": s(a, "subject"),
    "manager": manager, "pageSize": pageSize, "offset": (page - 1) * pageSize,
  }
  let predicate = "department=$1::jsonb->>'department' and (owner=$1::jsonb->>'subject' or ($1::jsonb->>'manager')::boolean)"
  let rows = arr(db(
    "select coalesce(jsonb_agg(to_jsonb(s) || jsonb_build_object('last_state',coalesce(st.last_state,'')) order by s.updated_at desc),'[]') from (select * from bridge.report_schedules where " + predicate + " order by updated_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int)s left join bridge.report_schedule_states st on st.schedule_id=s.id and st.binding=($1::jsonb->>'binding')::uuid",
    args=join(args, { "binding": s(a, "id") }),
  ))
  let total = n(db("select jsonb_build_object('count',count(*)) from bridge.report_schedules where " + predicate, args=args), "count")
  let items = rows.map(report_schedule_public)
  report_page_envelope(items, total, page, pageSize, "schedules")
}

///|
fn report_schedule_save(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, [
    "id", "scheduleId", "name", "kind", "templateId", "reportId", "spec",
    "recipients", "cadence", "hour", "dayOfWeek", "dayOfMonth", "enabled",
    "anomaly",
  ])
  check(report_schedule_can_manage(a), 403, "REPORT_SCHEDULE_FORBIDDEN")
  let rawId = if !s(b, "id").is_empty() { s(b, "id") } else { s(b, "scheduleId") }
  let name = required(b, "name", limit=120)
  report_validate_text(name, 120)
  let kind = if s(b, "kind").is_empty() { "SCHEDULE" } else { s(b, "kind") }
  check(["SCHEDULE", "ANOMALY"].contains(kind), 422, "REPORT_SPEC_INVALID")
  let cadence = if s(b, "cadence").is_empty() { "DAILY" } else { s(b, "cadence") }
  check(["DAILY", "WEEKLY", "MONTHLY"].contains(cadence), 422, "REPORT_SPEC_INVALID")
  let hour = n(b, "hour")
  let dayOfWeek = n(b, "dayOfWeek")
  let dayOfMonth = if n(b, "dayOfMonth") == 0 { 1 } else { n(b, "dayOfMonth") }
  check(hour >= 0 && hour <= 23 && dayOfWeek >= 0 && dayOfWeek <= 6 &&
    dayOfMonth >= 1 && dayOfMonth <= 28, 422, "REPORT_SPEC_INVALID")
  let recipients = strings(get(b, "recipients"))
  check(recipients.length() <= 50, 422, "REPORT_SPEC_INVALID")
  for recipient in recipients {
    check(!recipient.is_empty() && recipient.length() <= 120 &&
      control_free(recipient), 422, "REPORT_SPEC_INVALID")
  }
  let reportId = s(b, "reportId")
  let mut spec = get(b, "spec")
  let mut saved : Json = @json.null
  if !reportId.is_empty() {
    saved = db(
      "select to_jsonb(r) from bridge.reports r where r.id=($1::jsonb->>'id')::uuid and r.owner=$1::jsonb->>'owner' and r.department=$1::jsonb->>'department'",
      args={ "id": reportId, "owner": s(a, "subject"), "department": s(a, "department") },
    )
    check(saved != @json.null, 404, "REPORT_NOT_FOUND")
  }
  let savedTemplateId = if saved == @json.null {
    ""
  } else {
    s(saved, "template_id")
  }
  // A schedule created from a saved report inherits that report's template
  // binding; naming a different template is rejected so the schedule cannot
  // attribute its frozen spec to an unrelated template.
  let templateId = report_saved_template_binding(s(b, "templateId"), savedTemplateId)
  let mut templateVersion : Int32 = 0
  let mut templateName = ""
  if !templateId.is_empty() {
    let template = report_template_view_row(templateId)
    report_template_require_usable(template, a)
    templateVersion = n(template, "version")
    templateName = s(template, "name")
    if !(spec is Object(_)) {
      spec = get(template, "spec")
    }
  }
  if saved != @json.null {
    if !(spec is Object(_)) {
      spec = get(saved, "spec")
    }
  }
  check(spec is Object(_), 422, "REPORT_SPEC_INVALID")
  report_validate_spec_shape(spec)
  let context = report_resolve_spec(a, spec)
  let anomaly = report_validate_anomaly(get(b, "anomaly"))
  if kind == "ANOMALY" {
    check(anomaly != @json.null, 422, "REPORT_SPEC_INVALID")
  }
  let enabled = get(b, "enabled") != Json::boolean(false)
  if enabled {
    check(report_context_schedule_allowed(context), 403, "REPORT_SCHEDULE_DENIED")
  }
  let interval = match cadence {
    "DAILY" => "1 day"
    "WEEKLY" => "7 days"
    _ => "1 month"
  }
  if rawId.is_empty() {
    let created = db(
      "insert into bridge.report_schedules(name,kind,template_id,template_version,template_name,report_id,spec,owner,department,recipients,cadence,hour,day_of_week,day_of_month,enabled,next_run_at,anomaly,created_by) select $1::jsonb->>'name',$1::jsonb->>'kind',nullif($1::jsonb->>'templateId','')::uuid,($1::jsonb->>'templateVersion')::int,$1::jsonb->>'templateName',nullif($1::jsonb->>'reportId','')::uuid,$1::jsonb->'spec',$1::jsonb->>'owner',$1::jsonb->>'department',$1::jsonb->'recipients',$1::jsonb->>'cadence',($1::jsonb->>'hour')::int,($1::jsonb->>'dayOfWeek')::int,($1::jsonb->>'dayOfMonth')::int,($1::jsonb->>'enabled')::boolean,now()+($1::jsonb->>'interval')::interval,coalesce($1::jsonb->'anomaly','{}'::jsonb),$1::jsonb->>'createdBy' returning to_jsonb(report_schedules)",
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
        "interval": interval,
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
  let existing = report_schedule_row(rawId)
  check(
    s(existing, "department") == s(a, "department") &&
    (s(existing, "owner") == s(a, "subject") || report_schedule_can_manage(a)),
    403,
    "REPORT_SCHEDULE_FORBIDDEN",
  )
  let updated = db(
    "update bridge.report_schedules set name=$1::jsonb->>'name',kind=$1::jsonb->>'kind',template_id=nullif($1::jsonb->>'templateId','')::uuid,template_version=($1::jsonb->>'templateVersion')::int,template_name=$1::jsonb->>'templateName',report_id=nullif($1::jsonb->>'reportId','')::uuid,spec=$1::jsonb->'spec',recipients=$1::jsonb->'recipients',cadence=$1::jsonb->>'cadence',hour=($1::jsonb->>'hour')::int,day_of_week=($1::jsonb->>'dayOfWeek')::int,day_of_month=($1::jsonb->>'dayOfMonth')::int,enabled=($1::jsonb->>'enabled')::boolean,next_run_at=case when ($1::jsonb->>'enabled')::boolean then now()+($1::jsonb->>'interval')::interval else next_run_at end,anomaly=coalesce($1::jsonb->'anomaly','{}'::jsonb),rev=rev+1,updated_at=now() where id=($1::jsonb->>'id')::uuid returning to_jsonb(report_schedules)",
    args={
      "id": rawId,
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
      "interval": interval,
      "anomaly": if anomaly == @json.null { Json::empty_object() } else { anomaly },
    },
  )
  ignore(db(
    "delete from bridge.report_schedule_states where schedule_id=($1::jsonb->>'id')::uuid",
    args={ "id": rawId },
  ))
  event(s(a, "subject"), rawId, "report.schedule.update", details={ "kind": kind })
  report_schedule_public(updated)
}

///|
fn report_schedule_delete(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["id", "scheduleId"])
  let id = if !s(b, "id").is_empty() { s(b, "id") } else { s(b, "scheduleId") }
  check(valid_uuid(id), 404, "REPORT_SCHEDULE_NOT_FOUND")
  let existing = report_schedule_row(id)
  check(
    s(existing, "department") == s(a, "department") &&
    (s(existing, "owner") == s(a, "subject") || report_schedule_can_manage(a)),
    403,
    "REPORT_SCHEDULE_FORBIDDEN",
  )
  ignore(db("delete from bridge.report_schedules where id=($1::jsonb->>'id')::uuid", args={ "id": id }))
  event(s(a, "subject"), id, "report.schedule.delete", details={ "name": s(existing, "name") })
  { "deleted": true, "id": id, "scheduleId": id }
}

///|
fn report_scheduler_tick() -> Unit raise {
  let dueRow = db(
    "with due as (select id from bridge.report_schedules where enabled and next_run_at<=now() order by next_run_at limit 10 for update skip locked), updated as (update bridge.report_schedules s set next_run_at=now()+make_interval(days=>case s.cadence when 'WEEKLY' then 7 when 'MONTHLY' then 30 else 1 end),last_run_at=now(),updated_at=now() where s.id in (select id from due) returning s.*) select coalesce(jsonb_agg(to_jsonb(u) order by u.next_run_at),'[]') from updated u",
  )
  let due = arr(dueRow)
  for schedule in due {
    let scheduleId = s(schedule, "id")
    let spec = get(schedule, "spec")
    let recipients = strings(get(schedule, "recipients"))
    if recipients.is_empty() {
      recipients.push(s(schedule, "owner"))
    }
    let templateId = s(schedule, "template_id")
    let mut templateName = s(schedule, "template_name")
    let mut templateVersion = n(schedule, "template_version")
    let mut templateSkip = ""
    let mut templateRow : Json = @json.null
    if !templateId.is_empty() {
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
        "reason": templateSkip,
        "templateId": templateId,
      })
      continue
    }
    for recipient in recipients {
      let bound = try {
        actor("subject", recipient, department=s(schedule, "department"))
      } catch {
        _ => @json.null
      }
      if bound == @json.null {
        event("worker", scheduleId, "report.schedule.skipped", details={
          "recipient": recipient,
          "reason": "BINDING_MISSING",
        })
        continue
      }
      if !report_subscription_enabled(scheduleId, s(bound, "id")) {
        event("worker", scheduleId, "report.schedule.skipped", details={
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
          schedule_id=scheduleId,
          trigger="SCHEDULE",
        )
        event("worker", scheduleId, "report.schedule.triggered", details={
          "recipient": recipient,
          "runId": s(runResult, "runId"),
          "kind": s(schedule, "kind"),
        })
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
          )
          event("worker", scheduleId, "report.schedule.denied", details={
            "recipient": recipient,
            "runId": s(terminal, "runId"),
            "error": code,
          })
        }
        _ => {
          event("worker", scheduleId, "report.schedule.failed", details={
            "recipient": recipient,
            "error": "INTERNAL",
          })
        }
      }
    }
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
fn report_schedule_after_run(runId : String, scheduleId : String, result : Json) -> Unit raise {
  let schedule = db(
    "select to_jsonb(s) from bridge.report_schedules s where s.id=($1::jsonb->>'id')::uuid",
    args={ "id": scheduleId },
  )
  if schedule == @json.null { return }
  if s(schedule, "kind") == "SCHEDULE" {
    report_notification_create(scheduleId, runId, "SCHEDULE", "定时报表已生成", s(schedule, "name") + " 已按您的当前权限生成，可打开报表中心查看。", { "scheduleId": scheduleId, "runId": runId })
    return
  }
  if s(schedule, "kind") != "ANOMALY" { return }
  let anomaly = get(schedule, "anomaly")
  if !(anomaly is Object(_)) { return }
  let metric = s(anomaly, "metric")
  let kpi = get(get(result, "kpi"), metric)
  if kpi == @json.null { return }
  let run_ = db(
    "select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'run')::uuid and r.schedule_id=($1::jsonb->>'schedule')::uuid and r.department=($1::jsonb->>'department')",
    args={
      "run": runId,
      "schedule": scheduleId,
      "department": s(schedule, "department"),
    },
  )
  if run_ == @json.null { return }
  let binding = s(run_, "binding")
  if !valid_uuid(binding) { return }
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
    let message = s(schedule, "name") + " 检测到异常：" + s(kpi, "label") +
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
}
