///|
/// Outbound service protection: per-target concurrency bulkhead, circuit
/// breaker and optional rate limit for every outbound HTTP dependency (ERP
/// connector, registered interface services, model providers and the remote
/// worker).
///
/// Default bulkhead, breaker, rate window and statistics are process-local and
/// keyed by target kind plus normalized origin (`scheme://host:port`). They are
/// bounded so administrator-configured targets cannot grow memory without
/// limit. Every state transition is synchronous in the single-threaded async
/// runtime, so counts cannot interleave between an acquire and its matching
/// release. When `MB_OUTBOUND_SHARED_RATE_LIMIT` is enabled together with a
/// per-minute quota, the quota window is stored in PostgreSQL
/// (`bridge.outbound_rate_windows`) and shared atomically across API/Worker
/// instances. When `MB_OUTBOUND_SHARED_CIRCUIT` is enabled, breaker state and
/// the single half-open probe lease are stored in PostgreSQL
/// (`bridge.outbound_circuits`) so one open circuit protects every instance.
/// When `MB_OUTBOUND_SHARED_BULKHEAD` is enabled, concurrency slot leases are
/// stored in PostgreSQL (`bridge.outbound_bulkhead_slots`) so
/// `max_concurrency` caps concurrent calls across every instance; leases from
/// crashed instances expire and are reclaimed automatically. Statistics remain
/// per instance.
///
/// Failure policy:
///   - only upstream availability failures (status/code >= 500 and timeouts or
///     transport errors) count toward the breaker; client/validation rejections
///     below 500 count as a successful probe of connectivity;
///   - when consecutive failures reach the configured threshold the breaker
///     opens for the cooldown window and rejects new calls with
///     `OUTBOUND_CIRCUIT_OPEN` (503);
///   - after the cooldown a single half-open probe is admitted while other
///     calls keep failing fast; a successful probe closes the breaker, a failed
///     probe reopens it for another full cooldown;
///   - a saturated bulkhead rejects with `OUTBOUND_BULKHEAD_FULL` (503) without
///     counting as an upstream failure;
///   - an exceeded per-minute quota rejects with `OUTBOUND_RATE_LIMITED` (429);
///     in shared mode the atomic quota store is consulted after circuit and
///     bulkhead admission, and any store failure rejects with
///     `OUTBOUND_GUARD_UNAVAILABLE` (503) instead of allowing the call;
///   - with `MB_OUTBOUND_SHARED_CIRCUIT`, admission and outcome reporting use
///     `bridge.outbound_circuits`; an unavailable store rejects with
///     `OUTBOUND_GUARD_UNAVAILABLE` (503), and a failed outcome write is
///     counted in `sharedWriteFailures` without discarding the call result;
///   - with `MB_OUTBOUND_SHARED_BULKHEAD`, a slot lease is acquired in
///     `bridge.outbound_bulkhead_slots` before the quota check; a saturated
///     shared bulkhead rejects with `OUTBOUND_BULKHEAD_FULL` (503) without
///     counting as an upstream failure, an unavailable store rejects with
///     `OUTBOUND_GUARD_UNAVAILABLE` (503), and a failed lease release is
///     counted in `sharedWriteFailures` without discarding the call result;
///   - malformed configuration fails closed at API/Worker startup with
///     `OUTBOUND_CONFIG_INVALID` instead of silently disabling protection.
const OUTBOUND_STATE_LIMIT : Int32 = 1024

///|
const OUTBOUND_RATE_WINDOW_MS : UInt64 = 60000UL

///|
const OUTBOUND_SNAPSHOT_ITEM_LIMIT : Int32 = 50

///|
priv struct OutboundGuardConfig {
  max_concurrency : Int32
  failure_threshold : Int32
  cooldown_ms : UInt64
  rate_limit_per_minute : Int32
  shared_rate_limit : Bool
  shared_circuit : Bool
  shared_bulkhead : Bool
  bulkhead_lease_ms : UInt64
}

///|
priv struct OutboundKeyState {
  mut failures : Int32
  mut open_until : UInt64
  mut probe_in_flight : Bool
  mut in_flight : Int32
  mut window_start : UInt64
  mut window_calls : Int32
  mut succeeded : UInt64
  mut failed : UInt64
  mut opened : UInt64
  mut circuit_rejections : UInt64
  mut bulkhead_rejections : UInt64
  mut rate_rejections : UInt64
  mut shared_unavailable : UInt64
  mut shared_write_failures : UInt64
}

///|
priv struct OutboundTicket {
  key : String
  store_key : String
  probe : Bool
  threshold : Int32
  cooldown_ms : UInt64
  shared_circuit : Bool
  shared_bulkhead : Bool
  bulkhead_token : String
}

///|
/// Injectable stores used for shared quota and shared circuit state. Tests
/// replace them with in-memory fakes; production uses the PostgreSQL
/// implementations below.
priv struct OutboundStores {
  quota : (String, UInt64, Int32) -> String
  circuit_admit : (String, UInt64) -> String
  circuit_report : (String, Bool, Bool, Int32, UInt64) -> Bool
  circuit_release : (String) -> Bool
  bulkhead_acquire : (String, String, UInt64, Int32) -> String
  bulkhead_release : (String, String) -> Bool
}

///|
let outbound_states : Map[String, OutboundKeyState] = Map([])

///|
fn outbound_env_int(
  key : String,
  fallback : Int32,
  minimum : Int32,
  maximum : Int32,
) -> Int32 raise {
  match @env.get_env_var(key) {
    None => fallback
    Some(raw) => {
      let text = raw.trim().to_owned()
      check(!text.is_empty(), 503, "OUTBOUND_CONFIG_INVALID")
      let value : Int32 = @string.from_str(text) catch {
        _ => raise Reject(503, "OUTBOUND_CONFIG_INVALID")
      }
      check(value >= minimum && value <= maximum, 503, "OUTBOUND_CONFIG_INVALID")
      value
    }
  }
}

///|
fn outbound_env_bool(key : String, fallback : Bool) -> Bool raise {
  match @env.get_env_var(key) {
    None => fallback
    Some(raw) => {
      let text = raw.trim().to_lower().to_owned()
      if text == "true" || text == "1" {
        true
      } else if text == "false" || text == "0" {
        false
      } else {
        raise Reject(503, "OUTBOUND_CONFIG_INVALID")
      }
    }
  }
}

///|
fn outbound_guard_config() -> OutboundGuardConfig raise {
  let max_concurrency = outbound_env_int(
    "MB_OUTBOUND_MAX_CONCURRENCY",
    16,
    1,
    128,
  )
  let failure_threshold = outbound_env_int(
    "MB_OUTBOUND_FAILURE_THRESHOLD",
    5,
    1,
    100,
  )
  let cooldown_seconds = outbound_env_int(
    "MB_OUTBOUND_COOLDOWN_SECONDS",
    30,
    1,
    3600,
  )
  let rate_limit_per_minute = outbound_env_int(
    "MB_OUTBOUND_RATE_LIMIT_PER_MINUTE",
    0,
    0,
    100000,
  )
  let shared_rate_limit = outbound_env_bool(
    "MB_OUTBOUND_SHARED_RATE_LIMIT",
    false,
  )
  let shared_circuit = outbound_env_bool("MB_OUTBOUND_SHARED_CIRCUIT", false)
  let shared_bulkhead = outbound_env_bool(
    "MB_OUTBOUND_SHARED_BULKHEAD",
    false,
  )
  let bulkhead_lease_seconds = outbound_env_int(
    "MB_OUTBOUND_BULKHEAD_LEASE_SECONDS",
    300,
    30,
    3600,
  )
  {
    max_concurrency,
    failure_threshold,
    cooldown_ms: (cooldown_seconds * 1000).to_uint64(),
    rate_limit_per_minute,
    shared_rate_limit,
    shared_circuit,
    shared_bulkhead,
    bulkhead_lease_ms: (bulkhead_lease_seconds * 1000).to_uint64(),
  }
}

///|
fn outbound_guard_key(kind : String, url : String) -> String {
  match parse_url_target(url) {
    Some(target) =>
      kind +
      "|" +
      target.scheme +
      "://" +
      target.host +
      ":" +
      effective_port(target).to_string()
    None => kind + "|invalid"
  }
}

///|
fn outbound_state_slot(key : String) -> String {
  if outbound_states.contains(key) ||
    outbound_states.length() < OUTBOUND_STATE_LIMIT {
    key
  } else {
    "__overflow__"
  }
}

///|
fn outbound_state(slot : String) -> OutboundKeyState {
  match outbound_states.get(slot) {
    Some(state) => state
    None => {
      let state : OutboundKeyState = {
        failures: 0,
        open_until: 0UL,
        probe_in_flight: false,
        in_flight: 0,
        window_start: 0UL,
        window_calls: 0,
        succeeded: 0UL,
        failed: 0UL,
        opened: 0UL,
        circuit_rejections: 0UL,
        bulkhead_rejections: 0UL,
        rate_rejections: 0UL,
        shared_unavailable: 0UL,
        shared_write_failures: 0UL,
      }
      outbound_states[slot] = state
      state
    }
  }
}

///|
/// Acquire one slot in the shared per-minute quota window or return an error
/// code. The SQL upsert is atomic across instances and caps the stored count
/// at `limit + 1` so rejected calls cannot grow the row unboundedly. Any
/// storage failure fails closed.
fn outbound_shared_acquire_code(
  key : String,
  _now_ms : UInt64,
  limit : Int32,
) -> String {
  try {
    let row = db(
      (
        #|with acquired as (
        #|  insert into bridge.outbound_rate_windows(guard_key,window_start_ms,calls)
        #|  values($1::jsonb->>'key',floor(extract(epoch from now())/60)::bigint*60000,1)
        #|  on conflict(guard_key,window_start_ms) do update
        #|    set calls=least(bridge.outbound_rate_windows.calls+1,($1::jsonb->>'limit')::int+1)
        #|  returning calls
        #|)
        #|select jsonb_build_object('calls',calls) from acquired
      ),
      args={ "key": key, "limit": alert_number(limit.to_int64()) },
    )
    if row == @json.null {
      "OUTBOUND_GUARD_UNAVAILABLE"
    } else {
      let calls = n(row, "calls")
      if calls <= 0 {
        "OUTBOUND_GUARD_UNAVAILABLE"
      } else if calls <= limit {
        ""
      } else {
        "OUTBOUND_RATE_LIMITED"
      }
    }
  } catch {
    _ => "OUTBOUND_GUARD_UNAVAILABLE"
  }
}

///|
/// Admit one call into the shared circuit state. Returns an empty string when
/// the call may proceed, `"probe"` when this call owns the single half-open
/// probe lease, `"OUTBOUND_CIRCUIT_OPEN"` when the circuit is open or another
/// instance holds the probe, and `"OUTBOUND_GUARD_UNAVAILABLE"` on storage
/// failure. The conditional upsert is atomic across API/Worker instances:
/// closed circuits stay closed, an expired open circuit becomes probing with
/// a lease equal to the cooldown, an expired probe lease is reclaimed, and an
/// active open circuit or probe updates no row.
fn outbound_shared_circuit_admit_code(
  key : String,
  lease_ms : UInt64,
) -> String {
  try {
    let row = db(
      (
        #|with admit as (
        #|  insert into bridge.outbound_circuits as c(guard_key,state,failures,open_until_ms,probe_until_ms,updated_at_ms)
        #|  values($1::jsonb->>'key','closed',0,0,0,floor(extract(epoch from now())*1000)::bigint)
        #|  on conflict(guard_key) do update set
        #|    state = case when c.state='closed' then 'closed' else 'probing' end,
        #|    probe_until_ms = case when c.state in ('open','probing')
        #|      then floor(extract(epoch from now())*1000)::bigint + ($1::jsonb->>'leaseMs')::bigint
        #|      else c.probe_until_ms end,
        #|    open_until_ms = case when c.state='open' then 0 else c.open_until_ms end,
        #|    updated_at_ms = floor(extract(epoch from now())*1000)::bigint
        #|  where c.state='closed'
        #|     or (c.state='open' and c.open_until_ms <= floor(extract(epoch from now())*1000)::bigint)
        #|     or (c.state='probing' and c.probe_until_ms <= floor(extract(epoch from now())*1000)::bigint)
        #|  returning case when state='probing' then 'probe' else 'allow' end as decision
        #|)
        #|select jsonb_build_object('decision',coalesce((select decision from admit),'open')) as result
      ),
      args={
        "key": key,
        "leaseMs": alert_number(lease_ms.reinterpret_as_int64()),
      },
    )
    if row == @json.null {
      "OUTBOUND_GUARD_UNAVAILABLE"
    } else {
      match s(row, "decision") {
        "allow" => ""
        "probe" => "probe"
        "open" => "OUTBOUND_CIRCUIT_OPEN"
        _ => "OUTBOUND_GUARD_UNAVAILABLE"
      }
    }
  } catch {
    _ => "OUTBOUND_GUARD_UNAVAILABLE"
  }
}

///|
/// Record one call outcome in the shared circuit state using the database
/// clock. A success closes the circuit, a failed probe or reaching the
/// failure threshold opens it for one cooldown, and a client rejection counts
/// as a reachable upstream. Returns false when the storage update fails.
fn outbound_shared_circuit_report(
  key : String,
  ok : Bool,
  was_probe : Bool,
  threshold : Int32,
  cooldown_ms : UInt64,
) -> Bool {
  try {
    let row = db(
      (
        #|with updated as (
        #|  update bridge.outbound_circuits set
        #|    state = case
        #|      when ($1::jsonb->>'ok')::int = 1 then 'closed'
        #|      when ($1::jsonb->>'probe')::int = 1 then 'open'
        #|      when failures + 1 >= ($1::jsonb->>'threshold')::int then 'open'
        #|      else state end,
        #|    failures = case
        #|      when ($1::jsonb->>'ok')::int = 1 then 0
        #|      when ($1::jsonb->>'probe')::int = 1 then 0
        #|      when failures + 1 >= ($1::jsonb->>'threshold')::int then 0
        #|      else failures + 1 end,
        #|    open_until_ms = case
        #|      when ($1::jsonb->>'ok')::int = 1 then 0
        #|      when ($1::jsonb->>'probe')::int = 1
        #|        or failures + 1 >= ($1::jsonb->>'threshold')::int
        #|        then floor(extract(epoch from now())*1000)::bigint + ($1::jsonb->>'cooldownMs')::bigint
        #|      else open_until_ms end,
        #|    probe_until_ms = case
        #|      when ($1::jsonb->>'ok')::int = 1 then 0
        #|      when ($1::jsonb->>'probe')::int = 1 then 0
        #|      when failures + 1 >= ($1::jsonb->>'threshold')::int then 0
        #|      else probe_until_ms end,
        #|    updated_at_ms = floor(extract(epoch from now())*1000)::bigint
        #|  where guard_key = $1::jsonb->>'key'
        #|  returning 1
        #|)
        #|select jsonb_build_object('updated',(select count(*) from updated)) as result
      ),
      args={
        "key": key,
        "ok": alert_number(if ok { 1L } else { 0L }),
        "probe": alert_number(if was_probe { 1L } else { 0L }),
        "threshold": alert_number(threshold.to_int64()),
        "cooldownMs": alert_number(cooldown_ms.reinterpret_as_int64()),
      },
    )
    row != @json.null && n(row, "updated") == 1
  } catch {
    _ => false
  }
}

///|
/// Release an unused half-open probe lease after a local bulkhead or quota
/// rejection prevented the probe from making a call. The lease expires on its
/// own when the storage update fails.
fn outbound_shared_circuit_release(key : String) -> Bool {
  try {
    let row = db(
      (
        #|with released as (
        #|  update bridge.outbound_circuits
        #|  set probe_until_ms = 0,
        #|      updated_at_ms = floor(extract(epoch from now())*1000)::bigint
        #|  where guard_key = $1::jsonb->>'key' and state = 'probing'
        #|  returning 1
        #|)
        #|select jsonb_build_object('released',(select count(*) from released)) as result
      ),
      args={ "key": key },
    )
    row != @json.null
  } catch {
    _ => false
  }
}

///|
/// Generate a unique slot-lease token without touching the database, so a
/// storage failure is reported by the bulkhead store callback itself.
fn outbound_new_token() -> String {
  outbound_token_seq[0] += 1
  let hi = @random.uint64()
  let lo = @random.uint64()
  "\{@env.now()}-\{outbound_token_seq[0]}-\{hi}-\{lo}"
}

///|
let outbound_token_seq : Array[Int32] = [0]

///|
/// Acquire one concurrency slot lease in the shared bulkhead table. Returns an
/// empty string when admitted, `OUTBOUND_BULKHEAD_FULL` when the shared limit
/// is saturated, and `OUTBOUND_GUARD_UNAVAILABLE` on storage failure. A
/// per-key advisory transaction lock serializes expired-lease reclamation,
/// counting and insertion across instances; the lease lets slots owned by a
/// crashed instance be reclaimed.
fn outbound_shared_bulkhead_acquire_code(
  key : String,
  token : String,
  lease_ms : UInt64,
  limit : Int32,
) -> String {
  try {
    let row = transaction(() => {
      ignore(
        db(
          "select jsonb_build_object('locked',true) from (select pg_advisory_xact_lock(hashtext('moonbridge_outbound_bulkhead'),hashtext($1::jsonb->>'key'))) as l",
          args={ "key": key },
        ),
      )
      ignore(
        db(
          (
            #|delete from bridge.outbound_bulkhead_slots
            #|where guard_key=$1::jsonb->>'key'
            #|and lease_until_ms <= floor(extract(epoch from now())*1000)::bigint
          ),
          args={ "key": key },
        ),
      )
      db(
        (
          #|with active as (
          #|  select count(*)::int as active from bridge.outbound_bulkhead_slots
          #|  where guard_key=$1::jsonb->>'key'
          #|),
          #|inserted as (
          #|  insert into bridge.outbound_bulkhead_slots(guard_key,slot_token,lease_until_ms)
          #|  select $1::jsonb->>'key',$1::jsonb->>'token',
          #|    floor(extract(epoch from now())*1000)::bigint+($1::jsonb->>'leaseMs')::bigint
          #|  from active where active.active < ($1::jsonb->>'limit')::int
          #|  returning 1
          #|)
          #|select jsonb_build_object('admitted',(select count(*) from inserted)) as result
        ),
        args={
          "key": key,
          "token": token,
          "leaseMs": alert_number(lease_ms.reinterpret_as_int64()),
          "limit": alert_number(limit.to_int64()),
        },
      )
    })
    if row == @json.null {
      "OUTBOUND_GUARD_UNAVAILABLE"
    } else if n(row, "admitted") >= 1 {
      ""
    } else {
      "OUTBOUND_BULKHEAD_FULL"
    }
  } catch {
    _ => "OUTBOUND_GUARD_UNAVAILABLE"
  }
}

///|
/// Release a shared bulkhead slot lease by deleting its unique token row. The
/// lease expires on its own if the storage delete fails or the process exits.
fn outbound_shared_bulkhead_release(key : String, token : String) -> Bool {
  try {
    let row = db(
      (
        #|with released as (
        #|  delete from bridge.outbound_bulkhead_slots
        #|  where guard_key=$1::jsonb->>'key' and slot_token=$1::jsonb->>'token'
        #|  returning 1
        #|)
        #|select jsonb_build_object('released',(select count(*) from released)) as result
      ),
      args={ "key": key, "token": token },
    )
    row != @json.null
  } catch {
    _ => false
  }
}

///|
fn outbound_shared_cleanup() -> Unit raise {
  ignore(
    db(
      "delete from bridge.outbound_rate_windows where window_start_ms < floor(extract(epoch from now())/60)::bigint*60000 - 600000",
    ),
  )
  ignore(
    db(
      "delete from bridge.outbound_circuits where updated_at_ms < floor(extract(epoch from now())*1000)::bigint - 86400000",
    ),
  )
  ignore(
    db(
      "delete from bridge.outbound_bulkhead_slots where lease_until_ms <= floor(extract(epoch from now())*1000)::bigint",
    ),
  )
}

///|
/// Admit one call at `now_ms` or reject it with a stable error code. Shared
/// quota and circuit callbacks come from `stores`; the returned ticket must be
/// passed to `outbound_exit_with_stores` (or `outbound_exit_at`) exactly once.
fn outbound_enter_with_stores(
  key : String,
  now_ms : UInt64,
  stores : OutboundStores,
) -> OutboundTicket raise {
  let config = outbound_guard_config()
  let slot = outbound_state_slot(key)
  let state = outbound_state(slot)
  let shared_quota = config.shared_rate_limit && config.rate_limit_per_minute > 0
  let shared_circuit = config.shared_circuit
  let shared_bulkhead = config.shared_bulkhead
  let mut probe = false
  if shared_circuit {
    let decision = (stores.circuit_admit)(key, config.cooldown_ms)
    if decision == "OUTBOUND_CIRCUIT_OPEN" {
      state.circuit_rejections += 1UL
      raise Reject(503, decision)
    } else if decision == "probe" {
      probe = true
    } else if !decision.is_empty() {
      state.shared_unavailable += 1UL
      raise Reject(503, decision)
    }
  } else if state.open_until > 0UL {
    if now_ms < state.open_until || state.probe_in_flight {
      state.circuit_rejections += 1UL
      raise Reject(503, "OUTBOUND_CIRCUIT_OPEN")
    }
    probe = true
  }
  let bulkhead_token = if shared_bulkhead {
    outbound_new_token()
  } else {
    ""
  }
  if shared_bulkhead {
    let code = (stores.bulkhead_acquire)(
      key,
      bulkhead_token,
      config.bulkhead_lease_ms,
      config.max_concurrency,
    )
    if code == "OUTBOUND_BULKHEAD_FULL" {
      if probe && shared_circuit {
        ignore((stores.circuit_release)(key))
      }
      state.bulkhead_rejections += 1UL
      raise Reject(503, code)
    } else if !code.is_empty() {
      if probe && shared_circuit {
        ignore((stores.circuit_release)(key))
      }
      state.shared_unavailable += 1UL
      raise Reject(503, code)
    }
  } else if state.in_flight >= config.max_concurrency {
    if probe && shared_circuit {
      ignore((stores.circuit_release)(key))
    }
    state.bulkhead_rejections += 1UL
    raise Reject(503, "OUTBOUND_BULKHEAD_FULL")
  }
  if config.rate_limit_per_minute > 0 {
    if shared_quota {
      let code = (stores.quota)(key, now_ms, config.rate_limit_per_minute)
      if code == "OUTBOUND_RATE_LIMITED" {
        if shared_bulkhead {
          if !(stores.bulkhead_release)(key, bulkhead_token) {
            state.shared_write_failures += 1UL
          }
        }
        if probe && shared_circuit {
          ignore((stores.circuit_release)(key))
        }
        state.rate_rejections += 1UL
        raise Reject(429, code)
      } else if !code.is_empty() {
        if shared_bulkhead {
          if !(stores.bulkhead_release)(key, bulkhead_token) {
            state.shared_write_failures += 1UL
          }
        }
        if probe && shared_circuit {
          ignore((stores.circuit_release)(key))
        }
        state.shared_unavailable += 1UL
        raise Reject(503, code)
      }
    } else {
      if state.window_start == 0UL ||
        now_ms < state.window_start ||
        now_ms - state.window_start >= OUTBOUND_RATE_WINDOW_MS {
        state.window_start = now_ms
        state.window_calls = 0
      }
      if state.window_calls >= config.rate_limit_per_minute {
        if shared_bulkhead {
          if !(stores.bulkhead_release)(key, bulkhead_token) {
            state.shared_write_failures += 1UL
          }
        }
        if probe && shared_circuit {
          ignore((stores.circuit_release)(key))
        }
        state.rate_rejections += 1UL
        raise Reject(429, "OUTBOUND_RATE_LIMITED")
      }
      state.window_calls += 1
    }
  }
  state.in_flight += 1
  if probe {
    state.probe_in_flight = true
  }
  {
    key: slot,
    store_key: key,
    probe,
    threshold: config.failure_threshold,
    cooldown_ms: config.cooldown_ms,
    shared_circuit,
    shared_bulkhead,
    bulkhead_token,
  }
}



///|
fn outbound_production_stores() -> OutboundStores {
  {
    quota: (key, now_ms, limit) => outbound_shared_acquire_code(key, now_ms, limit),
    circuit_admit: (key, lease_ms) => outbound_shared_circuit_admit_code(key, lease_ms),
    circuit_report: (key, ok, probe, threshold, cooldown_ms) =>
      outbound_shared_circuit_report(key, ok, probe, threshold, cooldown_ms),
    circuit_release: key => outbound_shared_circuit_release(key),
    bulkhead_acquire: (key, token, lease_ms, limit) =>
      outbound_shared_bulkhead_acquire_code(key, token, lease_ms, limit),
    bulkhead_release: (key, token) =>
      outbound_shared_bulkhead_release(key, token),
  }
}

///|
fn outbound_enter_at(key : String, now_ms : UInt64) -> OutboundTicket raise {
  outbound_enter_with_stores(key, now_ms, outbound_production_stores())
}

///|
fn outbound_exit_with_stores(
  ticket : OutboundTicket,
  ok : Bool,
  now_ms : UInt64,
  stores : OutboundStores,
) -> Unit {
  let state = outbound_state(ticket.key)
  if state.in_flight > 0 {
    state.in_flight -= 1
  }
  if ticket.probe {
    state.probe_in_flight = false
  }
  if ticket.shared_bulkhead {
    if !(stores.bulkhead_release)(ticket.store_key, ticket.bulkhead_token) {
      state.shared_write_failures += 1UL
    }
  }
  if ticket.shared_circuit {
    if ok {
      state.succeeded += 1UL
    } else {
      state.failed += 1UL
      if ticket.probe {
        state.opened += 1UL
      }
    }
    if !(stores.circuit_report)(
      ticket.store_key,
      ok,
      ticket.probe,
      ticket.threshold,
      ticket.cooldown_ms,
    ) {
      state.shared_write_failures += 1UL
    }
  } else if ok {
    state.failures = 0
    state.open_until = 0UL
    state.succeeded += 1UL
  } else {
    state.failed += 1UL
    if ticket.probe {
      state.failures = 0
      state.open_until = now_ms + ticket.cooldown_ms
      state.opened += 1UL
    } else {
      let next = state.failures + 1
      if next >= ticket.threshold {
        state.failures = 0
        state.open_until = now_ms + ticket.cooldown_ms
        state.opened += 1UL
      } else {
        state.failures = next
      }
    }
  }
}

///|
fn outbound_exit_at(ticket : OutboundTicket, ok : Bool, now_ms : UInt64) -> Unit {
  outbound_exit_with_stores(ticket, ok, now_ms, outbound_production_stores())
}

///|
fn outbound_enter(key : String) -> OutboundTicket raise {
  outbound_enter_at(key, @env.now())
}

///|
fn outbound_exit(ticket : OutboundTicket, ok : Bool) -> Unit {
  outbound_exit_at(ticket, ok, @env.now())
}

///|
/// Run one outbound call under the guard. Availability failures (Reject codes
/// >= 500 or any non-Reject error such as a timeout) count toward the breaker;
/// Reject codes below 500 are treated as a reachable upstream.
async fn[T] outbound_guarded(
  kind : String,
  url : String,
  f : async () -> T raise,
) -> T raise {
  let ticket = outbound_enter(outbound_guard_key(kind, url))
  try {
    let value = f()
    outbound_exit(ticket, true)
    value
  } catch {
    Reject(code, reason) => {
      outbound_exit(ticket, code < 500)
      raise Reject(code, reason)
    }
    e => {
      outbound_exit(ticket, false)
      raise e
    }
  }
}

///|
fn outbound_guard_snapshot() -> Json raise {
  let config = outbound_guard_config()
  let now_ms = @env.now()
  let keys : Array[String] = []
  for key, _ in outbound_states {
    keys.push(key)
  }
  keys.sort()
  let items : Array[Json] = []
  let mut open_count = 0
  let mut probing_count = 0
  let mut in_flight = 0
  let mut succeeded = 0UL
  let mut failed = 0UL
  let mut opened = 0UL
  let mut circuit_rejections = 0UL
  let mut bulkhead_rejections = 0UL
  let mut rate_rejections = 0UL
  let mut shared_unavailable = 0UL
  let mut shared_write_failures = 0UL
  for key in keys {
    match outbound_states.get(key) {
      Some(state) => {
        let is_open = state.open_until > now_ms
        if is_open {
          open_count += 1
        }
        if state.probe_in_flight {
          probing_count += 1
        }
        in_flight += state.in_flight
        succeeded += state.succeeded
        failed += state.failed
        opened += state.opened
        circuit_rejections += state.circuit_rejections
        bulkhead_rejections += state.bulkhead_rejections
        rate_rejections += state.rate_rejections
        shared_unavailable += state.shared_unavailable
        shared_write_failures += state.shared_write_failures
        if items.length() < OUTBOUND_SNAPSHOT_ITEM_LIMIT {
          items.push(
            ({
              "key": key,
              "open": is_open,
              "probing": state.probe_in_flight,
              "failures": alert_number(state.failures.to_int64()),
              "inFlight": alert_number(state.in_flight.to_int64()),
              "succeeded": alert_number(
                state.succeeded.reinterpret_as_int64(),
              ),
              "failed": alert_number(state.failed.reinterpret_as_int64()),
              "opened": alert_number(state.opened.reinterpret_as_int64()),
            } : Json),
          )
        }
      }
      None => ()
    }
  }
  {
    "config": ({
      "maxConcurrency": alert_number(config.max_concurrency.to_int64()),
      "failureThreshold": alert_number(config.failure_threshold.to_int64()),
      "cooldownMs": alert_number(config.cooldown_ms.reinterpret_as_int64()),
      "rateLimitPerMinute": alert_number(
        config.rate_limit_per_minute.to_int64(),
      ),
      "sharedRateLimit": Json::boolean(config.shared_rate_limit),
      "sharedCircuit": Json::boolean(config.shared_circuit),
      "sharedBulkhead": Json::boolean(config.shared_bulkhead),
      "bulkheadLeaseMs": alert_number(
        config.bulkhead_lease_ms.reinterpret_as_int64(),
      ),
    } : Json),
    "keys": alert_number(keys.length().to_int64()),
    "open": alert_number(open_count.to_int64()),
    "probing": alert_number(probing_count.to_int64()),
    "inFlight": alert_number(in_flight.to_int64()),
    "succeeded": alert_number(succeeded.reinterpret_as_int64()),
    "failed": alert_number(failed.reinterpret_as_int64()),
    "opened": alert_number(opened.reinterpret_as_int64()),
    "rejected": ({
      "circuit": alert_number(circuit_rejections.reinterpret_as_int64()),
      "bulkhead": alert_number(bulkhead_rejections.reinterpret_as_int64()),
      "rate": alert_number(rate_rejections.reinterpret_as_int64()),
      "sharedUnavailable": alert_number(
        shared_unavailable.reinterpret_as_int64(),
      ),
    } : Json),
    "sharedWriteFailures": alert_number(
      shared_write_failures.reinterpret_as_int64(),
    ),
    "items": Json::array(items),
  }
}

