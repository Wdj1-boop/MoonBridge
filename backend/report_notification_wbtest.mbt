///|
test "report notification list uses one statement for rows total and unread" {
  let sql = report_notification_list_sql()
  let predicate = report_notification_list_predicate()
  assert_true(sql.contains(predicate))
  // Rows, filtered total and the caller-scoped unread counter all live in the
  // same statement.
  assert_true(sql.contains("as schedule_name"))
  assert_true(sql.contains("as subscribed"))
  assert_true(sql.contains("as total"))
  assert_true(sql.contains("as unread"))
  assert_true(sql.contains("jsonb_build_object('rows'"))
  assert_true(sql.contains("n.binding=($1::jsonb->>'binding')::uuid"))
  assert_true(sql.contains("n.department=$1::jsonb->>'department'"))
  assert_true(sql.contains("n.status='UNREAD'"))
  assert_true(sql.contains("jsonb_agg(jsonb_build_object('id',id,'notificationId',id"))
  assert_false(sql.contains(";"))
  // The filtered predicate appears once (shared CTE) and the notifications
  // table is only read twice: filtered rows and the unread counter.
  assert_eq(sql.split(predicate).collect().length(), 2)
  assert_eq(sql.split("from bridge.report_notifications").collect().length(), 3)
}

///|
test "report notification payload maps combined query result" {
  let result : Json = {
    "rows": [
      {
        "id": "11111111-1111-1111-1111-111111111111",
        "notificationId": "11111111-1111-1111-1111-111111111111",
        "scheduleId": "22222222-2222-2222-2222-222222222222",
        "scheduleName": "月度经营",
        "runId": "33333333-3333-3333-3333-333333333333",
        "kind": "SCHEDULE",
        "title": "定时报表已生成",
        "content": "已按您的当前权限生成，可打开报表中心查看。",
        "payload": { "scheduleId": "22222222-2222-2222-2222-222222222222" },
        "status": "UNREAD",
        "createdAt": "2026-12-20T00:00:00Z",
        "readAt": @json.null,
        "subscribed": true,
      },
    ],
    "total": 3,
    "unread": 2,
  }
  let payload = report_notification_list_payload(result, 1, 20)
  assert_eq(n(payload, "total"), 3)
  assert_eq(n(payload, "unread"), 2)
  assert_eq(n(payload, "page"), 1)
  assert_eq(n(payload, "pageSize"), 20)
  assert_eq(n(payload, "pageCount"), 1)
  let items = arr(get(payload, "items"))
  assert_eq(items.length(), 1)
  assert_eq(s(items[0], "title"), "定时报表已生成")
  assert_eq(arr(get(payload, "notifications")).length(), 1)
  assert_true(flag(items[0], "subscribed"))
  assert_eq(get(items[0], "readAt"), @json.null)
  let empty_result : Json = { "rows": [], "total": 0, "unread": 0 }
  let empty = report_notification_list_payload(empty_result, 2, 50)
  assert_eq(arr(get(empty, "items")).length(), 0)
  assert_eq(n(empty, "total"), 0)
  assert_eq(n(empty, "unread"), 0)
  assert_eq(n(empty, "pageCount"), 1)
}
