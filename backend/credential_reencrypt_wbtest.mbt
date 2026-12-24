///|
async test "credential rotation key pair validation fails closed" {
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
    "MB_MODEL_CONFIG_KEY_NEXT",
    "MB_MODEL_CONFIG_KEY_NEXT_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  let current = "a".repeat(32)
  let next = "b".repeat(32)

  assert_eq(
    vault_test_error(() => {
      ignore(credential_reencrypt_pair(current, ""))
    }),
    "CREDENTIAL_ROTATION_CONFIG_INVALID",
  )
  assert_eq(
    vault_test_error(() => {
      ignore(credential_reencrypt_pair("", next))
    }),
    "MODEL_CONFIG_KEY_REQUIRED",
  )
  assert_eq(
    vault_test_error(() => {
      ignore(credential_reencrypt_pair("a".repeat(31), next))
    }),
    "MODEL_CONFIG_KEY_REQUIRED",
  )
  assert_eq(
    vault_test_error(() => {
      ignore(credential_reencrypt_pair(current, "b".repeat(129)))
    }),
    "CREDENTIAL_ROTATION_CONFIG_INVALID",
  )
  assert_eq(
    vault_test_error(() => {
      ignore(credential_reencrypt_pair(current, current))
    }),
    "CREDENTIAL_ROTATION_CONFIG_INVALID",
  )
  let pair = credential_reencrypt_pair(current, next)
  assert_eq(pair.0, current)
  assert_eq(pair.1, next)

  // Runtime configuration accepts explicit keys and rejects ambiguous or
  // invalid values before touching the database.
  @env.set_env_var("MB_MODEL_CONFIG_KEY", current)
  @env.set_env_var("MB_MODEL_CONFIG_KEY_NEXT", next)
  let resolved = credential_reencrypt_keys()
  assert_eq(resolved.0, current)
  assert_eq(resolved.1, next)

  @env.set_env_var("MB_MODEL_CONFIG_KEY_NEXT", current)
  let same = try {
    ignore(credential_reencrypt_keys())
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(same, "CREDENTIAL_ROTATION_CONFIG_INVALID")

  @env.set_env_var("MB_MODEL_CONFIG_KEY_NEXT", next)
  @env.set_env_var("MB_MODEL_CONFIG_KEY_NEXT_FILE", "unused-next.txt")
  let conflict = try {
    ignore(credential_reencrypt_keys())
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(conflict, "CREDENTIAL_ROTATION_CONFIG_INVALID")
  @env.unset_env_var("MB_MODEL_CONFIG_KEY_NEXT_FILE")

  @env.set_env_var("MB_MODEL_CONFIG_KEY", current + " ")
  let untrimmed = try {
    ignore(credential_reencrypt_keys())
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(untrimmed, "MODEL_CONFIG_KEY_REQUIRED")
}
