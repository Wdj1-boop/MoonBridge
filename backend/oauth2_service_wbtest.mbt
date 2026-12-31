///|
test "OAuth2 password config inherits saved secrets and preserves client auth" {
  let saved = vault_test_save(["MB_MODE"])
  defer vault_test_restore(saved)
  @env.set_env_var("MB_MODE", "test")
  let config = oauth2_parse_config(
    "{\"tokenUrl\":\"http://127.0.0.1:8080/uaa/oauth/token\",\"clientId\":\"mes-client\",\"username\":\"mes-user\"}",
    previousCredential="{\"clientSecret\":\"mes-secret\",\"password\":\"mes-password\",\"clientAuth\":\"body\",\"scope\":\"orders\"}",
  )
  assert_eq(config.tokenUrl, "http://127.0.0.1:8080/uaa/oauth/token")
  assert_eq(config.clientId, "mes-client")
  assert_eq(config.clientSecret, "mes-secret")
  assert_eq(config.username, "mes-user")
  assert_eq(config.password, "mes-password")
  assert_eq(config.clientAuth, "body")
  assert_eq(config.scope, "orders")
  let form = oauth2_form(config)
  assert_true(form.contains("grant_type=password"))
  assert_true(form.contains("client_secret=mes-secret"))
  assert_true(form.contains("scope=orders"))
}

///|
test "OAuth2 token response supports root, result and data envelopes" {
  assert_eq(oauth2_token_value({ "access_token": "root-token" }), "root-token")
  assert_eq(oauth2_token_value({ "result": { "accessToken": "nested-token" } }), "nested-token")
  assert_eq(oauth2_token_value({ "data": { "token": "data-token" } }), "data-token")
  assert_eq(oauth2_expires_in({ "result": { "expiresIn": 90 } }), 90)
  assert_eq(oauth2_expires_in({ "expires_in": "120" }), 120)
}

///|
test "OAuth2 config rejects missing credentials and invalid token URL" {
  assert_eq(
    vault_test_error(() => ignore(oauth2_parse_config("{\"tokenUrl\":\"http://127.0.0.1:8080/uaa/oauth/token\"}"))),
    "OAUTH2_CONFIG_INVALID",
  )
  assert_eq(
    vault_test_error(() => ignore(oauth2_parse_config("{\"tokenUrl\":\"https://user:pass@example.com/uaa/oauth/token\",\"clientId\":\"c\",\"username\":\"u\",\"password\":\"p\"}"))),
    "OAUTH2_CONFIG_INVALID",
  )
}

///|
test "OAuth2 token cache honors expiry and service configuration invalidation" {
  let fresh : Json = { "token": "cached-token", "expiresAt": Json::number((@env.now() + 120000UL).to_double()) }
  let cached = join(fresh, { "credentialHash": @kernel.sha256_hex(@utf8.encode("old-config")[:]) })
  oauth2_token_cache["oauth-cache-test"] = cached
  assert_true(oauth2_cache_valid(oauth2_token_cache.get("oauth-cache-test").unwrap_or(@json.null)))
  assert_eq(oauth2_cached_token(cached, "old-config"), "cached-token")
  assert_eq(oauth2_cached_token(cached, "new-config"), "")
  oauth2_forget_service("oauth-cache-test")
  assert_false(oauth2_cache_valid(oauth2_token_cache.get("oauth-cache-test").unwrap_or(@json.null)))
  assert_false(oauth2_cache_valid({ "token": "expired", "expiresAt": Json::number(@env.now().to_double()) }))
}
