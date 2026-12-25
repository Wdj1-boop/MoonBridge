///|
/// Worker heartbeat freshness and retention.
///
/// A Worker writes its heartbeat every 5 seconds. A heartbeat older than 15
/// seconds counts as stale, which drives the STALE_WORKERS alert and the
/// `staleWorkers` metric. Heartbeat rows are kept for a bounded TTL only: a
/// crashed, restarted, or scaled-down Worker instance must not leave a
/// permanently stale row that keeps the alert firing forever and grows the
/// `workers` payload with instances that no longer exist.
const WORKER_HEARTBEAT_STALE_SECONDS : Int32 = 15

///|
/// Cadence of the dedicated Worker heartbeat loop. The loop runs
/// independently from task execution so a long-running job (for example a
/// remote scan with a 300 second timeout) never delays heartbeat writes and
/// falsely trips STALE_WORKERS.
const WORKER_HEARTBEAT_INTERVAL_MS : Int32 = 5000

///|
/// Default retention window for heartbeat rows of disappeared instances.
const WORKER_HEARTBEAT_TTL_DEFAULT_SECONDS : Int32 = 600

///|
/// Smallest allowed retention window: comfortably above the stale threshold so
/// a live Worker can never age out between two heartbeats.
const WORKER_HEARTBEAT_TTL_MIN_SECONDS : Int32 = 60

///|
/// Largest allowed retention window (24 hours).
const WORKER_HEARTBEAT_TTL_MAX_SECONDS : Int32 = 86400

///|
/// Validates a heartbeat retention window so an unchecked number can never
/// reach a query or a metric predicate.
fn worker_heartbeat_ttl_checked(ttlSeconds : Int32) -> Int32 raise {
  check(
    ttlSeconds >= WORKER_HEARTBEAT_TTL_MIN_SECONDS &&
    ttlSeconds <= WORKER_HEARTBEAT_TTL_MAX_SECONDS,
    503,
    "WORKER_HEARTBEAT_TTL_INVALID",
  )
  ttlSeconds
}

///|
/// Heartbeat retention window in seconds. The optional
/// `MB_WORKER_HEARTBEAT_TTL_SECONDS` must be an integer within 60..86400;
/// malformed or out-of-range values fail closed instead of silently disabling
/// the retention bound.
fn worker_heartbeat_ttl_seconds() -> Int32 raise {
  match @env.get_env_var("MB_WORKER_HEARTBEAT_TTL_SECONDS") {
    None => WORKER_HEARTBEAT_TTL_DEFAULT_SECONDS
    Some(raw) => {
      let text = raw.trim().to_owned()
      check(!text.is_empty(), 503, "WORKER_HEARTBEAT_TTL_INVALID")
      let value : Int32 = @string.from_str(text) catch {
        _ => raise Reject(503, "WORKER_HEARTBEAT_TTL_INVALID")
      }
      worker_heartbeat_ttl_checked(value)
    }
  }
}

///|
/// SQL interval for the validated retention window.
fn worker_heartbeat_ttl_sql(ttlSeconds : Int32) -> String raise {
  "make_interval(secs => " +
  worker_heartbeat_ttl_checked(ttlSeconds).to_string() +
  ")"
}

///|
/// Drops heartbeat rows that outlived the retention window so a disappeared
/// Worker instance stops counting as part of the fleet.
fn worker_heartbeat_prune(ttlSeconds : Int32) -> Unit raise {
  ignore(
    db(
      "delete from bridge.worker_heartbeats where seen_at < now() - " +
      worker_heartbeat_ttl_sql(ttlSeconds),
    ),
  )
}
