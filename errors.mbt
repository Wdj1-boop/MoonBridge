///| Frozen protocol error and unified response model (design sections 4.3 and 12.1).

///|
#derive(Eq)
pub(all) enum ErrorCode {
  OK
  AUTHZ_DENIED
  SCHEMA_INVALID
  QUOTA_EXCEEDED
  PRECONDITION_FAILED
  APPROVAL_REQUIRED
  APPROVAL_MISMATCH
  IDEMPOTENCY_CONFLICT
  OPERATION_PENDING
  OPERATION_UNKNOWN
  COMPENSATION_FAILED
  AUDIT_UNAVAILABLE
  UPSTREAM_ERROR
}

///|
pub fn all_error_codes() -> Array[ErrorCode] {
  [
    OK,
    AUTHZ_DENIED,
    SCHEMA_INVALID,
    QUOTA_EXCEEDED,
    PRECONDITION_FAILED,
    APPROVAL_REQUIRED,
    APPROVAL_MISMATCH,
    IDEMPOTENCY_CONFLICT,
    OPERATION_PENDING,
    OPERATION_UNKNOWN,
    COMPENSATION_FAILED,
    AUDIT_UNAVAILABLE,
    UPSTREAM_ERROR,
  ]
}

///|
pub fn ErrorCode::wire_name(self : ErrorCode) -> String {
  match self {
    OK => "OK"
    AUTHZ_DENIED => "AUTHZ_DENIED"
    SCHEMA_INVALID => "SCHEMA_INVALID"
    QUOTA_EXCEEDED => "QUOTA_EXCEEDED"
    PRECONDITION_FAILED => "PRECONDITION_FAILED"
    APPROVAL_REQUIRED => "APPROVAL_REQUIRED"
    APPROVAL_MISMATCH => "APPROVAL_MISMATCH"
    IDEMPOTENCY_CONFLICT => "IDEMPOTENCY_CONFLICT"
    OPERATION_PENDING => "OPERATION_PENDING"
    OPERATION_UNKNOWN => "OPERATION_UNKNOWN"
    COMPENSATION_FAILED => "COMPENSATION_FAILED"
    AUDIT_UNAVAILABLE => "AUDIT_UNAVAILABLE"
    UPSTREAM_ERROR => "UPSTREAM_ERROR"
  }
}

///|
pub fn ErrorCode::from_wire_name(name : String) -> ErrorCode? {
  for code in all_error_codes() {
    if code.wire_name() == name {
      return Some(code)
    }
  }
  None
}

///|
pub fn ErrorCode::sanitized_message(self : ErrorCode) -> String {
  match self {
    OK => "ok"
    AUTHZ_DENIED => "request is not authorized"
    SCHEMA_INVALID => "request schema or encoding is invalid"
    QUOTA_EXCEEDED => "quota limit exceeded"
    PRECONDITION_FAILED => "precondition, state or version check failed"
    APPROVAL_REQUIRED => "approval is required before commit"
    APPROVAL_MISMATCH => "approval binding does not match the operation"
    IDEMPOTENCY_CONFLICT => "idempotency key is bound to a different request"
    OPERATION_PENDING => "operation is accepted but has not reached a terminal state"
    OPERATION_UNKNOWN => "write outcome is unknown; query and reconcile only"
    COMPENSATION_FAILED => "compensation failed; manual settlement is required"
    AUDIT_UNAVAILABLE => "required audit storage is unavailable"
    UPSTREAM_ERROR => "upstream returned a sanitized explicit failure"
  }
}

///|
/// P0 default retryability. Callers may explicitly set retryable=false and
/// the response/SDK layer must preserve that explicit decision.
pub fn ErrorCode::default_retryable(self : ErrorCode) -> Bool {
  match self {
    QUOTA_EXCEEDED | UPSTREAM_ERROR => true
    _ => false
  }
}

///|
pub(all) struct ApiError {
  code : ErrorCode
  message : String
  retryable : Bool
  operation_status : OperationState
  retry_after : Int?
}

///|
pub fn ApiError::new(
  code : ErrorCode,
  operation_status : OperationState,
  retry_after? : Int,
) -> ApiError {
  { code, message: code.sanitized_message(), retryable: code.default_retryable(), operation_status, retry_after }
}

///|
pub fn ApiError::with_explicit_retryable(
  code : ErrorCode,
  message : String,
  retryable : Bool,
  operation_status : OperationState,
  retry_after? : Int,
) -> ApiError {
  { code, message, retryable, operation_status, retry_after }
}

///|
pub fn ApiError::to_json(self : ApiError) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["code"] = Json::string(self.code.wire_name())
  obj["message"] = Json::string(self.message)
  obj["retryable"] = Json::boolean(self.retryable)
  obj["operationStatus"] = Json::string(self.operation_status.wire_name())
  match self.retry_after {
    Some(seconds) => obj["retryAfter"] = Json::number(seconds.to_double())
    None => ()
  }
  Json::object(obj)
}

///|
/// SDK retry decision is a pure projection of the server field. It never
/// upgrades retryable=false to true and never replays a write by itself.
pub fn sdk_should_retry(error : ApiError) -> Bool {
  error.retryable
}

///|
pub(all) struct ApiResponse {
  protocol_version : String
  request_id : String
  operation_id : String?
  ok : Bool
  data : Json
  error : ApiError?
  audit_id : String?
  trace_id : String
  idempotent_replay : Bool
}

///|
pub fn ApiResponse::ok(
  request_id : String,
  trace_id : String,
  data : Json,
  operation_id? : String,
  audit_id? : String,
  idempotent_replay? : Bool,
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
    idempotent_replay: idempotent_replay.unwrap_or(false),
  }
}

///|
pub fn ApiResponse::failure(
  code : ErrorCode,
  request_id : String,
  trace_id : String,
  operation_status : OperationState,
  operation_id? : String,
  audit_id? : String,
  retry_after? : Int,
  idempotent_replay? : Bool,
) -> ApiResponse {
  let err = ApiError::new(code, operation_status, retry_after?)
  {
    protocol_version: "1.0",
    request_id,
    operation_id,
    ok: false,
    data: Json::null(),
    error: Some(err),
    audit_id,
    trace_id,
    idempotent_replay: idempotent_replay.unwrap_or(false),
  }
}

///|
pub fn ApiResponse::failure_from_error(
  request_id : String,
  trace_id : String,
  error : ApiError,
  operation_id? : String,
  audit_id? : String,
  idempotent_replay? : Bool,
) -> ApiResponse {
  {
    protocol_version: "1.0",
    request_id,
    operation_id,
    ok: false,
    data: Json::null(),
    error: Some(error),
    audit_id,
    trace_id,
    idempotent_replay: idempotent_replay.unwrap_or(false),
  }
}

///|
pub fn ApiResponse::to_json(self : ApiResponse) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["protocolVersion"] = Json::string(self.protocol_version)
  obj["requestId"] = Json::string(self.request_id)
  obj["operationId"] = match self.operation_id {
    Some(value) => Json::string(value)
    None => Json::null()
  }
  obj["ok"] = Json::boolean(self.ok)
  obj["data"] = self.data
  obj["error"] = match self.error {
    Some(err) => err.to_json()
    None => Json::null()
  }
  obj["auditId"] = match self.audit_id {
    Some(value) => Json::string(value)
    None => Json::null()
  }
  obj["traceId"] = Json::string(self.trace_id)
  if self.idempotent_replay {
    obj["idempotentReplay"] = Json::boolean(true)
  }
  Json::object(obj)
}


