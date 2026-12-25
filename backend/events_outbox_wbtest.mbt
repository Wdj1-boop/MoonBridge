///|
fn events_endpoint_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
test "outbox event endpoint is disabled by default and fails closed" {
  let keys = [
    "MB_EVENTS_URL",
    "MB_EVENTS_TOKEN",
    "MB_EVENTS_TOKEN_FILE",
    "MB_MODE",
  ]
  let saved : Array[(String, String?)] = keys.map(key => (key, @env.get_env_var(key)))
  for key in keys {
    @env.unset_env_var(key)
  }
  let disabled = events_endpoint_config()
  assert_eq(disabled.url, "")
  assert_eq(disabled.token, "")

  let token = "events-outbox-token-1234567890"
  @env.set_env_var("MB_MODE", "production")
  @env.set_env_var("MB_EVENTS_URL", "  https://events.example.test/outbox  ")
  @env.set_env_var("MB_EVENTS_TOKEN", "  " + token + "  ")
  let configured = events_endpoint_config()
  assert_eq(configured.url, "https://events.example.test/outbox")
  assert_eq(configured.token, token)
  // Whatever startup accepts must also satisfy the delivery predicate.
  assert_true(
    connector_url_valid(configured.url) && configured.token.length() >= 24,
  )

  for bad_url in [
    "http://events.example.test/outbox",
    "https://127.0.0.1/outbox",
    "https://localhost/outbox",
    "https://169.254.169.254/latest/meta-data",
    "https://user:pass@events.example.test/outbox",
    "https://events.example.test/outbox?token=1",
    "https://events.example.test/outbox#fragment",
    "ftp://events.example.test/outbox",
  ] {
    @env.set_env_var("MB_EVENTS_URL", bad_url)
    @env.set_env_var("MB_EVENTS_TOKEN", token)
    assert_eq(
      events_endpoint_test_error(() => {
        ignore(events_endpoint_config())
      }),
      "EVENTS_CONFIG_INVALID",
    )
  }

  @env.set_env_var("MB_EVENTS_URL", "https://events.example.test/outbox")
  for bad_token in [
    "",
    "short",
    "with space token-1234567890abcdef",
    "line\nbreak-token-1234567890abcdef",
    "a".repeat(600),
  ] {
    @env.set_env_var("MB_EVENTS_TOKEN", bad_token)
    assert_eq(
      events_endpoint_test_error(() => {
        ignore(events_endpoint_config())
      }),
      "EVENTS_CONFIG_INVALID",
    )
  }

  // Only test mode may use an explicit loopback http fixture.
  @env.set_env_var("MB_EVENTS_TOKEN", token)
  @env.set_env_var("MB_EVENTS_URL", "http://127.0.0.1:9999/outbox")
  assert_eq(
    events_endpoint_test_error(() => {
      ignore(events_endpoint_config())
    }),
    "EVENTS_CONFIG_INVALID",
  )
  @env.set_env_var("MB_MODE", "test")
  let localConfig = events_endpoint_config()
  assert_eq(localConfig.url, "http://127.0.0.1:9999/outbox")
  for bad_local in [
    "http://127.0.0.1/outbox",
    "http://events.example.test:9999/outbox",
  ] {
    @env.set_env_var("MB_EVENTS_URL", bad_local)
    assert_eq(
      events_endpoint_test_error(() => {
        ignore(events_endpoint_config())
      }),
      "EVENTS_CONFIG_INVALID",
    )
  }

  // A credential without an endpoint would silently keep dispatch disabled.
  @env.unset_env_var("MB_EVENTS_URL")
  @env.set_env_var("MB_EVENTS_TOKEN", token)
  assert_eq(
    events_endpoint_test_error(() => {
      ignore(events_endpoint_config())
    }),
    "EVENTS_CONFIG_INVALID",
  )
  @env.unset_env_var("MB_EVENTS_TOKEN")
  @env.set_env_var("MB_EVENTS_TOKEN_FILE", "/run/secrets/events-token")
  assert_eq(
    events_endpoint_test_error(() => {
      ignore(events_endpoint_config())
    }),
    "EVENTS_CONFIG_INVALID",
  )
  // Both the variable and its secret file are ambiguous and fail closed.
  @env.set_env_var("MB_EVENTS_URL", "https://events.example.test/outbox")
  @env.set_env_var("MB_EVENTS_TOKEN", token)
  assert_eq(
    events_endpoint_test_error(() => {
      ignore(events_endpoint_config())
    }),
    "EVENTS_CONFIG_INVALID",
  )
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}
