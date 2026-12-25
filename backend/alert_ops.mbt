///|
/// Operator workbench helpers for the external alert webhook.
///
/// Operators inspect each alert episode (state, attempts, last attempt time and
/// last error) and can requeue an active episode after fixing the webhook.
/// Requeue always starts a new notification id and resets the retry budget; an
/// in-flight or already resolved delivery is rejected with an explicit
/// conflict. Viewing and requeueing are both audited.

///|
/// Per-request cap for the server-side filtered CSV export so a single
/// response can never materialize unbounded output. Callers continue with the
/// returned row-id cursor to export the remaining matching history.
const ALERT_HISTORY_EXPORT_MAX_ROWS : Int32 = 5000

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
  from_date : String
  to_date : String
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
fn parse_alert_delivery_query_with(
  query : String,
  default_limit : Int32,
  max_limit : Int32,
  limit_digits : Int32,
) -> AlertDeliveryQuery raise {
  check(query.length() <= 512, 422, "ALERT_QUERY_INVALID")
  let mut code = ""
  let mut event = ""
  let mut from_date = ""
  let mut to_date = ""
  let mut before = ""
  let mut limit = default_limit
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
            "from" => {
              check(audit_date_valid(value), 422, "ALERT_QUERY_INVALID")
              from_date = value
            }
            "to" => {
              check(audit_date_valid(value), 422, "ALERT_QUERY_INVALID")
              to_date = value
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
              check(
                alert_delivery_digits_ok(value, limit_digits),
                422,
                "ALERT_QUERY_INVALID",
              )
              let parsed : Int32 = @string.from_str(value) catch {
                _ => raise Reject(422, "ALERT_QUERY_INVALID")
              }
              check(
                parsed >= 1 && parsed <= max_limit,
                422,
                "ALERT_QUERY_INVALID",
              )
              limit = parsed
            }
            _ => raise Reject(422, "ALERT_QUERY_INVALID")
          }
        }
        None => raise Reject(422, "ALERT_QUERY_INVALID")
      }
    }
  }
  check(
    from_date.is_empty() || to_date.is_empty() || from_date <= to_date,
    422,
    "ALERT_QUERY_INVALID",
  )
  { code, event, from_date, to_date, before, limit }
}

///|
fn parse_alert_delivery_query(query : String) -> AlertDeliveryQuery raise {
  parse_alert_delivery_query_with(query, 50, 200, 3)
}

///|
fn parse_alert_history_export_query(query : String) -> AlertDeliveryQuery raise {
  parse_alert_delivery_query_with(
    query,
    ALERT_HISTORY_EXPORT_MAX_ROWS,
    ALERT_HISTORY_EXPORT_MAX_ROWS,
    4,
  )
}

///|
fn alert_delivery_from_at(value : String) -> String {
  if value.is_empty() {
    ""
  } else {
    value + "T00:00:00Z"
  }
}

///|
fn alert_delivery_to_at(value : String) -> String {
  if value.is_empty() {
    ""
  } else {
    audit_next_date(value) + "T00:00:00Z"
  }
}

///|
fn alert_delivery_query_args(q : AlertDeliveryQuery) -> Json {
  {
    "code": q.code,
    "event": q.event,
    "from": q.from_date,
    "to": q.to_date,
    "fromAt": alert_delivery_from_at(q.from_date),
    "toAt": alert_delivery_to_at(q.to_date),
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
      #|  and ($1::jsonb->>'fromAt'='' or at >= ($1::jsonb->>'fromAt')::timestamptz)
      #|  and ($1::jsonb->>'toAt'='' or at < ($1::jsonb->>'toAt')::timestamptz)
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
      #|  and ($1::jsonb->>'fromAt'='' or h.at >= ($1::jsonb->>'fromAt')::timestamptz)
      #|  and ($1::jsonb->>'toAt'='' or h.at < ($1::jsonb->>'toAt')::timestamptz)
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
    "filters": { "code": q.code, "event": q.event, "from": q.from_date, "to": q.to_date },
    "buckets": buckets,
    "recent": recent,
    "totals": alert_history_totals(buckets),
  }
}

///|
fn alert_delivery_code_label(code : String) -> String {
  match code {
    "DEAD_LETTERS" => "发件箱存在未处理死信"
    "UNKNOWN_AGE" => "待核对操作超过时限"
    "AUDIT_ARCHIVE_FAILURES" => "近 24 小时存在审计归档失败"
    "MODEL_BUDGET_EXCEEDED" => "本月模型调用预算已用尽"
    "STALE_WORKERS" => "Worker 心跳超时"
    "OUTBOX_BACKLOG" => "发件箱待投递积压"
    "UNRESOLVED_OPERATIONS" => "未决操作数量过多"
    "QUEUE_AGE" => "最早排队任务等待超时"
    "AUDIT_CHAIN_LAG" => "审计事件封链延迟"
    "MODEL_BUDGET_WARNING" => "本月模型调用预算接近上限"
    _ => "运行指标触发告警"
  }
}

///|
fn alert_history_event_label(event : String) -> String {
  match event {
    "notified" => "已通知"
    "failed" => "投递失败"
    "exhausted" => "投递耗尽"
    "resolved" => "已解除"
    "requeued" => "重新通知"
    _ => event
  }
}

///|
fn alert_delivery_error_label(error : String) -> String {
  if error.is_empty() {
    ""
  } else if error == "DELIVERY_EXHAUSTED" {
    "达到最大重试次数，自动投递已停止"
  } else if error == "DELIVERY_UNREACHABLE" {
    "Webhook 连接失败或超时"
  } else if error.has_prefix("DELIVERY_HTTP_") {
    "Webhook 返回 HTTP " + error[14:].to_owned()
  } else {
    "Webhook 返回非成功状态"
  }
}

///|
/// RFC 4180 cell escaping with spreadsheet formula injection neutralization,
/// mirroring the console's CSV export rules exactly.
fn alert_csv_cell(value : String) -> String {
  let chars = value.to_array()
  let mut neutral = false
  if chars.length() > 0 {
    let first = chars[0]
    neutral = first == '=' ||
      first == '+' ||
      first == '-' ||
      first == '@' ||
      first == '\t' ||
      first == '\r'
  }
  let mut needs_quote = false
  for c in chars {
    if c == '"' || c == ',' || c == '\n' || c == '\r' {
      needs_quote = true
    }
  }
  let sb = StringBuilder()
  if needs_quote {
    sb.write_char('"')
    if neutral {
      sb.write_char('\'')
    }
    for c in chars {
      if c == '"' {
        sb.write_string("\"\"")
      } else {
        sb.write_char(c)
      }
    }
    sb.write_char('"')
  } else {
    if neutral {
      sb.write_char('\'')
    }
    sb.write_string(value)
  }
  sb.to_string()
}

///|
fn alert_csv_row(cells : Array[String]) -> String {
  cells.map(alert_csv_cell).join(",")
}

///|
/// Deterministic UTF-8 CSV (with BOM) for alert delivery history rows. Only
/// delivery metadata is rendered, never webhook URLs, tokens or payloads.
fn alert_history_csv(rows : Array[Json]) -> String {
  let header = [
    "时间", "告警码", "告警名称", "事件", "事件说明", "尝试次数", "错误码", "错误说明", "通知编号",
  ]
  let sb = StringBuilder()
  sb.write_string("\u{FEFF}")
  sb.write_string(alert_csv_row(header))
  sb.write_string("\r\n")
  for row in rows {
    let code = s(row, "code")
    let event = s(row, "event")
    let error = s(row, "error")
    let cells = [
      s(row, "at"),
      code,
      alert_delivery_code_label(code),
      event,
      alert_history_event_label(event),
      n(row, "attempt").to_string(),
      error,
      if error.is_empty() { "" } else { alert_delivery_error_label(error) },
      s(row, "notificationId"),
    ]
    sb.write_string(alert_csv_row(cells))
    sb.write_string("\r\n")
  }
  sb.to_string()
}

///|
/// Bound one exported chunk and derive the next row-id cursor when more rows
/// exist. The last exported row id continues the `(at,id)` descending scan.
fn alert_history_export_page(
  rows : Array[Json],
  max_rows : Int32,
) -> (Array[Json], Bool, String) {
  if max_rows < 1 {
    return ([], rows.length() > 0, "")
  }
  let truncated = rows.length() > max_rows
  let count = if truncated { max_rows } else { rows.length() }
  let items : Array[Json] = []
  for i in 0..<count {
    items.push(rows[i])
  }
  let next_cursor = if truncated && items.length() > 0 {
    s(items[items.length() - 1], "cursor")
  } else {
    ""
  }
  (items, truncated, next_cursor)
}

///|
/// Fetch up to max_rows + 1 matching history rows so truncation can be
/// reported without a separate count query. Cursor existence and the page are
/// evaluated in one statement: a cursor removed by retention between chunks
/// fails explicitly instead of turning a partial export into a successful file.
fn alert_history_export_rows(q : AlertDeliveryQuery, max_rows : Int32) -> Json raise {
  db(
    (
      #|select jsonb_build_object(
      #|  'cursorFound',(select count(*) from bridge.alert_delivery_history c where c.id=nullif($1::jsonb->>'before','')::bigint)=1,
      #|  'rows',coalesce(jsonb_agg(jsonb_build_object(
      #|    'cursor', t.id::text,
      #|    'at', t.at, 'code', t.code, 'event', t.event,
      #|    'attempt', t.attempt, 'error', t.error,
      #|    'notificationId', t.episode::text
      #|  ) order by t.at desc, t.id desc),'[]'::jsonb)
      #|)
      #|from (
      #|  select h.id,h.at,h.code,h.event,h.attempt,h.error,h.episode
      #|  from bridge.alert_delivery_history h
      #|  where ($1::jsonb->>'code'='' or h.code=$1::jsonb->>'code')
      #|  and ($1::jsonb->>'event'='' or h.event=$1::jsonb->>'event')
      #|  and ($1::jsonb->>'fromAt'='' or h.at >= ($1::jsonb->>'fromAt')::timestamptz)
      #|  and ($1::jsonb->>'toAt'='' or h.at < ($1::jsonb->>'toAt')::timestamptz)
      #|  and ($1::jsonb->>'before'='' or exists (
      #|    select 1 from bridge.alert_delivery_history c
      #|    where c.id=($1::jsonb->>'before')::bigint
      #|    and (h.at,h.id) < (c.at,c.id)
      #|  ))
      #|  order by h.at desc, h.id desc
      #|  limit (($1::jsonb->>'maxRows')::int + 1)
      #|) t
    ),
    args={
      "code": q.code,
      "event": q.event,
      "fromAt": alert_delivery_from_at(q.from_date),
      "toAt": alert_delivery_to_at(q.to_date),
      "before": q.before,
      "maxRows": max_rows,
    },
  )
}

///|
/// Server-side CSV export for the filtered alert delivery history. Each request
/// returns at most `limit` rows (default and upper bound 5000) plus a
/// `nextCursor` when older rows remain, so callers can continue until
/// `hasMore` is false. Every chunk is audited with filters and row count.
fn alert_history_export(a : Json, query : String) -> Json raise {
  console_only(a)
  need(a, "operate")
  let q = parse_alert_history_export_query(query)
  let page = alert_history_export_rows(q, q.limit)
  check(q.before.is_empty() || flag(page, "cursorFound"), 409, "ALERT_EXPORT_CURSOR_INVALID")
  let rows = arr(get(page, "rows"))
  let (exported, truncated, next_cursor) = alert_history_export_page(
    rows,
    q.limit,
  )
  let has_more = truncated && !next_cursor.is_empty()
  let cap_reached = has_more && q.limit >= ALERT_HISTORY_EXPORT_MAX_ROWS
  let count = exported.length()
  let csv = alert_history_csv(exported)
  event(s(a, "subject"), "alerts", "alert.delivery.export", details={
    "code": q.code,
    "event": q.event,
    "from": q.from_date,
    "to": q.to_date,
    "before": q.before,
    "limit": q.limit,
    "rows": count,
    "truncated": cap_reached,
    "hasMore": has_more,
  })
  {
    "csv": csv,
    "rowCount": alert_number(count.to_int64()),
    "maxRows": alert_number(ALERT_HISTORY_EXPORT_MAX_ROWS.to_int64()),
    "limit": alert_number(q.limit.to_int64()),
    "nextCursor": next_cursor,
    "hasMore": has_more,
    "truncated": cap_reached,
    "retentionDays": alert_number(30),
    "filters": { "code": q.code, "event": q.event, "from": q.from_date, "to": q.to_date },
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
    "from": q.from_date,
    "to": q.to_date,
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
