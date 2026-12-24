///|
test "resolved address exposure mirrors the static url policy" {
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("127.0.0.1")), EXPOSURE_LOOPBACK)
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("::1")), EXPOSURE_LOOPBACK)
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("10.1.2.3")), EXPOSURE_PRIVATE)
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("172.16.0.1")), EXPOSURE_PRIVATE)
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("192.168.1.5")), EXPOSURE_PRIVATE)
  assert_eq(
    ip_exposure(@socket.IpAddr::IpAddr("169.254.169.254")),
    EXPOSURE_LINK_LOCAL,
  )
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("100.64.0.1")), EXPOSURE_RESERVED)
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("224.0.0.1")), EXPOSURE_RESERVED)
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("8.8.8.8")), 0)
  assert_eq(
    ip_exposure(@socket.IpAddr::IpAddr("::ffff:127.0.0.1")),
    EXPOSURE_LOOPBACK,
  )
  assert_eq(
    ip_exposure(@socket.IpAddr::IpAddr("::ffff:169.254.169.254")),
    EXPOSURE_LINK_LOCAL,
  )
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("fc00::1")), EXPOSURE_PRIVATE)
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("fd00::1")), EXPOSURE_PRIVATE)
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("fe80::1")), EXPOSURE_LINK_LOCAL)
  assert_eq(
    ip_exposure(@socket.IpAddr::IpAddr("64:ff9b::7f00:1")),
    EXPOSURE_LOOPBACK,
  )
  assert_eq(
    ip_exposure(@socket.IpAddr::IpAddr("2002:7f00:0001::")),
    EXPOSURE_LOOPBACK,
  )
  assert_eq(ip_exposure(@socket.IpAddr::IpAddr("2001:4860:4860::8888")), 0)
}

///|
test "outbound address class depends on target kind and scheme" {
  let previous = @env.get_env_var("MB_MODE")
  @env.unset_env_var("MB_MODE")
  let loopback = @socket.IpAddr::IpAddr("127.0.0.1")
  let public = @socket.IpAddr::IpAddr("8.8.8.8")
  let private = @socket.IpAddr::IpAddr("10.0.0.5")
  let metadata = @socket.IpAddr::IpAddr("169.254.169.254")
  // Model providers stay public-only over https and loopback-only for ollama.
  assert_true(address_allowed(OutboundModel, "https", public))
  assert_false(address_allowed(OutboundModel, "https", private))
  assert_false(address_allowed(OutboundModel, "https", loopback))
  assert_false(address_allowed(OutboundModel, "https", metadata))
  assert_true(address_allowed(OutboundModel, "http", loopback))
  assert_false(address_allowed(OutboundModel, "http", private))
  // Internal services keep private https but never loopback or metadata.
  assert_true(address_allowed(OutboundService, "https", private))
  assert_true(address_allowed(OutboundService, "https", public))
  assert_false(address_allowed(OutboundService, "https", loopback))
  assert_false(address_allowed(OutboundService, "https", metadata))
  assert_false(address_allowed(OutboundService, "http", private))
  assert_true(address_allowed(OutboundService, "native", private))
  assert_false(address_allowed(OutboundService, "native", loopback))
  assert_false(address_allowed(OutboundService, "native", metadata))
  assert_false(address_allowed(OutboundConnector, "https", loopback))
  assert_false(address_allowed(OutboundConnector, "http", loopback))
  assert_true(address_allowed(OutboundWorker, "http", private))
  assert_false(address_allowed(OutboundWorker, "http", public))
  // Test mode adds loopback/private http fixtures, never metadata addresses.
  @env.set_env_var("MB_MODE", "test")
  assert_true(address_allowed(OutboundService, "http", loopback))
  assert_true(address_allowed(OutboundService, "http", private))
  assert_false(address_allowed(OutboundService, "http", metadata))
  assert_false(address_allowed(OutboundService, "http", public))
  assert_true(address_allowed(OutboundService, "native", loopback))
  assert_true(address_allowed(OutboundService, "native", private))
  assert_false(address_allowed(OutboundService, "native", public))
  assert_true(address_allowed(OutboundConnector, "http", loopback))
  assert_false(address_allowed(OutboundConnector, "http", private))
  assert_true(address_allowed(OutboundWorker, "http", loopback))
  assert_true(address_allowed(OutboundWorker, "http", private))
  match previous {
    Some(value) => @env.set_env_var("MB_MODE", value)
    None => @env.unset_env_var("MB_MODE")
  }
}

///|
test "secured middleware schemes fold into the url policy classes" {
  assert_eq(secured_scheme("https"), "https")
  assert_eq(secured_scheme("rediss"), "https")
  assert_eq(secured_scheme("amqps"), "https")
  assert_eq(secured_scheme("postgresql"), "native")
  assert_eq(secured_scheme("postgres"), "native")
  assert_eq(secured_scheme("mysql"), "native")
  assert_eq(secured_scheme("mongodb"), "native")
  assert_eq(secured_scheme("kafka"), "native")
  assert_eq(secured_scheme("zookeeper"), "native")
  assert_eq(secured_scheme("etcd"), "native")
  assert_eq(secured_scheme("http"), "http")
  assert_eq(secured_scheme("redis"), "http")
  assert_eq(secured_scheme("amqp"), "http")
  assert_eq(secured_scheme("other"), "other")
}

///|
async test "literal targets skip dns and keep their validated address" {
  let v4 = resolve_outbound_candidates(OutboundModel, "https", "8.8.8.8", 443)
  assert_eq(v4.length(), 1)
  assert_eq(ip_authority(v4[0].ip), "8.8.8.8")
  assert_eq(v4[0].port, 443)
  let v6 = resolve_outbound_candidates(
    OutboundModel,
    "https",
    "2001:4860:4860::8888",
    443,
  )
  assert_eq(v6.length(), 1)
  assert_eq(ip_authority(v6[0].ip), "[2001:4860:4860::8888]")
  let blocked = try {
    ignore(resolve_outbound_candidates(OutboundModel, "https", "10.0.0.5", 443))
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(blocked, "OUTBOUND_HOST_BLOCKED")
}

///|
async test "host names fail closed on dns errors and rebinding answers" {
  let unresolvable = try {
    ignore(
      resolve_outbound_candidates(
        OutboundModel,
        "https",
        "outbound-dns-probe.invalid",
        443,
      ),
    )
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(unresolvable, "OUTBOUND_DNS_FAILED")
  let loopback = resolve_outbound_candidates(
    OutboundModel,
    "http",
    "localhost",
    11434,
  )
  assert_true(loopback.length() >= 1)
  assert_eq(ip_exposure(loopback[0].ip), EXPOSURE_LOOPBACK)
  let rebound = try {
    ignore(resolve_outbound_candidates(OutboundModel, "https", "localhost", 443))
    "OK"
  } catch {
    Reject(_, code) => code
    _ => "OTHER"
  }
  assert_eq(rebound, "OUTBOUND_HOST_BLOCKED")
}

///|
async test "pinned transport serves a validated loopback service" {
  let previous = @env.get_env_var("MB_MODE")
  @env.set_env_var("MB_MODE", "test")
  defer {
    match previous {
      Some(value) => @env.set_env_var("MB_MODE", value)
      None => @env.unset_env_var("MB_MODE")
    }
  }
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever(async fn(request, conn) {
        if request.path == "/echo" {
          let received = StringBuilder()
          while conn.text.read() is Some(chunk) {
            received.write_string(chunk)
          }
          conn.send_response(200, "OK")
          conn.text.write("echo:" + received.to_string())
        } else {
          conn.send_response(200, "OK")
          conn.text.write("pinned-ok")
        }
      })
    })
    let port = server.local_addr().port
    let url = "http://127.0.0.1:\{port}/outbound"
    let proxy = outbound_proxy(OutboundService, url)
    let (response, body) = @http.get(url, proxy~)
    assert_eq(response.code, 200)
    assert_eq(body.text(), "pinned-ok")
    // 与模型/连接器调用一致：POST 流式请求体也经由钉扎连接发送。
    let echo = "http://127.0.0.1:\{port}/echo"
    let echoProxy = outbound_proxy(OutboundService, echo)
    let conn = @http.post_stream(echo, headers={
      "Content-Type": "application/json",
    }, proxy=echoProxy)
    defer conn.close()
    conn.write(@utf8.encode("{\"ping\":1}"))
    let posted = conn.end_request()
    assert_eq(posted.code, 200)
    let buffer = @buffer.Buffer()
    while conn.read() is Some(part) {
      buffer.write_bytesview(part)
    }
    assert_eq(@utf8.decode(buffer.to_bytes()), "echo:{\"ping\":1}")
    // 首个已验证地址不可达时继续尝试下一个候选地址（保留多地址容错）。
    let candidates = [
      @socket.Addr::parse("127.0.0.2:\{port}"),
      @socket.Addr::parse("127.0.0.1:\{port}"),
    ]
    let fallback = pinned_tunnel(candidates, port)
    let fallbackProxy = @http.Proxy::custom_tunnel(fn(_host, _port) { fallback })
    let (retried, retriedBody) = @http.get(url, proxy=fallbackProxy)
    assert_eq(retried.code, 200)
    assert_eq(retriedBody.text(), "pinned-ok")
    let blocked = try {
      ignore(
        outbound_proxy(OutboundService, "http://169.254.169.254/latest/meta-data"),
      )
      "OK"
    } catch {
      Reject(_, code) => code
      _ => "OTHER"
    }
    assert_eq(blocked, "OUTBOUND_HOST_BLOCKED")
  })
}
