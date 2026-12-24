///|
/// Operational workbench helpers for the transactional event outbox.
///
/// Dead letters are never deleted: operators inspect them and explicitly
/// requeue one after fixing the downstream consumer. Requeue resets the
/// retry budget only for a locked, undelivered dead row and records an
/// `outbox.retry` audit event in the same transaction.

///|
priv struct OutboxQuery {
  status : String
  before : String
  limit : Int32
}

///|
fn outbox_status_ok(value : String) -> Bool {
  ["dead", "pending", "delivered"].contains(value)
}

///|
fn outbox_digits_ok(value : String, max_len : Int32) -> Bool {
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
fn outbox_hex(c : Char) -> Int32 {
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
/// Decode application/x-www-form-urlencoded escapes for one outbox query key
/// or value; only printable ASCII is accepted and `+` is rejected.
fn outbox_decode(raw : String) -> String raise {
  let chars = raw.to_array()
  let out : Array[Char] = []
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '%' {
      check(i + 2 < chars.length(), 422, "OUTBOX_QUERY_INVALID")
      let hi = outbox_hex(chars[i + 1])
      let lo = outbox_hex(chars[i + 2])
      check(hi >= 0 && lo >= 0, 422, "OUTBOX_QUERY_INVALID")
      let code = hi * 16 + lo
      check(code >= 32 && code < 127, 422, "OUTBOX_QUERY_INVALID")
      match code.to_char() {
        Some(ch) => out.push(ch)
        None => raise Reject(422, "OUTBOX_QUERY_INVALID")
      }
      i += 3
    } else if c == '+' {
      raise Reject(422, "OUTBOX_QUERY_INVALID")
    } else {
      out.push(c)
      i += 1
    }
  }
  String::from_array(out)
}

///|
fn parse_outbox_query(query : String) -> OutboxQuery raise {
  check(query.length() <= 256, 422, "OUTBOX_QUERY_INVALID")
  let mut status = "dead"
  let mut before = ""
  let mut limit = 50
  if !query.is_empty() {
    let seen : Map[String, Bool] = Map([])
    for pair in query.split("&") {
      match pair.split_once("=") {
        Some((rawKey, rawValue)) => {
          let key = outbox_decode(rawKey.to_owned())
          let value = outbox_decode(rawValue.to_owned())
          check(!seen.contains(key), 422, "OUTBOX_QUERY_INVALID")
          seen[key] = true
          match key {
            "status" => {
              check(outbox_status_ok(value), 422, "OUTBOX_QUERY_INVALID")
              status = value
            }
            "before" => {
              check(outbox_digits_ok(value, 19), 422, "OUTBOX_QUERY_INVALID")
              let parsed : Int64 = @string.from_str(value) catch {
                _ => raise Reject(422, "OUTBOX_QUERY_INVALID")
              }
              check(parsed > 0L, 422, "OUTBOX_QUERY_INVALID")
              before = value
            }
            "limit" => {
              check(outbox_digits_ok(value, 3), 422, "OUTBOX_QUERY_INVALID")
              let parsed : Int32 = @string.from_str(value) catch {
                _ => raise Reject(422, "OUTBOX_QUERY_INVALID")
              }
              check(parsed >= 1 && parsed <= 200, 422, "OUTBOX_QUERY_INVALID")
              limit = parsed
            }
            _ => raise Reject(422, "OUTBOX_QUERY_INVALID")
          }
        }
        None => raise Reject(422, "OUTBOX_QUERY_INVALID")
      }
    }
  }
  { status, before, limit }
}

///|
fn outbox_query_args(q : OutboxQuery) -> Json {
  { "status": q.status, "before": q.before, "limit": q.limit }
}

///|
fn outbox_page(rows : Array[Json], limit : Int32) -> (Array[Json], String) {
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
/// A dead letter may be requeued only when it exists, has not been delivered
/// and is actually marked dead. Any other state is an explicit conflict.
fn outbox_redrive_error(row : Json) -> String {
  if row == @json.null {
    "NOT_FOUND"
  } else if get(row, "delivered") != @json.null {
    "OUTBOX_ALREADY_DELIVERED"
  } else if !flag(row, "dead") {
    "OUTBOX_NOT_DEAD"
  } else {
    ""
  }
}

///|
fn outbox_summary() -> Json raise {
  db(
    (
      #|select jsonb_build_object(
      #|  'pending', count(*) filter (where delivered is null and not dead),
      #|  'dead', count(*) filter (where delivered is null and dead),
      #|  'delivered', count(*) filter (where delivered is not null)
      #|) from bridge.outbox
    ),
  )
}

///|
fn outbox_events(a : Json, query : String) -> Json raise {
  console_only(a)
  need(a, "operate")
  let q = parse_outbox_query(query)
  let rows = db(
    (
      #|select coalesce(jsonb_agg(jsonb_build_object(
      #|  'seq', seq, 'cursor', seq::text, 'eventId', eid, 'actor', actor,
      #|  'ref', ref, 'action', action, 'at', at, 'attempts', attempts,
      #|  'due', due, 'lease', lease, 'dead', dead, 'delivered', delivered
      #|) order by seq desc),'[]'::jsonb) from (
      #|  select e.seq, e.eid::text as eid, e.actor, e.ref, e.action, e.at,
      #|    o.attempts, o.due, o.lease, o.dead, o.delivered
      #|  from bridge.outbox o join bridge.events e on e.eid=o.eid
      #|  where ($1::jsonb->>'before'='' or e.seq < ($1::jsonb->>'before')::bigint)
      #|  and (
      #|    (($1::jsonb->>'status')='dead' and o.dead and o.delivered is null)
      #|    or (($1::jsonb->>'status')='pending' and not o.dead and o.delivered is null)
      #|    or (($1::jsonb->>'status')='delivered' and o.delivered is not null)
      #|  )
      #|  order by e.seq desc limit (($1::jsonb->>'limit')::int + 1)
      #|)t
    ),
    args=outbox_query_args(q),
  )
  let (items, next_cursor) = outbox_page(arr(rows), q.limit)
  let summary = outbox_summary()
  event(s(a, "subject"), "outbox", "outbox.view", details={
    "status": q.status,
    "before": q.before,
    "limit": q.limit,
    "returned": items.length(),
  })
  {
    "items": Json::array(items),
    "nextCursor": next_cursor,
    "hasMore": !next_cursor.is_empty(),
    "limit": q.limit,
    "status": q.status,
    "summary": summary,
  }
}

///|
fn retry_outbox(a : Json, id : String, b : Json) -> Json raise {
  console_only(a)
  need(a, "operate")
  exact(b, [])
  check(valid_uuid(id), 404, "NOT_FOUND")
  let row = db(
    (
      #|select jsonb_build_object(
      #|  'eventId', o.eid::text, 'action', e.action, 'ref', e.ref,
      #|  'attempts', o.attempts, 'delivered', o.delivered,
      #|  'dead', o.dead, 'lease', o.lease
      #|) from bridge.outbox o join bridge.events e on e.eid=o.eid
      #|where o.eid=($1::jsonb->>'id')::uuid for update of o
    ),
    args={ "id": id },
  )
  let conflict = outbox_redrive_error(row)
  check(conflict != "NOT_FOUND", 404, "NOT_FOUND")
  check(conflict == "", 409, conflict)
  let out = db(
    (
      #|update bridge.outbox set dead=false,attempts=0,due=now(),lease=null
      #|where eid=($1::jsonb->>'id')::uuid and dead and delivered is null
      #|returning jsonb_build_object(
      #|  'eventId', eid::text, 'attempts', attempts, 'due', due,
      #|  'dead', dead, 'delivered', delivered
      #|)
    ),
    args={ "id": id },
  )
  check(out != @json.null, 409, "OUTBOX_NOT_DEAD")
  event(s(a, "subject"), id, "outbox.retry", details={
    "action": s(row, "action"),
    "ref": s(row, "ref"),
  })
  join(out, { "redriven": true, "status": "QUEUED" })
}
