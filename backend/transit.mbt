///|
/// Vault Transit wrapped credential encryption key.
///
/// Database credentials (model provider keys, middleware secrets, service
/// credentials and remote-scan private keys) are encrypted with pgcrypto using
/// `MB_MODEL_CONFIG_KEY`. Instead of distributing that symmetric key as plain
/// configuration, operators may keep it wrapped by a Vault Transit key and let
/// API/Worker unwrap it once during startup. Explicit `MB_MODEL_CONFIG_KEY`
/// (environment, `*_FILE`, or the KV v2 bootstrap) and a wrapped key are
/// mutually exclusive so a mismatch can never silently use the wrong key.
///
/// Key rotation: rotate the Transit key version, rewrap the stored ciphertext
/// with `api vault-rewrap` (or Vault CLI), and update
/// `MB_MODEL_CONFIG_KEY_WRAPPED`. Transit decrypt accepts older key versions,
/// so the wrapped version can be rolled forward without downtime or database
/// re-encryption.
const TRANSIT_RESPONSE_LIMIT : Int32 = 65536

///|
const TRANSIT_CIPHERTEXT_LIMIT : Int32 = 8192

///|
const TRANSIT_PLAINTEXT_LIMIT : Int32 = 1024

///|
const TRANSIT_KEY_MIN : Int32 = 32

///|
const TRANSIT_KEY_MAX : Int32 = 128

///|
priv struct TransitConfig {
  addr : String
  token : String
  ns : String
  mount : String
  key : String
  timeout_ms : Int32
}

///|
fn transit_key_name_valid(name : String) -> Bool {
  let len = name.length()
  if len < 1 || len > 64 || name == "." || name == ".." {
    return false
  }
  for ch in name.iter() {
    let code = ch.to_int()
    let ok = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 45 ||
      code == 46 ||
      code == 95
    if !ok {
      return false
    }
  }
  true
}

///|
/// Parses the version prefix of a Vault Transit ciphertext
/// (`vault:v<version>:<base64>`) and rejects malformed, oversized or
/// non-base64 payloads before any request is made.
fn transit_ciphertext_version(text : String) -> Int32? {
  let len = text.length()
  if len < 10 ||
    len > TRANSIT_CIPHERTEXT_LIMIT ||
    !text.has_prefix("vault:v") {
    return None
  }
  let chars = text.to_array()
  let mut i = 7
  let mut version : Int32 = 0
  let mut digits = 0
  while i < chars.length() && chars[i] != ':' {
    let code = chars[i].to_int()
    if code < 48 || code > 57 || digits >= 9 {
      return None
    }
    version = version * 10 + (code - 48)
    digits += 1
    i += 1
  }
  if digits == 0 ||
    i >= chars.length() ||
    chars[i] != ':' ||
    version < 1 {
    return None
  }
  i += 1
  if i >= chars.length() {
    return None
  }
  while i < chars.length() {
    let code = chars[i].to_int()
    let ok = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 43 ||
      code == 47 ||
      code == 61
    if !ok {
      return None
    }
    i += 1
  }
  Some(version)
}

///|
/// Unwrapped credential key bounds: printable ASCII, 32–128 characters, no
/// whitespace or control characters. This matches the production requirement
/// for `MB_MODEL_CONFIG_KEY` while rejecting wrapped garbage.
fn credential_key_valid(key : String) -> Bool {
  let len = key.length()
  len >= TRANSIT_KEY_MIN &&
  len <= TRANSIT_KEY_MAX &&
  key.iter().all(c => {
    let code = c.to_int()
    code >= 33 && code <= 126
  })
}

///|
/// Detect non-default Transit mount settings left behind while
/// `MB_VAULT_TRANSIT_KEY` is unset. The template default `transit` stays valid.
fn transit_stray_config() -> Bool {
  let mount = env("MB_VAULT_TRANSIT_MOUNT").trim()
  !mount.is_empty() && mount != "transit"
}

///|
fn transit_config() -> TransitConfig raise {
  let key = env("MB_VAULT_TRANSIT_KEY").trim().to_owned()
  if key.is_empty() {
    return {
      addr: "",
      token: "",
      ns: "",
      mount: "",
      key: "",
      timeout_ms: 0,
    }
  }
  let connection = vault_connection_config()
  check(!connection.addr.is_empty(), 503, "KMS_CONFIG_INVALID")
  let rawMount = env("MB_VAULT_TRANSIT_MOUNT").trim().to_owned()
  let mount = if rawMount.is_empty() { "transit" } else { rawMount }
  check(
    vault_mount_valid(mount) && transit_key_name_valid(key),
    503,
    "KMS_CONFIG_INVALID",
  )
  {
    addr: connection.addr,
    token: connection.token,
    ns: connection.ns,
    mount,
    key,
    timeout_ms: connection.timeout_ms,
  }
}

///|
fn transit_data_field(document : Json, field : String) -> String raise {
  let envelope = match document {
    Object(map) => map
    _ => raise Reject(503, "KMS_RESPONSE_INVALID")
  }
  let data = match envelope.get("data") {
    Some(value) =>
      match value {
        Object(inner) => inner
        _ => raise Reject(503, "KMS_RESPONSE_INVALID")
      }
    None => raise Reject(503, "KMS_RESPONSE_INVALID")
  }
  match data.get(field) {
    Some(String(value)) => value
    _ => raise Reject(503, "KMS_RESPONSE_INVALID")
  }
}

///|
/// POSTs a small JSON payload to a Vault Transit endpoint through the
/// DNS-pinned outbound transport, with the same timeout and response size
/// bounds as the KV v2 bootstrap. Transport failures and non-200 statuses map
/// to `KMS_UNAVAILABLE`; oversize, non-UTF-8 or malformed payloads map to
/// `KMS_RESPONSE_INVALID`.
async fn transit_post(
  config : TransitConfig,
  path : String,
  payload : Json,
) -> Json raise {
  let url = config.addr + "/v1/" + config.mount + "/" + path
  let body = payload.stringify()
  let response = try {
    @async.with_timeout(config.timeout_ms, () => {
      let proxy = outbound_proxy(OutboundService, url)
      let conn = if config.ns.is_empty() {
        @http.post_stream(url, headers={
          "X-Vault-Token": config.token,
          "Content-Type": "application/json",
          "Accept": "application/json",
        }, proxy~)
      } else {
        @http.post_stream(url, headers={
          "X-Vault-Token": config.token,
          "Content-Type": "application/json",
          "Accept": "application/json",
          "X-Vault-Namespace": config.ns,
        }, proxy~)
      }
      defer conn.close()
      conn.write(@utf8.encode(body))
      let resp = conn.end_request()
      let buffer = @buffer.Buffer::Buffer(capacity=4096)
      let mut overflow = false
      while true {
        let next = try {
          conn.read()
        } catch {
          _ => raise Reject(503, "KMS_UNAVAILABLE")
        }
        match next {
          Some(chunk) => {
            if buffer.length() + chunk.length() > TRANSIT_RESPONSE_LIMIT {
              overflow = true
              break
            }
            buffer.write_bytesview(chunk)
          }
          None => break
        }
      }
      let text = if overflow {
        ""
      } else {
        @utf8.decode(buffer.to_bytes()) catch { _ => "" }
      }
      Some((resp.code, text, overflow))
    })
  } catch {
    _ => raise Reject(503, "KMS_UNAVAILABLE")
  }
  match response {
    Some((code, text, overflow)) => {
      check(!overflow, 503, "KMS_RESPONSE_INVALID")
      check(code == 200, 503, "KMS_UNAVAILABLE")
      @json.parse(text) catch { _ => raise Reject(503, "KMS_RESPONSE_INVALID") }
    }
    None => raise Reject(503, "KMS_UNAVAILABLE")
  }
}

///|
async fn transit_decrypt(
  config : TransitConfig,
  ciphertext : String,
) -> String raise {
  let document = transit_post(config, "decrypt/" + config.key, {
    "ciphertext": ciphertext,
  })
  let encoded = transit_data_field(document, "plaintext")
  check(encoded.length() <= TRANSIT_PLAINTEXT_LIMIT, 503, "KMS_RESPONSE_INVALID")
  let raw = @base64.decode(encoded) catch {
    _ => raise Reject(503, "KMS_RESPONSE_INVALID")
  }
  let plain = @utf8.decode(raw) catch {
    _ => raise Reject(503, "KMS_RESPONSE_INVALID")
  }
  check(credential_key_valid(plain), 503, "KMS_RESPONSE_INVALID")
  plain
}

///|
async fn transit_rewrap(
  config : TransitConfig,
  ciphertext : String,
) -> String raise {
  let document = transit_post(config, "rewrap/" + config.key, {
    "ciphertext": ciphertext,
  })
  let next = transit_data_field(document, "ciphertext")
  check(
    transit_ciphertext_version(next) is Some(_),
    503,
    "KMS_RESPONSE_INVALID",
  )
  next
}

///|
/// API/Worker startup hook: unwrap `MB_MODEL_CONFIG_KEY_WRAPPED` through Vault
/// Transit and expose the plaintext key to the existing `model_config_key`
/// readers. Disabled unless both `MB_VAULT_TRANSIT_KEY` and the wrapped key
/// are configured; any partial, conflicting or invalid configuration fails
/// closed without setting `MB_MODEL_CONFIG_KEY`.
async fn credential_key_load() -> Unit raise {
  let transitKey = env("MB_VAULT_TRANSIT_KEY").trim().to_owned()
  let wrapped = env_secret(
    "MB_MODEL_CONFIG_KEY_WRAPPED",
    "KMS_CONFIG_INVALID",
    fallback="",
  ).trim().to_owned()
  if transitKey.is_empty() {
    check(wrapped.is_empty(), 503, "KMS_CONFIG_INVALID")
    check(!transit_stray_config(), 503, "KMS_CONFIG_INVALID")
    // Validate the explicit key at startup. Production must always provide a
    // strong key; a malformed configured key is rejected in every mode so a
    // weak key can never silently encrypt database credentials.
    let explicit = env_secret(
      "MB_MODEL_CONFIG_KEY",
      "MODEL_CONFIG_KEY_REQUIRED",
      fallback="",
    )
    if !explicit.is_empty() {
      check(credential_key_valid(explicit), 503, "MODEL_CONFIG_KEY_REQUIRED")
    } else {
      check(env("MB_MODE") != "production", 503, "MODEL_CONFIG_KEY_REQUIRED")
    }
    return
  }
  let config = transit_config()
  let version = match transit_ciphertext_version(wrapped) {
    Some(v) => v
    None => raise Reject(503, "KMS_CONFIG_INVALID")
  }
  let explicit = env_secret(
    "MB_MODEL_CONFIG_KEY",
    "MODEL_CONFIG_KEY_REQUIRED",
    fallback="",
  )
  check(explicit.is_empty(), 503, "KMS_CONFIG_INVALID")
  let key = transit_decrypt(config, wrapped)
  @env.set_env_var("MB_MODEL_CONFIG_KEY", key)
  log_event("vault.transit.key.loaded", "v" + version.to_string())
}

///|
/// Rewraps the configured wrapped credential key to the latest Transit key
/// version. Returns only ciphertext metadata and the new ciphertext; the
/// plaintext key is never decrypted or logged.
async fn credential_key_rewrap_result() -> Json raise {
  let config = transit_config()
  check(!config.addr.is_empty(), 503, "KMS_CONFIG_INVALID")
  let wrapped = env_secret(
    "MB_MODEL_CONFIG_KEY_WRAPPED",
    "KMS_CONFIG_INVALID",
    fallback="",
  ).trim().to_owned()
  let version = match transit_ciphertext_version(wrapped) {
    Some(v) => v
    None => raise Reject(503, "KMS_CONFIG_INVALID")
  }
  let next = transit_rewrap(config, wrapped)
  let nextVersion = transit_ciphertext_version(next).unwrap_or(0)
  {
    "ciphertext": next,
    "fromVersion": version,
    "toVersion": nextVersion,
  }
}

///|
/// `api vault-rewrap` maintenance entrypoint. Prints a single JSON object
/// `{"ok":true,"ciphertext":"vault:vN:...","fromVersion":N,"toVersion":M}`
/// on success or `{"ok":false,"error":"CODE"}` on failure and exits non-zero.
pub async fn vault_rewrap_cli() -> Unit {
  let output = try {
    let result = credential_key_rewrap_result()
    join(result, { "ok": true })
  } catch {
    Reject(_, code) => { "ok": false, "error": code }
    _ => { "ok": false, "error": "INTERNAL" }
  }
  println(output.stringify())
  if !(get(output, "ok") is True) {
    @env.exit(1)
  }
}
