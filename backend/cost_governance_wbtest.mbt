///|
fn cost_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn cost_test_save_env(keys : Array[String]) -> Array[(String, String?)] {
  keys.map(key => (key, @env.get_env_var(key)))
}

///|
fn cost_test_restore_env(saved : Array[(String, String?)]) -> Unit {
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}

///|
test "cost configuration defaults to zero and fails closed on invalid values" {
  let keys = [
    "MB_MODEL_COST_INPUT_MICROS_PER_MILLION",
    "MB_MODEL_COST_OUTPUT_MICROS_PER_MILLION",
    "MB_MODEL_MONTHLY_BUDGET_MICROS",
  ]
  let saved = cost_test_save_env(keys)
  for key in keys {
    @env.unset_env_var(key)
  }
  let defaults = cost_config()
  assert_eq(defaults.input_micros_per_million, 0L)
  assert_eq(defaults.output_micros_per_million, 0L)
  assert_eq(defaults.monthly_budget_micros, 0L)

  @env.set_env_var("MB_MODEL_COST_INPUT_MICROS_PER_MILLION", "3000000")
  @env.set_env_var("MB_MODEL_COST_OUTPUT_MICROS_PER_MILLION", "15000000")
  @env.set_env_var("MB_MODEL_MONTHLY_BUDGET_MICROS", "5000000")
  let configured = cost_config()
  assert_eq(configured.input_micros_per_million, 3000000L)
  assert_eq(configured.output_micros_per_million, 15000000L)
  assert_eq(configured.monthly_budget_micros, 5000000L)

  for bad in ["", " ", "-1", "abc", "1.5", "1000000001"] {
    @env.set_env_var("MB_MODEL_COST_INPUT_MICROS_PER_MILLION", bad)
    assert_eq(
      cost_test_error(() => {
        ignore(cost_config())
      }),
      "COST_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_MODEL_COST_INPUT_MICROS_PER_MILLION", "0")
  for bad in ["-1", "1000000000000001", "1.0"] {
    @env.set_env_var("MB_MODEL_MONTHLY_BUDGET_MICROS", bad)
    assert_eq(
      cost_test_error(() => {
        ignore(cost_config())
      }),
      "COST_CONFIG_INVALID",
    )
  }
  cost_test_restore_env(saved)
}

///|
test "provider usage is parsed strictly and estimated when absent or malformed" {
  let body : Json = {
    "messages": [
      { "role": "user", "content": "请查询中兴公司上月订单与毛利" },
    ],
  }
  let response : Json = {
    "choices": [{ "message": { "content": "已查询到两项指标" } }],
    "usage": {
      "prompt_tokens": 120,
      "completion_tokens": 30,
      "total_tokens": 150,
    },
  }
  let usage = model_token_usage(response, body, "")
  assert_eq(usage.source, "provider")
  assert_eq(usage.prompt_tokens, 120L)
  assert_eq(usage.completion_tokens, 30L)
  assert_eq(usage.total_tokens, 150L)

  let config : CostConfig = {
    input_micros_per_million: 3000000L,
    output_micros_per_million: 15000000L,
    monthly_budget_micros: 0L,
  }
  assert_eq(estimate_cost_micros(usage, config), 810L)

  let alternate : Json = {
    "usage": { "input_tokens": 100, "output_tokens": 20 },
  }
  let parsed = provider_usage(alternate).unwrap()
  assert_eq(parsed.prompt_tokens, 100L)
  assert_eq(parsed.completion_tokens, 20L)
  assert_eq(parsed.total_tokens, 120L)

  // Total is never allowed below prompt + completion.
  let inconsistent : Json = {
    "usage": {
      "prompt_tokens": 10,
      "completion_tokens": 5,
      "total_tokens": 3,
    },
  }
  let normalized = provider_usage(inconsistent).unwrap()
  assert_eq(normalized.total_tokens, 15L)

  for text in [
    "{\"usage\":{\"prompt_tokens\":-1,\"completion_tokens\":5}}",
    "{\"usage\":{\"prompt_tokens\":1.5,\"completion_tokens\":5}}",
    "{\"usage\":{\"prompt_tokens\":\"12\",\"completion_tokens\":5}}",
    "{\"usage\":\"150\"}",
  ] {
    let value = @json.parse(text) catch { _ => fail("test fixture is invalid JSON") }
    assert_true(provider_usage(value) is None)
  }

  let no_usage : Json = {
    "choices": [{ "message": { "content": "本地降级回答" } }],
  }
  let estimated = model_token_usage(no_usage, body, "")
  assert_eq(estimated.source, "estimated")
  assert_true(estimated.prompt_tokens > 0L)
  assert_true(estimated.completion_tokens > 0L)
  assert_eq(
    estimated.total_tokens,
    estimated.prompt_tokens + estimated.completion_tokens,
  )

  let stream_estimated = model_token_usage(@json.null, body, "流式回答内容")
  assert_eq(stream_estimated.source, "estimated")
  assert_true(stream_estimated.completion_tokens > 0L)

  let empty_body : Json = Json::empty_object()
  let none_usage = model_token_usage(@json.null, empty_body, "")
  assert_eq(none_usage.source, "none")
  assert_eq(none_usage.total_tokens, 0L)
}

///|
test "cost estimation rounds deterministically and handles zero prices" {
  let usage : ModelTokenUsage = {
    prompt_tokens: 1000000L,
    completion_tokens: 250000L,
    total_tokens: 1250000L,
    source: "provider",
  }
  let zero : CostConfig = {
    input_micros_per_million: 0L,
    output_micros_per_million: 0L,
    monthly_budget_micros: 0L,
  }
  assert_eq(estimate_cost_micros(usage, zero), 0L)
  let priced : CostConfig = {
    input_micros_per_million: 2000000L,
    output_micros_per_million: 8000000L,
    monthly_budget_micros: 0L,
  }
  // 1M input tokens at $2/M = 2,000,000 micros; 250k output at $8/M = 2,000,000 micros.
  assert_eq(estimate_cost_micros(usage, priced), 4000000L)
  // Small counts round to nearest micro instead of vanishing.
  assert_eq(cost_micros_for(1L, 1000000L), 1L)
  assert_eq(cost_micros_for(1L, 499999L), 0L)
  // Maximum accepted tokens and price stay within Int64 without overflow.
  let max_cost = cost_micros_for(100000000L, 1000000000L)
  assert_eq(max_cost, 100000000000L)
  assert_eq(cost_micros_for(0L, 1000000000L), 0L)
}

///|
test "cost budget status and alerts fire at warning and hard limits" {
  assert_eq(cost_budget_status(0L, 0L), "unconfigured")
  assert_eq(cost_budget_status(999L, 0L), "unconfigured")
  assert_eq(cost_budget_status(0L, 1000L), "ok")
  assert_eq(cost_budget_status(799L, 1000L), "ok")
  assert_eq(cost_budget_status(800L, 1000L), "warning")
  assert_eq(cost_budget_status(999L, 1000L), "warning")
  assert_eq(cost_budget_status(1000L, 1000L), "exceeded")
  assert_eq(cost_budget_status(2000L, 1000L), "exceeded")

  let base = alerts_test_snapshot()
  let budgeted : AlertThresholds = {
    stale_workers: 1,
    outbox_backlog: 100,
    dead_letters: 1,
    unresolved: 5,
    queue_age_seconds: 300,
    unknown_age_seconds: 900,
    audit_archive_failures: 1,
    audit_chain_lag_seconds: 300,
    model_budget_micros: 1000L,
  }
  let quiet = evaluate_alerts(base, budgeted)
  assert_eq(quiet.length(), 0)

  let warning_snapshot = join(base, { "modelMonthlyCostMicros": 800 })
  let warnings = evaluate_alerts(warning_snapshot, budgeted)
  assert_eq(warnings.length(), 1)
  assert_eq(s(warnings[0], "code"), "MODEL_BUDGET_WARNING")
  assert_eq(s(warnings[0], "severity"), "warning")
  assert_eq(s(warnings[0], "metric"), "modelMonthlyCostMicros")
  assert_eq(n(warnings[0], "value"), 800)
  assert_eq(n(warnings[0], "threshold"), 1000)

  let exceeded_snapshot = join(base, { "modelMonthlyCostMicros": 1000 })
  let exceeded = evaluate_alerts(exceeded_snapshot, budgeted)
  assert_eq(exceeded.length(), 1)
  assert_eq(s(exceeded[0], "code"), "MODEL_BUDGET_EXCEEDED")
  assert_eq(s(exceeded[0], "severity"), "critical")

  // A simultaneous hard breach keeps critical alerts before warnings.
  let mixed = join(base, {
    "deadLetters": 1,
    "modelMonthlyCostMicros": 1000,
  })
  let ordered = evaluate_alerts(mixed, budgeted)
  assert_eq(ordered.length(), 2)
  assert_eq(s(ordered[0], "code"), "DEAD_LETTERS")
  assert_eq(s(ordered[1], "code"), "MODEL_BUDGET_EXCEEDED")

  // Unlimited budgets never evaluate cost alerts.
  let unlimited = alerts_test_thresholds()
  assert_eq(
    evaluate_alerts(
      join(base, { "modelMonthlyCostMicros": 999999999 }),
      unlimited,
    ).length(),
    0,
  )
}
