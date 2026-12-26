///|
/// Cadence of the Worker maintenance scheduler. Periodic maintenance (audit
/// chain sealing, expired-row cleanup and overdue notifications) runs in its
/// own background coroutine so a long-running job (up to 300 seconds for
/// remote scans) can never delay chain sealing, retention or alerting.
const WORKER_MAINTENANCE_TICK_MS : Int32 = 250

///|
const AUDIT_CHAIN_SEAL_INTERVAL_MS : UInt64 = 1000UL

///|
const OUTBOUND_CLEANUP_INTERVAL_MS : UInt64 = 60000UL

///|
const WORKER_HEARTBEAT_PRUNE_INTERVAL_MS : UInt64 = 30000UL

///|
const ALERT_HISTORY_CLEANUP_INTERVAL_MS : UInt64 = 3600000UL

///|
const OVERDUE_NOTIFY_INTERVAL_MS : UInt64 = 30000UL

///|
const ALERT_DISPATCH_INTERVAL_MS : Int32 = 30000

///|
const REPORT_SCHEDULER_INTERVAL_MS : UInt64 = 5000UL

///|
/// True when a periodic action is due at `now_ms` given the previous run time
/// `last_ms`. A zero `last_ms` means the action has not run yet and is due
/// immediately. The comparison tolerates a backwards clock by waiting for the
/// next due timestamp instead of underflowing unsigned subtraction. A zero
/// interval never runs.
fn maintenance_due(
  now_ms : UInt64,
  last_ms : UInt64,
  interval_ms : UInt64,
) -> Bool {
  interval_ms > 0UL &&
  (last_ms == 0UL || (now_ms >= last_ms && now_ms - last_ms >= interval_ms))
}
