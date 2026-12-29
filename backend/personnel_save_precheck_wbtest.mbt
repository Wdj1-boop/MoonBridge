///|
/// Regression coverage for the merged personnel save pre-check: one read-only
/// statement replaces the four (create) or three (update) round trips and the
/// duplicate full scan of `bridge.org_roles`, while the pure mapping keeps
/// create detection, binding existence and privilege decisions identical.

///|
test "personnel save precheck is one SQL statement scanning each source once" {
  let sql = personnel_save_precheck_sql()
  assert_true(sql.has_prefix("select jsonb_build_object("))
  assert_false(sql.contains(";"))
  for key in ["'existing'", "'roles'", "'assignments'", "'bindings'"] {
    assert_true(sql.contains(key))
  }
  assert_true(
    sql.contains(
      "coalesce((select jsonb_build_object('department',department,'status',status) from bridge.personnel where subject=$1::jsonb->>'subject'),'null'::jsonb)",
    ),
  )
  assert_true(
    sql.contains(
      "jsonb_agg(to_jsonb(r) order by r.level,r.name) from bridge.org_roles r",
    ),
  )
  assert_true(
    sql.contains(
      "jsonb_agg(to_jsonb(a)) from bridge.org_assignments a where a.subject=$1::jsonb->>'subject'",
    ),
  )
  assert_true(sql.contains("'any',count(*) filter (where b.client='console' and b.agent='')>0"))
  assert_true(sql.contains("'privileged',coalesce(bool_or("))
  assert_true(
    sql.contains(
      "b.client='console' and b.agent='' and b.active and b.valid_until>clock_timestamp() and ('catalog'=any(b.person_scopes) or 'catalog'=any(b.client_scopes))",
    ),
  )
  // Only active, unexpired privileged bindings count; non-console bindings do not block adoption.
  assert_true(sql.contains("count(*) filter (where b.client='console' and b.agent='')>0"))
  // Each source table is scanned once in the single statement.
  assert_eq(sql.split("from bridge.personnel ").collect().length(), 2)
  assert_eq(sql.split("from bridge.org_roles r").collect().length(), 2)
  assert_eq(sql.split("from bridge.org_assignments a").collect().length(), 2)
  assert_eq(sql.split("from bridge.bindings b").collect().length(), 2)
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
fn personnel_save_precheck_roles() -> Array[Json] {
  [
    {
      "id": "role-admin",
      "parent_id": "",
      "name": "系统管理员",
      "level": 1,
      "scopes": ["catalog"],
      "denied": [],
      "status": "active",
    },
    {
      "id": "role-manager",
      "parent_id": "",
      "name": "复核审批员",
      "level": 5,
      "scopes": ["org.manage"],
      "denied": [],
      "status": "active",
    },
    {
      "id": "role-employee",
      "parent_id": "",
      "name": "企业业务员",
      "level": 10,
      "scopes": ["sales.customer_month"],
      "denied": [],
      "status": "active",
    },
  ]
}

///|
test "personnel save precheck mapping keeps create, binding and privilege rules" {
  let roles = personnel_save_precheck_roles()
  // Unknown subject: create, no binding yet, not privileged, roles preserved.
  let createRow : Json = {
    "existing": null,
    "roles": roles,
    "assignments": [],
    "bindings": { "any": false, "privileged": false },
  }
  let created = personnel_save_precheck("newbie", createRow)
  assert_true(created.isCreate)
  assert_eq(created.existing, @json.null)
  assert_false(created.hasBinding)
  assert_false(created.privileged)
  assert_eq(created.roles.length(), 3)

  // Existing subject with an ordinary assignment and binding.
  let existingRow : Json = {
    "existing": { "department": "sales-east", "status": "active" },
    "roles": roles,
    "assignments": [
      { "subject": "alice", "department": "sales-east", "role_id": "role-employee" },
    ],
    "bindings": { "any": true, "privileged": false },
  }
  let existing = personnel_save_precheck("alice", existingRow)
  assert_false(existing.isCreate)
  assert_eq(s(existing.existing, "department"), "sales-east")
  assert_eq(s(existing.existing, "status"), "active")
  assert_true(existing.hasBinding)
  assert_false(existing.privileged)

  // A privileged binding protects the target even with an ordinary role.
  let bindingRow : Json = {
    "existing": { "department": "sales-east", "status": "active" },
    "roles": roles,
    "assignments": [
      { "subject": "alice", "department": "sales-east", "role_id": "role-employee" },
    ],
    "bindings": { "any": true, "privileged": true },
  }
  assert_true(personnel_save_precheck("alice", bindingRow).privileged)

  // A role closure carrying catalog protects the target without a binding.
  let roleRow : Json = {
    "existing": { "department": "sales-east", "status": "active" },
    "roles": roles,
    "assignments": [
      { "subject": "boss", "department": "sales-east", "role_id": "role-admin" },
      { "subject": "boss", "department": "finance", "role_id": "role-manager" },
    ],
    "bindings": { "any": true, "privileged": false },
  }
  assert_true(personnel_save_precheck("boss", roleRow).privileged)
  // Root admin stays privileged even with no assignments or bindings.
  assert_true(personnel_save_precheck("admin", createRow).privileged)
  // Disabled role does not grant privilege through its closure.
  let disabledRoles : Array[Json] = [
    {
      "id": "role-disabled-admin",
      "parent_id": "",
      "name": "停用管理员",
      "level": 1,
      "scopes": ["catalog"],
      "denied": [],
      "status": "disabled",
    },
  ]
  let disabledRow : Json = {
    "existing": { "department": "sales-east", "status": "active" },
    "roles": disabledRoles,
    "assignments": [
      {
        "subject": "carol",
        "department": "sales-east",
        "role_id": "role-disabled-admin",
      },
    ],
    "bindings": { "any": true, "privileged": false },
  }
  assert_false(personnel_save_precheck("carol", disabledRow).privileged)
}
