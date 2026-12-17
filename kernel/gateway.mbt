///| Gateway coordination functions over explicit StorePort/HttpPort/IdGen/
/// Normalizer/Hasher ports. This is a P0 deterministic in-memory vertical
/// slice; it does not claim production transport, identity or durability.

///|
pub fn p0_adapter_version() -> String {
  "p0-memory-adapter-v1"
}

///|
/// Trusted approval service helper: creates a binding from the authoritative
/// operation. Tests tamper individual fields to prove commit rejects them.
pub fn make_approval_binding(
  op : Operation,
  approval_id : String,
  approvers : Array[String],
  end_user_confirmed : Bool,
  expires_at_ms : Int64,
) -> ApprovalBinding {
  {
    approval_id,
    operation_id: op.operation_id,
    dry_run_id: op.dry_run_id,
    params_hash: op.params_hash,
    diff_hash: op.diff_hash,
    base_version: op.base_version,
    policy_version: op.policy_version,
    contract_version: op.contract_version,
    adapter_version: op.adapter_version,
    tenant: op.tenant,
    user_id: op.user_id,
    agent_id: op.agent_id,
    task_id: op.task_id,
    risk: op.risk,
    user_auth_epoch: op.user_auth_epoch,
    agent_auth_epoch: op.agent_auth_epoch,
    approvers,
    end_user_confirmed,
    expires_at_ms,
  }
}

///|
fn ok_response(
  request_id : String,
  trace_id : String,
  data : Json,
  operation_id : String?,
  audit_id : String?,
  idempotent_replay : Bool,
) -> ApiResponse {
  {
    protocol_version: "1.0",
    request_id,
    operation_id,
    ok: true,
    data,
    error: None,
    audit_id,
    trace_id,
    idempotent_replay,
  }
}

///|
fn failure_response(
  request_id : String,
  trace_id : String,
  code : ErrorCode,
  status : OperationState,
  operation_id : String?,
  audit_id : String?,
  retryable_override : Bool?,
  retry_after : Int?,
) -> ApiResponse {
  let retryable = match retryable_override {
    Some(value) => value
    None => code.default_retryable()
  }
  let err : ApiError = {
    code,
    message: code.sanitized_message(),
    retryable,
    operation_status: status,
    retry_after,
  }
  {
    protocol_version: "1.0",
    request_id,
    operation_id,
    ok: false,
    data: Json::null(),
    error: Some(err),
    audit_id,
    trace_id,
    idempotent_replay: false,
  }
}

///|
fn[S : StorePort] status_or_init(store : S, operation_id : String) -> OperationState {
  match StorePort::get_operation(store, operation_id) {
    Ok(op) => op.state
    Err(_) => INIT
  }
}

///|
fn[S : StorePort] failure_for_store_error(
  store : S,
  code : ErrorCode,
  request_id : String,
  trace_id : String,
  operation_id : String,
) -> ApiResponse {
  failure_response(
    request_id,
    trace_id,
    code,
    status_or_init(store, operation_id),
    Some(operation_id),
    StorePort::last_audit_id(store, operation_id),
    Some(false),
    None,
  )
}

///|
fn json_map(value : Json) -> Result[Map[String, Json], ErrorCode] {
  match value {
    Json::Object(map) => Ok(map)
    _ => Err(SCHEMA_INVALID)
  }
}

///|
fn map_int64(map : Map[String, Json], key : String) -> Result[Int64, ErrorCode] {
  match map.get(key) {
    Some(Json::Number(number, ..)) => {
      if !number.is_finite() || number < 0.0 || number > 9007199254740991.0 {
        return Err(SCHEMA_INVALID)
      }
      let value = number.to_int64()
      if value.to_double() != number {
        return Err(SCHEMA_INVALID)
      }
      Ok(value)
    }
    _ => Err(SCHEMA_INVALID)
  }
}

///|
fn map_string(map : Map[String, Json], key : String) -> Result[String, ErrorCode] {
  match map.get(key) {
    Some(Json::String(value)) => Ok(value)
    _ => Err(SCHEMA_INVALID)
  }
}

///|
fn project_result_json(spec : CapabilitySpec, result_json : String?) -> Json {
  match result_json {
    Some(text) =>
      match parse_json_text_strict(text) {
        Ok(value) => project_readable(value, spec.readable_fields, spec.masking)
        Err(_) => Json::null()
      }
    None => Json::null()
  }
}

///|
/// Maps an operation state to the unified response contract. SUCCEEDED and
/// COMPENSATED are ok responses; UNKNOWN, failure, pending and manual review
/// remain explicit exceptional states and are never reported as success.
pub fn[S : StorePort] operation_status_response(
  store : S,
  operation_id : String,
  spec : CapabilitySpec,
  request_id : String,
  trace_id : String,
  idempotent_replay : Bool,
) -> ApiResponse {
  let op = match StorePort::get_operation(store, operation_id) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        request_id,
        trace_id,
        PRECONDITION_FAILED,
        INIT,
        Some(operation_id),
        None,
        Some(false),
        None,
      )
  }
  let audit_id = StorePort::last_audit_id(store, operation_id)
  let code : ErrorCode? = match op.state {
    SUCCEEDED | COMPENSATED => None
    UNKNOWN => Some(OPERATION_UNKNOWN)
    COMPENSATION_FAILED => Some(COMPENSATION_FAILED)
    FAILED => Some(UPSTREAM_ERROR)
    _ => Some(OPERATION_PENDING)
  }
  match code {
    None => {
      let data_map : Map[String, Json] = Map([])
      data_map["operationId"] = Json::string(op.operation_id)
      data_map["operationStatus"] = Json::string(op.state.wire_name())
      data_map["capability"] = Json::string(op.capability)
      data_map["result"] = project_result_json(spec, op.result_json)
      data_map["originalWriteObserved"] = Json::boolean(op.original_write_observed)
      ok_response(
        request_id,
        trace_id,
        Json::object(data_map),
        Some(op.operation_id),
        audit_id,
        idempotent_replay,
      )
    }
    Some(error_code) => {
      let response = failure_response(
        request_id,
        trace_id,
        error_code,
        op.state,
        Some(op.operation_id),
        audit_id,
        Some(false),
        None,
      )
      if idempotent_replay {
        { ..response, idempotent_replay: true }
      } else {
        response
      }
    }
  }
}

///|
priv struct ParsedDryRunReply {
  dry_run_id : String
  base_version : Int64
  expires_at_ms : Int64
  expires_at_text : String
  normalized_diff : Json
  diff_json : String
  diff_hash : String
}

///|
fn[N : NormalizerPort, D : Hasher] parse_dryrun_reply(
  normalizer : N,
  hasher : D,
  body : String,
  expected_params_hash : String,
) -> Result[ParsedDryRunReply, ErrorCode] {
  let parsed = match parse_json_text_strict(body) {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  let map = match json_map(parsed) {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  let dry_run_id = match map_string(map, "dryRunId") {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  if !is_safe_id(dry_run_id, 1, 128) {
    return Err(UPSTREAM_ERROR)
  }
  let base_version = match map_int64(map, "baseVersion") {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  let params_hash = match map_string(map, "paramsHash") {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  if params_hash != expected_params_hash {
    return Err(UPSTREAM_ERROR)
  }
  let raw_diff = match map.get("normalizedDiff") {
    Some(value) =>
      match value {
        Json::Object(_) => value
        _ => return Err(UPSTREAM_ERROR)
      }
    None => return Err(UPSTREAM_ERROR)
  }
  let normalized_diff = match normalize_json(normalizer, raw_diff) {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  let diff_json = match canonicalize_jcs(normalized_diff) {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  let diff_hash = Hasher::digest(hasher, @utf8.encode(diff_json))
  let claimed_diff_hash = match map_string(map, "diffHash") {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  if claimed_diff_hash != diff_hash {
    return Err(UPSTREAM_ERROR)
  }
  let expires_at_text = match map_string(map, "expiresAt") {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  let expires_at_ms = match parse_rfc3339_ms(expires_at_text) {
    Ok(value) => value
    Err(_) => return Err(UPSTREAM_ERROR)
  }
  Ok({
    dry_run_id,
    base_version,
    expires_at_ms,
    expires_at_text,
    normalized_diff,
    diff_json,
    diff_hash,
  })
}

///|
priv enum AdapterCommitReply {
  AppliedReply(String, String)
  FailedReply(String)
  NotExecutedReply
  StaleFenceReply
  UnknownReply
}

///|
fn parse_commit_reply(status : Int, body : String) -> AdapterCommitReply {
  if status == 409 {
    return StaleFenceReply
  }
  let parsed = match parse_json_text_strict(body) {
    Ok(value) => value
    Err(_) => return UnknownReply
  }
  let map = match json_map(parsed) {
    Ok(value) => value
    Err(_) => return UnknownReply
  }
  let outcome = match map.get("outcome") {
    Some(Json::String(value)) => value
    _ => return UnknownReply
  }
  if outcome == "APPLIED" && status == 200 {
    let upstream_id = match map.get("upstreamId") {
      Some(Json::String(value)) if !value.is_empty() && value.to_array().length() <= 128 => value
      _ => return UnknownReply
    }
    let result = match map.get("result") {
      Some(value) =>
        match value {
          Json::Object(_) => value
          _ => return UnknownReply
        }
      None => return UnknownReply
    }
    let result_json = match canonicalize_jcs(result) {
      Ok(value) => value
      Err(_) => return UnknownReply
    }
    return AppliedReply(upstream_id, result_json)
  }
  if outcome == "FAILED" && (status == 422 || status == 200) {
    let reason = match map.get("reason") {
      Some(Json::String(value)) if is_safe_reason(value) => value
      _ => return UnknownReply
    }
    return FailedReply(reason)
  }
  if outcome == "NOT_EXECUTED" && (status == 409 || status == 422 || status == 200) {
    return NotExecutedReply
  }
  UnknownReply
}

///|
fn parse_status_reply(status : Int, body : String) -> ReconcileObservation {
  if status != 200 {
    return StillUnknown
  }
  let parsed = match parse_json_text_strict(body) {
    Ok(value) => value
    Err(_) => return StillUnknown
  }
  let map = match json_map(parsed) {
    Ok(value) => value
    Err(_) => return StillUnknown
  }
  let outcome = match map.get("outcome") {
    Some(Json::String(value)) => value
    _ => return StillUnknown
  }
  if outcome == "APPLIED" {
    let upstream_id = match map.get("upstreamId") {
      Some(Json::String(value)) if !value.is_empty() && value.to_array().length() <= 128 => value
      _ => return StillUnknown
    }
    let result = match map.get("result") {
      Some(value) =>
        match value {
          Json::Object(_) => value
          _ => return StillUnknown
        }
      None => return StillUnknown
    }
    let result_json = match canonicalize_jcs(result) {
      Ok(value) => value
      Err(_) => return StillUnknown
    }
    return Applied(upstream_id, result_json)
  }
  if outcome == "FAILED" {
    let reason = match map.get("reason") {
      Some(Json::String(value)) if is_safe_reason(value) => value
      _ => return StillUnknown
    }
    return Failed(reason)
  }
  if outcome == "NOT_EXECUTED" {
    return NotExecuted
  }
  if outcome == "MANUAL_REVIEW" {
    let reason = match map.get("reason") {
      Some(Json::String(value)) if is_safe_reason(value) => value
      _ => return StillUnknown
    }
    return ManualReview(reason)
  }
  StillUnknown
}

///|
fn[S : StorePort] dryrun_replay_response(
  store : S,
  existing : IdempotencyRecord,
  request_id : String,
  trace_id : String,
) -> ApiResponse {
  let op = match StorePort::get_operation(store, existing.operation_id) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        request_id,
        trace_id,
        PRECONDITION_FAILED,
        INIT,
        Some(existing.operation_id),
        None,
        Some(false),
        None,
      )
  }
  let dry_run = match StorePort::get_dryrun(store, op.dry_run_id) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        request_id,
        trace_id,
        PRECONDITION_FAILED,
        op.state,
        Some(op.operation_id),
        StorePort::last_audit_id(store, op.operation_id),
        Some(false),
        None,
      )
  }
  let data_map : Map[String, Json] = Map([])
  data_map["operationId"] = Json::string(op.operation_id)
  data_map["operationStatus"] = Json::string(op.state.wire_name())
  data_map["approvalRequired"] = Json::boolean(op.risk.requires_approval())
  data_map["dryRunId"] = Json::string(dry_run.dry_run_id)
  data_map["baseVersion"] = Json::number(dry_run.base_version.to_double())
  data_map["paramsHash"] = Json::string(dry_run.params_hash)
  data_map["diffHash"] = Json::string(dry_run.diff_hash)
  data_map["expiresAt"] = Json::number(dry_run.expires_at_ms.to_double())
  ok_response(
    request_id,
    trace_id,
    Json::object(data_map),
    Some(op.operation_id),
    StorePort::last_audit_id(store, op.operation_id),
    true,
  )
}

///|
/// R2 dry-run entry point: authenticates through trusted identity, checks
/// schema and field permissions before a server-side adapter dry-run, then
/// atomically creates the operation, dry-run record and idempotency binding.
pub fn[S : StorePort, H : HttpPort, I : IdGen, N : NormalizerPort, D : Hasher] execute_dryrun(
  store : S,
  adapter : H,
  id_gen : I,
  normalizer : N,
  hasher : D,
  identity : TrustedIdentity,
  envelope : ParsedEnvelope,
  now_ms : Int64,
) -> ApiResponse {
  if envelope.mode != DryRun {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      SCHEMA_INVALID,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  let spec = match capability_spec(envelope.capability) {
    Some(value) => value
    None =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        AUTHZ_DENIED,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  if !spec.is_write || spec.risk == R3 {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      AUTHZ_DENIED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  if envelope.contract_version != spec.contract_version {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      PRECONDITION_FAILED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  match StorePort::authorize_request(store, identity, spec.scope, now_ms) {
    Ok(_) => ()
    Err(_) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        AUTHZ_DENIED,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  if StorePort::safety_blocks_dryrun(
    store,
    identity.tenant,
    identity.agent_id,
    spec.capability,
  ) {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      AUTHZ_DENIED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  if envelope.deadline_ms <= now_ms {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      PRECONDITION_FAILED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  if !StorePort::audit_available(store) {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      AUDIT_UNAVAILABLE,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  match validate_capability_params(spec, envelope.params) {
    Ok(_) => ()
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let normalized_params = match normalize_json(normalizer, envelope.params) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let params_json = match canonicalize_jcs(normalized_params) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let params_hash = Hasher::digest(hasher, @utf8.encode(params_json))
  let existing = StorePort::find_idempotency(
    store,
    identity.tenant,
    identity.agent_id,
    spec.capability,
    envelope.idempotency_key,
  )
  if existing is Some(record) {
    if record.user_id != identity.user_id || record.session_id != identity.session_id ||
      record.task_id != identity.task_id || record.params_hash != params_hash ||
      record.contract_version != envelope.contract_version ||
      record.policy_version != identity.policy_version {
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        IDEMPOTENCY_CONFLICT,
        INIT,
        Some(record.operation_id),
        None,
        Some(false),
        None,
      )
    }
    return dryrun_replay_response(
      store,
      record,
      envelope.request_id,
      envelope.request_id,
    )
  }
  let operation_id = IdGen::next_id(id_gen, "op_")
  let request : HttpRequest = {
    http_method: "POST",
    path: "/dryrun",
    capability: spec.capability,
    operation_id,
    idempotency_key: envelope.idempotency_key,
    dry_run_id: "",
    expected_version: 0L,
    fence_token: 0L,
    approval_id: None,
    row_policy_ref: spec.row_policy_ref,
    tenant: identity.tenant,
    user_id: identity.user_id,
    body_json: params_json,
    trace_id: envelope.request_id,
  }
  let reply = match HttpPort::call(adapter, request) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        UPSTREAM_ERROR,
        INIT,
        None,
        None,
        Some(true),
        None,
      )
  }
  if reply.status != 200 {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      UPSTREAM_ERROR,
      INIT,
      None,
      None,
      Some(true),
      None,
    )
  }
  let parsed = match parse_dryrun_reply(normalizer, hasher, reply.body, params_hash) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let op = Operation::draft(
    operation_id,
    identity,
    spec.capability,
    envelope.contract_version,
    p0_adapter_version(),
    spec.risk,
    spec.scope,
    envelope.idempotency_key,
    params_hash,
    parsed.diff_hash,
    parsed.base_version,
    parsed.dry_run_id,
    params_json,
    parsed.diff_json,
    envelope.deadline_ms,
    now_ms,
  )
  let dry_run : DryRunRecord = {
    dry_run_id: parsed.dry_run_id,
    operation_id,
    params_hash,
    diff_hash: parsed.diff_hash,
    base_version: parsed.base_version,
    params_json,
    normalized_diff_json: parsed.diff_json,
    expires_at_ms: parsed.expires_at_ms,
  }
  let stored = match StorePort::create_operation_with_dryrun(store, op, dry_run) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  if stored.operation_id != operation_id {
    match StorePort::find_idempotency(
      store,
      identity.tenant,
      identity.agent_id,
      spec.capability,
      envelope.idempotency_key,
    ) {
      Some(record) =>
        return dryrun_replay_response(
          store,
          record,
          envelope.request_id,
          envelope.request_id,
        )
      None => ()
    }
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      IDEMPOTENCY_CONFLICT,
      INIT,
      Some(stored.operation_id),
      StorePort::last_audit_id(store, stored.operation_id),
      Some(false),
      None,
    )
  }
  let data_map : Map[String, Json] = Map([])
  data_map["operationId"] = Json::string(stored.operation_id)
  data_map["operationStatus"] = Json::string(stored.state.wire_name())
  data_map["approvalRequired"] = Json::boolean(stored.risk.requires_approval())
  data_map["dryRunId"] = Json::string(parsed.dry_run_id)
  data_map["baseVersion"] = Json::number(parsed.base_version.to_double())
  data_map["paramsHash"] = Json::string(params_hash)
  data_map["diffHash"] = Json::string(parsed.diff_hash)
  data_map["normalizedDiff"] = parsed.normalized_diff
  data_map["expiresAt"] = Json::string(parsed.expires_at_text)
  ok_response(
    envelope.request_id,
    envelope.request_id,
    Json::object(data_map),
    Some(stored.operation_id),
    StorePort::last_audit_id(store, stored.operation_id),
    false,
  )
}

///|
fn[S : StorePort] finish_rejected_dispatch(
  store : S,
  operation_id : String,
  fence_token : Int64,
  now_ms : Int64,
  request_id : String,
  trace_id : String,
) -> ApiResponse {
  match StorePort::mark_operation_unknown(store, operation_id, fence_token, now_ms) {
    Ok(_) => ()
    Err(_) => ()
  }
  failure_response(
    request_id,
    trace_id,
    OPERATION_UNKNOWN,
    status_or_init(store, operation_id),
    Some(operation_id),
    StorePort::last_audit_id(store, operation_id),
    Some(false),
    None,
  )
}

///|
fn[S : StorePort, H : HttpPort] process_commit_receipt(
  store : S,
  adapter : H,
  receipt : CommitReceipt,
  spec : CapabilitySpec,
  identity : TrustedIdentity,
  envelope : ParsedEnvelope,
  now_ms : Int64,
) -> ApiResponse {
  let request : HttpRequest = {
    http_method: "POST",
    path: "/refund/create",
    capability: spec.capability,
    operation_id: receipt.operation_id,
    idempotency_key: receipt.idempotency_key,
    dry_run_id: envelope.dry_run_id.unwrap_or(""),
    expected_version: receipt.base_version,
    fence_token: receipt.fence_token,
    approval_id: envelope.approval_id,
    row_policy_ref: spec.row_policy_ref,
    tenant: identity.tenant,
    user_id: identity.user_id,
    body_json: receipt.params_json,
    trace_id: envelope.request_id,
  }
  match HttpPort::call(adapter, request) {
    Ok(reply) => match parse_commit_reply(reply.status, reply.body) {
      AppliedReply(upstream_id, result_json) => {
        let update : CommitResultUpdate = {
          operation_id: receipt.operation_id,
          fence_token: receipt.fence_token,
          observation: Applied(upstream_id, result_json),
          now_ms,
        }
        match StorePort::record_commit_result(store, update) {
          Ok(op) =>
            operation_status_response(
              store,
              op.operation_id,
              spec,
              envelope.request_id,
              envelope.request_id,
              false,
            )
          Err(err) =>
            failure_for_store_error(
              store,
              err,
              envelope.request_id,
              envelope.request_id,
              receipt.operation_id,
            )
        }
      }
      FailedReply(reason) => {
        let update : CommitResultUpdate = {
          operation_id: receipt.operation_id,
          fence_token: receipt.fence_token,
          observation: Failed(reason),
          now_ms,
        }
        match StorePort::record_commit_result(store, update) {
          Ok(_) =>
            failure_response(
              envelope.request_id,
              envelope.request_id,
              UPSTREAM_ERROR,
              FAILED,
              Some(receipt.operation_id),
              StorePort::last_audit_id(store, receipt.operation_id),
              Some(false),
              None,
            )
          Err(err) =>
            failure_for_store_error(
              store,
              err,
              envelope.request_id,
              envelope.request_id,
              receipt.operation_id,
            )
        }
      }
      NotExecutedReply => {
        let update : CommitResultUpdate = {
          operation_id: receipt.operation_id,
          fence_token: receipt.fence_token,
          observation: NotExecuted,
          now_ms,
        }
        match StorePort::record_commit_result(store, update) {
          Ok(_) =>
            failure_response(
              envelope.request_id,
              envelope.request_id,
              UPSTREAM_ERROR,
              FAILED,
              Some(receipt.operation_id),
              StorePort::last_audit_id(store, receipt.operation_id),
              Some(false),
              None,
            )
          Err(err) =>
            failure_for_store_error(
              store,
              err,
              envelope.request_id,
              envelope.request_id,
              receipt.operation_id,
            )
        }
      }
      StaleFenceReply => {
        let status = status_or_init(store, receipt.operation_id)
        failure_response(
          envelope.request_id,
          envelope.request_id,
          PRECONDITION_FAILED,
          status,
          Some(receipt.operation_id),
          StorePort::last_audit_id(store, receipt.operation_id),
          Some(false),
          None,
        )
      }
      UnknownReply =>
        finish_rejected_dispatch(
          store,
          receipt.operation_id,
          receipt.fence_token,
          now_ms,
          envelope.request_id,
          envelope.request_id,
        )
    }
    Err(_) =>
      finish_rejected_dispatch(
        store,
        receipt.operation_id,
        receipt.fence_token,
        now_ms,
        envelope.request_id,
        envelope.request_id,
      )
  }
}

///|
/// R2 commit entry point. A single StorePort commit transaction validates
/// state, expiry, online authorization, full approval binding, risk, quota,
/// idempotency, increments fence and writes COMMIT_STARTED+outbox. The Adapter
/// is invoked only after that transaction returns a current fence.
pub fn[S : StorePort, H : HttpPort, N : NormalizerPort, D : Hasher] execute_commit(
  store : S,
  adapter : H,
  normalizer : N,
  hasher : D,
  identity : TrustedIdentity,
  envelope : ParsedEnvelope,
  now_ms : Int64,
) -> ApiResponse {
  if envelope.mode != Commit {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      SCHEMA_INVALID,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  let spec = match capability_spec(envelope.capability) {
    Some(value) => value
    None =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        AUTHZ_DENIED,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  if !spec.is_write || spec.risk == R3 {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      AUTHZ_DENIED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  if envelope.contract_version != spec.contract_version {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      PRECONDITION_FAILED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  match validate_capability_params(spec, envelope.params) {
    Ok(_) => ()
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let normalized_params = match normalize_json(normalizer, envelope.params) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let params_json = match canonicalize_jcs(normalized_params) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let params_hash = Hasher::digest(hasher, @utf8.encode(params_json))
  let dry_run_id = match envelope.dry_run_id {
    Some(value) => value
    None =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        SCHEMA_INVALID,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let expected_version = match envelope.expected_version {
    Some(value) => value
    None =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        SCHEMA_INVALID,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let claimed_hash = match envelope.params_hash {
    Some(value) => value
    None =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        SCHEMA_INVALID,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  if claimed_hash != params_hash {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      PRECONDITION_FAILED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  let operation_id = match StorePort::find_operation_by_dryrun(store, dry_run_id) {
    Some(value) => value
    None =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        PRECONDITION_FAILED,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let request : CommitTxnRequest = {
    operation_id,
    approval_id: envelope.approval_id,
    dry_run_id,
    expected_version,
    idempotency_key: envelope.idempotency_key,
    identity,
    tenant: identity.tenant,
    user_id: identity.user_id,
    session_id: identity.session_id,
    agent_id: identity.agent_id,
    task_id: identity.task_id,
    params_hash,
    contract_version: envelope.contract_version,
    policy_version: identity.policy_version,
    amount_minor: params_refund_amount_minor(normalized_params),
    rows: 1L,
    now_ms,
  }
  match StorePort::commit_transaction(store, request) {
    Ok(Committed(receipt)) =>
      process_commit_receipt(store, adapter, receipt, spec, identity, envelope, now_ms)
    Ok(Existing(op_id, _)) =>
      operation_status_response(
        store,
        op_id,
        spec,
        envelope.request_id,
        envelope.request_id,
        true,
      )
    Err(err) =>
      failure_for_store_error(
        store,
        err,
        envelope.request_id,
        envelope.request_id,
        operation_id,
      )
  }
}

///|
/// R0 query slice. Row policy is passed down to the Adapter as a query
/// condition; the Gateway never fetches an unfiltered dataset. Returned JSON is
/// default-deny projected through readableFields and then masked.
pub fn[S : StorePort, H : HttpPort, N : NormalizerPort] execute_query(
  store : S,
  adapter : H,
  normalizer : N,
  identity : TrustedIdentity,
  envelope : ParsedEnvelope,
  now_ms : Int64,
) -> ApiResponse {
  if envelope.mode != Query {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      SCHEMA_INVALID,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  let spec = match capability_spec(envelope.capability) {
    Some(value) if !value.is_write => value
    _ =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        AUTHZ_DENIED,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  if envelope.contract_version != spec.contract_version {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      PRECONDITION_FAILED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  match StorePort::authorize_request(store, identity, spec.scope, now_ms) {
    Ok(_) => ()
    Err(_) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        AUTHZ_DENIED,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  match validate_capability_params(spec, envelope.params) {
    Ok(_) => ()
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let normalized = match normalize_json(normalizer, envelope.params) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let body_json = match canonicalize_jcs(normalized) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let audit_payload = payload_from_pairs([
    ("capability", spec.capability),
    ("phase", "query_dispatch"),
    ("requestId", envelope.request_id),
  ])
  let audit_entry = match StorePort::audit_read(
    store,
    envelope.request_id,
    "user:" + identity.user_id,
    audit_payload,
    now_ms,
  ) {
    Ok(value) => value
    Err(err) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        err,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  let request : HttpRequest = {
    http_method: "GET",
    path: "/orders/query",
    capability: spec.capability,
    operation_id: "",
    idempotency_key: envelope.idempotency_key,
    dry_run_id: "",
    expected_version: 0L,
    fence_token: 0L,
    approval_id: None,
    row_policy_ref: spec.row_policy_ref,
    tenant: identity.tenant,
    user_id: identity.user_id,
    body_json,
    trace_id: envelope.request_id,
  }
  let reply = match HttpPort::call(adapter, request) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        UPSTREAM_ERROR,
        FAILED,
        None,
        Some(audit_entry.event_id),
        Some(true),
        None,
      )
  }
  if reply.status != 200 {
    return failure_response(
      envelope.request_id,
      envelope.request_id,
      UPSTREAM_ERROR,
      FAILED,
      None,
      Some(audit_entry.event_id),
      Some(true),
      None,
    )
  }
  let raw_data = match parse_json_text_strict(reply.body) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        envelope.request_id,
        envelope.request_id,
        UPSTREAM_ERROR,
        FAILED,
        None,
        Some(audit_entry.event_id),
        Some(false),
        None,
      )
  }
  let projected = project_readable(raw_data, spec.readable_fields, spec.masking)
  ok_response(
    envelope.request_id,
    envelope.request_id,
    projected,
    None,
    Some(audit_entry.event_id),
    false,
  )
}

///|
/// Status query re-authorizes the caller, verifies operation ownership and
/// re-projects stored results using current readableFields/masking. It never
/// calls an Adapter or replays the historical write.
pub fn[S : StorePort] query_operation(
  store : S,
  operation_id : String,
  identity : TrustedIdentity,
  now_ms : Int64,
  request_id : String,
  trace_id : String,
) -> ApiResponse {
  let op = match StorePort::get_operation(store, operation_id) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        request_id,
        trace_id,
        PRECONDITION_FAILED,
        INIT,
        Some(operation_id),
        None,
        Some(false),
        None,
      )
  }
  let spec = match capability_spec(op.capability) {
    Some(value) => value
    None =>
      return failure_response(
        request_id,
        trace_id,
        AUTHZ_DENIED,
        INIT,
        Some(operation_id),
        None,
        Some(false),
        None,
      )
  }
  match StorePort::authorize_request(store, identity, spec.scope, now_ms) {
    Ok(_) => ()
    Err(_) =>
      return failure_response(
        request_id,
        trace_id,
        AUTHZ_DENIED,
        INIT,
        None,
        None,
        Some(false),
        None,
      )
  }
  if identity.tenant != op.tenant || identity.user_id != op.user_id ||
    identity.session_id != op.session_id || identity.agent_id != op.agent_id ||
    identity.task_id != op.task_id {
    return failure_response(
      request_id,
      trace_id,
      AUTHZ_DENIED,
      INIT,
      None,
      None,
      Some(false),
      None,
    )
  }
  let payload = payload_from_pairs([
    ("operationId", operation_id),
    ("phase", "status_query"),
  ])
  match StorePort::audit_read(
    store,
    request_id,
    "user:" + identity.user_id,
    payload,
    now_ms,
  ) {
    Ok(_) => ()
    Err(err) =>
      return failure_response(
        request_id,
        trace_id,
        err,
        op.state,
        Some(operation_id),
        StorePort::last_audit_id(store, operation_id),
        Some(false),
        None,
      )
  }
  operation_status_response(store, operation_id, spec, request_id, trace_id, false)
}

///|
/// Recovery/reconciliation entry point. It acquires a short fenced lease,
/// performs a read-only Adapter status query, and records the observation.
/// It never invokes commit and never automatically compensates UNKNOWN.
pub fn[S : StorePort, H : HttpPort] reconcile_operation(
  store : S,
  adapter : H,
  operation_id : String,
  worker_id : String,
  ttl_ms : Int64,
  now_ms : Int64,
  request_id : String,
  trace_id : String,
) -> ApiResponse {
  let op = match StorePort::get_operation(store, operation_id) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        request_id,
        trace_id,
        PRECONDITION_FAILED,
        INIT,
        Some(operation_id),
        None,
        Some(false),
        None,
      )
  }
  let spec = match capability_spec(op.capability) {
    Some(value) => value
    None =>
      return failure_response(
        request_id,
        trace_id,
        AUTHZ_DENIED,
        op.state,
        Some(operation_id),
        StorePort::last_audit_id(store, operation_id),
        Some(false),
        None,
      )
  }
  let lease = match StorePort::acquire_recovery_lease(
    store,
    operation_id,
    worker_id,
    now_ms,
    ttl_ms,
  ) {
    Ok(value) => value
    Err(err) =>
      return failure_for_store_error(store, err, request_id, trace_id, operation_id)
  }
  let request : HttpRequest = {
    http_method: "GET",
    path: "/refund/status",
    capability: op.capability,
    operation_id,
    idempotency_key: op.idempotency_key,
    dry_run_id: op.dry_run_id,
    expected_version: op.base_version,
    fence_token: lease.fence_token,
    approval_id: op.approval_id,
    row_policy_ref: spec.row_policy_ref,
    tenant: op.tenant,
    user_id: op.user_id,
    body_json: "{}",
    trace_id,
  }
  let observation = match HttpPort::call(adapter, request) {
    Ok(reply) => parse_status_reply(reply.status, reply.body)
    Err(_) => StillUnknown
  }
  let req : ReconcileRequest = {
    operation_id,
    worker_id,
    lease_fence: lease.fence_token,
    observation,
    now_ms,
  }
  match StorePort::reconcile_observation(store, req) {
    Ok(op) =>
      operation_status_response(store, op.operation_id, spec, request_id, trace_id, false)
    Err(err) =>
      failure_for_store_error(store, err, request_id, trace_id, operation_id)
  }
}

///|
/// Explicit read-only audit replay wrapper. There is deliberately no Adapter
/// parameter, so replay cannot dispatch a business call.
pub fn[S : StorePort] replay_audit_readonly(
  store : S,
  operation_id : String,
) -> Result[Array[AuditEntry], ErrorCode] {
  StorePort::replay_audit_readonly(store, operation_id)
}

///|
fn parse_compensation_reply(status : Int, body : String) -> (Bool, String) {
  if status == 200 {
    let parsed = match parse_json_text_strict(body) {
      Ok(value) => value
      Err(_) => return (false, "compensation_outcome_unknown")
    }
    match parsed {
      Json::Object(map) =>
        match map.get("outcome") {
          Some(Json::String(value)) if value == "COMPENSATED" =>
            (true, "compensation_completed")
          _ => (false, "compensation_outcome_unknown")
        }
      _ => (false, "compensation_outcome_unknown")
    }
  } else if status == 422 {
    let parsed = match parse_json_text_strict(body) {
      Ok(value) => value
      Err(_) => return (false, "compensation_outcome_unknown")
    }
    match parsed {
      Json::Object(map) =>
        match map.get("outcome") {
          Some(Json::String(value)) if value == "FAILED" =>
            match map.get("reason") {
              Some(Json::String(reason)) if is_safe_reason(reason) => (false, reason)
              _ => (false, "compensation_rejected_unknown")
            }
          _ => (false, "compensation_outcome_unknown")
        }
      _ => (false, "compensation_outcome_unknown")
    }
  } else {
    (false, "compensation_outcome_unknown")
  }
}

///|
/// Compensating business operation over the explicit HttpPort. A transport
/// timeout or non-success response is finalized as COMPENSATION_FAILED and
/// placed in the unresolved manual queue; it is never reported as rolled back.
pub fn[S : StorePort, H : HttpPort] execute_compensation(
  store : S,
  adapter : H,
  operation_id : String,
  now_ms : Int64,
  request_id : String,
  trace_id : String,
) -> ApiResponse {
  let op = match StorePort::get_operation(store, operation_id) {
    Ok(value) => value
    Err(_) =>
      return failure_response(
        request_id,
        trace_id,
        PRECONDITION_FAILED,
        INIT,
        Some(operation_id),
        None,
        Some(false),
        None,
      )
  }
  let spec = match capability_spec(op.capability) {
    Some(value) => value
    None =>
      return failure_response(
        request_id,
        trace_id,
        AUTHZ_DENIED,
        op.state,
        Some(operation_id),
        StorePort::last_audit_id(store, operation_id),
        Some(false),
        None,
      )
  }
  let compensation_capability = match spec.compensation_capability {
    Some(value) => value
    None =>
      return failure_response(
        request_id,
        trace_id,
        PRECONDITION_FAILED,
        op.state,
        Some(operation_id),
        StorePort::last_audit_id(store, operation_id),
        Some(false),
        None,
      )
  }
  let running = match StorePort::begin_compensation(store, operation_id, now_ms) {
    Ok(value) => value
    Err(err) =>
      return failure_for_store_error(store, err, request_id, trace_id, operation_id)
  }
  let body_json = payload_from_pairs([
    ("compensationCapability", compensation_capability),
    ("originalUpstreamId", running.upstream_record_id.unwrap_or("none")),
  ])
  let request : HttpRequest = {
    http_method: "POST",
    path: "/refund/cancel",
    capability: compensation_capability,
    operation_id,
    idempotency_key: running.idempotency_key,
    dry_run_id: running.dry_run_id,
    expected_version: running.base_version,
    fence_token: running.fence_token,
    approval_id: running.approval_id,
    row_policy_ref: spec.row_policy_ref,
    tenant: running.tenant,
    user_id: running.user_id,
    body_json,
    trace_id,
  }
  let (success, reason) = match HttpPort::call(adapter, request) {
    Ok(reply) => parse_compensation_reply(reply.status, reply.body)
    Err(_) => (false, "compensation_transport_uncertain")
  }
  let finished = match StorePort::finish_compensation(
    store,
    operation_id,
    running.fence_token,
    success,
    reason,
    now_ms,
  ) {
    Ok(value) => value
    Err(err) =>
      return failure_for_store_error(store, err, request_id, trace_id, operation_id)
  }
  operation_status_response(store, finished.operation_id, spec, request_id, trace_id, false)
}
