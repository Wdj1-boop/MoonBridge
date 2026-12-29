///|
test "report schedule list uses one statement sharing filtered rows and total" {
  let predicate = report_schedule_list_predicate()
  let sql = report_schedule_list_sql(predicate)
  assert_false(sql.contains(";"))
  assert_true(sql.contains("'rows'"))
  assert_true(sql.contains("'total'"))
  assert_true(
    sql.contains("with filtered as (select * from bridge.report_schedules where "),
  )
  assert_true(sql.contains("'total',(select count(*) from filtered)"))
  // Department/manager visibility predicate is written once and shared by the
  // paged rows and total count.
  assert_eq(sql.split(predicate).collect().length(), 2)
  assert_eq(sql.split("from filtered").collect().length(), 3)
  assert_eq(sql.split("bridge.report_schedules").collect().length(), 2)
  // The page rows still join the caller binding's schedule state exactly once.
  assert_eq(sql.split("bridge.report_schedule_states").collect().length(), 2)
  assert_true(sql.contains("st.schedule_id=s.id"))
  assert_true(sql.contains("st.binding=($1::jsonb->>'binding')::uuid"))
  assert_true(sql.contains("order by s.updated_at desc"))
  assert_true(
    sql.contains(
      "limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int",
    ),
  )
  let mut depth = 0
  let mut minDepth = 0
  for c in sql {
    if c == '(' {
      depth += 1
    } else if c == ')' {
      depth -= 1
      if depth < minDepth {
        minDepth = depth
      }
    }
  }
  assert_eq(depth, 0)
  assert_eq(minDepth, 0)
}

///|
test "report schedule list payload maps schedules and pagination" {
  let row1 : Json = {
    "id": "schedule-1",
    "name": "每日订单异常检查",
    "kind": "ANOMALY",
    "template_id": "template-1",
    "template_version": 2,
    "template_name": "订单模板",
    "report_id": "",
    "spec": { "metrics": [{ "code": "order_count" }] },
    "owner": "user-1",
    "department": "sales-east",
    "recipients": ["user-1"],
    "cadence": "DAILY",
    "hour": 8,
    "day_of_week": 1,
    "day_of_month": 1,
    "enabled": true,
    "next_run_at": "2026-12-21T00:00:00Z",
    "last_run_at": "2026-12-20T00:00:00Z",
    "anomaly": { "metric": "order_count", "comparator": "lt", "threshold": 10 },
    "last_state": "FAILED",
    "rev": 3,
    "created_by": "user-1",
    "created_at": "2026-12-18T00:00:00Z",
    "updated_at": "2026-12-20T00:05:00Z",
  }
  let row2 : Json = {
    "id": "schedule-2",
    "name": "月度经营报表",
    "kind": "REPORT",
    "template_id": "",
    "template_version": 0,
    "template_name": "",
    "report_id": "report-1",
    "spec": { "metrics": [] },
    "owner": "user-2",
    "department": "sales-east",
    "recipients": [],
    "cadence": "MONTHLY",
    "hour": 9,
    "day_of_week": 1,
    "day_of_month": 1,
    "enabled": false,
    "next_run_at": "",
    "last_run_at": "",
    "anomaly": {},
    "last_state": "",
    "rev": 1,
    "created_by": "user-2",
    "created_at": "2026-12-17T00:00:00Z",
    "updated_at": "2026-12-19T00:00:00Z",
  }
  let result : Json = { "rows": [row1, row2], "total": 5 }
  let payload = report_schedule_list_payload(result, 1, 2)
  assert_eq(n(payload, "total"), 5)
  assert_eq(n(payload, "page"), 1)
  assert_eq(n(payload, "pageSize"), 2)
  assert_eq(n(payload, "pageCount"), 3)
  let items = arr(get(payload, "items"))
  assert_eq(items.length(), 2)
  assert_eq(items.length(), arr(get(payload, "schedules")).length())
  let first = items[0]
  assert_eq(s(first, "id"), "schedule-1")
  assert_eq(s(first, "scheduleId"), "schedule-1")
  assert_eq(s(first, "kind"), "ANOMALY")
  assert_eq(s(first, "templateId"), "template-1")
  assert_eq(n(first, "templateVersion"), 2)
  assert_eq(s(first, "lastState"), "FAILED")
  assert_true(flag(first, "enabled"))
  assert_eq(strings(get(first, "recipients")), ["user-1"])
  let second = items[1]
  assert_eq(s(second, "id"), "schedule-2")
  assert_eq(s(second, "reportId"), "report-1")
  assert_false(flag(second, "enabled"))
  assert_eq(s(second, "lastState"), "")
  let empty = report_schedule_list_payload(
    { "rows": [], "total": 0 },
    1,
    20,
  )
  assert_eq(arr(get(empty, "items")).length(), 0)
  assert_eq(arr(get(empty, "schedules")).length(), 0)
  assert_eq(n(empty, "total"), 0)
  assert_eq(n(empty, "pageCount"), 1)
}
