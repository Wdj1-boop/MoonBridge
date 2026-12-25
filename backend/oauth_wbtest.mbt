///|
async test "oauth introspection transport rejects metadata and loopback dns answers" {
  // https loopback and metadata addresses are denied in every MB_MODE, so this
  // test does not touch shared environment variables.
  let metadata = try {
    ignore(outbound_proxy(OutboundService, "https://169.254.169.254/introspect"))
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(metadata, "OUTBOUND_HOST_BLOCKED")
  let loopback = try {
    ignore(outbound_proxy(OutboundService, "https://127.0.0.1/introspect"))
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(loopback, "OUTBOUND_HOST_BLOCKED")
  let namedLoopback = try {
    ignore(outbound_proxy(OutboundService, "https://localhost/introspect"))
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(namedLoopback, "OUTBOUND_HOST_BLOCKED")
}

///|
test "oauth introspection configuration fails closed at startup" {
  let keys = [
    "MB_MODE",
    "MB_ISSUER",
    "MB_INTROSPECT_URL",
    "MB_INTROSPECT_ID",
    "MB_INTROSPECT_SECRET",
    "MB_INTROSPECT_SECRET_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }

  // Unconfigured introspection stays disabled.
  assert_eq(oauth_introspection_config().url, "")

  @env.set_env_var("MB_ISSUER", "https://issuer.example.test")
  @env.set_env_var("MB_INTROSPECT_URL", "https://idp.example.test/introspect")
  @env.set_env_var("MB_INTROSPECT_ID", "moonbridge-mcp")
  @env.set_env_var("MB_INTROSPECT_SECRET", "0123456789abcdef")
  let valid = oauth_introspection_config()
  assert_eq(valid.url, "https://idp.example.test/introspect")
  assert_eq(valid.issuer, "https://issuer.example.test")
  assert_eq(valid.id, "moonbridge-mcp")
  assert_eq(valid.secret, "0123456789abcdef")

  // Unsafe or malformed introspection endpoints fail closed at startup.
  for badUrl in [
    "",
    "http://idp.example.test/introspect",
    "https://127.0.0.1/introspect",
    "https://localhost/introspect",
    "https://169.254.169.254/introspect",
    "https://user:pass@idp.example.test/introspect",
    "https://idp.example.test/introspect?x=1",
    "https://idp.example.test/introspect#frag",
  ] {
    @env.set_env_var("MB_INTROSPECT_URL", badUrl)
    assert_eq(
      vault_test_error(() => ignore(oauth_introspection_config())),
      "OAUTH_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_INTROSPECT_URL", "https://idp.example.test/introspect")

  // Issuer, client id and secret must all be present and within bounds.
  for badIssuer in [
    "",
    "http://issuer.example.test",
    "https://issuer.example.test\nX",
  ] {
    @env.set_env_var("MB_ISSUER", badIssuer)
    assert_eq(
      vault_test_error(() => ignore(oauth_introspection_config())),
      "OAUTH_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_ISSUER", "https://issuer.example.test")
  for badId in ["", "   ", "client\nid"] {
    @env.set_env_var("MB_INTROSPECT_ID", badId)
    assert_eq(
      vault_test_error(() => ignore(oauth_introspection_config())),
      "OAUTH_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_INTROSPECT_ID", "moonbridge-mcp")
  @env.unset_env_var("MB_INTROSPECT_SECRET")
  assert_eq(
    vault_test_error(() => ignore(oauth_introspection_config())),
    "OAUTH_CONFIG_INVALID",
  )
  @env.set_env_var("MB_INTROSPECT_SECRET", "short")
  assert_eq(
    vault_test_error(() => ignore(oauth_introspection_config())),
    "OAUTH_CONFIG_INVALID",
  )
  @env.set_env_var("MB_INTROSPECT_SECRET", "0123456789abcdef")

  // Partial client configuration (secret without URL) is rejected too.
  @env.set_env_var("MB_INTROSPECT_URL", "")
  @env.set_env_var("MB_INTROSPECT_ID", "")
  assert_eq(
    vault_test_error(() => ignore(oauth_introspection_config())),
    "OAUTH_CONFIG_INVALID",
  )

  // Variable and secret-file sources stay mutually exclusive.
  @env.set_env_var("MB_INTROSPECT_URL", "https://idp.example.test/introspect")
  @env.set_env_var("MB_INTROSPECT_ID", "moonbridge-mcp")
  @env.set_env_var("MB_INTROSPECT_SECRET_FILE", "unused-secret.txt")
  assert_eq(
    vault_test_error(() => ignore(oauth_introspection_config())),
    "OAUTH_CONFIG_INVALID",
  )
  @env.unset_env_var("MB_INTROSPECT_SECRET_FILE")
}
