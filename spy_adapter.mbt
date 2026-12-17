///| Deterministic in-memory Adapter double and counting spy. It performs no
/// network I/O and is explicitly a P0 test/fault-injection port, not a real
/// upstream integration.

///|
pub(all) enum SpyCommitMode {
  SpyApply
  SpyFailExplicit
  SpyNotExecuted
  SpyStaleFence
  SpyTimeoutBeforeWrite
  SpyUnavailableBeforeWrite
  SpyConnectionResetAfterWrite
  SpyTimeoutAfterWrite
}

///|
pub(all) enum SpyCompensationMode {
  SpyCompensateOk
  SpyCompensateFail
  SpyCompensateTimeout
}

///|
pub struct SpyHttpAdapter {
  requests : Array[HttpRequest]
  dryrun_expires_at : String
  mut query_response_body : String
  mut status_override : String?
  mut commit_mode : SpyCommitMode
  mut compensation_mode : SpyCompensationMode
  mut dryrun_calls : Int
  mut commit_calls : Int
  mut query_calls : Int
  mut status_calls : Int
  mut compensation_calls : Int
  mut compensation_writes : Int
  mut business_writes : Int
  mut unfiltered_fetches : Int
  applied_upstream_ids : Map[String, String]
  applied_results : Map[String, Json]
}

///|
pub fn SpyHttpAdapter::new(dryrun_expires_at : String) -> SpyHttpAdapter {
  let query_body = "{\"orderId\":\"SO1001\",\"status\":\"PAID\",\"amountMinor\":19900,\"currency\":\"CNY\",\"internalNote\":\"secret\",\"customer\":{\"name\":\"Alice\",\"email\":\"alice@example.com\",\"secret\":\"hidden\"}}"
  {
    requests: [],
    dryrun_expires_at,
    query_response_body: query_body,
    status_override: None,
    commit_mode: SpyApply,
    compensation_mode: SpyCompensateOk,
    dryrun_calls: 0,
    commit_calls: 0,
    query_calls: 0,
    status_calls: 0,
    compensation_calls: 0,
    compensation_writes: 0,
    business_writes: 0,
    unfiltered_fetches: 0,
    applied_upstream_ids: Map([]),
    applied_results: Map([]),
  }
}

///|
pub fn SpyHttpAdapter::set_commit_mode(self : SpyHttpAdapter, mode : SpyCommitMode) -> Unit {
  self.commit_mode = mode
}

///|
pub fn SpyHttpAdapter::set_compensation_mode(
  self : SpyHttpAdapter,
  mode : SpyCompensationMode,
) -> Unit {
  self.compensation_mode = mode
}

///|
pub fn SpyHttpAdapter::set_query_response(self : SpyHttpAdapter, body : String) -> Unit {
  self.query_response_body = body
}

///|
pub fn SpyHttpAdapter::set_status_override(self : SpyHttpAdapter, body : String?) -> Unit {
  self.status_override = body
}

///|
pub fn SpyHttpAdapter::last_request(self : SpyHttpAdapter) -> HttpRequest? {
  if self.requests.length() == 0 {
    None
  } else {
    Some(self.requests[self.requests.length() - 1])
  }
}

///|
fn adapter_string_field(map : Map[String, Json], key : String, fallback : String) -> String {
  match map.get(key) {
    Some(Json::String(value)) => value
    _ => fallback
  }
}

///|
fn SpyHttpAdapter::adapter_dryrun_reply(
  self : SpyHttpAdapter,
  request : HttpRequest,
) -> HttpReply {
  let params = match parse_json_text_strict(request.body_json) {
    Ok(value) => value
    Err(_) => Json::object(Map([]))
  }
  let params_hash = match canonical_params_hash(
    AsciiNfcNormalizer::new(),
    Fnv1a64Hasher::new(),
    params,
  ) {
    Ok(value) => value
    Err(_) => "hash-error"
  }
  let diff_map : Map[String, Json] = Map([])
  diff_map["capability"] = Json::string(request.capability)
  diff_map["baseVersion"] = Json::number(7.0)
  diff_map["after"] = params
  diff_map["before"] = Json::object(Map([]))
  let diff = Json::object(diff_map)
  let diff_hash = match canonical_json_hash(Fnv1a64Hasher::new(), diff) {
    Ok(value) => value
    Err(_) => "hash-error"
  }
  let reply_map : Map[String, Json] = Map([])
  reply_map["dryRunId"] = Json::string("dr_" + request.operation_id)
  reply_map["baseVersion"] = Json::number(7.0)
  reply_map["paramsHash"] = Json::string(params_hash)
  reply_map["normalizedDiff"] = diff
  reply_map["diffHash"] = Json::string(diff_hash)
  reply_map["expiresAt"] = Json::string(self.dryrun_expires_at)
  {
    status: 200,
    body: Json::object(reply_map).stringify(),
  }
}

///|
fn SpyHttpAdapter::adapter_apply_once(self : SpyHttpAdapter, request : HttpRequest) -> (String, Json) {
  match self.applied_upstream_ids.get(request.operation_id) {
    Some(upstream_id) =>
      match self.applied_results.get(request.operation_id) {
        Some(result) => (upstream_id, result)
        None => (upstream_id, Json::object(Map([])))
      }
    None => {
      let params = match parse_json_text_strict(request.body_json) {
        Ok(Json::Object(map)) => map
        _ => Map([])
      }
      let upstream_id = "rf_" + request.operation_id
      let amount = params_refund_amount_minor(Json::object(params))
      let currency = adapter_string_field(params, "currency", "CNY")
      let result_map : Map[String, Json] = Map([])
      result_map["refundId"] = Json::string(upstream_id)
      result_map["status"] = Json::string("REFUNDED")
      result_map["amountMinor"] = Json::number(amount.to_double())
      result_map["currency"] = Json::string(currency)
      result_map["internalSecret"] = Json::string("never-expose")
      let result = Json::object(result_map)
      self.applied_upstream_ids[request.operation_id] = upstream_id
      self.applied_results[request.operation_id] = result
      self.business_writes = self.business_writes + 1
      (upstream_id, result)
    }
  }
}

///|
fn SpyHttpAdapter::adapter_commit_reply(self : SpyHttpAdapter, request : HttpRequest) -> Result[HttpReply, HttpFailure] {
  match self.commit_mode {
    SpyStaleFence => Ok({ status: 409, body: "{\"outcome\":\"STALE_FENCE\"}" })
    SpyTimeoutBeforeWrite => Err(Timeout)
    SpyUnavailableBeforeWrite => Err(Unavailable)
    SpyFailExplicit => Ok({
      status: 422,
      body: "{\"outcome\":\"FAILED\",\"reason\":\"upstream_rule_rejected\"}",
    })
    SpyNotExecuted => Ok({ status: 200, body: "{\"outcome\":\"NOT_EXECUTED\"}" })
    SpyApply => {
      let (upstream_id, result) = self.adapter_apply_once(request)
      let reply_map : Map[String, Json] = Map([])
      reply_map["outcome"] = Json::string("APPLIED")
      reply_map["upstreamId"] = Json::string(upstream_id)
      reply_map["result"] = result
      Ok({ status: 200, body: Json::object(reply_map).stringify() })
    }
    SpyConnectionResetAfterWrite => {
      let _ = self.adapter_apply_once(request)
      Err(ConnectionReset)
    }
    SpyTimeoutAfterWrite => {
      let _ = self.adapter_apply_once(request)
      Err(Timeout)
    }
  }
}

///|
fn SpyHttpAdapter::adapter_status_reply(self : SpyHttpAdapter, request : HttpRequest) -> HttpReply {
  match self.status_override {
    Some(body) => { status: 200, body }
    None =>
      match self.applied_upstream_ids.get(request.operation_id) {
        Some(upstream_id) =>
          match self.applied_results.get(request.operation_id) {
            Some(result) => {
              let reply_map : Map[String, Json] = Map([])
              reply_map["outcome"] = Json::string("APPLIED")
              reply_map["upstreamId"] = Json::string(upstream_id)
              reply_map["result"] = result
              { status: 200, body: Json::object(reply_map).stringify() }
            }
            None => { status: 200, body: "{\"outcome\":\"NOT_EXECUTED\"}" }
          }
        None => { status: 200, body: "{\"outcome\":\"NOT_EXECUTED\"}" }
      }
  }
}

///|
pub impl HttpPort for SpyHttpAdapter with fn call(
  self : SpyHttpAdapter,
  request : HttpRequest,
) -> Result[HttpReply, HttpFailure] {
  self.requests.push(request)
  if request.row_policy_ref.is_empty() {
    self.unfiltered_fetches = self.unfiltered_fetches + 1
    return Ok({ status: 403, body: "{\"error\":\"row_policy_required\"}" })
  }
  if request.http_method == "POST" && request.path == "/dryrun" {
    self.dryrun_calls = self.dryrun_calls + 1
    return Ok(self.adapter_dryrun_reply(request))
  }
  if request.http_method == "POST" && request.path == "/refund/create" {
    self.commit_calls = self.commit_calls + 1
    return self.adapter_commit_reply(request)
  }
  if request.http_method == "GET" && request.path == "/orders/query" {
    self.query_calls = self.query_calls + 1
    if request.row_policy_ref != "own-tenant-order" {
      self.unfiltered_fetches = self.unfiltered_fetches + 1
      return Ok({ status: 403, body: "{\"error\":\"row_policy_mismatch\"}" })
    }
    return Ok({ status: 200, body: self.query_response_body })
  }
  if request.http_method == "GET" && request.path == "/refund/status" {
    self.status_calls = self.status_calls + 1
    return Ok(self.adapter_status_reply(request))
  }
  if request.http_method == "POST" && request.path == "/refund/cancel" {
    self.compensation_calls = self.compensation_calls + 1
    match self.compensation_mode {
      SpyCompensateOk => {
        self.compensation_writes = self.compensation_writes + 1
        let reply_map : Map[String, Json] = Map([])
        reply_map["outcome"] = Json::string("COMPENSATED")
        reply_map["compensationId"] = Json::string("cc_" + request.operation_id)
        return Ok({ status: 200, body: Json::object(reply_map).stringify() })
      }
      SpyCompensateFail => return Ok({
        status: 422,
        body: "{\"outcome\":\"FAILED\",\"reason\":\"compensation_rejected\"}",
      })
      SpyCompensateTimeout => return Err(Timeout)
    }
  }
  Ok({ status: 404, body: "{\"error\":\"not_found\"}" })
}
