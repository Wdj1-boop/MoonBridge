///|
test "report saved report list uses one statement sharing filtered rows and total" {
  let predicate = "owner=$1::jsonb->>'owner' and department=$1::jsonb->>'department'"
  let sql = report_my_list_sql(predicate)
  assert_false(sql.contains(";"))
  assert_true(sql.contains("'rows'"))
  assert_true(sql.contains("'total'"))
  assert_true(sql.contains("filtered as (select * from bridge.reports where "))
  assert_true(sql.contains("paged as (select * from filtered order by updated_at desc"))
  assert_true(sql.contains("'total',(select count(*) from filtered)"))
  // The owner/department/businessType/status/keyword predicate is written once
  // and shared by the page rows and total count.
  assert_eq(sql.split(predicate).collect().length(), 2)
  assert_eq(sql.split("from filtered").collect().length(), 3)
  assert_eq(sql.split("from bridge.reports").collect().length(), 2)
  // Each page row still joins its owner-scoped last run summary exactly once.
  assert_true(sql.contains("left join bridge.report_runs r on "))
  assert_eq(sql.split(report_my_last_run_predicate()).collect().length(), 2)
  assert_true(sql.contains("case when r.id is null then null else "))
  assert_true(sql.contains("'__effective_state'"))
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
test "report saved report list payload maps reports and last run summaries" {
  let report1 : Json = {
    "id": "report-1",
    "name": "月度订单",
    "description": "按客户查看月度订单量",
    "business_type": "sales",
    "owner": "sales",
    "department": "sales-east",
    "template_id": "tpl-1",
    "template_version": 3,
    "template_name": "订单模板",
    "spec": { "schemaVersion": "moonbridge.report/v1" },
    "filters": { "customerId": "C-102" },
    "status": "ACTIVE",
    "rev": 2,
    "last_run_id": "run-1",
    "created_at": "2026-12-20T00:00:00Z",
    "updated_at": "2026-12-20T01:00:00Z",
  }
  let lastRun : Json = {
    "id": "run-1",
    "template_id": "tpl-1",
    "template_version": 3,
    "template_name": "订单模板",
    "report_id": "report-1",
    "trigger": "USER",
    "requested_by": "sales",
    "department": "sales-east",
    "question": "月度订单",
    "state": "COMPLETED",
    "__effective_state": "EXPIRED",
    "created_at": "2026-12-20T00:00:00Z",
    "completed_at": "2026-12-20T00:01:00Z",
    "updated_at": "2026-12-20T00:01:00Z",
    "expires_at": "2026-12-21T00:00:00Z",
    "agent_execution_ids": ["exec-1"],
    "dataset_id": "dataset-1",
  }
  let report2 : Json = {
    "id": "report-2",
    "name": "客户排名",
    "business_type": "sales",
    "owner": "sales",
    "department": "sales-east",
    "status": "ACTIVE",
    "rev": 1,
    "last_run_id": "",
    "updated_at": "2026-12-19T00:00:00Z",
  }
  let result : Json = {
    "rows": [
      { "report": report1, "lastRun": lastRun },
      { "report": report2, "lastRun": @json.null },
    ],
    "total": 7,
  }
  let payload = report_my_list_payload(result, 2, 5)
  assert_eq(n(payload, "total"), 7)
  assert_eq(n(payload, "page"), 2)
  assert_eq(n(payload, "pageSize"), 5)
  assert_eq(n(payload, "pageCount"), 2)
  let items = arr(get(payload, "items"))
  assert_eq(items.length(), 2)
  assert_eq(items.length(), arr(get(payload, "reports")).length())
  assert_eq(s(items[0], "id"), "report-1")
  assert_eq(s(items[0], "reportId"), "report-1")
  assert_eq(s(items[0], "businessType"), "sales")
  assert_eq(s(items[0], "templateId"), "tpl-1")
  assert_eq(n(items[0], "templateVersion"), 3)
  assert_eq(s(items[0], "lastRunId"), "run-1")
  let firstRun = get(items[0], "lastRun")
  assert_true(firstRun != @json.null)
  assert_eq(s(firstRun, "id"), "run-1")
  assert_eq(s(firstRun, "state"), "EXPIRED")
  assert_eq(s(firstRun, "status"), "EXPIRED")
  assert_true(flag(firstRun, "hasDataset"))
  assert_eq(s(items[1], "id"), "report-2")
  assert_eq(get(items[1], "lastRun"), @json.null)
  let empty = report_my_list_payload({ "rows": [], "total": 0 }, 1, 12)
  assert_eq(arr(get(empty, "items")).length(), 0)
  assert_eq(arr(get(empty, "reports")).length(), 0)
  assert_eq(n(empty, "total"), 0)
  assert_eq(n(empty, "pageCount"), 1)
}
