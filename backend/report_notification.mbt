///| Report notification persistence and recipient-owned subscription controls.

///|
fn report_notification_create(scheduleId : String, runId : String, kind : String, title : String, content : String, payload : Json) -> Unit raise {
  let run_ = db("select to_jsonb(r) from bridge.report_runs r where r.id=($1::jsonb->>'id')::uuid", args={ "id": runId })
  check(run_ != @json.null, 404, "REPORT_RUN_NOT_FOUND")
  ignore(db(
    "insert into bridge.report_notifications(schedule_id,run_id,recipient,binding,department,kind,title,content,payload) select ($1::jsonb->>'schedule')::uuid,($1::jsonb->>'run')::uuid,$1::jsonb->>'recipient',($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->>'kind',$1::jsonb->>'title',$1::jsonb->>'content',$1::jsonb->'payload' on conflict(run_id,recipient,kind) do nothing",
    args={
      "schedule": scheduleId, "run": runId, "recipient": s(run_, "requested_by"),
      "binding": s(run_, "binding"), "department": s(run_, "department"),
      "kind": kind, "title": title, "content": content, "payload": payload,
    },
  ))
  event("worker", runId, "report.notification.created", details={ "scheduleId": scheduleId, "kind": kind, "recipient": s(run_, "requested_by") })
}

///|
fn report_notification_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_map(query)
  let page = report_query_int(params, "page", 1)
  let pageSize = if report_query_int(params, "pageSize", 20) > 50 { 50 } else { report_query_int(params, "pageSize", 20) }
  let status = params.get("status").unwrap_or("")
  let args : Json = {
    "binding": s(a, "id"), "department": s(a, "department"), "status": status,
    "pageSize": pageSize, "offset": (page - 1) * pageSize,
  }
  let predicate = "n.binding=($1::jsonb->>'binding')::uuid and n.department=$1::jsonb->>'department' and ($1::jsonb->>'status'='' or n.status=$1::jsonb->>'status')"
  let rows = arr(db(
    "select coalesce(jsonb_agg(jsonb_build_object('id',n.id,'notificationId',n.id,'scheduleId',n.schedule_id,'scheduleName',s.name,'runId',n.run_id,'kind',n.kind,'title',n.title,'content',n.content,'payload',n.payload,'status',n.status,'createdAt',n.created_at,'readAt',n.read_at,'subscribed',coalesce(o.enabled,true)) order by n.created_at desc),'[]') from (select * from bridge.report_notifications n where " + predicate + " order by created_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int)n left join bridge.report_schedules s on s.id=n.schedule_id left join bridge.report_subscription_overrides o on o.schedule_id=n.schedule_id and o.binding=n.binding",
    args=args,
  ))
  let total = n(db("select jsonb_build_object('count',count(*)) from bridge.report_notifications n where " + predicate, args=args), "count")
  let unread = n(db("select jsonb_build_object('count',count(*)) from bridge.report_notifications n where n.binding=($1::jsonb->>'binding')::uuid and n.department=$1::jsonb->>'department' and n.status='UNREAD'", args=args), "count")
  join(report_page_envelope(rows, total, page, pageSize, "notifications"), { "unread": unread })
}

///|
fn report_notification_read(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["id", "notificationId"])
  let id = if s(b, "id").is_empty() { s(b, "notificationId") } else { s(b, "id") }
  check(valid_uuid(id), 404, "REPORT_NOTIFICATION_NOT_FOUND")
  ignore(db(
    "update bridge.report_notifications set status='READ',read_at=coalesce(read_at,now()) where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department'",
    args={ "id": id, "binding": s(a, "id"), "department": s(a, "department") },
  ))
  check(db("select to_jsonb(exists(select 1 from bridge.report_notifications where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department'))", args={ "id": id, "binding": s(a, "id"), "department": s(a, "department") }) == Json::boolean(true), 404, "REPORT_NOTIFICATION_NOT_FOUND")
  { "read": true, "notificationId": id }
}

///|
fn report_notification_subscription(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["scheduleId", "enabled"])
  let scheduleId = required(b, "scheduleId")
  check(valid_uuid(scheduleId), 404, "REPORT_SCHEDULE_NOT_FOUND")
  let enabled = flag(b, "enabled")
  let schedule = db("select to_jsonb(s) from bridge.report_schedules s where s.id=($1::jsonb->>'id')::uuid and s.department=$1::jsonb->>'department'", args={ "id": scheduleId, "department": s(a, "department") })
  check(schedule != @json.null, 404, "REPORT_SCHEDULE_NOT_FOUND")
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
