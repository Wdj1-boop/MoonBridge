///|
test "write contract flag accepts only manual and verified" {
  let keys = ["MB_WRITE_CONTRACT"]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  @env.unset_env_var("MB_WRITE_CONTRACT")

  // Unset and blank stay on the documented manual default.
  assert_eq(write_contract(), "manual")
  assert_false(write_contract_verified())
  @env.set_env_var("MB_WRITE_CONTRACT", "   ")
  assert_eq(write_contract(), "manual")
  assert_false(write_contract_verified())

  // Both documented values parse, tolerating surrounding whitespace.
  @env.set_env_var("MB_WRITE_CONTRACT", "manual")
  assert_eq(write_contract(), "manual")
  assert_false(write_contract_verified())
  @env.set_env_var("MB_WRITE_CONTRACT", "verified")
  assert_eq(write_contract(), "verified")
  assert_true(write_contract_verified())
  @env.set_env_var("MB_WRITE_CONTRACT", "  verified  ")
  assert_true(write_contract_verified())

  // A typo or another spelling fails closed instead of downgrading to manual.
  for bad in ["verifed", "VERIFIED", "Verified", "true", "1", "verified-contract"] {
    @env.set_env_var("MB_WRITE_CONTRACT", bad)
    assert_eq(
      vault_test_error(() => ignore(write_contract())),
      "WRITE_CONTRACT_INVALID",
    )
    assert_eq(
      vault_test_error(() => ignore(write_contract_verified())),
      "WRITE_CONTRACT_INVALID",
    )
  }
}

///|
test "http log flag accepts only true and false" {
  let keys = ["MB_HTTP_LOG"]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  @env.unset_env_var("MB_HTTP_LOG")

  assert_false(http_log_enabled())
  @env.set_env_var("MB_HTTP_LOG", "")
  assert_false(http_log_enabled())
  @env.set_env_var("MB_HTTP_LOG", "false")
  assert_false(http_log_enabled())
  @env.set_env_var("MB_HTTP_LOG", " true ")
  assert_true(http_log_enabled())

  // Unknown spellings must stop startup instead of silently logging nothing.
  for bad in ["yes", "1", "TRUE", "on", "t"] {
    @env.set_env_var("MB_HTTP_LOG", bad)
    assert_eq(
      vault_test_error(() => ignore(http_log_enabled())),
      "HTTP_LOG_INVALID",
    )
  }
}
