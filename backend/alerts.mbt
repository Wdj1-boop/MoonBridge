///|
/// Runtime alert thresholds and capacity-oriented evaluation for the
/// authorized metrics endpoint. Configuration is validated fail closed so a
/// malformed threshold cannot silently disable monitoring.
priv struct AlertThresholds {
  stale_workers : Int32
  outbox_backlog : Int32
  dead_letters : Int32
  unresolved : Int32
  queue_age_seconds : Int32
  unknown_age_seconds : Int32
  audit_archive_failures : Int32
  audit_chain_lag_seconds : Int32
  model_budget_micros : Int64
}

///|
fn alert_number(value : Int64) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
fn alert_env_int(key : String, fallback : Int32, maximum : Int32) -> Int32 raise {
  match @env.get_env_var(key) {
    None => fallback
    Some(raw) => {
      let text = raw.trim().to_owned()
      check(!text.is_empty(), 503, "ALERT_CONFIG_INVALID")
      let value : Int32 = @string.from_str(text) catch {
        _ => raise Reject(503, "ALERT_CONFIG_INVALID")
      }
      check(value >= 1 && value <= maximum, 503, "ALERT_CONFIG_INVALID")
      value
    }
  }
}

///|
fn alert_thresholds() -> AlertThresholds raise {
  let max_count = 1000000
  let max_age = 2592000
  let cost = cost_config()
  let thresholds : AlertThresholds = {
    stale_workers: alert_env_int("MB_ALERT_STALE_WORKERS", 1, max_count),
    outbox_backlog: alert_env_int("MB_ALERT_OUTBOX_BACKLOG", 100, max_count),
    dead_letters: alert_env_int("MB_ALERT_DEAD_LETTERS", 1, max_count),
    unresolved: alert_env_int("MB_ALERT_UNRESOLVED", 5, max_count),
    queue_age_seconds: alert_env_int(
      "MB_ALERT_QUEUE_AGE_SECONDS",
      300,
      max_age,
    ),
    unknown_age_seconds: alert_env_int(
      "MB_ALERT_UNKNOWN_AGE_SECONDS",
      900,
      max_age,
    ),
    audit_archive_failures: alert_env_int(
      "MB_ALERT_AUDIT_ARCHIVE_FAILURES",
      1,
      max_count,
    ),
    audit_chain_lag_seconds: alert_env_int(
      "MB_ALERT_AUDIT_CHAIN_LAG_SECONDS",
      300,
      max_age,
    ),
    model_budget_micros: cost.monthly_budget_micros,
  }
  thresholds
}

///|
fn alert_thresholds_json(thresholds : AlertThresholds) -> Json {
  {
    "staleWorkers": alert_number(thresholds.stale_workers.to_int64()),
    "outboxBacklog": alert_number(thresholds.outbox_backlog.to_int64()),
    "deadLetters": alert_number(thresholds.dead_letters.to_int64()),
    "unresolved": alert_number(thresholds.unresolved.to_int64()),
    "queueAgeSeconds": alert_number(thresholds.queue_age_seconds.to_int64()),
    "unknownAgeSeconds": alert_number(thresholds.unknown_age_seconds.to_int64()),
    "auditArchiveFailures": alert_number(
      thresholds.audit_archive_failures.to_int64(),
    ),
    "auditChainLagSeconds": alert_number(
      thresholds.audit_chain_lag_seconds.to_int64(),
    ),
    "modelMonthlyBudgetMicros": alert_number(
      thresholds.model_budget_micros,
    ),
  }
}

///|
fn alert_metric(snapshot : Json, key : String) -> Int64 {
  match get(snapshot, key) {
    Number(value, ..) if value.is_finite() && value > 0.0 && value <= 9007199254740992.0 =>
      value.to_int64()
    _ => 0L
  }
}

///|
fn push_alert(
  alerts : Array[Json],
  severity : String,
  code : String,
  metric : String,
  value : Int64,
  threshold : Int64,
  message : String,
) -> Unit {
  alerts.push({
    "code": code,
    "severity": severity,
    "metric": metric,
    "value": alert_number(value),
    "threshold": alert_number(threshold),
    "message": message,
  })
}

///|
fn alert_if_reached(
  alerts : Array[Json],
  snapshot : Json,
  severity : String,
  code : String,
  metric : String,
  threshold : Int32,
  message : String,
) -> Unit {
  let value = alert_metric(snapshot, metric)
  if value >= threshold.to_int64() {
    push_alert(
      alerts,
      severity,
      code,
      metric,
      value,
      threshold.to_int64(),
      message,
    )
  }
}

///|
fn evaluate_alerts(snapshot : Json, thresholds : AlertThresholds) -> Array[Json] {
  let alerts : Array[Json] = []
  // Critical conditions first so callers get a stable, reviewable order.
  alert_if_reached(
    alerts,
    snapshot,
    "critical",
    "DEAD_LETTERS",
    "deadLetters",
    thresholds.dead_letters,
    "Dead-letter outbox events require manual handling",
  )
  alert_if_reached(
    alerts,
    snapshot,
    "critical",
    "UNKNOWN_AGE",
    "oldestUnknownAgeSeconds",
    thresholds.unknown_age_seconds,
    "Unresolved operations exceed the allowed age",
  )
  alert_if_reached(
    alerts,
    snapshot,
    "critical",
    "AUDIT_ARCHIVE_FAILURES",
    "auditArchiveFailures",
    thresholds.audit_archive_failures,
    "Audit archive failures occurred in the last 24 hours",
  )
  if thresholds.model_budget_micros > 0L {
    let spent = alert_metric(snapshot, "modelMonthlyCostMicros")
    if cost_budget_status(spent, thresholds.model_budget_micros) == "exceeded" {
      push_alert(
        alerts,
        "critical",
        "MODEL_BUDGET_EXCEEDED",
        "modelMonthlyCostMicros",
        spent,
        thresholds.model_budget_micros,
        "Monthly model budget exceeded",
      )
    }
  }
  alert_if_reached(
    alerts,
    snapshot,
    "warning",
    "STALE_WORKERS",
    "staleWorkers",
    thresholds.stale_workers,
    "Worker heartbeats are stale",
  )
  alert_if_reached(
    alerts,
    snapshot,
    "warning",
    "OUTBOX_BACKLOG",
    "outboxBacklog",
    thresholds.outbox_backlog,
    "Outbox backlog exceeds the allowed threshold",
  )
  alert_if_reached(
    alerts,
    snapshot,
    "warning",
    "UNRESOLVED_OPERATIONS",
    "unresolved",
    thresholds.unresolved,
    "Unresolved operations require reconciliation",
  )
  alert_if_reached(
    alerts,
    snapshot,
    "warning",
    "QUEUE_AGE",
    "oldestQueuedAgeSeconds",
    thresholds.queue_age_seconds,
    "Oldest queued task exceeds the allowed age",
  )
  alert_if_reached(
    alerts,
    snapshot,
    "warning",
    "AUDIT_CHAIN_LAG",
    "auditChainOldestUnsealedAgeSeconds",
    thresholds.audit_chain_lag_seconds,
    "Unsealed audit events exceed the allowed age",
  )
  if thresholds.model_budget_micros > 0L {
    let spent = alert_metric(snapshot, "modelMonthlyCostMicros")
    if cost_budget_status(spent, thresholds.model_budget_micros) == "warning" {
      push_alert(
        alerts,
        "warning",
        "MODEL_BUDGET_WARNING",
        "modelMonthlyCostMicros",
        spent,
        thresholds.model_budget_micros,
        "Monthly model budget reached warning threshold",
      )
    }
  }
  alerts
}

///|
fn alert_summary(alerts : Array[Json]) -> Json {
  let mut critical = 0
  let mut warning = 0
  for alert in alerts {
    if s(alert, "severity") == "critical" {
      critical += 1
    } else {
      warning += 1
    }
  }
  let status = if critical > 0 {
    "critical"
  } else if warning > 0 {
    "warning"
  } else {
    "ok"
  }
  {
    "status": status,
    "critical": alert_number(critical.to_int64()),
    "warning": alert_number(warning.to_int64()),
    "total": alert_number((critical + warning).to_int64()),
  }
}

///|
/// Add evaluated alerts, summary and active thresholds to a metrics snapshot
/// without dropping any existing fields used by the console.
fn metrics_view(snapshot : Json, thresholds : AlertThresholds) -> Json {
  let alerts = evaluate_alerts(snapshot, thresholds)
  join(snapshot, {
    "alerts": Json::array(alerts),
    "alertSummary": alert_summary(alerts),
    "alertThresholds": alert_thresholds_json(thresholds),
  })
}
