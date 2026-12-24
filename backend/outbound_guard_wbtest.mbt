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
  "MB_OUTBOUND_SHARED_CIRCUIT",
  "MB_OUTBOUND_SHARED_BULKHEAD",
  "MB_OUTBOUND_BULKHEAD_LEASE_SECONDS",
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
  assert_true(!defaults.shared_circuit)
  assert_true(!defaults.shared_bulkhead)
  assert_eq(defaults.bulkhead_lease_ms, 300000UL)

  let valid = [
    ("MB_OUTBOUND_MAX_CONCURRENCY", "4"),
    ("MB_OUTBOUND_FAILURE_THRESHOLD", "3"),
    ("MB_OUTBOUND_COOLDOWN_SECONDS", "10"),
    ("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "60"),
    ("MB_OUTBOUND_SHARED_RATE_LIMIT", "true"),
    ("MB_OUTBOUND_SHARED_CIRCUIT", "true"),
    ("MB_OUTBOUND_SHARED_BULKHEAD", "true"),
    ("MB_OUTBOUND_BULKHEAD_LEASE_SECONDS", "120"),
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
  assert_true(configured.shared_circuit)
  assert_true(configured.shared_bulkhead)
  assert_eq(configured.bulkhead_lease_ms, 120000UL)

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
    ("MB_OUTBOUND_SHARED_CIRCUIT", ""),
    ("MB_OUTBOUND_SHARED_CIRCUIT", "yes"),
    ("MB_OUTBOUND_SHARED_CIRCUIT", "2"),
    ("MB_OUTBOUND_SHARED_BULKHEAD", ""),
    ("MB_OUTBOUND_SHARED_BULKHEAD", "yes"),
    ("MB_OUTBOUND_SHARED_BULKHEAD", "2"),
    ("MB_OUTBOUND_BULKHEAD_LEASE_SECONDS", ""),
    ("MB_OUTBOUND_BULKHEAD_LEASE_SECONDS", "0"),
    ("MB_OUTBOUND_BULKHEAD_LEASE_SECONDS", "29"),
    ("MB_OUTBOUND_BULKHEAD_LEASE_SECONDS", "3601"),
    ("MB_OUTBOUND_BULKHEAD_LEASE_SECONDS", "abc"),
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
///|
/// Fake shared circuit row used by the cross-instance coordinator tests.
priv struct OutboundTestCircuitRow {
  mut state : String
  mut failures : Int32
  mut open_until : UInt64
  mut probe_until : UInt64
}

///|
test "shared outbound circuit breaker coordinates instances" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  @env.set_env_var("MB_OUTBOUND_MAX_CONCURRENCY", "4")
  @env.set_env_var("MB_OUTBOUND_FAILURE_THRESHOLD", "2")
  @env.set_env_var("MB_OUTBOUND_COOLDOWN_SECONDS", "10")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "0")
  @env.set_env_var("MB_OUTBOUND_SHARED_RATE_LIMIT", "false")
  @env.set_env_var("MB_OUTBOUND_SHARED_CIRCUIT", "true")
  outbound_states.clear()
  let key = "service|https://circuit.example.test:443"
  let nowRef = [5000000UL]
  let rows : Map[String, OutboundTestCircuitRow] = Map([])
  let releases = [0]
  let admit : (String, UInt64) -> String = (k, lease) => {
    let now = nowRef[0]
    match rows.get(k) {
      None => {
        rows[k] = {
          state: "closed",
          failures: 0,
          open_until: 0UL,
          probe_until: 0UL,
        }
        ""
      }
      Some(row) => {
        if row.state == "closed" {
          ""
        } else if row.state == "open" {
          if row.open_until <= now {
            row.state = "probing"
            row.open_until = 0UL
            row.probe_until = now + lease
            "probe"
          } else {
            "OUTBOUND_CIRCUIT_OPEN"
          }
        } else if row.probe_until <= now {
          row.probe_until = now + lease
          "probe"
        } else {
          "OUTBOUND_CIRCUIT_OPEN"
        }
      }
    }
  }
  let report : (String, Bool, Bool, Int32, UInt64) -> Bool = (
    k,
    ok,
    was_probe,
    threshold,
    cooldown,
  ) => {
    match rows.get(k) {
      None => false
      Some(row) => {
        let now = nowRef[0]
        if ok {
          row.state = "closed"
          row.failures = 0
          row.open_until = 0UL
          row.probe_until = 0UL
        } else if was_probe {
          row.state = "open"
          row.failures = 0
          row.open_until = now + cooldown
          row.probe_until = 0UL
        } else if row.failures + 1 >= threshold {
          row.state = "open"
          row.failures = 0
          row.open_until = now + cooldown
          row.probe_until = 0UL
        } else {
          row.failures = row.failures + 1
        }
        true
      }
    }
  }
  let release : (String) -> Bool = k => {
    releases[0] = releases[0] + 1
    match rows.get(k) {
      Some(row) =>
        if row.state == "probing" {
          row.probe_until = 0UL
        }
      None => ()
    }
    true
  }
  let stores : OutboundStores = {
    quota: (_, _, _) => "",
    circuit_admit: admit,
    circuit_report: report,
    circuit_release: release,
    bulkhead_acquire: (_, _, _, _) => "",
    bulkhead_release: (_, _) => true,
  }
  // Instance A records two failures and opens the shared circuit.
  let first = outbound_enter_with_stores(key, nowRef[0], stores)
  assert_true(!first.probe)
  outbound_exit_with_stores(first, false, nowRef[0], stores)
  let second = outbound_enter_with_stores(key, nowRef[0] + 1UL, stores)
  assert_true(!second.probe)
  outbound_exit_with_stores(second, false, nowRef[0] + 1UL, stores)
  // Instance B has no local breaker state but sees the shared open circuit.
  outbound_states.clear()
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, nowRef[0] + 2UL, stores))
    }),
    "OUTBOUND_CIRCUIT_OPEN",
  )
  // After the cooldown exactly one instance claims the probe lease.
  nowRef[0] = 5010002UL
  let probe = outbound_enter_with_stores(key, nowRef[0], stores)
  assert_true(probe.probe)
  outbound_states.clear()
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, nowRef[0] + 1UL, stores))
    }),
    "OUTBOUND_CIRCUIT_OPEN",
  )
  // A failed probe reopens the shared circuit for another cooldown.
  outbound_exit_with_stores(probe, false, nowRef[0] + 1UL, stores)
  nowRef[0] = 5010004UL
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, nowRef[0], stores))
    }),
    "OUTBOUND_CIRCUIT_OPEN",
  )
  // A probe whose instance crashed is reclaimed after its lease expires.
  nowRef[0] = 5030005UL
  let probe2 = outbound_enter_with_stores(key, nowRef[0], stores)
  assert_true(probe2.probe)
  nowRef[0] = 5035000UL
  outbound_states.clear()
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, nowRef[0], stores))
    }),
    "OUTBOUND_CIRCUIT_OPEN",
  )
  nowRef[0] = 5040006UL
  outbound_states.clear()
  let probe3 = outbound_enter_with_stores(key, nowRef[0], stores)
  assert_true(probe3.probe)
  outbound_exit_with_stores(probe3, true, nowRef[0], stores)
  // A successful probe closes the circuit for every instance.
  outbound_states.clear()
  let normal = outbound_enter_with_stores(key, nowRef[0] + 1UL, stores)
  assert_true(!normal.probe)
  outbound_exit_with_stores(normal, true, nowRef[0] + 1UL, stores)
  match rows.get(key) {
    Some(row) => {
      assert_eq(row.state, "closed")
      assert_eq(row.failures, 0)
      assert_eq(row.open_until, 0UL)
      assert_eq(row.probe_until, 0UL)
    }
    None => fail("expected shared circuit row")
  }
  assert_eq(releases[0], 0)
  outbound_states.clear()
  outbound_guard_test_restore(saved)
}

///|
test "shared outbound circuit releases probes and fails closed on store errors" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  @env.set_env_var("MB_OUTBOUND_MAX_CONCURRENCY", "1")
  @env.set_env_var("MB_OUTBOUND_FAILURE_THRESHOLD", "5")
  @env.set_env_var("MB_OUTBOUND_COOLDOWN_SECONDS", "10")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "0")
  @env.set_env_var("MB_OUTBOUND_SHARED_RATE_LIMIT", "false")
  @env.set_env_var("MB_OUTBOUND_SHARED_CIRCUIT", "true")
  outbound_states.clear()
  let key = "model|https://shared-circuit.example.test:443"
  let releaseCalls = [0]
  let stores : OutboundStores = {
    quota: (_, _, _) => "",
    circuit_admit: (_, _) => "probe",
    circuit_report: (_, _, _, _, _) => true,
    circuit_release: _ => {
      releaseCalls[0] = releaseCalls[0] + 1
      true
    },
    bulkhead_acquire: (_, _, _, _) => "",
    bulkhead_release: (_, _) => true,
  }
  let state = outbound_state(outbound_state_slot(key))
  state.in_flight = 1
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, 6000000UL, stores))
    }),
    "OUTBOUND_BULKHEAD_FULL",
  )
  assert_eq(releaseCalls[0], 1)
  assert_eq(state.in_flight, 1)
  state.in_flight = 0
  // Shared circuit storage failure fails closed without consuming the bulkhead.
  let down : OutboundStores = {
    quota: (_, _, _) => "",
    circuit_admit: (_, _) => "OUTBOUND_GUARD_UNAVAILABLE",
    circuit_report: (_, _, _, _, _) => false,
    circuit_release: _ => false,
    bulkhead_acquire: (_, _, _, _) => "",
    bulkhead_release: (_, _) => true,
  }
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, 6000001UL, down))
    }),
    "OUTBOUND_GUARD_UNAVAILABLE",
  )
  match outbound_states.get(key) {
    Some(row) => {
      assert_eq(row.shared_unavailable, 1UL)
      assert_eq(row.in_flight, 0)
      assert_eq(row.failures, 0)
      assert_eq(row.circuit_rejections, 0UL)
    }
    None => fail("expected shared circuit state")
  }
  // Report failures are counted locally without losing the call result.
  let okStores : OutboundStores = {
    quota: (_, _, _) => "",
    circuit_admit: (_, _) => "",
    circuit_report: (_, _, _, _, _) => false,
    circuit_release: _ => true,
    bulkhead_acquire: (_, _, _, _) => "",
    bulkhead_release: (_, _) => true,
  }
  let ticket = outbound_enter_with_stores(key, 6000002UL, okStores)
  outbound_exit_with_stores(ticket, true, 6000002UL, okStores)
  match outbound_states.get(key) {
    Some(row) => {
      assert_eq(row.shared_write_failures, 1UL)
      assert_eq(row.in_flight, 0)
      assert_eq(row.succeeded, 1UL)
    }
    None => fail("expected shared write failure state")
  }
  let snapshot = outbound_guard_snapshot()
  assert_true(flag(get(snapshot, "config"), "sharedCircuit"))
  assert_eq(n(snapshot, "sharedWriteFailures"), 1)
  outbound_states.clear()
  outbound_guard_test_restore(saved)
}
///|
/// Test-only entry helper that supplies a shared quota store and keeps the
/// circuit stores inert (local circuit semantics remain in effect).
fn outbound_enter_with_shared(
  key : String,
  now_ms : UInt64,
  shared_quota : (String, UInt64, Int32) -> String,
) -> OutboundTicket raise {
  outbound_enter_with_stores(
    key,
    now_ms,
    {
      quota: shared_quota,
      circuit_admit: (_, _) => "",
      circuit_report: (_, _, _, _, _) => true,
      circuit_release: _ => true,
      bulkhead_acquire: (_, _, _, _) => "",
      bulkhead_release: (_, _) => true,
    },
  )
}
///|
/// Fake shared bulkhead slot row used by the cross-instance coordinator tests.
priv struct OutboundTestBulkheadSlot {
  token : String
  lease_until : UInt64
}

///|
test "shared outbound bulkhead coordinates instances and reclaims leases" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  @env.set_env_var("MB_OUTBOUND_MAX_CONCURRENCY", "1")
  @env.set_env_var("MB_OUTBOUND_FAILURE_THRESHOLD", "5")
  @env.set_env_var("MB_OUTBOUND_COOLDOWN_SECONDS", "10")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "0")
  @env.set_env_var("MB_OUTBOUND_SHARED_RATE_LIMIT", "false")
  @env.set_env_var("MB_OUTBOUND_SHARED_CIRCUIT", "false")
  @env.set_env_var("MB_OUTBOUND_SHARED_BULKHEAD", "true")
  @env.set_env_var("MB_OUTBOUND_BULKHEAD_LEASE_SECONDS", "30")
  outbound_states.clear()
  let key = "service|https://shared-bulkhead.example.test:443"
  let nowRef = [7000000UL]
  let slots : Array[OutboundTestBulkheadSlot] = []
  let releaseCalls = [0]
  let releaseFails = [false]
  let acquire : (String, String, UInt64, Int32) -> String = (
    _k,
    token,
    lease_ms,
    limit,
  ) => {
    let now = nowRef[0]
    let kept : Array[OutboundTestBulkheadSlot] = []
    for slot in slots {
      if slot.lease_until > now {
        kept.push(slot)
      }
    }
    slots.clear()
    for slot in kept {
      slots.push(slot)
    }
    if slots.length() >= limit {
      "OUTBOUND_BULKHEAD_FULL"
    } else {
      slots.push({ token, lease_until: now + lease_ms })
      ""
    }
  }
  let release : (String, String) -> Bool = (_k, token) => {
    releaseCalls[0] = releaseCalls[0] + 1
    if releaseFails[0] {
      return false
    }
    let kept : Array[OutboundTestBulkheadSlot] = []
    for slot in slots {
      if slot.token != token {
        kept.push(slot)
      }
    }
    slots.clear()
    for slot in kept {
      slots.push(slot)
    }
    true
  }
  let stores : OutboundStores = {
    quota: (_, _, _) => "",
    circuit_admit: (_, _) => "",
    circuit_report: (_, _, _, _, _) => true,
    circuit_release: _ => true,
    bulkhead_acquire: acquire,
    bulkhead_release: release,
  }
  // Instance A acquires the only shared slot.
  let first = outbound_enter_with_stores(key, nowRef[0], stores)
  assert_true(first.shared_bulkhead)
  assert_eq(slots.length(), 1)
  match outbound_states.get(key) {
    Some(state) => assert_eq(state.in_flight, 1)
    None => fail("expected shared bulkhead state")
  }
  // Instance B has no local in-flight state but sees the shared slot taken.
  outbound_states.clear()
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, nowRef[0] + 1UL, stores))
    }),
    "OUTBOUND_BULKHEAD_FULL",
  )
  match outbound_states.get(key) {
    Some(state) => {
      assert_eq(state.in_flight, 0)
      assert_eq(state.bulkhead_rejections, 1UL)
      assert_eq(state.failures, 0)
      assert_eq(state.open_until, 0UL)
    }
    None => fail("expected rejected shared bulkhead state")
  }
  // Releasing the ticket frees the shared slot for other instances.
  outbound_exit_with_stores(first, true, nowRef[0] + 1UL, stores)
  assert_eq(slots.length(), 0)
  outbound_states.clear()
  let second = outbound_enter_with_stores(key, nowRef[0] + 2UL, stores)
  assert_eq(slots.length(), 1)
  // Simulate an instance crash by never exiting and advancing past the lease.
  nowRef[0] = nowRef[0] + 30003UL
  outbound_states.clear()
  let reclaimed = outbound_enter_with_stores(key, nowRef[0], stores)
  assert_eq(slots.length(), 1)
  // A failed lease release is counted without discarding the call outcome.
  releaseFails[0] = true
  outbound_exit_with_stores(reclaimed, true, nowRef[0] + 1UL, stores)
  nowRef[0] = nowRef[0] + 2UL
  outbound_exit_with_stores(second, true, nowRef[0], stores)
  assert_eq(releaseCalls[0], 3)
  match outbound_states.get(key) {
    Some(state) => {
      assert_eq(state.shared_write_failures, 2UL)
      assert_eq(state.in_flight, 0)
    }
    None => fail("expected shared bulkhead release failure state")
  }
  let snapshot = outbound_guard_snapshot()
  assert_true(flag(get(snapshot, "config"), "sharedBulkhead"))
  assert_eq(n(get(snapshot, "config"), "bulkheadLeaseMs"), 30000)
  outbound_states.clear()
  outbound_guard_test_restore(saved)
}

///|
test "shared outbound bulkhead fails closed and releases on later rejections" {
  let saved = outbound_guard_test_save(outbound_guard_test_keys)
  @env.set_env_var("MB_OUTBOUND_MAX_CONCURRENCY", "2")
  @env.set_env_var("MB_OUTBOUND_FAILURE_THRESHOLD", "5")
  @env.set_env_var("MB_OUTBOUND_COOLDOWN_SECONDS", "10")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "1")
  @env.set_env_var("MB_OUTBOUND_SHARED_RATE_LIMIT", "false")
  @env.set_env_var("MB_OUTBOUND_SHARED_CIRCUIT", "false")
  @env.set_env_var("MB_OUTBOUND_SHARED_BULKHEAD", "true")
  outbound_states.clear()
  let key = "model|https://bulkhead-quota.example.test:443"
  let active = [0]
  let releaseCalls = [0]
  let acquire : (String, String, UInt64, Int32) -> String = (
    _k,
    _token,
    _lease,
    _limit,
  ) => {
    active[0] = active[0] + 1
    ""
  }
  let release : (String, String) -> Bool = (_k, _token) => {
    releaseCalls[0] = releaseCalls[0] + 1
    if active[0] > 0 {
      active[0] = active[0] - 1
    }
    true
  }
  let stores : OutboundStores = {
    quota: (_, _, _) => "",
    circuit_admit: (_, _) => "",
    circuit_report: (_, _, _, _, _) => true,
    circuit_release: _ => true,
    bulkhead_acquire: acquire,
    bulkhead_release: release,
  }
  let first = outbound_enter_with_stores(key, 8000000UL, stores)
  outbound_exit_with_stores(first, true, 8000000UL, stores)
  assert_eq(active[0], 0)
  assert_eq(releaseCalls[0], 1)
  // The second call acquires the shared slot, then the local quota rejects it.
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, 8000001UL, stores))
    }),
    "OUTBOUND_RATE_LIMITED",
  )
  assert_eq(active[0], 0)
  assert_eq(releaseCalls[0], 2)
  match outbound_states.get(key) {
    Some(state) => {
      assert_eq(state.rate_rejections, 1UL)
      assert_eq(state.in_flight, 0)
      assert_eq(state.shared_write_failures, 0UL)
    }
    None => fail("expected bulkhead quota rejection state")
  }
  // A shared quota rejection also releases the shared bulkhead slot.
  @env.set_env_var("MB_OUTBOUND_SHARED_RATE_LIMIT", "true")
  let sharedQuota : OutboundStores = {
    quota: (_, _, _) => "OUTBOUND_RATE_LIMITED",
    circuit_admit: (_, _) => "",
    circuit_report: (_, _, _, _, _) => true,
    circuit_release: _ => true,
    bulkhead_acquire: acquire,
    bulkhead_release: release,
  }
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, 8000002UL, sharedQuota))
    }),
    "OUTBOUND_RATE_LIMITED",
  )
  assert_eq(active[0], 0)
  assert_eq(releaseCalls[0], 3)
  // Storage failure fails closed without consuming a slot or tripping the breaker.
  outbound_states.clear()
  let down : OutboundStores = {
    quota: (_, _, _) => "",
    circuit_admit: (_, _) => "",
    circuit_report: (_, _, _, _, _) => true,
    circuit_release: _ => true,
    bulkhead_acquire: (_, _, _, _) => "OUTBOUND_GUARD_UNAVAILABLE",
    bulkhead_release: (_, _) => false,
  }
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(key, 8000003UL, down))
    }),
    "OUTBOUND_GUARD_UNAVAILABLE",
  )
  match outbound_states.get(key) {
    Some(state) => {
      assert_eq(state.shared_unavailable, 1UL)
      assert_eq(state.in_flight, 0)
      assert_eq(state.failures, 0)
      assert_eq(state.open_until, 0UL)
    }
    None => fail("expected bulkhead store failure state")
  }
  // A shared-circuit probe denied by a full shared bulkhead releases its lease.
  let probeKey = "model|https://bulkhead-probe.example.test:443"
  let probeReleases = [0]
  let probeStores : OutboundStores = {
    quota: (_, _, _) => "",
    circuit_admit: (_, _) => "probe",
    circuit_report: (_, _, _, _, _) => true,
    circuit_release: _ => {
      probeReleases[0] = probeReleases[0] + 1
      true
    },
    bulkhead_acquire: (_, _, _, _) => "OUTBOUND_BULKHEAD_FULL",
    bulkhead_release: (_, _) => true,
  }
  @env.set_env_var("MB_OUTBOUND_SHARED_CIRCUIT", "true")
  @env.set_env_var("MB_OUTBOUND_RATE_LIMIT_PER_MINUTE", "0")
  outbound_states.clear()
  assert_eq(
    outbound_guard_test_error(() => {
      ignore(outbound_enter_with_stores(probeKey, 8000010UL, probeStores))
    }),
    "OUTBOUND_BULKHEAD_FULL",
  )
  assert_eq(probeReleases[0], 1)
  outbound_states.clear()
  outbound_guard_test_restore(saved)
}
