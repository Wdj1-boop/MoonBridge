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
async fn introspect(req : @http.RequestHeader) -> Json {
  let h = header(req, "Authorization")
  check(
    h.has_prefix("Bearer ") && h.length() > 7 && h.length() <= 8192,
    401,
    "TOKEN_REQUIRED",
  )
  let url = env("MB_INTROSPECT_URL")
  let issuer = env("MB_ISSUER")
  let introspectSecret = env_secret("MB_INTROSPECT_SECRET", "OAUTH_UNAVAILABLE")
  check(
    issuer.has_prefix("https://") &&
    oauth_introspect_url_valid(url) &&
    introspectSecret.length() >= 16,
    503,
    "OAUTH_UNAVAILABLE",
  )
  let basic = @base64.encode(
    @utf8.encode(
      @percent.encode(env("MB_INTROSPECT_ID")) +
      ":" +
      @percent.encode(introspectSecret),
    ),
  )
  let info = try {
    @async.with_timeout(4000, () => {
    let proxy = outbound_proxy(OutboundService, url)
    let conn = @http.post_stream(url, headers={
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
