///|
// Outbound DNS policy and DNS pinning.
//
// `url_policy.mbt` classifies the *authority* of every administrator or
// operator configured target before any name resolution happens. A host name
// that passes that static check can still resolve to a loopback, link-local,
// metadata or private address, and a hostile authoritative DNS server can
// answer the validation lookup with a public address and the connect lookup
// with an internal one (DNS rebinding).
//
// Every outbound request therefore:
//   1. resolves the host immediately before connecting (both address families),
//   2. requires *every* returned address to stay inside the exposure class the
//      static policy allows for that target kind, and
//   3. dials the already validated address instead of letting the socket layer
//      resolve the name a second time.
//
// Step 3 uses `@http.Proxy::custom_tunnel`: a tunnel in passthrough mode is
// exactly a stream to an address chosen by the caller, and the outer client
// still builds the request line, `Host` header and (for https) the TLS session
// with SNI and certificate validation bound to the original host name.
priv enum OutboundKind {
  OutboundModel
  OutboundService
  OutboundConnector
  OutboundWorker
}

///|
/// Exposure class of a resolved address, reusing the IPv4/IPv6 classification
/// of the static URL policy (loopback, private, link-local, reserved).
fn ip_exposure(ip : @socket.IpAddr) -> Int32 {
  match ip {
    Ipv4(value) => ipv4_exposure(value.to_int64())
    Ipv6(bytes, ..) => {
      let groups : Array[Int32] = []
      let mut index = 0
      while index < 8 {
        let high = bytes[index * 2].to_int()
        let low = bytes[index * 2 + 1].to_int()
        groups.push(high * 256 + low)
        index += 1
      }
      ipv6_exposure(groups)
    }
  }
}

///|
/// URI authority text for a validated address. `Show for IpAddr` already
/// brackets IPv6 literals.
fn ip_authority(ip : @socket.IpAddr) -> String {
  ip.to_string()
}

///|
/// Whether a resolved address may be dialled for the given target kind and
/// scheme. The rules mirror the static validators:
///   - model providers: public unicast for https, loopback for local ollama;
///   - internal services: private or public for https, and in test mode only
///     loopback/private for http fixtures;
///   - connectors: same as services for https, loopback http only in test mode;
///   - remote worker: https public/private, http only loopback or private
///     (the compose service name resolves inside the container network).
fn address_allowed(
  kind : OutboundKind,
  scheme : String,
  ip : @socket.IpAddr,
) -> Bool {
  let exposure = ip_exposure(ip)
  let denied_for_https = (exposure &
  (EXPOSURE_LOOPBACK | EXPOSURE_LINK_LOCAL | EXPOSURE_RESERVED)) !=
    0
  if kind is OutboundModel {
    if scheme == "https" {
      exposure == 0
    } else {
      exposure == EXPOSURE_LOOPBACK
    }
  } else if kind is OutboundConnector {
    if scheme == "https" {
      !denied_for_https
    } else {
      env("MB_MODE") == "test" && exposure == EXPOSURE_LOOPBACK
    }
  } else if kind is OutboundWorker {
    if scheme == "https" {
      !denied_for_https
    } else {
      exposure == EXPOSURE_LOOPBACK || exposure == EXPOSURE_PRIVATE
    }
  } else if scheme == "native" {
    if env("MB_MODE") == "test" {
      exposure == EXPOSURE_LOOPBACK || exposure == EXPOSURE_PRIVATE
    } else {
      !denied_for_https
    }
  } else if scheme == "https" {
    !denied_for_https
  } else if env("MB_MODE") == "test" {
    (exposure & (EXPOSURE_LINK_LOCAL | EXPOSURE_RESERVED)) == 0 &&
    (exposure == EXPOSURE_PRIVATE || exposure == EXPOSURE_LOOPBACK)
  } else {
    false
  }
}

///|
/// Transport scheme of a middleware endpoint folded into the two classes the
/// URL policy understands. Native database/coordination protocols use a
/// dedicated service egress class; the probe below only checks reachability,
/// while their configured client remains responsible for authentication/TLS.
fn secured_scheme(raw : String) -> String {
  if ["postgresql", "postgres", "mysql", "mongodb", "kafka", "zookeeper", "etcd"].contains(raw) {
    "native"
  } else if raw == "https" || raw == "rediss" || raw == "amqps" {
    "https"
  } else if raw == "http" || raw == "redis" || raw == "amqp" {
    "http"
  } else {
    raw
  }
}

///|
async fn resolve_family_once(
  host : String,
  port : UInt16,
  preference : @socket.IpProtocolPreference,
) -> @socket.Addr? {
  try {
    Some(@socket.Addr::resolve(host, port~, protocol=preference))
  } catch {
    _ => None
  }
}

///|
/// Resolve both address families inside a single bounded window. A missing
/// family is not an error; an empty result is handled by the caller.
async fn resolve_candidates(host : String, port : UInt16) -> Array[@socket.Addr] {
  let result : Array[@socket.Addr] = []
  try {
    @async.with_timeout(5000, () => {
      if resolve_family_once(
        host,
        port,
        @socket.IpProtocolPreference::OnlyV4,
      ) is Some(addr) {
        result.push(addr)
      }
      if resolve_family_once(
        host,
        port,
        @socket.IpProtocolPreference::OnlyV6,
      ) is Some(addr) {
        result.push(addr)
      }
    })
  } catch {
    _ => ()
  }
  result
}

///|
/// Resolve and classify every candidate address an outbound request may use.
/// Literal addresses never trigger a lookup: the static validator already
/// classified them and the pinned connection uses the same literal. Every
/// returned address passed `address_allowed`, so any of them is safe to dial
/// and none of them can be swapped by a second resolution.
async fn resolve_outbound_candidates(
  kind : OutboundKind,
  scheme : String,
  host : String,
  port : UInt16,
) -> Array[@socket.Addr] raise {
  if host.contains_char(':') || parse_ipv4(host) is Some(_) {
    let ip = @socket.IpAddr::IpAddr(host) catch {
      _ => raise Reject(502, "OUTBOUND_HOST_BLOCKED")
    }
    check(address_allowed(kind, scheme, ip), 502, "OUTBOUND_HOST_BLOCKED")
    return [@socket.Addr::Addr(ip, port)]
  }
  let resolved = resolve_candidates(host, port)
  check(!resolved.is_empty(), 502, "OUTBOUND_DNS_FAILED")
  for addr in resolved {
    check(address_allowed(kind, scheme, addr.ip), 502, "OUTBOUND_HOST_BLOCKED")
  }
  resolved
}

///|
/// HTTP client connection bound to an already validated address. The stream is
/// switched to passthrough mode so the caller can layer TLS and HTTP framing
/// over it without any further name resolution. Candidates are tried in order,
/// which keeps the multi-address fallback of the socket layer for the
/// addresses that passed validation (IPv4 first, then IPv6).
async fn pinned_tunnel(
  candidates : Array[@socket.Addr],
  port : UInt16,
) -> @http.ClientConnection raise {
  for addr in candidates {
    let connection = @http.ClientConnection::ClientConnection(
      "http://\{ip_authority(addr.ip)}:\{port}",
    ) catch {
      _ => continue
    }
    connection.enter_passthrough_mode()
    return connection
  }
  raise Reject(502, "OUTBOUND_CONNECT_FAILED")
}

///|
/// Port used for a target when the URL does not spell one out.
fn effective_port(target : UrlTarget) -> Int32 {
  if target.port != 0 {
    target.port
  } else if target.scheme == "https" {
    443
  } else {
    80
  }
}

///|
/// Build the DNS-pinned transport for one outbound request to `url`.
async fn outbound_proxy(
  kind : OutboundKind,
  url : String,
) -> @http.Proxy raise {
  let target = match parse_url_target(url) {
    Some(value) => value
    None => raise Reject(502, "OUTBOUND_HOST_BLOCKED")
  }
  let port = effective_port(target)
  let candidates = resolve_outbound_candidates(
    kind,
    target.scheme,
    target.host,
    port.to_uint16(),
  )
  let tunnel = try {
    pinned_tunnel(candidates, port.to_uint16())
  } catch {
    _ => raise Reject(502, "OUTBOUND_CONNECT_FAILED")
  }
  @http.Proxy::custom_tunnel(fn(_host, _port) { tunnel })
}
