///|
/// Native OIDC Authorization Code + PKCE login orchestration.
///
/// The API acts as a first-party OIDC client for the interactive console:
///   - `GET /api/v1/auth/oidc/login` creates a single-use state, nonce and
///     PKCE S256 verifier, stores them in `bridge.oidc_login_states` (the state
///     itself is stored only as a SHA-256 digest), binds the browser with an
///     HttpOnly SameSite=Lax cookie and redirects to the IdP authorization
///     endpoint;
///   - `GET /api/v1/auth/oidc/callback` consumes the state atomically (single
///     use, bounded TTL), exchanges the code at the token endpoint over the
///     DNS pinned outbound transport, verifies the RS256 ID token (issuer,
///     audience/client, azp, expiry, nonce and the configured login claim)
///     against the cached JWKS, requires an active console binding for the
///     resolved identity, then issues an opaque HttpOnly session cookie whose
///     token is stored hashed in `bridge.oidc_sessions` and redirects to a
///     validated local path;
///   - `POST /api/v1/auth/oidc/logout` revokes the session and clears the
///     cookie.
///
/// Configuration is fail closed: partial, unsafe or unbounded settings are
/// rejected at startup (`OAUTH_CONFIG_INVALID`) instead of silently disabling
/// interactive login. A lone client secret (variable or `_FILE`) counts as a
/// login setting so it also fails startup rather than being ignored. When no
/// login setting is present the endpoints answer `OAUTH_LOGIN_DISABLED` and
/// the legacy proxy/bearer paths are unchanged.

///|
priv struct OidcLoginConfig {
  origin : String
  authorize_url : String
  token_url : String
  jwks_url : String
  issuer : String
  client_id : String
  client_secret : String
  redirect_url : String
  scope : String
  subject_claim : String
  post_path : String
  login_ttl_seconds : Int32
  session_ttl_seconds : Int32
  cache_ms : UInt64
  stale_ms : UInt64
}

///|
const OIDC_LOGIN_STATE_COOKIE : String = "mb_oidc_state"

///|
const OIDC_LOGIN_SESSION_COOKIE : String = "mb_session"

///|
fn oidc_login_visible(value : String, min : Int32, max : Int32) -> Bool {
  value.length() >= min &&
  value.length() <= max &&
  value.iter().all(c => {
    let code = c.to_int()
    code > 32 && code < 127
  })
}

///|
fn oidc_login_origin() -> String {
  let origin = env("MB_ORIGIN").trim().to_owned()
  if origin.has_suffix("/") {
    origin[:origin.length() - 1].to_owned()
  } else {
    origin
  }
}

///|
fn oidc_login_enabled() -> Bool {
  !env("MB_OIDC_AUTHORIZE_URL").trim().is_empty() ||
  !env("MB_OIDC_TOKEN_URL").trim().is_empty() ||
  !env("MB_OIDC_LOGIN_CLIENT_ID").trim().is_empty() ||
  !env("MB_OIDC_LOGIN_CLIENT_SECRET").is_empty() ||
  !env("MB_OIDC_LOGIN_CLIENT_SECRET_FILE").is_empty()
}

///|
fn oidc_login_scope_valid(scope : String) -> Bool {
  if scope.is_empty() || scope.length() > 256 || !control_free(scope) {
    return false
  }
  let mut has_openid = false
  let mut token_len = 0
  for c in scope.to_array() {
    let code = c.to_int()
    if code == 32 {
      if token_len == 0 {
        return false
      }
      token_len = 0
    } else if code > 32 && code < 127 {
      token_len += 1
    } else {
      return false
    }
  }
  if token_len == 0 {
    return false
  }
  for part in scope.split(" ") {
    if part.to_owned() == "openid" {
      has_openid = true
    }
  }
  has_openid
}

///|
/// Only same-origin absolute paths are accepted as post-login targets; the
/// API auth prefix is rejected so a crafted redirect cannot loop the login.
fn oidc_safe_redirect_path(path : String) -> Bool {
  path.length() >= 1 &&
  path.length() <= 512 &&
  path.get_char(0) == Some('/') &&
  !path.has_prefix("//") &&
  !path.has_prefix("/api/v1/auth/oidc/") &&
  !path.contains("\\") &&
  path.iter().all(c => {
    let code = c.to_int()
    code > 32 && code != 127
  })
}

///|
fn oidc_login_config() -> OidcLoginConfig raise {
  if !oidc_login_enabled() {
    raise Reject(503, "OAUTH_LOGIN_DISABLED")
  }
  let origin = oidc_login_origin()
  let authorize_url = env("MB_OIDC_AUTHORIZE_URL").trim().to_owned()
  let token_url = env("MB_OIDC_TOKEN_URL").trim().to_owned()
  let jwks_url = env("MB_OIDC_JWKS_URL").trim().to_owned()
  let issuer = oidc_env_or("MB_OIDC_ISSUER", env("MB_ISSUER"))
  let client_id = env("MB_OIDC_LOGIN_CLIENT_ID").trim().to_owned()
  let client_secret = env_secret("MB_OIDC_LOGIN_CLIENT_SECRET", "OAUTH_CONFIG_INVALID").trim().to_owned()
  let scope = match @env.get_env_var("MB_OIDC_LOGIN_SCOPE") {
    Some(value) if !value.trim().is_empty() => value.trim().to_owned()
    _ => "openid profile email"
  }
  let subject_claim = oidc_env_or(
    "MB_OIDC_LOGIN_SUBJECT_CLAIM",
    "preferred_username",
  )
  let post_path = match @env.get_env_var("MB_OIDC_LOGIN_POST_PATH") {
    Some(value) if !value.trim().is_empty() => value.trim().to_owned()
    _ => "/"
  }
  let origin_valid = oidc_jwks_url_valid(origin) &&
    (origin.has_prefix("https://") || env("MB_MODE") == "test")
  check(
    origin_valid &&
    oidc_jwks_url_valid(authorize_url) &&
    oidc_jwks_url_valid(token_url) &&
    oidc_jwks_url_valid(jwks_url) &&
    issuer.has_prefix("https://") &&
    control_free(issuer) &&
    issuer.length() <= 512 &&
    oidc_login_visible(client_id, 1, 128) &&
    (client_secret.is_empty() || oidc_login_visible(client_secret, 16, 512)) &&
    oidc_login_scope_valid(scope) &&
    oidc_valid_claim_name(subject_claim) &&
    oidc_safe_redirect_path(post_path),
    503,
    "OAUTH_CONFIG_INVALID",
  )
  let login_ttl_seconds = oidc_env_int("MB_OIDC_LOGIN_TTL_SECONDS", 300)
  let session_ttl_seconds = oidc_env_int("MB_OIDC_SESSION_TTL_SECONDS", 3600)
  let cache_seconds = oidc_env_int("MB_OIDC_CACHE_SECONDS", 300)
  let stale_seconds = oidc_env_int("MB_OIDC_STALE_IF_ERROR_SECONDS", 900)
  check(
    login_ttl_seconds >= 60 &&
    login_ttl_seconds <= 900 &&
    session_ttl_seconds >= 300 &&
    session_ttl_seconds <= 86400 &&
    cache_seconds >= 30 &&
    cache_seconds <= 3600 &&
    stale_seconds >= cache_seconds &&
    stale_seconds <= 86400,
    503,
    "OAUTH_CONFIG_INVALID",
  )
  {
    origin,
    authorize_url,
    token_url,
    jwks_url,
    issuer,
    client_id,
    client_secret,
    redirect_url: origin + "/api/v1/auth/oidc/callback",
    scope,
    subject_claim,
    post_path,
    login_ttl_seconds,
    session_ttl_seconds,
    cache_ms: cache_seconds.to_uint64() * 1000UL,
    stale_ms: stale_seconds.to_uint64() * 1000UL,
  }
}

///|
fn oidc_login_random(bytes : Int32) -> String raise {
  match @env.rand(bytes) {
    Some(raw) => @base64.encode(raw[:], url_safe=true, padding=false)
    None => raise Reject(503, "OAUTH_UNAVAILABLE")
  }
}

///|
/// RFC 7636 S256 code challenge.
fn oidc_pkce_challenge(verifier : String) -> String {
  @base64.encode(
    @kernel.sha256_digest(@utf8.encode(verifier)[:]),
    url_safe=true,
    padding=false,
  )
}

///|
fn oidc_login_authorize_url(
  config : OidcLoginConfig,
  state : String,
  nonce : String,
  challenge : String,
) -> String {
  config.authorize_url +
  "?response_type=code" +
  "&client_id=" +
  @percent.encode(config.client_id) +
  "&redirect_uri=" +
  @percent.encode(config.redirect_url) +
  "&scope=" +
  @percent.encode(config.scope) +
  "&state=" +
  @percent.encode(state) +
  "&nonce=" +
  @percent.encode(nonce) +
  "&code_challenge=" +
  @percent.encode(challenge) +
  "&code_challenge_method=S256"
}

///|
fn oidc_form_decode(raw : StringView) -> String raise {
  // Authorization response parameters use application/x-www-form-urlencoded,
  // where `+` denotes a space; state and nonce are base64url so this only
  // affects values such as an opaque authorization code.
  let text = raw.to_owned()
  let normalized = if text.contains("+") {
    text.split("+").collect().map(part => part.to_owned()).join(" ")
  } else {
    text
  }
  @percent.decode(normalized) catch {
    _ => raise Reject(400, "OAUTH_CALLBACK_INVALID")
  }
}

///|
fn oidc_query_params(path : String) -> Map[String, String] raise {
  let params : Map[String, String] = Map([])
  let query = match path.split_once("?") {
    Some((_, value)) => value.to_owned()
    None => return params
  }
  let mut count = 0
  for raw in query.split("&") {
    let part = raw.to_owned()
    if part.is_empty() {
      continue
    }
    count += 1
    check(count <= 16, 400, "OAUTH_CALLBACK_INVALID")
    let (raw_key, raw_value) = match part.split_once("=") {
      Some((key, value)) => (key, value)
      None => (part, part[:0])
    }
    check(
      raw_key.length() >= 1 && raw_key.length() <= 64 && raw_value.length() <= 2048,
      400,
      "OAUTH_CALLBACK_INVALID",
    )
    let key = oidc_form_decode(raw_key)
    let value = oidc_form_decode(raw_value)
    check(
      key.length() >= 1 && key.length() <= 64 && value.length() <= 2048,
      400,
      "OAUTH_CALLBACK_INVALID",
    )
    check(!params.contains(key), 400, "OAUTH_CALLBACK_INVALID")
    params[key] = value
  }
  params
}

///|
fn oidc_cookie_value(cookie_header : String, name : String) -> String? {
  let mut found : String? = None
  for raw in cookie_header.split(";") {
    let part = raw.to_owned()
    let trimmed = part.trim()
    if trimmed.is_empty() {
      continue
    }
    match trimmed.split_once("=") {
      Some((raw_key, raw_value)) => {
        if raw_key.to_owned().trim() == name {
          let value = raw_value.to_owned().trim().to_owned()
          if found is Some(_) {
            return None
          }
          if !oidc_login_visible(value, 1, 512) {
            return None
          }
          found = Some(value)
        }
      }
      None => ()
    }
  }
  found
}

///|
fn oidc_login_constant_eq(a : String, b : String) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut diff = 0
  for i in 0..<a.length() {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
}

///|
fn oidc_login_redirect_with_error(path : String, code : String) -> String {
  path +
  (if path.contains("?") {
    "&"
  } else {
    "?"
  }) +
  "auth_error=" +
  @percent.encode(code)
}

///|
fn oidc_login_cookie(
  name : String,
  value : String,
  max_age : Int64,
  secure : Bool,
  path : String,
) -> @http.Cookie {
  @http.Cookie::Cookie(
    name,
    value,
    path=path,
    max_age=max_age,
    secure=secure,
    http_only=true,
    extensions=["SameSite=Lax"],
  )
}

///|
async fn oidc_login_send_redirect(
  conn : @http.ServerConnection,
  location : String,
  cookies : Array[@http.Cookie],
) -> Unit {
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Location": location,
    "Cache-Control": "no-store",
    "Content-Length": "0",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
  }
  conn.send_response(302, "Found", extra_headers=headers, cookies=cookies) catch {
    _ => ()
  }
  conn.end_response() catch { _ => () }
}

///|
async fn oidc_login_send_json(
  conn : @http.ServerConnection,
  status : Int32,
  body : Json,
  cookies : Array[@http.Cookie],
) -> Unit {
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
  }
  conn.send_response(
    status,
    if status < 400 {
      "OK"
    } else {
      "Error"
    },
    extra_headers=headers,
    cookies=cookies,
  ) catch {
    _ => ()
  }
  conn.text.write(body.stringify()) catch { _ => () }
  conn.end_response() catch { _ => () }
}

///|
fn oidc_login_store_state(
  state : String,
  nonce : String,
  verifier : String,
  redirect_path : String,
  ttl_seconds : Int32,
) -> Unit raise {
  ignore(
    db(
      "delete from bridge.oidc_login_states where expires_at<clock_timestamp()",
    ),
  )
  ignore(
    db("delete from bridge.oidc_sessions where expires_at<clock_timestamp()"),
  )
  ignore(
    db(
      (
        #|insert into bridge.oidc_login_states(state_hash,nonce,code_verifier,redirect_path,expires_at)
        #|values(sha256(convert_to($1::jsonb->>'state','UTF8')),$1::jsonb->>'nonce',$1::jsonb->>'verifier',$1::jsonb->>'redirect',
        #|clock_timestamp()+make_interval(secs=>($1::jsonb->>'ttl')::int))
      ),
      args={
        "state": state,
        "nonce": nonce,
        "verifier": verifier,
        "redirect": redirect_path,
        "ttl": ttl_seconds,
      },
    ),
  )
}

///|
/// Single-use state consumption: only an unexpired, unconsumed state row is
/// updated, so replayed or concurrent callbacks receive no row.
fn oidc_login_consume_state(state : String) -> Json raise {
  let row = db(
    (
      #|update bridge.oidc_login_states set consumed_at=clock_timestamp()
      #|where state_hash=sha256(convert_to($1::jsonb->>'state','UTF8'))
      #|and consumed_at is null and expires_at>clock_timestamp()
      #|returning jsonb_build_object('nonce',nonce,'codeVerifier',code_verifier,'redirectPath',redirect_path)
    ),
    args={ "state": state },
  )
  check(row != @json.null, 400, "OAUTH_STATE_INVALID")
  row
}

///|
fn oidc_login_require_binding(subject : String) -> Unit raise {
  let count = db(
    "select to_jsonb(count(*)) from bridge.bindings where subject=$1::jsonb->>'subject' and active and client='console' and agent='' and valid_until>clock_timestamp()",
    args={ "subject": subject },
  )
  match count {
    Number(value, ..) => check(value >= 1.0, 403, "LOGIN_NOT_PROVISIONED")
    _ => raise Reject(403, "LOGIN_NOT_PROVISIONED")
  }
}

///|
fn oidc_login_session_create(
  token : String,
  subject : String,
  ttl_seconds : Int32,
) -> Unit raise {
  ignore(
    db(
      (
        #|insert into bridge.oidc_sessions(token_hash,subject,expires_at)
        #|values(sha256(convert_to($1::jsonb->>'token','UTF8')),$1::jsonb->>'subject',
        #|clock_timestamp()+make_interval(secs=>($1::jsonb->>'ttl')::int))
      ),
      args={ "token": token, "subject": subject, "ttl": ttl_seconds },
    ),
  )
}

///|
fn oidc_login_session_subject(token : String) -> String raise {
  let row = db(
    "select to_jsonb(s.subject) from bridge.oidc_sessions s where s.token_hash=sha256(convert_to($1::jsonb->>'token','UTF8')) and s.expires_at>clock_timestamp()",
    args={ "token": token },
  )
  check(row != @json.null, 401, "LOGIN_REQUIRED")
  str(row)
}

///|
fn oidc_login_session_revoke(token : String) -> Unit raise {
  ignore(
    db(
      "delete from bridge.oidc_sessions where token_hash=sha256(convert_to($1::jsonb->>'token','UTF8'))",
      args={ "token": token },
    ),
  )
}

///|
/// Session cookie lookup used by `authenticate`. Malformed or absent cookies
/// return `None`; only a structurally valid token reaches the store.
fn oidc_login_session_from_cookie(cookie_header : String) -> String? {
  match oidc_cookie_value(cookie_header, OIDC_LOGIN_SESSION_COOKIE) {
    Some(value) if oidc_login_visible(value, 32, 128) => Some(value)
    _ => None
  }
}

///|
fn oidc_login_session_token(req : @http.RequestHeader) -> String? {
  oidc_login_session_from_cookie(header(req, "Cookie"))
}

///|
/// Validate ID token claims after signature verification. Returns the login
/// subject resolved from the configured claim.
fn oidc_login_claims_subject(
  config : OidcLoginConfig,
  claims : Json,
  nonce : String,
  now_ms : UInt64,
) -> String raise {
  let now_seconds = now_ms.to_double() / 1000.0
  check(s(claims, "iss") == config.issuer, 401, "AUTH_INVALID")
  let audience = match get(claims, "aud") {
    String(value) => value == config.client_id
    Array(items) => items.any(item => str(item) == config.client_id)
    _ => false
  }
  check(audience, 401, "AUTH_INVALID")
  match get(claims, "aud") {
    Array(items) if items.length() > 1 =>
      check(s(claims, "azp") == config.client_id, 401, "AUTH_INVALID")
    _ => ()
  }
  let exp = match oidc_number(claims, "exp") {
    // 9999-12-31T23:59:59Z; reject non-numeric or absurd expiry claims.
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
  let subject = s(claims, "sub")
  check(
    !subject.trim().is_empty() &&
    subject.length() <= 256 &&
    control_free(subject),
    401,
    "AUTH_INVALID",
  )
  let got_nonce = s(claims, "nonce")
  check(
    !nonce.is_empty() && !got_nonce.is_empty() && oidc_login_constant_eq(got_nonce, nonce),
    401,
    "AUTH_INVALID",
  )
  let username = s(claims, config.subject_claim)
  check(
    !username.trim().is_empty() &&
    username.length() <= 128 &&
    control_free(username) &&
    username.trim().to_owned() == username,
    401,
    "AUTH_INVALID",
  )
  username
}

///|
async fn oidc_login_verify_id_token(
  config : OidcLoginConfig,
  token : String,
  nonce : String,
  now_ms : UInt64,
) -> String raise {
  let jwt = oidc_parse_jwt(token)
  let oidc : OidcConfig = {
    jwks_url: config.jwks_url,
    issuer: config.issuer,
    audience: config.client_id,
    scope: "",
    client_claim: "client_id",
    subject_claim: "sub",
    cache_ms: config.cache_ms,
    stale_ms: config.stale_ms,
  }
  let jwks = oidc_jwks_for(oidc_cache, oidc, jwt.kid, now_ms)
  let jwk = match jwks.keys.get(jwt.kid) {
    Some(key) => key
    None => raise Reject(401, "AUTH_INVALID")
  }
  check(
    oidc_rsa_verify(jwk, jwt.signing_input, jwt.signature),
    401,
    "AUTH_INVALID",
  )
  oidc_login_claims_subject(config, jwt.claims, nonce, now_ms)
}

///|
async fn oidc_login_exchange_code(
  config : OidcLoginConfig,
  code : String,
  verifier : String,
) -> String raise {
  let basic_auth = if config.client_secret.is_empty() {
    ""
  } else {
    "Basic " +
    @base64.encode(
      @utf8.encode(
        @percent.encode(config.client_id) +
        ":" +
        @percent.encode(config.client_secret),
      ),
    )
  }
  let mut form = "grant_type=authorization_code" +
    "&code=" +
    @percent.encode(code) +
    "&redirect_uri=" +
    @percent.encode(config.redirect_url) +
    "&code_verifier=" +
    @percent.encode(verifier)
  if config.client_secret.is_empty() {
    form = form + "&client_id=" + @percent.encode(config.client_id)
  }
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "application/x-www-form-urlencoded",
    "Accept": "application/json",
  }
  if !basic_auth.is_empty() {
    headers["Authorization"] = basic_auth
  }
  let response = try {
    @async.with_timeout(5000, () => {
      let proxy = outbound_proxy(OutboundService, config.token_url)
      let conn = @http.post_stream(config.token_url, headers~, proxy~) catch {
        _ => raise Reject(502, "OAUTH_TOKEN_EXCHANGE_FAILED")
      }
      defer conn.close()
      conn.write(@utf8.encode(form)) catch {
        _ => raise Reject(502, "OAUTH_TOKEN_EXCHANGE_FAILED")
      }
      let reply = conn.end_request() catch {
        _ => raise Reject(502, "OAUTH_TOKEN_EXCHANGE_FAILED")
      }
      let buffer = @buffer.Buffer()
      while conn.read() is Some(chunk) {
        check(
          buffer.length() + chunk.length() <= 65536,
          502,
          "OAUTH_TOKEN_RESPONSE_LIMIT",
        )
        buffer.write_bytesview(chunk)
      }
      (reply.code, @utf8.decode(buffer.to_bytes()))
    })
  } catch {
    Reject(code, reason) => raise Reject(code, reason)
    _ => raise Reject(502, "OAUTH_TOKEN_EXCHANGE_FAILED")
  }
  check(response.0 == 200, 502, "OAUTH_TOKEN_EXCHANGE_FAILED")
  let parsed = @json.parse(response.1, reject_duplicate_keys=true) catch {
    _ => raise Reject(502, "OAUTH_TOKEN_EXCHANGE_FAILED")
  }
  check(parsed is Object(_), 502, "OAUTH_TOKEN_EXCHANGE_FAILED")
  let id_token = s(parsed, "id_token")
  check(
    !id_token.is_empty() && id_token.length() <= 16384,
    502,
    "OAUTH_TOKEN_EXCHANGE_FAILED",
  )
  id_token
}

///|
async fn oidc_login_start(
  req : @http.RequestHeader,
  conn : @http.ServerConnection,
) -> Unit raise {
  let config = oidc_login_config()
  let params = oidc_query_params(req.path)
  let requested = match params.get("redirect") {
    Some(value) => value
    None => config.post_path
  }
  check(oidc_safe_redirect_path(requested), 400, "INVALID_REDIRECT")
  let state = oidc_login_random(32)
  let nonce = oidc_login_random(24)
  let verifier = oidc_login_random(32)
  let challenge = oidc_pkce_challenge(verifier)
  oidc_login_store_state(
    state,
    nonce,
    verifier,
    requested,
    config.login_ttl_seconds,
  )
  let location = oidc_login_authorize_url(config, state, nonce, challenge)
  let secure = config.origin.has_prefix("https://")
  let cookies = [
    oidc_login_cookie(
      OIDC_LOGIN_STATE_COOKIE,
      state,
      config.login_ttl_seconds.to_int64(),
      secure,
      "/api/v1/auth/oidc",
    ),
  ]
  oidc_login_send_redirect(conn, location, cookies)
}

///|
async fn oidc_login_callback(
  req : @http.RequestHeader,
  conn : @http.ServerConnection,
  trace : String,
) -> Unit raise {
  let config = oidc_login_config()
  let params = oidc_query_params(req.path)
  let state = match params.get("state") {
    Some(value) => value
    None => ""
  }
  check(oidc_login_visible(state, 20, 128), 400, "OAUTH_STATE_INVALID")
  match oidc_cookie_value(header(req, "Cookie"), OIDC_LOGIN_STATE_COOKIE) {
    Some(value) =>
      check(oidc_login_constant_eq(value, state), 400, "OAUTH_STATE_INVALID")
    None => raise Reject(400, "OAUTH_STATE_INVALID")
  }
  let row = oidc_login_consume_state(state)
  let redirect_path = s(row, "redirectPath")
  check(oidc_safe_redirect_path(redirect_path), 400, "OAUTH_STATE_INVALID")
  let nonce = s(row, "nonce")
  let verifier = s(row, "codeVerifier")
  let secure = config.origin.has_prefix("https://")
  let clear_state = oidc_login_cookie(
    OIDC_LOGIN_STATE_COOKIE,
    "",
    0L,
    secure,
    "/api/v1/auth/oidc",
  )
  let denied = match params.get("error") {
    Some(value) => !value.is_empty()
    None => false
  }
  let outcome : Result[(String, String), String] = if denied {
    Err("OAUTH_LOGIN_DENIED")
  } else {
    try {
      let code = match params.get("code") {
        Some(value) => value
        None => raise Reject(400, "OAUTH_CALLBACK_INVALID")
      }
      check(oidc_login_visible(code, 1, 2048), 400, "OAUTH_CALLBACK_INVALID")
      let id_token = oidc_login_exchange_code(config, code, verifier)
      let subject = oidc_login_verify_id_token(
        config,
        id_token,
        nonce,
        @env.now(),
      )
      oidc_login_require_binding(subject)
      let token = oidc_login_random(32)
      oidc_login_session_create(token, subject, config.session_ttl_seconds)
      event(subject, trace, "oidc.login", details={ "subject": subject })
      Ok((subject, token))
    } catch {
      Reject(_, code) => Err(code)
      _ => Err("INTERNAL")
    }
  }
  match outcome {
    Ok((_, token)) => {
      let session_cookie = oidc_login_cookie(
        OIDC_LOGIN_SESSION_COOKIE,
        token,
        config.session_ttl_seconds.to_int64(),
        secure,
        "/",
      )
      oidc_login_send_redirect(conn, redirect_path, [clear_state, session_cookie])
    }
    Err(code) => {
      let location = oidc_login_redirect_with_error(redirect_path, code)
      oidc_login_send_redirect(conn, location, [clear_state])
    }
  }
}

///|
async fn oidc_login_logout(
  req : @http.RequestHeader,
  conn : @http.ServerConnection,
  trace : String,
) -> Unit raise {
  let origin = header(req, "Origin")
  check(origin == "" || origin == env("MB_ORIGIN"), 403, "ORIGIN_DENIED")
  let secure = oidc_login_origin().has_prefix("https://")
  match oidc_cookie_value(header(req, "Cookie"), OIDC_LOGIN_SESSION_COOKIE) {
    Some(token) if oidc_login_visible(token, 32, 128) => {
      oidc_login_session_revoke(token)
      ignore(event("session", trace, "oidc.logout", details={
        "revoked": true,
      }) catch {
        _ => ()
      })
    }
    _ => ()
  }
  let clear_cookie = oidc_login_cookie(
    OIDC_LOGIN_SESSION_COOKIE,
    "",
    0L,
    secure,
    "/",
  )
  oidc_login_send_json(conn, 200, { "loggedOut": true }, [clear_cookie])
}

///|
/// Handle the public OIDC login routes before the authenticated JSON dispatch.
/// Returns `true` when the request was answered (redirects included).
async fn oidc_login_route(
  req : @http.RequestHeader,
  conn : @http.ServerConnection,
  path : String,
  trace : String,
) -> Bool {
  let login_path = "/api/v1/auth/oidc/login"
  let callback_path = "/api/v1/auth/oidc/callback"
  let logout_path = "/api/v1/auth/oidc/logout"
  if !(path == login_path || path == callback_path || path == logout_path) {
    return false
  }
  if req.meth == Post {
    conn.skip_request_body() catch { _ => () }
  }
  try {
    if path == login_path {
      check(req.meth == Get, 405, "METHOD_NOT_ALLOWED")
      oidc_login_start(req, conn)
    } else if path == callback_path {
      check(req.meth == Get, 405, "METHOD_NOT_ALLOWED")
      oidc_login_callback(req, conn, trace)
    } else {
      check(req.meth == Post, 405, "METHOD_NOT_ALLOWED")
      oidc_login_logout(req, conn, trace)
    }
  } catch {
    Reject(code, reason) => {
      log_event(reason, trace)
      oidc_login_send_json(
        conn,
        code,
        { "code": reason, "traceId": trace },
        [],
      )
    }
    _ => {
      log_event("unhandled", trace)
      oidc_login_send_json(
        conn,
        500,
        { "code": "INTERNAL", "traceId": trace },
        [],
      )
    }
  }
  true
}
