///|
fn secret_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn secret_test_repeat(text : String, times : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<times {
    sb.write_string(text)
  }
  sb.to_string()
}

///|
fn secret_test_save(keys : Array[String]) -> Array[(String, String?)] {
  keys.map(key => (key, @env.get_env_var(key)))
}

///|
fn secret_test_restore(saved : Array[(String, String?)]) -> Unit {
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}

///|
test "secret env values are returned unchanged and bounded" {
  let keys = ["MB_TEST_SECRET_A", "MB_TEST_SECRET_A_FILE"]
  let saved = secret_test_save(keys)
  for key in keys {
    @env.unset_env_var(key)
  }
  assert_eq(env_secret("MB_TEST_SECRET_A", "TEST_INVALID"), "")
  assert_eq(
    env_secret("MB_TEST_SECRET_A", "TEST_INVALID", fallback="fallback"),
    "fallback",
  )
  // Environment values keep their exact spelling; callers trim where needed.
  @env.set_env_var("MB_TEST_SECRET_A", "  raw-secret  ")
  assert_eq(env_secret("MB_TEST_SECRET_A", "TEST_INVALID"), "  raw-secret  ")
  // An empty environment variable is treated as not configured.
  @env.set_env_var("MB_TEST_SECRET_A", "")
  assert_eq(env_secret("MB_TEST_SECRET_A", "TEST_INVALID"), "")
  // Setting both the variable and its _FILE companion is ambiguous.
  @env.set_env_var("MB_TEST_SECRET_A", "direct")
  @env.set_env_var("MB_TEST_SECRET_A_FILE", "unused.txt")
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_A", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )
  @env.unset_env_var("MB_TEST_SECRET_A_FILE")
  @env.set_env_var("MB_TEST_SECRET_A", secret_test_repeat("a", 65536))
  assert_eq(env_secret("MB_TEST_SECRET_A", "TEST_INVALID").length(), 65536)
  @env.set_env_var("MB_TEST_SECRET_A", secret_test_repeat("a", 65537))
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_A", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )
  secret_test_restore(saved)
}

///|
test "secret conflicts fail closed before reading any file" {
  // File-backed cases run through @fs in the async test below; this guards the
  // conflict path before any file is read.
  let keys = ["MB_TEST_SECRET_C", "MB_TEST_SECRET_C_FILE"]
  let saved = secret_test_save(keys)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_TEST_SECRET_C", "direct")
  @env.set_env_var("MB_TEST_SECRET_C_FILE", "not-read-because-of-conflict")
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_C", "TEST_INVALID", fallback="x"))
    }),
    "TEST_INVALID",
  )
  secret_test_restore(saved)
}

///|
async test "secret files are read with bounded size and strict content" {
  let keys = ["MB_TEST_SECRET_B", "MB_TEST_SECRET_B_FILE"]
  let saved = secret_test_save(keys)
  for key in keys {
    @env.unset_env_var(key)
  }
  let dir = @fs.tmpdir(prefix="mb-secret-file-")
  let path = dir + "/secret.txt"
  @env.set_env_var("MB_TEST_SECRET_B_FILE", path)

  @fs.write_text(path, "file-secret\n")
  assert_eq(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"), "file-secret")
  @fs.write_text(path, "file-secret\r\n\r\n")
  assert_eq(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"), "file-secret")
  // Internal newlines and surrounding spaces are preserved; only trailing CR/LF
  // is stripped.
  @fs.write_text(path, "  line1\nline2  \n")
  assert_eq(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"), "  line1\nline2  ")

  // Missing or unreadable files fail closed.
  @env.set_env_var("MB_TEST_SECRET_B_FILE", dir + "/missing-secret.txt")
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )
  @env.set_env_var("MB_TEST_SECRET_B_FILE", path)

  // Empty files and files that only contain newlines are rejected.
  @fs.write_text(path, "")
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )
  @fs.write_text(path, "\r\n\n")
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )

  // Embedded NUL bytes and invalid UTF-8 fail closed.
  @fs.write_binary(path, Bytes::from_array([b'a', 0L.to_byte(), b'b']))
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )
  @fs.write_binary(path, Bytes::from_array([255L.to_byte(), 254L.to_byte()]))
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )

  // The 64 KiB file boundary is exact; one byte more fails closed.
  @fs.write_text(path, secret_test_repeat("a", 65536))
  assert_eq(env_secret("MB_TEST_SECRET_B", "TEST_INVALID").length(), 65536)
  @fs.write_text(path, secret_test_repeat("a", 65537))
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )

  // Both configured is ambiguous even when the file is valid.
  @fs.write_text(path, "file-secret\n")
  @env.set_env_var("MB_TEST_SECRET_B", "direct-secret")
  assert_eq(
    secret_test_error(() => {
      ignore(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"))
    }),
    "TEST_INVALID",
  )
  @env.unset_env_var("MB_TEST_SECRET_B")

  // Removing the file only matters when the _FILE variable is set.
  @env.unset_env_var("MB_TEST_SECRET_B_FILE")
  @env.set_env_var("MB_TEST_SECRET_B", "direct-secret")
  assert_eq(env_secret("MB_TEST_SECRET_B", "TEST_INVALID"), "direct-secret")

  secret_test_restore(saved)
  try {
    @fs.remove(dir, recursive=true)
  } catch {
    _ => ()
  }
}


