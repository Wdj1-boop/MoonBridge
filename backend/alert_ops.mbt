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
/// Sum the hourly delivery buckets into window totals. Missing or malformed
/// bucket fields count as zero so a partially populated row can never inflate
/// the operators' trend view.
fn alert_history_totals(buckets : Json) -> Json {
  let mut notified = 0
  let mut failed = 0
  let mut exhausted = 0
  let mut resolved = 0
  let mut requeued = 0
  for bucket in arr(buckets) {
    notified += n(bucket, "notified")
    failed += n(bucket, "failed")
    exhausted += n(bucket, "exhausted")
    resolved += n(bucket, "resolved")
    requeued += n(bucket, "requeued")
  }
  {
    "notified": alert_number(notified.to_int64()),
    "failed": alert_number(failed.to_int64()),
    "exhausted": alert_number(exhausted.to_int64()),
    "resolved": alert_number(resolved.to_int64()),
    "requeued": alert_number(requeued.to_int64()),
  }
}

///|
/// Bounded 24 hour history for the alert webhook: hourly UTC buckets (always
/// exactly 24 rows, oldest first, zero-filled) plus the most recent recorded
/// events. Only delivery metadata is exposed, never the webhook URL or token.
fn alert_delivery_history() -> Json raise {
  let buckets = db(
    (
      #|with bounds as (
      #|  select date_trunc('hour', now() at time zone 'UTC') as top
      #|),
      #|hours as (
      #|  select gs as bucket from bounds,
      #|  generate_series(bounds.top - interval '23 hours', bounds.top, interval '1 hour') gs
      #|),
      #|counts as (
      #|  select date_trunc('hour', at at time zone 'UTC') as bucket,
      #|    count(*) filter (where event='notified') as notified,
      #|    count(*) filter (where event='failed') as failed,
      #|    count(*) filter (where event='exhausted') as exhausted,
      #|    count(*) filter (where event='resolved') as resolved,
      #|    count(*) filter (where event='requeued') as requeued
      #|  from bridge.alert_delivery_history
      #|  where at >= (select ((top - interval '23 hours') at time zone 'UTC') from bounds)
      #|  group by 1
      #|)
      #|select coalesce(jsonb_agg(jsonb_build_object(
      #|  'hour', to_char(h.bucket,'YYYY-MM-DD"T"HH24":00:00"Z"'),
      #|  'notified', coalesce(c.notified,0),
      #|  'failed', coalesce(c.failed,0),
      #|  'exhausted', coalesce(c.exhausted,0),
      #|  'resolved', coalesce(c.resolved,0),
      #|  'requeued', coalesce(c.requeued,0)
      #|) order by h.bucket),'[]'::jsonb)
      #|from hours h left join counts c on c.bucket=h.bucket
    ),
  )
  let recent = db(
    (
      #|select coalesce(jsonb_agg(jsonb_build_object(
      #|  'at', t.at, 'code', t.code, 'event', t.event,
      #|  'attempt', t.attempt, 'error', t.error,
      #|  'notificationId', t.episode::text
      #|) order by t.at desc, t.id desc),'[]'::jsonb)
      #|from (
      #|  select id,at,code,event,attempt,error,episode
      #|  from bridge.alert_delivery_history
      #|  order by at desc, id desc limit 50
      #|) t
    ),
  )
  {
    "windowHours": alert_number(24),
    "retentionDays": alert_number(30),
    "recentLimit": alert_number(50),
    "buckets": buckets,
    "recent": recent,
    "totals": alert_history_totals(buckets),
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
  let history = alert_delivery_history()
  event(s(a, "subject"), "alerts", "alert.delivery.view", details={
    "returned": items.length(),
  })
  {
    "items": Json::array(items),
    "summary": summary,
    "history": history,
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
      #|with updated as (
      #|  update bridge.alert_deliveries set
      #|    attempts=0, due=now(), lease=null, notified_at=null,
      #|    last_error=null, last_attempt_at=null, episode=gen_random_uuid()
      #|  where code=($1::jsonb->>'code') and active
      #|  returning code, severity, active, attempts, due, episode
      #|),
      #|history as (
      #|  insert into bridge.alert_delivery_history(code,episode,event,attempt)
      #|  select code, episode, 'requeued', 0 from updated
      #|  returning 1
      #|)
      #|select jsonb_build_object(
      #|  'code', code, 'severity', severity, 'active', active,
      #|  'state', 'pending', 'attempts', attempts, 'due', due,
      #|  'notificationId', episode::text
      #|) from updated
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
