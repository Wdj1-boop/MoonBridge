///|
test "environment model configuration fails closed at startup" {
  let keys = [
    "MB_MODE",
    "MB_MODEL_ENABLED",
    "MB_MODEL_URL",
    "MB_MODEL_NAME",
    "MB_MODEL_TOKEN",
    "MB_MODEL_TOKEN_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODE", "test")

  // Disabled or unset keeps the environment fallback off.
  model_env_validate()
  @env.set_env_var("MB_MODEL_ENABLED", "false")
  model_env_validate()

  // Only the documented boolean spellings are accepted.
  for badFlag in ["yes", "1", "TRUE", "on"] {
    @env.set_env_var("MB_MODEL_ENABLED", badFlag)
    assert_eq(
      vault_test_error(() => model_env_validate()),
      "MODEL_CONFIGURATION",
    )
  }
  @env.set_env_var("MB_MODEL_ENABLED", "true")

  // Enabling requires a complete configuration instead of failing per request.
  assert_eq(vault_test_error(() => model_env_validate()), "MODEL_CONFIGURATION")

  // Loopback Ollama works without a bearer token.
  @env.set_env_var("MB_MODEL_URL", "http://127.0.0.1:11434/v1")
  @env.set_env_var("MB_MODEL_NAME", "llama3.2")
  model_env_validate()

  let token = "0123456789abcdefghijklmnop"
  @env.set_env_var("MB_MODEL_URL", "https://models.example.test/v1/chat/completions")
  @env.set_env_var("MB_MODEL_NAME", "remote-model")
  @env.set_env_var("MB_MODEL_TOKEN", token)
  model_env_validate()

  // Remote endpoints need HTTPS public hosts; loopback, private, userinfo and
  // query/fragment URLs are rejected with the same policy as runtime calls.
  for badUrl in [
    "",
    "   ",
    "http://models.example.test/v1",
    "https://127.0.0.1/v1",
    "https://localhost/v1",
    "https://169.254.169.254/v1",
    "https://user:pass@models.example.test/v1",
    "https://models.example.test/v1?x=1",
    "https://models.example.test/v1#frag",
    "http://192.168.1.5:11434/v1",
  ] {
    @env.set_env_var("MB_MODEL_URL", badUrl)
    assert_eq(
      vault_test_error(() => model_env_validate()),
      "MODEL_CONFIGURATION",
    )
  }
  @env.set_env_var("MB_MODEL_URL", "https://models.example.test/v1/chat/completions")

  // Default model names must be visible, bounded and control free.
  for badName in ["", "   ", "a".repeat(191), "bad\nname", "bad\rname"] {
    @env.set_env_var("MB_MODEL_NAME", badName)
    assert_eq(
      vault_test_error(() => model_env_validate()),
      "MODEL_CONFIGURATION",
    )
  }
  @env.set_env_var("MB_MODEL_NAME", "remote-model")

  // Remote API keys must be printable ASCII without whitespace and long enough.
  for badToken in ["", "short", "a".repeat(23), "bad token with spaces", "line\nbreak-token-1234567890", "a".repeat(4097)] {
    @env.set_env_var("MB_MODEL_TOKEN", badToken)
    assert_eq(
      vault_test_error(() => model_env_validate()),
      "MODEL_CONFIGURATION",
    )
  }
  @env.set_env_var("MB_MODEL_TOKEN", token)

  // Loopback Ollama accepts an empty token but still rejects malformed ones.
  @env.set_env_var("MB_MODEL_URL", "http://127.0.0.1:11434/v1")
  @env.set_env_var("MB_MODEL_TOKEN", "")
  model_env_validate()
  @env.set_env_var("MB_MODEL_TOKEN", "bad token with spaces")
  assert_eq(
    vault_test_error(() => model_env_validate()),
    "MODEL_CONFIGURATION",
  )

  // `/api/v1/me` reads the token source even while disabled, so a conflict or
  // unreadable secret file must stop startup rather than every request.
  @env.set_env_var("MB_MODEL_ENABLED", "false")
  @env.set_env_var("MB_MODEL_TOKEN", token)
  @env.set_env_var("MB_MODEL_TOKEN_FILE", "unused-model-token.txt")
  assert_eq(
    vault_test_error(() => model_env_validate()),
    "MODEL_CONFIGURATION",
  )
  @env.unset_env_var("MB_MODEL_TOKEN")
  assert_eq(
    vault_test_error(() => model_env_validate()),
    "MODEL_CONFIGURATION",
  )
  @env.unset_env_var("MB_MODEL_TOKEN_FILE")
  model_env_validate()
}
