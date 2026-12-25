///|
test "csv export accept negotiation keeps JSON default and honors explicit text/csv" {
  assert_false(accepts_csv_export(""))
  assert_false(accepts_csv_export("application/json"))
  assert_false(accepts_csv_export("*/*"))
  assert_false(accepts_csv_export("text/*"))
  assert_false(accepts_csv_export("text/csvx"))
  assert_true(accepts_csv_export("text/csv"))
  assert_true(accepts_csv_export("TEXT/CSV; charset=utf-8"))
  assert_true(accepts_csv_export("application/json, text/csv;q=0.5"))
  assert_true(accepts_csv_export("text/csv;q=0.001"))
  assert_false(accepts_csv_export("text/csv;q=0"))
  assert_false(accepts_csv_export("text/csv;q=0.000"))
  assert_false(accepts_csv_export("text/csv;q=bogus"))
  assert_false(accepts_csv_export("text/csv;q=1.2"))
  assert_false(accepts_csv_export("text/csv;q=00"))
  assert_false(accepts_csv_export("text/csv;q=0.1234"))
}

///|
test "csv export headers mirror pagination metadata" {
  let audit : Json = {
    "rowCount": 2,
    "maxRows": 5000,
    "nextCursor": "9101",
    "hasMore": true,
    "truncated": false,
  }
  let audit_headers = csv_export_headers("/api/v1/audit/events/export", audit)
  let audit_map : Map[String, String] = Map([])
  for entry in audit_headers {
    audit_map[entry.0] = entry.1
  }
  assert_eq(audit_map["Content-Disposition"], "attachment; filename=\"audit-events.csv\"")
  assert_eq(audit_map["X-MB-Next-Cursor"], "9101")
  assert_eq(audit_map["X-MB-Has-More"], "true")
  assert_eq(audit_map["X-MB-Row-Count"], "2")
  assert_eq(audit_map["X-MB-Max-Rows"], "5000")
  assert_eq(audit_map["X-MB-Truncated"], "false")
  assert_false(audit_map.contains("X-MB-Retention-Days"))
  let alert : Json = {
    "rowCount": 1,
    "maxRows": 5000,
    "nextCursor": "",
    "hasMore": false,
    "truncated": false,
    "retentionDays": 30,
  }
  let alert_headers = csv_export_headers(
    "/api/v1/alerts/deliveries/export",
    alert,
  )
  let alert_map : Map[String, String] = Map([])
  for entry in alert_headers {
    alert_map[entry.0] = entry.1
  }
  assert_eq(alert_map["Content-Disposition"], "attachment; filename=\"alert-delivery-history.csv\"")
  assert_eq(alert_map["X-MB-Next-Cursor"], "")
  assert_eq(alert_map["X-MB-Has-More"], "false")
  assert_eq(alert_map["X-MB-Retention-Days"], "30")
}

///|
test "csv response chunks preserve every code unit and bound chunk size" {
  let small = "\u{FEFF}序号,时间\r\n1,2026-12-25T00:00:00Z\r\n"
  let small_chunks = csv_response_chunks(small)
  assert_eq(small_chunks.length(), 1)
  assert_eq(small_chunks[0], small)
  let long = StringBuilder()
  long.write_string("\u{FEFF}序号,时间\r\n")
  for i in 0..<2000 {
    long.write_string(i.to_string())
    long.write_string(",2026-12-25T00:00:00Z\r\n")
  }
  let payload = long.to_string()
  let chunks = csv_response_chunks(payload)
  assert_true(chunks.length() > 1)
  assert_eq(chunks.join(""), payload)
  for chunk in chunks {
    assert_true(chunk.length() <= 32768 + 64)
  }
}