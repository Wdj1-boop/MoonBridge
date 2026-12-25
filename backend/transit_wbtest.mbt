///|
test "transit configuration and wrapped key formats fail closed" {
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
    "MB_VAULT_TRANSIT_MOUNT",
    "MB_MODEL_CONFIG_KEY_WRAPPED",
    "MB_MODEL_CONFIG_KEY_WRAPPED_FILE",
    "MB_MODEL_CONFIG_KEY",
    "MB_MODEL_CONFIG_KEY_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  let disabled = transit_config()
  assert_eq(disabled.addr, "")
  assert_eq(disabled.key, "")
  assert_eq(disabled.timeout_ms, 0)

  // Ciphertext version parsing accepts only bounded `vault:vN:<base64>`.
  assert_eq(transit_ciphertext_version("vault:v1:AAAA"), Some(1))
  assert_eq(transit_ciphertext_version("vault:v12:ab+/=="), Some(12))
  assert_eq(transit_ciphertext_version("vault:v999999999:abc"), Some(999999999))
  for bad in [
    "",
    "vault:v1:",
    "vault:v0:abc",
    "vault:v:abc",
    "vault:1:abc",
    "v1:abc",
    "vault:v1:ab cd",
    "vault:v1:abc\n",
    "vault:v1:abc$",
    "vault:v1234567890:abc",
  ] {
    assert_eq(transit_ciphertext_version(bad), None)
  }
  assert_eq(
    transit_ciphertext_version("vault:v1:" + "a".repeat(9000)),
    None,
  )
  assert_eq(transit_ciphertext_version("x".repeat(9000)), None)

  // Unwrapped credential keys are bounded printable ASCII.
  assert_true(credential_key_valid("a".repeat(32)))
  assert_true(credential_key_valid("a".repeat(128)))
  assert_true(credential_key_valid("Abc+/=_-0123456789abcdefghijklmn"))
  assert_false(credential_key_valid("a".repeat(31)))
  assert_false(credential_key_valid("a".repeat(129)))
  assert_false(credential_key_valid("a".repeat(16) + " " + "a".repeat(15)))
  assert_false(credential_key_valid("a".repeat(16) + "\u0000" + "a".repeat(16)))
  assert_false(credential_key_valid("a".repeat(16) + "\n" + "a".repeat(16)))
  assert_false(credential_key_valid("é".repeat(32)))

  // Key name, mount and connection settings are validated fail-closed.
  @env.set_env_var("MB_VAULT_ADDR", "https://vault.example.test:8200")
  @env.set_env_var("MB_VAULT_TOKEN", "hvs.test-token-1234567890abcdef")
  @env.set_env_var("MB_VAULT_NAMESPACE", "team-a/prod")
  @env.set_env_var("MB_VAULT_TIMEOUT_SECONDS", "10")
  for bad_key in [
    "bad key",
    "a/b",
    "key?",
    ".",
    "..",
    "a".repeat(65),
    "un safe",
  ] {
    @env.set_env_var("MB_VAULT_TRANSIT_KEY", bad_key)
    assert_eq(
      vault_test_error(() => {
        ignore(transit_config())
      }),
      "KMS_CONFIG_INVALID",
    )
  }
  @env.set_env_var("MB_VAULT_TRANSIT_KEY", "moonbridge-prod_1.v2")
  let configured = transit_config()
  assert_eq(configured.addr, "https://vault.example.test:8200")
  assert_eq(configured.token, "hvs.test-token-1234567890abcdef")
  assert_eq(configured.ns, "team-a/prod")
  assert_eq(configured.mount, "transit")
  assert_eq(configured.key, "moonbridge-prod_1.v2")
  assert_eq(configured.timeout_ms, 10000)

  @env.set_env_var("MB_VAULT_TRANSIT_MOUNT", "kv/transit")
  assert_eq(
    vault_test_error(() => {
      ignore(transit_config())
    }),
    "KMS_CONFIG_INVALID",
  )
  @env.set_env_var("MB_VAULT_TRANSIT_MOUNT", "Transit")
  assert_eq(
    vault_test_error(() => {
      ignore(transit_config())
    }),
    "KMS_CONFIG_INVALID",
  )
  @env.set_env_var("MB_VAULT_TRANSIT_MOUNT", "kv-transit_1")
  assert_eq(transit_config().mount, "kv-transit_1")

  // Missing Vault address with a configured Transit key stays invalid, while
  // malformed shared Vault settings keep the shared config error code.
  @env.unset_env_var("MB_VAULT_ADDR")
  assert_eq(
    vault_test_error(() => {
      ignore(transit_config())
    }),
    "KMS_CONFIG_INVALID",
  )
  @env.set_env_var("MB_VAULT_ADDR", "http://vault.example.test:8200")
  assert_eq(
    vault_test_error(() => {
      ignore(transit_config())
    }),
    "VAULT_CONFIG_INVALID",
  )
}

///|
async test "credential key bootstrap unwraps through Vault Transit and fails closed" {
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
    "MB_VAULT_TRANSIT_MOUNT",
    "MB_MODEL_CONFIG_KEY_WRAPPED",
    "MB_MODEL_CONFIG_KEY_WRAPPED_FILE",
    "MB_MODEL_CONFIG_KEY",
    "MB_MODEL_CONFIG_KEY_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  let paths : Array[String] = [""]
  let tokens : Array[String] = [""]
  let namespaces : Array[String] = [""]
  let bodies : Array[String] = [""]
  let statuses : Array[Int32] = [200]
  let responses : Array[String] = [""]
  let requests : Array[Int32] = [0]
  let wrapped = "vault:v1:d3JhcHBlZC1rZXktY2lwaGVydGV4dA=="
  let dek = "abcdefghijklmnopqrstuvwxyz0123456789ABCD"
  let plaintextB64 = @base64.encode(@utf8.encode(dek))
  let decryptResponse : Json = { "data": { "plaintext": plaintextB64 } }
  responses[0] = decryptResponse.stringify()
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever(async fn(request, conn) {
        let body = StringBuilder()
        while conn.text.read() is Some(chunk) {
          body.write_string(chunk)
        }
        requests[0] += 1
        paths[0] = request.path
        tokens[0] = header(request, "X-Vault-Token")
        namespaces[0] = header(request, "X-Vault-Namespace")
        bodies[0] = body.to_string()
        let status = statuses[0]
        conn.send_response(status, if status < 400 { "OK" } else { "Error" })
        conn.text.write(responses[0])
      })
    })
    let port = server.local_addr().port
    @env.set_env_var("MB_MODE", "test")
    @env.set_env_var("MB_VAULT_ADDR", "http://127.0.0.1:\{port}")
    @env.set_env_var("MB_VAULT_TOKEN", "hvs.test-token-1234567890abcdef")
    @env.set_env_var("MB_VAULT_NAMESPACE", "team-a/prod")
    @env.set_env_var("MB_VAULT_TRANSIT_MOUNT", "kv-transit")
    @env.set_env_var("MB_VAULT_TRANSIT_KEY", "moonbridge")
    @env.set_env_var("MB_MODEL_CONFIG_KEY_WRAPPED", wrapped)

    // Transit-only startup skips the KV v2 bootstrap even without a secret path.
    vault_load_secrets()
    assert_eq(requests[0], 0)
    credential_key_load()
    assert_eq(requests[0], 1)
    assert_eq(paths[0], "/v1/kv-transit/decrypt/moonbridge")
    assert_eq(tokens[0], "hvs.test-token-1234567890abcdef")
    assert_eq(namespaces[0], "team-a/prod")
    assert_true(bodies[0].contains("\"ciphertext\""))
    assert_true(bodies[0].contains(wrapped))
    assert_eq(
      @env.get_env_var("MB_MODEL_CONFIG_KEY").unwrap_or(""),
      dek,
    )

    // Explicit key configuration conflicts with a wrapped key.
    @env.set_env_var("MB_MODEL_CONFIG_KEY", "explicit-key-1234567890abcdefghijkl")
    let conflict = try {
      credential_key_load()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(conflict, "KMS_CONFIG_INVALID")
    assert_eq(
      @env.get_env_var("MB_MODEL_CONFIG_KEY").unwrap_or(""),
      "explicit-key-1234567890abcdefghijkl",
    )
    @env.unset_env_var("MB_MODEL_CONFIG_KEY")

    // Upstream errors and malformed responses never apply a partial key.
    statuses[0] = 403
    let forbidden = try {
      credential_key_load()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(forbidden, "KMS_UNAVAILABLE")
    assert_eq(@env.get_env_var("MB_MODEL_CONFIG_KEY"), None)

    statuses[0] = 200
    let shortKey = "short"
    let spacedKey = "abcdefghijklmnopqrstuvwxyz abcdef"
    let nulKey = "abcdefghijklmnopqrstuvwxyz\u0000abcdef"
    for bad_response in [
      "{not json",
      "{}",
      "{\"data\":[]}",
      "{\"data\":{}}",
      "{\"data\":{\"plaintext\":123}}",
      "{\"data\":{\"plaintext\":\"!!!\"}}",
      "{\"data\":{\"plaintext\":" +
      @base64.encode(@utf8.encode(shortKey)) +
      "}}",
      "{\"data\":{\"plaintext\":\"" +
      @base64.encode(@utf8.encode(spacedKey)) +
      "\"}}",
      "{\"data\":{\"plaintext\":\"" +
      @base64.encode(@utf8.encode(nulKey)) +
      "\"}}",
      "a".repeat(TRANSIT_RESPONSE_LIMIT + 1),
    ] {
      responses[0] = bad_response
      let malformed = try {
        credential_key_load()
        "OK"
      } catch {
        Reject(_, code) => code
        _ => "OTHER"
      }
      assert_eq(malformed, "KMS_RESPONSE_INVALID")
      assert_eq(@env.get_env_var("MB_MODEL_CONFIG_KEY"), None)
    }

    // Malformed wrapped ciphertext is rejected before any HTTP request.
    responses[0] = decryptResponse.stringify()
    let beforeInvalid = requests[0]
    @env.set_env_var("MB_MODEL_CONFIG_KEY_WRAPPED", "not-a-ciphertext")
    let badWrapped = try {
      credential_key_load()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(badWrapped, "KMS_CONFIG_INVALID")
    assert_eq(requests[0], beforeInvalid)
    @env.set_env_var("MB_MODEL_CONFIG_KEY_WRAPPED", "")

    let missingWrapped = try {
      credential_key_load()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(missingWrapped, "KMS_CONFIG_INVALID")
    assert_eq(requests[0], beforeInvalid)

    // Without a KV secret path or a Transit key, Vault bootstrap still fails
    // closed instead of silently doing nothing.
    @env.unset_env_var("MB_VAULT_TRANSIT_KEY")
    @env.unset_env_var("MB_MODEL_CONFIG_KEY_WRAPPED")
    let missingPath = try {
      vault_load_secrets()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(missingPath, "VAULT_CONFIG_INVALID")

    // Disabled configuration is a no-op and never touches an existing key.
    @env.unset_env_var("MB_VAULT_TRANSIT_MOUNT")
    @env.set_env_var("MB_MODEL_CONFIG_KEY", "existing-key-1234567890abcdefghij")
    credential_key_load()
    assert_eq(
      @env.get_env_var("MB_MODEL_CONFIG_KEY").unwrap_or(""),
      "existing-key-1234567890abcdefghij",
    )
    @env.set_env_var("MB_MODEL_CONFIG_KEY_WRAPPED", wrapped)
    let orphanWrapped = try {
      credential_key_load()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(orphanWrapped, "KMS_CONFIG_INVALID")
    @env.unset_env_var("MB_MODEL_CONFIG_KEY")
    @env.set_env_var("MB_VAULT_TRANSIT_KEY", "moonbridge")
    @env.set_env_var("MB_VAULT_TRANSIT_MOUNT", "kv-transit")

    // Rewrap returns only the new ciphertext and version metadata.
    let rewrapped = "vault:v9:cmV3cmFwcGVkLWNpcGhlcnRleHQ="
    let rewrapResponse : Json = { "data": { "ciphertext": rewrapped } }
    responses[0] = rewrapResponse.stringify()
    let summary = credential_key_rewrap_result()
    assert_eq(paths[0], "/v1/kv-transit/rewrap/moonbridge")
    assert_eq(s(summary, "ciphertext"), rewrapped)
    assert_eq(n(summary, "fromVersion"), 1)
    assert_eq(n(summary, "toVersion"), 9)
    assert_true(bodies[0].contains(wrapped))

    let badRewrapResponse : Json = {
      "data": { "ciphertext": "not-a-ciphertext" },
    }
    responses[0] = badRewrapResponse.stringify()
    let badRewrap = try {
      ignore(credential_key_rewrap_result())
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(badRewrap, "KMS_RESPONSE_INVALID")

    statuses[0] = 500
    let rewrapDown = try {
      ignore(credential_key_rewrap_result())
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(rewrapDown, "KMS_UNAVAILABLE")

    @env.unset_env_var("MB_VAULT_TRANSIT_KEY")
    let rewrapDisabled = try {
      ignore(credential_key_rewrap_result())
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(rewrapDisabled, "KMS_CONFIG_INVALID")
  })
}

///|
async test "explicit credential key is validated at startup" {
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
    "MB_VAULT_TRANSIT_MOUNT",
    "MB_MODEL_CONFIG_KEY_WRAPPED",
    "MB_MODEL_CONFIG_KEY_WRAPPED_FILE",
    "MB_MODEL_CONFIG_KEY",
    "MB_MODEL_CONFIG_KEY_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }

  // Disabled key configuration stays a no-op in non-production test setups.
  @env.set_env_var("MB_MODE", "test")
  credential_key_load()

  // Production requires a sufficiently strong key at startup.
  @env.set_env_var("MB_MODE", "production")
  let missing = try {
    credential_key_load()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(missing, "MODEL_CONFIG_KEY_REQUIRED")

  // A configured key with invalid length, whitespace, control bytes or
  // non-ASCII characters fails closed in every mode.
  @env.set_env_var("MB_MODE", "test")
  for bad in [
    "short",
    "a".repeat(31),
    "a".repeat(129),
    "a".repeat(16) + " " + "a".repeat(15),
    "a".repeat(16) + "\n" + "a".repeat(16),
    "é".repeat(32),
  ] {
    @env.set_env_var("MB_MODEL_CONFIG_KEY", bad)
    let code = try {
      credential_key_load()
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(code, "MODEL_CONFIG_KEY_REQUIRED")
  }

  // The bounded printable ASCII key is accepted and remains unchanged.
  let valid = "a".repeat(32)
  @env.set_env_var("MB_MODEL_CONFIG_KEY", valid)
  credential_key_load()
  assert_eq(@env.get_env_var("MB_MODEL_CONFIG_KEY").unwrap_or(""), valid)
  assert_eq(model_config_key(), valid)

  // Runtime credential readers apply the same validation.
  @env.set_env_var("MB_MODEL_CONFIG_KEY", "short")
  let reader = try {
    ignore(model_config_key())
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(reader, "MODEL_CONFIG_KEY_REQUIRED")
  @env.set_env_var("MB_MODEL_CONFIG_KEY", valid)

  // Conflicting variable and file sources fail closed.
  @env.set_env_var("MB_MODEL_CONFIG_KEY_FILE", "unused-key-file.txt")
  let conflict = try {
    credential_key_load()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(conflict, "MODEL_CONFIG_KEY_REQUIRED")
  @env.unset_env_var("MB_MODEL_CONFIG_KEY_FILE")
}

///|
async test "stray transit mount fails closed without a transit key" {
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
    "MB_VAULT_TRANSIT_MOUNT",
    "MB_MODEL_CONFIG_KEY_WRAPPED",
    "MB_MODEL_CONFIG_KEY_WRAPPED_FILE",
    "MB_MODEL_CONFIG_KEY",
    "MB_MODEL_CONFIG_KEY_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODE", "test")
  // The template default and unset mount stay valid with Transit disabled.
  credential_key_load()
  @env.set_env_var("MB_VAULT_TRANSIT_MOUNT", "transit")
  credential_key_load()
  // A non-default mount without a Transit key is a partial configuration.
  @env.set_env_var("MB_VAULT_TRANSIT_MOUNT", "kv-transit")
  let code = try {
    credential_key_load()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(code, "KMS_CONFIG_INVALID")
}
