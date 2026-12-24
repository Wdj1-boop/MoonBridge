///|
test "audit query defaults and valid filters" {
  let empty = parse_audit_query("")
  assert_eq(empty.action_prefix, "")
  assert_eq(empty.actor, "")
  assert_eq(empty.ref_id, "")
  assert_eq(empty.before, "")
  assert_eq(empty.limit, 50)

  let q = parse_audit_query(
    "action=run.&actor=admin@corp&ref=settings&before=42&limit=100",
  )
  assert_eq(q.action_prefix, "run.")
  assert_eq(q.actor, "admin@corp")
  assert_eq(q.ref_id, "settings")
  assert_eq(q.before, "42")
  assert_eq(q.limit, 100)

  let args = audit_query_args(q)
  assert_eq(s(args, "action"), "run.")
  assert_eq(s(args, "actor"), "admin@corp")
  assert_eq(s(args, "ref"), "settings")
  assert_eq(s(args, "before"), "42")
  assert_eq(n(args, "limit"), 100)

  let encoded = parse_audit_query(
    "action=run%2E&actor=admin%40corp&ref=settings&before=42&limit=%31%30",
  )
  assert_eq(encoded.action_prefix, "run.")
  assert_eq(encoded.actor, "admin@corp")
  assert_eq(encoded.ref_id, "settings")
  assert_eq(encoded.before, "42")
  assert_eq(encoded.limit, 10)
}

///|
test "audit query rejects malformed or unknown parameters" {
  let invalid = [
    "action=",
    "action=%",
    "action=%2",
    "action=%ZZ",
    "action=run%20drop",
    "action=run%2Fdrop",
    "action=%00",
    "action=%7F",
    "action=%E4%B8%AD",
    "actor=admin+corp",
    "action=run;drop",
    "actor=a b",
    "ref=\"settings\"",
    "before=0",
    "before=-1",
    "before=abc",
    "before=12345678901234567890",
    "limit=0",
    "limit=201",
    "limit=1.5",
    "limit=abc",
    "unknown=1",
    "action=a&action=b",
    "action=a&action=b&limit=2",
    "action=a&%61ction=b",
    "unknown%31=1",
    "=value",
    "action",
    "action=a&",
  ]
  for query in invalid {
    let rejected = try {
      ignore(parse_audit_query(query))
      false
    } catch {
      Reject(422, "AUDIT_QUERY_INVALID") => true
      _ => false
    }
    assert_true(rejected)
  }
  let long = "action=" + "a".repeat(600)
  let rejected_long = try {
    ignore(parse_audit_query(long))
    false
  } catch {
    Reject(422, "AUDIT_QUERY_INVALID") => true
    _ => false
  }
  assert_true(rejected_long)
}

///|
test "audit page trims the probe row and derives the next cursor" {
  let rows : Array[Json] = [
    { "seq": 5, "cursor": "5", "action": "a" },
    { "seq": 4, "cursor": "4", "action": "b" },
    { "seq": 3, "cursor": "3", "action": "c" },
  ]
  let (items, cursor) = audit_page(rows, 2)
  assert_eq(items.length(), 2)
  assert_eq(s(items[0], "cursor"), "5")
  assert_eq(cursor, "4")

  let (all, no_cursor) = audit_page(rows, 3)
  assert_eq(all.length(), 3)
  assert_eq(no_cursor, "")

  let (empty, empty_cursor) = audit_page([], 50)
  assert_eq(empty.length(), 0)
  assert_eq(empty_cursor, "")
}

///|
test "audit page keeps the last item cursor when the probe row is exactly one" {
  let rows : Array[Json] = [{ "seq": 9, "cursor": "9" }]
  let (items, cursor) = audit_page(rows, 1)
  assert_eq(items.length(), 1)
  assert_eq(cursor, "")
  let rows2 : Array[Json] = [
    { "seq": 9, "cursor": "9" },
    { "seq": 8, "cursor": "8" },
  ]
  let (items2, cursor2) = audit_page(rows2, 1)
  assert_eq(items2.length(), 1)
  assert_eq(cursor2, "9")
}
