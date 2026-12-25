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
