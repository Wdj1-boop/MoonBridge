///|
priv struct MesWebsiteConfig {
  loginBaseUrl : String
  tenantId : String
  username : String
  password : String
}

///|
priv struct MesDerReader {
  data : Bytes
  mut pos : Int32
}

///|
priv struct MesRsaPublicKey {
  n : @bigint.BigInt
  e : @bigint.BigInt
  size : Int32
}

///|
let mes_website_token_cache : Map[String, Json] = Map([])

///|
fn mes_website_parse_config(credential : String, previousCredential~ : String = "") -> MesWebsiteConfig raise {
  let input = oauth2_json_object(credential)
  let previous = oauth2_json_object(previousCredential)
  let loginBaseUrl = oauth2_config_value(input, previous, "loginBaseUrl")
  let tenantId = oauth2_config_value(input, previous, "tenantId")
  let username = oauth2_config_value(input, previous, "username")
  let password = oauth2_config_value(input, previous, "password")
  check(loginBaseUrl.length() <= 1000 && internal_service_url(loginBaseUrl) && !loginBaseUrl.contains("@") && !loginBaseUrl.contains("#") && !loginBaseUrl.contains("?"), 422, "MES_WEBSITE_CONFIG_INVALID")
  check(!tenantId.is_empty() && tenantId.length() <= 64 && tenantId.iter().all(c => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_'), 422, "MES_WEBSITE_CONFIG_INVALID")
  check(!username.is_empty() && username.length() <= 256 && control_free(username), 422, "MES_WEBSITE_CONFIG_INVALID")
  check(!password.is_empty() && password.length() <= 4096 && control_free(password), 422, "MES_WEBSITE_CONFIG_INVALID")
  let normalizedBaseUrl = loginBaseUrl.trim().to_owned()
  let normalizedLength = normalizedBaseUrl.length()
  let baseUrl = if normalizedBaseUrl.has_suffix("/") { normalizedBaseUrl[:normalizedLength - 1].to_owned() } else { normalizedBaseUrl }
  { loginBaseUrl: baseUrl, tenantId, username, password }
}

///|
fn mes_website_config_json(config : MesWebsiteConfig) -> String {
  ({
    "loginBaseUrl": config.loginBaseUrl,
    "tenantId": config.tenantId,
    "username": config.username,
    "password": config.password,
  } : Json).stringify()
}

///|
fn mes_website_credential_for_storage(old : Json, credential : String, key : String) -> String raise {
  let previousCredential = if get(old, "credential_encrypted") == @json.null || s(old, "auth_type") != "mes-website" {
    ""
  } else {
    check(key.length() >= 32, 503, "MODEL_CONFIG_KEY_REQUIRED")
    str(db("select to_jsonb(public.pgp_sym_decrypt(($1::jsonb->>'encrypted')::bytea,$1::jsonb->>'key'))", args={ "encrypted": get(old, "credential_encrypted"), "key": key }))
  }
  if credential.trim().is_empty() {
    if !previousCredential.is_empty() { ignore(mes_website_parse_config(previousCredential)) }
    return credential
  }
  mes_website_config_json(mes_website_parse_config(credential, previousCredential~))
}

///|
fn mes_der_read(reader : MesDerReader, expectedTag : Int32) -> Bytes raise {
  check(reader.pos >= 0 && reader.pos < reader.data.length(), 502, "MES_WEBSITE_AUTH_FAILED")
  check(reader.data[reader.pos].to_int() == expectedTag, 502, "MES_WEBSITE_AUTH_FAILED")
  reader.pos = reader.pos + 1
  check(reader.pos < reader.data.length(), 502, "MES_WEBSITE_AUTH_FAILED")
  let first = reader.data[reader.pos].to_int()
  reader.pos = reader.pos + 1
  let mut length = 0
  if first < 128 {
    length = first
  } else {
    let count = first & 127
    check(count >= 1 && count <= 2 && reader.pos + count <= reader.data.length(), 502, "MES_WEBSITE_AUTH_FAILED")
    for _ in 0..<count {
      length = length * 256 + reader.data[reader.pos].to_int()
      reader.pos = reader.pos + 1
    }
  }
  check(length >= 0 && reader.pos + length <= reader.data.length(), 502, "MES_WEBSITE_AUTH_FAILED")
  let start = reader.pos
  reader.pos = reader.pos + length
  reader.data[start:reader.pos].to_owned()
}

///|
fn mes_der_integer(value : Bytes) -> Bytes {
  if value.length() > 1 && value[0].to_int() == 0 {
    return value[1:].to_owned()
  }
  value
}

///|
fn mes_rsa_public_key(pem : String) -> MesRsaPublicKey raise {
  check(pem.length() <= 16384, 502, "MES_WEBSITE_AUTH_FAILED")
  let encoded = pem.split("\n").map(line => line.trim().to_owned()).filter(line => !line.is_empty() && !line.has_prefix("-----")).collect().join("")
  let der = @base64.decode(encoded) catch { _ => raise Reject(502, "MES_WEBSITE_AUTH_FAILED") }
  let reader = { data: der, pos: 0 }
  let outer = mes_der_read(reader, 0x30)
  check(reader.pos == der.length(), 502, "MES_WEBSITE_AUTH_FAILED")
  let outerReader = { data: outer, pos: 0 }
  let algorithm = mes_der_read(outerReader, 0x30)
  let algorithmReader = { data: algorithm, pos: 0 }
  let oid = mes_der_read(algorithmReader, 0x06)
  let expectedOid = Bytes::from_array([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01].map(value => value.to_byte()))
  check(oid == expectedOid, 502, "MES_WEBSITE_AUTH_FAILED")
  ignore(mes_der_read(algorithmReader, 0x05))
  check(algorithmReader.pos == algorithm.length(), 502, "MES_WEBSITE_AUTH_FAILED")
  let bitString = mes_der_read(outerReader, 0x03)
  check(bitString.length() > 1 && bitString[0].to_int() == 0 && outerReader.pos == outer.length(), 502, "MES_WEBSITE_AUTH_FAILED")
  let rsaReader = { data: bitString[1:].to_owned(), pos: 0 }
  let rsaBody = mes_der_read(rsaReader, 0x30)
  check(rsaReader.pos == rsaReader.data.length(), 502, "MES_WEBSITE_AUTH_FAILED")
  let rsaBodyReader = { data: rsaBody, pos: 0 }
  let modulusBytes = mes_der_integer(mes_der_read(rsaBodyReader, 0x02))
  let exponentBytes = mes_der_integer(mes_der_read(rsaBodyReader, 0x02))
  check(rsaBodyReader.pos == rsaBody.length(), 502, "MES_WEBSITE_AUTH_FAILED")
  check(modulusBytes.length() >= 256 && modulusBytes.length() <= 1024 && modulusBytes[0].to_int() != 0, 502, "MES_WEBSITE_AUTH_FAILED")
  check(exponentBytes.length() >= 1 && exponentBytes.length() <= 8 && exponentBytes[0].to_int() != 0, 502, "MES_WEBSITE_AUTH_FAILED")
  let n = @bigint.BigInt::from_octets(modulusBytes[:])
  let e = @bigint.BigInt::from_octets(exponentBytes[:])
  let one = @bigint.BigInt::from_int(1)
  check(n.bit_length() >= 2048 && n.bit_length() <= 8192 && e.bit_length() >= 2 && e.bit_length() <= 32 && e.land(one).equal(one), 502, "MES_WEBSITE_AUTH_FAILED")
  { n, e, size: modulusBytes.length() }
}

///|
fn mes_rsa_encrypt(key : MesRsaPublicKey, plaintext : String) -> String raise {
  let message = @utf8.encode(plaintext)
  check(message.length() <= key.size - 11, 502, "MES_WEBSITE_AUTH_FAILED")
  let paddingLength = key.size - 3 - message.length()
  let randomHex = str(db("select to_jsonb(pg_catalog.encode(public.gen_random_bytes(($1::jsonb->>'length')::int),'hex'))", args={ "length": paddingLength }))
  let random = @hex.decode(randomHex) catch { _ => raise Reject(502, "MES_WEBSITE_AUTH_FAILED") }
  check(random.length() == paddingLength && paddingLength >= 8, 502, "MES_WEBSITE_AUTH_FAILED")
  let padding = random.to_array()
  for i in 0..<padding.length() {
    if padding[i].to_int() == 0 { padding[i] = 1L.to_byte() }
  }
  let encoded : Array[Byte] = [0L.to_byte(), 2L.to_byte()]
  for value in padding { encoded.push(value) }
  encoded.push(0L.to_byte())
  for value in message { encoded.push(value) }
  let m = @bigint.BigInt::from_octets(Bytes::from_array(encoded)[:])
  check(m.compare(key.n) < 0, 502, "MES_WEBSITE_AUTH_FAILED")
  let cipher = m.pow(key.e, modulus=key.n).to_octets(length=key.size)
  @base64.encode(cipher)
}

///|
async fn mes_website_request(httpMethod : String, url : String, body : Json) -> Json raise {
  let payload = try {
    outbound_guarded("service", url, async fn() {
      @async.with_timeout(10000, () => {
        let proxy = outbound_proxy(OutboundService, url)
        let conn = @http.request_stream(@http.RequestMethod::Extension(httpMethod), url, headers={ "Content-Type": "application/json", "Accept": "application/json" }, proxy~)
        defer conn.close()
        if httpMethod != "GET" && body != @json.null { conn.write(@utf8.encode(body.stringify())) }
        let response = conn.end_request()
        let buffer = @buffer.Buffer()
        while conn.read() is Some(chunk) {
          check(buffer.length() + chunk.length() <= 262144, 502, "MES_WEBSITE_AUTH_FAILED")
          buffer.write_bytesview(chunk)
        }
        check(response.code >= 200 && response.code < 300, 502, "MES_WEBSITE_AUTH_FAILED")
        @json.parse(@utf8.decode(buffer.to_bytes()), reject_duplicate_keys=true)
      })
    })
  } catch {
    _ => raise Reject(502, "MES_WEBSITE_AUTH_FAILED")
  }
  let code = s(payload, "errcode")
  if code == "2" { raise Reject(502, "MES_WEBSITE_PASSWORD_CHANGE_REQUIRED") }
  check(code == "0", 502, "MES_WEBSITE_AUTH_FAILED")
  get(payload, "data")
}

///|
fn mes_website_text(value : Json) -> String {
  let text = str(value)
  if !text.is_empty() { text } else { value.stringify() }
}

///|
fn mes_website_bcrypt(password : String, salt : String) -> String raise {
  let hashed = try {
    db("select to_jsonb(public.crypt($1::jsonb->>'password',$1::jsonb->>'salt'))", args={ "password": password, "salt": salt })
  } catch {
    _ => raise Reject(502, "MES_WEBSITE_AUTH_FAILED")
  }
  str(hashed)
}

///|
fn mes_website_expiry(token : String) -> UInt64 {
  let parts = token.split(".").collect()
  if parts.length() == 3 {
    let payload = try {
      @json.parse(@utf8.decode(@base64.decode(parts[1].to_owned(), url_safe=true)), reject_duplicate_keys=true)
    } catch {
      _ => @json.null
    }
    let exp = n(payload, "exp").to_int64()
    if exp > 0L { return exp.reinterpret_as_uint64() * 1000UL }
  }
  @env.now() + 300000UL
}

///|
fn mes_website_issued(config : MesWebsiteConfig, credential : String, accessToken : String, refreshToken : String) -> Json raise {
  check(!accessToken.is_empty() && accessToken.length() <= 16384, 502, "MES_WEBSITE_AUTH_FAILED")
  check(refreshToken.length() <= 16384, 502, "MES_WEBSITE_AUTH_FAILED")
  {
    "token": accessToken,
    "refreshToken": refreshToken,
    "tenantId": config.tenantId,
    "expiresAt": Json::number(mes_website_expiry(accessToken).to_double()),
    "credentialHash": @kernel.sha256_hex(@utf8.encode(credential)[:]),
  }
}

///|
async fn mes_website_login(config : MesWebsiteConfig, credential : String) -> Json raise {
  let publicKeyPayload = mes_website_request("GET", config.loginBaseUrl + "/prong/uaa/public_key", @json.null)
  let publicKey = mes_rsa_public_key(mes_website_text(publicKeyPayload))
  let query = "userType=TENANT&userName=" + @percent.encode(config.username) + "&tenantId=" + @percent.encode(config.tenantId)
  let stn = mes_website_request("GET", config.loginBaseUrl + "/prong/uaa/stn?" + query, @json.null)
  let salt = required(stn, "salt", limit=256)
  let timeStamp = required(stn, "timeStamp", limit=64)
  let nonce = required(stn, "nonce", limit=256)
  let hash = mes_website_bcrypt(config.password, salt)
  check(!hash.is_empty(), 502, "MES_WEBSITE_AUTH_FAILED")
  let encrypted = mes_rsa_encrypt(publicKey, hash + "," + timeStamp + "," + nonce)
  let data = mes_website_request("POST", config.loginBaseUrl + "/prong/haosmartbase/web/sm/tenant/login/li", {
    "userType": "TENANT", "clientId": "prong-console-tenant",
    "username": config.username, "password": encrypted, "tenantId": config.tenantId,
  })
  mes_website_issued(config, credential, required(data, "access_token", limit=16384), s(data, "refresh_token"))
}

///|
async fn mes_website_refresh(config : MesWebsiteConfig, credential : String, cached : Json) -> Json raise {
  let accessToken = required(cached, "token", limit=16384)
  let refreshToken = required(cached, "refreshToken", limit=16384)
  let data = mes_website_request("POST", config.loginBaseUrl + "/prong/haosmartbase/web/sm/tenant/login/refreshToken", {
    "accessToken": accessToken, "refreshToken": refreshToken,
    "userType": "TENANT", "clientId": "prong-console-tenant", "tenantId": config.tenantId,
  })
  let nextRefresh = if s(data, "refresh_token").is_empty() { refreshToken } else { s(data, "refresh_token") }
  mes_website_issued(config, credential, required(data, "access_token", limit=16384), nextRefresh)
}

///|
async fn mes_website_access_token(row : Json) -> String raise {
  let serviceId = s(row, "service_id")
  let credential = s(row, "credential")
  let cached = mes_website_token_cache.get(serviceId).unwrap_or(@json.null)
  let cachedToken = oauth2_cached_token(cached, credential)
  if !cachedToken.is_empty() { return cachedToken }
  let config = mes_website_parse_config(credential)
  let sameConfig = s(cached, "credentialHash") == @kernel.sha256_hex(@utf8.encode(credential)[:])
  let refreshed = if sameConfig && !s(cached, "refreshToken").is_empty() {
    try {
      mes_website_refresh(config, credential, cached)
    } catch {
      _ => @json.null
    }
  } else {
    @json.null
  }
  let issued = if refreshed == @json.null { mes_website_login(config, credential) } else { refreshed }
  mes_website_token_cache[serviceId] = issued
  s(issued, "token")
}

///|
fn mes_website_forget_service(serviceId : String) -> Unit {
  ignore(mes_website_token_cache.remove(serviceId))
}
