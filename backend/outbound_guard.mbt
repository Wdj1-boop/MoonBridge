///|
/// Outbound service protection: per-target concurrency bulkhead, circuit
/// breaker and optional rate limit for every outbound HTTP dependency (ERP
/// connector, registered interface services, model providers and the remote
/// worker).
///
/// State is process-local and keyed by target kind plus normalized origin
/// (`scheme://host:port`). It is bounded so administrator-configured targets
/// cannot grow memory without limit. Every state transition is synchronous in
/// the single-threaded async runtime, so counts cannot interleave between an
/// acquire and its matching release.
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
}

///|
priv struct OutboundTicket {
  key : String
  probe : Bool
  threshold : Int32
  cooldown_ms : UInt64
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
  {
    max_concurrency,
    failure_threshold,
    cooldown_ms: (cooldown_seconds * 1000).to_uint64(),
    rate_limit_per_minute,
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
      }
      outbound_states[slot] = state
      state
    }
  }
}

///|
/// Admit one call at `now_ms` or reject it with a stable error code. The
/// returned ticket must be passed to `outbound_exit` exactly once.
fn outbound_enter_at(key : String, now_ms : UInt64) -> OutboundTicket raise {
  let config = outbound_guard_config()
  let slot = outbound_state_slot(key)
  let state = outbound_state(slot)
  if config.rate_limit_per_minute > 0 {
    if state.window_start == 0UL ||
      now_ms < state.window_start ||
      now_ms - state.window_start >= OUTBOUND_RATE_WINDOW_MS {
      state.window_start = now_ms
      state.window_calls = 0
    }
    if state.window_calls >= config.rate_limit_per_minute {
      state.rate_rejections += 1UL
      raise Reject(429, "OUTBOUND_RATE_LIMITED")
    }
  }
  let mut probe = false
  if state.open_until > 0UL {
    if now_ms < state.open_until || state.probe_in_flight {
      state.circuit_rejections += 1UL
      raise Reject(503, "OUTBOUND_CIRCUIT_OPEN")
    }
    probe = true
  }
  if state.in_flight >= config.max_concurrency {
    state.bulkhead_rejections += 1UL
    raise Reject(503, "OUTBOUND_BULKHEAD_FULL")
  }
  if config.rate_limit_per_minute > 0 {
    state.window_calls += 1
  }
  state.in_flight += 1
  if probe {
    state.probe_in_flight = true
  }
  {
    key: slot,
    probe,
    threshold: config.failure_threshold,
    cooldown_ms: config.cooldown_ms,
  }
}

///|
fn outbound_exit_at(ticket : OutboundTicket, ok : Bool, now_ms : UInt64) -> Unit {
  let state = outbound_state(ticket.key)
  if state.in_flight > 0 {
    state.in_flight -= 1
  }
  if ticket.probe {
    state.probe_in_flight = false
  }
  if ok {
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
    } : Json),
    "items": Json::array(items),
  }
}

