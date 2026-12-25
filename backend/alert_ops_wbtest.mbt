///|
test "alert delivery code validation accepts only uppercase alert codes" {
  for valid in ["DEAD_LETTERS", "QUEUE_AGE", "MODEL_BUDGET_EXCEEDED", "A1"] {
    assert_true(alert_delivery_code_valid(valid))
  }
  for invalid in [
    "",
    "dead_letters",
    "DEAD-LETTERS",
    "DEAD LETTERS",
    "1DEAD",
    "_DEAD",
    "DEAD.LETTERS",
    "DEAD/LETTERS",
    "DEAD\nLETTERS",
    "A" + "B".repeat(64),
  ] {
    assert_false(alert_delivery_code_valid(invalid))
  }
}

///|
test "alert delivery state reflects lifecycle, retry budget and resolution" {
  assert_eq(
    alert_delivery_state({ "active": false, "attempts": 0 }),
    "resolved",
  )
  assert_eq(
    alert_delivery_state({
      "active": true,
      "attempts": 3,
      "notifiedAt": "2026-12-25T00:00:00Z",
    }),
    "delivered",
  )
  assert_eq(
    alert_delivery_state({
      "active": true,
      "attempts": ALERT_WEBHOOK_MAX_ATTEMPTS,
      "notifiedAt": null,
    }),
    "exhausted",
  )
  assert_eq(
    alert_delivery_state({
      "active": true,
      "attempts": ALERT_WEBHOOK_MAX_ATTEMPTS - 1,
      "notifiedAt": null,
    }),
    "pending",
  )
  assert_eq(alert_delivery_state({ "active": true, "attempts": 0 }), "pending")
}

///|
test "alert delivery history totals sum hourly buckets defensively" {
  let empty = alert_history_totals(Json::array([]))
  assert_eq(n(empty, "notified"), 0)
  assert_eq(n(empty, "failed"), 0)
  assert_eq(n(empty, "exhausted"), 0)
  assert_eq(n(empty, "resolved"), 0)
  assert_eq(n(empty, "requeued"), 0)
  // A non-array payload (for example a malformed response) counts as empty
  // instead of raising or inflating the trend.
  let malformed = alert_history_totals("not-an-array")
  assert_eq(n(malformed, "notified"), 0)
  let buckets : Json = [
    {
      "hour": "2026-12-23T00:00:00Z",
      "notified": 2,
      "failed": 3,
      "exhausted": 1,
      "resolved": 1,
      "requeued": 0,
    },
    {
      "hour": "2026-12-23T01:00:00Z",
      "notified": 1,
      "failed": 0,
      "exhausted": 0,
      "resolved": 2,
      "requeued": 1,
    },
    // Missing and non-numeric fields contribute zero.
    { "hour": "2026-12-23T02:00:00Z", "notified": "two" },
  ]
  let totals = alert_history_totals(buckets)
  assert_eq(n(totals, "notified"), 3)
  assert_eq(n(totals, "failed"), 3)
  assert_eq(n(totals, "exhausted"), 1)
  assert_eq(n(totals, "resolved"), 3)
  assert_eq(n(totals, "requeued"), 1)
}

///|
test "alert delivery requeue rejects missing, resolved and in-flight rows" {
  assert_eq(alert_delivery_retry_error(@json.null), "NOT_FOUND")
  assert_eq(
    alert_delivery_retry_error({
      "active": false,
      "inFlight": false,
    }),
    "ALERT_DELIVERY_INACTIVE",
  )
  assert_eq(
    alert_delivery_retry_error({
      "active": true,
      "inFlight": true,
    }),
    "ALERT_DELIVERY_IN_FLIGHT",
  )
  assert_eq(
    alert_delivery_retry_error({
      "active": true,
      "inFlight": false,
    }),
    "",
  )
  // Missing fields fail closed as inactive instead of allowing a requeue.
  assert_eq(alert_delivery_retry_error({}), "ALERT_DELIVERY_INACTIVE")
}

///|
test "alert delivery failure codes distinguish status, reachability and exhaustion" {
  assert_true(alert_webhook_success(200))
  assert_true(alert_webhook_success(204))
  assert_true(alert_webhook_success(299))
  assert_false(alert_webhook_success(199))
  assert_false(alert_webhook_success(300))
  assert_false(alert_webhook_success(0))

  assert_eq(alert_delivery_failure_code(200, 1), "")
  assert_eq(alert_delivery_failure_code(503, 1), "DELIVERY_HTTP_503")
  assert_eq(alert_delivery_failure_code(404, 2), "DELIVERY_HTTP_404")
  assert_eq(alert_delivery_failure_code(0, 1), "DELIVERY_UNREACHABLE")
  assert_eq(alert_delivery_failure_code(0, 5), "DELIVERY_UNREACHABLE")
  assert_eq(
    alert_delivery_failure_code(503, ALERT_WEBHOOK_MAX_ATTEMPTS),
    "DELIVERY_EXHAUSTED",
  )
  assert_eq(
    alert_delivery_failure_code(0, ALERT_WEBHOOK_MAX_ATTEMPTS),
    "DELIVERY_EXHAUSTED",
  )
}

///|
test "alert webhook status reports configured and invalid states without secrets" {
  let off = alert_webhook_status_json("", "")
  assert_false(flag(off, "configured"))
  assert_true(flag(off, "valid"))
  assert_eq(s(off, "reason"), "")

  let token = "alert-webhook-token-1234567890"
  let ready = alert_webhook_status_json(
    "  https://hooks.example.test/alerts  ",
    "  " + token + "  ",
  )
  assert_true(flag(ready, "configured"))
  assert_true(flag(ready, "valid"))
  assert_eq(s(ready, "reason"), "")
  assert_false(ready.stringify().contains("hooks.example.test"))
  assert_false(ready.stringify().contains(token))

  let bad_url = alert_webhook_status_json(
    "http://hooks.example.test/alerts",
    token,
  )
  assert_true(flag(bad_url, "configured"))
  assert_false(flag(bad_url, "valid"))
  assert_eq(s(bad_url, "reason"), "URL_INVALID")

  let bad_token = alert_webhook_status_json(
    "https://hooks.example.test/alerts",
    "short",
  )
  assert_true(flag(bad_token, "configured"))
  assert_false(flag(bad_token, "valid"))
  assert_eq(s(bad_token, "reason"), "TOKEN_INVALID")
}

///|
test "alert delivery query defaults and valid filters" {
  let empty = parse_alert_delivery_query("")
  assert_eq(empty.code, "")
  assert_eq(empty.event, "")
  assert_eq(empty.before, "")
  assert_eq(empty.limit, 50)
  assert_eq(s(alert_delivery_query_args(empty), "code"), "")
  assert_eq(s(alert_delivery_query_args(empty), "event"), "")
  assert_eq(s(alert_delivery_query_args(empty), "before"), "")
  assert_eq(n(alert_delivery_query_args(empty), "limit"), 50)

  let q = parse_alert_delivery_query("code=DEAD_LETTERS&event=failed")
  assert_eq(q.code, "DEAD_LETTERS")
  assert_eq(q.event, "failed")
  assert_eq(q.before, "")
  assert_eq(q.limit, 50)
  let args = alert_delivery_query_args(q)
  assert_eq(s(args, "code"), "DEAD_LETTERS")
  assert_eq(s(args, "event"), "failed")
  assert_eq(s(args, "before"), "")
  assert_eq(n(args, "limit"), 50)

  let paged = parse_alert_delivery_query(
    "code=DEAD_LETTERS&event=failed&before=42&limit=200",
  )
  assert_eq(paged.code, "DEAD_LETTERS")
  assert_eq(paged.event, "failed")
  assert_eq(paged.before, "42")
  assert_eq(paged.limit, 200)
  let paged_args = alert_delivery_query_args(paged)
  assert_eq(s(paged_args, "before"), "42")
  assert_eq(n(paged_args, "limit"), 200)
  let decoded_page = parse_alert_delivery_query(
    "before=%31%32%33&limit=1",
  )
  assert_eq(decoded_page.before, "123")
  assert_eq(decoded_page.limit, 1)

  let encoded = parse_alert_delivery_query(
    "code=QA%5FALERT%5FHISTORY&event=noti%66ied",
  )
  assert_eq(encoded.code, "QA_ALERT_HISTORY")
  assert_eq(encoded.event, "notified")
  let code_only = parse_alert_delivery_query("code=QUEUE_AGE")
  assert_eq(code_only.code, "QUEUE_AGE")
  assert_eq(code_only.event, "")
  let event_only = parse_alert_delivery_query("event=requeued")
  assert_eq(event_only.code, "")
  assert_eq(event_only.event, "requeued")
}

///|
test "alert delivery query rejects malformed or unknown filters" {
  let invalid = [
    "code=",
    "code=dead_letters",
    "code=DEAD-LETTERS",
    "code=1DEAD",
    "code=%",
    "code=%2",
    "code=%ZZ",
    "code=%00",
    "code=%7F",
    "code=%E4%B8%AD",
    "code=DEAD+LETTERS",
    "event=",
    "event=unknown",
    "event=FAILED",
    "event=%",
    "event=noti+ied",
    "unknown=1",
    "code=DEAD_LETTERS&code=QUEUE_AGE",
    "code=DEAD_LETTERS&%63ode=QUEUE_AGE",
    "event=failed&event=notified",
    "before=",
    "before=0",
    "before=-1",
    "before=abc",
    "before=1.5",
    "before=12345678901234567890",
    "before=%31+2",
    "limit=",
    "limit=0",
    "limit=201",
    "limit=1000",
    "limit=abc",
    "limit=1.5",
    "before=1&before=2",
    "limit=10&limit=20",
    "=value",
    "code",
    "code=DEAD_LETTERS&",
  ]
  for query in invalid {
    let rejected = try {
      ignore(parse_alert_delivery_query(query))
      false
    } catch {
      Reject(422, "ALERT_QUERY_INVALID") => true
      _ => false
    }
    assert_true(rejected)
  }
  let long = "code=" + "A".repeat(200)
  let rejected_long = try {
    ignore(parse_alert_delivery_query(long))
    false
  } catch {
    Reject(422, "ALERT_QUERY_INVALID") => true
    _ => false
  }
  assert_true(rejected_long)
}

///|
test "alert history page returns at most limit rows and a trailing cursor" {
  let (empty, empty_cursor) = alert_history_page([], 50)
  assert_eq(empty.length(), 0)
  assert_eq(empty_cursor, "")

  let first : Json = { "cursor": "101", "event": "notified" }
  let second : Json = { "cursor": "100", "event": "failed" }
  let third : Json = { "cursor": "99", "event": "exhausted" }
  let (exact, exact_cursor) = alert_history_page([first, second], 2)
  assert_eq(exact.length(), 2)
  assert_eq(exact_cursor, "")

  let (page, cursor) = alert_history_page([first, second, third], 2)
  assert_eq(page.length(), 2)
  assert_eq(s(page[0], "cursor"), "101")
  assert_eq(s(page[1], "cursor"), "100")
  assert_eq(cursor, "100")

  let (single, single_cursor) = alert_history_page([first, second, third], 3)
  assert_eq(single.length(), 3)
  assert_eq(single_cursor, "")

  // A malformed row missing its cursor fails closed with no continuation.
  let (missing, missing_cursor) = alert_history_page([{}, {}], 1)
  assert_eq(missing.length(), 1)
  assert_eq(missing_cursor, "")
}

///|
test "alert history export query accepts filters and cursor paging" {
  let q = parse_alert_history_export_query("code=DEAD_LETTERS&event=failed")
  assert_eq(q.code, "DEAD_LETTERS")
  assert_eq(q.event, "failed")
  assert_eq(q.before, "")
  assert_eq(q.limit, 5000)
  let empty = parse_alert_history_export_query("")
  assert_eq(empty.code, "")
  assert_eq(empty.event, "")
  assert_eq(empty.limit, 5000)
  let decoded = parse_alert_history_export_query(
    "code=QA%5FALERT&event=noti%66ied",
  )
  assert_eq(decoded.code, "QA_ALERT")
  assert_eq(decoded.event, "notified")
  let paged = parse_alert_history_export_query(
    "code=DEAD_LETTERS&before=12345&limit=2",
  )
  assert_eq(paged.before, "12345")
  assert_eq(paged.limit, 2)
  let upper = parse_alert_history_export_query("limit=5000")
  assert_eq(upper.limit, 5000)
  for query in [
    "before=0",
    "before=abc",
    "limit=0",
    "limit=5001",
    "limit=abc",
    "before=1&before=2",
    "limit=10&limit=20",
    "code=DEAD_LETTERS&code=QUEUE_AGE",
    "event=failed&event=notified",
    "unknown=1",
    "code=",
    "event=",
    "code=dead_letters",
    "event=unknown",
    "code=DEAD_LETTERS&",
  ] {
    let rejected = try {
      ignore(parse_alert_history_export_query(query))
      false
    } catch {
      Reject(422, "ALERT_QUERY_INVALID") => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "alert history csv escapes cells and neutralizes formula injection" {
  assert_eq(alert_csv_cell("plain"), "plain")
  assert_eq(alert_csv_cell("a,b"), "\"a,b\"")
  assert_eq(alert_csv_cell("a\"b"), "\"a\"\"b\"")
  assert_eq(alert_csv_cell("line1\nline2"), "\"line1\nline2\"")
  assert_eq(alert_csv_cell("=SUM(A1)"), "'=SUM(A1)")
  assert_eq(alert_csv_cell("+1"), "'+1")
  assert_eq(alert_csv_cell("-1"), "'-1")
  assert_eq(alert_csv_cell("@cmd"), "'@cmd")
  assert_eq(alert_csv_cell("=a,b"), "\"'=a,b\"")
  assert_eq(alert_csv_cell(""), "")
  assert_eq(alert_csv_cell("\tlead"), "'\tlead")
}

///|
test "alert history csv renders header and metadata rows without secrets" {
  let rows : Array[Json] = [
    {
      "at": "2026-12-25T01:02:03Z",
      "code": "DEAD_LETTERS",
      "event": "failed",
      "attempt": 2,
      "error": "DELIVERY_HTTP_503",
      "notificationId": "11111111-1111-4111-8111-111111111111",
    },
    {
      "at": "2026-12-25T00:00:00Z",
      "code": "QA_CUSTOM",
      "event": "requeued",
      "attempt": 0,
      "error": "",
      "notificationId": "22222222-2222-4222-8222-222222222222",
    },
  ]
  let csv = alert_history_csv(rows)
  assert_true(
    csv.has_prefix(
      "\u{FEFF}时间,告警码,告警名称,事件,事件说明,尝试次数,错误码,错误说明,通知编号\r\n",
    ),
  )
  assert_true(
    csv.contains(
      "DEAD_LETTERS,发件箱存在未处理死信,failed,投递失败,2,DELIVERY_HTTP_503,Webhook 返回 HTTP 503,11111111-1111-4111-8111-111111111111",
    ),
  )
  assert_true(
    csv.contains(
      "QA_CUSTOM,运行指标触发告警,requeued,重新通知,0,,,22222222-2222-4222-8222-222222222222",
    ),
  )
  assert_true(csv.has_suffix("\r\n"))
  assert_eq(csv.split("\r\n").count(), 4)
  assert_false(csv.contains("alert-webhook"))
  let empty = alert_history_csv([])
  assert_eq(empty.split("\r\n").count(), 2)
  assert_true(empty.has_prefix("\u{FEFF}时间,告警码"))
}

///|
test "alert history export bounds rows and returns a continuation cursor" {
  let rows : Array[Json] = [
    { "code": "A", "cursor": "3" },
    { "code": "B", "cursor": "2" },
    { "code": "C", "cursor": "1" },
  ]
  let (all, all_truncated, all_cursor) = alert_history_export_page(rows, 5)
  assert_eq(all.length(), 3)
  assert_false(all_truncated)
  assert_eq(all_cursor, "")
  let (some, some_truncated, some_cursor) = alert_history_export_page(rows, 2)
  assert_eq(some.length(), 2)
  assert_true(some_truncated)
  assert_eq(some_cursor, "2")
  assert_eq(s(some[0], "code"), "A")
  let (exact, exact_truncated, exact_cursor) = alert_history_export_page(rows, 3)
  assert_eq(exact.length(), 3)
  assert_false(exact_truncated)
  assert_eq(exact_cursor, "")
  let (none, none_truncated, none_cursor) = alert_history_export_page(rows, 0)
  assert_eq(none.length(), 0)
  assert_true(none_truncated)
  assert_eq(none_cursor, "")
  let (empty, empty_truncated, empty_cursor) = alert_history_export_page([], 0)
  assert_eq(empty.length(), 0)
  assert_false(empty_truncated)
  assert_eq(empty_cursor, "")
  // A malformed truncated row without a cursor fails closed with no continuation.
  let (missing, missing_truncated, missing_cursor) = alert_history_export_page(
    [{}, {}],
    1,
  )
  assert_eq(missing.length(), 1)
  assert_true(missing_truncated)
  assert_eq(missing_cursor, "")
}

///|
test "alert delivery query parses inclusive UTC date range filters" {
  let empty = parse_alert_delivery_query("")
  assert_eq(empty.from_date, "")
  assert_eq(empty.to_date, "")
  let empty_args = alert_delivery_query_args(empty)
  assert_eq(s(empty_args, "from"), "")
  assert_eq(s(empty_args, "to"), "")
  assert_eq(s(empty_args, "fromAt"), "")
  assert_eq(s(empty_args, "toAt"), "")

  let q = parse_alert_delivery_query("from=2026-12-01&to=2026-12-23")
  assert_eq(q.from_date, "2026-12-01")
  assert_eq(q.to_date, "2026-12-23")
  let args = alert_delivery_query_args(q)
  assert_eq(s(args, "from"), "2026-12-01")
  assert_eq(s(args, "to"), "2026-12-23")
  assert_eq(s(args, "fromAt"), "2026-12-01T00:00:00Z")
  assert_eq(s(args, "toAt"), "2026-12-24T00:00:00Z")

  let decoded = parse_alert_delivery_query(
    "from=2026%2D12%2D01&to=2026%2D12%2D31",
  )
  assert_eq(decoded.from_date, "2026-12-01")
  assert_eq(decoded.to_date, "2026-12-31")
  assert_eq(
    s(alert_delivery_query_args(decoded), "toAt"),
    "2027-01-01T00:00:00Z",
  )

  let single = parse_alert_delivery_query("from=2024-02-29&to=2024-02-29")
  assert_eq(single.from_date, "2024-02-29")
  assert_eq(single.to_date, "2024-02-29")
  assert_eq(
    s(alert_delivery_query_args(single), "fromAt"),
    "2024-02-29T00:00:00Z",
  )
  assert_eq(
    s(alert_delivery_query_args(single), "toAt"),
    "2024-03-01T00:00:00Z",
  )

  let from_only = parse_alert_delivery_query("from=2026-12-01")
  assert_eq(from_only.from_date, "2026-12-01")
  assert_eq(from_only.to_date, "")
  assert_eq(
    s(alert_delivery_query_args(from_only), "fromAt"),
    "2026-12-01T00:00:00Z",
  )
  assert_eq(s(alert_delivery_query_args(from_only), "toAt"), "")

  let export_q = parse_alert_history_export_query(
    "code=DEAD_LETTERS&event=failed&from=2026-12-01&to=2026-12-23&before=42&limit=10",
  )
  assert_eq(export_q.code, "DEAD_LETTERS")
  assert_eq(export_q.event, "failed")
  assert_eq(export_q.from_date, "2026-12-01")
  assert_eq(export_q.to_date, "2026-12-23")
  assert_eq(export_q.before, "42")
  assert_eq(export_q.limit, 10)
}

///|
test "alert delivery query rejects malformed or reversed UTC date ranges" {
  for query in [
    "from=",
    "to=",
    "from=2026-1-1",
    "from=2026-12-1",
    "from=2026-02-30",
    "from=2026-13-01",
    "to=2026-00-10",
    "to=2026-12-32",
    "from=1969-12-31",
    "to=2101-01-01",
    "from=2026-12-23&to=2026-12-01",
    "from=2026-12-01&from=2026-12-02",
    "to=2026-12-01&to=2026-12-02",
    "from=2026-12-01T00:00:00Z",
    "from=2026/12/01",
    "from=abcdefghij",
    "from=2026-12-01&unknown=1",
    "code=DEAD_LETTERS&from=2026-12-23&to=2026-12-01",
  ] {
    let rejected = try {
      ignore(parse_alert_delivery_query(query))
      false
    } catch {
      Reject(422, "ALERT_QUERY_INVALID") => true
      _ => false
    }
    assert_true(rejected)
  }
  let export_rejected = try {
    ignore(parse_alert_history_export_query("from=2026-12-23&to=2026-12-01"))
    false
  } catch {
    Reject(422, "ALERT_QUERY_INVALID") => true
    _ => false
  }
  assert_true(export_rejected)
}
