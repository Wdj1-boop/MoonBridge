///|
/// Regression coverage for the merged organization role directory read: one
/// SQL statement replaces the five (administrator) or four (department
/// manager) round trips, and response mapping keeps admin protection and
/// department scoping identical.
fn org_roles_test_row() -> Json {
  let roles : Array[Json] = [
    {
      "id": "role-admin",
      "parent_id": "role-manager",
      "name": "系统管理员",
      "level": 1,
      "scopes": ["catalog"],
      "denied": [],
      "status": "active",
    },
    {
      "id": "role-manager",
      "parent_id": "role-employee",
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
    {
      "id": "role-disabled",
      "parent_id": "",
      "name": "停用角色",
      "level": 20,
      "scopes": ["catalog"],
      "denied": [],
      "status": "disabled",
    },
  ]
  let assignments : Array[Json] = [
    { "subject": "alice", "department": "sales-east", "role_id": "role-employee" },
    { "subject": "bob", "department": "sales-east", "role_id": "role-manager" },
    { "subject": "boss", "department": "finance-only", "role_id": "role-admin" },
    { "subject": "carol", "department": "finance-only", "role_id": "role-admin" },
  ]
  let members : Array[Json] = [
    { "subject": "alice", "department": "sales-east", "displayName": "张三" },
    { "subject": "boss", "department": "finance-only", "displayName": "李四" },
  ]
  {
    "roles": roles,
    "assignments": assignments,
    "privilegedAssignments": assignments,
    "members": members,
    "departments": ["finance-only", "sales-east"],
    "bindingSubjects": ["boundAdmin"],
  }
}

///|
test "org roles directory merges all reads into one balanced SQL statement" {
  let sql = org_roles_directory_sql()
  assert_true(sql.has_prefix("select jsonb_build_object("))
  assert_false(sql.contains(";"))
  for key in ["'roles'", "'assignments'", "'privilegedAssignments'", "'members'", "'departments'", "'bindingSubjects'"] {
    assert_true(sql.contains(key))
  }
  assert_true(sql.contains("order by r.level,r.name"))
  assert_true(sql.contains("order by a.subject,a.department"))
  assert_true(sql.contains("order by department,subject"))
  assert_true(sql.contains("'departments',case when ($1::jsonb->>'allScope')::boolean then"))
  assert_true(sql.contains("else jsonb_build_array($1::jsonb->>'department') end"))
  assert_true(
    sql.contains(
      "'catalog'=any(person_scopes) or 'catalog'=any(client_scopes)",
    ),
  )
  // Roles and assignments are each scanned once instead of twice.
  assert_eq(sql.split("from bridge.org_roles r").collect().length(), 2)
  assert_eq(sql.split("from bridge.org_assignments a").collect().length(), 3)
  assert_true(sql.contains("where ($1::jsonb->>'allScope')::boolean or a.department=$1::jsonb->>'department'"))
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
test "org roles payload scopes assignments for managers but keeps protection global" {
  let row = org_roles_test_row()
  let admin : Json = {
    "subject": "admin",
    "client": "console",
    "department": "sales-east",
    "person_scopes": ["catalog"],
    "client_scopes": ["catalog"],
    "agent_scopes": ["catalog"],
  }
  let manager : Json = {
    "subject": "mgr",
    "client": "console",
    "department": "sales-east",
    "person_scopes": ["org.manage", "sales.customer_month"],
    "client_scopes": ["org.manage", "sales.customer_month"],
    "agent_scopes": ["org.manage", "sales.customer_month"],
  }
  let adminPayload = org_roles_payload(admin, row)
  assert_eq(arr(get(adminPayload, "roles")).length(), 4)
  assert_eq(arr(get(adminPayload, "assignments")).length(), 4)
  assert_eq(arr(get(adminPayload, "members")).length(), 2)
  assert_eq(
    strings(get(adminPayload, "assignableRoleIds")),
    ["role-admin", "role-manager", "role-employee"],
  )
  let adminProtected = strings(get(adminPayload, "protectedSubjects"))
  assert_eq(adminProtected, ["admin", "boss", "carol", "boundAdmin"])
  let adminDepartments : Array[Json] = [
    Json::string("finance-only"),
    Json::string("sales-east"),
  ]
  assert_eq(get(adminPayload, "departments"), Json::array(adminDepartments))

  let managerPayload = org_roles_payload(manager, row)
  let managerRoles = arr(get(managerPayload, "roles"))
  assert_eq(managerRoles.length(), 2)
  assert_eq(s(managerRoles[0], "id"), "role-manager")
  assert_eq(s(managerRoles[1], "id"), "role-employee")
  let managerAssignments = arr(get(managerPayload, "assignments"))
  assert_eq(managerAssignments.length(), 2)
  assert_true(
    managerAssignments.all(item => s(item, "department") == "sales-east"),
  )
  assert_eq(
    strings(get(managerPayload, "assignableRoleIds")),
    ["role-manager", "role-employee"],
  )
  // Protected subjects still include privileged accounts in other departments.
  assert_eq(
    strings(get(managerPayload, "protectedSubjects")),
    adminProtected,
  )
  assert_eq(get(managerPayload, "departments"), get(row, "departments"))
}
