///|
test "outbox query defaults and valid filters" {
  let empty = parse_outbox_query("")
  assert_eq(empty.status, "dead")
  assert_eq(empty.before, "")
  assert_eq(empty.limit, 50)

  let q = parse_outbox_query("status=pending&before=42&limit=100")
  assert_eq(q.status, "pending")
  assert_eq(q.before, "42")
  assert_eq(q.limit, 100)

  let args = outbox_query_args(q)
  assert_eq(s(args, "status"), "pending")
  assert_eq(s(args, "before"), "42")
  assert_eq(n(args, "limit"), 100)

  let encoded = parse_outbox_query(
    "status=%64elivered&before=7&limit=%31%30",
  )
  assert_eq(encoded.status, "delivered")
  assert_eq(encoded.before, "7")
  assert_eq(encoded.limit, 10)
}

///|
test "outbox query rejects malformed or unknown parameters" {
  let invalid = [
    "status=",
    "status=all",
    "status=DEAD",
    "status=%",
    "status=%2",
    "status=%ZZ",
    "status=dead%20",
    "status=%00",
    "status=%7F",
    "status=%E4%B8%AD",
    "status=de+ad",
    "before=0",
    "before=-1",
    "before=abc",
    "before=12345678901234567890",
    "limit=0",
    "limit=201",
    "limit=1.5",
    "limit=abc",
    "limit=1234",
    "unknown=1",
    "status=dead&status=pending",
    "status=dead&%73tatus=pending",
    "=value",
    "status",
    "status=dead&",
  ]
  for query in invalid {
    let rejected = try {
      ignore(parse_outbox_query(query))
      false
    } catch {
      Reject(422, "OUTBOX_QUERY_INVALID") => true
      _ => false
    }
    assert_true(rejected)
  }
  let long = "status=" + "a".repeat(300)
  let rejected_long = try {
    ignore(parse_outbox_query(long))
    false
  } catch {
    Reject(422, "OUTBOX_QUERY_INVALID") => true
    _ => false
  }
  assert_true(rejected_long)
}

///|
test "outbox page trims the probe row and derives the next cursor" {
  let rows : Array[Json] = [
    { "seq": 9, "cursor": "9" },
    { "seq": 8, "cursor": "8" },
    { "seq": 7, "cursor": "7" },
  ]
  let (items, cursor) = outbox_page(rows, 2)
  assert_eq(items.length(), 2)
  assert_eq(s(items[0], "cursor"), "9")
  assert_eq(cursor, "8")

  let (all, none) = outbox_page(rows, 3)
  assert_eq(all.length(), 3)
  assert_eq(none, "")

  let (empty, empty_cursor) = outbox_page([], 50)
  assert_eq(empty.length(), 0)
  assert_eq(empty_cursor, "")
}

///|
test "outbox redrive only accepts an undelivered dead event" {
  assert_eq(outbox_redrive_error(@json.null), "NOT_FOUND")
  assert_eq(
    outbox_redrive_error({
      "dead": true,
      "delivered": "2026-12-24T00:00:00Z",
    }),
    "OUTBOX_ALREADY_DELIVERED",
  )
  assert_eq(
    outbox_redrive_error({ "dead": false, "delivered": null }),
    "OUTBOX_NOT_DEAD",
  )
  assert_eq(
    outbox_redrive_error({ "dead": true, "delivered": null }),
    "",
  )
  // Missing delivered/dead fields fail closed as a non-dead row.
  assert_eq(outbox_redrive_error({}), "OUTBOX_NOT_DEAD")
}
