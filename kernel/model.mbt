///| Data model for the P0 safety kernel. This file defines in-memory types;
///| durable Postgres schemas/migrations are explicitly out of P0 scope.

///|
#derive(Eq)
pub(all) enum RiskTier {
  R0
  R1
  R2
  R3
}

///|
pub fn RiskTier::wire_name(self : RiskTier) -> String {
  match self {
    R0 => "R0"
    R1 => "R1"
    R2 => "R2"
    R3 => "R3"
  }
}

///|
pub fn RiskTier::requires_approval(self : RiskTier) -> Bool {
  match self {
    R2 | R3 => true
    _ => false
  }
}

///|
pub fn RiskTier::requires_dual_approval(self : RiskTier) -> Bool {
  match self {
    R3 => true
    _ => false
  }
}

///|
#derive(Eq)
pub(all) enum MaskKind {
  Redact
  Last4
  Email
}

///|
pub(all) struct MaskRule {
  path : String
  kind : MaskKind
}

///|
pub(all) struct CapabilitySpec {
  capability : String
  contract_version : String
  is_write : Bool
  risk : RiskTier
  scope : String
  declared_fields : Array[String]
  writable_fields : Array[String]
  readable_fields : Array[String]
  masking : Array[MaskRule]
  row_policy_ref : String
  max_rows : Int64
  daily_amount_minor : Int64
  rpm : Int
  max_bytes : Int
  requires_approval : Bool
  compensation_capability : String?
}

///|
pub fn order_query_spec() -> CapabilitySpec {
  {
    capability: "order.query",
    contract_version: "1.4.0",
    is_write: false,
    risk: R0,
    scope: "order:read",
    declared_fields: ["orderId"],
    writable_fields: [],
    readable_fields: [
      "orderId",
      "status",
      "amountMinor",
      "currency",
      "customer.name",
      "customer.email",
    ],
    masking: [MaskRule::{ path: "customer.email", kind: Email }],
    row_policy_ref: "own-tenant-order",
    max_rows: 1L,
    daily_amount_minor: 0L,
    rpm: 120,
    max_bytes: 65536,
    requires_approval: false,
    compensation_capability: None,
  }
}

///|
pub fn refund_create_spec() -> CapabilitySpec {
  {
    capability: "order.refund.create",
    contract_version: "1.4.0",
    is_write: true,
    risk: R2,
    scope: "order:refund:create",
    declared_fields: ["orderId", "reason", "amountMinor", "currency"],
    writable_fields: ["orderId", "reason", "amountMinor", "currency"],
    readable_fields: ["refundId", "status", "amountMinor", "currency"],
    masking: [],
    row_policy_ref: "own-tenant-refundable-order",
    max_rows: 1L,
    daily_amount_minor: 20000000L,
    rpm: 20,
    max_bytes: 65536,
    requires_approval: true,
    compensation_capability: Some("order.refund.cancel"),
  }
}

///|
pub fn p0_capabilities() -> Array[CapabilitySpec] {
  [order_query_spec(), refund_create_spec()]
}

///|
pub fn capability_spec(name : String) -> CapabilitySpec? {
  if name == "order.query" {
    Some(order_query_spec())
  } else if name == "order.refund.create" {
    Some(refund_create_spec())
  } else {
    None
  }
}

///|
fn ascii_upper_currency(value : String) -> Bool {
  if value.to_array().length() != 3 {
    return false
  }
  for ch in value.iter() {
    let code = ch.to_int()
    if code < 65 || code > 90 {
      return false
    }
  }
  true
}

///|
/// Validate capability params and enforce write-field defaults. Declared but
/// non-writable fields are denied explicitly; undeclared/unknown fields fail
/// schema validation. Neither is silently stripped.
pub fn validate_capability_params(
  spec : CapabilitySpec,
  params : Json,
) -> Result[Unit, ErrorCode] {
  let map = match params {
    Json::Object(value) => value
    _ => return Err(SCHEMA_INVALID)
  }
  for key, _ in map {
    if !spec.declared_fields.contains(key) {
      return Err(SCHEMA_INVALID)
    }
    if spec.is_write && !spec.writable_fields.contains(key) {
      return Err(AUTHZ_DENIED)
    }
  }
  if spec.capability == "order.query" {
    let order_id = match map.get("orderId") {
      Some(Json::String(value)) => value
      _ => return Err(SCHEMA_INVALID)
    }
    let len = order_id.to_array().length()
    if len == 0 || len > 64 {
      return Err(SCHEMA_INVALID)
    }
    if map.length() != 1 {
      return Err(SCHEMA_INVALID)
    }
  } else if spec.capability == "order.refund.create" {
    if !map.contains("orderId") || !map.contains("reason") ||
      !map.contains("amountMinor") || !map.contains("currency") {
      return Err(SCHEMA_INVALID)
    }
    let order_id = match map.get("orderId") {
      Some(Json::String(value)) => value
      _ => return Err(SCHEMA_INVALID)
    }
    let order_len = order_id.to_array().length()
    if order_len == 0 || order_len > 64 {
      return Err(SCHEMA_INVALID)
    }
    let reason = match map.get("reason") {
      Some(Json::String(value)) => value
      _ => return Err(SCHEMA_INVALID)
    }
    let reason_chars = reason.to_array()
    if reason_chars.length() == 0 || reason_chars.length() > 200 {
      return Err(SCHEMA_INVALID)
    }
    for ch in reason_chars {
      if ch.to_int() < 32 {
        return Err(SCHEMA_INVALID)
      }
    }
    let amount = match map.get("amountMinor") {
      Some(Json::Number(value, ..)) => {
        if !value.is_finite() || value < 1.0 || value > 5000000.0 {
          return Err(SCHEMA_INVALID)
        }
        let integer = value.to_int64()
        if integer.to_double() != value {
          return Err(SCHEMA_INVALID)
        }
        integer
      }
      _ => return Err(SCHEMA_INVALID)
    }
    if amount < 1L || amount > 5000000L {
      return Err(SCHEMA_INVALID)
    }
    let currency = match map.get("currency") {
      Some(Json::String(value)) => value
      _ => return Err(SCHEMA_INVALID)
    }
    if !ascii_upper_currency(currency) {
      return Err(SCHEMA_INVALID)
    }
  } else {
    return Err(AUTHZ_DENIED)
  }
  Ok(())
}

///|
pub fn params_refund_amount_minor(params : Json) -> Int64 {
  match params {
    Json::Object(map) =>
      match map.get("amountMinor") {
        Some(Json::Number(value, ..)) => value.to_int64()
        _ => 0L
      }
    _ => 0L
  }
}

///|
pub(all) struct TrustedIdentity {
  tenant : String
  user_id : String
  session_id : String
  agent_id : String
  task_id : String
  policy_version : String
  audience : String
  token_jti : String
  token_exp_ms : Int64
  user_auth_epoch : Int64
  agent_auth_epoch : Int64
  user_scopes : Array[String]
  agent_grants : Array[String]
  task_grants : Array[String]
}

///|
pub(all) struct LiveUser {
  tenant : String
  user_id : String
  active : Bool
  auth_epoch : Int64
}

///|
pub(all) struct LiveSession {
  tenant : String
  session_id : String
  user_id : String
  agent_id : String
  task_id : String
  active : Bool
}

///|
pub(all) struct LiveAgent {
  tenant : String
  agent_id : String
  active : Bool
  auth_epoch : Int64
}

///|
pub(all) struct LiveTask {
  tenant : String
  task_id : String
  user_id : String
  agent_id : String
  active : Bool
}

///|
pub struct SafetySwitches {
  mut global_write_kill : Bool
  tenant_write_kills : Map[String, Bool]
  agent_write_kills : Map[String, Bool]
  capability_write_kills : Map[String, Bool]
  mut stop_new_dryrun : Bool
}

///|
pub fn SafetySwitches::new() -> SafetySwitches {
  {
    global_write_kill: false,
    tenant_write_kills: Map([]),
    agent_write_kills: Map([]),
    capability_write_kills: Map([]),
    stop_new_dryrun: false,
  }
}

///|
pub fn SafetySwitches::blocks_write(
  self : SafetySwitches,
  tenant : String,
  agent_id : String,
  capability : String,
) -> Bool {
  self.global_write_kill ||
    self.tenant_write_kills.get_or_default(tenant, false) ||
    self.agent_write_kills.get_or_default(agent_id, false) ||
    self.capability_write_kills.get_or_default(capability, false)
}

///|
pub fn SafetySwitches::blocks_dryrun(
  self : SafetySwitches,
  tenant : String,
  agent_id : String,
  capability : String,
) -> Bool {
  self.stop_new_dryrun || self.blocks_write(tenant, agent_id, capability)
}

///|
pub struct Operation {
  operation_id : String
  tenant : String
  user_id : String
  session_id : String
  agent_id : String
  task_id : String
  capability : String
  contract_version : String
  policy_version : String
  adapter_version : String
  risk : RiskTier
  required_scope : String
  user_auth_epoch : Int64
  agent_auth_epoch : Int64
  user_scopes : Array[String]
  agent_grants : Array[String]
  task_grants : Array[String]
  idempotency_key : String
  params_hash : String
  diff_hash : String
  base_version : Int64
  dry_run_id : String
  params_json : String
  normalized_diff_json : String
  deadline_ms : Int64
  created_at_ms : Int64
  mut updated_at_ms : Int64
  mut state : OperationState
  mut version : Int64
  mut fence_token : Int64
  mut approval_id : String?
  mut quota_reservation_id : String?
  mut result_json : String?
  mut upstream_record_id : String?
  mut failure_code : String?
  mut cancel_resume : OperationState?
  mut original_write_observed : Bool
  mut recovery_attempts : Int64
  mut manual_review_reason : String?
}

///|
pub fn Operation::draft(
  operation_id : String,
  identity : TrustedIdentity,
  capability : String,
  contract_version : String,
  adapter_version : String,
  risk : RiskTier,
  required_scope : String,
  idempotency_key : String,
  params_hash : String,
  diff_hash : String,
  base_version : Int64,
  dry_run_id : String,
  params_json : String,
  normalized_diff_json : String,
  deadline_ms : Int64,
  now_ms : Int64,
) -> Operation {
  {
    operation_id,
    tenant: identity.tenant,
    user_id: identity.user_id,
    session_id: identity.session_id,
    agent_id: identity.agent_id,
    task_id: identity.task_id,
    capability,
    contract_version,
    policy_version: identity.policy_version,
    adapter_version,
    risk,
    required_scope,
    user_auth_epoch: identity.user_auth_epoch,
    agent_auth_epoch: identity.agent_auth_epoch,
    user_scopes: identity.user_scopes,
    agent_grants: identity.agent_grants,
    task_grants: identity.task_grants,
    idempotency_key,
    params_hash,
    diff_hash,
    base_version,
    dry_run_id,
    params_json,
    normalized_diff_json,
    deadline_ms,
    created_at_ms: now_ms,
    updated_at_ms: now_ms,
    state: INIT,
    version: 0L,
    fence_token: 0L,
    approval_id: None,
    quota_reservation_id: None,
    result_json: None,
    upstream_record_id: None,
    failure_code: None,
    cancel_resume: None,
    original_write_observed: false,
    recovery_attempts: 0L,
    manual_review_reason: None,
  }
}

///|
pub(all) struct DryRunRecord {
  dry_run_id : String
  operation_id : String
  params_hash : String
  diff_hash : String
  base_version : Int64
  params_json : String
  normalized_diff_json : String
  expires_at_ms : Int64
}

///|
pub(all) struct ApprovalBinding {
  approval_id : String
  operation_id : String
  dry_run_id : String
  params_hash : String
  diff_hash : String
  base_version : Int64
  policy_version : String
  contract_version : String
  adapter_version : String
  tenant : String
  user_id : String
  agent_id : String
  task_id : String
  risk : RiskTier
  user_auth_epoch : Int64
  agent_auth_epoch : Int64
  approvers : Array[String]
  end_user_confirmed : Bool
  expires_at_ms : Int64
}

///|
pub fn ApprovalBinding::equals(self : ApprovalBinding, other : ApprovalBinding) -> Bool {
  if self.approval_id != other.approval_id || self.operation_id != other.operation_id ||
    self.dry_run_id != other.dry_run_id || self.params_hash != other.params_hash ||
    self.diff_hash != other.diff_hash || self.base_version != other.base_version ||
    self.policy_version != other.policy_version ||
    self.contract_version != other.contract_version ||
    self.adapter_version != other.adapter_version || self.tenant != other.tenant ||
    self.user_id != other.user_id || self.agent_id != other.agent_id ||
    self.task_id != other.task_id || self.risk != other.risk ||
    self.user_auth_epoch != other.user_auth_epoch ||
    self.agent_auth_epoch != other.agent_auth_epoch ||
    self.end_user_confirmed != other.end_user_confirmed ||
    self.expires_at_ms != other.expires_at_ms ||
    self.approvers.length() != other.approvers.length() {
    return false
  }
  for i in 0..<self.approvers.length() {
    if self.approvers[i] != other.approvers[i] {
      return false
    }
  }
  true
}

///|
pub struct ApprovalRecord {
  binding : ApprovalBinding
  mut used : Bool
  mut consumed_at_ms : Int64?
}

///|
pub fn ApprovalRecord::new(binding : ApprovalBinding) -> ApprovalRecord {
  { binding, used: false, consumed_at_ms: None }
}

///|
/// Pure approval-binding check matching design section 5.4. It enforces all
/// bound fields, expiry, requester/approver separation, distinct approvers and
/// the R3 end-user confirmation rule. Store commit revalidates this atomically.
pub fn validate_approval_binding(
  op : Operation,
  binding : ApprovalBinding,
  now_ms : Int64,
) -> Result[Unit, ErrorCode] {
  if !op.risk.requires_approval() || binding.risk != op.risk ||
    binding.operation_id != op.operation_id ||
    binding.dry_run_id != op.dry_run_id ||
    binding.params_hash != op.params_hash || binding.diff_hash != op.diff_hash ||
    binding.base_version != op.base_version ||
    binding.policy_version != op.policy_version ||
    binding.contract_version != op.contract_version ||
    binding.adapter_version != op.adapter_version || binding.tenant != op.tenant ||
    binding.user_id != op.user_id || binding.agent_id != op.agent_id ||
    binding.task_id != op.task_id ||
    binding.user_auth_epoch != op.user_auth_epoch ||
    binding.agent_auth_epoch != op.agent_auth_epoch ||
    binding.expires_at_ms <= now_ms {
    return Err(APPROVAL_MISMATCH)
  }
  let minimum = if op.risk.requires_dual_approval() { 2 } else { 1 }
  if binding.approvers.length() < minimum {
    return Err(APPROVAL_MISMATCH)
  }
  for i in 0..<binding.approvers.length() {
    let approver = binding.approvers[i]
    if approver.is_empty() || approver == op.user_id {
      return Err(APPROVAL_MISMATCH)
    }
    for j in 0..<i {
      if binding.approvers[j] == approver {
        return Err(APPROVAL_MISMATCH)
      }
    }
  }
  if op.risk.requires_dual_approval() && !binding.end_user_confirmed {
    return Err(APPROVAL_MISMATCH)
  }
  Ok(())
}

///|
pub struct IdempotencyRecord {
  tenant : String
  agent_id : String
  capability : String
  idempotency_key : String
  operation_id : String
  user_id : String
  session_id : String
  task_id : String
  params_hash : String
  contract_version : String
  policy_version : String
  mut state : IdempotencyState
  mut response_json : String?
  expires_at_ms : Int64
  created_at_ms : Int64
  mut updated_at_ms : Int64
}

///|
#derive(Eq)
pub(all) enum IdempotencyState {
  Reserved
  Completed
  Abandoned
}

///|
pub struct QuotaReservation {
  reservation_id : String
  tenant : String
  agent_id : String
  capability : String
  operation_id : String
  window_day : Int64
  window_minute : Int64
  rows : Int64
  amount_minor : Int64
  mut state : QuotaState
  created_at_ms : Int64
  mut updated_at_ms : Int64
}

///|
#derive(Eq)
pub(all) enum QuotaState {
  QuotaReserved
  Settled
  Released
}

///|
pub struct OutboxEvent {
  event_id : String
  operation_id : String
  sequence : Int64
  event_type : String
  payload_json : String
  created_at_ms : Int64
  mut published : Bool
}

///|
pub struct LeaseRecord {
  operation_id : String
  worker_id : String
  fence_token : Int64
  expires_at_ms : Int64
}

///|
pub struct ManualSettlementItem {
  operation_id : String
  reason : String
  created_at_ms : Int64
  mut resolved : Bool
}

///|
pub struct CommitTxnRequest {
  operation_id : String
  approval_id : String?
  dry_run_id : String
  expected_version : Int64
  idempotency_key : String
  identity : TrustedIdentity
  tenant : String
  user_id : String
  session_id : String
  agent_id : String
  task_id : String
  params_hash : String
  contract_version : String
  policy_version : String
  amount_minor : Int64
  rows : Int64
  now_ms : Int64
}

///|
pub(all) struct CommitReceipt {
  operation_id : String
  fence_token : Int64
  version : Int64
  base_version : Int64
  idempotency_key : String
  params_hash : String
  params_json : String
  adapter_version : String
  policy_version : String
  risk : RiskTier
}



///|
pub enum CommitTxnOutcome {
  Committed(CommitReceipt)
  Existing(String, OperationState)
}

///|
pub(all) enum UpstreamObservation {
  Applied(String, String)
  Failed(String)
  Unknown
  NotExecuted
}

///|
pub struct CommitResultUpdate {
  operation_id : String
  fence_token : Int64
  observation : UpstreamObservation
  now_ms : Int64
}

///|
pub(all) enum ReconcileObservation {
  Applied(String, String)
  Failed(String)
  NotExecuted
  StillUnknown
  ManualReview(String)
}

///|
pub struct ReconcileRequest {
  operation_id : String
  worker_id : String
  lease_fence : Int64
  observation : ReconcileObservation
  now_ms : Int64
}

///|
pub enum CancelDisposition {
  Cancelled
  MustResumeTracking(OperationState)
}

///|
pub fn SafetySwitches::set_global_write_kill(self : SafetySwitches, enabled : Bool) -> Unit {
  self.global_write_kill = enabled
}

///|
pub fn SafetySwitches::set_tenant_write_kill(
  self : SafetySwitches,
  tenant : String,
  enabled : Bool,
) -> Unit {
  if enabled {
    self.tenant_write_kills[tenant] = true
  } else {
    self.tenant_write_kills.remove(tenant)
  }
}

///|
pub fn SafetySwitches::set_agent_write_kill(
  self : SafetySwitches,
  agent_id : String,
  enabled : Bool,
) -> Unit {
  if enabled {
    self.agent_write_kills[agent_id] = true
  } else {
    self.agent_write_kills.remove(agent_id)
  }
}

///|
pub fn SafetySwitches::set_capability_write_kill(
  self : SafetySwitches,
  capability : String,
  enabled : Bool,
) -> Unit {
  if enabled {
    self.capability_write_kills[capability] = true
  } else {
    self.capability_write_kills.remove(capability)
  }
}

///|
pub fn SafetySwitches::set_stop_new_dryrun(self : SafetySwitches, enabled : Bool) -> Unit {
  self.stop_new_dryrun = enabled
}
