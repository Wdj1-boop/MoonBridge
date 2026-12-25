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
priv struct AlertDeliveryQuery {
  code : String
  event : String
  before : String
  limit : Int32
}

///|
fn alert_delivery_event_valid(value : String) -> Bool {
  ["notified", "failed", "exhausted", "resolved", "requeued"].contains(value)
}

///|
fn alert_delivery_digits_ok(value : String, max_len : Int32) -> Bool {
  if value.is_empty() || value.length() > max_len {
    return false
  }
  for ch in value.iter() {
    if ch < '0' || ch > '9' {
      return false
    }
  }
  true
}

///|
fn alert_hex(c : Char) -> Int32 {
  let n = c.to_int()
  if n >= 48 && n <= 57 {
    n - 48
  } else if n >= 65 && n <= 70 {
    n - 55
  } else if n >= 97 && n <= 102 {
    n - 87
  } else {
    -1
  }
}

///|
/// Decode application/x-www-form-urlencoded escapes for one alert history
/// filter key or value; only printable ASCII is accepted and `+` is rejected.
fn alert_decode(raw : String) -> String raise {
  let chars = raw.to_array()
  let out : Array[Char] = []
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '%' {
      check(i + 2 < chars.length(), 422, "ALERT_QUERY_INVALID")
      let hi = alert_hex(chars[i + 1])
      let lo = alert_hex(chars[i + 2])
      check(hi >= 0 && lo >= 0, 422, "ALERT_QUERY_INVALID")
      let code = hi * 16 + lo
      check(code >= 32 && code < 127, 422, "ALERT_QUERY_INVALID")
      match code.to_char() {
        Some(ch) => out.push(ch)
        None => raise Reject(422, "ALERT_QUERY_INVALID")
      }
      i += 3
    } else if c == '+' {
      raise Reject(422, "ALERT_QUERY_INVALID")
    } else {
      out.push(c)
      i += 1
    }
  }
  String::from_array(out)
}

///|
fn parse_alert_delivery_query(query : String) -> AlertDeliveryQuery raise {
  check(query.length() <= 512, 422, "ALERT_QUERY_INVALID")
  let mut code = ""
  let mut event = ""
  let mut before = ""
  let mut limit = 50
  if !query.is_empty() {
    let seen : Map[String, Bool] = Map([])
    for pair in query.split("&") {
      match pair.split_once("=") {
        Some((rawKey, rawValue)) => {
          let key = alert_decode(rawKey.to_owned())
          let value = alert_decode(rawValue.to_owned())
          check(!seen.contains(key), 422, "ALERT_QUERY_INVALID")
          seen[key] = true
          match key {
            "code" => {
              check(alert_delivery_code_valid(value), 422, "ALERT_QUERY_INVALID")
              code = value
            }
            "event" => {
              check(alert_delivery_event_valid(value), 422, "ALERT_QUERY_INVALID")
              event = value
            }
            "before" => {
              check(alert_delivery_digits_ok(value, 19), 422, "ALERT_QUERY_INVALID")
              let parsed : Int64 = @string.from_str(value) catch {
                _ => raise Reject(422, "ALERT_QUERY_INVALID")
              }
              check(parsed > 0L, 422, "ALERT_QUERY_INVALID")
              before = value
            }
            "limit" => {
              check(alert_delivery_digits_ok(value, 3), 422, "ALERT_QUERY_INVALID")
              let parsed : Int32 = @string.from_str(value) catch {
                _ => raise Reject(422, "ALERT_QUERY_INVALID")
              }
              check(parsed >= 1 && parsed <= 200, 422, "ALERT_QUERY_INVALID")
              limit = parsed
            }
            _ => raise Reject(422, "ALERT_QUERY_INVALID")
          }
        }
        None => raise Reject(422, "ALERT_QUERY_INVALID")
      }
    }
  }
  { code, event, before, limit }
}

///|
fn alert_delivery_query_args(q : AlertDeliveryQuery) -> Json {
  {
    "code": q.code,
    "event": q.event,
    "before": q.before,
    "limit": q.limit,
  }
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
/// Keyset-paginated recent event history. The SQL query fetches one extra
/// row so a following page is detected without a count query; the cursor is
/// the last kept row id, matching the (at, id) ordering used by the query.
fn alert_history_page(rows : Array[Json], limit : Int32) -> (Array[Json], String) {
  let has_more = rows.length() > limit
  let count = if has_more { limit } else { rows.length() }
  let items : Array[Json] = []
  for i in 0..<count {
    items.push(rows[i])
  }
  let cursor = if has_more && items.length() > 0 {
    s(items[items.length() - 1], "cursor")
  } else {
    ""
  }
  (items, cursor)
}

///|
/// Bounded 24 hour history for the alert webhook: hourly UTC buckets (always
/// exactly 24 rows, oldest first, zero-filled) plus a keyset-paginated slice
/// of recorded events. Only delivery metadata is exposed, never the webhook
/// URL or token.
fn alert_delivery_history(q : AlertDeliveryQuery) -> Json raise {
  let query_args = alert_delivery_query_args(q)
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
      #|  and ($1::jsonb->>'code'='' or code=$1::jsonb->>'code')
      #|  and ($1::jsonb->>'event'='' or event=$1::jsonb->>'event')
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
    args=query_args,
  )
  let rows = db(
    (
      #|select coalesce(jsonb_agg(jsonb_build_object(
      #|  'cursor', t.id::text,
      #|  'at', t.at, 'code', t.code, 'event', t.event,
      #|  'attempt', t.attempt, 'error', t.error,
      #|  'notificationId', t.episode::text
      #|) order by t.at desc, t.id desc),'[]'::jsonb)
      #|from (
      #|  select h.id,h.at,h.code,h.event,h.attempt,h.error,h.episode
      #|  from bridge.alert_delivery_history h
      #|  where ($1::jsonb->>'code'='' or h.code=$1::jsonb->>'code')
      #|  and ($1::jsonb->>'event'='' or h.event=$1::jsonb->>'event')
      #|  and ($1::jsonb->>'before'='' or exists (
      #|    select 1 from bridge.alert_delivery_history c
      #|    where c.id=($1::jsonb->>'before')::bigint
      #|    and (h.at,h.id) < (c.at,c.id)
      #|  ))
      #|  order by h.at desc, h.id desc limit (($1::jsonb->>'limit')::int + 1)
      #|) t
    ),
    args=query_args,
  )
  let (recent, next_cursor) = alert_history_page(arr(rows), q.limit)
  {
    "windowHours": alert_number(24),
    "retentionDays": alert_number(30),
    "recentLimit": alert_number(q.limit.to_int64()),
    "nextCursor": next_cursor,
    "hasMore": !next_cursor.is_empty(),
    "filters": { "code": q.code, "event": q.event },
    "buckets": buckets,
    "recent": recent,
    "totals": alert_history_totals(buckets),
  }
}

///|
fn alert_deliveries(a : Json, query : String) -> Json raise {
  console_only(a)
  need(a, "operate")
  let q = parse_alert_delivery_query(query)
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
  let history = alert_delivery_history(q)
  event(s(a, "subject"), "alerts", "alert.delivery.view", details={
    "returned": items.length(),
    "code": q.code,
    "event": q.event,
    "before": q.before,
    "limit": q.limit,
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
