///| Report quality and usage metrics for administrators.

///|
fn report_metrics_view(a : Json) -> Json raise {
  console_only(a)
  check(system_admin(a) || allowed(a, "catalog") || allowed(a, "org.manage"), 403, "REPORT_FORBIDDEN")
  let summary = db(
    "with stats as (select count(*) as total,count(*) filter(where state='COMPLETED') as completed,count(*) filter(where state='PARTIAL') as partial,count(*) filter(where state='FAILED') as failed,count(*) filter(where state='PERMISSION_DENIED') as denied,coalesce(avg(extract(epoch from (completed_at-created_at))) filter(where completed_at is not null),0) as avg_seconds,coalesce(percentile_cont(0.95) within group(order by extract(epoch from (completed_at-created_at))) filter(where completed_at is not null),0) as p95_seconds from bridge.report_runs where department=$1::jsonb->>'department') select to_jsonb(stats) from stats",
    args={ "department": s(a, "department") },
  )
  let templates = db(
    "select jsonb_build_object('active',count(*) filter(where status='ACTIVE'),'total',count(*),'uses',(select count(*) from bridge.report_runs where department=$1::jsonb->>'department')) from bridge.report_templates where department in ($1::jsonb->>'department','')",
    args={ "department": s(a, "department") },
  )
  let exports = n(db("select jsonb_build_object('count',count(*)) from bridge.report_exports where department=$1::jsonb->>'department'", args={ "department": s(a, "department") }), "count")
  let schedules = n(db("select jsonb_build_object('count',count(*)) from bridge.report_schedules where department=$1::jsonb->>'department' and enabled", args={ "department": s(a, "department") }), "count")
  let unread = n(db("select jsonb_build_object('count',count(*)) from bridge.report_notifications where " + report_metrics_unread_predicate(), args={ "binding": s(a, "id"), "department": s(a, "department") }), "count")
  let total = n(summary, "total")
  let completed = n(summary, "completed")
  {
    "totalRuns": total,
    "completedRuns": completed,
    "partialRuns": n(summary, "partial"),
    "failedRuns": n(summary, "failed"),
    "permissionDeniedRuns": n(summary, "denied"),
    "successRate": if total == 0 { 0 } else { completed * 100 / total },
    "averageSeconds": report_json_double(get(summary, "avg_seconds")),
    "p95Seconds": report_json_double(get(summary, "p95_seconds")),
    "activeTemplates": n(templates, "active"),
    "totalTemplates": n(templates, "total"),
    "templateUses": n(templates, "uses"),
    "exports": exports,
    "activeSchedules": schedules,
    "unreadNotifications": unread,
  }
}

///|
/// A caller's unread notification metric only counts notifications addressed
/// to their own binding in the current department, never other users' unread
/// items in the same department.
fn report_metrics_unread_predicate() -> String {
  "binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' and status='UNREAD'"
}
