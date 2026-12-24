///|
fn outbound_guard_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn outbound_guard_test_save(keys : Array[String]) -> Array[(String, String?)] {
  keys.map(key => (key, @env.get_env_var(key)))
}

///|
fn outbound_guard_test_restore(saved : Array[(String, String?)]) -> Unit {
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}

///|
let outbound_guard_test_keys : Array[String] = [
  "MB_OUTBOUND_MAX_CONCURRENCY",
  "MB_OUTBOUND_FAILURE_THRESHOLD",
  "MB_OUTBOUND_COOLDOWN_SECONDS",
  "MB_OUTBOUND_RATE_LIMIT_PER_MINUTE",
  "MB_OUTBOUND_SHARED_RATE_LIMIT",
]

///|
test "outbound guard configuration defaults and fails closed" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  for key in outbound_guard_test_keys {
    @env.unset_env_var(key)
  }
  let defaults = outbound_guard_config()
  assert_eq(defaults.max_concurrency, 16)
  assert_eq(defaults.failure_threshold, 5)
  assert_eq(defaults.cooldown_ms, 30000UL)
  assert_eq(defaults.rate_limit_per_minute, 0)
  assert_true(!defaults.shared_rate_limit)

  let valid = [
    ("MB_OUTBOUND_MAX_CONCURRENCY", "4"),
    ("MB_OUTBOUND_FAILURE_THRESHOLD", "3"),
    ("MB_OUTBOUND_COOLDOWN_SECONDS", "10"),
    ("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "60"),
    ("MB_OUTBOUND_SHARED_RATE_LIMIT", "true"),
  ]
  for (key, value) in valid {
    @env.set_env_var(key, value)
  }
  let configured = outbound_guard_config()
  assert_eq(configured.max_concurrency, 4)
  assert_eq(configured.failure_threshold, 3)
  assert_eq(configured.cooldown_ms, 10000UL)
  assert_eq(configured.rate_limit_per_minute, 60)
  assert_true(configured.shared_rate_limit)

  let invalid = [
    ("MB_OUTBOUND_MAX_CONCURRENCY", ""),
    ("MB_OUTBOUND_MAX_CONCURRENCY", "0"),
    ("MB_OUTBOUND_MAX_CONCURRENCY", "129"),
    ("MB_OUTBOUND_MAX_CONCURRENCY", "abc"),
    ("MB_OUTBOUND_FAILURE_THRESHOLD", "0"),
    ("MB_OUTBOUND_FAILURE_THRESHOLD", "101"),
    ("MB_OUTBOUND_COOLDOWN_SECONDS", "0"),
    ("MB_OUTBOUND_COOLDOWN_SECONDS", "3601"),
    ("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "-1"),
    ("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "100001"),
    ("MB_OUTBOUND_SHARED_RATE_LIMIT", ""),
    ("MB_OUTBOUND_SHARED_RATE_LIMIT", "yes"),
    ("MB_OUTBOUND_SHARED_RATE_LIMIT", "2"),
  ]
  for (key, value) in invalid {
    for (base_key, base_value) in valid {
      @env.set_env_var(base_key, base_value)
    }
    @env.set_env_var(key, value)
    assert_eq(
      outbound_guard_test_error(() => {
        ignore(outbound_guard_config())
      }),
      "OUTBOUND_CONFIG_INVALID",
    )
  }
  outbound_guard_test_restore(saved)
}

///|
test "outbound guard keys normalize origin and isolate targets" {
  assert_eq(
    outbound_guard_key("model", "https://api.example.test/v1/chat"),
    "model|https://api.example.test:443",
  )
  assert_eq(
    outbound_guard_key("model", "https://api.example.test:8443/v1/chat"),
    "model|https://api.example.test:8443",
  )
  assert_eq(
    outbound_guard_key("service", "http://127.0.0.1:9000/a/b"),
    "service|http://127.0.0.1:9000",
  )
  assert_eq(outbound_guard_key("model", "not a url"), "model|invalid")
  assert_true(
    outbound_guard_key("model", "https://api.example.test") !=
    outbound_guard_key("service", "https://api.example.test"),
  )
}

///|
test "outbound circuit breaker opens probes and recovers" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  @env.set_env_var("MB_OUTBOUND_MAX_CONCURRENCY", "4")
  @env.set_env_var("MB_OUTBOUND_FAILURE_THRESHOLD", "2")
  @env.set_env_var("MB_OUTBOUND_COOLDOWN_SECONDS", "10")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "0")
  outbound_states.clear()
  let key = "model|https://breaker.example.test:443"
  let now = 1000000UL
  let first = outbound_enter_at(key, now)
  assert_true(!first.probe)
  outbound_exit_at(first, false, now)
  let second = outbound_enter_at(key, now + 1UL)
  assert_true(!second.probe)
  outbound_exit_at(second, false, now + 1UL)
  // Threshold reached: the circuit is open and fails fast.
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_at(key, now + 2UL))
    }),
    "OUTBOUND_CIRCUIT_OPEN",
  )
  // After the cooldown exactly one probe is admitted.
  let probe = outbound_enter_at(key, now + 10002UL)
  assert_true(probe.probe)
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_at(key, now + 10003UL))
    }),
    "OUTBOUND_CIRCUIT_OPEN",
  )
  // A failed probe reopens the circuit for another full cooldown.
  outbound_exit_at(probe, false, now + 10003UL)
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_at(key, now + 10004UL))
    }),
    "OUTBOUND_CIRCUIT_OPEN",
  )
  // A successful probe closes the circuit again.
  let probe2 = outbound_enter_at(key, now + 20003UL)
  assert_true(probe2.probe)
  outbound_exit_at(probe2, true, now + 20003UL)
  let normal = outbound_enter_at(key, now + 20004UL)
  assert_true(!normal.probe)
  outbound_exit_at(normal, true, now + 20004UL)

  let snapshot = outbound_guard_snapshot()
  assert_eq(n(get(snapshot, "config"), "failureThreshold"), 2)
  assert_eq(n(snapshot, "open"), 0)
  assert_true(arr(get(snapshot, "items")).length() >= 1)
  let firstItem = arr(get(snapshot, "items"))[0]
  assert_eq(s(firstItem, "key"), key)
  assert_true(!flag(firstItem, "open"))
  outbound_states.clear()
  outbound_guard_test_restore(saved)
}

///|
test "shared outbound quota enforces global window and fails closed" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  @env.set_env_var("MB_OUTBOUND_MAX_CONCURRENCY", "4")
  @env.set_env_var("MB_OUTBOUND_FAILURE_THRESHOLD", "2")
  @env.set_env_var("MB_OUTBOUND_COOLDOWN_SECONDS", "10")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "2")
  @env.set_env_var("MB_OUTBOUND_SHARED_RATE_LIMIT", "true")
  outbound_states.clear()
  let key = "service|https://shared.example.test:443"
  let calls : Map[String, Int32] = Map([])
  let store : (String, UInt64, Int32) -> String = (k, _now, limit) => {
    let count = match calls.get(k) {
      Some(value) => value + 1
      None => 1
    }
    calls[k] = count
    if count <= limit {
      ""
    } else {
      "OUTBOUND_RATE_LIMITED"
    }
  }
  let first = outbound_enter_with_shared(key, 3000000UL, store)
  outbound_exit_at(first, true, 3000000UL)
  let second = outbound_enter_with_shared(key, 3000001UL, store)
  outbound_exit_at(second, true, 3000001UL)
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_shared(key, 3000002UL, store))
    }),
    "OUTBOUND_RATE_LIMITED",
  )
  let other = outbound_enter_with_shared(
    "model|https://other.example.test:443",
    3000002UL,
    store,
  )
  outbound_exit_at(other, true, 3000002UL)

  let failing : (String, UInt64, Int32) -> String = (_k, _now, _limit) => {
    "OUTBOUND_GUARD_UNAVAILABLE"
  }
  let down_key = "service|https://down.example.test:443"
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_shared(down_key, 3000003UL, failing))
    }),
    "OUTBOUND_GUARD_UNAVAILABLE",
  )
  match outbound_states.get(down_key) {
    Some(state) => {
      assert_eq(state.shared_unavailable, 1UL)
      assert_eq(state.in_flight, 0)
      assert_eq(state.failures, 0)
      assert_eq(state.open_until, 0UL)
    }
    None => fail("expected shared guard unavailable state")
  }
  match outbound_states.get(key) {
    Some(state) => {
      assert_eq(state.rate_rejections, 1UL)
      assert_eq(state.window_calls, 0)
      assert_eq(state.in_flight, 0)
      assert_eq(state.failures, 0)
    }
    None => fail("expected shared guard limit state")
  }
  let snapshot = outbound_guard_snapshot()
  assert_true(flag(get(snapshot, "config"), "sharedRateLimit"))
  let rejected = get(snapshot, "rejected")
  assert_eq(n(rejected, "rate"), 1)
  assert_eq(n(rejected, "sharedUnavailable"), 1)
  outbound_states.clear()
  outbound_guard_test_restore(saved)
}

///|
test "outbound bulkhead and rate limit reject without poisoning circuit" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  @env.set_env_var("MB_OUTBOUND_MAX_CONCURRENCY", "1")
  @env.set_env_var("MB_OUTBOUND_FAILURE_THRESHOLD", "5")
  @env.set_env_var("MB_OUTBOUND_COOLDOWN_SECONDS", "30")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "2")
  outbound_states.clear()
  let key = "service|http://127.0.0.1:19090"
  let now = 2000000UL
  let first = outbound_enter_at(key, now)
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_at(key, now + 1UL))
    }),
    "OUTBOUND_BULKHEAD_FULL",
  )
  outbound_exit_at(first, true, now + 1UL)
  let second = outbound_enter_at(key, now + 2UL)
  outbound_exit_at(second, false, now + 2UL)
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_at(key, now + 3UL))
    }),
    "OUTBOUND_RATE_LIMITED",
  )
  // The quota resets after the fixed 60 second window.
  let third = outbound_enter_at(key, now + 60000UL)
  outbound_exit_at(third, true, now + 60000UL)
  match outbound_states.get(key) {
    Some(state) => {
      assert_eq(state.bulkhead_rejections, 1UL)
      assert_eq(state.rate_rejections, 1UL)
      assert_eq(state.failures, 0)
      assert_eq(state.in_flight, 0)
      assert_eq(state.open_until, 0UL)
    }
    None => fail("expected outbound guard state")
  }
  outbound_states.clear()
  outbound_guard_test_restore(saved)
}

///|
async test "outbound guarded calls count availability failures only" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  @env.set_env_var("MB_OUTBOUND_MAX_CONCURRENCY", "4")
  @env.set_env_var("MB_OUTBOUND_FAILURE_THRESHOLD", "1")
  @env.set_env_var("MB_OUTBOUND_COOLDOWN_SECONDS", "30")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "0")
  outbound_states.clear()
  let url = "https://guarded.example.test/v1"
  let key = outbound_guard_key("model", url)

  // A client-side rejection below 500 does not trip the breaker.
  let client_code = try {
    ignore(
      outbound_guarded("model", url, async fn() {
        @async.sleep(1)
        raise Reject(422, "BAD_INPUT")
        ""
      }),
    )
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(client_code, "BAD_INPUT")
  match outbound_states.get(key) {
    Some(state) => {
      assert_eq(state.failures, 0)
      assert_eq(state.open_until, 0UL)
      assert_eq(state.succeeded, 1UL)
    }
    None => fail("expected outbound guard state")
  }

  // An upstream 5xx trips a threshold-1 breaker.
  let upstream_code = try {
    ignore(
      outbound_guarded("model", url, async fn() {
        @async.sleep(1)
        raise Reject(502, "MODEL_UPSTREAM_STATUS")
        ""
      }),
    )
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(upstream_code, "MODEL_UPSTREAM_STATUS")
  match outbound_states.get(key) {
    Some(state) => {
      assert_eq(state.failed, 1UL)
      assert_eq(state.opened, 1UL)
      assert_true(state.open_until > 0UL)
    }
    None => fail("expected outbound guard state")
  }
  let open_code = try {
    ignore(
      outbound_guarded("model", url, async fn() {
        @async.sleep(1)
        "never"
      }),
    )
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(open_code, "OUTBOUND_CIRCUIT_OPEN")

  // A timeout surfaces as its own error and also counts as a failure.
  let timeout_url = "https://timeout.example.test/v1"
  let timeout_code = try {
    ignore(
      outbound_guarded("service", timeout_url, async fn() {
        @async.with_timeout(1, () => @async.sleep(25))
      }),
    )
    "OK"
  } catch {
    @async.TimeoutError => "TIMEOUT"
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(timeout_code, "TIMEOUT")

  outbound_states.remove(key)
  let recovered = outbound_guarded("model", url, async fn() {
    @async.sleep(1)
    "ok"
  })
  assert_eq(recovered, "ok")
  outbound_states.clear()
  outbound_guard_test_restore(saved)
}
