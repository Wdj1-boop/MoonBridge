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

///|
test "audit export query defaults, limits and encoded filters" {
  let defaults = parse_audit_export_query("")
  assert_eq(defaults.action_prefix, "")
  assert_eq(defaults.actor, "")
  assert_eq(defaults.ref_id, "")
  assert_eq(defaults.before, "")
  assert_eq(defaults.limit, 5000)

  let full = parse_audit_export_query(
    "action=audit.&actor=admin%40corp&ref=settings&before=42&limit=5000",
  )
  assert_eq(full.action_prefix, "audit.")
  assert_eq(full.actor, "admin@corp")
  assert_eq(full.ref_id, "settings")
  assert_eq(full.before, "42")
  assert_eq(full.limit, 5000)

  let small = parse_audit_export_query("limit=2&before=7")
  assert_eq(small.limit, 2)
  assert_eq(small.before, "7")

  for query in [
    "limit=0",
    "limit=5001",
    "limit=99999",
    "limit=abc",
    "before=0",
    "before=abc",
    "limit=2&limit=3",
    "before=1&before=2",
    "action=a&action=b",
    "unknown=1",
    "action=",
    "action=a&",
    "action=%",
    "action=%ZZ",
    "actor=admin+corp",
    "action=%E4%B8%AD",
  ] {
    let rejected = try {
      ignore(parse_audit_export_query(query))
      false
    } catch {
      Reject(422, "AUDIT_QUERY_INVALID") => true
      _ => false
    }
    assert_true(rejected)
  }
  let long = "action=" + "a".repeat(600)
  let rejected_long = try {
    ignore(parse_audit_export_query(long))
    false
  } catch {
    Reject(422, "AUDIT_QUERY_INVALID") => true
    _ => false
  }
  assert_true(rejected_long)
}

///|
test "audit CSV escaping, formula neutralization and detail rendering" {
  let events : Array[Json] = [
    {
      "seq": 9001,
      "cursor": "9001",
      "at": "2026-12-23T00:00:00Z",
      "actor": "admin@corp",
      "ref": "settings",
      "action": "audit.view",
      "details": "=cmd|' /C calc'!A0",
    },
    {
      "seq": 9000,
      "cursor": "9000",
      "at": "2026-12-22T23:59:59Z",
      "actor": "worker",
      "ref": "run,1",
      "action": "audit.export",
      "details": { "nested": "x,y" },
    },
    {
      "seq": 8999,
      "cursor": "8999",
      "at": "2026-12-22T23:59:58Z",
      "actor": "",
      "ref": "",
      "action": "audit.empty",
      "details": @json.null,
    },
  ]
  let csv = audit_events_csv(events)
  assert_true(
    csv.has_prefix("\u{FEFF}序号,时间,动作,操作账号,关联资源,详情\r\n"),
  )
  assert_true(csv.contains("'=cmd|' /C calc'!A0"))
  assert_true(csv.contains("\"{\"\"nested\"\":\"\"x,y\"\"}\""))
  assert_true(csv.contains("\"run,1\""))
  assert_eq(csv.trim_end().split("\r\n").count(), 4)
  let empty = audit_events_csv([])
  assert_eq(empty, "\u{FEFF}序号,时间,动作,操作账号,关联资源,详情\r\n")
}

///|
test "audit CSV uses sequence fallback when no cursor is present" {
  let row : Json = {
    "seq": 42,
    "at": "2026-12-23T00:00:00Z",
    "actor": "admin",
    "ref": "ref",
    "action": "run.create",
    "details": @json.null,
  }
  let csv = audit_events_csv([row])
  assert_true(csv.contains("42,2026-12-23T00:00:00Z,run.create,admin,ref,\r\n"))
}

///|
test "audit query date range validates calendar dates and bounds" {
  assert_true(audit_date_valid("2026-12-31"))
  assert_true(audit_date_valid("2028-02-29"))
  assert_false(audit_date_valid("2026-02-29"))
  assert_false(audit_date_valid("2100-02-29"))
  assert_eq(audit_next_date("2026-12-31"), "2027-01-01")
  assert_eq(audit_next_date("2028-02-28"), "2028-02-29")
  assert_eq(audit_next_date("2028-02-29"), "2028-03-01")
  assert_eq(audit_next_date("2100-02-28"), "2100-03-01")

  let q = parse_audit_query("from=2026-12-01&to=2026-12-23&action=audit.")
  assert_eq(q.from_date, "2026-12-01")
  assert_eq(q.to_date, "2026-12-23")
  let args = audit_query_args(q)
  assert_eq(s(args, "from"), "2026-12-01")
  assert_eq(s(args, "to"), "2026-12-23")
  assert_eq(s(args, "fromAt"), "2026-12-01T00:00:00Z")
  assert_eq(s(args, "toAt"), "2026-12-24T00:00:00Z")

  let range_export = parse_audit_export_query("from=2028-02-29&to=2100-12-31")
  assert_eq(range_export.from_date, "2028-02-29")
  assert_eq(range_export.to_date, "2100-12-31")
  let export_args = audit_query_args(range_export)
  assert_eq(s(export_args, "fromAt"), "2028-02-29T00:00:00Z")
  assert_eq(s(export_args, "toAt"), "2101-01-01T00:00:00Z")

  let lower_only = parse_audit_query("from=2026-12-31")
  assert_eq(lower_only.from_date, "2026-12-31")
  assert_eq(lower_only.to_date, "")
  let lower_args = audit_query_args(lower_only)
  assert_eq(s(lower_args, "fromAt"), "2026-12-31T00:00:00Z")
  assert_eq(s(lower_args, "toAt"), "")

  let upper_only = parse_audit_query("to=2026-01-31")
  assert_eq(upper_only.from_date, "")
  assert_eq(upper_only.to_date, "2026-01-31")
  let upper_args = audit_query_args(upper_only)
  assert_eq(s(upper_args, "fromAt"), "")
  assert_eq(s(upper_args, "toAt"), "2026-02-01T00:00:00Z")

  let encoded = parse_audit_query("from=2026-12-01&to=2026-12-01")
  assert_eq(encoded.from_date, "2026-12-01")
  assert_eq(encoded.to_date, "2026-12-01")
}

///|
test "audit query rejects malformed or reversed date ranges" {
  for query in [
    "from=2026-02-29",
    "to=2026-02-30",
    "from=2028-02-30",
    "from=2100-02-29",
    "from=2101-01-01",
    "to=1969-12-31",
    "from=2026-13-01",
    "from=2026-00-10",
    "from=2026-01-00",
    "from=2026-1-01",
    "from=20260101",
    "from=2026-12-01T00:00:00Z",
    "from=2026-12-32",
    "from=2026-12-01&to=2026-11-30",
    "from=2026-12-01&to=2026-12-01&from=2026-12-01",
    "from=",
    "to=",
    "from=%E4%B8%AD",
    "from=2026-12-01+",
    "from=2026-12-01&to=2026-12-02&unknown=1",
  ] {
    let rejected = try {
      ignore(parse_audit_query(query))
      false
    } catch {
      Reject(422, "AUDIT_QUERY_INVALID") => true
      _ => false
    }
    assert_true(rejected)
    let rejected_export = try {
      ignore(parse_audit_export_query(query))
      false
    } catch {
      Reject(422, "AUDIT_QUERY_INVALID") => true
      _ => false
    }
    assert_true(rejected_export)
  }
}
