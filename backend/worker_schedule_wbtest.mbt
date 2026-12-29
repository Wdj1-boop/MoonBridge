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

///|
test "worker idle polling backs off and caps while keeping the first poll responsive" {
  assert_eq(worker_idle_sleep_ms(0), WORKER_IDLE_SLEEP_MS)
  assert_eq(worker_idle_sleep_ms(1), WORKER_IDLE_SLEEP_MS)
  assert_eq(worker_idle_sleep_ms(2), WORKER_IDLE_SLEEP_MS * 2)
  assert_eq(worker_idle_sleep_ms(3), WORKER_IDLE_SLEEP_MS * 4)
  assert_eq(worker_idle_sleep_ms(4), WORKER_IDLE_MAX_SLEEP_MS)
  assert_eq(worker_idle_sleep_ms(1_000_000), WORKER_IDLE_MAX_SLEEP_MS)
  assert_true(WORKER_IDLE_SLEEP_MS > 0)
  assert_true(WORKER_IDLE_SLEEP_MS * 4 <= WORKER_IDLE_MAX_SLEEP_MS)
}

///|
test "idle worker polling cuts claim transactions over a minute by more than 75%" {
  let mut idle = 0
  let mut elapsed = 0
  let mut polls = 0
  while elapsed < 60000 {
    polls += 1
    idle += 1
    elapsed += worker_idle_sleep_ms(idle)
  }
  let legacyPolls = 60000 / 200
  assert_eq(legacyPolls, 300)
  assert_true(polls >= 55 && polls <= 65)
  assert_true(polls * 4 <= legacyPolls)
}
