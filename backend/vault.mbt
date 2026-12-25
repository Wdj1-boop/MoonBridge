///|
/// Vault KV v2 secret bootstrap.
///
/// Enterprise deployments keep credentials in Vault instead of baking them into
/// environment variables or secret files. At API/Worker startup, when
/// `MB_VAULT_ADDR` is configured, the process reads one KV v2 secret object and
/// injects only whitelisted `MB_*` secret names that are not already supplied
/// explicitly through `<NAME>` or `<NAME>_FILE`. Explicit environment / file
/// configuration always wins, so enabling Vault never silently overrides an
/// operator-provided value, and non-whitelisted keys are never written into the
/// process environment (a secret object cannot flip operational toggles such as
/// `MB_MODE`).
///
/// Failure semantics are fail-closed: malformed configuration, disallowed
/// targets (non-HTTPS outside test mode, loopback/link-local/reserved hosts,
/// userinfo, query or fragment), network/timeout/HTTP errors, oversize or
/// malformed responses and non-string or empty values for whitelisted keys abort
/// startup with a stable error code. Every whitelisted value is validated before
/// any environment variable is set, so a bad response never applies partially.
const VAULT_RESPONSE_LIMIT : Int32 = 262144

///|
const VAULT_DEFAULT_TIMEOUT_SECONDS : Int32 = 5

///|
priv struct VaultConfig {
  addr : String
  token : String
  mount : String
  path : String
  ns : String
  timeout_ms : Int32
}

///|
priv struct VaultSecretSet {
  version : Int32
  entries : Array[(String, String)]
}

///|
fn vault_token_valid(token : String) -> Bool {
  token.length() >= 20 &&
  token.length() <= 512 &&
  token.iter().all(c => c.to_int() > 32 && c.to_int() < 127)
}

///|
/// Shared Vault connection settings used by the KV v2 bootstrap and Vault
/// Transit credential-key management. An unconfigured `MB_VAULT_ADDR` yields an
/// empty connection so both features stay disabled by default.
priv struct VaultConnection {
  addr : String
  token : String
  ns : String
  timeout_ms : Int32
}

///|
/// Base Vault address: HTTPS only outside test mode, no userinfo/query/fragment
/// and no path component (the KV v2 API path is appended by the client). Test
/// mode may use an explicit loopback HTTP fixture, matching the OTLP and alert
/// webhook transports.
fn vault_addr_valid(url : String) -> Bool {
  if url.contains("@") || url.contains("#") || url.contains("?") {
    return false
  }
  match parse_url_target(url) {
    Some(target) => {
      let offset = if target.scheme == "https" { 8 } else { 7 }
      let chars = url.to_array()
      if chars.length() <= offset {
        return false
      }
      for i in offset..<chars.length() {
        if chars[i] == '/' {
          return false
        }
      }
      if target.scheme == "https" {
        !url_denies_loopback(target.host)
      } else if target.scheme == "http" {
        env("MB_MODE") == "test" &&
        target.port != 0 &&
        (target.host == "127.0.0.1" ||
        target.host == "localhost" ||
        target.host == "::1")
      } else {
        false
      }
    }
    None => false
  }
}

///|
fn vault_mount_valid(mount : String) -> Bool {
  let len = mount.length()
  len >= 1 &&
  len <= 64 &&
  mount.iter().all(c => {
    let code = c.to_int()
    (code >= 97 && code <= 122) ||
    (code >= 48 && code <= 57) ||
    code == 45 ||
    code == 95
  })
}

///|
/// KV v2 secret path: slash-separated segments of `[A-Za-z0-9._-]`, no empty,
/// `.` or `..` segments, bounded length. Rejecting these keeps the constructed
/// request path unambiguous and prevents traversal or header injection.
fn vault_secret_path_valid(path : String) -> Bool {
  let len = path.length()
  if len < 1 || len > 256 {
    return false
  }
  for segment in path.split("/") {
    let seg = segment.to_owned()
    if seg.is_empty() || seg == "." || seg == ".." || seg.length() > 128 {
      return false
    }
    for ch in seg.iter() {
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
  }
  true
}

///|
fn vault_namespace_valid(ns : String) -> Bool {
  let len = ns.length()
  if len < 1 || len > 128 || ns.has_prefix("/") || ns.has_suffix("/") {
    return false
  }
  for ch in ns.iter() {
    let code = ch.to_int()
    let ok = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 45 ||
      code == 46 ||
      code == 95 ||
      code == 47
    if !ok {
      return false
    }
  }
  !ns.contains("//")
}

///|
fn vault_env_int(
  key : String,
  fallback : Int32,
  minimum : Int32,
  maximum : Int32,
) -> Int32 raise {
  match @env.get_env_var(key) {
    None => fallback
    Some(raw) => {
      let text = raw.trim().to_owned()
      check(!text.is_empty(), 503, "VAULT_CONFIG_INVALID")
      let value : Int32 = @string.from_str(text) catch {
        _ => raise Reject(503, "VAULT_CONFIG_INVALID")
      }
      check(value >= minimum && value <= maximum, 503, "VAULT_CONFIG_INVALID")
      value
    }
  }
}

///|
fn vault_connection_config() -> VaultConnection raise {
  let rawAddr = env("MB_VAULT_ADDR").trim().to_owned()
  if rawAddr.is_empty() {
    return { addr: "", token: "", ns: "", timeout_ms: 0 }
  }
  let addr = if rawAddr.has_suffix("/") {
    rawAddr[:rawAddr.length() - 1].to_owned()
  } else {
    rawAddr
  }
  let token = env_secret(
    "MB_VAULT_TOKEN",
    "VAULT_CONFIG_INVALID",
  ).trim().to_owned()
  let ns = env("MB_VAULT_NAMESPACE").trim().to_owned()
  let timeoutSeconds = vault_env_int(
    "MB_VAULT_TIMEOUT_SECONDS",
    VAULT_DEFAULT_TIMEOUT_SECONDS,
    1,
    30,
  )
  check(
    vault_addr_valid(addr) &&
    vault_token_valid(token) &&
    (ns.is_empty() || vault_namespace_valid(ns)),
    503,
    "VAULT_CONFIG_INVALID",
  )
  { addr, token, ns, timeout_ms: timeoutSeconds * 1000 }
}

///|
/// Detect KV bootstrap settings left behind while `MB_VAULT_ADDR` is unset.
/// Defaults exported by Compose/.env.example remain valid so deploying the
/// template unchanged never looks like a partial configuration.
fn vault_kv_stray_config() -> Bool {
  let token = env("MB_VAULT_TOKEN").trim()
  let tokenFile = env("MB_VAULT_TOKEN_FILE").trim()
  let secretPath = env("MB_VAULT_SECRET_PATH").trim()
  let vaultNamespace = env("MB_VAULT_NAMESPACE").trim()
  let mount = env("MB_VAULT_MOUNT").trim()
  let timeout = env("MB_VAULT_TIMEOUT_SECONDS").trim()
  let customMount = !mount.is_empty() && mount != "secret"
  let parsedTimeout : Int32? = try {
    let value : Int32 = @string.from_str(timeout)
    Some(value)
  } catch {
    _ => None
  }
  let customTimeout = if timeout.is_empty() {
    false
  } else {
    match parsedTimeout {
      Some(value) => value != VAULT_DEFAULT_TIMEOUT_SECONDS
      None => true
    }
  }
  !token.is_empty() ||
  !tokenFile.is_empty() ||
  !secretPath.is_empty() ||
  !vaultNamespace.is_empty() ||
  customMount ||
  customTimeout
}

///|
fn vault_config() -> VaultConfig raise {
  let connection = vault_connection_config()
  if connection.addr.is_empty() {
    check(!vault_kv_stray_config(), 503, "VAULT_CONFIG_INVALID")
    return {
      addr: "",
      token: "",
      mount: "",
      path: "",
      ns: "",
      timeout_ms: 0,
    }
  }
  let rawMount = env("MB_VAULT_MOUNT").trim().to_owned()
  let mount = if rawMount.is_empty() { "secret" } else { rawMount }
  let path = env("MB_VAULT_SECRET_PATH").trim().to_owned()
  check(
    vault_mount_valid(mount) && vault_secret_path_valid(path),
    503,
    "VAULT_CONFIG_INVALID",
  )
  {
    addr: connection.addr,
    token: connection.token,
    mount,
    path,
    ns: connection.ns,
    timeout_ms: connection.timeout_ms,
  }
}

///|
/// Secret environment names the application resolves through `env_secret`.
/// Vault may provide only these names; everything else in the secret object is
/// ignored so a misconfigured or compromised path cannot rewrite modes,
/// origins, listen addresses or other operational configuration.
fn vault_secret_env_names() -> Array[String] {
  [
    "MB_ALERT_WEBHOOK_TOKEN",
    "MB_ERP_LOOKUP_TOKEN",
    "MB_ERP_READ_TOKEN",
    "MB_ERP_WRITE_TOKEN",
    "MB_EVENTS_TOKEN",
    "MB_INTROSPECT_SECRET",
    "MB_MODEL_CONFIG_KEY",
    "MB_MODEL_TOKEN",
    "MB_OIDC_LOGIN_CLIENT_SECRET",
    "MB_OTLP_TOKEN",
    "MB_PROXY_SECRET",
    "MB_REMOTE_WORKER_TOKEN",
  ]
}

///|
/// Strip trailing CR/LF like secret files do so values pasted into Vault with a
/// trailing newline keep working; every other character is preserved for the
/// consumer's own validator (tokens reject spaces, keys have length bounds).
fn vault_strip_line_endings(value : String) -> String {
  let mut end = value.length()
  while end > 0 && (value[end - 1] == '\n' || value[end - 1] == '\r') {
    end -= 1
  }
  if end == value.length() {
    value
  } else {
    value[:end].to_owned()
  }
}

///|
/// Parse and validate a KV v2 response (`{ data: { data: {...}, metadata: {
/// version } } }`). Fails closed on malformed JSON, a missing or non-object
/// payload, an invalid metadata version, a non-string or empty whitelisted
/// value, embedded NUL, values over 64 KiB and responses above 256 KiB. At
/// least one whitelisted secret must be present, otherwise the configured path
/// is treated as a configuration error instead of silently doing nothing.
fn vault_response_parse(text : String) -> VaultSecretSet raise {
  check(text.length() <= VAULT_RESPONSE_LIMIT, 502, "VAULT_RESPONSE_INVALID")
  let doc = @json.parse(text) catch {
    _ => raise Reject(502, "VAULT_RESPONSE_INVALID")
  }
  let envelope = match doc {
    Object(map) =>
      match map.get("data") {
        Some(value) =>
          match value {
            Object(inner) => inner
            _ => raise Reject(502, "VAULT_RESPONSE_INVALID")
          }
        None => raise Reject(502, "VAULT_RESPONSE_INVALID")
      }
    _ => raise Reject(502, "VAULT_RESPONSE_INVALID")
  }
  let payload = match envelope.get("data") {
    Some(value) =>
      match value {
        Object(inner) => inner
        _ => raise Reject(502, "VAULT_RESPONSE_INVALID")
      }
    None => raise Reject(502, "VAULT_RESPONSE_INVALID")
  }
  let mut version = 0
  match envelope.get("metadata") {
    Some(metadata) =>
      match metadata {
        Object(meta) =>
          match meta.get("version") {
            Some(value) =>
              match value {
                Number(x, ..) => {
                  let parsed = x.to_int()
                  check(
                    parsed >= 1 &&
                    x >= 1.0 &&
                    x <= 1000000000.0 &&
                    x == parsed.to_double(),
                    502,
                    "VAULT_RESPONSE_INVALID",
                  )
                  version = parsed
                }
                _ => raise Reject(502, "VAULT_RESPONSE_INVALID")
              }
            None => raise Reject(502, "VAULT_RESPONSE_INVALID")
          }
        _ => raise Reject(502, "VAULT_RESPONSE_INVALID")
      }
    None => ()
  }
  let entries : Array[(String, String)] = []
  for name in vault_secret_env_names() {
    match payload.get(name) {
      Some(value) =>
        match value {
          String(raw) => {
            check(
              raw.length() <= 65536 && !raw.contains("\u0000"),
              502,
              "VAULT_RESPONSE_INVALID",
            )
            let cleaned = vault_strip_line_endings(raw)
            check(!cleaned.is_empty(), 502, "VAULT_RESPONSE_INVALID")
            entries.push((name, cleaned))
          }
          _ => raise Reject(502, "VAULT_RESPONSE_INVALID")
        }
      None => ()
    }
  }
  check(!entries.is_empty(), 502, "VAULT_RESPONSE_INVALID")
  { version, entries }
}

///|
/// Fetch the KV v2 secret object through the DNS-pinned outbound transport.
/// Returns `(status, body)`; transport errors, timeouts and oversize bodies map
/// to `VAULT_UNAVAILABLE` (oversize is rejected before the body is buffered).
async fn vault_fetch(config : VaultConfig) -> (Int32, String) raise {
  let url = config.addr + "/v1/" + config.mount + "/data/" + config.path
  let response = try {
    @async.with_timeout(config.timeout_ms, () => {
      let proxy = outbound_proxy(OutboundService, url)
      let (resp, conn) = if config.ns.is_empty() {
        @http.get_stream(url, headers={
          "X-Vault-Token": config.token,
          "Accept": "application/json",
        }, proxy~)
      } else {
        @http.get_stream(url, headers={
          "X-Vault-Token": config.token,
          "Accept": "application/json",
          "X-Vault-Namespace": config.ns,
        }, proxy~)
      }
      defer conn.close()
      let buffer = @buffer.Buffer::Buffer(capacity=4096)
      let mut overflow = false
      while true {
        let next = try {
          conn.read()
        } catch {
          _ => raise Reject(502, "VAULT_UNAVAILABLE")
        }
        match next {
          Some(chunk) => {
            if buffer.length() + chunk.length() > VAULT_RESPONSE_LIMIT {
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
    _ => raise Reject(502, "VAULT_UNAVAILABLE")
  }
  match response {
    Some((code, text, overflow)) => {
      check(!overflow, 502, "VAULT_RESPONSE_INVALID")
      (code, text)
    }
    None => raise Reject(502, "VAULT_UNAVAILABLE")
  }
}

///|
/// Apply a validated secret set to the process environment. Explicit `<NAME>`
/// or `<NAME>_FILE` configuration always wins and is counted as skipped; when
/// both are unset the Vault value is set so the existing `env_secret` readers
/// resolve it. Returns a summary without secret values.
fn vault_apply_secrets(set : VaultSecretSet) -> Json {
  let mut applied = 0
  let mut skipped = 0
  for entry in set.entries {
    let (name, value) = entry
    let direct = @env.get_env_var(name).unwrap_or("")
    let filePath = @env.get_env_var(name + "_FILE").unwrap_or("")
    if !direct.is_empty() || !filePath.is_empty() {
      skipped += 1
    } else {
      @env.set_env_var(name, value)
      applied += 1
    }
  }
  { "applied": applied, "skipped": skipped, "version": set.version }
}

///|
/// API/Worker startup hook: load Vault KV v2 secrets when `MB_VAULT_ADDR` is
/// configured and fail closed on any configuration or transport error. When
/// Vault is not configured this is a no-op, keeping the existing environment
/// and secret-file behavior unchanged.
async fn vault_load_secrets() -> Unit raise {
  let addr = env("MB_VAULT_ADDR").trim()
  if addr.is_empty() {
    if env("MB_VAULT_TRANSIT_KEY").trim().is_empty() {
      check(!vault_kv_stray_config(), 503, "VAULT_CONFIG_INVALID")
    }
    return
  }
  // Transit-only setups may share the Vault connection without configuring a
  // KV v2 secret path; KV bootstrap stays active whenever a path is present
  // or Transit is not configured (missing path then still fails closed).
  if env("MB_VAULT_SECRET_PATH").trim().is_empty() &&
    !env("MB_VAULT_TRANSIT_KEY").trim().is_empty() {
    return
  }
  let config = vault_config()
  if config.addr.is_empty() {
    return
  }
  let (status, text) = vault_fetch(config)
  check(status == 200, 502, "VAULT_UNAVAILABLE")
  let set = vault_response_parse(text)
  let summary = vault_apply_secrets(set)
  let applied = n(summary, "applied")
  let skipped = n(summary, "skipped")
  let version = n(summary, "version")
  log_event(
    "vault.secrets.loaded",
    "v" + version.to_string() + ":" + applied.to_string() + "/" + skipped.to_string(),
  )
}
