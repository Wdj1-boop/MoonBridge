///|
test "report metrics view uses one statement for all counters" {
  let sql = report_metrics_view_sql()
  // The run-quality aggregation must still share the effective-state
  // expression from the run list and detail view.
  assert_true(sql.contains(report_run_effective_state_sql()))
  assert_true(sql.contains("as effective_state"))
  // Every counter remains inside the single statement with the caller-scoped
  // unread predicate.
  assert_true(sql.contains(report_metrics_unread_predicate()))
  assert_true(sql.contains("bridge.report_templates where department in ($1::jsonb->>'department','')"))
  assert_true(sql.contains("bridge.report_exports where department=$1::jsonb->>'department'"))
  assert_true(sql.contains("bridge.report_schedules where department=$1::jsonb->>'department' and enabled"))
  assert_true(sql.contains("as exports"))
  assert_true(sql.contains("as schedules"))
  assert_true(sql.contains("as unread"))
  // One combined query: no statement separators and no duplicate
  // report_runs scan for template uses.
  assert_false(sql.contains(";"))
  assert_eq(sql.split("from bridge.report_runs").collect().length(), 2)
  // The legacy summary helper stays a faithful prefix of the combined query.
  assert_true(report_metrics_summary_sql().has_prefix(report_metrics_scored_prefix_sql()))
}

///|
test "report metrics payload maps combined query result" {
  let result : Json = {
    "stats": {
      "total": 4,
      "completed": 3,
      "partial": 0,
      "expired": 1,
      "failed": 0,
      "denied": 0,
      "avg_seconds": 12.5,
      "p95_seconds": 20,
    },
    "templates": { "active": 2, "total": 5 },
    "counts": { "exports": 7, "schedules": 1, "unread": 3 },
  }
  let payload = report_metrics_payload(result)
  assert_eq(n(payload, "totalRuns"), 4)
  assert_eq(n(payload, "completedRuns"), 3)
  assert_eq(n(payload, "partialRuns"), 0)
  assert_eq(n(payload, "expiredRuns"), 1)
  assert_eq(n(payload, "failedRuns"), 0)
  assert_eq(n(payload, "permissionDeniedRuns"), 0)
  assert_eq(n(payload, "successRate"), 75)
  assert_eq(n(payload, "activeTemplates"), 2)
  assert_eq(n(payload, "totalTemplates"), 5)
  assert_eq(n(payload, "templateUses"), 4)
  assert_eq(n(payload, "exports"), 7)
  assert_eq(n(payload, "activeSchedules"), 1)
  assert_eq(n(payload, "unreadNotifications"), 3)
  let empty_result : Json = {
    "stats": {
      "total": 0,
      "completed": 0,
      "partial": 0,
      "expired": 0,
      "failed": 0,
      "denied": 0,
      "avg_seconds": 0,
      "p95_seconds": 0,
    },
    "templates": { "active": 0, "total": 0 },
    "counts": { "exports": 0, "schedules": 0, "unread": 0 },
  }
  let empty = report_metrics_payload(empty_result)
  assert_eq(n(empty, "successRate"), 0)
  assert_eq(n(empty, "templateUses"), 0)
}
