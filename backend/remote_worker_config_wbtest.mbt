///|
fn remote_worker_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn remote_worker_test_save(keys : Array[String]) -> Array[(String, String?)] {
  keys.map(key => (key, @env.get_env_var(key)))
}

///|
fn remote_worker_test_restore(saved : Array[(String, String?)]) -> Unit {
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}

///|
fn remote_worker_test_repeat(text : String, times : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<times {
    sb.write_string(text)
  }
  sb.to_string()
}

///|
test "remote worker endpoint config is validated at startup" {
  let keys = [
    "MB_REMOTE_WORKER_URL",
    "MB_REMOTE_WORKER_TOKEN",
    "MB_REMOTE_WORKER_TOKEN_FILE",
    "MB_MODE",
  ]
  let saved = remote_worker_test_save(keys)
  for key in keys {
    @env.unset_env_var(key)
  }
  // Both sides absent keeps remote scanning disabled without failing startup.
  let disabled = remote_worker_endpoint_config()
  assert_eq(disabled.url, "")
  assert_eq(disabled.token, "")
  let token = "remote-worker-token-1234567890abcdef"
  @env.set_env_var("MB_MODE", "production")
  @env.set_env_var("MB_REMOTE_WORKER_URL", "  https://worker.example.test/base  ")
  @env.set_env_var("MB_REMOTE_WORKER_TOKEN", token)
  let configured = remote_worker_endpoint_config()
  assert_eq(configured.url, "https://worker.example.test/base")
  assert_eq(configured.token, token)
  // Whatever startup accepts must satisfy the runtime request predicates.
  assert_true(
    remote_worker_url_valid(configured.url) &&
    remote_worker_token_valid(configured.token),
  )
  // Compose uses the internal http service name; test mode uses loopback.
  @env.set_env_var("MB_REMOTE_WORKER_URL", "http://remote-worker:3211")
  assert_eq(
    remote_worker_endpoint_config().url,
    "http://remote-worker:3211",
  )
  @env.set_env_var("MB_REMOTE_WORKER_URL", "http://127.0.0.1:3211")
  assert_eq(remote_worker_endpoint_config().url, "http://127.0.0.1:3211")
  // A token without an explicit URL keeps the documented loopback default.
  @env.unset_env_var("MB_REMOTE_WORKER_URL")
  let defaulted = remote_worker_endpoint_config()
  assert_eq(defaulted.url, "http://127.0.0.1:3211")
  assert_eq(defaulted.token, token)

  // A URL without a token is a partial configuration and fails closed.
  @env.unset_env_var("MB_REMOTE_WORKER_TOKEN")
  @env.set_env_var("MB_REMOTE_WORKER_URL", "https://worker.example.test")
  assert_eq(
    remote_worker_test_error(() => {
      ignore(remote_worker_endpoint_config())
    }),
    "REMOTE_WORKER_CONFIGURATION",
  )

  @env.set_env_var("MB_REMOTE_WORKER_TOKEN", token)
  for bad_url in [
    "http://evil.example.com:3211",
    "https://127.0.0.1",
    "https://169.254.169.254",
    "https://worker.example.test?x=1",
    "https://user:pass@worker.example.test",
    "ftp://worker.example.test",
    "not-a-url",
  ] {
    @env.set_env_var("MB_REMOTE_WORKER_URL", bad_url)
    assert_eq(
      remote_worker_test_error(() => {
        ignore(remote_worker_endpoint_config())
      }),
      "REMOTE_WORKER_CONFIGURATION",
    )
  }

  @env.set_env_var("MB_REMOTE_WORKER_URL", "https://worker.example.test")
  for bad_token in [
    "",
    "short",
    remote_worker_test_repeat("a", 31),
    "with space token-1234567890abcdef",
    "line\nbreak-token-1234567890abcdef",
    remote_worker_test_repeat("a", 513),
  ] {
    @env.set_env_var("MB_REMOTE_WORKER_TOKEN", bad_token)
    assert_eq(
      remote_worker_test_error(() => {
        ignore(remote_worker_endpoint_config())
      }),
      "REMOTE_WORKER_CONFIGURATION",
    )
  }

  // Both the variable and its secret file are ambiguous and fail closed.
  @env.set_env_var("MB_REMOTE_WORKER_TOKEN", token)
  @env.set_env_var("MB_REMOTE_WORKER_TOKEN_FILE", "/run/secrets/worker-token")
  assert_eq(
    remote_worker_test_error(() => {
      ignore(remote_worker_endpoint_config())
    }),
    "REMOTE_WORKER_CONFIGURATION",
  )
  remote_worker_test_restore(saved)
}

///|
async test "remote worker token file is supported" {
  let keys = [
    "MB_REMOTE_WORKER_URL",
    "MB_REMOTE_WORKER_TOKEN",
    "MB_REMOTE_WORKER_TOKEN_FILE",
    "MB_MODE",
  ]
  let saved = remote_worker_test_save(keys)
  for key in keys {
    @env.unset_env_var(key)
  }
  let dir = @fs.tmpdir(prefix="mb-remote-worker-config-")
  let path = dir + "/token.txt"
  let token = "remote-worker-token-1234567890abcdef"
  @fs.write_text(path, token + "\n")
  @env.set_env_var("MB_MODE", "production")
  @env.set_env_var("MB_REMOTE_WORKER_URL", "https://worker.example.test")
  @env.set_env_var("MB_REMOTE_WORKER_TOKEN_FILE", path)
  let configured = remote_worker_endpoint_config()
  assert_eq(configured.url, "https://worker.example.test")
  // env_secret strips the trailing newline from the mounted secret file.
  assert_eq(configured.token, token)
  remote_worker_test_restore(saved)
  try {
    @fs.remove(dir, recursive=true)
  } catch {
    _ => ()
  }
}
