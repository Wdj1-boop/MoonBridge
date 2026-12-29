///|
test "report run list uses one statement sharing filtered rows and total" {
  let sql = report_run_list_sql()
  assert_false(sql.contains(";"))
  assert_true(sql.contains("'rows'"))
  assert_true(sql.contains("'total'"))
  assert_true(
    sql.contains("filtered as (select r.* from bridge.report_runs r where"),
  )
  assert_true(
    sql.contains(
      "paged as (select r.* from filtered r order by r.created_at desc",
    ),
  )
  assert_true(sql.contains("'total',(select count(*) from filtered)"))
  // The list predicate is written once and shared by the page and total; the
  // page rows still project the effective state for display.
  let predicate = report_run_list_predicate()
  assert_eq(sql.split(predicate).collect().length(), 2)
  assert_eq(sql.split("from filtered").collect().length(), 3)
  assert_eq(sql.split("from bridge.report_runs r").collect().length(), 2)
  assert_true(
    sql.contains("'__effective_state'," + report_run_effective_state_sql()),
  )
  // The whole statement keeps parentheses balanced.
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
test "report run list payload maps effective state rows and total" {
  let expired : Json = {
    "id": "run-1",
    "state": "COMPLETED",
    "__effective_state": "EXPIRED",
    "question": "月度订单",
    "created_at": "2026-12-20T00:00:00Z",
  }
  let failed : Json = {
    "id": "run-2",
    "state": "FAILED",
    "__effective_state": "FAILED",
    "question": "客户排名",
    "created_at": "2026-12-19T00:00:00Z",
  }
  let result : Json = { "rows": [expired, failed], "total": 5 }
  let payload = report_run_list_payload(result, 1, 2)
  assert_eq(n(payload, "total"), 5)
  assert_eq(n(payload, "page"), 1)
  assert_eq(n(payload, "pageSize"), 2)
  assert_eq(n(payload, "pageCount"), 3)
  let items = arr(get(payload, "items"))
  assert_eq(items.length(), 2)
  assert_eq(items.length(), arr(get(payload, "runs")).length())
  assert_eq(s(items[0], "id"), "run-1")
  assert_eq(s(items[0], "state"), "EXPIRED")
  assert_eq(s(items[0], "status"), "EXPIRED")
  assert_eq(s(items[1], "id"), "run-2")
  assert_eq(s(items[1], "state"), "FAILED")
  let empty = report_run_list_payload({ "rows": [], "total": 0 }, 2, 50)
  assert_eq(arr(get(empty, "items")).length(), 0)
  assert_eq(n(empty, "total"), 0)
  assert_eq(n(empty, "pageCount"), 1)
}
