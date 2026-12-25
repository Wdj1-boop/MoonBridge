///|
test "maintenance schedule fires immediately, respects intervals and clock rollback" {
  // A zero last-run timestamp means "not run yet": it is due immediately.
  assert_true(maintenance_due(0UL, 0UL, 1000UL))
  assert_true(maintenance_due(999UL, 0UL, 1000UL))
  assert_true(maintenance_due(1000UL, 0UL, 500UL))
  assert_false(maintenance_due(999UL, 500UL, 1000UL))
  assert_true(maintenance_due(2000UL, 1000UL, 1000UL))
  assert_false(maintenance_due(1999UL, 1000UL, 1000UL))
  // Clock rollback must not underflow UInt64 and fire every tick.
  assert_false(maintenance_due(500UL, 1000UL, 100UL))
  // A zero interval disables the scheduled action.
  assert_false(maintenance_due(5000UL, 1000UL, 0UL))
}

///|
test "worker maintenance cadence stays well inside alert and stale windows" {
  assert_true(WORKER_MAINTENANCE_TICK_MS > 0)
  assert_true(
    WORKER_MAINTENANCE_TICK_MS.to_uint64() <= AUDIT_CHAIN_SEAL_INTERVAL_MS,
  )
  // The default AUDIT_CHAIN_LAG threshold is 300 seconds; sealing every second
  // leaves ample room for one long task or a temporarily unavailable database.
  assert_true(AUDIT_CHAIN_SEAL_INTERVAL_MS * 10UL < 300UL * 1000UL)
  assert_true(OUTBOUND_CLEANUP_INTERVAL_MS > 0UL)
  assert_true(WORKER_HEARTBEAT_PRUNE_INTERVAL_MS > 0UL)
  assert_true(ALERT_HISTORY_CLEANUP_INTERVAL_MS > 0UL)
  assert_true(OVERDUE_NOTIFY_INTERVAL_MS > 0UL)
  assert_true(ALERT_DISPATCH_INTERVAL_MS > 0)
}
