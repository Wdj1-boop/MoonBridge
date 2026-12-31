///|
priv struct OAuth2ServiceConfig {
  tokenUrl : String
  clientId : String
  clientSecret : String
  username : String
  password : String
  clientAuth : String
  scope : String
}

///|
let oauth2_token_cache : Map[String, Json] = Map([])

///|
fn oauth2_json_object(value : String) -> Json {
  if value.trim().is_empty() { return Json::object(Map([])) }
  try {
    @json.parse(value, reject_duplicate_keys=true)
  } catch {
    _ => Json::object(Map([]))
  }
}

///|
fn oauth2_config_value(input : Json, previous : Json, key : String) -> String {
  let current = s(input, key).trim().to_owned()
  if !current.is_empty() { return current }
  s(previous, key).trim().to_owned()
}

///|
fn oauth2_parse_config(credential : String, previousCredential~ : String = "") -> OAuth2ServiceConfig raise {
  let input = oauth2_json_object(credential)
  let previous = oauth2_json_object(previousCredential)
  let tokenUrl = oauth2_config_value(input, previous, "tokenUrl")
  let clientId = oauth2_config_value(input, previous, "clientId")
  let clientSecret = oauth2_config_value(input, previous, "clientSecret")
  let username = oauth2_config_value(input, previous, "username")
  let password = oauth2_config_value(input, previous, "password")
  let clientAuth = if oauth2_config_value(input, previous, "clientAuth").is_empty() { "basic" } else { oauth2_config_value(input, previous, "clientAuth") }
  let scope = oauth2_config_value(input, previous, "scope")
  check(tokenUrl.length() <= 1000 && internal_service_url(tokenUrl) && !tokenUrl.contains("@") && !tokenUrl.contains("#") && !tokenUrl.contains("?"), 422, "OAUTH2_CONFIG_INVALID")
  check(!clientId.is_empty() && clientId.length() <= 256 && control_free(clientId), 422, "OAUTH2_CONFIG_INVALID")
  check(clientSecret.length() <= 4096 && control_free(clientSecret), 422, "OAUTH2_CONFIG_INVALID")
  check(!username.is_empty() && username.length() <= 256 && control_free(username), 422, "OAUTH2_CONFIG_INVALID")
  check(!password.is_empty() && password.length() <= 4096 && control_free(password), 422, "OAUTH2_CONFIG_INVALID")
  check(["basic", "body"].contains(clientAuth), 422, "OAUTH2_CONFIG_INVALID")
  check(scope.length() <= 1000 && control_free(scope), 422, "OAUTH2_CONFIG_INVALID")
  { tokenUrl, clientId, clientSecret, username, password, clientAuth, scope }
}

///|
fn oauth2_config_json(config : OAuth2ServiceConfig) -> String {
  ({
    "tokenUrl": config.tokenUrl,
    "clientId": config.clientId,
    "clientSecret": config.clientSecret,
    "username": config.username,
    "password": config.password,
    "clientAuth": config.clientAuth,
    "scope": config.scope,
  } : Json).stringify()
}

///|
fn oauth2_credential_for_storage(old : Json, credential : String, key : String) -> String raise {
  let previousCredential = if get(old, "credential_encrypted") == @json.null || s(old, "auth_type") != "oauth2-password" {
    ""
  } else {
    check(key.length() >= 32, 503, "MODEL_CONFIG_KEY_REQUIRED")
    str(db("select to_jsonb(public.pgp_sym_decrypt(($1::jsonb->>'encrypted')::bytea,$1::jsonb->>'key'))", args={ "encrypted": get(old, "credential_encrypted"), "key": key }))
  }
  if credential.trim().is_empty() {
    if !previousCredential.is_empty() { ignore(oauth2_parse_config(previousCredential)) }
    return credential
  }
  oauth2_config_json(oauth2_parse_config(credential, previousCredential~))
}

///|
fn oauth2_forget_service(serviceId : String) -> Unit {
  ignore(oauth2_token_cache.remove(serviceId))
}

///|
fn oauth2_response_field(payload : Json, names : Array[String]) -> Json {
  for name in names {
    let value = get(payload, name)
    if value != @json.null { return value }
  }
  match payload {
    Object(entries) => {
      for key in ["result", "data"] {
        if entries.get(key) is Some(child) {
          let nested = oauth2_response_field(child, names)
          if nested != @json.null { return nested }
        }
      }
      @json.null
    }
    _ => @json.null
  }
}

///|
fn oauth2_token_value(payload : Json) -> String {
  if payload is String(value) { return value }
  str(oauth2_response_field(payload, ["access_token", "accessToken", "token"]))
}

///|
fn oauth2_expires_in(payload : Json) -> Int32 {
  let raw = oauth2_response_field(payload, ["expires_in", "expiresIn", "expire_in", "expireIn"])
  match raw {
    Number(value, ..) if value.is_finite() && value > 0.0 => value.to_int()
    String(value) => @string.parse_int(value) catch { _ => 3600 }
    _ => 3600
  }
}

///|
fn oauth2_form(config : OAuth2ServiceConfig) -> String {
  let fields : Array[String] = [
    "grant_type=password",
    "username=" + @percent.encode(config.username),
    "password=" + @percent.encode(config.password),
    "client_id=" + @percent.encode(config.clientId),
  ]
  if config.clientAuth == "body" && !config.clientSecret.is_empty() {
    fields.push("client_secret=" + @percent.encode(config.clientSecret))
  }
  if !config.scope.is_empty() { fields.push("scope=" + @percent.encode(config.scope)) }
  fields.join("&")
}

///|
async fn oauth2_issue_token(config : OAuth2ServiceConfig) -> Json raise {
  let headers : @http.Headers = { "Content-Type": "application/x-www-form-urlencoded" }
  if config.clientAuth == "basic" {
    headers["Authorization"] = "Basic " + @base64.encode(@utf8.encode(config.clientId + ":" + config.clientSecret))
  }
  let body = oauth2_form(config)
  let url = config.tokenUrl
  let payload = try {
    outbound_guarded("service", url, async fn() {
      @async.with_timeout(10000, () => {
      let proxy = outbound_proxy(OutboundService, url)
      let conn = @http.post_stream(url, headers~, proxy~)
      defer conn.close()
      conn.write(@utf8.encode(body))
      let response = conn.end_request()
      let buffer = @buffer.Buffer()
      while conn.read() is Some(chunk) {
        check(buffer.length() + chunk.length() <= 262144, 502, "OAUTH2_TOKEN_FAILED")
        buffer.write_bytesview(chunk)
      }
      check(response.code >= 200 && response.code < 300, 502, "OAUTH2_TOKEN_FAILED")
      @json.parse(@utf8.decode(buffer.to_bytes()), reject_duplicate_keys=true)
      })
    })
  } catch {
    Reject(_, _) => raise Reject(502, "OAUTH2_TOKEN_FAILED")
    _ => raise Reject(502, "OAUTH2_TOKEN_FAILED")
  }
  let token = oauth2_token_value(payload)
  check(!token.is_empty(), 502, "OAUTH2_TOKEN_FAILED")
  { "token": token, "expiresAt": Json::number((@env.now() + oauth2_expires_in(payload).to_uint64() * 1000UL).to_double()) }
}

///|
fn oauth2_cache_valid(cached : Json) -> Bool {
  if cached == @json.null { return false }
  match get(cached, "expiresAt") {
    Number(value, ..) => value.to_uint64() > @env.now() + 60000
    _ => false
  }
}

///|
fn oauth2_cached_token(cached : Json, credential : String) -> String {
  if s(cached, "credentialHash") == @kernel.sha256_hex(@utf8.encode(credential)[:]) && oauth2_cache_valid(cached) {
    return s(cached, "token")
  }
  ""
}

async fn service_access_token(row : Json) -> String raise {
  if s(row, "auth_type") == "bearer" { return s(row, "credential") }
  if s(row, "auth_type") == "mes-website" { return mes_website_access_token(row) }
  if s(row, "auth_type") != "oauth2-password" { return "" }
  let serviceId = s(row, "service_id")
  let credential = s(row, "credential")
  let cached = oauth2_token_cache.get(serviceId).unwrap_or(@json.null)
  let cachedToken = oauth2_cached_token(cached, credential)
  if !cachedToken.is_empty() { return cachedToken }
  let config = oauth2_parse_config(credential)
  let issued = join(oauth2_issue_token(config), { "credentialHash": @kernel.sha256_hex(@utf8.encode(credential)[:]) })
  oauth2_token_cache[serviceId] = issued
  s(issued, "token")
}
