///|
/// Fixed RS256 ID token fixture signed with the public RFC 7515 Appendix A.2
/// test key (kid mb-oidc-login-test-1, iss https://idp.example.test,
/// aud moonbridge-console, sub user-admin, preferred_username admin,
/// nonce nonce-fixture-1234567890, iat/nbf 1700000000, exp 4102444800).
let oidc_login_test_n : String =
  #|ofgWCuLjybRlzo0tZWJjNiuSfb4p4fAkd_wWJcyQoTbji9k0l8W26mPddxHmfHQp-Vaw-4qPCJrcS2mJPMEzP1Pt0Bm4d4QlL-yRT-SFd2lZS-pCgNMsD1W_YpRPEwOWvG6b32690r2jZ47soMZo9wGzjb_7OMg0LOL-bSf63kpaSHSXndS5z5rexMdbBYUsLA9e-KXBdQOS-UTo7WTBEMa2R2CapHg665xsmtdVMTBQY4uDZlxvb3qCo5ZwKh9kG4LT6_I5IhlJH7aGhyxXFvUK-DWNmoudF8NAco9_h9iaGNj8q2ethFkMLs91kzk2PAcDTW9gb54h4FRWyuXpoQ

///|
let oidc_login_test_token : String =
  #|eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6Im1iLW9pZGMtbG9naW4tdGVzdC0xIn0.eyJpc3MiOiJodHRwczovL2lkcC5leGFtcGxlLnRlc3QiLCJhdWQiOiJtb29uYnJpZGdlLWNvbnNvbGUiLCJzdWIiOiJ1c2VyLWFkbWluIiwicHJlZmVycmVkX3VzZXJuYW1lIjoiYWRtaW4iLCJub25jZSI6Im5vbmNlLWZpeHR1cmUtMTIzNDU2Nzg5MCIsImlhdCI6MTcwMDAwMDAwMCwibmJmIjoxNzAwMDAwMDAwLCJleHAiOjQxMDI0NDQ4MDB9.oNU75--yiJkHHM07OwR-bOSAOTrx0LBk4OrxUhrhxgHSyJuq2weAIHjuApK1riICoBSKh6uzLeW8hKhRd3llPrPloKB4No1hofGpYN7GIjdZL-XXyem0Bh3Zs3TSlmNiPD-riMZ9CW3YOtUS6_afSNKDPLKu8kOin80ebbmWSh5j0EhSCP5fprMysaTXt2GGGh0y38mPYrx0B2a-1kZn2JrSFJh9XcDCyVCXk_HSPoMwN0bVlBsgFAg0eWl4AxYEt-vzz8E6gEcEKobj7YhJFNjR6z0f9NOxVs_VgrdDZIHvcnyh-JTvpqD8l-KNJcFFPn6UoL-VrHQ1UeIzCWeF5A

///|
let oidc_login_test_nonce : String = "nonce-fixture-1234567890"

///|
fn oidc_login_test_jwks_json() -> Json {
  {
    "keys": [
      {
        "kty": "RSA",
        "use": "sig",
        "alg": "RS256",
        "kid": "mb-oidc-login-test-1",
        "n": oidc_login_test_n,
        "e": "AQAB",
      },
    ],
  }
}

///|
fn oidc_login_test_config(subject_claim~ : String = "preferred_username") -> OidcLoginConfig {
  {
    origin: "https://bridge.example.test",
    authorize_url: "https://idp.example.test/authorize",
    token_url: "https://idp.example.test/token",
    jwks_url: "https://idp.example.test/jwks",
    issuer: "https://idp.example.test",
    client_id: "moonbridge-console",
    client_secret: "console-secret-1234567890",
    redirect_url: "https://bridge.example.test/api/v1/auth/oidc/callback",
    scope: "openid profile email",
    subject_claim,
    post_path: "/",
    login_ttl_seconds: 300,
    session_ttl_seconds: 3600,
    cache_ms: 300000UL,
    stale_ms: 900000UL,
  }
}

///|
fn oidc_login_test_claims() -> Json {
  {
    "iss": "https://idp.example.test",
    "aud": "moonbridge-console",
    "sub": "user-admin",
    "preferred_username": "admin",
    "nonce": oidc_login_test_nonce,
    "iat": 1700000000,
    "nbf": 1700000000,
    "exp": 4102444800,
  }
}

///|
fn oidc_login_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
fn oidc_login_test_repeat(text : String, times : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<times {
    sb.write_string(text)
  }
  sb.to_string()
}

///|
fn oidc_login_save_env(keys : Array[String]) -> Array[(String, String?)] {
  keys.map(key => (key, @env.get_env_var(key)))
}

///|
fn oidc_login_restore_env(saved : Array[(String, String?)]) -> Unit {
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}

///|
test "oidc login pkce uses the rfc7636 s256 challenge and encoded authorize url" {
  assert_eq(
    oidc_pkce_challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
    "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
  )
  let config = oidc_login_test_config()
  let challenge = oidc_pkce_challenge(
    "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
  )
  let url = oidc_login_authorize_url(
    config,
    "state-1234567890abcdef",
    "nonce-1234567890",
    challenge,
  )
  assert_true(url.has_prefix("https://idp.example.test/authorize?"))
  assert_true(url.contains("response_type=code"))
  assert_true(url.contains("client_id=moonbridge-console"))
  assert_true(
    url.contains(
      "redirect_uri=https%3A%2F%2Fbridge.example.test%2Fapi%2Fv1%2Fauth%2Foidc%2Fcallback",
    ),
  )
  assert_true(url.contains("scope=openid%20profile%20email"))
  assert_true(url.contains("state=state-1234567890abcdef"))
  assert_true(url.contains("nonce=nonce-1234567890"))
  assert_true(
    url.contains(
      "code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
    ),
  )
  assert_true(url.contains("code_challenge_method=S256"))
  let escaped = oidc_login_authorize_url(config, "a&b=c", "n", "x")
  assert_true(escaped.contains("state=a%26b%3Dc"))
}

///|
test "oidc login query parser decodes once and rejects duplicates or bad escapes" {
  let params = oidc_query_params(
    "/api/v1/auth/oidc/callback?code=abc%2F123+tail&state=s-1%20x&empty=",
  )
  assert_eq(params.get("code").unwrap_or(""), "abc/123 tail")
  assert_eq(params.get("state").unwrap_or(""), "s-1 x")
  assert_eq(params.get("empty").unwrap_or("MISSING"), "")
  let noQuery = oidc_query_params("/api/v1/auth/oidc/callback")
  assert_eq(noQuery.length(), 0)
  assert_eq(oidc_query_params("/api/v1/auth/oidc/callback?").length(), 0)
  for bad in [
    "?state=1&state=2",
    "?state=%zz",
    "?code=%E0%A4%A",
  ] {
    assert_eq(
      oidc_login_test_error(() => {
        ignore(oidc_query_params("/api/v1/auth/oidc/callback" + bad))
      }),
      "OAUTH_CALLBACK_INVALID",
    )
  }
}

///|
test "oidc login cookie parsing fails closed on duplicates and malformed values" {
  assert_eq(
    oidc_cookie_value("a=1; mb_session=abcdef; b=2", "mb_session"),
    Some("abcdef"),
  )
  assert_eq(oidc_cookie_value("mb_oidc_state=xyz", "mb_session"), None)
  assert_true(
    oidc_cookie_value("mb_session=abc; mb_session=def", "mb_session") is None,
  )
  assert_true(oidc_cookie_value("mb_session=", "mb_session") is None)
  assert_true(oidc_cookie_value("mb_session=has space", "mb_session") is None)
  assert_true(oidc_cookie_value("", "mb_session") is None)
  let token43 = oidc_login_test_repeat("a", 43)
  assert_eq(
    oidc_login_session_from_cookie("mb_session=" + token43),
    Some(token43),
  )
  assert_true(oidc_login_session_from_cookie("mb_session=short") is None)
  assert_true(
    oidc_login_session_from_cookie(
      "mb_session=" + oidc_login_test_repeat("a", 200),
    ) is None,
  )
  let eq = oidc_login_constant_eq("abc", "abc")
  assert_true(eq)
  assert_false(oidc_login_constant_eq("abc", "abd"))
  assert_false(oidc_login_constant_eq("abc", "abcd"))
}

///|
test "oidc login redirect targets must stay local and bounded" {
  assert_true(oidc_safe_redirect_path("/"))
  assert_true(oidc_safe_redirect_path("/?tab=%E4%B8%9A%E5%8A%A1"))
  assert_true(oidc_safe_redirect_path("/workspace/records?id=1"))
  for bad in [
    "",
    "//evil.example",
    "https://evil.example/",
    "/\\evil.example",
    "/api/v1/auth/oidc/login",
    "/line\nbreak",
    "/space here",
    "relative",
  ] {
    assert_false(oidc_safe_redirect_path(bad))
  }
  let long = StringBuilder()
  long.write_string("/")
  for _ in 0..<600 {
    long.write_string("a")
  }
  assert_false(oidc_safe_redirect_path(long.to_string()))
  assert_eq(
    oidc_login_redirect_with_error("/?tab=a", "AUTH_INVALID"),
    "/?tab=a&auth_error=AUTH_INVALID",
  )
  assert_eq(
    oidc_login_redirect_with_error("/", "AUTH_INVALID"),
    "/?auth_error=AUTH_INVALID",
  )
}

///|
test "oidc login configuration is fail closed and validates every bound" {
  let keys = [
    "MB_MODE",
    "MB_ORIGIN",
    "MB_ISSUER",
    "MB_OIDC_ISSUER",
    "MB_OIDC_AUTHORIZE_URL",
    "MB_OIDC_TOKEN_URL",
    "MB_OIDC_JWKS_URL",
    "MB_OIDC_LOGIN_CLIENT_ID",
    "MB_OIDC_LOGIN_CLIENT_SECRET",
    "MB_OIDC_LOGIN_CLIENT_SECRET_FILE",
    "MB_OIDC_LOGIN_SCOPE",
    "MB_OIDC_LOGIN_SUBJECT_CLAIM",
    "MB_OIDC_LOGIN_POST_PATH",
    "MB_OIDC_LOGIN_TTL_SECONDS",
    "MB_OIDC_SESSION_TTL_SECONDS",
    "MB_OIDC_CACHE_SECONDS",
    "MB_OIDC_STALE_IF_ERROR_SECONDS",
  ]
  let saved = oidc_login_save_env(keys)
  defer oidc_login_restore_env(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  assert_false(oidc_login_enabled())
  assert_eq(
    oidc_login_test_error(() => {
      ignore(oidc_login_config())
    }),
    "OAUTH_LOGIN_DISABLED",
  )
  // Optional tuning defaults shipped by .env.example/Compose even when the
  // native login is off must not by themselves enable validation.
  @env.set_env_var("MB_OIDC_LOGIN_SCOPE", "openid profile email")
  @env.set_env_var("MB_OIDC_LOGIN_POST_PATH", "/")
  @env.set_env_var("MB_OIDC_LOGIN_TTL_SECONDS", "300")
  @env.set_env_var("MB_OIDC_SESSION_TTL_SECONDS", "3600")
  assert_false(oidc_login_enabled())
  // A lone client secret (variable or mounted secret file) is a partial
  // configuration: enable validation so startup fails closed instead of
  // silently disabling interactive login.
  @env.set_env_var("MB_OIDC_LOGIN_CLIENT_SECRET", "console-secret-1234567890")
  assert_true(oidc_login_enabled())
  assert_eq(
    oidc_login_test_error(() => {
      ignore(oidc_login_config())
    }),
    "OAUTH_CONFIG_INVALID",
  )
  @env.unset_env_var("MB_OIDC_LOGIN_CLIENT_SECRET")
  @env.set_env_var(
    "MB_OIDC_LOGIN_CLIENT_SECRET_FILE",
    "/nonexistent/moonbridge-oidc-secret",
  )
  assert_true(oidc_login_enabled())
  assert_eq(
    oidc_login_test_error(() => {
      ignore(oidc_login_config())
    }),
    "OAUTH_CONFIG_INVALID",
  )
  @env.unset_env_var("MB_OIDC_LOGIN_CLIENT_SECRET_FILE")
  // A partial configuration is enabled but invalid, never silently disabled.
  @env.set_env_var("MB_OIDC_AUTHORIZE_URL", "https://idp.example.test/authorize")
  assert_true(oidc_login_enabled())
  assert_eq(
    oidc_login_test_error(() => {
      ignore(oidc_login_config())
    }),
    "OAUTH_CONFIG_INVALID",
  )
  let setValid = () => {
    @env.set_env_var("MB_MODE", "test")
    @env.set_env_var("MB_ORIGIN", "http://127.0.0.1:18080/")
    @env.set_env_var("MB_OIDC_ISSUER", "https://idp.example.test")
    @env.set_env_var("MB_OIDC_AUTHORIZE_URL", "http://127.0.0.1:18080/authorize")
    @env.set_env_var("MB_OIDC_TOKEN_URL", "http://127.0.0.1:18080/token")
    @env.set_env_var("MB_OIDC_JWKS_URL", "http://127.0.0.1:18080/jwks")
    @env.set_env_var("MB_OIDC_LOGIN_CLIENT_ID", "moonbridge-console")
    @env.set_env_var("MB_OIDC_LOGIN_CLIENT_SECRET", "console-secret-1234567890")
    @env.set_env_var("MB_OIDC_LOGIN_SCOPE", "openid profile email")
    @env.set_env_var("MB_OIDC_LOGIN_SUBJECT_CLAIM", "preferred_username")
    @env.set_env_var("MB_OIDC_LOGIN_POST_PATH", "/")
    @env.set_env_var("MB_OIDC_LOGIN_TTL_SECONDS", "300")
    @env.set_env_var("MB_OIDC_SESSION_TTL_SECONDS", "3600")
    @env.set_env_var("MB_OIDC_CACHE_SECONDS", "300")
    @env.set_env_var("MB_OIDC_STALE_IF_ERROR_SECONDS", "900")
  }
  setValid()
  let config = oidc_login_config()
  assert_eq(config.origin, "http://127.0.0.1:18080")
  assert_eq(config.redirect_url, "http://127.0.0.1:18080/api/v1/auth/oidc/callback")
  assert_eq(config.subject_claim, "preferred_username")
  @env.unset_env_var("MB_OIDC_LOGIN_SUBJECT_CLAIM")
  assert_eq(oidc_login_config().subject_claim, "sub")
  @env.set_env_var("MB_OIDC_LOGIN_SUBJECT_CLAIM", "preferred_username")
  assert_eq(config.login_ttl_seconds, 300)
  assert_eq(config.session_ttl_seconds, 3600)
  assert_eq(config.cache_ms, 300000UL)
  // A public PKCE client without a secret is valid.
  @env.unset_env_var("MB_OIDC_LOGIN_CLIENT_SECRET")
  assert_eq(oidc_login_config().client_secret, "")
  let invalid = (label : String, key : String, value : String) => {
    setValid()
    @env.set_env_var(key, value)
    ignore(label)
    assert_eq(
      oidc_login_test_error(() => {
        ignore(oidc_login_config())
      }),
      "OAUTH_CONFIG_INVALID",
    )
  }
  invalid("authorize http non-loopback", "MB_OIDC_AUTHORIZE_URL", "http://idp.example.test/authorize")
  invalid("token https loopback", "MB_OIDC_TOKEN_URL", "https://127.0.0.1/token")
  invalid("jwks query", "MB_OIDC_JWKS_URL", "https://idp.example.test/jwks?x=1")
  invalid("issuer not https", "MB_OIDC_ISSUER", "http://idp.example.test")
  invalid("issuer https loopback", "MB_OIDC_ISSUER", "https://127.0.0.1")
  invalid("issuer https metadata", "MB_OIDC_ISSUER", "https://169.254.169.254")
  invalid("issuer userinfo", "MB_OIDC_ISSUER", "https://user:pass@idp.example.test")
  invalid("issuer query", "MB_OIDC_ISSUER", "https://idp.example.test?x=1")
  invalid("issuer fragment", "MB_OIDC_ISSUER", "https://idp.example.test#frag")
  invalid("origin not allowed", "MB_ORIGIN", "https://127.0.0.1")
  invalid("empty client id", "MB_OIDC_LOGIN_CLIENT_ID", "")
  invalid("short client secret", "MB_OIDC_LOGIN_CLIENT_SECRET", "short")
  invalid("scope without openid", "MB_OIDC_LOGIN_SCOPE", "profile email")
  invalid("scope double space", "MB_OIDC_LOGIN_SCOPE", "openid  email")
  invalid("bad subject claim", "MB_OIDC_LOGIN_SUBJECT_CLAIM", "preferred username")
  invalid("post path open redirect", "MB_OIDC_LOGIN_POST_PATH", "//evil.example")
  invalid("login ttl too low", "MB_OIDC_LOGIN_TTL_SECONDS", "30")
  invalid("login ttl too high", "MB_OIDC_LOGIN_TTL_SECONDS", "3600")
  invalid("session ttl too low", "MB_OIDC_SESSION_TTL_SECONDS", "60")
  invalid("session ttl too high", "MB_OIDC_SESSION_TTL_SECONDS", "86401")
  invalid("cache ttl too low", "MB_OIDC_CACHE_SECONDS", "10")
  invalid("stale shorter than cache", "MB_OIDC_STALE_IF_ERROR_SECONDS", "100")
  // Production keeps the https-only origin and endpoint policy.
  setValid()
  @env.set_env_var("MB_MODE", "production")
  assert_eq(
    oidc_login_test_error(() => {
      ignore(oidc_login_config())
    }),
    "OAUTH_CONFIG_INVALID",
  )
  @env.set_env_var("MB_ORIGIN", "https://bridge.example.test")
  @env.set_env_var("MB_OIDC_AUTHORIZE_URL", "https://idp.example.test/authorize")
  @env.set_env_var("MB_OIDC_TOKEN_URL", "https://idp.example.test/token")
  @env.set_env_var("MB_OIDC_JWKS_URL", "https://idp.example.test/jwks")
  assert_eq(oidc_login_config().origin, "https://bridge.example.test")
}

///|
test "oidc login id token claims require nonce, audience, azp and login claim" {
  let config = oidc_login_test_config()
  let now_ms = 2000000000000UL
  let claims = oidc_login_test_claims()
  assert_eq(
    oidc_login_claims_subject(config, claims, oidc_login_test_nonce, now_ms),
    "admin",
  )
  let fails = (value : Json) =>
    oidc_login_test_error(() => {
      ignore(oidc_login_claims_subject(config, value, oidc_login_test_nonce, now_ms))
    })
  let wrong_nonce = fails(join(claims, { "nonce": "other-nonce" }))
  assert_eq(wrong_nonce, "AUTH_INVALID")
  assert_eq(
    oidc_login_test_error(() => {
      ignore(oidc_login_claims_subject(config, claims, "other-nonce", now_ms))
    }),
    "AUTH_INVALID",
  )
  assert_eq(fails(join(claims, { "iss": "https://other-idp.example.test" })), "AUTH_INVALID")
  assert_eq(fails(join(claims, { "aud": "other-client" })), "AUTH_INVALID")
  assert_eq(fails(join(claims, { "aud": ["other-client"] })), "AUTH_INVALID")
  // Multiple audiences require azp equal to this client.
  let multi_aud = join(claims, { "aud": ["other-client", "moonbridge-console"] })
  assert_eq(fails(multi_aud), "AUTH_INVALID")
  assert_eq(
    oidc_login_claims_subject(
      config,
      join(multi_aud, { "azp": "moonbridge-console" }),
      oidc_login_test_nonce,
      now_ms,
    ),
    "admin",
  )
  assert_eq(
    fails(join(multi_aud, { "azp": "other-client" })),
    "AUTH_INVALID",
  )
  assert_eq(
    oidc_login_test_error(() => {
      ignore(
        oidc_login_claims_subject(
          config,
          claims,
          oidc_login_test_nonce,
          4102444800001UL,
        ),
      )
    }),
    "AUTH_EXPIRED",
  )
  assert_eq(fails(join(claims, { "nbf": 4102444800 })), "AUTH_INVALID")
  assert_eq(fails(join(claims, { "exp": "not-a-number" })), "AUTH_INVALID")
  assert_eq(fails(join(claims, { "preferred_username": "" })), "AUTH_INVALID")
  assert_eq(fails(join(claims, { "preferred_username": " admin " })), "AUTH_INVALID")
  assert_eq(fails(join(claims, { "preferred_username": "ad\nmin" })), "AUTH_INVALID")
  let email_config = oidc_login_test_config(subject_claim="email")
  assert_eq(
    oidc_login_test_error(() => {
      ignore(
        oidc_login_claims_subject(
          email_config,
          join(claims, { "email": "admin@example.test" }),
          oidc_login_test_nonce,
          now_ms,
        ),
      )
    }),
    "OK",
  )
}

///|
async test "oidc login verifies the signed id token over pinned jwks with nonce" {
  let previous = @env.get_env_var("MB_MODE")
  @env.set_env_var("MB_MODE", "test")
  defer {
    match previous {
      Some(value) => @env.set_env_var("MB_MODE", value)
      None => @env.unset_env_var("MB_MODE")
    }
  }
  let raw = oidc_login_test_jwks_json().stringify()
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever(async fn(request, conn) {
        if request.path == "/jwks" {
          conn.send_response(200, "OK")
          conn.text.write(raw)
        } else {
          conn.send_response(404, "Not Found")
          conn.text.write("missing")
        }
      })
    })
    let port = server.local_addr().port
    let config : OidcLoginConfig = {
      origin: "http://127.0.0.1:\{port}",
      authorize_url: "https://idp.example.test/authorize",
      token_url: "https://idp.example.test/token",
      jwks_url: "http://127.0.0.1:\{port}/jwks",
      issuer: "https://idp.example.test",
      client_id: "moonbridge-console",
      client_secret: "console-secret-1234567890",
      redirect_url: "http://127.0.0.1:\{port}/api/v1/auth/oidc/callback",
      scope: "openid profile email",
      subject_claim: "preferred_username",
      post_path: "/",
      login_ttl_seconds: 300,
      session_ttl_seconds: 3600,
      cache_ms: 300000UL,
      stale_ms: 900000UL,
    }
    let subject = oidc_login_verify_id_token(
      config,
      oidc_login_test_token,
      oidc_login_test_nonce,
      2000000000000UL,
    )
    assert_eq(subject, "admin")
    let wrong_nonce = try {
      ignore(
        oidc_login_verify_id_token(
          config,
          oidc_login_test_token,
          "another-nonce",
          2000000000000UL,
        ),
      )
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(wrong_nonce, "AUTH_INVALID")
    let expired = try {
      ignore(
        oidc_login_verify_id_token(
          config,
          oidc_login_test_token,
          oidc_login_test_nonce,
          4102444800001UL,
        ),
      )
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(expired, "AUTH_EXPIRED")
    // Tampering with the signature or payload fails verification.
    let parts = oidc_login_test_token.split(".").collect()
    let sig = parts[2].to_owned()
    let flipped = if sig.get_char(sig.length() - 1) == Some('A') {
      "B"
    } else {
      "A"
    }
    let bad_sig = parts[0].to_owned() +
      "." +
      parts[1].to_owned() +
      "." +
      sig[:sig.length() - 1].to_owned() +
      flipped
    let tampered = try {
      ignore(
        oidc_login_verify_id_token(
          config,
          bad_sig,
          oidc_login_test_nonce,
          2000000000000UL,
        ),
      )
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(tampered, "AUTH_INVALID")
  })
}

///|
async test "oidc login exchanges the code with pkce and parses the token response" {
  let previousMode = @env.get_env_var("MB_MODE")
  @env.set_env_var("MB_MODE", "test")
  defer {
    match previousMode {
      Some(value) => @env.set_env_var("MB_MODE", value)
      None => @env.unset_env_var("MB_MODE")
    }
  }
  let bodies : Array[String] = [""]
  let auths : Array[String] = [""]
  let responseBody : Array[String] = [
    "{\"id_token\":\"" + oidc_login_test_token + "\"}",
  ]
  let statuses : Array[Int32] = [200]
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever(async fn(request, conn) {
        let body = StringBuilder()
        while conn.text.read() is Some(chunk) {
          body.write_string(chunk)
        }
        bodies[0] = body.to_string()
        auths[0] = header(request, "Authorization")
        let status = statuses[0]
        conn.send_response(status, if status < 400 { "OK" } else { "Error" })
        conn.text.write(responseBody[0])
      })
    })
    let port = server.local_addr().port
    let base = oidc_login_test_config()
    let config : OidcLoginConfig = {
      origin: "http://127.0.0.1:\{port}",
      authorize_url: "https://idp.example.test/authorize",
      token_url: "http://127.0.0.1:\{port}/token",
      jwks_url: "https://idp.example.test/jwks",
      issuer: base.issuer,
      client_id: base.client_id,
      client_secret: base.client_secret,
      redirect_url: "http://127.0.0.1:\{port}/api/v1/auth/oidc/callback",
      scope: base.scope,
      subject_claim: base.subject_claim,
      post_path: base.post_path,
      login_ttl_seconds: base.login_ttl_seconds,
      session_ttl_seconds: base.session_ttl_seconds,
      cache_ms: base.cache_ms,
      stale_ms: base.stale_ms,
    }
    let token = oidc_login_exchange_code(
      config,
      "abc/123+x",
      "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
    )
    assert_eq(token, oidc_login_test_token)
    let expectedBasic = "Basic " +
      @base64.encode(
        @utf8.encode("moonbridge-console:console-secret-1234567890"),
      )
    assert_eq(auths[0], expectedBasic)
    assert_true(bodies[0].contains("grant_type=authorization_code"))
    assert_true(bodies[0].contains("code=abc%2F123%2Bx"))
    assert_true(
      bodies[0].contains(
        "redirect_uri=http%3A%2F%2F127.0.0.1%3A\{port}%2Fapi%2Fv1%2Fauth%2Foidc%2Fcallback",
      ),
    )
    assert_true(
      bodies[0].contains(
        "code_verifier=dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
      ),
    )
    assert_false(bodies[0].contains("client_secret"))
    // Public PKCE client sends client_id in the form and no Basic auth.
    let publicConfig : OidcLoginConfig = {
      origin: config.origin,
      authorize_url: config.authorize_url,
      token_url: config.token_url,
      jwks_url: config.jwks_url,
      issuer: config.issuer,
      client_id: config.client_id,
      client_secret: "",
      redirect_url: config.redirect_url,
      scope: config.scope,
      subject_claim: config.subject_claim,
      post_path: config.post_path,
      login_ttl_seconds: config.login_ttl_seconds,
      session_ttl_seconds: config.session_ttl_seconds,
      cache_ms: config.cache_ms,
      stale_ms: config.stale_ms,
    }
    ignore(
      oidc_login_exchange_code(
        publicConfig,
        "code-1",
        "verifier-1",
      ),
    )
    assert_eq(auths[0], "")
    assert_true(bodies[0].contains("client_id=moonbridge-console"))
    // Error statuses and malformed token responses fail closed.
    statuses[0] = 503
    let statusFail = try {
      ignore(oidc_login_exchange_code(config, "code-1", "verifier-1"))
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(statusFail, "OAUTH_TOKEN_EXCHANGE_FAILED")
    statuses[0] = 200
    responseBody[0] = "not-json"
    let malformed = try {
      ignore(oidc_login_exchange_code(config, "code-1", "verifier-1"))
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(malformed, "OAUTH_TOKEN_EXCHANGE_FAILED")
    responseBody[0] = "{\"id_token\":\"a\",\"id_token\":\"b\"}"
    let duplicate = try {
      ignore(oidc_login_exchange_code(config, "code-1", "verifier-1"))
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(duplicate, "OAUTH_TOKEN_EXCHANGE_FAILED")
    responseBody[0] = "{\"access_token\":\"only-access\"}"
    let missingToken = try {
      ignore(oidc_login_exchange_code(config, "code-1", "verifier-1"))
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(missingToken, "OAUTH_TOKEN_EXCHANGE_FAILED")
    responseBody[0] = "{\"id_token\":\"" + oidc_login_test_token + "\"}"
    assert_eq(
      oidc_login_exchange_code(config, "code-1", "verifier-1"),
      oidc_login_test_token,
    )
    // Non-test metadata targets stay blocked by the pinned outbound transport.
    let blocked : OidcLoginConfig = {
      origin: config.origin,
      authorize_url: config.authorize_url,
      token_url: "https://169.254.169.254/token",
      jwks_url: config.jwks_url,
      issuer: config.issuer,
      client_id: config.client_id,
      client_secret: config.client_secret,
      redirect_url: config.redirect_url,
      scope: config.scope,
      subject_claim: config.subject_claim,
      post_path: config.post_path,
      login_ttl_seconds: config.login_ttl_seconds,
      session_ttl_seconds: config.session_ttl_seconds,
      cache_ms: config.cache_ms,
      stale_ms: config.stale_ms,
    }
    let blockedCode = try {
      ignore(oidc_login_exchange_code(blocked, "code-1", "verifier-1"))
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_true(blockedCode != "OK")
    assert_true(blockedCode != "OAUTH_TOKEN_EXCHANGE_FAILED")
  })
}

///|
async test "oidc login random tokens are url safe and distinct" {
  let a = oidc_login_random(32)
  let b = oidc_login_random(32)
  assert_eq(a.length(), 43)
  assert_eq(b.length(), 43)
  assert_true(a != b)
  assert_true(
    a.iter().all(c => {
      let code = c.to_int()
      (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 45 ||
      code == 95
    }),
  )
}
