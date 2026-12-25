///|
/// Native OIDC/JWT access token verification for the MCP resource.
///
/// Production MCP clients present a bearer access token issued by an external
/// identity provider. `MB_INTROSPECT_URL` (RFC 7662) stays supported; when
/// `MB_OIDC_JWKS_URL` is configured the backend instead verifies the token
/// locally as an RS256 JWT (RFC 9068 JWT access tokens), following the same
/// contract the Web console already implements:
///   - issuer, audience, scope and expiry are required and fail closed;
///   - JWKS is fetched from an operator configured https endpoint through the
///     DNS pinned outbound transport, cached for a bounded window and only
///     served stale (bounded) when a refresh fails;
///   - keys smaller than 2048 bits, non RS256 algorithms and duplicate key ids
///     are rejected;
///   - the verified identity must map to exactly one active non-console
///     binding before a delegation context is issued.

///|
priv struct OidcJwk {
  n : @bigint.BigInt
  e : @bigint.BigInt
  size : Int32
}

///|
priv struct OidcJwks {
  keys : Map[String, OidcJwk]
}

///|
priv struct OidcConfig {
  jwks_url : String
  issuer : String
  audience : String
  scope : String
  client_claim : String
  subject_claim : String
  cache_ms : UInt64
  stale_ms : UInt64
}

///|
priv struct OidcJwt {
  claims : Json
  kid : String
  signing_input : String
  signature : Bytes
}

///|
priv struct OidcCacheEntry {
  jwks : OidcJwks
  fetched_ms : UInt64
}

///|
priv struct OidcCache {
  entries : Map[String, OidcCacheEntry]
}

///|
fn OidcCache::new() -> OidcCache {
  { entries: Map([]) }
}

///|
let oidc_cache : OidcCache = OidcCache::new()

///|
fn oidc_env_int(key : String, fallback : Int32) -> Int32 raise {
  match @env.get_env_var(key) {
    None => fallback
    Some(raw) => {
      let parsed : Int32 = @string.from_str(raw.trim()) catch {
        _ => raise Reject(503, "OAUTH_CONFIG_INVALID")
      }
      parsed
    }
  }
}

///|
fn oidc_valid_claim_name(value : String) -> Bool {
  !value.is_empty() &&
  value.length() <= 64 &&
  value.iter().all(c => {
    (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9') ||
    c == '_' ||
    c == '-' ||
    c == '.'
  })
}

///|
fn oidc_env_or(key : String, fallback : String) -> String {
  match @env.get_env_var(key) {
    Some(value) if !value.trim().is_empty() => value.trim().to_owned()
    _ => fallback
  }
}

///|
priv struct OidcTuning {
  audience : String
  scope : String
  client_claim : String
  subject_claim : String
  cache_ms : UInt64
  stale_ms : UInt64
}

///|
fn oidc_tuning_config() -> OidcTuning raise {
  let audience = oidc_env_or("MB_OIDC_AUDIENCE", env("MB_ORIGIN") + "/mcp")
  let scope = match @env.get_env_var("MB_OIDC_SCOPE") {
    Some(value) => value.trim().to_owned()
    None => "moonbridge"
  }
  let client_claim = oidc_env_or("MB_OIDC_CLIENT_CLAIM", "client_id")
  let subject_claim = oidc_env_or("MB_OIDC_SUBJECT_CLAIM", "sub")
  check(
    control_free(audience) &&
    !audience.is_empty() &&
    audience.length() <= 512 &&
    !scope.is_empty() &&
    scope.length() <= 128 &&
    control_free(scope) &&
    oidc_valid_claim_name(client_claim) &&
    oidc_valid_claim_name(subject_claim),
    503,
    "OAUTH_CONFIG_INVALID",
  )
  let cache_seconds = oidc_env_int("MB_OIDC_CACHE_SECONDS", 300)
  check(
    cache_seconds >= 30 && cache_seconds <= 3600,
    503,
    "OAUTH_CONFIG_INVALID",
  )
  let stale_seconds = oidc_env_int("MB_OIDC_STALE_IF_ERROR_SECONDS", 900)
  check(
    stale_seconds >= cache_seconds && stale_seconds <= 86400,
    503,
    "OAUTH_CONFIG_INVALID",
  )
  {
    audience,
    scope,
    client_claim,
    subject_claim,
    cache_ms: cache_seconds.to_uint64() * 1000UL,
    stale_ms: stale_seconds.to_uint64() * 1000UL,
  }
}

///|
/// Shared MCP OIDC tuning must be valid even while `MB_OIDC_JWKS_URL` is unset:
/// otherwise malformed audience/scope/claim/cache settings stay hidden until
/// local JWT verification is enabled later.
fn oidc_tuning_validate() -> Unit raise {
  ignore(oidc_tuning_config())
}

///|
fn oidc_config() -> OidcConfig raise {
  let jwks_url = env("MB_OIDC_JWKS_URL").trim().to_owned()
  let issuer = oidc_env_or("MB_OIDC_ISSUER", env("MB_ISSUER"))
  check(
    oidc_jwks_url_valid(jwks_url) && oidc_issuer_valid(issuer),
    503,
    "OAUTH_CONFIG_INVALID",
  )
  let tuning = oidc_tuning_config()
  {
    jwks_url,
    issuer,
    audience: tuning.audience,
    scope: tuning.scope,
    client_claim: tuning.client_claim,
    subject_claim: tuning.subject_claim,
    cache_ms: tuning.cache_ms,
    stale_ms: tuning.stale_ms,
  }
}

///|
fn oidc_b64url_decode(value : String) -> Bytes raise {
  check(
    !value.is_empty() &&
    value.length() <= 16384 &&
    value.length() % 4 != 1 &&
    !value.contains_char('='),
    401,
    "AUTH_INVALID",
  )
  @base64.decode(value, url_safe=true) catch {
    _ => raise Reject(401, "AUTH_INVALID")
  }
}

///|
fn oidc_json_object(value : Json) -> Unit raise {
  check(value is Object(_), 401, "AUTH_INVALID")
}

///|
fn oidc_parse_jwt(token : String) -> OidcJwt raise {
  check(!token.is_empty() && token.length() <= 16384, 401, "AUTH_INVALID")
  let parts = token.split(".").collect()
  check(parts.length() == 3, 401, "AUTH_INVALID")
  let header_bytes = oidc_b64url_decode(parts[0].to_owned())
  let payload_bytes = oidc_b64url_decode(parts[1].to_owned())
  let signature = oidc_b64url_decode(parts[2].to_owned())
  let header = @json.parse(
    @utf8.decode(header_bytes),
    reject_duplicate_keys=true,
  ) catch {
    _ => raise Reject(401, "AUTH_INVALID")
  }
  let claims = @json.parse(
    @utf8.decode(payload_bytes),
    reject_duplicate_keys=true,
  ) catch {
    _ => raise Reject(401, "AUTH_INVALID")
  }
  oidc_json_object(header)
  oidc_json_object(claims)
  check(s(header, "alg") == "RS256", 401, "AUTH_INVALID")
  check(!obj(header).contains("crit"), 401, "AUTH_INVALID")
  let kid = s(header, "kid")
  check(!kid.is_empty() && kid.length() <= 128 && control_free(kid), 401, "AUTH_INVALID")
  {
    claims,
    kid,
    signing_input: parts[0].to_owned() + "." + parts[1].to_owned(),
    signature,
  }
}

///|
fn oidc_rsa_verify(
  jwk : OidcJwk,
  signing_input : String,
  signature : Bytes,
) -> Bool {
  // RSASSA-PKCS1-v1_5 with SHA-256.
  if signature.length() != jwk.size || jwk.size < 256 {
    return false
  }
  let s = @bigint.BigInt::from_octets(signature[:])
  if s.is_zero() || s.compare(jwk.n) >= 0 {
    return false
  }
  let m = s.pow(jwk.e, modulus=jwk.n)
  let digest = @kernel.sha256_digest(@utf8.encode(signing_input)[:])
  let prefix : Array[Byte] = [
    0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04,
    0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
  ].map(x => x.to_byte())
  let em : Array[Byte] = [0L.to_byte(), 1L.to_byte()]
  let padding = jwk.size - 3 - prefix.length() - digest.length()
  if padding < 8 {
    return false
  }
  for _ in 0..<padding {
    em.push(0xFFL.to_byte())
  }
  em.push(0L.to_byte())
  for b in prefix {
    em.push(b)
  }
  for i in 0..<digest.length() {
    em.push(digest[i])
  }
  let expected = Bytes::from_array(em[:])
  let got = m.to_octets(length=jwk.size)
  if got.length() != expected.length() {
    return false
  }
  // Constant time comparison of the encoded message.
  let mut diff = 0
  for i in 0..<got.length() {
    diff = diff | (got[i].to_int() ^ expected[i].to_int())
  }
  diff == 0
}

///|
fn oidc_jwk_parse(key : Json) -> (String, OidcJwk)? raise {
  check(key is Object(_), 503, "AUTH_JWKS_UNAVAILABLE")
  if s(key, "kty") != "RSA" {
    return None
  }
  let key_use = s(key, "use")
  if key_use != "" && key_use != "sig" {
    return None
  }
  let alg = s(key, "alg")
  if alg != "" && alg != "RS256" {
    return None
  }
  let kid = s(key, "kid")
  check(
    !kid.is_empty() && kid.length() <= 128 && control_free(kid),
    503,
    "AUTH_JWKS_UNAVAILABLE",
  )
  let n_text = s(key, "n")
  let e_text = s(key, "e")
  check(
    !n_text.is_empty() &&
    n_text.length() <= 4096 &&
    !e_text.is_empty() &&
    e_text.length() <= 64,
    503,
    "AUTH_JWKS_UNAVAILABLE",
  )
  let n_bytes = @base64.decode(n_text, url_safe=true) catch {
    _ => raise Reject(503, "AUTH_JWKS_UNAVAILABLE")
  }
  let e_bytes = @base64.decode(e_text, url_safe=true) catch {
    _ => raise Reject(503, "AUTH_JWKS_UNAVAILABLE")
  }
  check(
    n_bytes.length() >= 256 &&
    n_bytes.length() <= 1024 &&
    n_bytes[0].to_int() != 0 &&
    e_bytes.length() >= 1 &&
    e_bytes.length() <= 8 &&
    e_bytes[0].to_int() != 0,
    503,
    "AUTH_JWKS_UNAVAILABLE",
  )
  let n = @bigint.BigInt::from_octets(n_bytes[:])
  let e = @bigint.BigInt::from_octets(e_bytes[:])
  let one = @bigint.BigInt::from_int(1)
  check(
    n.bit_length() >= 2048 &&
    n.bit_length() <= 8192 &&
    e.bit_length() >= 2 &&
    e.bit_length() <= 32 &&
    e.land(one).equal(one),
    503,
    "AUTH_JWKS_UNAVAILABLE",
  )
  Some((kid, { n, e, size: n_bytes.length() }))
}

///|
fn oidc_jwks_parse(value : Json) -> OidcJwks raise {
  let items = match get(value, "keys") {
    Array(items) => items
    _ => raise Reject(503, "AUTH_JWKS_UNAVAILABLE")
  }
  check(items.length() > 0 && items.length() <= 64, 503, "AUTH_JWKS_UNAVAILABLE")
  let keys : Map[String, OidcJwk] = Map([])
  for item in items {
    match oidc_jwk_parse(item) {
      Some((kid, key)) => {
        check(!keys.contains(kid), 503, "AUTH_JWKS_UNAVAILABLE")
        keys[kid] = key
      }
      None => ()
    }
  }
  check(!keys.is_empty(), 503, "AUTH_JWKS_UNAVAILABLE")
  { keys: keys }
}

///|
fn oidc_number(claims : Json, key : String) -> Double? {
  match get(claims, key) {
    Number(value, ..) => Some(value)
    _ => None
  }
}

///|
fn oidc_scope_has(claims : Json, required : String) -> Bool {
  if required.is_empty() {
    return true
  }
  let wanted = required.split(" ").collect().filter(x => !x.is_empty())
  let present : Array[String] = []
  match get(claims, "scope") {
    String(value) => {
      for token in value.split(" ") {
        present.push(token.to_owned())
      }
    }
    _ => ()
  }
  match get(claims, "scp") {
    Array(items) => {
      for item in items {
        if item is String(value) {
          present.push(value)
        }
      }
    }
    _ => ()
  }
  for scope in wanted {
    if !present.contains(scope.to_owned()) {
      return false
    }
  }
  true
}

///|
fn oidc_audience_has(claims : Json, audience : String) -> Bool {
  match get(claims, "aud") {
    String(value) => value == audience
    Array(items) => items.any(item => str(item) == audience)
    _ => false
  }
}

///|
fn oidc_claims_check(
  claims : Json,
  config : OidcConfig,
  now_ms : UInt64,
) -> Json raise {
  let now_seconds = now_ms.to_double() / 1000.0
  check(s(claims, "iss") == config.issuer, 401, "AUTH_INVALID")
  check(oidc_audience_has(claims, config.audience), 401, "AUTH_INVALID")
  let exp = match oidc_number(claims, "exp") {
    Some(value) if value > 0.0 && value <= 253402300799.0 => value
    _ => raise Reject(401, "AUTH_INVALID")
  }
  check(exp > now_seconds, 401, "AUTH_EXPIRED")
  match oidc_number(claims, "nbf") {
    Some(value) => check(value <= now_seconds + 30.0, 401, "AUTH_INVALID")
    None => ()
  }
  match oidc_number(claims, "iat") {
    Some(value) => check(value <= now_seconds + 30.0, 401, "AUTH_INVALID")
    None => ()
  }
  let subject = s(claims, config.subject_claim)
  let client = s(claims, config.client_claim)
  check(
    !subject.trim().is_empty() &&
    subject.length() <= 128 &&
    control_free(subject) &&
    !client.trim().is_empty() &&
    client.length() <= 128 &&
    control_free(client),
    401,
    "AUTH_INVALID",
  )
  check(oidc_scope_has(claims, config.scope), 401, "AUTH_INVALID")
  { "subject": subject, "client": client, "exp": get(claims, "exp") }
}

///|
fn oidc_verify_token(
  token : String,
  jwks : OidcJwks,
  config : OidcConfig,
  now_ms : UInt64,
) -> Json raise {
  let jwt = oidc_parse_jwt(token)
  let jwk = match jwks.keys.get(jwt.kid) {
    Some(key) => key
    None => raise Reject(401, "AUTH_INVALID")
  }
  check(
    oidc_rsa_verify(jwk, jwt.signing_input, jwt.signature),
    401,
    "AUTH_INVALID",
  )
  oidc_claims_check(jwt.claims, config, now_ms)
}

///|
/// Fresh cache lookup: only a key set fetched within `cache_ms` that already
/// contains the requested key id is reused.
fn oidc_cache_fresh(
  cache : OidcCache,
  config : OidcConfig,
  kid : String,
  now_ms : UInt64,
) -> OidcJwks? {
  match cache.entries.get(config.jwks_url) {
    Some(entry) =>
      if now_ms >= entry.fetched_ms &&
        now_ms - entry.fetched_ms <= config.cache_ms &&
        entry.jwks.keys.contains(kid) {
        Some(entry.jwks)
      } else {
        None
      }
    None => None
  }
}

///|
/// Parse and store a refreshed key set. A store is only accepted when parsed
/// keys pass the fail-closed JWKS parser.
fn oidc_cache_store(
  cache : OidcCache,
  config : OidcConfig,
  raw : Json,
  now_ms : UInt64,
) -> OidcJwks raise {
  let jwks = oidc_jwks_parse(raw)
  if !cache.entries.contains(config.jwks_url) &&
    cache.entries.length() >= 8 {
    cache.entries.clear()
  }
  cache.entries[config.jwks_url] = { jwks, fetched_ms: now_ms }
  jwks
}

///|
/// Bounded stale-if-error lookup: only a previously cached key set whose age
/// stays inside `stale_ms` can be served after a refresh failure.
fn oidc_cache_stale(
  cache : OidcCache,
  config : OidcConfig,
  now_ms : UInt64,
) -> OidcJwks? {
  match cache.entries.get(config.jwks_url) {
    Some(entry) =>
      if now_ms >= entry.fetched_ms &&
        now_ms - entry.fetched_ms <= config.stale_ms {
        Some(entry.jwks)
      } else {
        None
      }
    None => None
  }
}

///|
async fn oidc_fetch_jwks(url : String) -> Json raise {
  let proxy = outbound_proxy(OutboundService, url)
  let conn = @http.request_stream(
    @http.RequestMethod::Get,
    url,
    headers={ "Accept": "application/json" },
    proxy~,
  ) catch {
    _ => raise Reject(503, "AUTH_JWKS_UNAVAILABLE")
  }
  defer conn.close()
  let response = conn.end_request() catch {
    _ => raise Reject(503, "AUTH_JWKS_UNAVAILABLE")
  }
  check(response.code == 200, 503, "AUTH_JWKS_UNAVAILABLE")
  let buffer = @buffer.Buffer()
  while conn.read() is Some(chunk) {
    check(
      buffer.length() + chunk.length() <= 65536,
      503,
      "AUTH_JWKS_UNAVAILABLE",
    )
    buffer.write_bytesview(chunk)
  }
  check(buffer.length() > 0, 503, "AUTH_JWKS_UNAVAILABLE")
  @json.parse(
    @utf8.decode(buffer.to_bytes()),
    reject_duplicate_keys=true,
  ) catch {
    _ => raise Reject(503, "AUTH_JWKS_UNAVAILABLE")
  }
}

///|
async fn oidc_jwks_for(
  cache : OidcCache,
  config : OidcConfig,
  kid : String,
  now_ms : UInt64,
) -> OidcJwks raise {
  match oidc_cache_fresh(cache, config, kid, now_ms) {
    Some(jwks) => return jwks
    None => ()
  }
  let fetched = try {
    Some(oidc_fetch_jwks(config.jwks_url))
  } catch {
    _ => None
  }
  match fetched {
    Some(raw) => oidc_cache_store(cache, config, raw, now_ms)
    None =>
      match oidc_cache_stale(cache, config, now_ms) {
        Some(jwks) => jwks
        None => raise Reject(503, "AUTH_JWKS_UNAVAILABLE")
      }
  }
}

///|
fn oidc_binding_lookup(identity : Json) -> Json raise {
  let binding = db(
    (
      #|select case when count(*)=1 then to_jsonb(min(id::text)) else null end from bridge.bindings
      #|where active and client<>'console' and agent<>'' and subject=$1::jsonb->>'subject' and client=$1::jsonb->>'client'
      #|and valid_until>now() and to_timestamp(($1::jsonb->>'exp')::double precision)>clock_timestamp()
    ),
    args={
      "subject": required(identity, "subject"),
      "client": required(identity, "client"),
      "exp": get(identity, "exp"),
    },
  )
  check(str(binding) != "", 403, "DELEGATION_REQUIRED")
  {
    "id": binding,
    "subject": s(identity, "subject"),
    "client": s(identity, "client"),
  }
}

///|
async fn oidc_identity(req : @http.RequestHeader) -> Json raise {
  let h = header(req, "Authorization")
  check(
    h.has_prefix("Bearer ") && h.length() > 7 && h.length() <= 16384,
    401,
    "TOKEN_REQUIRED",
  )
  let token = h[7:].to_owned()
  let config = oidc_config()
  let jwt = oidc_parse_jwt(token)
  let now_ms = @env.now()
  let jwks = oidc_jwks_for(oidc_cache, config, jwt.kid, now_ms)
  let claims = oidc_verify_token(token, jwks, config, now_ms)
  oidc_binding_lookup(claims)
}

///|
/// Select the external identity source for `/mcp` production requests.
/// Introspection (RFC 7662) stays the default. When `MB_OIDC_JWKS_URL` is
/// configured, JWT-shaped tokens are verified locally; opaque tokens still
/// use introspection when it is configured, otherwise they are rejected.
async fn external_identity(req : @http.RequestHeader) -> Json raise {
  let oidc_enabled = !env("MB_OIDC_JWKS_URL").trim().is_empty()
  let introspect_enabled = !env("MB_INTROSPECT_URL").is_empty()
  let h = header(req, "Authorization")
  let token = if h.has_prefix("Bearer ") && h.length() > 7 {
    h[7:].to_owned()
  } else {
    ""
  }
  if oidc_enabled &&
    (token.split(".").count() == 2 || !introspect_enabled) {
    oidc_identity(req)
  } else {
    introspect(req)
  }
}
