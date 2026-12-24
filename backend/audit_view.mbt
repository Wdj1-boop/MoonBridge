///|
/// Read-only audit event query helpers for the audit workbench.
///
/// Query parameters are restricted to a small, explicit filter set with an
/// ASCII identifier charset so no LIKE/pattern syntax reaches SQL. The list is
/// keyset-paginated by descending event sequence (`before`) and always returns
/// one extra row to detect a following page without a count query.

///|
priv struct AuditQuery {
  action_prefix : String
  actor : String
  ref_id : String
  before : String
  limit : Int32
}

///|
fn audit_ident_ok(value : String, max_len : Int32, allow_at : Bool) -> Bool {
  if value.is_empty() || value.length() > max_len {
    return false
  }
  for ch in value.iter() {
    let alnum = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9')
    let symbol = ch == '.' || ch == '_' || ch == '-' || (allow_at && ch == '@')
    if !alnum && !symbol {
      return false
    }
  }
  true
}

///|
fn audit_digits_ok(value : String, max_len : Int32) -> Bool {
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
fn audit_hex(c : Char) -> Int32 {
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
/// Decode application/x-www-form-urlencoded escapes for a single query key or
/// value. Only printable ASCII is accepted here; the identifier check then
/// enforces the smaller filter charset. '+' would decode to a space, which is
/// never a valid filter value, so reject it explicitly.
fn audit_decode(raw : String) -> String raise {
  let chars = raw.to_array()
  let out : Array[Char] = []
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '%' {
      check(i + 2 < chars.length(), 422, "AUDIT_QUERY_INVALID")
      let hi = audit_hex(chars[i + 1])
      let lo = audit_hex(chars[i + 2])
      check(hi >= 0 && lo >= 0, 422, "AUDIT_QUERY_INVALID")
      let code = hi * 16 + lo
      check(code >= 32 && code < 127, 422, "AUDIT_QUERY_INVALID")
      match code.to_char() {
        Some(ch) => out.push(ch)
        None => raise Reject(422, "AUDIT_QUERY_INVALID")
      }
      i += 3
    } else if c == '+' {
      raise Reject(422, "AUDIT_QUERY_INVALID")
    } else {
      out.push(c)
      i += 1
    }
  }
  String::from_array(out)
}

///|
fn parse_audit_query(query : String) -> AuditQuery raise {
  check(query.length() <= 512, 422, "AUDIT_QUERY_INVALID")
  let mut action_prefix = ""
  let mut actor = ""
  let mut ref_id = ""
  let mut before = ""
  let mut limit = 50
  if !query.is_empty() {
    let seen : Map[String, Bool] = Map([])
    for pair in query.split("&") {
      match pair.split_once("=") {
        Some((rawKey, rawValue)) => {
          let key = audit_decode(rawKey.to_owned())
          let value = audit_decode(rawValue.to_owned())
          check(!seen.contains(key), 422, "AUDIT_QUERY_INVALID")
          seen[key] = true
          match key {
            "action" => {
              check(audit_ident_ok(value, 80, false), 422, "AUDIT_QUERY_INVALID")
              action_prefix = value
            }
            "actor" => {
              check(audit_ident_ok(value, 128, true), 422, "AUDIT_QUERY_INVALID")
              actor = value
            }
            "ref" => {
              check(audit_ident_ok(value, 128, true), 422, "AUDIT_QUERY_INVALID")
              ref_id = value
            }
            "before" => {
              check(audit_digits_ok(value, 19), 422, "AUDIT_QUERY_INVALID")
              let parsed : Int64 = @string.from_str(value) catch {
                _ => raise Reject(422, "AUDIT_QUERY_INVALID")
              }
              check(parsed > 0L, 422, "AUDIT_QUERY_INVALID")
              before = value
            }
            "limit" => {
              check(audit_digits_ok(value, 3), 422, "AUDIT_QUERY_INVALID")
              let parsed : Int32 = @string.from_str(value) catch {
                _ => raise Reject(422, "AUDIT_QUERY_INVALID")
              }
              check(parsed >= 1 && parsed <= 200, 422, "AUDIT_QUERY_INVALID")
              limit = parsed
            }
            _ => raise Reject(422, "AUDIT_QUERY_INVALID")
          }
        }
        None => raise Reject(422, "AUDIT_QUERY_INVALID")
      }
    }
  }
  { action_prefix, actor, ref_id, before, limit }
}

///|
fn audit_query_args(q : AuditQuery) -> Json {
  {
    "action": q.action_prefix,
    "actor": q.actor,
    "ref": q.ref_id,
    "before": q.before,
    "limit": q.limit,
  }
}

///|
fn audit_page(rows : Array[Json], limit : Int32) -> (Array[Json], String) {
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
fn audit_events(a : Json, query : String) -> Json raise {
  console_only(a)
  need(a, "audit")
  let q = parse_audit_query(query)
  let rows = db(
    (
      #|select coalesce(jsonb_agg(to_jsonb(t) order by t.seq desc),'[]'::jsonb) from
      #|(select seq,seq::text as cursor,at,actor,ref,action,details from bridge.events
      #|where ($1::jsonb->>'before'='' or seq < ($1::jsonb->>'before')::bigint)
      #|and ($1::jsonb->>'action'='' or left(action,length($1::jsonb->>'action'))=$1::jsonb->>'action')
      #|and ($1::jsonb->>'actor'='' or actor=$1::jsonb->>'actor')
      #|and ($1::jsonb->>'ref'='' or ref=$1::jsonb->>'ref')
      #|order by seq desc limit (($1::jsonb->>'limit')::int + 1))t
    ),
    args=audit_query_args(q),
  )
  let (events, next_cursor) = audit_page(arr(rows), q.limit)
  event(s(a, "subject"), "audit", "audit.view", details={
    "action": q.action_prefix,
    "actor": q.actor,
    "ref": q.ref_id,
    "before": q.before,
    "limit": q.limit,
    "returned": events.length(),
  })
  {
    "events": Json::array(events),
    "nextCursor": next_cursor,
    "hasMore": !next_cursor.is_empty(),
    "limit": q.limit,
  }
}
