test "worker erp connector configuration fails closed at startup" {
  let keys = [
    "MB_MODE",
    "MB_LOCAL_DEMO",
    "PGHOST",
    "PGDATABASE",
    "MB_WRITE_CONTRACT",
    "MB_ERP_ID",
    "MB_ERP_URL",
    "MB_ERP_READ_TOKEN",
    "MB_ERP_READ_TOKEN_FILE",
    "MB_ERP_WRITE_TOKEN",
    "MB_ERP_WRITE_TOKEN_FILE",
    "MB_ERP_LOOKUP_TOKEN",
    "MB_ERP_LOOKUP_TOKEN_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  let read = "erp-read-credential-1234567890abcdef"
  let write = "erp-write-credential-1234567890abcde"
  let lookup = "erp-lookup-credential-1234567890abcd"
  @env.set_env_var("MB_MODE", "test")
  @env.set_env_var("PGHOST", "127.0.0.1")
  @env.set_env_var("PGDATABASE", "moonbridge_local")
  @env.set_env_var("MB_LOCAL_DEMO", "1")
  @env.set_env_var("MB_ERP_ID", "local")
  // The isolated local demo keeps using the in-process ERP fixture without a
  // URL or external credentials, but still requires an instance id.
  ignore(erp_worker_config_validate())
  @env.unset_env_var("MB_ERP_ID")
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "ERP_NOT_CONFIGURED",
  )

  // Non-demo test and production modes require a valid connector URL.
  @env.unset_env_var("MB_LOCAL_DEMO")
  @env.unset_env_var("PGDATABASE")
  @env.set_env_var("MB_ERP_ID", "test")
  @env.set_env_var("MB_ERP_READ_TOKEN", read)
  for bad_url in [
    "",
    "not-a-url",
    "http://erp.example.test",
    "https://127.0.0.1",
    "https://erp.example.test?x=1",
    "https://user:pass@erp.example.test",
  ] {
    @env.set_env_var("MB_ERP_URL", bad_url)
    assert_eq(
      vault_test_error(() => erp_worker_config_validate()),
      "ERP_HTTPS_REQUIRED",
    )
  }
  @env.set_env_var("MB_ERP_URL", "http://127.0.0.1:9000/erp")
  // Whatever startup accepts must satisfy the runtime connector predicate.
  @env.set_env_var("MB_MODE", "production")
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "ERP_HTTPS_REQUIRED",
  )
  @env.set_env_var("MB_MODE", "test")
  ignore(erp_worker_config_validate())

  // The read token is mandatory outside local demo and its sources must not
  // be ambiguous.
  @env.unset_env_var("MB_ERP_READ_TOKEN")
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "ERP_NOT_CONFIGURED",
  )
  @env.set_env_var("MB_ERP_READ_TOKEN", "short")
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "ERP_NOT_CONFIGURED",
  )
  @env.set_env_var("MB_ERP_READ_TOKEN", read)
  @env.set_env_var("MB_ERP_READ_TOKEN_FILE", "unused-read.txt")
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "ERP_NOT_CONFIGURED",
  )
  @env.unset_env_var("MB_ERP_READ_TOKEN_FILE")

  // In manual mode configured write/lookup credentials are optional, but a
  // weak or ambiguous value must not wait until a later contract switch.
  @env.set_env_var("MB_WRITE_CONTRACT", "manual")
  ignore(erp_worker_config_validate())
  for key in ["MB_ERP_WRITE_TOKEN", "MB_ERP_LOOKUP_TOKEN"] {
    @env.set_env_var(key, "short")
    assert_eq(
      vault_test_error(() => erp_worker_config_validate()),
      "ERP_CONFIGURATION_INVALID",
    )
    @env.set_env_var(key, "")
    @env.set_env_var(key + "_FILE", "unused-token.txt")
    assert_eq(
      vault_test_error(() => erp_worker_config_validate()),
      "ERP_CONFIGURATION_INVALID",
    )
    @env.unset_env_var(key + "_FILE")
    @env.unset_env_var(key)
  }
  ignore(erp_worker_config_validate())

  // Verified contracts require all three credentials to be long enough and
  // distinct.
  @env.set_env_var("MB_WRITE_CONTRACT", "verified")
  @env.set_env_var("MB_ERP_WRITE_TOKEN", write)
  @env.set_env_var("MB_ERP_LOOKUP_TOKEN", lookup)
  ignore(erp_worker_config_validate())
  @env.unset_env_var("MB_ERP_WRITE_TOKEN")
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "SEPARATE_WRITE_KEYS_REQUIRED",
  )
  @env.set_env_var("MB_ERP_WRITE_TOKEN", read)
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "SEPARATE_WRITE_KEYS_REQUIRED",
  )
  @env.set_env_var("MB_ERP_WRITE_TOKEN", write)
  @env.unset_env_var("MB_ERP_LOOKUP_TOKEN")
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "SEPARATE_WRITE_KEYS_REQUIRED",
  )
  @env.set_env_var("MB_ERP_LOOKUP_TOKEN", lookup)
  @env.set_env_var("MB_ERP_WRITE_TOKEN", write)
  @env.set_env_var("MB_ERP_WRITE_TOKEN_FILE", "unused-write.txt")
  assert_eq(
    vault_test_error(() => erp_worker_config_validate()),
    "SEPARATE_WRITE_KEYS_REQUIRED",
  )
  @env.unset_env_var("MB_ERP_WRITE_TOKEN_FILE")
  ignore(erp_worker_config_validate())
}
