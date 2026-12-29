///|
/// Model token accounting and cost governance. Prices are configured in
/// micro-USD per million tokens and the monthly budget is in micro-USD; a
/// budget of 0 disables enforcement. All arithmetic is integer and config
/// parsing fails closed. The ledger stores only token/economics metadata and
/// never prompt text, model output or credentials.

///|
priv struct CostConfig {
  input_micros_per_million : Int64
  output_micros_per_million : Int64
  monthly_budget_micros : Int64
}

///|
priv struct ModelTokenUsage {
  prompt_tokens : Int64
  completion_tokens : Int64
  total_tokens : Int64
  source : String
}

///|
fn cost_env_int64(
  key : String,
  fallback : Int64,
  maximum : Int64,
) -> Int64 raise {
  match @env.get_env_var(key) {
    None => fallback
    Some(raw) => {
      let text = raw.trim().to_owned()
      check(!text.is_empty(), 503, "COST_CONFIG_INVALID")
      let value : Int64 = @string.from_str(text) catch {
        _ => raise Reject(503, "COST_CONFIG_INVALID")
      }
      check(value >= 0L && value <= maximum, 503, "COST_CONFIG_INVALID")
      value
    }
  }
}

///|
fn cost_config() -> CostConfig raise {
  let max_price = 1000000000L
  let max_budget = 1000000000000000L
  {
    input_micros_per_million: cost_env_int64(
      "MB_MODEL_COST_INPUT_MICROS_PER_MILLION",
      0L,
      max_price,
    ),
    output_micros_per_million: cost_env_int64(
      "MB_MODEL_COST_OUTPUT_MICROS_PER_MILLION",
      0L,
      max_price,
    ),
    monthly_budget_micros: cost_env_int64(
      "MB_MODEL_MONTHLY_BUDGET_MICROS",
      0L,
      max_budget,
    ),
  }
}

///|
fn cost_parse_int64(text : String) -> Int64? {
  let trimmed = text.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  try {
    let value : Int64 = @string.from_str(trimmed)
    if value >= 0L {
      Some(value)
    } else {
      None
    }
  } catch {
    _ => None
  }
}

///|
fn cost_token_int(value : Json) -> Int64? {
  match value {
    Number(x, ..) if x.is_finite() && x >= 0.0 && x <= 100000000.0 =>
      if x.floor() == x {
        Some(x.to_int64())
      } else {
        None
      }
    _ => None
  }
}

///|
fn provider_usage(response : Json) -> ModelTokenUsage? {
  let usage = get(response, "usage")
  if usage == @json.null {
    return None
  }
  let fields = obj(usage)
  let has_prompt = fields.contains("prompt_tokens") ||
    fields.contains("input_tokens")
  let has_completion = fields.contains("completion_tokens") ||
    fields.contains("output_tokens")
  if !has_prompt && !has_completion {
    return None
  }
  let prompt_tokens = if fields.contains("prompt_tokens") {
    match cost_token_int(get(usage, "prompt_tokens")) {
      Some(value) => value
      None => return None
    }
  } else if fields.contains("input_tokens") {
    match cost_token_int(get(usage, "input_tokens")) {
      Some(value) => value
      None => return None
    }
  } else {
    0L
  }
  let completion_tokens = if fields.contains("completion_tokens") {
    match cost_token_int(get(usage, "completion_tokens")) {
      Some(value) => value
      None => return None
    }
  } else if fields.contains("output_tokens") {
    match cost_token_int(get(usage, "output_tokens")) {
      Some(value) => value
      None => return None
    }
  } else {
    0L
  }
  let total_tokens = match cost_token_int(get(usage, "total_tokens")) {
    Some(value) if value >= prompt_tokens + completion_tokens => value
    _ => prompt_tokens + completion_tokens
  }
  Some({
    prompt_tokens,
    completion_tokens,
    total_tokens,
    source: "provider",
  })
}

///|
fn estimated_text_tokens(text : String) -> Int64 {
  let mut ascii = 0L
  let mut wide = 0L
  for ch in text.iter() {
    if ch.to_int() < 128 {
      ascii += 1L
    } else {
      wide += 1L
    }
  }
  (ascii + 3L) / 4L + wide
}

///|
fn estimated_usage(
  body : Json,
  response : Json,
  fallback_answer : String,
) -> ModelTokenUsage {
  let parts : Array[String] = []
  for message in arr(get(body, "messages")) {
    let content = get(message, "content")
    parts.push(if content is String(text) { text } else { content.stringify() })
  }
  let prompt_tokens = estimated_text_tokens(parts.join(" "))
  let answer = if !fallback_answer.is_empty() {
    fallback_answer
  } else if response != @json.null {
    let choices = arr(get(response, "choices"))
    if choices.is_empty() {
      ""
    } else {
      s(get(choices[0], "message"), "content")
    }
  } else {
    ""
  }
  let completion_tokens = estimated_text_tokens(answer)
  let total_tokens = prompt_tokens + completion_tokens
  {
    prompt_tokens,
    completion_tokens,
    total_tokens,
    source: if total_tokens > 0L { "estimated" } else { "none" },
  }
}

///|
fn model_token_usage(
  response : Json,
  body : Json,
  fallback_answer : String,
) -> ModelTokenUsage {
  match provider_usage(response) {
    Some(usage) => usage
    None => estimated_usage(body, response, fallback_answer)
  }
}

///|
fn cost_micros_for(tokens : Int64, price : Int64) -> Int64 {
  if tokens <= 0L || price <= 0L {
    return 0L
  }
  (tokens * price + 500000L) / 1000000L
}

///|
fn estimate_cost_micros(usage : ModelTokenUsage, config : CostConfig) -> Int64 {
  cost_micros_for(usage.prompt_tokens, config.input_micros_per_million) +
  cost_micros_for(usage.completion_tokens, config.output_micros_per_million)
}

///|
fn cost_budget_status(spent : Int64, budget : Int64) -> String {
  if budget <= 0L {
    "unconfigured"
  } else if spent >= budget {
    "exceeded"
  } else if spent > 0L && spent * 100L >= budget * 80L {
    "warning"
  } else {
    "ok"
  }
}

///|
fn model_month_spent_micros() -> Int64 raise {
  let raw = str(
    db(
      (
        #|select to_jsonb(coalesce(sum(cost_micros),0)::text) from bridge.model_usage
        #|where created >= date_trunc('month', now() at time zone 'Asia/Shanghai') at time zone 'Asia/Shanghai'
      ),
    ),
  )
  match cost_parse_int64(raw) {
    Some(value) => value
    None => raise Reject(503, "STORE_UNAVAILABLE")
  }
}

///|
fn model_budget_check() -> Unit raise {
  let config = cost_config()
  if config.monthly_budget_micros <= 0L {
    return
  }
  let spent = model_month_spent_micros()
  if spent >= config.monthly_budget_micros {
    log_event("model.budget.blocked", "MODEL_BUDGET_EXCEEDED")
    raise Reject(402, "MODEL_BUDGET_EXCEEDED")
  }
}

///|
fn record_model_usage(
  a : Json,
  config : Json,
  body : Json,
  response : Json,
  fallback_answer : String,
  kind : String,
) -> Unit raise {
  let cost = cost_config()
  let usage = model_token_usage(response, body, fallback_answer)
  let micros = estimate_cost_micros(usage, cost)
  ignore(
    db(
      (
        #|insert into bridge.model_usage(subject,department,provider_id,model,kind,prompt_tokens,completion_tokens,total_tokens,cost_micros,usage_source)
        #|select x->>'subject',x->>'department',left(x->>'providerId',200),left(x->>'model',190),left(x->>'kind',40),
        #|(x->>'promptTokens')::bigint,(x->>'completionTokens')::bigint,(x->>'totalTokens')::bigint,(x->>'costMicros')::bigint,x->>'usageSource'
        #|from (select $1::jsonb x)t
      ),
      args={
        "subject": s(a, "subject"),
        "department": s(a, "department"),
        "providerId": s(config, "id"),
        "model": s(config, "defaultModel"),
        "kind": kind,
        "promptTokens": usage.prompt_tokens.to_string(),
        "completionTokens": usage.completion_tokens.to_string(),
        "totalTokens": usage.total_tokens.to_string(),
        "costMicros": micros.to_string(),
        "usageSource": usage.source,
      },
    ),
  )
}

///|
/// Monthly model usage aggregate query shared by the standalone snapshot and
/// the consolidated `/api/v1/metrics` bundle.
fn model_usage_sql() -> String {
  let sql =
    #|select jsonb_build_object(
  #| 'modelUsageMonth',to_char(now() at time zone 'Asia/Shanghai','YYYY-MM'),
  #| 'modelMonthlyCalls',count(*),
  #| 'modelMonthlyPromptTokens',coalesce(sum(prompt_tokens),0),
  #| 'modelMonthlyCompletionTokens',coalesce(sum(completion_tokens),0),
  #| 'modelMonthlyTotalTokens',coalesce(sum(total_tokens),0),
  #| 'modelMonthlyCostMicros',coalesce(sum(cost_micros),0),
  #| 'modelMonthlyEstimatedCalls',count(*) filter (where usage_source='estimated'),
  #| 'modelMonthlyUnmeteredCalls',count(*) filter (where usage_source='none')
  #|) from bridge.model_usage
  #|where created >= date_trunc('month', now() at time zone 'Asia/Shanghai') at time zone 'Asia/Shanghai'
  sql
}

///|
fn model_cost_view(base : Json, config : CostConfig) -> Json {
  let spent = match get(base, "modelMonthlyCostMicros") {
    Number(x, ..) if x.is_finite() && x >= 0.0 => x.to_int64()
    _ => 0L
  }
  let budget = config.monthly_budget_micros
  let utilization_basis_points = if budget <= 0L || spent <= 0L {
    0L
  } else if spent >= budget {
    10000L
  } else {
    let raw = (spent.to_double() / budget.to_double() * 10000.0).floor().to_int64()
    if raw > 10000L {
      10000L
    } else {
      raw
    }
  }
  let summary = join(base, {
    "month": get(base, "modelUsageMonth"),
    "calls": get(base, "modelMonthlyCalls"),
    "promptTokens": get(base, "modelMonthlyPromptTokens"),
    "completionTokens": get(base, "modelMonthlyCompletionTokens"),
    "totalTokens": get(base, "modelMonthlyTotalTokens"),
    "costMicros": get(base, "modelMonthlyCostMicros"),
    "estimatedCalls": get(base, "modelMonthlyEstimatedCalls"),
    "unmeteredCalls": get(base, "modelMonthlyUnmeteredCalls"),
    "budgetMicros": alert_number(budget),
    "utilizationBasisPoints": alert_number(utilization_basis_points),
    "status": cost_budget_status(spent, budget),
    "inputMicrosPerMillion": alert_number(
      config.input_micros_per_million,
    ),
    "outputMicrosPerMillion": alert_number(
      config.output_micros_per_million,
    ),
  })
  join(base, {
    "modelBudgetMicros": alert_number(budget),
    "modelCost": summary,
  })
}
///|
fn model_cost_snapshot() -> Json raise {
  let config = cost_config()
  let base = db(model_usage_sql())
  model_cost_view(base, config)
}
