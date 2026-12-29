///| Report quality and usage metrics for administrators.

///|
/// Run-quality metrics aggregate by effective run state instead of the stored
/// column: a COMPLETED/PARTIAL run whose latest dataset expired is counted as
/// EXPIRED, matching the run list and detail view. Without this, the summary
/// changes on its own when the maintenance sweep persists the expiry
/// transition, because expired runs suddenly stop being counted as completed.
fn report_metrics_scored_prefix_sql() -> String {
  "with scored as (select r.*," +
  report_run_effective_state_sql() +
  " as effective_state from bridge.report_runs r where r.department=$1::jsonb->>'department'),stats as (select count(*) as total,count(*) filter(where effective_state='COMPLETED') as completed,count(*) filter(where effective_state='PARTIAL') as partial,count(*) filter(where effective_state='EXPIRED') as expired,count(*) filter(where effective_state='FAILED') as failed,count(*) filter(where effective_state='PERMISSION_DENIED') as denied,coalesce(avg(extract(epoch from (completed_at-created_at))) filter(where completed_at is not null),0) as avg_seconds,coalesce(percentile_cont(0.95) within group(order by extract(epoch from (completed_at-created_at))) filter(where completed_at is not null),0) as p95_seconds from scored)"
}

///|
pub fn report_metrics_summary_sql() -> String {
  report_metrics_scored_prefix_sql() + " select to_jsonb(stats) from stats"
}

///|
/// One statement returns the run quality summary, template counters, export
/// and active-schedule totals and the caller's unread notifications. The
/// previous implementation issued five separate round trips and scanned
/// `report_runs` twice (the template `uses` count duplicated the summary
/// total), so the metrics endpoint now uses one round trip and derives
/// `templateUses` from the same `stats.total`.
fn report_metrics_view_sql() -> String {
  report_metrics_scored_prefix_sql() +
  ",templates as (select count(*) filter(where status='ACTIVE') as active,count(*) as total from bridge.report_templates where department in ($1::jsonb->>'department','')),counts as (select (select count(*) from bridge.report_exports where department=$1::jsonb->>'department') as exports,(select count(*) from bridge.report_schedules where department=$1::jsonb->>'department' and enabled) as schedules,(select count(*) from bridge.report_notifications where " +
  report_metrics_unread_predicate() +
  ") as unread) select jsonb_build_object('stats',(select to_jsonb(stats) from stats),'templates',(select to_jsonb(templates) from templates),'counts',(select to_jsonb(counts) from counts))"
}

///|
fn report_metrics_payload(result : Json) -> Json {
  let summary = get(result, "stats")
  let templates = get(result, "templates")
  let counts = get(result, "counts")
  let total = n(summary, "total")
  let completed = n(summary, "completed")
  {
    "totalRuns": total,
    "completedRuns": completed,
    "partialRuns": n(summary, "partial"),
    "expiredRuns": n(summary, "expired"),
    "failedRuns": n(summary, "failed"),
    "permissionDeniedRuns": n(summary, "denied"),
    "successRate": if total == 0 { 0 } else { completed * 100 / total },
    "averageSeconds": report_json_double(get(summary, "avg_seconds")),
    "p95Seconds": report_json_double(get(summary, "p95_seconds")),
    "activeTemplates": n(templates, "active"),
    "totalTemplates": n(templates, "total"),
    "templateUses": total,
    "exports": n(counts, "exports"),
    "activeSchedules": n(counts, "schedules"),
    "unreadNotifications": n(counts, "unread"),
  }
}

///|
fn report_metrics_view(a : Json) -> Json raise {
  console_only(a)
  check(system_admin(a) || allowed(a, "catalog") || allowed(a, "org.manage"), 403, "REPORT_FORBIDDEN")
  report_metrics_payload(
    db(
      report_metrics_view_sql(),
      args={ "department": s(a, "department"), "binding": s(a, "id") },
    ),
  )
}

///|
/// A caller's unread notification metric only counts notifications addressed
/// to their own binding in the current department, never other users' unread
/// items in the same department.
fn report_metrics_unread_predicate() -> String {
  "binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' and status='UNREAD'"
}
