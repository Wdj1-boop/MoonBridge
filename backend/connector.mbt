///|
async fn post(url : String, token : String, body : Json) -> Json {
  check(
    connector_url_valid(url) && token.length() >= 24,
    503,
    "CONNECTOR_CONFIGURATION",
  )
  outbound_guarded("connector", url, async fn() {
    @async.with_timeout(6000, () => {
      let proxy = outbound_proxy(OutboundConnector, url)
      let conn = @http.post_stream(url, headers={
        "Content-Type": "application/json",
        "Authorization": "Bearer " + token,
      }, proxy~)
      defer conn.close()
      conn.write(@utf8.encode(body.stringify()))
      let res = conn.end_request()
      check(res.code == 200, 502, "UPSTREAM_STATUS")
      let buf = @buffer.Buffer()
      while conn.read() is Some(part) {
        check(buf.length() + part.length() <= 1048576, 502, "UPSTREAM_LIMIT")
        buf.write_bytesview(part)
      }
      @json.parse(@utf8.decode(buf.to_bytes()), reject_duplicate_keys=true)
    })
  })
}

///|
async fn call_erp(action : String, r : Json, payload : Json) -> Json {
  let key = match action {
    "commit" => "MB_ERP_WRITE_TOKEN"
    "lookup" => "MB_ERP_LOOKUP_TOKEN"
    _ => "MB_ERP_READ_TOKEN"
  }
  let request = join(payload, {
    "department": s(r, "department"),
    "target": s(r, "target"),
    "capability": s(r, "capability"),
    "actor": s(r, "owner_name"),
    "binding": s(r, "binding"),
    "requestId": s(r, "id"),
  })
  let a = authorized(r)
  let out = if local_demo() {
    let delegation = issue_delegation(a, env("MB_ERP_ID"), [s(r, "scope")])
    let claims = introspect_delegation(s(delegation, "accessToken"), env("MB_ERP_ID"))
    check(s(claims, "sub") == s(r, "owner_name") && s(claims, "binding") == s(r, "binding"), 403, "DELEGATION_IDENTITY_MISMATCH")
    local_erp(action, request)
  } else {
    let url = env("MB_ERP_URL") + "/" + action
    let credential = env_secret(key, "CONNECTOR_CONFIGURATION")
    check(connector_url_valid(url) && credential.length() >= 24, 503, "CONNECTOR_CONFIGURATION")
    business_request_json(a, env("MB_ERP_ID"), s(r, "scope"), "POST", url, credential, request, target="connector")
  }
  check(
    s(out, "department") == s(r, "department") &&
    s(out, "target") == s(r, "target"),
    502,
    "ERP_SCOPE_MISMATCH",
  )
  out
}

///|
fn cents(v : String) -> Int64 raise {
  let minus = v.has_prefix("-")
  let u = if minus { v[1:].to_owned() } else { v }
  let parts = u.split(".").to_array()
  check(
    parts.length() <= 2 &&
    digits(parts[0].to_owned()) &&
    parts[0].length() <= 12,
    502,
    "INVALID_MONEY",
  )
  let fraction = if parts.length() == 1 { "00" } else { parts[1].to_owned() }
  check(digits(fraction) && fraction.length() <= 2, 502, "INVALID_MONEY")
  let amount = @string.parse_int64(parts[0]) * 100L +
    @string.parse_int64(fraction) *
    (if fraction.length() == 1 { 10L } else { 1L })
  if minus {
    -amount
  } else {
    amount
  }
}

///|
fn decimal(v : Int64) -> String {
  let u = if v < 0L { -v } else { v }
  let sign = if v < 0L { "-" } else { "" }
  sign +
  (u / 100L).to_string() +
  "." +
  (if u % 100L < 10L { "0" } else { "" }) +
  (u % 100L).to_string()
}

///|
fn aggregate(m : Json, rows : Array[Json], month : String) -> Json raise {
  let seen : Map[String, Json] = Map([])
  let totals : Map[String, Int64] = Map([])
  let mut count = 0
  let minus = s(m, "kind") == "difference"
  for r in rows {
    let key = required(r, s(m, "key"))
    let date = required(r, s(m, "date"))
    check(
      date.has_suffix("+08:00") && @kernel.parse_rfc3339_ms(date) is Ok(_),
      502,
      "INVALID_DATE",
    )
    if seen.get(key) is Some(old) {
      check(old == r, 502, "CONFLICTING_ROWS")
      continue
    }
    seen[key] = r
    if !date.has_prefix(month + "-") ||
      !strings(get(m, "states")).contains(required(r, "state")) {
      continue
    }
    count += 1
    if minus {
      let currency = required(r, "currency")
      check(
        ["CNY", "USD", "EUR", "HKD", "GBP"].contains(currency),
        502,
        "UNSUPPORTED_CURRENCY",
      )
      totals[currency] = totals.get(currency).unwrap_or(0L) +
        cents(s(r, s(m, "left"))) -
        cents(s(r, s(m, "right")))
    }
  }
  let amounts : Map[String, String] = Map([])
  for k, v in totals {
    amounts[k] = decimal(v)
  }
  let value : Json = if minus {
    { "amounts": amounts, "empty": count == 0 }
  } else {
    { "value": count, "unit": "笔" }
  }
  let base = join(value, {
    "code": s(m, "code"),
    "status": "COMPLETE",
    "count": count,
    "source": s(m, "source"),
    "dateField": s(m, "date"),
  })
  let label = s(m, "label")
  if label.is_empty() { base } else { join(base, { "label": label }) }
}

///|
async fn metric(r : Json, m : Json, spec : Json, snapshot : String) -> Json {
  let lookup : Json = {
    "id": s(r, "id"),
    "metric": s(m, "code"),
    "snapshot": snapshot,
  }
  let stored = db(
    "select result from bridge.steps where run_id=($1::jsonb->>'id')::uuid and metric=$1::jsonb->>'metric' and snapshot=$1::jsonb->>'snapshot'",
    args=lookup,
  )
  if stored != @json.null {
    return stored
  }
  let input = get(get(r, "data"), "input")
  let month = s(input, "month")
  let rows : Array[Json] = []
  let cursors : Array[String] = []
  let mut cursor = ""
  while true {
    let current = row(s(r, "id"))
    check(
      s(current, "state") == "RUNNING" && n(current, "fence") == n(r, "fence"),
      409,
      "STALE_WORK",
    )
    ignore(authorized(current))
    check(
      !cursors.contains(cursor) && cursors.length() < 100,
      502,
      "PAGINATION_INVALID",
    )
    cursors.push(cursor)
    let page = call_erp("read", r, {
      "source": s(m, "source"),
      "month": month,
      "snapshot": snapshot,
      "cursor": cursor,
    })
    check(
      s(page, "snapshot") == snapshot &&
      get(page, "items") is Array(_) &&
      (get(page, "complete") is True || get(page, "complete") is False),
      502,
      "SNAPSHOT_MISMATCH",
    )
    for item in arr(get(page, "items")) {
      check(
        s(item, "department") == s(r, "department") &&
        s(item, s(spec, "subject")) == s(r, "target"),
        502,
        "ERP_SCOPE_MISMATCH",
      )
      rows.push(item)
      check(rows.length() <= 10000, 502, "ROW_LIMIT")
    }
    if flag(page, "complete") {
      check(
        s(page, "next") == "" &&
        get(page, "total") == @json.to_json(rows.length()),
        502,
        "MISSING_ROWS",
      )
      break
    }
    cursor = required(page, "next", limit=500)
  }
  let res = aggregate(m, rows, month)
  let output = join(res, {
    "pages": cursors.length(),
    "snapshot": snapshot,
    "evidenceId": s(r, "id"),
    "version": n(r, "version"),
    "inputHash": hash(Json::array(rows)),
  })
  transaction(() => {
    let current = row(s(r, "id"))
    check(
      s(current, "state") == "RUNNING" && n(current, "fence") == n(r, "fence"),
      409,
      "STALE_WORK",
    )
    ignore(authorized(current))
    ignore(
      db(
        "insert into bridge.steps(run_id,metric,snapshot,fence,result) select (x->>'id')::uuid,x->>'metric',x->>'snapshot',(x->>'fence')::bigint,x->'result' from(select $1::jsonb x)t on conflict do nothing",
        args=join(lookup, { "result": output, "fence": n(r, "fence") }),
      ),
    )
    event(
      "worker",
      s(r, "id"),
      "metric.complete",
      details=select_fields(output, [
        "code", "pages", "inputHash", "source", "snapshot", "count",
      ]),
    )
    output
  })
}

///|
async fn execute_query(r : Json) -> Json {
  let spec = get(
    definition(s(r, "capability"), department=s(r, "department")),
    "spec",
  )
  let input = get(get(r, "data"), "input")
  if s(spec, "type") == "registered" {
    let a = authorized(r)
    let output = invoke_registered(a, s(r, "capability"), input)
    return { "status": "COMPLETED", "output": output, "interfaceId": s(r, "capability") }
  }
  if s(spec, "type") == "orchestration" {
    return execute_orchestration(r)
  }
  if s(spec, "type") == "knowledge" {
    return execute_rag_import(r)
  }
  if s(spec, "type") == "assistant-plan" {
    return execute_assistant_plan_job(r)
  }
  if s(spec, "type") == "orchestration-plan" {
    log_event("orchestration.plan.execute", s(r, "id"))
    let result = execute_orchestration_plan_job(r)
    log_event("orchestration.plan.done", s(r, "id"))
    return result
  }
  if s(spec, "type") == "remote-scan" {
    return execute_remote_scan_job(r)
  }
  if s(spec, "type") == "dynamic-tool" {
    return execute_dynamic_tool_job(r)
  }
  if s(spec, "type") == "report" {
    return execute_report_run_job(r)
  }
  let root = call_erp("resolve", r, {
    "subject": s(spec, "subject"),
    "month": s(input, "month"),
  })
  check(n(root, "matches") == 1, 422, "AMBIGUOUS_OR_MISSING")
  let snapshot = required(root, "snapshot")
  let cutoff = required(root, "asOf")
  check(@kernel.parse_rfc3339_ms(cutoff) is Ok(_), 502, "INVALID_CUTOFF")
  let tasks : Array[async () -> Json] = []
  for code in strings(get(input, "metrics")) {
    let m = arr(get(spec, "metrics")).filter(item => s(item, "code") == code)[0]
    tasks.push(async fn() {
      metric(r, m, spec, snapshot) catch {
        Reject(_, reason) =>
          ({ "code": code, "status": "INCOMPLETE", "error": reason } : Json)
        _ =>
          (
            {
              "code": code,
              "status": "INCOMPLETE",
              "error": "SOURCE_UNAVAILABLE",
            } : Json)
      }
    })
  }
  let results = @async.all(tasks, max_concurrency=3)
  let done = results.filter(v => s(v, "status") == "COMPLETE").length()
  let state = if done == 0 {
    "FAILED"
  } else if done == results.length() {
    "COMPLETED"
  } else {
    "PARTIAL"
  }
  {
    "status": state,
    "metrics": results,
    "asOf": cutoff,
    "snapshot": snapshot,
    "month": s(input, "month"),
    "department": s(r, "department"),
  }
}

///|
async fn prepare(r : Json) -> Json {
  let data = get(r, "data")
  let preview = call_erp("preview", r, { "input": get(data, "input") })
  let before = get(preview, "before")
  let after = get(preview, "after")
  check(
    flag(preview, "readOnly") &&
    n(preview, "affected") == 1 &&
    n(before, "version") > 0 &&
    get(before, "note") is String(_) &&
    get(after, "note") == get(get(data, "input"), "note"),
    502,
    "INVALID_PREVIEW",
  )
  check(
    n(data, "expected") == 0 || n(data, "expected") == n(before, "version"),
    409,
    "COMPENSATION_CONFLICT",
  )
  let high = s(preview, "risk") == "R3"
  check(
    (!obj(preview).contains("risk") || s(preview, "risk") == "R2" || high) &&
    (!high || env("MB_MODE") == "test"),
    403,
    "RISK_NOT_SUPPORTED",
  )
  check(
    n(before, "version") < 2147483647 &&
    get(before, "version") == @json.to_json(n(before, "version")) &&
    s(before, "note").length() <= 500,
    502,
    "INVALID_BASE",
  )
  {
    "before": select_fields(before, ["note", "version"]),
    "after": select_fields(after, ["note"]),
    "risk": if high {
      "R3"
    } else {
      "R2"
    },
  }
}

///|
async fn observe(r : Json) -> Json {
  if !s(get(r, "data"), "interfaceId").is_empty() {
    return observe_interface_write(r)
  }
  let intent = get(r, "data")
  let command = s(r, "command")
  let send = s(r, "state") == "COMMITTING"
  check(
    command != "" && s(intent, "erp") == env("MB_ERP_ID"),
    409,
    "ERP_CHANGED",
  )
  let req : Json = if send {
    {
      "commandId": command,
      "input": get(intent, "input"),
      "expectedVersion": n(intent, "base"),
      "digest": s(r, "digest"),
    }
  } else {
    { "commandId": command }
  }
  let receipt = call_erp(if send { "commit" } else { "lookup" }, r, req)
  check(
    s(receipt, "commandId") == command && flag(receipt, "authoritative"),
    502,
    "UNPROVEN_RECEIPT",
  )
  match s(receipt, "outcome") {
    "SUCCEEDED" => {
      check(
        n(receipt, "version") == n(intent, "base") + 1 &&
        get(receipt, "note") == get(get(intent, "input"), "note"),
        502,
        "UNPROVEN_EFFECT",
      )
      {
        "outcome": "SUCCEEDED",
        "version": n(receipt, "version"),
        "externalRef": required(receipt, "externalRef"),
      }
    }
    "NOT_EXECUTED" if flag(receipt, "terminal") =>
      {
        "outcome": "NOT_EXECUTED",
        "externalRef": required(receipt, "externalRef"),
      }
    _ => { "outcome": "UNKNOWN" }
  }
}

///|
async fn post_model(
  a : Json,
  config : Json,
  body : Json,
  kind? : String,
) -> Json {
  let call_kind = match kind {
    Some(value) => value
    None => "chat"
  }
  let provider = s(config, "providerType")
  let token = s(config, "apiKey")
  let url = model_endpoint(config)
  check(
    supported_model_provider(provider) &&
    valid_model_url(url, provider) &&
    (provider == "ollama" || token.length() >= 24),
    503,
    "MODEL_CONFIGURATION",
  )
  model_budget_check()
  let response = outbound_guarded("model", url, async fn() {
    @async.with_timeout(60000, () => {
      let proxy = outbound_proxy(OutboundModel, url)
      let conn = if token.is_empty() {
        @http.post_stream(url, headers={ "Content-Type": "application/json" }, proxy~)
      } else {
        @http.post_stream(url, headers={ "Content-Type": "application/json", "Authorization": "Bearer " + token }, proxy~)
      }
      defer conn.close()
      conn.write(@utf8.encode(body.stringify()))
      let res = conn.end_request()
      check(res.code == 200, 502, "MODEL_UPSTREAM_STATUS")
      let buf = @buffer.Buffer()
      while conn.read() is Some(part) {
        check(buf.length() + part.length() <= 1048576, 502, "MODEL_UPSTREAM_LIMIT")
        buf.write_bytesview(part)
      }
      @json.parse(@utf8.decode(buf.to_bytes()), reject_duplicate_keys=true)
    })
  })
  record_model_usage(a, config, body, response, "", call_kind)
  response
}


///|
async fn post_model_stream(
  a : Json,
  config : Json,
  body : Json,
  on_delta : async (String) -> Unit,
  kind? : String,
) -> String {
  let call_kind = match kind {
    Some(value) => value
    None => "chat"
  }
  let provider = s(config, "providerType")
  let token = s(config, "apiKey")
  let url = model_endpoint(config)
  check(
    supported_model_provider(provider) &&
    valid_model_url(url, provider) &&
    (provider == "ollama" || token.length() >= 24),
    503,
    "MODEL_CONFIGURATION",
  )
  model_budget_check()
  let streamed = outbound_guarded("model", url, async fn() {
    @async.with_timeout(120000, () => {
      let proxy = outbound_proxy(OutboundModel, url)
      let conn = if token.is_empty() {
        @http.post_stream(url, headers={ "Content-Type": "application/json", "Accept": "text/event-stream" }, proxy~)
      } else {
        @http.post_stream(url, headers={ "Content-Type": "application/json", "Accept": "text/event-stream", "Authorization": "Bearer " + token }, proxy~)
      }
      defer conn.close()
      conn.write(@utf8.encode(join(body, { "stream": true }).stringify()))
      let res = conn.end_request()
      check(res.code == 200, 502, "MODEL_UPSTREAM_STATUS")
      let mut answer = ""
      let mut usage_event : Json = @json.null
      while conn.text.read_line() is Some(line) {
        let trimmed = line.trim().to_owned()
        if !trimmed.has_prefix("data:") { continue }
        let payload = trimmed[5:].trim().to_owned()
        if payload.is_empty() { continue }
        if payload == "[DONE]" { break }
        let event = @json.parse(payload, reject_duplicate_keys=true)
        if get(event, "usage") != @json.null { usage_event = event }
        let choices = arr(get(event, "choices"))
        if choices.is_empty() { continue }
        let delta = get(choices[0], "delta")
        let message = get(choices[0], "message")
        let content = if !s(delta, "content").is_empty() { s(delta, "content") } else { s(message, "content") }
        if !content.is_empty() {
          answer = answer + content
          on_delta(content)
        }
      }
      (answer, usage_event)
    })
  })
  let answer = streamed.0
  let usage_event = streamed.1
  record_model_usage(a, config, body, usage_event, answer, call_kind)
  answer
}
