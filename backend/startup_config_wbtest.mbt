///|
test "startup origin configuration fails closed" {
  let keys = ["MB_MODE", "MB_ORIGIN"]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }

  // Production accepts exact HTTPS origins (with or without an explicit port).
  @env.set_env_var("MB_MODE", "production")
  for good in [
    "https://bridge.example.test",
    "https://bridge.example.test:8443",
  ] {
    @env.set_env_var("MB_ORIGIN", good)
    ignore(startup_origin_validate())
  }
  // Malformed, non-exact or internal origins fail startup instead of breaking
  // Origin checks and metadata URLs at request time.
  for bad in [
    "",
    "http://bridge.example.test",
    "https://bridge.example.test/",
    "https://bridge.example.test/path",
    "https://user:pass@bridge.example.test",
    "https://bridge.example.test?x=1",
    "https://bridge.example.test#frag",
    "https://127.0.0.1",
    "https://localhost",
    "https://169.254.169.254",
    "https://bridge.example.test\nX",
    " https://bridge.example.test",
  ] {
    @env.set_env_var("MB_ORIGIN", bad)
    if bad == "" {
      ignore(startup_origin_validate())
      // Empty production origin is rejected by the existing proxy gate, not this check.
      continue
    }
    assert_eq(
      vault_test_error(() => startup_origin_validate()),
      "ORIGIN_CONFIGURATION_INVALID",
    )
  }

  // Test mode allows an explicit-port loopback HTTP fixture, still rejects
  // malformed values, and leaves an unset origin to the existing test setup.
  @env.set_env_var("MB_MODE", "test")
  @env.unset_env_var("MB_ORIGIN")
  ignore(startup_origin_validate())
  for good in [
    "http://127.0.0.1:3210",
    "http://localhost:18080",
    "https://bridge.example.test",
  ] {
    @env.set_env_var("MB_ORIGIN", good)
    ignore(startup_origin_validate())
  }
  for bad in [
    "http://127.0.0.1",
    "http://example.test:8080",
    "http://127.0.0.1:3210/",
    "https://bridge.example.test/",
  ] {
    @env.set_env_var("MB_ORIGIN", bad)
    assert_eq(
      vault_test_error(() => startup_origin_validate()),
      "ORIGIN_CONFIGURATION_INVALID",
    )
  }
}

///|
test "startup issuer metadata configuration fails closed" {
  let keys = ["MB_MODE", "MB_ISSUER", "MB_OIDC_ISSUER"]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }

  // MCP authentication stays optional; an unset issuer is left to the
  // existing per-request MCP_NOT_CONFIGURED / OAUTH_UNAVAILABLE behavior.
  @env.set_env_var("MB_MODE", "production")
  @env.unset_env_var("MB_ISSUER")
  ignore(startup_issuer_validate())

  for good in [
    "https://issuer.example.test",
    "https://issuer.example.test/tenant/v2.0",
  ] {
    @env.set_env_var("MB_ISSUER", good)
    ignore(startup_issuer_validate())
  }
  for bad in [
    "http://issuer.example.test",
    "https://127.0.0.1",
    "https://localhost",
    "https://169.254.169.254",
    "https://user:pass@issuer.example.test",
    "https://issuer.example.test?x=1",
    "https://issuer.example.test#frag",
    "https://issuer.example.test\nX",
    " https://issuer.example.test",
  ] {
    @env.set_env_var("MB_ISSUER", bad)
    assert_eq(
      vault_test_error(() => startup_issuer_validate()),
      "ISSUER_CONFIGURATION_INVALID",
    )
  }

  // The MB_OIDC_ISSUER override shares the same address policy even while MCP
  // authentication and interactive login are disabled, so an unsafe override
  // cannot hide behind disabled endpoints.
  @env.unset_env_var("MB_ISSUER")
  @env.unset_env_var("MB_OIDC_ISSUER")
  ignore(startup_issuer_validate())
  for good in [
    "https://login.example.test",
    "https://login.example.test/tenant/v2.0",
    "  https://login.example.test  ",
  ] {
    @env.set_env_var("MB_OIDC_ISSUER", good)
    ignore(startup_issuer_validate())
  }
  for bad in [
    "http://login.example.test",
    "https://127.0.0.1",
    "https://localhost",
    "https://169.254.169.254",
    "https://user:pass@login.example.test",
    "https://login.example.test?x=1",
    "https://login.example.test#frag",
    "https://login.example.test\nX",
    "https://login.example.test/" + "a".repeat(600),
  ] {
    @env.set_env_var("MB_OIDC_ISSUER", bad)
    assert_eq(
      vault_test_error(() => startup_issuer_validate()),
      "ISSUER_CONFIGURATION_INVALID",
    )
  }
}

///|
test "local demo startup validates credentials and environment" {
  let keys = [
    "MB_MODE",
    "MB_ORIGIN",
    "MB_LOCAL_DEMO",
    "MB_LOCAL_ADMIN",
    "MB_LOCAL_SALES",
    "MB_LOCAL_FINANCE",
    "MB_LOCAL_PASSWORD",
    "PGHOST",
    "PGDATABASE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  let admin = "a".repeat(64)
  let sales = "b".repeat(64)
  let finance = "c".repeat(64)
  @env.set_env_var("MB_MODE", "test")
  @env.set_env_var("MB_ORIGIN", "http://127.0.0.1:3210")
  @env.set_env_var("PGHOST", "127.0.0.1")
  @env.set_env_var("PGDATABASE", "moonbridge_local")
  @env.set_env_var("MB_LOCAL_ADMIN", admin)
  @env.set_env_var("MB_LOCAL_SALES", sales)
  @env.set_env_var("MB_LOCAL_FINANCE", finance)
  @env.set_env_var("MB_LOCAL_PASSWORD", "Demo@12345")

  // Disabled or blank demo flag leaves normal test startup untouched.
  ignore(local_demo_config_validate())
  @env.set_env_var("MB_LOCAL_DEMO", "0")
  ignore(local_demo_config_validate())
  @env.set_env_var("MB_LOCAL_DEMO", "yes")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )

  @env.set_env_var("MB_LOCAL_DEMO", "1")
  ignore(local_demo_config_validate())

  // Missing, short, whitespace or duplicate identity tokens fail startup.
  @env.unset_env_var("MB_LOCAL_ADMIN")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_LOCAL_ADMIN", "short")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_LOCAL_ADMIN", admin[:16].to_owned() + " " + admin[17:].to_owned())
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_LOCAL_ADMIN", admin)
  @env.set_env_var("MB_LOCAL_FINANCE", admin)
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_LOCAL_FINANCE", finance)

  // Missing, weak or control-character passwords fail startup.
  @env.unset_env_var("MB_LOCAL_PASSWORD")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_LOCAL_PASSWORD", "short")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_LOCAL_PASSWORD", "Demo@12345\nX")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_LOCAL_PASSWORD", "Demo@12345")

  // The demo flag must stay scoped to the isolated loopback test database and
  // carry an explicit browser origin.
  @env.set_env_var("PGDATABASE", "other")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("PGDATABASE", "moonbridge_local")
  @env.set_env_var("PGHOST", "db.internal")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("PGHOST", "127.0.0.1")
  @env.set_env_var("MB_ORIGIN", "")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_ORIGIN", "http://127.0.0.1:3210")

  // Production must never accept the demo flag.
  @env.set_env_var("MB_MODE", "production")
  assert_eq(
    vault_test_error(() => local_demo_config_validate()),
    "LOCAL_DEMO_CONFIGURATION",
  )
  @env.set_env_var("MB_LOCAL_DEMO", "")
  ignore(local_demo_config_validate())
}

///|
test "runtime metadata build version fails closed" {
  let keys = ["MB_BUILD_VERSION", "MB_WORKER_ID"]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  ignore(runtime_metadata_validate())
  assert_eq(build_version(), "1.0.0")

  // Blank values keep the documented default instead of publishing an empty version.
  for blank in ["", "   "] {
    @env.set_env_var("MB_BUILD_VERSION", blank)
    ignore(runtime_metadata_validate())
    assert_eq(build_version(), "1.0.0")
  }
  for good in ["1.0.0", "2026.12.25-rc1", "build.123", "a".repeat(64)] {
    @env.set_env_var("MB_BUILD_VERSION", good)
    ignore(runtime_metadata_validate())
  }
  @env.set_env_var("MB_BUILD_VERSION", " 2.1.0 ")
  ignore(runtime_metadata_validate())
  assert_eq(build_version(), "2.1.0")

  // Oversized, whitespace-containing or non-visible metadata fails startup.
  for bad in [
    "a".repeat(65),
    "1.0 0",
    "1.0.0\nX",
    "1.0.0\u0007",
    "版本1",
  ] {
    @env.set_env_var("MB_BUILD_VERSION", bad)
    assert_eq(
      vault_test_error(() => runtime_metadata_validate()),
      "BUILD_VERSION_INVALID",
    )
  }
}

///|
test "worker instance id fails closed on malformed values" {
  let keys = ["MB_BUILD_VERSION", "MB_WORKER_ID"]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  ignore(runtime_metadata_validate())
  for blank in ["", "   "] {
    @env.set_env_var("MB_WORKER_ID", blank)
    ignore(runtime_metadata_validate())
  }
  for good in ["worker-1", "worker_a.b:42", "a".repeat(64)] {
    @env.set_env_var("MB_WORKER_ID", good)
    ignore(runtime_metadata_validate())
  }
  for bad in [
    "a".repeat(65),
    "worker 1",
    "worker-1\nX",
    "worker-\u0007",
    "工作器",
  ] {
    @env.set_env_var("MB_WORKER_ID", bad)
    assert_eq(
      vault_test_error(() => runtime_metadata_validate()),
      "WORKER_ID_INVALID",
    )
  }
}

///|
test "proxy shared secret startup validation fails closed" {
  let keys = ["MB_MODE", "MB_PROXY_SECRET", "MB_PROXY_SECRET_FILE"]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODE", "test")
  // Unconfigured proxy auth stays available for test fixtures.
  ignore(proxy_secret_validate())
  @env.set_env_var("MB_PROXY_SECRET", "s".repeat(32))
  ignore(proxy_secret_validate())
  // A configured secret that is too short, ambiguous or unreadable must stop
  // API startup instead of failing only after the proxy forwards traffic.
  @env.set_env_var("MB_PROXY_SECRET", "short")
  assert_eq(
    vault_test_error(() => proxy_secret_validate()),
    "PROXY_CONFIGURATION_REQUIRED",
  )
  @env.set_env_var("MB_PROXY_SECRET", "s".repeat(32))
  @env.set_env_var("MB_PROXY_SECRET_FILE", "unused-proxy-secret.txt")
  assert_eq(
    vault_test_error(() => proxy_secret_validate()),
    "PROXY_CONFIGURATION_REQUIRED",
  )
  @env.unset_env_var("MB_PROXY_SECRET_FILE")
  @env.set_env_var("MB_MODE", "production")
  @env.unset_env_var("MB_PROXY_SECRET")
  assert_eq(
    vault_test_error(() => proxy_secret_validate()),
    "PROXY_CONFIGURATION_REQUIRED",
  )
}

///|
test "listen address configuration fails closed" {
  let keys = ["MB_MODE", "MB_LISTEN"]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODE", "production")
  // Unset MB_LISTEN keeps the documented loopback default.
  assert_eq(listen_config_validate(), "127.0.0.1:8321")
  for good in ["127.0.0.1:8321", "0.0.0.0:8321", "[::]:8321", "[::1]:8321"] {
    @env.set_env_var("MB_LISTEN", good)
    assert_eq(listen_config_validate(), good)
  }
  // Hostnames, non-canonical addresses, invalid ports and trailing content
  // fail startup before `Addr::parse` runs inside the server constructor.
  for bad in [
    "",
    " ",
    "127.0.0.1",
    ":8321",
    "127.0.0.1:",
    "127.0.0.1:0",
    "127.0.0.1:70000",
    "127.0.0.1:08321",
    "127.0.0.1:abc",
    "localhost:8321",
    " 127.0.0.1:8321",
    "127.0.0.1:8321 ",
    "127.0.0.1:8321\n",
    "::1:8321",
    "127.0.0.1:8321/path",
  ] {
    @env.set_env_var("MB_LISTEN", bad)
    assert_eq(
      vault_test_error(() => { ignore(listen_config_validate()) }),
      "LISTEN_CONFIGURATION_INVALID",
    )
  }
  @env.set_env_var("MB_MODE", "test")
  @env.set_env_var("MB_LISTEN", "127.0.0.1:3210")
  assert_eq(listen_config_validate(), "127.0.0.1:3210")
  for nonLoopback in ["0.0.0.0:8321", "[::1]:8321"] {
    @env.set_env_var("MB_LISTEN", nonLoopback)
    assert_eq(
      vault_test_error(() => { ignore(listen_config_validate()) }),
      "TEST_LOOPBACK_ONLY",
    )
  }
}
