///|
fn otel_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn otel_test_metric(metrics : Array[Json], name : String) -> Json {
  for metric in metrics {
    if s(metric, "name") == name {
      return metric
    }
  }
  @json.null
}

///|
fn otel_test_gauge_value(metric : Json) -> Int32 {
  let gauge = get(metric, "gauge")
  let points = arr(get(gauge, "dataPoints"))
  n(points[0], "asDouble")
}

///|
fn otel_test_gauge_point(metric : Json) -> Json {
  let gauge = get(metric, "gauge")
  arr(get(gauge, "dataPoints"))[0]
}

///|
test "otel configuration is disabled by default and fails closed" {
  let keys = [
    "MB_OTLP_ENDPOINT",
    "MB_OTLP_TOKEN",
    "MB_OTLP_TOKEN_FILE",
    "MB_OTLP_SERVICE_NAME",
    "MB_OTLP_INTERVAL_SECONDS",
    "MB_MODE",
  ]
  let saved : Array[(String, String?)] = keys.map(key => (key, @env.get_env_var(key)))
  for key in keys {
    @env.unset_env_var(key)
  }
  let disabled = otel_config()
  assert_eq(disabled.endpoint, "")
  assert_eq(disabled.token, "")
  assert_eq(disabled.service_name, "moonbridge")
  assert_eq(disabled.interval_ms, 60000)

  let token = "otlp-token-12345678901234567890"

  // A token source without an endpoint or an invalid service name is a
  // partial configuration and must fail closed while export stays disabled.
  @env.set_env_var("MB_OTLP_TOKEN", token)
  assert_eq(
    otel_test_error(() => {
      ignore(otel_config())
    }),
    "OTLP_CONFIG_INVALID",
  )
  @env.unset_env_var("MB_OTLP_TOKEN")
  @env.set_env_var("MB_OTLP_TOKEN_FILE", "/run/secrets/otlp-token")
  assert_eq(
    otel_test_error(() => {
      ignore(otel_config())
    }),
    "OTLP_CONFIG_INVALID",
  )
  @env.unset_env_var("MB_OTLP_TOKEN_FILE")
  @env.set_env_var("MB_OTLP_SERVICE_NAME", "bad name")
  assert_eq(
    otel_test_error(() => {
      ignore(otel_config())
    }),
    "OTLP_CONFIG_INVALID",
  )
  @env.unset_env_var("MB_OTLP_SERVICE_NAME")

  @env.set_env_var(
    "MB_OTLP_ENDPOINT",
    "  https://collector.example.test:4318/v1/traces/  ",
  )
  @env.set_env_var("MB_OTLP_TOKEN", "  " + token + "  ")
  @env.set_env_var("MB_OTLP_SERVICE_NAME", "  MoonBridge.Prod_1-2  ")
  @env.set_env_var("MB_OTLP_INTERVAL_SECONDS", " 30 ")
  let configured = otel_config()
  assert_eq(configured.endpoint, "https://collector.example.test:4318")
  assert_eq(configured.token, token)
  assert_eq(configured.service_name, "MoonBridge.Prod_1-2")
  assert_eq(configured.interval_ms, 30000)

  for bad_endpoint in [
    "http://collector.example.test:4318",
    "https://127.0.0.1:4318",
    "https://localhost:4318",
    "https://169.254.169.254/latest",
    "https://user:pass@collector.example.test:4318",
    "https://collector.example.test:4318?token=1",
    "https://collector.example.test:4318#fragment",
    "ftp://collector.example.test/otlp",
  ] {
    @env.set_env_var("MB_OTLP_ENDPOINT", bad_endpoint)
    @env.set_env_var("MB_OTLP_TOKEN", token)
    assert_eq(
      otel_test_error(() => {
        ignore(otel_config())
      }),
      "OTLP_CONFIG_INVALID",
    )
  }

  @env.set_env_var("MB_OTLP_ENDPOINT", "https://collector.example.test:4318")
  for bad_token in [
    "short",
    "with space otlp-token-1234567890abcdef",
    "line\nbreak-otlp-token-1234567890abcd",
  ] {
    @env.set_env_var("MB_OTLP_TOKEN", bad_token)
    assert_eq(
      otel_test_error(() => {
        ignore(otel_config())
      }),
      "OTLP_CONFIG_INVALID",
    )
  }

  @env.set_env_var("MB_OTLP_TOKEN", token)
  for bad_service in ["bad name", "bad/name", "bad:name", "a".repeat(65)] {
    @env.set_env_var("MB_OTLP_SERVICE_NAME", bad_service)
    assert_eq(
      otel_test_error(() => {
        ignore(otel_config())
      }),
      "OTLP_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_OTLP_SERVICE_NAME", "moonbridge-prod")
  for bad_interval in ["", "abc", "4", "3601", "0", "-5"] {
    @env.set_env_var("MB_OTLP_INTERVAL_SECONDS", bad_interval)
    assert_eq(
      otel_test_error(() => {
        ignore(otel_config())
      }),
      "OTLP_CONFIG_INVALID",
    )
  }

  // Only test mode may use an explicit loopback http fixture.
  @env.set_env_var("MB_OTLP_INTERVAL_SECONDS", "60")
  @env.set_env_var("MB_OTLP_ENDPOINT", "http://127.0.0.1:4318")
  assert_eq(
    otel_test_error(() => {
      ignore(otel_config())
    }),
    "OTLP_CONFIG_INVALID",
  )
  @env.set_env_var("MB_MODE", "test")
  let localConfig = otel_config()
  assert_eq(localConfig.endpoint, "http://127.0.0.1:4318")
  for bad_local in [
    "http://127.0.0.1",
    "http://collector.example.test:4318",
    "http://localhost:4318/path?x=1",
  ] {
    @env.set_env_var("MB_OTLP_ENDPOINT", bad_local)
    assert_eq(
      otel_test_error(() => {
        ignore(otel_config())
      }),
      "OTLP_CONFIG_INVALID",
    )
  }
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}

///|
test "otel spans use low-cardinality routes and bounded buffers" {
  let buffer : OtelSpanBuffer = { spans: [] }
  let incoming = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  let outgoing = "00-4bf92f3577b34da6a3ce929d0e0e4736-1122334455667788-01"
  assert_true(
    otel_record_span(
      buffer,
      incoming,
      outgoing,
      "POST",
      "/api/v1/runs/11111111-1111-4111-8111-111111111111",
      500,
      1000UL,
      1250UL,
    ),
  )
  assert_eq(buffer.spans.length(), 1)
  let span = buffer.spans[0]
  assert_eq(s(span, "traceId"), "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_eq(s(span, "spanId"), "1122334455667788")
  assert_eq(s(span, "parentSpanId"), "00f067aa0ba902b7")
  assert_eq(s(span, "name"), "POST /api/v1/runs/{id}")
  assert_eq(s(span, "startTimeUnixNano"), "1000000000")
  assert_eq(s(span, "endTimeUnixNano"), "1250000000")
  assert_eq(n(get(span, "status"), "code"), 2)
  let attributes = arr(get(span, "attributes"))
  assert_eq(attributes.length(), 3)
  assert_eq(s(get(attributes[2], "value"), "intValue"), "500")

  let truncated = otel_route("/api/v1/" + "a".repeat(80))
  assert_eq(truncated, "/api/v1/{param}")
  assert_false(
    otel_record_span(
      buffer,
      incoming,
      "not-a-traceparent",
      "GET",
      "/api/v1/me",
      200,
      1UL,
      2UL,
    ),
  )

  let payload = otel_traces_payload("moonbridge-prod", [span])
  let resourceSpans = arr(get(payload, "resourceSpans"))
  let resource = get(resourceSpans[0], "resource")
  let resourceAttrs = arr(get(resource, "attributes"))
  assert_eq(s(get(resourceAttrs[0], "value"), "stringValue"), "moonbridge-prod")
  let scopeSpans = arr(get(resourceSpans[0], "scopeSpans"))
  let scope = get(scopeSpans[0], "scope")
  assert_eq(s(scope, "name"), "moonbridge/api")
  let spans = arr(get(scopeSpans[0], "spans"))
  assert_eq(spans.length(), 1)
  assert_eq(s(spans[0], "name"), "POST /api/v1/runs/{id}")

  let full : OtelSpanBuffer = { spans: [] }
  for i in 0..<1024 {
    assert_true(
      otel_record_span(
        full,
        "",
        outgoing,
        "GET",
        "/api/v1/me",
        200,
        i.to_uint64(),
        i.to_uint64(),
      ),
    )
  }
  assert_eq(full.spans.length(), 1024)
  assert_false(
    otel_record_span(
      full,
      "",
      outgoing,
      "GET",
      "/api/v1/me",
      200,
      1UL,
      2UL,
    ),
  )
  assert_eq(full.spans.length(), 1024)
}

///|
test "otel metrics payload mirrors the runtime snapshot and alerts" {
  let snapshot : Json = {
    "states": { "QUEUED": 2, "RUNNING": 1 },
    "deadLetters": 1,
    "outboxBacklog": 3,
    "oldestQueuedAgeSeconds": 42,
    "oldestUnknownAgeSeconds": 99,
    "unresolved": 4,
    "staleWorkers": 1,
    "auditArchiveFailures": 2,
    "auditChainEntries": 17,
    "auditChainUnsealed": 5,
    "auditChainOldestUnsealedAgeSeconds": 61,
    "modelMonthlyCostMicros": 1234,
    "modelMonthlyTotalTokens": 5678,
  }
  let alerts : Array[Json] = [
    { "severity": "critical", "code": "DEAD_LETTERS" },
    { "severity": "warning", "code": "QUEUE_AGE" },
  ]
  let payload = otel_metrics_payload(
    "moonbridge-prod",
    snapshot,
    alerts,
    1700000000000UL,
  )
  let resourceMetrics = arr(get(payload, "resourceMetrics"))
  let resourceAttrs = arr(get(get(resourceMetrics[0], "resource"), "attributes"))
  assert_eq(
    s(get(resourceAttrs[0], "value"), "stringValue"),
    "moonbridge-prod",
  )
  let scopeMetrics = arr(get(resourceMetrics[0], "scopeMetrics"))
  assert_eq(
    s(get(scopeMetrics[0], "scope"), "name"),
    "moonbridge/worker",
  )
  let metrics = arr(get(scopeMetrics[0], "metrics"))
  assert_eq(metrics.length(), 16)

  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.outbox.dead_letters"),
    ),
    1,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.outbox.backlog"),
    ),
    3,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.resources.unresolved"),
    ),
    4,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.workers.stale"),
    ),
    1,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.queue.oldest_age_seconds"),
    ),
    42,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.unknown.oldest_age_seconds"),
    ),
    99,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.audit.archive_failures"),
    ),
    2,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.audit.chain_entries"),
    ),
    17,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.audit.chain_unsealed"),
    ),
    5,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.audit.chain_oldest_unsealed_age_seconds"),
    ),
    61,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.model.monthly_cost_micros"),
    ),
    1234,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.model.monthly_tokens"),
    ),
    5678,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.alerts.critical"),
    ),
    1,
  )
  assert_eq(
    otel_test_gauge_value(
      otel_test_metric(metrics, "moonbridge.alerts.warning"),
    ),
    1,
  )

  let queued = otel_test_metric(metrics, "moonbridge.resources")
  assert_eq(otel_test_gauge_value(queued), 2)
  let point = otel_test_gauge_point(queued)
  assert_eq(s(point, "timeUnixNano"), "1700000000000000000")
  let stateAttrs = arr(get(point, "attributes"))
  assert_eq(s(get(stateAttrs[0], "value"), "stringValue"), "QUEUED")
}

///|
async test "otel exporter posts pinned OTLP JSON and requeues failed spans" {
  let previousMode = @env.get_env_var("MB_MODE")
  @env.set_env_var("MB_MODE", "test")
  defer {
    match previousMode {
      Some(value) => @env.set_env_var("MB_MODE", value)
      None => @env.unset_env_var("MB_MODE")
    }
  }
  let bodies : Array[String] = [""]
  let auths : Array[String] = [""]
  let paths : Array[String] = [""]
  let contentTypes : Array[String] = [""]
  let statuses : Array[Int32] = [200]
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever(async fn(request, conn) {
        let body = StringBuilder()
        while conn.text.read() is Some(chunk) {
          body.write_string(chunk)
        }
        bodies[0] = body.to_string()
        auths[0] = header(request, "Authorization")
        paths[0] = request.path
        contentTypes[0] = header(request, "Content-Type")
        let status = statuses[0]
        conn.send_response(status, if status < 400 { "OK" } else { "Error" })
        conn.text.write(if status < 400 { "ok" } else { "down" })
      })
    })
    let port = server.local_addr().port
    let token = "otlp-token-12345678901234567890"
    let config : OtelConfig = {
      endpoint: "http://127.0.0.1:\{port}/otlp",
      token,
      service_name: "moonbridge",
      interval_ms: 60000,
    }
    let buffer : OtelSpanBuffer = { spans: [] }
    let incoming = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
    let outgoing = "00-4bf92f3577b34da6a3ce929d0e0e4736-1122334455667788-01"
    assert_true(
      otel_record_span(
        buffer,
        incoming,
        outgoing,
        "POST",
        "/api/v1/runs/11111111-1111-4111-8111-111111111111",
        200,
        1000UL,
        1100UL,
      ),
    )
    otel_trace_tick(buffer, config)
    assert_eq(buffer.spans.length(), 0)
    assert_eq(paths[0], "/otlp/v1/traces")
    assert_eq(auths[0], "Bearer " + token)
    assert_eq(contentTypes[0], "application/json")
    assert_true(bodies[0].contains("POST /api/v1/runs/{id}"))
    assert_true(
      bodies[0].contains(
        "\"traceId\":\"4bf92f3577b34da6a3ce929d0e0e4736\"",
      ),
    )

    // A failed export keeps spans bounded in the buffer for the next tick.
    statuses[0] = 503
    assert_true(
      otel_record_span(
        buffer,
        incoming,
        outgoing,
        "GET",
        "/api/v1/me",
        200,
        2000UL,
        2100UL,
      ),
    )
    otel_trace_tick(buffer, config)
    assert_eq(buffer.spans.length(), 1)
    statuses[0] = 200
    otel_trace_tick(buffer, config)
    assert_eq(buffer.spans.length(), 0)

    // Requests without a token stay unauthenticated.
    let noToken : OtelConfig = {
      endpoint: "http://127.0.0.1:\{port}/otlp",
      token: "",
      service_name: "moonbridge",
      interval_ms: 60000,
    }
    let payload : Json = { "probe": true }
    assert_true(otel_post(noToken, "metrics", payload))
    assert_eq(paths[0], "/otlp/v1/metrics")
    assert_eq(auths[0], "")
    assert_eq(bodies[0], payload.stringify())

    statuses[0] = 500
    assert_false(otel_post(config, "metrics", payload))
    statuses[0] = 503
    assert_false(otel_post(config, "metrics", payload))

    // Link-local targets stay blocked by the pinned outbound transport.
    let blocked : OtelConfig = {
      endpoint: "http://169.254.169.254",
      token,
      service_name: "moonbridge",
      interval_ms: 60000,
    }
    assert_false(otel_post(blocked, "traces", payload))
  })
}
