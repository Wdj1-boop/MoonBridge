///|
test "outbound url parsing rejects malformed and credentialed authorities" {
  assert_true(parse_url_target("https://api.example.com/v1") is Some(_))
  assert_true(parse_url_target("HTTPS://API.EXAMPLE.COM/v1") is Some(_))
  assert_true(parse_url_target("https://api.example.com.:443/v1") is Some(_))
  assert_true(parse_url_target("https://[::1]:8443/v1") is Some(_))
  assert_true(parse_url_target("https://user:pass@api.example.com/v1") is None)
  assert_true(parse_url_target("https://api.example.com\\@evil.com/v1") is None)
  assert_true(parse_url_target("https://api.example.com:70000/v1") is None)
  assert_true(parse_url_target("https://api.example.com:/v1") is None)
  assert_true(parse_url_target("ftp://api.example.com/v1") is None)
  assert_true(parse_url_target("https://api.exa mple.com/v1") is None)
  assert_true(parse_url_target("https://[::1/v1") is None)
  assert_true(parse_url_target("https://[fe80::1%25eth0]/v1") is None)
}

///|
test "local model url only accepts explicit loopback http" {
  assert_true(local_model_url("http://127.0.0.1:11434/v1"))
  assert_true(local_model_url("http://localhost:11434/v1"))
  assert_true(local_model_url("http://[::1]:11434/v1"))
  assert_false(local_model_url("http://localhost:80.evil.com/v1"))
  assert_false(local_model_url("http://127.0.0.1.evil.com:80/v1"))
  assert_false(local_model_url("http://127.0.0.1:80@evil.com/v1"))
  assert_false(local_model_url("http://127.0.0.1/v1"))
  assert_false(local_model_url("https://127.0.0.1:11434/v1"))
  assert_false(local_model_url("http://192.168.1.5:11434/v1"))
}

///|
test "model urls reject private, loopback, metadata and ambiguous hosts" {
  assert_true(valid_model_url("http://127.0.0.1:11434/v1", "ollama"))
  assert_true(valid_model_url("https://api.example.com/v1", "openai-compatible"))
  assert_true(valid_model_url("https://8.8.8.8/v1", "openai-compatible"))
  assert_true(
    valid_model_url("https://[2001:4860:4860::8888]/v1", "openai-compatible"),
  )
  assert_false(valid_model_url("http://192.168.1.8/v1", "openai-compatible"))
  assert_false(valid_model_url("https://api/v1", "openai-compatible"))
  assert_false(valid_model_url("https://169.254.169.254/latest", "openai-compatible"))
  assert_false(valid_model_url("https://127.0.0.1/v1", "openai-compatible"))
  assert_false(valid_model_url("https://localhost/v1", "openai-compatible"))
  assert_false(valid_model_url("https://localhost./v1", "openai-compatible"))
  assert_false(valid_model_url("https://[::1]/v1", "openai-compatible"))
  assert_false(valid_model_url("https://10.0.0.5/v1", "openai-compatible"))
  assert_false(valid_model_url("https://172.16.0.1/v1", "openai-compatible"))
  assert_false(valid_model_url("https://192.168.1.10/v1", "openai-compatible"))
  assert_false(valid_model_url("https://[::ffff:169.254.169.254]/v1", "openai-compatible"))
  assert_false(valid_model_url("https://[fe80::1]/v1", "openai-compatible"))
  assert_false(valid_model_url("https://[fd00::1]/v1", "openai-compatible"))
  assert_false(valid_model_url("https://2130706433/v1", "openai-compatible"))
  assert_false(valid_model_url("https://0x7f000001/v1", "openai-compatible"))
  assert_false(valid_model_url("https://0177.0.0.1/v1", "openai-compatible"))
  assert_false(valid_model_url("https://127.1/v1", "openai-compatible"))
  assert_false(valid_model_url("https://127.0.0.1.5/v1", "openai-compatible"))
  assert_false(valid_model_url("https://metadata.google.internal/v1", "openai-compatible"))
  assert_false(valid_model_url("https://api.example.com@evil.com/v1", "openai-compatible"))
  assert_false(valid_model_url("https://api.example.com/v1?key=1", "openai-compatible"))
  assert_false(valid_model_url("https://api.example.com/v1#frag", "openai-compatible"))
  assert_false(valid_model_url("http://api.example.com/v1", "openai-compatible"))
}

///|
test "service urls keep internal https but deny metadata and loopback" {
  let previous = @env.get_env_var("MB_MODE")
  @env.unset_env_var("MB_MODE")
  assert_true(internal_service_url("https://erp.example.com"))
  assert_true(internal_service_url("https://10.0.0.5:8443/api"))
  assert_true(internal_service_url("https://192.168.10.20/api"))
  assert_false(internal_service_url("https://169.254.169.254/latest"))
  assert_false(internal_service_url("https://127.0.0.1/api"))
  assert_false(internal_service_url("https://localhost/api"))
  assert_false(internal_service_url("https://[::1]/api"))
  assert_false(internal_service_url("https://metadata.google.internal/api"))
  assert_false(internal_service_url("http://192.168.10.20/api"))
  assert_false(internal_service_url("https://erp.example.com/api?x=1"))
  assert_false(internal_service_url("https://erp.example.com/api#frag"))
  assert_false(internal_service_url("https://user@erp.example.com/api"))
  match previous {
    Some(value) => @env.set_env_var("MB_MODE", value)
    None => ()
  }
}

///|
test "oauth introspection url keeps https service hosts and blocks loopback metadata" {
  assert_true(oauth_introspect_url_valid("https://idp.example.com/introspect"))
  assert_true(oauth_introspect_url_valid("https://10.0.0.5/introspect"))
  assert_true(oauth_introspect_url_valid("https://[2001:4860:4860::8888]/introspect"))
  assert_false(oauth_introspect_url_valid("http://idp.example.com/introspect"))
  assert_false(oauth_introspect_url_valid("https://127.0.0.1/introspect"))
  assert_false(oauth_introspect_url_valid("https://localhost/introspect"))
  assert_false(oauth_introspect_url_valid("https://[::1]/introspect"))
  assert_false(oauth_introspect_url_valid("https://169.254.169.254/latest/meta-data"))
  assert_false(oauth_introspect_url_valid("https://metadata.google.internal/introspect"))
  assert_false(oauth_introspect_url_valid("https://user:pass@idp.example.com/introspect"))
  assert_false(oauth_introspect_url_valid("https://idp.example.com/introspect?x=1"))
  assert_false(oauth_introspect_url_valid("https://idp.example.com/introspect#frag"))
  assert_false(oauth_introspect_url_valid("https://idp.example.com\\@evil.com/introspect"))
  // OIDC issuers (including MB_OIDC_ISSUER overrides) share the same policy
  // and length bound while allowing a tenant path segment.
  assert_true(oidc_issuer_valid("https://idp.example.com"))
  assert_true(oidc_issuer_valid("https://idp.example.com/tenant/v2.0"))
  assert_true(oidc_issuer_valid("https://10.0.0.5/tenant"))
  assert_false(oidc_issuer_valid(""))
  assert_false(oidc_issuer_valid("http://idp.example.com"))
  assert_false(oidc_issuer_valid("https://127.0.0.1"))
  assert_false(oidc_issuer_valid("https://localhost"))
  assert_false(oidc_issuer_valid("https://169.254.169.254"))
  assert_false(oidc_issuer_valid("https://user:pass@idp.example.com"))
  assert_false(oidc_issuer_valid("https://idp.example.com?x=1"))
  assert_false(oidc_issuer_valid("https://idp.example.com#frag"))
  assert_false(oidc_issuer_valid("https://idp.example.com/" + "a".repeat(600)))
}

///|
test "test mode still allows loopback http for local fixtures" {
  let previous = @env.get_env_var("MB_MODE")
  @env.set_env_var("MB_MODE", "test")
  assert_true(internal_service_url("http://127.0.0.1:4310/api"))
  assert_true(internal_service_url("http://localhost:4310/api"))
  assert_true(internal_service_url("http://[::1]:4310/api"))
  assert_true(internal_service_url("http://192.168.10.20:8080/api"))
  assert_true(internal_service_url("http://10.0.0.5/api"))
  assert_true(internal_service_url("http://172.16.0.1/api"))
  assert_false(internal_service_url("http://127.0.0.1.evil.com:4310/api"))
  assert_false(internal_service_url("http://172.32.0.1/api"))
  assert_false(internal_service_url("http://169.254.169.254/latest"))
  assert_false(internal_service_url("http://127.0.0.1/api"))
  assert_true(valid_model_url("http://127.0.0.1:9002/v1", "openai-compatible"))
  assert_false(
    valid_model_url("http://127.0.0.1.evil.com:9002/v1", "openai-compatible"),
  )
  match previous {
    Some(value) => @env.set_env_var("MB_MODE", value)
    None => @env.unset_env_var("MB_MODE")
  }
}

///|
test "connector, remote endpoint and worker urls reuse the same host policy" {
  let previous = @env.get_env_var("MB_MODE")
  @env.unset_env_var("MB_MODE")
  assert_true(remote_endpoint_valid("https://erp.example.com/api"))
  assert_false(remote_endpoint_valid("https://user:pass@erp.example.com"))
  assert_false(remote_endpoint_valid("https://erp.example.com/path?x=1"))
  assert_false(remote_endpoint_valid("https://erp.example.com/path#frag"))
  assert_false(remote_endpoint_valid("http://erp.example.com"))
  assert_false(remote_endpoint_valid("https://169.254.169.254/api"))
  assert_false(remote_endpoint_valid("https://127.0.0.1/api"))
  assert_true(connector_url_valid("https://erp.example.com"))
  assert_true(connector_url_valid("https://10.1.2.3/erp"))
  assert_false(connector_url_valid("https://169.254.169.254/erp"))
  assert_false(connector_url_valid("https://localhost/erp"))
  assert_false(connector_url_valid("http://erp.example.com"))
  assert_true(remote_worker_url_valid("http://remote-worker:3211"))
  assert_true(remote_worker_url_valid("http://127.0.0.1:3211"))
  assert_true(remote_worker_url_valid("https://worker.example.com"))
  assert_false(remote_worker_url_valid("http://127.0.0.1.evil.com:3211"))
  assert_false(remote_worker_url_valid("http://evil.example.com:3211"))
  assert_false(remote_worker_url_valid("https://169.254.169.254"))
  @env.set_env_var("MB_MODE", "test")
  assert_true(connector_url_valid("http://127.0.0.1:9000/erp"))
  assert_true(remote_endpoint_valid("http://127.0.0.1:3212"))
  assert_false(connector_url_valid("http://127.0.0.1.evil.com:9000/erp"))
  match previous {
    Some(value) => @env.set_env_var("MB_MODE", value)
    None => @env.unset_env_var("MB_MODE")
  }
}

///|
test "url parsing normalizes hosts and preserves scheme and port" {
  match parse_url_target("HTTPS://API.EXAMPLE.COM.:443/v1") {
    Some(target) => {
      assert_eq(target.scheme, "https")
      assert_eq(target.host, "api.example.com")
      assert_eq(target.port, 443)
    }
    None => fail("expected valid url")
  }
  match parse_url_target("https://[2001:DB8::1]:8443/x") {
    Some(target) => {
      assert_eq(target.host, "2001:db8::1")
      assert_eq(target.port, 8443)
    }
    None => fail("expected valid ipv6 url")
  }
  assert_true(parse_url_target("https://user:pass@api.example.com/v1") is None)
  assert_true(parse_url_target("https://api.example.com:70000/v1") is None)
}
