///|
/// Fixed RS256 test fixture (RSA-2048, generated for this repository):
///   kid mb-oidc-test-1, iss https://idp.example.test,
///   aud https://bridge.example.test/mcp, sub svc-scan, client_id mcp-client,
///   scope moonbridge, iat/nbf 1700000000, exp 4102444800.
let oidc_test_n : String =
  #|qVm4RO_SZW-ZZmLaEEnvQuhLlGIQOZchr-y-daK5I9Vw8QsGINwzIgSzQNYW9oEi49bmvJlNISiUk6eBhLh9FM6A7Q8kXhj6ygQDsBshoRtP4vGl2OxYkXZnh-Pthze4vbRqynK_6MBv8wsk0zZhofeu14q5008JVzzTlK98VOZMZv6O5kNPLIX5KiB8hgP6X1thmVq4gNYbejZlw-cBdJArbmCNrMwwLo8JRQV4TE4tLMtuWKdJuRSFncCmE5efCwRXdthXo5yV9iomK83yyKxU0xAGAHOeojTO0WxndHepYoXj0fsgind4Iqniud9uCAYYgR3YBIwn85iWBbCXVw

///|
let oidc_test_token : String =
  #|eyJhbGciOiJSUzI1NiIsInR5cCI6ImF0K2p3dCIsImtpZCI6Im1iLW9pZGMtdGVzdC0xIn0.eyJpc3MiOiJodHRwczovL2lkcC5leGFtcGxlLnRlc3QiLCJhdWQiOiJodHRwczovL2JyaWRnZS5leGFtcGxlLnRlc3QvbWNwIiwic3ViIjoic3ZjLXNjYW4iLCJjbGllbnRfaWQiOiJtY3AtY2xpZW50Iiwic2NvcGUiOiJtb29uYnJpZGdlIiwiaWF0IjoxNzAwMDAwMDAwLCJuYmYiOjE3MDAwMDAwMDAsImV4cCI6NDEwMjQ0NDgwMH0.aiz2RnCrzinIRpB7As6cCRryNOO-i5vX6b-gFaYmb6iXAFWnLk1HoqzBPhYk7637KqZj77C7UcDXrV4hE8f2UnejV7d9IAF8X_4xkTTtmBJPXck6Xg6-7JHS0ioEr5tb-NWL9seyFof1fiwR8EXv6A1ARI_wR6kAwRnwV6hHgtcJZA2DoZ97Skx-1wWMyqodNX4K1pUjnPWFW-0cz3WeYmAtGdg6bkrKGHtotdK0CkvFPkWPxc5sq0QEff-mAinbIHgUWiqmN4LYYydth7ihmeWOFqaKHFs8_9bx39NDzrURb7AEikudIsKhexYr1gOrigdj1zxvoYScNnPsHY0RTA

///|
fn oidc_test_key_json(kid~ : String = "mb-oidc-test-1", kty~ : String = "RSA") -> Json {
  {
    "kty": kty,
    "use": "sig",
    "alg": "RS256",
    "kid": kid,
    "n": oidc_test_n,
    "e": "AQAB",
  }
}

///|
fn oidc_test_jwks_json(kid~ : String = "mb-oidc-test-1") -> Json {
  { "keys": [oidc_test_key_json(kid~)] }
}

///|
fn oidc_test_config(
  jwks_url~ : String = "https://idp.example.test/jwks",
  audience~ : String = "https://bridge.example.test/mcp",
  issuer~ : String = "https://idp.example.test",
  scope~ : String = "moonbridge",
) -> OidcConfig {
  {
    jwks_url,
    issuer,
    audience,
    scope,
    client_claim: "client_id",
    subject_claim: "sub",
    cache_ms: 300000UL,
    stale_ms: 900000UL,
  }
}

///|
fn oidc_test_error(f : () -> Unit raise) -> String {
  try {
    f()
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
}

///|
test "oidc verifies a valid RS256 jwt fixture and maps identity claims" {
  let jwks = oidc_jwks_parse(oidc_test_jwks_json())
  let config = oidc_test_config()
  let now_ms = 2000000000000UL
  let identity = oidc_verify_token(oidc_test_token, jwks, config, now_ms)
  assert_eq(s(identity, "subject"), "svc-scan")
  assert_eq(s(identity, "client"), "mcp-client")
}

///|
test "oidc rejects expiry, not-before and future issued-at claims" {
  let jwks = oidc_jwks_parse(oidc_test_jwks_json())
  let config = oidc_test_config()
  // exp=4102444800
  let expired = oidc_test_error(() => {
    ignore(oidc_verify_token(oidc_test_token, jwks, config, 4102444800001UL))
  })
  assert_eq(expired, "AUTH_EXPIRED")
  // nbf/iat=1700000000, 60s before with beyond the 30s skew.
  let early = oidc_test_error(() => {
    ignore(oidc_verify_token(oidc_test_token, jwks, config, 1699999940000UL))
  })
  assert_eq(early, "AUTH_INVALID")
  // Within the 30s clock skew the token is accepted.
  let skew_ok = oidc_verify_token(oidc_test_token, jwks, config, 1699999980000UL)
  assert_eq(s(skew_ok, "subject"), "svc-scan")
}

///|
test "oidc rejects audience, issuer, scope, audience list and claim tampering" {
  let jwks = oidc_jwks_parse(oidc_test_jwks_json())
  let now_ms = 2000000000000UL
  let bad_aud = oidc_test_error(() => {
    ignore(
      oidc_verify_token(
        oidc_test_token,
        jwks,
        oidc_test_config(audience="https://other.example.test/mcp"),
        now_ms,
      ),
    )
  })
  assert_eq(bad_aud, "AUTH_INVALID")
  let bad_iss = oidc_test_error(() => {
    ignore(
      oidc_verify_token(
        oidc_test_token,
        jwks,
        oidc_test_config(issuer="https://other-idp.example.test"),
        now_ms,
      ),
    )
  })
  assert_eq(bad_iss, "AUTH_INVALID")
  let bad_scope = oidc_test_error(() => {
    ignore(
      oidc_verify_token(
        oidc_test_token,
        jwks,
        oidc_test_config(scope="moonbridge.write"),
        now_ms,
      ),
    )
  })
  assert_eq(bad_scope, "AUTH_INVALID")
  // Tampered signature and tampered payload both fail signature verification.
  let parts = oidc_test_token.split(".").collect()
  let last = parts[2].to_owned()
  let flipped = if last.get_char(last.length() - 1) == Some('A') {
    "B"
  } else {
    "A"
  }
  let bad_sig_token = parts[0].to_owned() +
    "." +
    parts[1].to_owned() +
    "." +
    last[:last.length() - 1].to_owned() +
    flipped
  let bad_sig = oidc_test_error(() => {
    ignore(oidc_verify_token(bad_sig_token, jwks, oidc_test_config(), now_ms))
  })
  assert_eq(bad_sig, "AUTH_INVALID")
  let payload = parts[1].to_owned()
  let altered = if payload.get_char(10) == Some('A') { "B" } else { "A" }
  let bad_payload_token = parts[0].to_owned() +
    "." +
    payload[:10].to_owned() +
    altered +
    payload[11:].to_owned() +
    "." +
    parts[2].to_owned()
  let bad_payload = oidc_test_error(() => {
    ignore(
      oidc_verify_token(bad_payload_token, jwks, oidc_test_config(), now_ms),
    )
  })
  assert_eq(bad_payload, "AUTH_INVALID")
  // An unknown key id never falls back to another key.
  let rotated = oidc_jwks_parse(oidc_test_jwks_json(kid="rotated-key"))
  let unknown_kid = oidc_test_error(() => {
    ignore(oidc_verify_token(oidc_test_token, rotated, oidc_test_config(), now_ms))
  })
  assert_eq(unknown_kid, "AUTH_INVALID")
  // alg=none / HS256 headers are rejected before any signature work.
  let alg_none = @base64.encode(
    @utf8.encode("{\"alg\":\"none\",\"kid\":\"mb-oidc-test-1\"}")[:],
    url_safe=true,
    padding=false,
  ) +
    "." +
    parts[1].to_owned() +
    "." +
    parts[2].to_owned()
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_verify_token(alg_none, jwks, oidc_test_config(), now_ms))
    }),
    "AUTH_INVALID",
  )
  let hs256_header = @base64.encode(
    @utf8.encode("{\"alg\":\"HS256\",\"kid\":\"mb-oidc-test-1\"}")[:],
    url_safe=true,
    padding=false,
  )
  let hs256 = hs256_header +
    "." +
    parts[1].to_owned() +
    "." +
    parts[2].to_owned()
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_verify_token(hs256, jwks, oidc_test_config(), now_ms))
    }),
    "AUTH_INVALID",
  )
}

///|
test "oidc claims accept audience arrays and scp arrays" {
  let config = oidc_test_config()
  let base : Json = {
    "iss": "https://idp.example.test",
    "aud": ["https://other.example.test/mcp", "https://bridge.example.test/mcp"],
    "sub": "svc-scan",
    "client_id": "mcp-client",
    "scp": ["moonbridge", "other"],
    "exp": 2000000000,
  }
  let identity = oidc_claims_check(base, config, 1000000000000UL)
  assert_eq(s(identity, "subject"), "svc-scan")
  let missing_aud = join(base, { "aud": ["https://other.example.test/mcp"] })
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_claims_check(missing_aud, config, 1000000000000UL))
    }),
    "AUTH_INVALID",
  )
  let missing_scope = join(base, { "scp": ["other"] })
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_claims_check(missing_scope, config, 1000000000000UL))
    }),
    "AUTH_INVALID",
  )
  let string_exp = join(base, { "exp": "2000000000" })
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_claims_check(string_exp, config, 1000000000000UL))
    }),
    "AUTH_INVALID",
  )
}

///|
test "oidc jwks parser fails closed on malformed or weak keys" {
  // Non-RSA keys are skipped; a remaining valid RSA key still works.
  let mixed : Json = {
    "keys": [
      { "kty": "EC", "kid": "ec", "crv": "P-256" },
      oidc_test_key_json(),
    ],
  }
  assert_eq(oidc_jwks_parse(mixed).keys.length(), 1)
  // Duplicate key ids are rejected.
  let duplicate : Json = {
    "keys": [oidc_test_key_json(), oidc_test_key_json()],
  }
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_jwks_parse(duplicate))
    }),
    "AUTH_JWKS_UNAVAILABLE",
  )
  // Wrong algorithm, wrong kty and tiny modulus leave no usable key.
  let bad_cases : Array[Json] = [
    { "keys": [join(oidc_test_key_json(), { "alg": "RS512" })] },
    { "keys": [] },
    { "keys": "nope" },
    { "keys": [{ "kty": "RSA", "kid": "k", "n": "AQAB", "e": "AQAB" }] },
    { "keys": [oidc_test_key_json(kty="oct")] },
  ]
  for bad in bad_cases {
    assert_eq(
      oidc_test_error(() => {
        ignore(oidc_jwks_parse(bad))
      }),
      "AUTH_JWKS_UNAVAILABLE",
    )
  }
}

///|
test "oidc jwks cache honours fresh, rotation and bounded stale windows" {
  let cache = OidcCache::new()
  let config = oidc_test_config()
  let raw = oidc_test_jwks_json()
  let t0 = 5000000000000UL
  assert_true(oidc_cache_fresh(cache, config, "mb-oidc-test-1", t0) is None)
  assert_true(oidc_cache_stale(cache, config, t0) is None)
  ignore(oidc_cache_store(cache, config, raw, t0))
  // Fresh within 300s and containing the requested kid.
  assert_true(
    oidc_cache_fresh(cache, config, "mb-oidc-test-1", t0 + 300000UL) is Some(_),
  )
  // Rotation: an unknown kid forces a refresh even inside the fresh window.
  assert_true(oidc_cache_fresh(cache, config, "rotated-key", t0 + 1000UL) is None)
  // Expired beyond the cache window but still inside stale_if_error.
  assert_true(
    oidc_cache_fresh(cache, config, "mb-oidc-test-1", t0 + 300001UL) is None,
  )
  assert_true(oidc_cache_stale(cache, config, t0 + 900000UL) is Some(_))
  assert_true(oidc_cache_stale(cache, config, t0 + 900001UL) is None)
  // The cached key set still verifies the fixture token.
  match oidc_cache_fresh(cache, config, "mb-oidc-test-1", t0) {
    Some(jwks) => {
      let identity = oidc_verify_token(
        oidc_test_token,
        jwks,
        config,
        2000000000000UL,
      )
      assert_eq(s(identity, "subject"), "svc-scan")
    }
    None => fail("cache entry missing")
  }
  // A malformed refresh never overwrites the cache.
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_cache_store(cache, config, { "keys": [] }, t0 + 1000UL))
    }),
    "AUTH_JWKS_UNAVAILABLE",
  )
  assert_true(oidc_cache_stale(cache, config, t0 + 1000UL) is Some(_))
}

///|
test "oidc jwks url policy mirrors the introspection endpoint policy" {
  assert_true(oidc_jwks_url_valid("https://idp.example.test/jwks"))
  assert_true(oidc_jwks_url_valid("https://10.0.0.5/jwks"))
  for bad in [
    "http://idp.example.test/jwks",
    "https://127.0.0.1/jwks",
    "https://localhost/jwks",
    "https://169.254.169.254/jwks",
    "https://user:pass@idp.example.test/jwks",
    "https://idp.example.test/jwks?x=1",
    "https://idp.example.test/jwks#frag",
  ] {
    assert_false(oidc_jwks_url_valid(bad))
  }
  let previous = @env.get_env_var("MB_MODE")
  @env.set_env_var("MB_MODE", "test")
  assert_true(oidc_jwks_url_valid("http://127.0.0.1:18080/jwks"))
  assert_true(oidc_jwks_url_valid("http://localhost:18080/jwks"))
  assert_false(oidc_jwks_url_valid("http://127.0.0.1/jwks"))
  assert_false(oidc_jwks_url_valid("http://10.0.0.5:18080/jwks"))
  match previous {
    Some(value) => @env.set_env_var("MB_MODE", value)
    None => @env.unset_env_var("MB_MODE")
  }
}

///|
test "oidc configuration validation is fail closed" {
  let keys = [
    "MB_OIDC_JWKS_URL",
    "MB_OIDC_ISSUER",
    "MB_OIDC_AUDIENCE",
    "MB_OIDC_SCOPE",
    "MB_OIDC_CLIENT_CLAIM",
    "MB_OIDC_SUBJECT_CLAIM",
    "MB_OIDC_CACHE_SECONDS",
    "MB_OIDC_STALE_IF_ERROR_SECONDS",
    "MB_ISSUER",
    "MB_ORIGIN",
  ]
  let saved : Array[(String, String?)] = keys.map(key => (key, @env.get_env_var(key)))
  @env.set_env_var("MB_OIDC_JWKS_URL", "https://idp.example.test/jwks")
  @env.set_env_var("MB_ISSUER", "https://idp.example.test")
  @env.set_env_var("MB_ORIGIN", "https://bridge.example.test")
  @env.unset_env_var("MB_OIDC_ISSUER")
  @env.unset_env_var("MB_OIDC_AUDIENCE")
  @env.unset_env_var("MB_OIDC_SCOPE")
  @env.unset_env_var("MB_OIDC_CLIENT_CLAIM")
  @env.unset_env_var("MB_OIDC_SUBJECT_CLAIM")
  @env.unset_env_var("MB_OIDC_CACHE_SECONDS")
  @env.unset_env_var("MB_OIDC_STALE_IF_ERROR_SECONDS")
  let config = oidc_config()
  assert_eq(config.issuer, "https://idp.example.test")
  assert_eq(config.audience, "https://bridge.example.test/mcp")
  assert_eq(config.scope, "moonbridge")
  assert_eq(config.client_claim, "client_id")
  assert_eq(config.subject_claim, "sub")
  assert_eq(config.cache_ms, 300000UL)
  assert_eq(config.stale_ms, 900000UL)
  // The issuer override is held to the shared HTTPS address policy and bound.
  for bad in [
    "http://idp.example.test",
    "https://127.0.0.1",
    "https://localhost",
    "https://169.254.169.254",
    "https://user:pass@idp.example.test",
    "https://idp.example.test?x=1",
    "https://idp.example.test#frag",
    "https://idp.example.test/" + "a".repeat(600),
  ] {
    @env.set_env_var("MB_OIDC_ISSUER", bad)
    assert_eq(
      oidc_test_error(() => {
        ignore(oidc_config())
      }),
      "OAUTH_CONFIG_INVALID",
    )
  }
  @env.unset_env_var("MB_OIDC_ISSUER")
  // Invalid cache bounds, invalid jwks URL and empty scope fail closed.
  @env.set_env_var("MB_OIDC_CACHE_SECONDS", "5")
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_config())
    }),
    "OAUTH_CONFIG_INVALID",
  )
  @env.set_env_var("MB_OIDC_CACHE_SECONDS", "300")
  @env.set_env_var("MB_OIDC_STALE_IF_ERROR_SECONDS", "100")
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_config())
    }),
    "OAUTH_CONFIG_INVALID",
  )
  @env.set_env_var("MB_OIDC_STALE_IF_ERROR_SECONDS", "900")
  @env.set_env_var("MB_OIDC_JWKS_URL", "http://idp.example.test/jwks")
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_config())
    }),
    "OAUTH_CONFIG_INVALID",
  )
  @env.set_env_var("MB_OIDC_JWKS_URL", "https://idp.example.test/jwks")
  @env.set_env_var("MB_OIDC_SCOPE", "")
  assert_eq(
    oidc_test_error(() => {
      ignore(oidc_config())
    }),
    "OAUTH_CONFIG_INVALID",
  )
  for (key, previous) in saved {
    match previous {
      Some(value) => @env.set_env_var(key, value)
      None => @env.unset_env_var(key)
    }
  }
}

///|
async test "oidc fetches jwks over the pinned transport and serves bounded stale" {
  let previous = @env.get_env_var("MB_MODE")
  @env.set_env_var("MB_MODE", "test")
  defer {
    match previous {
      Some(value) => @env.set_env_var("MB_MODE", value)
      None => @env.unset_env_var("MB_MODE")
    }
  }
  let raw = oidc_test_jwks_json().stringify()
  let broken = [false]
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever(async fn(request, conn) {
        if request.path == "/jwks" && !broken[0] {
          conn.send_response(200, "OK")
          conn.text.write(raw)
        } else if request.path == "/jwks" {
          conn.send_response(503, "Service Unavailable")
          conn.text.write("down")
        } else {
          conn.send_response(200, "OK")
          conn.text.write("not-json")
        }
      })
    })
    let port = server.local_addr().port
    let jwks_url = "http://127.0.0.1:\{port}/jwks"
    let config : OidcConfig = {
      jwks_url: jwks_url,
      issuer: "https://idp.example.test",
      audience: "https://bridge.example.test/mcp",
      scope: "moonbridge",
      client_claim: "client_id",
      subject_claim: "sub",
      cache_ms: 1000UL,
      stale_ms: 5000UL,
    }
    let t0 = 6000000000000UL
    let cache = OidcCache::new()
    let jwks = oidc_jwks_for(cache, config, "mb-oidc-test-1", t0)
    assert_eq(
      s(oidc_verify_token(oidc_test_token, jwks, config, 2000000000000UL), "subject"),
      "svc-scan",
    )
    // A fresh cache hit does not need the network.
    assert_true(
      oidc_cache_fresh(cache, config, "mb-oidc-test-1", t0 + 500UL) is Some(_),
    )
    // The endpoint starts failing: inside stale_if_error the cached key set
    // is served, beyond it the failure closes.
    broken[0] = true
    let stale = oidc_jwks_for(cache, config, "mb-oidc-test-1", t0 + 2000UL)
    assert_eq(
      s(oidc_verify_token(oidc_test_token, stale, config, 2000000000000UL), "subject"),
      "svc-scan",
    )
    let closed = try {
      ignore(oidc_jwks_for(cache, config, "mb-oidc-test-1", t0 + 6000UL))
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(closed, "AUTH_JWKS_UNAVAILABLE")
    // Malformed JWKS responses fail closed with the service-unavailable code.
    let bad_config : OidcConfig = {
      jwks_url: "http://127.0.0.1:\{port}/bad",
      issuer: config.issuer,
      audience: config.audience,
      scope: config.scope,
      client_claim: config.client_claim,
      subject_claim: config.subject_claim,
      cache_ms: 1000UL,
      stale_ms: 1000UL,
    }
    let bad = try {
      ignore(oidc_jwks_for(OidcCache::new(), bad_config, "mb-oidc-test-1", t0))
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(bad, "AUTH_JWKS_UNAVAILABLE")
  })
}

///|
test "oidc tuning configuration fails closed without jwks enabled" {
  let keys = [
    "MB_MODE",
    "MB_ORIGIN",
    "MB_OIDC_JWKS_URL",
    "MB_OIDC_AUDIENCE",
    "MB_OIDC_SCOPE",
    "MB_OIDC_CLIENT_CLAIM",
    "MB_OIDC_SUBJECT_CLAIM",
    "MB_OIDC_CACHE_SECONDS",
    "MB_OIDC_STALE_IF_ERROR_SECONDS",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  let reset = () => {
    for key in keys {
      @env.unset_env_var(key)
    }
    @env.set_env_var("MB_MODE", "test")
    @env.set_env_var("MB_ORIGIN", "http://127.0.0.1:3210")
  }
  reset()
  // Unset tuning and the .env.example defaults stay valid while JWKS is off.
  ignore(oidc_tuning_validate())
  @env.set_env_var("MB_OIDC_AUDIENCE", "https://bridge.example.test/mcp")
  @env.set_env_var("MB_OIDC_SCOPE", "moonbridge")
  @env.set_env_var("MB_OIDC_CLIENT_CLAIM", "client_id")
  @env.set_env_var("MB_OIDC_SUBJECT_CLAIM", "sub")
  @env.set_env_var("MB_OIDC_CACHE_SECONDS", "300")
  @env.set_env_var("MB_OIDC_STALE_IF_ERROR_SECONDS", "900")
  ignore(oidc_tuning_validate())
  // Malformed values fail startup even though no request reads them yet.
  let invalid = (key : String, value : String) => {
    reset()
    @env.set_env_var(key, value)
    assert_eq(
      oidc_test_error(() => oidc_tuning_validate()),
      "OAUTH_CONFIG_INVALID",
    )
  }
  invalid("MB_OIDC_AUDIENCE", "a".repeat(513))
  invalid("MB_OIDC_AUDIENCE", "bad\naudience")
  invalid("MB_OIDC_SCOPE", "")
  invalid("MB_OIDC_SCOPE", "   ")
  invalid("MB_OIDC_SCOPE", "a".repeat(129))
  invalid("MB_OIDC_SCOPE", "moon\nbridge")
  invalid("MB_OIDC_CLIENT_CLAIM", "bad claim")
  invalid("MB_OIDC_SUBJECT_CLAIM", "a/b")
  invalid("MB_OIDC_CACHE_SECONDS", "")
  invalid("MB_OIDC_CACHE_SECONDS", "abc")
  invalid("MB_OIDC_CACHE_SECONDS", "29")
  invalid("MB_OIDC_CACHE_SECONDS", "3601")
  invalid("MB_OIDC_STALE_IF_ERROR_SECONDS", "abc")
  invalid("MB_OIDC_STALE_IF_ERROR_SECONDS", "299")
  invalid("MB_OIDC_STALE_IF_ERROR_SECONDS", "86401")
}
