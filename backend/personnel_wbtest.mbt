test "personnel subject, name, department and password validators" {
  assert_true(valid_personnel_subject("zhangsan"))
  assert_true(valid_personnel_subject("user.name-2"))
  assert_false(valid_personnel_subject("a"))
  assert_false(valid_personnel_subject("-lead"))
  assert_false(valid_personnel_subject("has space"))
  assert_false(valid_personnel_subject("中文账号"))
  assert_true(valid_personnel_subject("Case.User|North-01"))
  assert_true(valid_personnel_subject("user@example.com"))
  assert_false(valid_personnel_subject("a".repeat(129)))
  assert_true(valid_personnel_display_name("张伟"))
  assert_false(valid_personnel_display_name("   "))
  assert_false(valid_personnel_display_name("张\u0000伟"))
  assert_true(valid_personnel_department("sales-east"))
  assert_true(valid_personnel_department("华东一部"))
  assert_false(valid_personnel_department("x"))
  assert_false(valid_personnel_department("a/b"))
  assert_true(personnel_password_strong("Passw0rd!"))
  assert_false(personnel_password_strong("onlyletters"))
  assert_false(personnel_password_strong("12345678"))
  assert_false(personnel_password_strong("Ab1"))
}

test "personnel touch decision enforces manager scope, admin protection and self lockout" {
  // Full admin can cross departments for non-root accounts.
  assert_eq(personnel_touch_decision(true, true, "sales-east", "finance-only", "emp1", false, "disabled", "admin"), (true, ""))
  // Nobody can disable root admin or disable themselves.
  assert_eq(personnel_touch_decision(true, true, "sales-east", "sales-east", "admin", true, "disabled", "admin"), (false, "PERSONNEL_PROTECTED_ACCOUNT"))
  assert_eq(personnel_touch_decision(false, false, "sales-east", "sales-east", "mgr", false, "disabled", "mgr"), (false, "PERSONNEL_SELF_DISABLE"))
  // Department manager rules.
  assert_eq(personnel_touch_decision(false, false, "sales-east", "sales-east", "emp1", false, "active", "mgr"), (true, ""))
  assert_eq(personnel_touch_decision(false, false, "sales-east", "finance-only", "emp2", false, "active", "mgr"), (false, "PERSONNEL_SCOPE_DENIED"))
  assert_eq(personnel_touch_decision(false, false, "sales-east", "sales-east", "boss", true, "active", "mgr"), (false, "PERSONNEL_ADMIN_PROTECTED"))
  assert_eq(personnel_touch_decision(false, false, "sales-east", "sales-east", "admin", true, "active", "mgr"), (false, "PERSONNEL_ADMIN_PROTECTED"))
}

test "configuration admin scope stops at protected people while ordinary cross-department management remains possible" {
  assert_eq(personnel_touch_decision(false, true, "sales-east", "finance-only", "emp1", false, "active", "catalog-admin"), (true, ""))
  assert_eq(personnel_touch_decision(false, true, "sales-east", "sales-east", "admin", true, "active", "catalog-admin"), (false, "PERSONNEL_ADMIN_PROTECTED"))
  assert_eq(personnel_touch_decision(false, true, "sales-east", "finance-only", "boss", true, "active", "catalog-admin"), (false, "PERSONNEL_ADMIN_PROTECTED"))
}

test "personnel delegation blocks catalog and out-of-scope grants for managers" {
  let adminClosure : Json = { "scopes": ["sales.customer_month", "catalog"], "denied": [] }
  let empClosure : Json = { "scopes": ["sales.customer_month"], "denied": [] }
  assert_true(personnel_role_delegable(adminClosure, true, _ => true))
  assert_false(personnel_role_delegable(adminClosure, false, _ => true))
  assert_true(personnel_role_delegable(empClosure, false, scope => scope == "sales.customer_month"))
  assert_false(personnel_role_delegable(empClosure, false, _ => false))
  assert_false(personnel_role_delegable({ "scopes": [], "denied": ["catalog"] }, false, _ => true))

  let roles : Array[Json] = [
    { "id": "r-emp", "parent_id": "", "name": "员工", "level": 10, "status": "active", "scopes": ["sales.customer_month"], "denied": [] },
    { "id": "r-admin", "parent_id": "r-emp", "name": "管理员", "level": 100, "status": "active", "scopes": ["catalog"], "denied": [] },
  ]
  let assignments : Array[Json] = [
    { "subject": "boss", "department": "sales-east", "role_id": "r-admin" },
    { "subject": "emp", "department": "sales-east", "role_id": "r-emp" },
  ]
  assert_true(personnel_privileged_from_assignments(roles, assignments, "boss"))
  assert_false(personnel_privileged_from_assignments(roles, assignments, "emp"))
  assert_true(personnel_privileged_from_assignments(roles, assignments, "admin"))
}
