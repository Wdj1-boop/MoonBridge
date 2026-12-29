///|
test "report template list uses one statement with shared closure and page grants" {
  let sql = report_template_list_sql()
  assert_false(sql.contains(";"))
  assert_true(sql.contains("'rows'"))
  assert_true(sql.contains("'total'"))
  assert_true(sql.contains("'grants'"))
  assert_true(sql.contains("jsonb_object_agg"))
  assert_true(sql.contains("g.template_id in (select id from paged)"))
  assert_true(sql.contains("jsonb_agg(to_jsonb(p) order by p.updated_at desc)"))
  assert_true(sql.contains("'total',(select count(*) from visible)"))
  // Recursive role closure, the visible template scan and the page usage count
  // each appear once in the single statement.
  let closure = report_template_role_closure_sql()
  assert_eq(sql.split(closure).collect().length(), 2)
  assert_eq(sql.split("from bridge.report_templates t").collect().length(), 2)
  assert_eq(
    sql.split("from bridge.report_runs r where r.template_id=v.id").collect().length(),
    2,
  )
  assert_eq(
    sql.split("from bridge.report_template_grants g cross join lateral").collect().length(),
    2,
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
test "report template list payload maps rows total and grants" {
  let rowGranted : Json = {
    "id": "template-1",
    "name": "集团月度模板",
    "description": "按客户查看月度订单",
    "owner_type": "SYSTEM",
    "owner_id": "",
    "department": "sales-east",
    "status": "ACTIVE",
    "version": 2,
    "rev": 3,
    "created_by": "user-1",
    "reviewed_by": "",
    "review_note": "",
    "updated_at": "2026-12-20T00:00:00Z",
    "usage_count": 4,
    "spec": { "metrics": [{ "code": "order_count" }] },
  }
  let rowDisabled : Json = {
    "id": "template-2",
    "name": "停用模板",
    "description": "",
    "owner_type": "DEPARTMENT",
    "owner_id": "",
    "department": "sales-east",
    "status": "DISABLED",
    "version": 1,
    "rev": 1,
    "created_by": "user-1",
    "reviewed_by": "",
    "review_note": "",
    "updated_at": "2026-12-19T00:00:00Z",
    "usage_count": 1,
    "spec": { "metrics": [] },
  }
  let actor : Json = {
    "client": "console",
    "subject": "user-2",
    "department": "sales-east",
    "person_scopes": [],
    "agent_scopes": [],
    "client_scopes": [],
    "denied": [],
  }
  let result : Json = {
    "rows": [rowGranted, rowDisabled],
    "total": 5,
    "grants": { "template-1": ["VIEW", "USE"] },
  }
  let payload = report_template_list_payload(result, actor, 1, 2)
  assert_eq(n(payload, "total"), 5)
  assert_eq(n(payload, "page"), 1)
  assert_eq(n(payload, "pageSize"), 2)
  assert_eq(n(payload, "pageCount"), 3)
  let items = arr(get(payload, "items"))
  assert_eq(items.length(), 2)
  assert_eq(items.length(), arr(get(payload, "templates")).length())
  let granted = items[0]
  assert_eq(s(granted, "id"), "template-1")
  assert_eq(n(granted, "usageCount"), 4)
  // Explicit VIEW/USE grants expose the spec and actions without admin rights.
  assert_eq(get(granted, "spec"), get(rowGranted, "spec"))
  assert_eq(strings(get(granted, "actions")), ["VIEW", "USE"])
  // The second row has no grant and no manager rights: the management list
  // keeps it visible with no actions and a null spec.
  let plain = items[1]
  assert_eq(s(plain, "id"), "template-2")
  assert_eq(strings(get(plain, "actions")), [])
  assert_eq(get(plain, "spec"), @json.null)
  // Empty result maps to an empty page.
  let empty = report_template_list_payload(
    { "rows": [], "total": 0, "grants": {} },
    actor,
    1,
    20,
  )
  assert_eq(arr(get(empty, "items")).length(), 0)
  assert_eq(n(empty, "total"), 0)
}
