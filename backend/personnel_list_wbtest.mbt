///|
test "personnel list merges page, total, summary and reference data into one SQL statement" {
  let fromJoin = personnel_list_from_join()
  let scopeOnly = personnel_list_scope_predicate()
  let filterPredicate = personnel_list_filter_predicate()
  let pred = scopeOnly + " and " + filterPredicate
  let sql = personnel_list_sql(fromJoin, pred, scopeOnly)
  assert_true(sql.has_prefix("with filtered as ("))
  assert_false(sql.contains(";"))
  assert_true(sql.contains("counts as (select count(*) as total from filtered)"))
  assert_true(sql.contains(",paged as (select f.subject"))
  assert_true(sql.contains("),summary as (select count(*) as total"))
  assert_true(sql.contains("limit ($1::jsonb->>'pageSize')::int offset (("))
  assert_true(
    sql.contains(
      "greatest(least(($1::jsonb->>'page')::int,greatest(1,((select total from counts)+($1::jsonb->>'pageSize')::int-1)/($1::jsonb->>'pageSize')::int)),1)",
    ),
  )
  assert_true(sql.contains("'rows',coalesce((select jsonb_agg((to_jsonb(pg)-'sort_name') order by pg.sort_name,pg.subject) from paged pg),'[]'::jsonb)"))
  assert_true(sql.contains("'total',(select total from counts)"))
  assert_true(sql.contains("'summary',(select to_jsonb(sm) from summary sm)"))
  assert_true(sql.contains("'roles',coalesce((select jsonb_agg(to_jsonb(r) order by r.level,r.name) from bridge.org_roles r),'[]'::jsonb)"))
  assert_true(sql.contains("'assignments',coalesce((select jsonb_agg(jsonb_build_object('subject',a.subject,'department',a.department,'role_id',a.role_id)) from bridge.org_assignments a),'[]'::jsonb)"))
  assert_true(sql.contains("'bindingSubjects'"))
  assert_true(sql.contains("'departments'"))
  // The role/lateral join and the filter predicate are evaluated once (shared
  // by the page and the total), not once per statement as in the previous
  // count + page + summary + reference round trips.
  assert_eq(sql.split(fromJoin).collect().length(), 2)
  assert_eq(sql.split(filterPredicate).collect().length(), 2)
  assert_eq(sql.split("left join lateral").collect().length(), 2)
  assert_eq(sql.split(scopeOnly).collect().length(), 3)
  assert_eq(sql.split("from bridge.org_roles r").collect().length(), 2)
  let mut depth = 0
  let mut balanced = true
  for c in sql {
    if c == '(' {
      depth += 1
    } else if c == ')' {
      depth -= 1
      if depth < 0 {
        balanced = false
      }
    }
  }
  assert_true(balanced && depth == 0)
}

///|
test "personnel list page window clamps like the SQL offset expression" {
  // Empty result still reports page 1 with pageCount 1.
  assert_eq(personnel_list_page_window(0, 1, 10), (1, 1))
  // Out-of-range and zero pages clamp to the last or first page.
  assert_eq(personnel_list_page_window(12, 5, 10), (2, 2))
  assert_eq(personnel_list_page_window(12, 0, 10), (1, 2))
  assert_eq(personnel_list_page_window(11, 2, 10), (2, 2))
  assert_eq(personnel_list_page_window(10, 2, 10), (1, 1))
  assert_eq(personnel_list_page_window(21, 3, 10), (3, 3))
}

///|
test "personnel list items attach privilege and edit flags without altering rows" {
  let rows : Array[Json] = [
    {
      "subject": "admin",
      "displayName": "系统管理员",
      "department": "sales-east",
      "status": "active",
      "roleId": "role-admin",
      "roleName": "系统管理员",
      "assignmentCount": 1,
    },
    {
      "subject": "emp",
      "displayName": "员工",
      "department": "sales-east",
      "status": "active",
      "roleId": "role-employee",
      "roleName": "企业业务员",
      "assignmentCount": 1,
    },
    {
      "subject": "other",
      "displayName": "跨部",
      "department": "finance-only",
      "status": "active",
      "roleId": "role-employee",
      "roleName": "企业业务员",
      "assignmentCount": 1,
    },
    {
      "subject": "mgr",
      "displayName": "王经理",
      "department": "sales-east",
      "status": "active",
      "roleId": "role-manager",
      "roleName": "复核审批员",
      "assignmentCount": 1,
    },
  ]
  let managerItems = personnel_list_items(
    rows,
    ["admin"],
    false,
    false,
    "sales-east",
    "mgr",
  )
  assert_eq(managerItems.length(), 4)
  assert_false(flag(managerItems[0], "canEdit"))
  assert_false(flag(managerItems[0], "canDisable"))
  assert_true(flag(managerItems[0], "privileged"))
  assert_eq(s(managerItems[0], "displayName"), "系统管理员")
  assert_true(flag(managerItems[1], "canEdit"))
  assert_true(flag(managerItems[1], "canDisable"))
  assert_false(flag(managerItems[2], "canEdit"))
  assert_false(flag(managerItems[2], "privileged"))
  // Self-disable is blocked while self-edit remains allowed.
  assert_true(flag(managerItems[3], "canEdit"))
  assert_false(flag(managerItems[3], "canDisable"))
  let adminItems = personnel_list_items(rows, ["admin"], true, true, "sales-east", "root")
  assert_true(flag(adminItems[2], "canEdit"))
  assert_true(flag(adminItems[2], "canDisable"))
  assert_false(flag(adminItems[0], "canDisable"))
}
