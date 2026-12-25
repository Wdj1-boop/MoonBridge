///|
fn heartbeat_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn heartbeat_test_status(f : () -> Unit raise) -> Int32 {
  try {
    f()
    0
  } catch {
    Reject(status, _) => status
    _ => -1
  }
}

///|
test "worker heartbeat ttl defaults, accepts bounds, and fails closed" {
  let key = "MB_WORKER_HEARTBEAT_TTL_SECONDS"
  let saved = @env.get_env_var(key)
  @env.unset_env_var(key)
  assert_eq(WORKER_HEARTBEAT_TTL_DEFAULT_SECONDS, 600)
  assert_eq(
    worker_heartbeat_ttl_seconds(),
    WORKER_HEARTBEAT_TTL_DEFAULT_SECONDS,
  )
  @env.set_env_var(key, "60")
  assert_eq(worker_heartbeat_ttl_seconds(), 60)
  @env.set_env_var(key, " 900 ")
  assert_eq(worker_heartbeat_ttl_seconds(), 900)
  @env.set_env_var(key, "86400")
  assert_eq(worker_heartbeat_ttl_seconds(), 86400)
  for invalid in [
    "", "   ", "abc", "59", "0", "-1", "86401", "1.5", "600s", "999999999999",
  ] {
    @env.set_env_var(key, invalid)
    let code = heartbeat_test_error(() => {
      ignore(worker_heartbeat_ttl_seconds())
    })
    assert_eq(code, "WORKER_HEARTBEAT_TTL_INVALID")
  }
  match saved {
    Some(value) => @env.set_env_var(key, value)
    None => @env.unset_env_var(key)
  }
}

///|
test "worker heartbeat cadence leaves room for missed ticks in stale window" {
  assert_true(WORKER_HEARTBEAT_INTERVAL_MS > 0)
  assert_true(
    WORKER_HEARTBEAT_INTERVAL_MS * 2 <= WORKER_HEARTBEAT_STALE_SECONDS * 1000,
  )
}

///|
test "worker heartbeat ttl sql refuses unchecked values" {
  assert_eq(worker_heartbeat_ttl_sql(600), "make_interval(secs => 600)")
  assert_eq(worker_heartbeat_ttl_sql(60), "make_interval(secs => 60)")
  assert_eq(worker_heartbeat_ttl_sql(86400), "make_interval(secs => 86400)")
  assert_eq(
    heartbeat_test_error(() => {
      ignore(worker_heartbeat_ttl_sql(0))
    }),
    "WORKER_HEARTBEAT_TTL_INVALID",
  )
  assert_eq(
    heartbeat_test_error(() => {
      ignore(worker_heartbeat_ttl_sql(86401))
    }),
    "WORKER_HEARTBEAT_TTL_INVALID",
  )
  assert_eq(
    heartbeat_test_status(() => {
      ignore(worker_heartbeat_prune(-5))
    }),
    503,
  )
}

///|
test "metrics snapshot bounds worker heartbeats by retention window" {
  let sql = metrics_snapshot_sql(600)
  assert_true(
    sql.contains(
      "from bridge.worker_heartbeats w where w.seen_at>=now()-make_interval(secs => 600)",
    ),
  )
  assert_true(
    sql.contains(
      "from bridge.worker_heartbeats where seen_at<now()-interval '15 seconds' and seen_at>=now()-make_interval(secs => 600)",
    ),
  )
  assert_true(sql.contains("'workers'"))
  assert_true(sql.contains("'staleWorkers'"))
  assert_true(sql.contains("'outboxBacklog'"))
  assert_true(sql.contains("from bridge.settings"))
  let custom = metrics_snapshot_sql(120)
  assert_true(custom.contains("make_interval(secs => 120)"))
  assert_false(custom.contains("make_interval(secs => 600)"))
  let invalid = heartbeat_test_error(() => {
    ignore(metrics_snapshot_sql(10))
  })
  assert_eq(invalid, "WORKER_HEARTBEAT_TTL_INVALID")
  assert_eq(
    heartbeat_test_status(() => {
      ignore(metrics_snapshot_sql(86401))
    }),
    503,
  )
}
