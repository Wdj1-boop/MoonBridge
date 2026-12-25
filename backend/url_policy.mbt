///|
// Static outbound URL policy shared by administrator-configured targets.
// The authority is parsed instead of prefix-matched so that alternate IPv4
// spellings, bracketed IPv6 literals, trailing-dot host names and link-local
// metadata endpoints cannot bypass scheme and host restrictions.
const EXPOSURE_LOOPBACK : Int32 = 1

///|
const EXPOSURE_PRIVATE : Int32 = 2

///|
const EXPOSURE_LINK_LOCAL : Int32 = 4

///|
const EXPOSURE_RESERVED : Int32 = 8

///|
priv struct UrlTarget {
  scheme : String
  host : String
  port : Int32
}

///|
fn parse_port(chars : Array[Char], start : Int32, end : Int32) -> Int32? {
  if start >= end || end - start > 5 {
    return None
  }
  let mut value = 0
  let mut i = start
  while i < end {
    let code = chars[i].to_int()
    if code < 48 || code > 57 {
      return None
    }
    value = value * 10 + (code - 48)
    i += 1
  }
  if value < 1 || value > 65535 {
    return None
  }
  Some(value)
}

///|
fn parse_ipv4_part(part : String) -> Int64? {
  let chars = part.to_array()
  if chars.length() == 0 || chars.length() > 32 {
    return None
  }
  let mut radix = 10
  let mut start = 0
  if chars.length() >= 2 &&
    chars[0] == '0' &&
    (chars[1] == 'x' || chars[1] == 'X') {
    radix = 16
    start = 2
  } else if chars.length() > 1 && chars[0] == '0' {
    radix = 8
    start = 1
  }
  if start >= chars.length() {
    return None
  }
  let mut value = 0L
  let mut i = start
  while i < chars.length() {
    let code = chars[i].to_int()
    let digit = if code >= 48 && code <= 57 {
      code - 48
    } else if radix == 16 && code >= 97 && code <= 102 {
      code - 87
    } else if radix == 16 && code >= 65 && code <= 70 {
      code - 55
    } else {
      return None
    }
    if digit >= radix {
      return None
    }
    value = value * radix.to_int64() + digit.to_int64()
    if value > 4294967295L {
      return None
    }
    i += 1
  }
  Some(value)
}

///|
fn pow256(power : Int32) -> Int64 {
  let mut factor = 1L
  let mut i = 0
  while i < power {
    factor = factor * 256L
    i += 1
  }
  factor
}

///|
fn parse_ipv4(host : String) -> Int64? {
  let parts = host.split(".").to_array()
  let count = parts.length()
  if count < 1 || count > 4 {
    return None
  }
  let mut address = 0L
  let mut i = 0
  while i < count {
    let value = match parse_ipv4_part(parts[i].to_owned()) {
      Some(v) => v
      None => return None
    }
    if i + 1 == count {
      let max = if count == 1 {
        4294967295L
      } else if count == 2 {
        16777215L
      } else if count == 3 {
        65535L
      } else {
        255L
      }
      if value > max {
        return None
      }
      address = address + value * pow256(4 - count)
    } else {
      if value > 255L {
        return None
      }
      address = address + value * pow256(3 - i)
    }
    i += 1
  }
  Some(address)
}

///|
fn ipv4_exposure(address : Int64) -> Int32 {
  let a = address / 16777216L
  let b = address / 65536L % 256L
  let c = address / 256L % 256L
  if a == 127L {
    return EXPOSURE_LOOPBACK
  }
  if a == 10L ||
    (a == 172L && b >= 16L && b <= 31L) ||
    (a == 192L && b == 168L) {
    return EXPOSURE_PRIVATE
  }
  if a == 169L && b == 254L {
    return EXPOSURE_LINK_LOCAL
  }
  if a == 0L ||
    a >= 224L ||
    (a == 100L && b >= 64L && b <= 127L) ||
    (a == 192L && b == 0L && (c == 0L || c == 2L)) ||
    (a == 198L && (b == 18L || b == 19L)) ||
    (a == 198L && b == 51L && c == 100L) ||
    (a == 203L && b == 0L && c == 113L) {
    return EXPOSURE_RESERVED
  }
  0
}

///|
fn parse_ipv6_groups(text : String, allow_ipv4_tail : Bool) -> Array[Int32]? {
  let result : Array[Int32] = []
  if text.is_empty() {
    return Some(result)
  }
  let groups = text.split(":").to_array()
  let mut i = 0
  while i < groups.length() {
    let group = groups[i].to_owned()
    if group.is_empty() {
      return None
    }
    if group.contains_char('.') {
      if !allow_ipv4_tail || i + 1 != groups.length() {
        return None
      }
      match parse_ipv4(group) {
        Some(v) => {
          result.push((v / 65536L).to_int())
          result.push((v % 65536L).to_int())
        }
        None => return None
      }
    } else {
      if group.length() > 4 {
        return None
      }
      let mut value = 0
      for ch in group.to_array() {
        let code = ch.to_int()
        let digit = if code >= 48 && code <= 57 {
          code - 48
        } else if code >= 97 && code <= 102 {
          code - 87
        } else if code >= 65 && code <= 70 {
          code - 55
        } else {
          return None
        }
        value = value * 16 + digit
      }
      result.push(value)
    }
    i += 1
  }
  Some(result)
}

///|
fn parse_ipv6(host : String) -> Array[Int32]? {
  let lower = host.to_lower()
  let halves = lower.split("::").to_array()
  if halves.length() > 2 {
    return None
  }
  if halves.length() == 2 {
    let head = match parse_ipv6_groups(halves[0].to_owned(), false) {
      Some(v) => v
      None => return None
    }
    let tail = match parse_ipv6_groups(halves[1].to_owned(), true) {
      Some(v) => v
      None => return None
    }
    if head.length() + tail.length() > 7 {
      return None
    }
    let full : Array[Int32] = []
    for group in head {
      full.push(group)
    }
    for _ in 0..<(8 - head.length() - tail.length()) {
      full.push(0)
    }
    for group in tail {
      full.push(group)
    }
    Some(full)
  } else {
    let groups = match parse_ipv6_groups(lower, true) {
      Some(v) => v
      None => return None
    }
    if groups.length() != 8 {
      return None
    }
    Some(groups)
  }
}

///|
fn ipv6_exposure(groups : Array[Int32]) -> Int32 {
  let h0 = groups[0]
  let h1 = groups[1]
  let h2 = groups[2]
  let h3 = groups[3]
  let h4 = groups[4]
  let h5 = groups[5]
  let h6 = groups[6]
  let h7 = groups[7]
  if h0 == 0 &&
    h1 == 0 &&
    h2 == 0 &&
    h3 == 0 &&
    h4 == 0 &&
    h5 == 0 &&
    h6 == 0 &&
    h7 == 0 {
    return EXPOSURE_RESERVED
  }
  if h0 == 0 &&
    h1 == 0 &&
    h2 == 0 &&
    h3 == 0 &&
    h4 == 0 &&
    h5 == 0 &&
    h6 == 0 &&
    h7 == 1 {
    return EXPOSURE_LOOPBACK
  }
  // IPv4-mapped (::ffff:0:0/96) and deprecated IPv4-compatible (::/96).
  if h0 == 0 &&
    h1 == 0 &&
    h2 == 0 &&
    h3 == 0 &&
    h4 == 0 &&
    (h5 == 0 || h5 == 65535) &&
    !(h6 == 0 && h7 == 0) {
    return ipv4_exposure(h6.to_int64() * 65536L + h7.to_int64())
  }
  // NAT64 well-known prefix 64:ff9b::/96.
  if h0 == 0x0064 &&
    h1 == 0xff9b &&
    h2 == 0 &&
    h3 == 0 &&
    h4 == 0 &&
    h5 == 0 {
    return ipv4_exposure(h6.to_int64() * 65536L + h7.to_int64())
  }
  // 6to4 2002::/16 embeds the IPv4 address in the next 32 bits.
  if h0 == 0x2002 {
    let inner = ipv4_exposure(h1.to_int64() * 65536L + h2.to_int64())
    if inner != 0 {
      return inner
    }
  }
  if h0 >= 0xfe80 && h0 <= 0xfebf {
    return EXPOSURE_LINK_LOCAL
  }
  if h0 >= 0xfec0 && h0 <= 0xfeff {
    return EXPOSURE_RESERVED
  }
  if h0 >= 0xfc00 && h0 <= 0xfdff {
    return EXPOSURE_PRIVATE
  }
  if h0 >= 0xff00 {
    return EXPOSURE_RESERVED
  }
  if h0 == 0x2001 && h1 == 0x0db8 {
    return EXPOSURE_RESERVED
  }
  if h0 == 0x0100 && h1 == 0 && h2 == 0 && h3 == 0 {
    return EXPOSURE_RESERVED
  }
  0
}

///|
fn numeric_host_candidate(host : String) -> Bool {
  let chars = host.to_array()
  if chars.length() == 0 {
    return false
  }
  let starts_hex = chars.length() >= 2 &&
    chars[0] == '0' &&
    (chars[1] == 'x' || chars[1] == 'X')
  let mut only_digits_dots = true
  let mut only_hex_digits_dots = true
  for ch in chars {
    let digit = ch >= '0' && ch <= '9'
    let dot = ch == '.'
    if !(digit || dot) {
      only_digits_dots = false
    }
    let hex = digit ||
      (ch >= 'a' && ch <= 'f') ||
      (ch >= 'A' && ch <= 'F')
    if !(hex || dot || ch == 'x' || ch == 'X') {
      only_hex_digits_dots = false
    }
  }
  if only_digits_dots {
    return true
  }
  starts_hex && only_hex_digits_dots
}

///|
fn normalize_host(raw : String) -> String? {
  let mut host = raw.to_lower()
  if host.has_suffix(".") {
    host = host[:host.length() - 1].to_owned()
  }
  if host.is_empty() || host.length() > 253 {
    return None
  }
  for ch in host.to_array() {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '-' ||
      ch == '.' ||
      ch == '_'
    if !ok {
      return None
    }
  }
  for label in host.split(".").to_array() {
    let text = label.to_owned()
    if text.is_empty() || text.length() > 63 {
      return None
    }
    if text.has_prefix("-") || text.has_suffix("-") {
      return None
    }
  }
  Some(host)
}

///|
fn parse_url_target(raw : String) -> UrlTarget? {
  let len = raw.length()
  if len < 8 || len > 2048 {
    return None
  }
  let chars = raw.to_array()
  for ch in chars {
    let code = ch.to_int()
    if code <= 32 || code == 127 || code == 92 {
      return None
    }
  }
  let lower = raw.to_lower()
  let (scheme, offset) = if lower.has_prefix("https://") {
    ("https", 8)
  } else if lower.has_prefix("http://") {
    ("http", 7)
  } else {
    return None
  }
  let mut end = chars.length()
  let mut i = offset
  while i < chars.length() {
    let ch = chars[i]
    if ch == '/' || ch == '?' || ch == '#' {
      end = i
      break
    }
    i += 1
  }
  let authorityChars = chars[offset:end]
  if authorityChars.length() == 0 {
    return None
  }
  for ch in authorityChars {
    if ch == '@' {
      return None
    }
  }
  let mut host = ""
  let mut port = 0
  if authorityChars[0] == '[' {
    let mut close = -1
    let mut j = 1
    while j < authorityChars.length() {
      if authorityChars[j] == ']' {
        close = j
        break
      }
      j += 1
    }
    if close < 0 {
      return None
    }
    host = String::from_array(authorityChars[1:close]).to_lower()
    let rest = authorityChars.length() - close - 1
    if rest > 0 {
      if authorityChars[close + 1] != ':' || rest < 2 {
        return None
      }
      match parse_port(
        authorityChars.to_owned(),
        close + 2,
        authorityChars.length(),
      ) {
        Some(p) => port = p
        None => return None
      }
    }
    if parse_ipv6(host) is None {
      return None
    }
  } else {
    let mut colon = -1
    let mut colons = 0
    let mut j = 0
    while j < authorityChars.length() {
      if authorityChars[j] == ':' {
        colons += 1
        colon = j
      }
      j += 1
    }
    if colons > 1 {
      return None
    }
    let rawHost = if colons == 1 {
      match parse_port(
        authorityChars.to_owned(),
        colon + 1,
        authorityChars.length(),
      ) {
        Some(p) => {
          port = p
          String::from_array(authorityChars[0:colon])
        }
        None => return None
      }
    } else {
      String::from_array(authorityChars)
    }
    match normalize_host(rawHost) {
      Some(value) => host = value
      None => return None
    }
  }
  Some({ scheme: scheme, host: host, port: port })
}

///|
fn host_exposure(host : String) -> Int32 {
  if host.contains_char(':') {
    return match parse_ipv6(host) {
      Some(groups) => ipv6_exposure(groups)
      None => EXPOSURE_RESERVED
    }
  }
  match parse_ipv4(host) {
    Some(address) => return ipv4_exposure(address)
    None => ()
  }
  if numeric_host_candidate(host) {
    return EXPOSURE_RESERVED
  }
  if host == "localhost" ||
    host.has_suffix(".localhost") ||
    host == "ip6-localhost" ||
    host == "ip6-loopback" ||
    host == "localhost.localdomain" {
    return EXPOSURE_LOOPBACK
  }
  if [
    "metadata",
    "metadata.google.internal",
    "metadata.goog",
    "metadata.azure.internal",
    "instance-data",
    "instance-data.ec2.internal",
  ].contains(host) {
    return EXPOSURE_LINK_LOCAL
  }
  0
}

///|
fn url_denies_loopback(host : String) -> Bool {
  let exposure = host_exposure(host)
  (exposure & (EXPOSURE_LOOPBACK | EXPOSURE_LINK_LOCAL | EXPOSURE_RESERVED)) !=
  0
}

///|
fn local_model_url(url : String) -> Bool {
  match parse_url_target(url) {
    Some(target) =>
      target.scheme == "http" &&
      target.port != 0 &&
      (target.host == "127.0.0.1" ||
      target.host == "localhost" ||
      target.host == "::1")
    None => false
  }
}

///|
fn internal_service_url(url : String) -> Bool {
  if url.contains("@") || url.contains("#") || url.contains("?") {
    return false
  }
  match parse_url_target(url) {
    Some(target) => {
      let exposure = host_exposure(target.host)
      if target.scheme == "https" {
        url_denies_loopback(target.host) == false
      } else if env("MB_MODE") == "test" {
        if (exposure & (EXPOSURE_LINK_LOCAL | EXPOSURE_RESERVED)) != 0 {
          false
        } else if exposure == EXPOSURE_LOOPBACK {
          target.port != 0
        } else {
          exposure == EXPOSURE_PRIVATE
        }
      } else {
        false
      }
    }
    None => false
  }
}

///|
fn model_url_https_public(url : String) -> Bool {
  match parse_url_target(url) {
    Some(target) => {
      if target.scheme != "https" || host_exposure(target.host) != 0 {
        return false
      }
      // A single-label host could resolve through a corporate DNS search suffix.
      target.host.contains_char(':') ||
      parse_ipv4(target.host) is Some(_) ||
      target.host.contains_char('.')
    }
    None => false
  }
}

///|
fn connector_url_valid(url : String) -> Bool {
  if url.contains("@") || url.contains("#") || url.contains("?") {
    return false
  }
  match parse_url_target(url) {
    Some(target) =>
      if target.scheme == "https" {
        url_denies_loopback(target.host) == false
      } else {
        env("MB_MODE") == "test" && local_model_url(url)
      }
    None => false
  }
}

///|
fn remote_worker_url_valid(base : String) -> Bool {
  if base.contains("@") || base.contains("#") || base.contains("?") {
    return false
  }
  match parse_url_target(base) {
    Some(target) =>
      if target.scheme == "https" {
        url_denies_loopback(target.host) == false
      } else if target.scheme == "http" {
        target.port != 0 &&
        (target.host == "remote-worker" ||
        target.host == "127.0.0.1" ||
        target.host == "localhost" ||
        target.host == "::1")
      } else {
        false
      }
    None => false
  }
}

///|
/// OAuth token introspection endpoint. Operator configured, must be https and
/// must not point at loopback, link-local, metadata, reserved or credentialed
/// authorities. Private https IdP endpoints stay allowed, matching internal
/// service policy; DNS answers are re-checked and pinned before connecting.
fn oauth_introspect_url_valid(url : String) -> Bool {
  if url.contains("@") || url.contains("#") || url.contains("?") {
    return false
  }
  match parse_url_target(url) {
    Some(target) =>
      target.scheme == "https" && !url_denies_loopback(target.host)
    None => false
  }
}
///|
/// OIDC issuer identifier shared by MCP JWT validation and native interactive
/// login. It must be a bounded HTTPS URL without credentials, query, fragment
/// or loopback/link-local/metadata hosts; a tenant path segment stays allowed.
fn oidc_issuer_valid(issuer : String) -> Bool {
  !issuer.is_empty() &&
  issuer.length() <= 512 &&
  control_free(issuer) &&
  oauth_introspect_url_valid(issuer)
}


///|
/// OIDC JWKS endpoint. Same fail-closed policy as the introspection endpoint
/// (https, no loopback/link-local/metadata/userinfo/query/fragment). Test mode
/// additionally allows a loopback http fixture with an explicit port so the
/// cache and rotation behaviour can be exercised without a trusted CA.
fn oidc_jwks_url_valid(url : String) -> Bool {
  if url.contains("@") || url.contains("#") || url.contains("?") {
    return false
  }
  match parse_url_target(url) {
    Some(target) =>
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
    None => false
  }
}
