///|
fn alerts_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn alerts_test_thresholds() -> AlertThresholds {
  {
    stale_workers: 1,
    outbox_backlog: 100,
    dead_letters: 1,
    unresolved: 5,
    queue_age_seconds: 300,
    unknown_age_seconds: 900,
    audit_archive_failures: 1,
    audit_chain_lag_seconds: 300,
    model_budget_micros: 0L,
  }
}

///|
fn alerts_test_snapshot() -> Json {
  {
    "states": { "QUEUED": 0, "SUCCEEDED": 3 },
    "deadLetters": 0,
    "oldestQueued": null,
    "oldestQueuedAgeSeconds": 0,
    "oldestUnknown": null,
    "oldestUnknownAgeSeconds": 0,
    "unresolved": 0,
    "outboxBacklog": 0,
    "workers": [],
    "staleWorkers": 0,
    "auditArchiveFailures": 0,
    "auditChainEntries": 0,
    "auditChainUnsealed": 0,
    "auditChainOldestUnsealedAgeSeconds": 0,
    "writes": true,
  }
}

///|
test "alert thresholds use defaults and reject invalid environment values" {
  let keys = [
    "MB_ALERT_STALE_WORKERS",
    "MB_ALERT_OUTBOX_BACKLOG",
    "MB_ALERT_DEAD_LETTERS",
    "MB_ALERT_UNRESOLVED",
    "MB_ALERT_QUEUE_AGE_SECONDS",
    "MB_ALERT_UNKNOWN_AGE_SECONDS",
    "MB_ALERT_AUDIT_ARCHIVE_FAILURES",
    "MB_ALERT_AUDIT_CHAIN_LAG_SECONDS",
  ]
  let saved : Array[(String, String?)] = keys.map(key => (key, @env.get_env_var(key)))
  for key in keys {
    @env.unset_env_var(key)
  }
  let defaults = alert_thresholds()
  assert_eq(defaults.stale_workers, 1)
  assert_eq(defaults.outbox_backlog, 100)
  assert_eq(defaults.dead_letters, 1)
  assert_eq(defaults.unresolved, 5)
  assert_eq(defaults.queue_age_seconds, 300)
  assert_eq(defaults.unknown_age_seconds, 900)
  assert_eq(defaults.audit_archive_failures, 1)
  assert_eq(defaults.audit_chain_lag_seconds, 300)

  @env.set_env_var("MB_ALERT_OUTBOX_BACKLOG", "42")
  @env.set_env_var("MB_ALERT_QUEUE_AGE_SECONDS", "120")
  @env.set_env_var("MB_ALERT_AUDIT_CHAIN_LAG_SECONDS", "180")
  let overridden = alert_thresholds()
  assert_eq(overridden.outbox_backlog, 42)
  assert_eq(overridden.queue_age_seconds, 120)
  assert_eq(overridden.audit_chain_lag_seconds, 180)
  let json = alert_thresholds_json(overridden)
  assert_eq(n(json, "outboxBacklog"), 42)
  assert_eq(n(json, "queueAgeSeconds"), 120)
  assert_eq(n(json, "deadLetters"), 1)
  assert_eq(n(json, "auditChainLagSeconds"), 180)

  for bad in ["", "0", "-1", "abc", "2000000"] {
    @env.set_env_var("MB_ALERT_OUTBOX_BACKLOG", bad)
    assert_eq(
      alerts_test_error(() => {
        ignore(alert_thresholds())
      }),
      "ALERT_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_ALERT_OUTBOX_BACKLOG", "100")
  for bad in ["0", "-5", "2592001", "1.5"] {
    @env.set_env_var("MB_ALERT_QUEUE_AGE_SECONDS", bad)
    assert_eq(
      alerts_test_error(() => {
        ignore(alert_thresholds())
      }),
      "ALERT_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_ALERT_QUEUE_AGE_SECONDS", "300")
  for bad in ["0", "-5", "2592001", "1.5"] {
    @env.set_env_var("MB_ALERT_AUDIT_CHAIN_LAG_SECONDS", bad)
    assert_eq(
      alerts_test_error(() => {
        ignore(alert_thresholds())
      }),
      "ALERT_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_ALERT_AUDIT_CHAIN_LAG_SECONDS", "300")
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}

///|
test "alert evaluation stays quiet for a healthy snapshot and handles malformed values" {
  let thresholds = alerts_test_thresholds()
  let healthy = alerts_test_snapshot()
  let report = metrics_view(healthy, thresholds)
  assert_eq(arr(get(report, "alerts")).length(), 0)
  assert_eq(s(get(report, "alertSummary"), "status"), "ok")
  assert_eq(n(get(report, "alertSummary"), "total"), 0)
  assert_eq(n(get(report, "alertThresholds"), "queueAgeSeconds"), 300)
  assert_eq(n(get(report, "alertThresholds"), "auditChainLagSeconds"), 300)
  assert_true(flag(report, "writes"))

  let malformed : Json = {
    "deadLetters": "many",
    "outboxBacklog": -3,
    "staleWorkers": null,
    "unresolved": true,
    "auditChainUnsealed": "many",
    "auditChainOldestUnsealedAgeSeconds": -4,
  }
  let malformed_alerts = evaluate_alerts(malformed, thresholds)
  assert_eq(malformed_alerts.length(), 0)
  assert_eq(s(alert_summary(malformed_alerts), "status"), "ok")
}

///|
test "alert evaluation triggers on boundaries and orders critical before warning" {
  let thresholds = alerts_test_thresholds()

  // At one below the threshold nothing fires.
  let quiet = alerts_test_snapshot()
  let near : Json = join(quiet, {
    "deadLetters": 0,
    "oldestUnknownAgeSeconds": 899,
    "auditArchiveFailures": 0,
    "staleWorkers": 0,
    "outboxBacklog": 99,
    "unresolved": 4,
    "oldestQueuedAgeSeconds": 299,
    "auditChainOldestUnsealedAgeSeconds": 299,
  })
  assert_eq(evaluate_alerts(near, thresholds).length(), 0)

  let breaching : Json = join(quiet, {
    "deadLetters": 2,
    "oldestUnknownAgeSeconds": 900,
    "auditArchiveFailures": 1,
    "staleWorkers": 1,
    "outboxBacklog": 100,
    "unresolved": 5,
    "oldestQueuedAgeSeconds": 300,
    "auditChainOldestUnsealedAgeSeconds": 300,
  })
  let alerts = evaluate_alerts(breaching, thresholds)
  assert_eq(alerts.length(), 8)
  let expected = [
    ("DEAD_LETTERS", "critical", "deadLetters", 2, 1),
    ("UNKNOWN_AGE", "critical", "oldestUnknownAgeSeconds", 900, 900),
    ("AUDIT_ARCHIVE_FAILURES", "critical", "auditArchiveFailures", 1, 1),
    ("STALE_WORKERS", "warning", "staleWorkers", 1, 1),
    ("OUTBOX_BACKLOG", "warning", "outboxBacklog", 100, 100),
    ("UNRESOLVED_OPERATIONS", "warning", "unresolved", 5, 5),
    ("QUEUE_AGE", "warning", "oldestQueuedAgeSeconds", 300, 300),
    ("AUDIT_CHAIN_LAG", "warning", "auditChainOldestUnsealedAgeSeconds", 300, 300),
  ]
  for i, (code, severity, metric, value, threshold) in expected {
    let alert = alerts[i]
    assert_eq(s(alert, "code"), code)
    assert_eq(s(alert, "severity"), severity)
    assert_eq(s(alert, "metric"), metric)
    assert_eq(n(alert, "value"), value)
    assert_eq(n(alert, "threshold"), threshold)
    assert_true(!s(alert, "message").is_empty())
  }
  let report = metrics_view(breaching, thresholds)
  let summary = get(report, "alertSummary")
  assert_eq(s(summary, "status"), "critical")
  assert_eq(n(summary, "critical"), 3)
  assert_eq(n(summary, "warning"), 5)
  assert_eq(n(summary, "total"), 8)
  assert_eq(n(get(report, "states"), "SUCCEEDED"), 3)
}

///|
test "caplimited snapshot still reports warning-level capacity pressure" {
  let thresholds = alerts_test_thresholds()
  let snapshot : Json = join(alerts_test_snapshot(), {
    "outboxBacklog": 150,
    "unresolved": 7,
    "oldestQueuedAgeSeconds": 620,
  })
  let alerts = evaluate_alerts(snapshot, thresholds)
  assert_eq(alerts.length(), 3)
  assert_eq(s(alerts[0], "code"), "OUTBOX_BACKLOG")
  assert_eq(s(alerts[0], "severity"), "warning")
  assert_eq(s(alerts[1], "code"), "UNRESOLVED_OPERATIONS")
  assert_eq(s(alerts[2], "code"), "QUEUE_AGE")
  let summary = alert_summary(alerts)
  assert_eq(s(summary, "status"), "warning")
  assert_eq(n(summary, "critical"), 0)
  assert_eq(n(summary, "warning"), 3)
  // Very large counters are preserved as exact JSON integers.
  let huge : Json = join(alerts_test_snapshot(), { "outboxBacklog": 9007199254740992 })
  let huge_alerts = evaluate_alerts(huge, thresholds)
  assert_eq(huge_alerts.length(), 1)
  assert_true(Json::stringify(huge_alerts[0]).contains("9007199254740992"))
}
