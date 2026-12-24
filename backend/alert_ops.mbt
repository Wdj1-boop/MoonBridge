///|
/// Operator workbench helpers for the external alert webhook.
///
/// Operators inspect each alert episode (state, attempts, last attempt time and
/// last error) and can requeue an active episode after fixing the webhook.
/// Requeue always starts a new notification id and resets the retry budget; an
/// in-flight or already resolved delivery is rejected with an explicit
/// conflict. Viewing and requeueing are both audited.

///|
fn alert_delivery_code_valid(code : String) -> Bool {
  let length = code.length()
  if length < 1 || length > 64 {
    return false
  }
  let chars = code.to_array()
  let first = chars[0]
  if first < 'A' || first > 'Z' {
    return false
  }
  for c in chars {
    if !((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') {
      return false
    }
  }
  true
}

///|
fn alert_delivery_state(row : Json) -> String {
  if !flag(row, "active") {
    "resolved"
  } else if get(row, "notifiedAt") != @json.null {
    "delivered"
  } else if n(row, "attempts") >= ALERT_WEBHOOK_MAX_ATTEMPTS {
    "exhausted"
  } else {
    "pending"
  }
}

///|
/// A delivery may be requeued only while its alert is still firing and no
/// worker currently holds a live lease on it.
fn alert_delivery_retry_error(row : Json) -> String {
  if row == @json.null {
    "NOT_FOUND"
  } else if !flag(row, "active") {
    "ALERT_DELIVERY_INACTIVE"
  } else if flag(row, "inFlight") {
    "ALERT_DELIVERY_IN_FLIGHT"
  } else {
    ""
  }
}

///|
fn alert_deliveries(a : Json) -> Json raise {
  console_only(a)
  need(a, "operate")
  let rows = db(
    (
      #|select coalesce(jsonb_agg(jsonb_build_object(
      #|  'code', code, 'severity', severity, 'active', active,
      #|  'notificationId', episode::text,
      #|  'firstSeen', first_seen, 'lastSeen', last_seen,
      #|  'attempts', attempts, 'due', due, 'lease', lease,
      #|  'lastAttemptAt', last_attempt_at, 'notifiedAt', notified_at,
      #|  'lastError', last_error,
      #|  'metric', payload->>'metric',
      #|  'value', payload->'value', 'threshold', payload->'threshold',
      #|  'inFlight', (lease is not null and lease > now())
      #|) order by last_seen desc, code),'[]'::jsonb)
      #|from (
      #|  select * from bridge.alert_deliveries
      #|  order by active desc, last_seen desc, code limit 200
      #|) t
    ),
  )
  let items = arr(rows).map(row => join(row, { "state": alert_delivery_state(row) }))
  let summary = alert_delivery_summary()
  event(s(a, "subject"), "alerts", "alert.delivery.view", details={
    "returned": items.length(),
  })
  {
    "items": Json::array(items),
    "summary": summary,
    "attemptLimit": ALERT_WEBHOOK_MAX_ATTEMPTS,
    "maxItems": 200,
  }
}

///|
fn retry_alert_delivery(a : Json, code : String, b : Json) -> Json raise {
  console_only(a)
  need(a, "operate")
  exact(b, [])
  check(alert_delivery_code_valid(code), 404, "NOT_FOUND")
  let row = db(
    (
      #|select jsonb_build_object(
      #|  'code', code, 'severity', severity, 'active', active,
      #|  'attempts', attempts, 'notificationId', episode::text,
      #|  'notifiedAt', notified_at, 'lease', lease,
      #|  'lastError', last_error,
      #|  'inFlight', (lease is not null and lease > now())
      #|) from bridge.alert_deliveries
      #|where code=($1::jsonb->>'code') for update
    ),
    args={ "code": code },
  )
  let conflict = alert_delivery_retry_error(row)
  check(conflict != "NOT_FOUND", 404, "NOT_FOUND")
  check(conflict == "", 409, conflict)
  let out = db(
    (
      #|update bridge.alert_deliveries set
      #|  attempts=0, due=now(), lease=null, notified_at=null,
      #|  last_error=null, last_attempt_at=null, episode=gen_random_uuid()
      #|where code=($1::jsonb->>'code') and active
      #|returning jsonb_build_object(
      #|  'code', code, 'severity', severity, 'active', active,
      #|  'state', 'pending', 'attempts', attempts, 'due', due,
      #|  'notificationId', episode::text
      #|)
    ),
    args={ "code": code },
  )
  check(out != @json.null, 409, "ALERT_DELIVERY_INACTIVE")
  event(s(a, "subject"), code, "alert.delivery.requeue", details={
    "severity": s(row, "severity"),
    "previousAttempts": n(row, "attempts"),
    "previousNotificationId": s(row, "notificationId"),
  })
  join(out, { "requeued": true })
}
