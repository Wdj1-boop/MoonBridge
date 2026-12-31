///| MoonBit service-call interceptor: delegation is issued before network I/O.

///|
fn business_headers(a : Json, audience : String, scope : String, credential : String, contentType : String, agentId~ : String = "", interfaceId~ : String = "") -> @http.Headers raise {
  let delegation = issue_delegation(a, audience, [scope], capabilityAgentId=agentId, capabilityInterfaceId=interfaceId)
  let headers : @http.Headers = {
    "Content-Type": contentType,
    "X-MoonBridge-Delegation": s(delegation, "accessToken"),
    "X-MoonBridge-Delegation-Jti": s(delegation, "jti"),
    "X-MoonBridge-Service-Id": audience,
    "X-MoonBridge-Scope": scope,
  }
  if credential.is_empty() {
    headers["Authorization"] = "Bearer " + s(delegation, "accessToken")
  } else {
    headers["Authorization"] = "Bearer " + credential
  }
  headers
}

///|
async fn business_request_raw(a : Json, audience : String, scope : String, httpMethod : String, url : String, credential : String, contentType : String, body : String, soapAction~ : String = "", target~ : String = "service", agentId~ : String = "", interfaceId~ : String = "") -> (Int32, String) {
  let (status, bytes, _) = business_request_bytes(a, audience, scope, httpMethod, url, credential, contentType, body, soapAction~, target~, agentId~, interfaceId~)
  (status, @utf8.decode(bytes))
}

///|
async fn business_request_bytes(a : Json, audience : String, scope : String, httpMethod : String, url : String, credential : String, contentType : String, body : String, soapAction~ : String = "", target~ : String = "service", agentId~ : String = "", interfaceId~ : String = "") -> (Int32, Bytes, String) {
  let headers = business_headers(a, audience, scope, credential, contentType, agentId=agentId, interfaceId=interfaceId)
  if !soapAction.is_empty() { headers["SOAPAction"] = soapAction }
  outbound_guarded(target, url, async fn() {
    @async.with_timeout(10000, () => {
      let kind = if target == "connector" { OutboundConnector } else { OutboundService }
      let proxy = outbound_proxy(kind, url)
      let conn = @http.request_stream(@http.RequestMethod::Extension(httpMethod), url, headers~, proxy~)
      defer conn.close()
      if !body.is_empty() && httpMethod != "GET" { conn.write(@utf8.encode(body)) }
      let response = conn.end_request()
      let buffer = @buffer.Buffer()
      while conn.read() is Some(part) {
        check(buffer.length() + part.length() <= 1048576, 502, "INTERFACE_RESPONSE_LIMIT")
        buffer.write_bytesview(part)
      }
      (response.code, buffer.to_bytes(), response.headers.get("Content-Type").unwrap_or(""))
    })
  })
}

///|
async fn business_request_json(a : Json, audience : String, scope : String, httpMethod : String, url : String, credential : String, body : Json, target~ : String = "service", agentId~ : String = "", interfaceId~ : String = "") -> Json {
  let (status, raw) = business_request_raw(a, audience, scope, httpMethod, url, credential, "application/json", body.stringify(), target~, agentId=agentId, interfaceId=interfaceId)
  check(status >= 200 && status < 300, 502, "INTERFACE_HTTP_STATUS")
  @json.parse(raw, reject_duplicate_keys=true)
}
