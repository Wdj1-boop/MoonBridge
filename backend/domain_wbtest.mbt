///|
test "decimal calculations, signed and exact" {
  assert_eq(cents("-0.05") + cents("1.2"), 115L)
  assert_eq(decimal(-305L), "-3.05")
  for invalid in ["", "0.005", "1e2", "+42", "1000000000000", "", "1,000", "-"] {
    let denied = try {
      ignore(cents(invalid))
      false
    } catch {
      _ => true
    }
    assert_true(denied)
  }
}

///|
test "scope intersection and explicit deny" {
  let a : Json = {
    "person_scopes": ["sales"],
    "client_scopes": ["sales"],
    "agent_scopes": ["sales"],
  }
  assert_true(allowed(a, "sales"))
  assert_false(allowed(join(a, { "denied": ["sales"] }), "sales"))
  assert_false(allowed(join(a, { "person_scopes": [] }), "sales"))
  assert_false(allowed(join(a, { "client_scopes": [] }), "sales"))
  assert_false(allowed(join(a, { "agent_scopes": [] }), "sales"))
}

///|
test "period filter, cancellation, duplicate and conflict" {
  let m : Json = {
    "code": "orders",
    "key": "id",
    "kind": "count",
    "date": "when",
    "states": ["OK"],
  }
  let r : Json = {
    "id": "A",
    "state": "OK",
    "when": "2026-11-01T00:00:00+08:00",
  }
  let res = aggregate(
    m,
    [
      r,
      r,
      join(r, { "id": "B", "state": "CANCELLED" }),
      join(r, { "id": "C", "when": "2026-12-01T00:00:00+08:00" }),
    ],
    "2026-11",
  )
  assert_eq(n(res, "value"), 1)
  let refused = try {
    ignore(aggregate(m, [r, join(r, { "extra": 1 })], "2026-11"))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "strict month input" {
  assert_true(valid_month("2026-12"))
  for bad in ["2026-13", "2026-00", "abc", "2026-1", "2026-01-02"] {
    assert_false(valid_month(bad))
  }
}

///|
test "definitions must be read only" {
  let refused = try {
    validate_spec({ "type": "write", "risk": "R0" })
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "empty financial set differentiated from zero" {
  let m : Json = {
    "code": "gp",
    "key": "entry",
    "kind": "difference",
    "date": "when",
    "states": ["POSTED"],
    "left": "rev",
    "right": "cost",
  }
  let r : Json = {
    "entry": "F1",
    "state": "POSTED",
    "rev": "120.00",
    "cost": "120.00",
    "currency": "USD",
    "when": "2026-11-01T00:00:00+08:00",
  }
  assert_true(flag(aggregate(m, [], "2026-11"), "empty"))
  assert_eq(s(get(aggregate(m, [r], "2026-11"), "amounts"), "USD"), "0.00")
}
