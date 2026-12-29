///|
/// Regression coverage for role-closure indexing and the consolidated
/// personnel privilege queries. The former implementation rebuilt role
/// closures by scanning every role and loaded the full privilege directory
/// four times per target check.
fn privilege_test_closure_text(
  roles : Array[Json],
  id : String,
  indexed : Bool,
) -> String {
  let roleById = role_index(roles)
  try {
    let closure = if indexed {
      role_closure_indexed(roleById, id)
    } else {
      role_closure(roles, id)
    }
    closure.stringify()
  } catch {
    Reject(_, code) => "ERR:" + code
    _ => "ERR:OTHER"
  }
}

///|
test "role closure index matches linear closure semantics" {
  let roles : Array[Json] = [
    {
      "id": "root",
      "parent_id": "",
      "status": "active",
      "scopes": ["a", "shared"],
      "denied": ["x"],
    },
    {
      "id": "middle",
      "parent_id": "root",
      "status": "active",
      "scopes": ["b", "shared"],
      "denied": ["y"],
    },
    {
      "id": "leaf",
      "parent_id": "middle",
      "status": "active",
      "scopes": ["c"],
      "denied": [],
    },
    {
      "id": "disabled-parent",
      "parent_id": "root",
      "status": "disabled",
      "scopes": ["hidden"],
      "denied": ["z"],
    },
    {
      "id": "disabled-child",
      "parent_id": "disabled-parent",
      "status": "active",
      "scopes": ["child"],
      "denied": [],
    },
    {
      "id": "disabled-root",
      "parent_id": "",
      "status": "disabled",
      "scopes": ["catalog"],
      "denied": [],
    },
    {
      "id": "cycle-a",
      "parent_id": "cycle-b",
      "status": "active",
      "scopes": ["a"],
      "denied": [],
    },
    {
      "id": "cycle-b",
      "parent_id": "cycle-a",
      "status": "active",
      "scopes": ["b"],
      "denied": [],
    },
  ]
  for id in [
    "leaf",
    "middle",
    "root",
    "disabled-parent",
    "disabled-child",
    "disabled-root",
    "cycle-a",
    "missing",
  ] {
    let linear = privilege_test_closure_text(roles, id, false)
    let indexed = privilege_test_closure_text(roles, id, true)
    assert_eq(indexed, linear)
  }
  let leaf = role_closure_indexed(role_index(roles), "leaf")
  assert_eq(strings(get(leaf, "scopes")), ["c", "b", "shared", "a"])
  assert_eq(strings(get(leaf, "denied")), ["y", "x"])
  let skipped = role_closure_indexed(role_index(roles), "disabled-child")
  assert_eq(strings(get(skipped, "scopes")), ["child", "a", "shared"])
  assert_eq(strings(get(skipped, "denied")), ["x"])
  let disabled = role_closure_indexed(role_index(roles), "disabled-root")
  assert_eq(strings(get(disabled, "scopes")), [])
}

///|
test "personnel privileged subjects consolidate assignments and bindings" {
  let roles : Array[Json] = [
    {
      "id": "employee",
      "parent_id": "",
      "status": "active",
      "scopes": ["sales.customer_month"],
      "denied": [],
    },
    {
      "id": "manager",
      "parent_id": "employee",
      "status": "active",
      "scopes": ["org.manage"],
      "denied": [],
    },
    {
      "id": "administrator",
      "parent_id": "manager",
      "status": "active",
      "scopes": ["catalog"],
      "denied": [],
    },
    {
      "id": "disabled-admin",
      "parent_id": "",
      "status": "disabled",
      "scopes": ["catalog"],
      "denied": [],
    },
    {
      "id": "broken",
      "parent_id": "missing",
      "status": "active",
      "scopes": ["catalog"],
      "denied": [],
    },
  ]
  let assignments : Array[Json] = [
    { "subject": "boss", "department": "sales", "role_id": "administrator" },
    { "subject": "emp", "department": "sales", "role_id": "employee" },
    { "subject": "boss", "department": "finance", "role_id": "manager" },
    {
      "subject": "disabled",
      "department": "sales",
      "role_id": "disabled-admin",
    },
    { "subject": "broken", "department": "sales", "role_id": "broken" },
    { "subject": "late", "department": "ops", "role_id": "employee" },
    { "subject": "late", "department": "ops", "role_id": "administrator" },
  ]
  let subjects = personnel_privileged_subjects_from(
    roles,
    assignments,
    ["boundAdmin", "emp", "boundAdmin"],
  )
  assert_eq(subjects, ["admin", "boss", "late", "boundAdmin", "emp"])
  assert_true(personnel_privileged_from_assignments(roles, assignments, "admin"))
  assert_true(personnel_privileged_from_assignments(roles, assignments, "boss"))
  assert_true(personnel_privileged_from_assignments(roles, assignments, "late"))
  assert_false(personnel_privileged_from_assignments(roles, assignments, "emp"))
  assert_false(
    personnel_privileged_from_assignments(roles, assignments, "disabled"),
  )
  assert_false(
    personnel_privileged_from_assignments(roles, assignments, "broken"),
  )
}

///|
test "personnel target privilege rows merge assignment and binding sources" {
  let roles : Array[Json] = [
    {
      "id": "admin",
      "parent_id": "",
      "status": "active",
      "scopes": ["catalog"],
      "denied": [],
    },
    {
      "id": "employee",
      "parent_id": "",
      "status": "active",
      "scopes": ["sales.customer_month"],
      "denied": [],
    },
  ]
  let assignments : Array[Json] = [
    { "subject": "alice", "department": "sales", "role_id": "admin" },
    { "subject": "bob", "department": "sales", "role_id": "employee" },
  ]
  assert_true(personnel_privileged_from_rows("admin", [], [], false))
  assert_true(personnel_privileged_from_rows("bound", [], [], true))
  assert_true(personnel_privileged_from_rows("alice", roles, assignments, false))
  assert_false(personnel_privileged_from_rows("bob", roles, assignments, false))
  assert_false(personnel_privileged_from_rows("carol", roles, assignments, false))
}

///|
test "personnel privilege SQL stays single-statement and keeps binding checks" {
  let targetSql = personnel_target_privileged_sql()
  assert_true(targetSql.has_prefix("select jsonb_build_object("))
  assert_true(
    targetSql.contains("from bridge.org_assignments a where a.subject=$1::jsonb->>'subject'"),
  )
  assert_true(
    targetSql.contains(
      "exists(select 1 from bridge.bindings b where b.subject=$1::jsonb->>'subject' and b.client='console' and b.agent='' and b.active and b.valid_until>clock_timestamp() and ('catalog'=any(b.person_scopes) or 'catalog'=any(b.client_scopes)))",
    ),
  )
  assert_false(targetSql.contains(";"))
}
