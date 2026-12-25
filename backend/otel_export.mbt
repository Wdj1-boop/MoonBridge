///|
/// OpenTelemetry OTLP/HTTP JSON export adapter.
///
/// The API exports one SERVER span per completed JSON request using the W3C
/// trace context it already issues (`traceparent`), and the worker exports the
/// same runtime metric snapshot and alert evaluation exposed by
/// `/api/v1/metrics` as OTLP gauges. Both signals share the outbound DNS
/// policy and address pinning used by every other outbound connection.
///
/// Configuration is validated fail closed: a malformed endpoint, token,
/// service name or interval makes the process fail at startup instead of
/// silently dropping observability data.
priv struct OtelConfig {
  endpoint : String
  token : String
  service_name : String
  interval_ms : Int32
}

///|
priv struct OtelSpanBuffer {
  spans : Array[Json]
}

///|
const OTEL_SPAN_BATCH_LIMIT : Int32 = 200

///|
const OTEL_SPAN_BUFFER_LIMIT : Int32 = 1024

///|
fn otel_token_valid(token : String) -> Bool {
  token.length() >= 24 &&
  token.length() <= 512 &&
  token.iter().all(c => c.to_int() > 32 && c.to_int() < 127)
}

///|
fn otel_service_name_valid(name : String) -> Bool {
  name.length() >= 1 &&
  name.length() <= 64 &&
  name.iter().all(c => {
    (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9') ||
    c == '.' ||
    c == '_' ||
    c == '-'
  })
}

///|
fn otel_endpoint_valid(url : String) -> Bool {
  if url.contains("@") || url.contains("#") || url.contains("?") {
    return false
  }
  match parse_url_target(url) {
    Some(target) =>
      if target.scheme == "https" {
        !url_denies_loopback(target.host)
      } else if target.scheme == "http" {
        env("MB_MODE") == "test" &&
        target.port != 0 &&
        (target.host == "127.0.0.1" ||
        target.host == "localhost" ||
        target.host == "::1")
      } else {
        false
      }
    None => false
  }
}

///|
/// Normalize a configured endpoint by dropping a trailing `/v1/<signal>`
/// suffix so one base endpoint serves traces and metrics consistently.
fn otel_base_endpoint(endpoint : String) -> String {
  let mut value = endpoint
  while value.has_suffix("/") {
    value = value[:value.length() - 1].to_owned()
  }
  for suffix in ["/v1/traces", "/v1/metrics", "/v1/logs"] {
    if value.has_suffix(suffix) {
      return value[:value.length() - suffix.length()].to_owned()
    }
  }
  value
}

///|
fn otel_signal_url(endpoint : String, signal : String) -> String {
  endpoint + "/v1/" + signal
}

///|
fn otel_env_int(key : String, fallback : Int32, minimum : Int32, maximum : Int32) -> Int32 raise {
  match @env.get_env_var(key) {
    None => fallback
    Some(raw) => {
      let text = raw.trim().to_owned()
      check(!text.is_empty(), 503, "OTLP_CONFIG_INVALID")
      let value : Int32 = @string.from_str(text) catch {
        _ => raise Reject(503, "OTLP_CONFIG_INVALID")
      }
      check(value >= minimum && value <= maximum, 503, "OTLP_CONFIG_INVALID")
      value
    }
  }
}

///|
fn otel_config() -> OtelConfig raise {
  let rawEndpoint = env("MB_OTLP_ENDPOINT").trim().to_owned()
  let token = env_secret("MB_OTLP_TOKEN", "OTLP_CONFIG_INVALID").trim().to_owned()
  let rawService = env("MB_OTLP_SERVICE_NAME").trim().to_owned()
  let serviceName = if rawService.is_empty() { "moonbridge" } else { rawService }
  let intervalSeconds = otel_env_int("MB_OTLP_INTERVAL_SECONDS", 60, 5, 3600)
  if rawEndpoint.is_empty() {
    check(
      token.is_empty() && otel_service_name_valid(serviceName),
      503,
      "OTLP_CONFIG_INVALID",
    )
    return {
      endpoint: "",
      token: "",
      service_name: serviceName,
      interval_ms: intervalSeconds * 1000,
    }
  }
  let endpoint = otel_base_endpoint(rawEndpoint)
  check(
    otel_endpoint_valid(endpoint) &&
    (token.is_empty() || otel_token_valid(token)) &&
    otel_service_name_valid(serviceName),
    503,
    "OTLP_CONFIG_INVALID",
  )
  {
    endpoint,
    token,
    service_name: serviceName,
    interval_ms: intervalSeconds * 1000,
  }
}

///|
/// Normalize route paths so span names stay low-cardinality and do not carry
/// identifiers. UUID path segments become `{id}` and overly long segments
/// become `{param}`.
fn otel_route(path : String) -> String {
  let segments : Array[String] = []
  for part in path.split("/") {
    let segment = part.to_owned()
    if valid_uuid(segment) {
      segments.push("{id}")
    } else if segment.length() > 64 {
      segments.push("{param}")
    } else {
      segments.push(segment)
    }
  }
  let route = segments.join("/")
  if route.length() > 200 {
    route[:200].to_owned()
  } else {
    route
  }
}

///|
fn otel_time_nano(ms : UInt64) -> String {
  (ms * 1000000UL).to_string()
}

///|
fn otel_record_span(
  buffer : OtelSpanBuffer,
  incoming_traceparent : String,
  traceparent : String,
  http_method : String,
  path : String,
  status : Int32,
  start_ms : UInt64,
  end_ms : UInt64,
) -> Bool {
  if !traceparent_valid(traceparent) || buffer.spans.length() >= OTEL_SPAN_BUFFER_LIMIT {
    return false
  }
  let parts = traceparent.split("-").collect()
  let route = otel_route(path)
  let finished = if end_ms < start_ms { start_ms } else { end_ms }
  let attributes : Array[Json] = [
    {
      "key": "http.request.method",
      "value": { "stringValue": http_method },
    },
    {
      "key": "url.path",
      "value": { "stringValue": route },
    },
    {
      "key": "http.response.status_code",
      "value": { "intValue": status.to_string() },
    },
  ]
  let span : Map[String, Json] = Map([])
  span["traceId"] = Json::string(parts[1].to_owned())
  span["spanId"] = Json::string(parts[2].to_owned())
  if traceparent_valid(incoming_traceparent) {
    let parent = incoming_traceparent.split("-").collect()
    span["parentSpanId"] = Json::string(parent[2].to_owned())
  }
  span["name"] = Json::string(http_method + " " + route)
  span["kind"] = alert_number(2L)
  span["startTimeUnixNano"] = Json::string(otel_time_nano(start_ms))
  span["endTimeUnixNano"] = Json::string(otel_time_nano(finished))
  span["attributes"] = Json::array(attributes)
  span["status"] = {
    "code": alert_number(if status >= 500 { 2L } else { 0L }),
  }
  buffer.spans.push(Json::object(span))
  true
}

///|
fn otel_resource(service_name : String) -> Json {
  {
    "attributes": [
      {
        "key": "service.name",
        "value": { "stringValue": service_name },
      },
    ],
  }
}

///|
fn otel_scope(name : String) -> Json {
  {
    "name": name,
    "version": env("MB_BUILD_VERSION", fallback="1.0.0"),
  }
}

///|
fn otel_traces_payload(service_name : String, spans : Array[Json]) -> Json {
  {
    "resourceSpans": [
      {
        "resource": otel_resource(service_name),
        "scopeSpans": [
          {
            "scope": otel_scope("moonbridge/api"),
            "spans": Json::array(spans),
          },
        ],
      },
    ],
  }
}

///|
fn otel_gauge_point(
  attributes : Array[Json],
  value : Json,
  time_ms : UInt64,
) -> Json {
  {
    "attributes": Json::array(attributes),
    "timeUnixNano": otel_time_nano(time_ms),
    "asDouble": value,
  }
}

///|
fn otel_gauge_metric(
  name : String,
  description : String,
  unit : String,
  attributes : Array[Json],
  value : Json,
  time_ms : UInt64,
) -> Json {
  {
    "name": name,
    "description": description,
    "unit": unit,
    "gauge": {
      "dataPoints": Json::array([
        otel_gauge_point(attributes, value, time_ms),
      ]),
    },
  }
}

///|
fn otel_snapshot_metric(
  snapshot : Json,
  key : String,
  name : String,
  description : String,
  unit : String,
  time_ms : UInt64,
) -> Json {
  otel_gauge_metric(
    name,
    description,
    unit,
    [],
    alert_number(alert_metric(snapshot, key)),
    time_ms,
  )
}

///|
fn otel_metrics_payload(
  service_name : String,
  snapshot : Json,
  alerts : Array[Json],
  time_ms : UInt64,
) -> Json {
  let metrics : Array[Json] = []
  let states = obj(get(snapshot, "states"))
  let stateNames : Array[String] = []
  for name, _ in states {
    stateNames.push(name)
  }
  stateNames.sort()
  for state in stateNames {
    let count = match states.get(state) {
      Some(Number(value, ..)) if value.is_finite() && value >= 0.0 =>
        alert_number(value.to_int64())
      _ => alert_number(0L)
    }
    metrics.push(
      otel_gauge_metric(
        "moonbridge.resources",
        "Resources by lifecycle state",
        "1",
        [
          {
            "key": "state",
            "value": { "stringValue": state },
          },
        ],
        count,
        time_ms,
      ),
    )
  }
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "deadLetters",
      "moonbridge.outbox.dead_letters",
      "Dead-letter outbox events",
      "1",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "outboxBacklog",
      "moonbridge.outbox.backlog",
      "Undelivered outbox events",
      "1",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "unresolved",
      "moonbridge.resources.unresolved",
      "Unresolved operations awaiting reconciliation",
      "1",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "staleWorkers",
      "moonbridge.workers.stale",
      "Workers with stale heartbeats",
      "1",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "oldestQueuedAgeSeconds",
      "moonbridge.queue.oldest_age_seconds",
      "Age of the oldest queued task",
      "s",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "oldestUnknownAgeSeconds",
      "moonbridge.unknown.oldest_age_seconds",
      "Age of the oldest unresolved operation",
      "s",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "auditArchiveFailures",
      "moonbridge.audit.archive_failures",
      "Audit archive failures in the last 24 hours",
      "1",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "auditChainEntries",
      "moonbridge.audit.chain_entries",
      "Sealed audit hash-chain entries",
      "1",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "auditChainUnsealed",
      "moonbridge.audit.chain_unsealed",
      "Committed audit events not yet sealed into the hash chain",
      "1",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "auditChainOldestUnsealedAgeSeconds",
      "moonbridge.audit.chain_oldest_unsealed_age_seconds",
      "Age of the oldest unsealed audit event",
      "s",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "modelMonthlyCostMicros",
      "moonbridge.model.monthly_cost_micros",
      "Estimated model spend for the current month in micro-USD",
      "1",
      time_ms,
    ),
  )
  metrics.push(
    otel_snapshot_metric(
      snapshot,
      "modelMonthlyTotalTokens",
      "moonbridge.model.monthly_tokens",
      "Model tokens used in the current month",
      "1",
      time_ms,
    ),
  )
  let mut critical = 0L
  let mut warning = 0L
  for alert in alerts {
    if s(alert, "severity") == "critical" {
      critical += 1L
    } else {
      warning += 1L
    }
  }
  metrics.push(
    otel_gauge_metric(
      "moonbridge.alerts.critical",
      "Firing critical runtime alerts",
      "1",
      [],
      alert_number(critical),
      time_ms,
    ),
  )
  metrics.push(
    otel_gauge_metric(
      "moonbridge.alerts.warning",
      "Firing warning runtime alerts",
      "1",
      [],
      alert_number(warning),
      time_ms,
    ),
  )
  {
    "resourceMetrics": [
      {
        "resource": otel_resource(service_name),
        "scopeMetrics": [
          {
            "scope": otel_scope("moonbridge/worker"),
            "metrics": Json::array(metrics),
          },
        ],
      },
    ],
  }
}

///|
async fn otel_post(
  config : OtelConfig,
  signal : String,
  payload : Json,
) -> Bool {
  let url = otel_signal_url(config.endpoint, signal)
  try {
    @async.with_timeout(5000, () => {
      let proxy = outbound_proxy(OutboundService, url)
      let conn = if config.token.is_empty() {
        @http.post_stream(url, headers={ "Content-Type": "application/json" }, proxy~)
      } else {
        @http.post_stream(url, headers={
          "Content-Type": "application/json",
          "Authorization": "Bearer " + config.token,
        }, proxy~)
      }
      defer conn.close()
      conn.write(@utf8.encode(payload.stringify()))
      let response = conn.end_request()
      let mut consumed = 0
      while conn.read() is Some(chunk) {
        consumed += chunk.length()
        if consumed > 65536 {
          break
        }
      }
      response.code >= 200 && response.code < 300
    })
  } catch {
    _ => false
  }
}

///|
async fn otel_trace_tick(buffer : OtelSpanBuffer, config : OtelConfig) -> Unit {
  if config.endpoint.is_empty() || buffer.spans.is_empty() {
    return
  }
  let count = if buffer.spans.length() > OTEL_SPAN_BATCH_LIMIT {
    OTEL_SPAN_BATCH_LIMIT
  } else {
    buffer.spans.length()
  }
  let batch : Array[Json] = []
  for i in 0..<count {
    batch.push(buffer.spans[i])
  }
  let rest = buffer.spans[count:]
  buffer.spans.clear()
  for span in rest {
    buffer.spans.push(span)
  }
  let ok = otel_post(
    config,
    "traces",
    otel_traces_payload(config.service_name, batch),
  )
  if !ok {
    for span in batch {
      if buffer.spans.length() < OTEL_SPAN_BUFFER_LIMIT {
        buffer.spans.push(span)
      }
    }
    log_event("otel.export.failed", "traces")
  }
}

///|
async fn otel_metrics_tick(config : OtelConfig) -> Unit {
  if config.endpoint.is_empty() {
    return
  }
  let snapshot = join(metrics_snapshot(), model_cost_snapshot())
  let alerts = evaluate_alerts(snapshot, alert_thresholds())
  let payload = otel_metrics_payload(
    config.service_name,
    snapshot,
    alerts,
    @env.now(),
  )
  let ok = otel_post(config, "metrics", payload)
  if !ok {
    log_event("otel.export.failed", "metrics")
  }
}
