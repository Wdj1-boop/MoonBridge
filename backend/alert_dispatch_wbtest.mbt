///|
fn alert_dispatch_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
test "alert webhook configuration is disabled by default and fails closed" {
  let keys = [
    "MB_ALERT_WEBHOOK_URL",
    "MB_ALERT_WEBHOOK_TOKEN",
    "MB_ALERT_WEBHOOK_TOKEN_FILE",
    "MB_MODE",
  ]
  let saved : Array[(String, String?)] = keys.map(key => (key, @env.get_env_var(key)))
  for key in keys {
    @env.unset_env_var(key)
  }
  let disabled = alert_webhook_config()
  assert_eq(disabled.url, "")
  assert_eq(disabled.token, "")
  let disabled_status = alert_webhook_config_status()
  assert_false(flag(disabled_status, "configured"))
  assert_true(flag(disabled_status, "valid"))
  assert_eq(s(disabled_status, "reason"), "")

  let token = "alert-webhook-token-1234567890"

  // A token source without an endpoint is a partial configuration and must
  // fail closed instead of silently disabling external alerting.
  @env.set_env_var("MB_ALERT_WEBHOOK_TOKEN", token)
  assert_eq(
    alert_dispatch_test_error(() => {
      ignore(alert_webhook_config())
    }),
    "ALERT_WEBHOOK_CONFIG_INVALID",
  )
  let strayStatus = alert_webhook_config_status()
  assert_false(flag(strayStatus, "configured"))
  assert_false(flag(strayStatus, "valid"))
  assert_eq(s(strayStatus, "reason"), "URL_REQUIRED")
  @env.unset_env_var("MB_ALERT_WEBHOOK_TOKEN")
  @env.set_env_var("MB_ALERT_WEBHOOK_TOKEN_FILE", "/run/secrets/alert-token")
  assert_eq(
    alert_dispatch_test_error(() => {
      ignore(alert_webhook_config())
    }),
    "ALERT_WEBHOOK_CONFIG_INVALID",
  )
  assert_eq(s(alert_webhook_config_status(), "reason"), "URL_REQUIRED")
  @env.unset_env_var("MB_ALERT_WEBHOOK_TOKEN_FILE")

  @env.set_env_var("MB_ALERT_WEBHOOK_URL", "  https://hooks.example.test/alerts  ")
  @env.set_env_var("MB_ALERT_WEBHOOK_TOKEN", "  " + token + "  ")
  let configured = alert_webhook_config()
  assert_eq(configured.url, "https://hooks.example.test/alerts")
  assert_eq(configured.token, token)
  let configured_status = alert_webhook_config_status()
  assert_true(flag(configured_status, "configured"))
  assert_true(flag(configured_status, "valid"))
  assert_eq(s(configured_status, "reason"), "")

  for bad_url in [
    "http://hooks.example.test/alerts",
    "https://127.0.0.1/alerts",
    "https://localhost/alerts",
    "https://169.254.169.254/latest/meta-data",
    "https://user:pass@hooks.example.test/alerts",
    "https://hooks.example.test/alerts?token=1",
    "https://hooks.example.test/alerts#fragment",
    "ftp://hooks.example.test/alerts",
  ] {
    @env.set_env_var("MB_ALERT_WEBHOOK_URL", bad_url)
    @env.set_env_var("MB_ALERT_WEBHOOK_TOKEN", token)
    assert_eq(
      alert_dispatch_test_error(() => {
        ignore(alert_webhook_config())
      }),
      "ALERT_WEBHOOK_CONFIG_INVALID",
    )
    assert_eq(s(alert_webhook_config_status(), "reason"), "URL_INVALID")
  }

  @env.set_env_var("MB_ALERT_WEBHOOK_URL", "https://hooks.example.test/alerts")
  for bad_token in [
    "",
    "short",
    "with space token-1234567890abcdef",
    "line\nbreak-token-1234567890abcdef",
  ] {
    @env.set_env_var("MB_ALERT_WEBHOOK_TOKEN", bad_token)
    assert_eq(
      alert_dispatch_test_error(() => {
        ignore(alert_webhook_config())
      }),
      "ALERT_WEBHOOK_CONFIG_INVALID",
    )
    assert_eq(s(alert_webhook_config_status(), "reason"), "TOKEN_INVALID")
  }

  // Only test mode may use an explicit loopback http fixture.
  @env.set_env_var("MB_ALERT_WEBHOOK_TOKEN", token)
  @env.set_env_var("MB_ALERT_WEBHOOK_URL", "http://127.0.0.1:9999/alerts")
  assert_eq(
    alert_dispatch_test_error(() => {
      ignore(alert_webhook_config())
    }),
    "ALERT_WEBHOOK_CONFIG_INVALID",
  )
  @env.set_env_var("MB_MODE", "test")
  let localConfig = alert_webhook_config()
  assert_eq(localConfig.url, "http://127.0.0.1:9999/alerts")
  for bad_local in [
    "http://127.0.0.1/alerts",
    "http://hooks.example.test:9999/alerts",
  ] {
    @env.set_env_var("MB_ALERT_WEBHOOK_URL", bad_local)
    assert_eq(
      alert_dispatch_test_error(() => {
        ignore(alert_webhook_config())
      }),
      "ALERT_WEBHOOK_CONFIG_INVALID",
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
test "alert delivery payload and retry backoff are deterministic and bounded" {
  let alert : Json = {
    "code": "DEAD_LETTERS",
    "severity": "critical",
    "metric": "deadLetters",
    "value": alert_number(2L),
    "threshold": alert_number(1L),
    "message": "Dead-letter outbox events require manual handling",
  }
  let payload = alert_delivery_payload(
    alert,
    "11111111-1111-1111-1111-111111111111",
    2,
  )
  assert_eq(s(payload, "format"), "moonbridge-alert-notification/1")
  assert_eq(s(payload, "notificationId"), "11111111-1111-1111-1111-111111111111")
  assert_eq(s(payload, "status"), "firing")
  assert_eq(s(payload, "code"), "DEAD_LETTERS")
  assert_eq(s(payload, "severity"), "critical")
  assert_eq(s(payload, "metric"), "deadLetters")
  assert_eq(n(payload, "value"), 2)
  assert_eq(n(payload, "threshold"), 1)
  assert_eq(n(payload, "attempt"), 2)
  assert_true(payload.stringify().contains("Dead-letter outbox events"))
  assert_eq(alert_retry_delay_seconds(1), 30)
  assert_eq(alert_retry_delay_seconds(2), 60)
  assert_eq(alert_retry_delay_seconds(3), 120)
  assert_eq(alert_retry_delay_seconds(4), 240)
  assert_eq(alert_retry_delay_seconds(5), 480)
  assert_eq(alert_retry_delay_seconds(6), 960)
  assert_eq(alert_retry_delay_seconds(10), 1800)
  assert_eq(alert_retry_delay_seconds(100), 1800)
}

///|
test "alert delivery history records notified, retryable and exhausted events" {
  assert_eq(alert_history_event_from_result(true, 1), "notified")
  assert_eq(alert_history_event_from_result(true, 3), "notified")
  assert_eq(
    alert_history_event_from_result(true, ALERT_WEBHOOK_MAX_ATTEMPTS),
    "notified",
  )
  assert_eq(alert_history_event_from_result(false, 1), "failed")
  assert_eq(
    alert_history_event_from_result(false, ALERT_WEBHOOK_MAX_ATTEMPTS - 1),
    "failed",
  )
  assert_eq(
    alert_history_event_from_result(false, ALERT_WEBHOOK_MAX_ATTEMPTS),
    "exhausted",
  )
  assert_eq(alert_history_event_from_result(false, 99), "exhausted")
}

///|
async test "alert webhook posts the payload and treats non-success as failure" {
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
        conn.text.write(if status < 400 { "accepted" } else { "down" })
      })
    })
    let port = server.local_addr().port
    let token = "alert-webhook-token-1234567890"
    let config : AlertWebhookConfig = {
      url: "http://127.0.0.1:\{port}/alerts",
      token: token,
    }
    let alert : Json = {
      "code": "DEAD_LETTERS",
      "severity": "critical",
      "metric": "deadLetters",
      "value": alert_number(2L),
      "threshold": alert_number(1L),
      "message": "Dead-letter outbox events require manual handling",
    }
    let payload = alert_delivery_payload(
      alert,
      "11111111-1111-1111-1111-111111111111",
      2,
    )
    assert_eq(alert_webhook_status(config, payload), 200)
    assert_true(alert_webhook_success(alert_webhook_status(config, payload)))
    assert_eq(paths[0], "/alerts")
    assert_eq(auths[0], "Bearer " + token)
    assert_eq(contentTypes[0], "application/json")
    assert_eq(bodies[0], payload.stringify())

    statuses[0] = 503
    assert_eq(alert_webhook_status(config, payload), 503)
    assert_false(
      alert_webhook_success(alert_webhook_status(config, payload)),
    )
    statuses[0] = 500
    assert_eq(alert_webhook_status(config, payload), 500)

    // Link-local targets stay blocked by the pinned outbound transport.
    let blocked : AlertWebhookConfig = {
      url: "http://169.254.169.254/latest/meta-data",
      token: token,
    }
    assert_eq(alert_webhook_status(blocked, payload), 0)
    assert_false(alert_webhook_success(alert_webhook_status(blocked, payload)))
  })
}
