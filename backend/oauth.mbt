///|
fn resource_metadata() -> Json raise {
  let issuer = env("MB_ISSUER")
  check(issuer.has_prefix("https://"), 404, "MCP_NOT_CONFIGURED")
  {
    "resource": env("MB_ORIGIN") + "/mcp",
    "authorization_servers": [issuer],
    "scopes_supported": ["moonbridge"],
    "bearer_methods_supported": ["header"],
  }
}

// One client maps to exactly one agent for a given subject. No identity in tool input.

///|
priv struct OAuthIntrospectionConfig {
  url : String
  issuer : String
  id : String
  secret : String
}

///|
/// RFC 7662 introspection stays disabled when none of its variables are set.
/// Once any of URL, client id or secret is configured, the complete endpoint
/// must be valid (HTTPS identity provider issuer, URL policy, non-empty client
/// id and a secret of at least 16 characters); partial or malformed configuration makes
/// API startup fail closed instead of surfacing on the first production MCP
/// request. Error transport is still reported as `OAUTH_UNAVAILABLE` at runtime.
fn oauth_introspection_config() -> OAuthIntrospectionConfig raise {
  let url = env("MB_INTROSPECT_URL").trim().to_owned()
  let id = env("MB_INTROSPECT_ID")
  let secretConfigured = !@env.get_env_var("MB_INTROSPECT_SECRET")
    .unwrap_or("")
    .is_empty() ||
    !@env.get_env_var("MB_INTROSPECT_SECRET_FILE")
    .unwrap_or("")
    .is_empty()
  if url.is_empty() && id.trim().is_empty() && !secretConfigured {
    return { url: "", issuer: "", id: "", secret: "" }
  }
  let issuer = env("MB_ISSUER")
  let secret = env_secret("MB_INTROSPECT_SECRET", "OAUTH_CONFIG_INVALID")
  check(
    !url.is_empty() &&
    issuer.has_prefix("https://") &&
    control_free(issuer) &&
    oauth_introspect_url_valid(url) &&
    !id.trim().is_empty() &&
    id.length() <= 256 &&
    control_free(id) &&
    secret.length() >= 16 &&
    control_free(secret),
    503,
    "OAUTH_CONFIG_INVALID",
  )
  { url, issuer, id, secret }
}

///|
async fn introspect(req : @http.RequestHeader) -> Json {
  let h = header(req, "Authorization")
  check(
    h.has_prefix("Bearer ") && h.length() > 7 && h.length() <= 8192,
    401,
    "TOKEN_REQUIRED",
  )
  let config = oauth_introspection_config() catch {
    _ => raise Reject(503, "OAUTH_UNAVAILABLE")
  }
  check(!config.url.is_empty(), 503, "OAUTH_UNAVAILABLE")
  let issuer = config.issuer
  let basic = @base64.encode(
    @utf8.encode(
      @percent.encode(config.id) +
      ":" +
      @percent.encode(config.secret),
    ),
  )
  let info = try {
    @async.with_timeout(4000, () => {
    let proxy = outbound_proxy(OutboundService, config.url)
    let conn = @http.post_stream(config.url, headers={
      "Authorization": "Basic " + basic,
      "Content-Type": "application/x-www-form-urlencoded",
    }, proxy~)
    defer conn.close()
    conn.write(@utf8.encode("token=" + @percent.encode(h[7:])))
    let response = conn.end_request()
    check(response.code == 200, 503, "OAUTH_UNAVAILABLE")
    let buffer = @buffer.Buffer()
    while conn.read() is Some(chunk) {
      check(
        buffer.length() + chunk.length() <= 65536,
        502,
        "OAUTH_RESPONSE_LIMIT",
      )
      buffer.write_bytesview(chunk)
    }
      @json.parse(@utf8.decode(buffer.to_bytes()), reject_duplicate_keys=true)
    })
  } catch {
    _ => {
      check(false, 503, "OAUTH_UNAVAILABLE")
      @json.null
    }
  }
  let aud = env("MB_ORIGIN") + "/mcp"
  check(
    flag(info, "active") &&
    s(info, "iss") == issuer &&
    (s(info, "aud") == aud || strings(get(info, "aud")).contains(aud)) &&
    s(info, "scope").split(" ").any(x => x == "moonbridge"),
    401,
    "INVALID_TOKEN",
  )
  let binding = db(
    (
      #|select case when count(*)=1 then to_jsonb(min(id::text)) else null end from bridge.bindings
      #|where active and client<>'console' and agent<>'' and subject=$1::jsonb->>'subject' and client=$1::jsonb->>'client'
      #|and valid_until>now() and to_timestamp(($1::jsonb->>'exp')::double precision)>clock_timestamp()
    ),
    args={
      "subject": required(info, "sub"),
      "client": required(info, "client_id"),
      "exp": get(info, "exp"),
    },
  )
  check(str(binding) != "", 403, "DELEGATION_REQUIRED")
  { "id": binding, "subject": s(info, "sub"), "client": s(info, "client_id") }
}
