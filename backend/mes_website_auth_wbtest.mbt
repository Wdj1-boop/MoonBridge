///|
test "MES website config inherits encrypted secrets and validates tenant" {
  let saved = vault_test_save(["MB_MODE"])
  defer vault_test_restore(saved)
  @env.set_env_var("MB_MODE", "test")
  let config = mes_website_parse_config(
    "{\"loginBaseUrl\":\"http://127.0.0.1:8080\",\"tenantId\":\"tenant-a\",\"username\":\"mes-user\"}",
    previousCredential="{\"password\":\"mes-password\"}",
  )
  assert_eq(config.loginBaseUrl, "http://127.0.0.1:8080")
  assert_eq(config.tenantId, "tenant-a")
  assert_eq(config.username, "mes-user")
  assert_eq(config.password, "mes-password")
  assert_eq(
    vault_test_error(() => ignore(mes_website_parse_config("{\"loginBaseUrl\":\"http://127.0.0.1:8080\",\"tenantId\":\"bad tenant\",\"username\":\"u\",\"password\":\"p\"}"))),
    "MES_WEBSITE_CONFIG_INVALID",
  )
}

///|
test "MES website JWT expiry and credential hash isolation" {
  let future = @env.now() / 1000UL + 120UL
  let payload = @base64.encode(@utf8.encode("{\"exp\":" + future.to_string() + "}"), url_safe=true)
  let token = "e30." + payload + ".test"
  assert_true(mes_website_expiry(token) > @env.now() + 60000)
  let left = @kernel.sha256_hex(@utf8.encode("old-config")[:])
  let right = @kernel.sha256_hex(@utf8.encode("new-config")[:])
  assert_true(left != right)
}

///|
test "MES website parses RSA SPKI public keys" {
  let pem = "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA1pbRZDnbAgw8oA1wdxT3\n54n+f9p0YSe8naEDI/3w2Ree947R+za+z3xyKtTXKrJPf2iqwFHtXNV3cVrqRD+T\nWIiCZE2Wlxag7Q9b52M9l0GqMNZx/DeRNVO2qB76F3NUHt6vOp3Cwk8LdT1Wtg4V\nSZyn1c9z7XP5HW0G33VNVC0DD86St8b/NmuBE32IuWxZ/2nGPgVDEAFBHQyXynED\nkZ37EqhyqqVPSR/8I/7uLW3p7zMZTtqUHsViMGYmSlKyCEc6wa767RKOCWXUV2km\nG80b8MtSwIFFOxL+fxcwRJIGw2LzncMR8c6akTqS2c5h7RHCZolEhYKqmw5QR/1M\nJwIDAQAB\n-----END PUBLIC KEY-----"
  let key = mes_rsa_public_key(pem)
  assert_eq(key.size, 256)
  assert_eq(key.n.bit_length(), 2048)
  assert_eq(key.e, @bigint.BigInt::from_int(65537))
}
