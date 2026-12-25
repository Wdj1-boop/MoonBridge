///|
fn vault_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn vault_test_restore(saved : Array[(String, String?)]) -> Unit {
  for entry in saved {
    let (key, value) = entry
    match value {
      Some(previous) => @env.set_env_var(key, previous)
      None => @env.unset_env_var(key)
    }
  }
}

///|
fn vault_test_save(keys : Array[String]) -> Array[(String, String?)] {
  keys.map(key => (key, @env.get_env_var(key)))
}

///|
test "vault configuration is disabled by default and fails closed" {
  let keys = [
    "MB_VAULT_ADDR",
    "MB_VAULT_TOKEN",
    "MB_VAULT_TOKEN_FILE",
    "MB_VAULT_MOUNT",
    "MB_VAULT_SECRET_PATH",
    "MB_VAULT_NAMESPACE",
    "MB_VAULT_TIMEOUT_SECONDS",
    "MB_MODE",
  ]
  let saved = vault_test_save(keys)
  for key in keys {
    @env.unset_env_var(key)
  }
  let disabled = vault_config()
  assert_eq(disabled.addr, "")
  assert_eq(disabled.token, "")
  assert_eq(disabled.timeout_ms, 0)

  let token = "hvs.test-token-1234567890abcdef"
  @env.set_env_var("MB_VAULT_ADDR", "  https://vault.example.test:8200/  ")
  @env.set_env_var("MB_VAULT_TOKEN", "  " + token + "  ")
  @env.set_env_var("MB_VAULT_MOUNT", "  ")
  @env.set_env_var("MB_VAULT_SECRET_PATH", "  moonbridge/prod  ")
  @env.set_env_var("MB_VAULT_NAMESPACE", "  team-a/prod  ")
  @env.set_env_var("MB_VAULT_TIMEOUT_SECONDS", " 10 ")
  let configured = vault_config()
  assert_eq(configured.addr, "https://vault.example.test:8200")
  assert_eq(configured.token, token)
  assert_eq(configured.mount, "secret")
  assert_eq(configured.path, "moonbridge/prod")
  assert_eq(configured.ns, "team-a/prod")
  assert_eq(configured.timeout_ms, 10000)

  for bad_addr in [
    "http://vault.example.test:8200",
    "https://127.0.0.1:8200",
    "https://localhost:8200",
    "https://169.254.169.254:8200",
    "https://user:pass@vault.example.test:8200",
    "https://vault.example.test:8200?x=1",
    "https://vault.example.test:8200#frag",
    "https://vault.example.test:8200/v1",
    "ftp://vault.example.test:8200",
  ] {
    @env.set_env_var("MB_VAULT_ADDR", bad_addr)
    assert_eq(
      vault_test_error(() => {
        ignore(vault_config())
      }),
      "VAULT_CONFIG_INVALID",
    )
  }

  @env.set_env_var("MB_VAULT_ADDR", "https://vault.example.test:8200")
  for bad_token in [
    "",
    "short",
    "with space hvs-test-token-1234567890",
    "line\nbreak-hvs-test-token-1234567890",
  ] {
    @env.set_env_var("MB_VAULT_TOKEN", bad_token)
    assert_eq(
      vault_test_error(() => {
        ignore(vault_config())
      }),
      "VAULT_CONFIG_INVALID",
    )
  }

  @env.set_env_var("MB_VAULT_TOKEN", token)
  for bad_mount in ["Secret", "sec ret", "secret/sub", "a".repeat(65)] {
    @env.set_env_var("MB_VAULT_MOUNT", bad_mount)
    assert_eq(
      vault_test_error(() => {
        ignore(vault_config())
      }),
      "VAULT_CONFIG_INVALID",
    )
  }

  @env.set_env_var("MB_VAULT_MOUNT", "kv")
  for bad_path in [
    "",
    "/moonbridge/prod",
    "moonbridge/prod/",
    "..",
    "moonbridge/../prod",
    "moonbridge//prod",
    "bad path",
    ".",
    "a".repeat(257),
  ] {
    @env.set_env_var("MB_VAULT_SECRET_PATH", bad_path)
    assert_eq(
      vault_test_error(() => {
        ignore(vault_config())
      }),
      "VAULT_CONFIG_INVALID",
    )
  }

  @env.set_env_var("MB_VAULT_SECRET_PATH", "moonbridge/prod")
  for bad_ns in ["/team", "team/", "a//b", "bad ns"] {
    @env.set_env_var("MB_VAULT_NAMESPACE", bad_ns)
    assert_eq(
      vault_test_error(() => {
        ignore(vault_config())
      }),
      "VAULT_CONFIG_INVALID",
    )
  }

  @env.set_env_var("MB_VAULT_NAMESPACE", "")
  for bad_timeout in ["", "0", "31", "abc", "-5"] {
    @env.set_env_var("MB_VAULT_TIMEOUT_SECONDS", bad_timeout)
    assert_eq(
      vault_test_error(() => {
        ignore(vault_config())
      }),
      "VAULT_CONFIG_INVALID",
    )
  }

  // Only test mode may use an explicit loopback http fixture.
  @env.set_env_var("MB_VAULT_TIMEOUT_SECONDS", "5")
  @env.set_env_var("MB_VAULT_ADDR", "http://127.0.0.1:8200")
  assert_eq(
    vault_test_error(() => {
      ignore(vault_config())
    }),
    "VAULT_CONFIG_INVALID",
  )
  @env.set_env_var("MB_MODE", "test")
  let localConfig = vault_config()
  assert_eq(localConfig.addr, "http://127.0.0.1:8200")
  for bad_local in [
    "http://127.0.0.1",
    "http://vault.example.test:8200",
    "http://10.0.0.5:8200",
  ] {
    @env.set_env_var("MB_VAULT_ADDR", bad_local)
    assert_eq(
      vault_test_error(() => {
        ignore(vault_config())
      }),
      "VAULT_CONFIG_INVALID",
    )
  }
  vault_test_restore(saved)
}

///|
test "vault secret names stay on the env_secret whitelist" {
  let names = vault_secret_env_names()
  assert_eq(names.length(), 12)
  assert_true(names.contains("MB_PROXY_SECRET"))
  assert_true(names.contains("MB_MODEL_CONFIG_KEY"))
  assert_false(names.contains("MB_MODE"))
  for name in names {
    assert_true(name.has_prefix("MB_"))
    assert_eq(
      names.filter(other => other == name).length(),
      1,
    )
    // Operational toggles must never be writable from vault secrets.
    assert_false(name == "MB_ORIGIN")
    assert_false(name == "MB_LISTEN")
    assert_false(name == "MB_WRITE_CONTRACT")
  }
}

///|
test "vault responses are validated before any secret is applied" {
  let ok : Json = {
    "data": {
      "data": {
        "MB_PROXY_SECRET": "proxy-secret-1234567890abcdef\n",
        "MB_MODEL_TOKEN": "model-token-1234567890",
        "MB_ORIGIN": "https://should-not-apply.example",
        "OTHER_SERVICE_KEY": "ignored",
      },
      "metadata": { "version": 7 },
    },
  }
  let set = vault_response_parse(ok.stringify())
  assert_eq(set.version, 7)
  assert_eq(set.entries.length(), 2)
  assert_eq(set.entries[0].0, "MB_MODEL_TOKEN")
  assert_eq(set.entries[1].0, "MB_PROXY_SECRET")
  assert_eq(set.entries[1].1, "proxy-secret-1234567890abcdef")

  let no_meta : Json = {
    "data": { "data": { "MB_MODEL_TOKEN": "model-token-1234567890" } },
  }
  let bare = vault_response_parse(no_meta.stringify())
  assert_eq(bare.version, 0)
  assert_eq(bare.entries.length(), 1)

  for bad in [
    "not json",
    "{}",
    "[1,2]",
    "{\"data\":[]}",
    "{\"data\":{\"data\":[]}}",
    "{\"data\":{\"data\":{}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":123}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"\"}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"\\n\\r\"}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"bad\\u0000value\"}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"x\"},\"metadata\":{}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"x\"},\"metadata\":{\"version\":0}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"x\"},\"metadata\":{\"version\":1.5}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"x\"},\"metadata\":{\"version\":\"7\"}}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"x\"},\"metadata\":[]}}",
    "{\"data\":{\"data\":{\"MB_MODEL_TOKEN\":\"x\"},\"metadata\":{\"version\":-1}}}",
  ] {
    assert_eq(
      vault_test_error(() => {
        ignore(vault_response_parse(bad))
      }),
      "VAULT_RESPONSE_INVALID",
    )
  }
  // Oversize responses fail before parsing.
  assert_eq(
    vault_test_error(() => {
      ignore(vault_response_parse("a".repeat(VAULT_RESPONSE_LIMIT + 1)))
    }),
    "VAULT_RESPONSE_INVALID",
  )
  // A single value above the 64 KiB secret bound fails closed.
  let big : Json = {
    "data": { "data": { "MB_MODEL_TOKEN": "x".repeat(65537) } },
  }
  assert_eq(
    vault_test_error(() => {
      ignore(vault_response_parse(big.stringify()))
    }),
    "VAULT_RESPONSE_INVALID",
  )
}

///|
test "vault applies whitelisted secrets only when explicitly unset" {
  let keys = [
    "MB_PROXY_SECRET",
    "MB_MODEL_TOKEN",
    "MB_EVENTS_TOKEN",
    "MB_EVENTS_TOKEN_FILE",
    "MB_ORIGIN",
    "MB_REMOTE_WORKER_TOKEN",
  ]
  let saved = vault_test_save(keys)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODEL_TOKEN", "explicit-env-token-value")
  @env.set_env_var("MB_EVENTS_TOKEN_FILE", "/run/secrets/events-token")
  let document : Json = {
    "data": {
      "data": {
        "MB_PROXY_SECRET": "proxy-secret-1234567890abcdef\n",
        "MB_MODEL_TOKEN": "vault-model-token-value",
        "MB_EVENTS_TOKEN": "vault-events-token-value",
        "MB_ORIGIN": "https://should-not-apply.example",
      },
      "metadata": { "version": 3 },
    },
  }
  let set = vault_response_parse(document.stringify())
  let summary = vault_apply_secrets(set)
  assert_eq(n(summary, "applied"), 1)
  assert_eq(n(summary, "skipped"), 2)
  assert_eq(n(summary, "version"), 3)
  assert_eq(
    @env.get_env_var("MB_PROXY_SECRET").unwrap_or(""),
    "proxy-secret-1234567890abcdef",
  )
  // Explicit env and secret file configuration always win over Vault.
  assert_eq(
    @env.get_env_var("MB_MODEL_TOKEN").unwrap_or(""),
    "explicit-env-token-value",
  )
  assert_eq(@env.get_env_var("MB_EVENTS_TOKEN").unwrap_or(""), "")
  // Non-whitelisted keys are never written into the process environment.
  assert_eq(@env.get_env_var("MB_ORIGIN").unwrap_or(""), "")
  assert_eq(@env.get_env_var("MB_REMOTE_WORKER_TOKEN").unwrap_or(""), "")
  vault_test_restore(saved)
}

///|
async test "vault bootstrap reads KV v2 through the pinned transport and fails closed" {
  let keys = [
    "MB_MODE",
    "MB_VAULT_ADDR",
    "MB_VAULT_TOKEN",
    "MB_VAULT_TOKEN_FILE",
    "MB_VAULT_MOUNT",
    "MB_VAULT_SECRET_PATH",
    "MB_VAULT_NAMESPACE",
    "MB_VAULT_TIMEOUT_SECONDS",
    "MB_PROXY_SECRET",
    "MB_MODEL_TOKEN",
    "MB_ORIGIN",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  @env.set_env_var("MB_MODE", "test")
  @env.unset_env_var("MB_VAULT_TOKEN_FILE")
  @env.unset_env_var("MB_VAULT_MOUNT")
  @env.unset_env_var("MB_VAULT_TIMEOUT_SECONDS")
  @env.unset_env_var("MB_PROXY_SECRET")
  @env.unset_env_var("MB_MODEL_TOKEN")
  @env.unset_env_var("MB_ORIGIN")
  let paths : Array[String] = [""]
  let tokens : Array[String] = [""]
  let namespaces : Array[String] = [""]
  let statuses : Array[Int32] = [200]
  let bodies : Array[String] = [""]
  let document : Json = {
    "data": {
      "data": {
        "MB_PROXY_SECRET": "proxy-secret-1234567890abcdef\r\n",
        "MB_MODEL_TOKEN": "model-token-1234567890",
        "MB_ORIGIN": "https://should-not-apply.example",
      },
      "metadata": { "version": 9 },
    },
  }
  bodies[0] = document.stringify()
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever(async fn(request, conn) {
        paths[0] = request.path
        tokens[0] = header(request, "X-Vault-Token")
        namespaces[0] = header(request, "X-Vault-Namespace")
        let status = statuses[0]
        conn.send_response(status, if status < 400 { "OK" } else { "Error" })
        conn.text.write(bodies[0])
      })
    })
    let port = server.local_addr().port
    @env.set_env_var("MB_VAULT_ADDR", "http://127.0.0.1:\{port}")
    @env.set_env_var("MB_VAULT_TOKEN", "hvs.test-token-1234567890abcdef")
    @env.set_env_var("MB_VAULT_SECRET_PATH", "moonbridge/prod")
    @env.set_env_var("MB_VAULT_NAMESPACE", "team-a/prod")

    vault_load_secrets()
    assert_eq(paths[0], "/v1/secret/data/moonbridge/prod")
    assert_eq(tokens[0], "hvs.test-token-1234567890abcdef")
    assert_eq(namespaces[0], "team-a/prod")
    assert_eq(
      @env.get_env_var("MB_PROXY_SECRET").unwrap_or(""),
      "proxy-secret-1234567890abcdef",
    )
    assert_eq(
      @env.get_env_var("MB_MODEL_TOKEN").unwrap_or(""),
      "model-token-1234567890",
    )
    assert_eq(@env.get_env_var("MB_ORIGIN").unwrap_or(""), "")

    // Explicit environment configuration (and values already applied by the
    // bootstrap) are never overwritten on a later call.
    @env.set_env_var("MB_MODEL_TOKEN", "explicit-model-token")
    let updated : Json = {
      "data": {
        "data": {
          "MB_PROXY_SECRET": "rotated-proxy-secret-1234567890",
          "MB_MODEL_TOKEN": "vault-model-token-should-not-apply",
        },
        "metadata": { "version": 10 },
      },
    }
    bodies[0] = updated.stringify()
    vault_load_secrets()
    assert_eq(
      @env.get_env_var("MB_MODEL_TOKEN").unwrap_or(""),
      "explicit-model-token",
    )
    assert_eq(
      @env.get_env_var("MB_PROXY_SECRET").unwrap_or(""),
      "proxy-secret-1234567890abcdef",
    )

    // Upstream failures and malformed payloads abort startup without applying
    // any value from the failed response.
    bodies[0] = document.stringify()
    statuses[0] = 403
    let forbidden = try {
      vault_load_secrets()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(forbidden, "VAULT_UNAVAILABLE")
    statuses[0] = 200
    bodies[0] = "{not json"
    let malformed = try {
      vault_load_secrets()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(malformed, "VAULT_RESPONSE_INVALID")
    assert_eq(
      @env.get_env_var("MB_PROXY_SECRET").unwrap_or(""),
      "proxy-secret-1234567890abcdef",
    )
    let partial : Json = {
      "data": {
        "data": {
          "MB_PROXY_SECRET": "partial-secret-should-not-apply",
          "MB_MODEL_TOKEN": 42,
        },
      },
    }
    bodies[0] = partial.stringify()
    let rejected = try {
      vault_load_secrets()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(rejected, "VAULT_RESPONSE_INVALID")
    assert_eq(
      @env.get_env_var("MB_PROXY_SECRET").unwrap_or(""),
      "proxy-secret-1234567890abcdef",
    )
  })
}

///|
async test "partial Vault KV configuration without address fails closed" {
  let keys = [
    "MB_MODE",
    "MB_VAULT_ADDR",
    "MB_VAULT_TOKEN",
    "MB_VAULT_TOKEN_FILE",
    "MB_VAULT_MOUNT",
    "MB_VAULT_SECRET_PATH",
    "MB_VAULT_NAMESPACE",
    "MB_VAULT_TIMEOUT_SECONDS",
    "MB_VAULT_TRANSIT_KEY",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODE", "test")
  vault_load_secrets()
  assert_eq(vault_config().addr, "")

  let cases = [
    ("MB_VAULT_TOKEN", "hvs.test-token-1234567890abcdef"),
    ("MB_VAULT_TOKEN_FILE", "/run/secrets/vault-token"),
    ("MB_VAULT_SECRET_PATH", "moonbridge/prod"),
    ("MB_VAULT_NAMESPACE", "team-a/prod"),
    ("MB_VAULT_MOUNT", "kv"),
    ("MB_VAULT_TIMEOUT_SECONDS", "10"),
    ("MB_VAULT_TIMEOUT_SECONDS", "invalid"),
  ]
  for entry in cases {
    let (key, value) = entry
    @env.set_env_var(key, value)
    assert_eq(
      vault_test_error(() => {
        ignore(vault_config())
      }),
      "VAULT_CONFIG_INVALID",
    )
    let startup = try {
      vault_load_secrets()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(startup, "VAULT_CONFIG_INVALID")
    @env.unset_env_var(key)
  }

  // The template defaults remain valid while Vault is disabled.
  @env.set_env_var("MB_VAULT_MOUNT", "secret")
  @env.set_env_var("MB_VAULT_TIMEOUT_SECONDS", "5")
  vault_load_secrets()
  assert_eq(vault_config().addr, "")
}
