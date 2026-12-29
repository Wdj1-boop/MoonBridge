///|
fn metrics_bundle_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn metrics_bundle_test_sql_balanced(sql : String) -> Bool {
  let mut depth = 0
  for c in sql {
    if c == '(' {
      depth += 1
    } else if c == ')' {
      depth -= 1
      if depth < 0 {
        return false
      }
    }
  }
  depth == 0
}

///|
test "metrics endpoint merges snapshot, deliveries, model usage and webhook into one SQL statement" {
  let sql = metrics_endpoint_sql(600)
  assert_false(sql.contains(";"))
  assert_true(sql.has_prefix("select jsonb_build_object('snapshot',(select jsonb_build_object("))
  assert_true(
    sql.has_suffix("(select alert_webhook from bridge.settings where id=true))"),
  )
  for key in [
    "'snapshot'", "'alertDeliveries'", "'modelUsage'", "'alertWebhook'",
    "'states'", "'outboxBacklog'", "'deadLetters'",
    "'lastNotifiedAt'", "'modelMonthlyCostMicros'",
  ] {
    assert_true(sql.contains(key))
  }
  for table in [
    "bridge.resources",
    "bridge.outbox",
    "bridge.worker_heartbeats",
    "bridge.audit_archive_runs",
    "bridge.audit_chain_state",
    "bridge.events",
    "bridge.audit_chain_entries",
    "bridge.alert_deliveries",
    "bridge.model_usage",
    "bridge.settings",
  ] {
    assert_true(sql.contains("from " + table) || sql.contains("from " + table + " "))
  }
  assert_true(
    sql.contains(
      "from bridge.worker_heartbeats w where w.seen_at>=now()-make_interval(secs => 600)",
    ),
  )
  assert_true(sql.contains("(select alert_webhook from bridge.settings where id=true)"))
  assert_true(metrics_bundle_test_sql_balanced(sql))
  assert_eq(sql.split("jsonb_build_object('snapshot'").collect().length(), 2)

  let custom = metrics_endpoint_sql(120)
  assert_true(custom.contains("make_interval(secs => 120)"))
  assert_false(custom.contains("make_interval(secs => 600)"))

  assert_eq(
    metrics_bundle_test_error(() => {
      ignore(metrics_endpoint_sql(10))
    }),
    "WORKER_HEARTBEAT_TTL_INVALID",
  )
}

///|
test "metrics endpoint nested readers keep their standalone SQL contracts" {
  let deliveries = alert_delivery_summary_sql()
  assert_true(deliveries.has_prefix("select jsonb_build_object("))
  assert_false(deliveries.contains(";"))
  assert_eq(deliveries.split("from bridge.alert_deliveries").collect().length(), 2)
  assert_true(deliveries.contains("'lastNotifiedAt'"))

  let usage = model_usage_sql()
  assert_true(usage.has_prefix("select jsonb_build_object("))
  assert_false(usage.contains(";"))
  assert_eq(usage.split("from bridge.model_usage").collect().length(), 2)
  assert_true(usage.contains("'modelMonthlyCostMicros'"))
}

///|
test "model cost view preserves budget and utilization projection" {
  let base : Json = {
    "modelUsageMonth": "2026-12",
    "modelMonthlyCalls": 3,
    "modelMonthlyPromptTokens": 100,
    "modelMonthlyCompletionTokens": 50,
    "modelMonthlyTotalTokens": 150,
    "modelMonthlyCostMicros": 2500000,
    "modelMonthlyEstimatedCalls": 1,
    "modelMonthlyUnmeteredCalls": 0,
  }
  let config : CostConfig = {
    input_micros_per_million: 1000000L,
    output_micros_per_million: 2000000L,
    monthly_budget_micros: 10000000L,
  }
  let view = model_cost_view(base, config)
  assert_eq(s(view, "modelUsageMonth"), "2026-12")
  assert_eq(n(view, "modelBudgetMicros"), 10000000)
  let cost = get(view, "modelCost")
  assert_eq(s(cost, "month"), "2026-12")
  assert_eq(n(cost, "calls"), 3)
  assert_eq(n(cost, "totalTokens"), 150)
  assert_eq(n(cost, "budgetMicros"), 10000000)
  assert_eq(n(cost, "utilizationBasisPoints"), 2500)
  assert_eq(s(cost, "status"), "ok")
  assert_eq(n(cost, "inputMicrosPerMillion"), 1000000)
  assert_eq(n(cost, "outputMicrosPerMillion"), 2000000)

  let exceeded = model_cost_view(base, {
    input_micros_per_million: 0L,
    output_micros_per_million: 0L,
    monthly_budget_micros: 2500000L,
  })
  let exceededCost = get(exceeded, "modelCost")
  assert_eq(n(exceededCost, "utilizationBasisPoints"), 10000)
  assert_eq(s(exceededCost, "status"), "exceeded")

  let unconfigured = model_cost_view(base, {
    input_micros_per_million: 0L,
    output_micros_per_million: 0L,
    monthly_budget_micros: 0L,
  })
  assert_eq(s(get(unconfigured, "modelCost"), "status"), "unconfigured")
  assert_eq(n(get(unconfigured, "modelCost"), "utilizationBasisPoints"), 0)
}

///|
test "stored alert webhook status wins over local environment fallback" {
  let stored : Json = {
    "configured": true,
    "valid": false,
    "reason": "TOKEN_INVALID",
  }
  let projected = alert_webhook_status_from_stored(stored)
  assert_true(flag(projected, "configured"))
  assert_false(flag(projected, "valid"))
  assert_eq(s(projected, "reason"), "TOKEN_INVALID")

  let keys = [
    "MB_ALERT_WEBHOOK_URL",
    "MB_ALERT_WEBHOOK_TOKEN",
    "MB_ALERT_WEBHOOK_TOKEN_FILE",
    "MB_MODE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  let fallback = alert_webhook_status_from_stored(@json.null)
  assert_false(flag(fallback, "configured"))
  assert_true(flag(fallback, "valid"))
  assert_eq(s(fallback, "reason"), "")
}
