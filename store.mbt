///| In-memory authoritative StorePort adapter and single-transaction write
///| coordinator primitives (P0 only; no durability or multi-process claim).

///|
fn composite_key(parts : Array[String]) -> String {
  let mut output = ""
  let mut first = true
  for part in parts {
    if !first {
      output = output + "\u001f"
    }
    first = false
    output = output + part
  }
  output
}

///|
fn subject_key(tenant : String, id : String) -> String {
  composite_key([tenant, id])
}

///|
fn idem_key(
  tenant : String,
  agent_id : String,
  capability : String,
  idempotency_key : String,
) -> String {
  composite_key([tenant, agent_id, capability, idempotency_key])
}

///|
fn quota_day(now_ms : Int64) -> Int64 {
  now_ms / 86400000L
}

///|
fn quota_minute(now_ms : Int64) -> Int64 {
  now_ms / 60000L
}

///|
fn payload_from_pairs(pairs : Array[(String, String)]) -> String {
  let map : Map[String, Json] = Map([])
  for pair in pairs {
    let (key, value) = pair
    map[key] = Json::string(value)
  }
  match canonicalize_jcs(Json::object(map)) {
    Ok(text) => text
    Err(_) => "{}"
  }
}

///|
fn is_safe_reason(value : String) -> Bool {
  let chars = value.to_array()
  if chars.length() == 0 || chars.length() > 256 {
    return false
  }
  for ch in chars {
    let code = ch.to_int()
    if code < 32 || code > 126 {
      return false
    }
  }
  true
}

///|
fn identity_matches_operation(identity : TrustedIdentity, op : Operation) -> Bool {
  identity.tenant == op.tenant && identity.user_id == op.user_id &&
    identity.session_id == op.session_id && identity.agent_id == op.agent_id &&
    identity.task_id == op.task_id && identity.policy_version == op.policy_version &&
    identity.user_auth_epoch == op.user_auth_epoch &&
    identity.agent_auth_epoch == op.agent_auth_epoch
}

///|
fn idempotency_matches_operation(record : IdempotencyRecord, op : Operation) -> Bool {
  record.tenant == op.tenant && record.agent_id == op.agent_id &&
    record.capability == op.capability && record.idempotency_key == op.idempotency_key &&
    record.operation_id == op.operation_id && record.user_id == op.user_id &&
    record.session_id == op.session_id && record.task_id == op.task_id &&
    record.params_hash == op.params_hash && record.contract_version == op.contract_version &&
    record.policy_version == op.policy_version
}

///|
pub(open) trait StorePort {
  fn authorize_request(
    Self,
    TrustedIdentity,
    String,
    Int64,
  ) -> Result[Unit, ErrorCode]
  fn audit_available(Self) -> Bool
  fn set_audit_available(Self, Bool) -> Unit
  fn audit_read(
    Self,
    String,
    String,
    String,
    Int64,
  ) -> Result[AuditEntry, ErrorCode]
  fn safety_blocks_write(Self, String, String, String) -> Bool
  fn safety_blocks_dryrun(Self, String, String, String) -> Bool
  fn find_idempotency(
    Self,
    String,
    String,
    String,
    String,
  ) -> IdempotencyRecord?
  fn create_operation_with_dryrun(
    Self,
    Operation,
    DryRunRecord,
  ) -> Result[Operation, ErrorCode]
  fn store_approval(
    Self,
    ApprovalRecord,
    Int64,
  ) -> Result[Operation, ErrorCode]
  fn get_operation(Self, String) -> Result[Operation, ErrorCode]
  fn get_dryrun(Self, String) -> Result[DryRunRecord, ErrorCode]
  fn find_operation_by_dryrun(Self, String) -> String?
  fn commit_transaction(Self, CommitTxnRequest) -> Result[CommitTxnOutcome, ErrorCode]
  fn validate_adapter_commit(Self, String, Int64) -> Result[Unit, ErrorCode]
  fn validate_adapter_compensation(Self, String, Int64) -> Result[Unit, ErrorCode]
  fn record_commit_result(Self, CommitResultUpdate) -> Result[Operation, ErrorCode]
  fn mark_operation_unknown(Self, String, Int64, Int64) -> Result[Operation, ErrorCode]
  fn acquire_recovery_lease(
    Self,
    String,
    String,
    Int64,
    Int64,
  ) -> Result[LeaseRecord, ErrorCode]
  fn reconcile_observation(Self, ReconcileRequest) -> Result[Operation, ErrorCode]
  fn request_cancel(Self, String, Int64) -> Result[CancelDisposition, ErrorCode]
  fn resume_cancelled_tracking(Self, String, Int64) -> Result[Operation, ErrorCode]
  fn begin_compensation(Self, String, Int64) -> Result[Operation, ErrorCode]
  fn finish_compensation(
    Self,
    String,
    Int64,
    Bool,
    String,
    Int64,
  ) -> Result[Operation, ErrorCode]
  fn replay_audit_readonly(Self, String) -> Result[Array[AuditEntry], ErrorCode]
  fn verify_audit(Self) -> Result[Unit, ErrorCode]
  fn last_audit_id(Self, String) -> String?
}

///|
pub struct InMemoryStore[A] {
  audit : A
  operations : Map[String, Operation]
  dry_runs : Map[String, DryRunRecord]
  dryrun_operation : Map[String, String]
  approvals : Map[String, ApprovalRecord]
  idempotency : Map[String, IdempotencyRecord]
  quotas : Map[String, QuotaReservation]
  leases : Map[String, LeaseRecord]
  outbox : Array[OutboxEvent]
  manual_queue : Array[ManualSettlementItem]
  live_users : Map[String, LiveUser]
  live_sessions : Map[String, LiveSession]
  live_agents : Map[String, LiveAgent]
  live_tasks : Map[String, LiveTask]
  used_jtis : Map[String, Bool]
  policy_versions : Map[String, String]
  expected_audience : String
  switches : SafetySwitches
}

///|
pub fn[A] InMemoryStore::new(audit : A, expected_audience : String) -> InMemoryStore[A] {
  {
    audit,
    operations: Map([]),
    dry_runs: Map([]),
    dryrun_operation: Map([]),
    approvals: Map([]),
    idempotency: Map([]),
    quotas: Map([]),
    leases: Map([]),
    outbox: [],
    manual_queue: [],
    live_users: Map([]),
    live_sessions: Map([]),
    live_agents: Map([]),
    live_tasks: Map([]),
    used_jtis: Map([]),
    policy_versions: Map([]),
    expected_audience,
    switches: SafetySwitches::new(),
  }
}

///|
pub fn[A] InMemoryStore::upsert_live_user(self : InMemoryStore[A], user : LiveUser) -> Unit {
  self.live_users[subject_key(user.tenant, user.user_id)] = user
}

///|
pub fn[A] InMemoryStore::upsert_live_session(self : InMemoryStore[A], session : LiveSession) -> Unit {
  self.live_sessions[subject_key(session.tenant, session.session_id)] = session
}

///|
pub fn[A] InMemoryStore::upsert_live_agent(self : InMemoryStore[A], agent : LiveAgent) -> Unit {
  self.live_agents[subject_key(agent.tenant, agent.agent_id)] = agent
}

///|
pub fn[A] InMemoryStore::upsert_live_task(self : InMemoryStore[A], task : LiveTask) -> Unit {
  self.live_tasks[subject_key(task.tenant, task.task_id)] = task
}

///|
pub fn[A] InMemoryStore::set_policy_version(self : InMemoryStore[A], tenant : String, version : String) -> Unit {
  self.policy_versions[tenant] = version
}

///|
pub fn[A] InMemoryStore::switches(self : InMemoryStore[A]) -> SafetySwitches {
  self.switches
}

///|
pub fn[A] InMemoryStore::lookup_idempotency(
  self : InMemoryStore[A],
  tenant : String,
  agent_id : String,
  capability : String,
  idempotency_key : String,
) -> IdempotencyRecord? {
  self.idempotency.get(idem_key(tenant, agent_id, capability, idempotency_key))
}

///|
pub fn[A] InMemoryStore::outbox_for_operation(self : InMemoryStore[A], operation_id : String) -> Array[OutboxEvent] {
  let output : Array[OutboxEvent] = []
  for event in self.outbox {
    if event.operation_id == operation_id {
      output.push(event)
    }
  }
  output
}

///|
pub fn[A] InMemoryStore::mark_outbox_published(self : InMemoryStore[A], event_id : String) -> Bool {
  for i in 0..<self.outbox.length() {
    if self.outbox[i].event_id == event_id {
      self.outbox[i].published = true
      return true
    }
  }
  false
}

///|
pub fn[A] InMemoryStore::manual_queue_items(self : InMemoryStore[A]) -> Array[ManualSettlementItem] {
  let output : Array[ManualSettlementItem] = []
  for item in self.manual_queue {
    output.push(item)
  }
  output
}

///|
pub fn[A] InMemoryStore::mark_manual_item_resolved(self : InMemoryStore[A], operation_id : String) -> Bool {
  for i in 0..<self.manual_queue.length() {
    if self.manual_queue[i].operation_id == operation_id && !self.manual_queue[i].resolved {
      self.manual_queue[i].resolved = true
      return true
    }
  }
  false
}

///|
pub fn[A] InMemoryStore::quota_for_operation(self : InMemoryStore[A], operation_id : String) -> QuotaReservation? {
  for _, reservation in self.quotas {
    if reservation.operation_id == operation_id {
      return Some(reservation)
    }
  }
  None
}

///|
pub fn[A] InMemoryStore::operation_count(self : InMemoryStore[A]) -> Int {
  self.operations.length().to_int()
}

///|
pub fn[A] InMemoryStore::approval_count(self : InMemoryStore[A]) -> Int {
  self.approvals.length().to_int()
}

///|
pub fn[A] InMemoryStore::idempotency_count(self : InMemoryStore[A]) -> Int {
  self.idempotency.length().to_int()
}

///|
fn[A] InMemoryStore::outbox_sequence(self : InMemoryStore[A], operation_id : String) -> Int64 {
  let mut count = 0L
  for event in self.outbox {
    if event.operation_id == operation_id {
      count = count + 1L
    }
  }
  count + 1L
}

///|
fn[A] InMemoryStore::add_outbox(
  self : InMemoryStore[A],
  operation_id : String,
  event_type : String,
  payload_json : String,
  now_ms : Int64,
) -> Unit {
  let sequence = self.outbox_sequence(operation_id)
  let event_id = "ev_" + operation_id + "_" + sequence.to_string()
  self.outbox.push({
    event_id,
    operation_id,
    sequence,
    event_type,
    payload_json,
    created_at_ms: now_ms,
    published: false,
  })
}

///|
fn[A] InMemoryStore::set_quota_state(
  self : InMemoryStore[A],
  operation_id : String,
  state : QuotaState,
  now_ms : Int64,
) -> Unit {
  for _, reservation in self.quotas {
    if reservation.operation_id == operation_id {
      reservation.state = state
      reservation.updated_at_ms = now_ms
    }
  }
}

///|
fn[A] InMemoryStore::complete_idempotency(
  self : InMemoryStore[A],
  op : Operation,
  response_json : String?,
) -> Unit {
  let key = idem_key(op.tenant, op.agent_id, op.capability, op.idempotency_key)
  if self.idempotency.get(key) is Some(record) {
    record.state = Completed
    record.response_json = response_json
    record.updated_at_ms = op.updated_at_ms
  }
}

///|
fn[A] InMemoryStore::manual_item_exists(self : InMemoryStore[A], operation_id : String) -> Bool {
  for item in self.manual_queue {
    if item.operation_id == operation_id && !item.resolved {
      return true
    }
  }
  false
}

///|
fn[A] InMemoryStore::push_manual_item(
  self : InMemoryStore[A],
  operation_id : String,
  reason : String,
  now_ms : Int64,
) -> Unit {
  if !self.manual_item_exists(operation_id) {
    self.manual_queue.push({
      operation_id,
      reason,
      created_at_ms: now_ms,
      resolved: false,
    })
  }
}

///|
fn[A] InMemoryStore::upstream_id_in_use(
  self : InMemoryStore[A],
  tenant : String,
  upstream_id : String,
  except_operation_id : String,
) -> Bool {
  for _, existing in self.operations {
    if existing.operation_id != except_operation_id && existing.tenant == tenant &&
      existing.upstream_record_id == Some(upstream_id) {
      return true
    }
  }
  false
}

///|
fn[A] InMemoryStore::active_recovery_fence(self : InMemoryStore[A], operation_id : String, fence : Int64) -> Bool {
  match self.leases.get(operation_id) {
    Some(lease) => lease.fence_token == fence
    None => false
  }
}

///|
fn[A] InMemoryStore::authorize_identity_check(
  self : InMemoryStore[A],
  identity : TrustedIdentity,
  required_scope : String,
  now_ms : Int64,
) -> Result[Unit, ErrorCode] {
  if identity.token_jti.is_empty() || identity.token_exp_ms <= now_ms {
    return Err(AUTHZ_DENIED)
  }
  if identity.audience != self.expected_audience {
    return Err(AUTHZ_DENIED)
  }
  if self.used_jtis.get_or_default(identity.token_jti, false) {
    return Err(AUTHZ_DENIED)
  }
  let user = match self.live_users.get(subject_key(identity.tenant, identity.user_id)) {
    Some(value) => value
    None => return Err(AUTHZ_DENIED)
  }
  let session = match self.live_sessions.get(subject_key(identity.tenant, identity.session_id)) {
    Some(value) => value
    None => return Err(AUTHZ_DENIED)
  }
  let agent = match self.live_agents.get(subject_key(identity.tenant, identity.agent_id)) {
    Some(value) => value
    None => return Err(AUTHZ_DENIED)
  }
  let task = match self.live_tasks.get(subject_key(identity.tenant, identity.task_id)) {
    Some(value) => value
    None => return Err(AUTHZ_DENIED)
  }
  if !user.active || user.auth_epoch != identity.user_auth_epoch ||
    !session.active || session.user_id != identity.user_id ||
    session.agent_id != identity.agent_id || session.task_id != identity.task_id ||
    !agent.active || agent.auth_epoch != identity.agent_auth_epoch ||
    !task.active || task.user_id != identity.user_id || task.agent_id != identity.agent_id ||
    self.policy_versions.get_or_default(identity.tenant, "") != identity.policy_version ||
    !scope_granted(identity, required_scope) {
    return Err(AUTHZ_DENIED)
  }
  Ok(())
}

///|
fn[A] InMemoryStore::live_auth_valid_for_operation(self : InMemoryStore[A], op : Operation) -> Bool {
  let user = match self.live_users.get(subject_key(op.tenant, op.user_id)) {
    Some(value) => value
    None => return false
  }
  let session = match self.live_sessions.get(subject_key(op.tenant, op.session_id)) {
    Some(value) => value
    None => return false
  }
  let agent = match self.live_agents.get(subject_key(op.tenant, op.agent_id)) {
    Some(value) => value
    None => return false
  }
  let task = match self.live_tasks.get(subject_key(op.tenant, op.task_id)) {
    Some(value) => value
    None => return false
  }
  if !user.active || user.auth_epoch != op.user_auth_epoch ||
    !session.active || session.user_id != op.user_id ||
    session.agent_id != op.agent_id || session.task_id != op.task_id ||
    !agent.active || agent.auth_epoch != op.agent_auth_epoch ||
    !task.active || task.user_id != op.user_id || task.agent_id != op.agent_id ||
    self.policy_versions.get_or_default(op.tenant, "") != op.policy_version {
    return false
  }
  let effective = effective_scopes(
    op.user_scopes,
    op.agent_grants,
    op.task_grants,
    [op.required_scope],
  )
  scope_in(effective, op.required_scope)
}

///|
fn[A] InMemoryStore::quota_capacity_ok(
  self : InMemoryStore[A],
  op : Operation,
  rows : Int64,
  amount_minor : Int64,
  now_ms : Int64,
) -> Bool {
  let spec = match capability_spec(op.capability) {
    Some(value) => value
    None => return false
  }
  if rows < 1L || rows > spec.max_rows || amount_minor < 0L || spec.rpm <= 0 {
    return false
  }
  let day = quota_day(now_ms)
  let minute = quota_minute(now_ms)
  let mut used_amount = 0L
  let mut minute_count = 0
  for _, reservation in self.quotas {
    if reservation.tenant == op.tenant && reservation.agent_id == op.agent_id &&
      reservation.capability == op.capability && reservation.state != Released &&
      reservation.window_day == day {
      used_amount = used_amount + reservation.amount_minor
      if reservation.window_minute == minute {
        minute_count = minute_count + 1
      }
    }
  }
  used_amount + amount_minor <= spec.daily_amount_minor && minute_count < spec.rpm
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn authorize_request(
  self : InMemoryStore[A],
  identity : TrustedIdentity,
  required_scope : String,
  now_ms : Int64,
) -> Result[Unit, ErrorCode] {
  match self.authorize_identity_check(identity, required_scope, now_ms) {
    Ok(_) => {
      self.used_jtis[identity.token_jti] = true
      Ok(())
    }
    Err(err) => Err(err)
  }
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn audit_available(
  self : InMemoryStore[A],
) -> Bool {
  AuditPort::is_available(self.audit)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn set_audit_available(
  self : InMemoryStore[A],
  available : Bool,
) -> Unit {
  AuditPort::set_available(self.audit, available)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn audit_read(
  self : InMemoryStore[A],
  request_id : String,
  actor : String,
  payload_json : String,
  now_ms : Int64,
) -> Result[AuditEntry, ErrorCode] {
  AuditPort::append(self.audit, request_id, ReadObserved, now_ms, actor, payload_json)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn safety_blocks_write(
  self : InMemoryStore[A],
  tenant : String,
  agent_id : String,
  capability : String,
) -> Bool {
  self.switches.blocks_write(tenant, agent_id, capability)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn safety_blocks_dryrun(
  self : InMemoryStore[A],
  tenant : String,
  agent_id : String,
  capability : String,
) -> Bool {
  self.switches.blocks_dryrun(tenant, agent_id, capability)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn find_idempotency(
  self : InMemoryStore[A],
  tenant : String,
  agent_id : String,
  capability : String,
  idempotency_key : String,
) -> IdempotencyRecord? {
  self.lookup_idempotency(tenant, agent_id, capability, idempotency_key)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn create_operation_with_dryrun(
  self : InMemoryStore[A],
  op : Operation,
  record : DryRunRecord,
) -> Result[Operation, ErrorCode] {
  let key = idem_key(op.tenant, op.agent_id, op.capability, op.idempotency_key)
  match self.idempotency.get(key) {
    Some(existing) =>
      if idempotency_matches_operation(existing, op) {
        match self.operations.get(existing.operation_id) {
          Some(existing_op) => return Ok(existing_op)
          None => return Err(PRECONDITION_FAILED)
        }
      } else {
        return Err(IDEMPOTENCY_CONFLICT)
      }
    None => ()
  }
  if op.capability.is_empty() || op.operation_id.is_empty() || op.dry_run_id.is_empty() ||
    op.idempotency_key.is_empty() || op.params_hash.is_empty() || op.diff_hash.is_empty() {
    return Err(SCHEMA_INVALID)
  }
  if self.operations.contains(op.operation_id) || self.dry_runs.contains(record.dry_run_id) {
    return Err(PRECONDITION_FAILED)
  }
  if op.state != INIT || op.version != 0L || op.fence_token != 0L {
    return Err(PRECONDITION_FAILED)
  }
  let spec = match capability_spec(op.capability) {
    Some(value) => value
    None => return Err(AUTHZ_DENIED)
  }
  if !spec.is_write || spec.contract_version != op.contract_version || spec.risk != op.risk ||
    spec.scope != op.required_scope || spec.requires_approval != op.risk.requires_approval() {
    return Err(PRECONDITION_FAILED)
  }
  if record.operation_id != op.operation_id || record.dry_run_id != op.dry_run_id ||
    record.params_hash != op.params_hash || record.diff_hash != op.diff_hash ||
    record.base_version != op.base_version ||
    record.params_json != op.params_json || record.normalized_diff_json != op.normalized_diff_json {
    return Err(PRECONDITION_FAILED)
  }
  let now_ms = op.created_at_ms
  if record.expires_at_ms <= now_ms || record.expires_at_ms > now_ms + 300000L ||
    op.deadline_ms <= now_ms {
    return Err(PRECONDITION_FAILED)
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  let actor = "user:" + op.user_id
  let requested_payload = payload_from_pairs([
    ("capability", op.capability),
    ("contractVersion", op.contract_version),
    ("operationId", op.operation_id),
  ])
  match AuditPort::append(self.audit, op.operation_id, Requested, now_ms, actor, requested_payload) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  let prepared_payload = payload_from_pairs([
    ("paramsHash", op.params_hash),
    ("dryRunId", op.dry_run_id),
    ("diffHash", op.diff_hash),
  ])
  match AuditPort::append(self.audit, op.operation_id, Prepared, now_ms, actor, prepared_payload) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  let final_state = if op.risk.requires_approval() {
    let pending_payload = payload_from_pairs([("approvalRequired", "true"), ("risk", op.risk.wire_name())])
    match AuditPort::append(
      self.audit,
      op.operation_id,
      ApprovalPending,
      now_ms,
      actor,
      pending_payload,
    ) {
      Ok(_) => ()
      Err(err) => return Err(err)
    }
    APPROVAL_PENDING
  } else {
    let auto_payload = payload_from_pairs([("automatic", "true"), ("reason", "preconditions_passed")])
    match AuditPort::append(
      self.audit,
      op.operation_id,
      Approved,
      now_ms,
      "system:precondition",
      auto_payload,
    ) {
      Ok(_) => ()
      Err(err) => return Err(err)
    }
    APPROVED
  }
  op.state = final_state
  op.version = 3L
  op.updated_at_ms = now_ms
  self.operations[op.operation_id] = op
  self.dry_runs[record.dry_run_id] = record
  self.dryrun_operation[record.dry_run_id] = op.operation_id
  let idem_record : IdempotencyRecord = {
    tenant: op.tenant,
    agent_id: op.agent_id,
    capability: op.capability,
    idempotency_key: op.idempotency_key,
    operation_id: op.operation_id,
    user_id: op.user_id,
    session_id: op.session_id,
    task_id: op.task_id,
    params_hash: op.params_hash,
    contract_version: op.contract_version,
    policy_version: op.policy_version,
    state: Reserved,
    response_json: None,
    expires_at_ms: now_ms + 604800000L,
    created_at_ms: now_ms,
    updated_at_ms: now_ms,
  }
  self.idempotency[key] = idem_record
  self.add_outbox(op.operation_id, "operation.prepared", prepared_payload, now_ms)
  Ok(op)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn store_approval(
  self : InMemoryStore[A],
  record : ApprovalRecord,
  now_ms : Int64,
) -> Result[Operation, ErrorCode] {
  let binding = record.binding
  let op = match self.operations.get(binding.operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if record.used || record.consumed_at_ms is Some(_) || op.state != APPROVAL_PENDING ||
    op.approval_id is Some(_) || self.approvals.contains(binding.approval_id) {
    return Err(APPROVAL_MISMATCH)
  }
  if !op.risk.requires_approval() {
    return Err(PRECONDITION_FAILED)
  }
  match validate_approval_binding(op, binding, now_ms) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  let spec = match capability_spec(op.capability) {
    Some(value) => value
    None => return Err(AUTHZ_DENIED)
  }
  if spec.risk != op.risk || spec.contract_version != op.contract_version {
    return Err(PRECONDITION_FAILED)
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  let payload = payload_from_pairs([
    ("approvalId", binding.approval_id),
    ("approverCount", binding.approvers.length().to_string()),
    ("risk", op.risk.wire_name()),
  ])
  match AuditPort::append(
    self.audit,
    op.operation_id,
    Approved,
    now_ms,
    "approval_service",
    payload,
  ) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  let stored_record = ApprovalRecord::new(binding)
  self.approvals[binding.approval_id] = stored_record
  op.approval_id = Some(binding.approval_id)
  op.state = APPROVED
  op.version = op.version + 1L
  op.updated_at_ms = now_ms
  self.add_outbox(op.operation_id, "operation.approved", payload, now_ms)
  Ok(op)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn get_operation(
  self : InMemoryStore[A],
  operation_id : String,
) -> Result[Operation, ErrorCode] {
  match self.operations.get(operation_id) {
    Some(op) => Ok(op)
    None => Err(PRECONDITION_FAILED)
  }
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn get_dryrun(
  self : InMemoryStore[A],
  dry_run_id : String,
) -> Result[DryRunRecord, ErrorCode] {
  match self.dry_runs.get(dry_run_id) {
    Some(record) => Ok(record)
    None => Err(PRECONDITION_FAILED)
  }
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn find_operation_by_dryrun(
  self : InMemoryStore[A],
  dry_run_id : String,
) -> String? {
  self.dryrun_operation.get(dry_run_id)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn commit_transaction(
  self : InMemoryStore[A],
  req : CommitTxnRequest,
) -> Result[CommitTxnOutcome, ErrorCode] {
  let op = match self.operations.get(req.operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  let spec = match capability_spec(op.capability) {
    Some(value) => value
    None => return Err(AUTHZ_DENIED)
  }
  if !spec.is_write || spec.risk != op.risk || spec.contract_version != op.contract_version ||
    spec.scope != op.required_scope {
    return Err(PRECONDITION_FAILED)
  }
  if !identity_matches_operation(req.identity, op) || req.tenant != op.tenant ||
    req.user_id != op.user_id || req.session_id != op.session_id ||
    req.agent_id != op.agent_id || req.task_id != op.task_id {
    return Err(AUTHZ_DENIED)
  }
  if req.dry_run_id != op.dry_run_id || req.params_hash != op.params_hash ||
    req.contract_version != op.contract_version || req.policy_version != op.policy_version ||
    req.idempotency_key != op.idempotency_key {
    return Err(PRECONDITION_FAILED)
  }
  match self.authorize_identity_check(req.identity, op.required_scope, req.now_ms) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  if !self.live_auth_valid_for_operation(op) {
    return Err(AUTHZ_DENIED)
  }
  let key = idem_key(op.tenant, op.agent_id, op.capability, op.idempotency_key)
  match self.idempotency.get(key) {
    Some(existing) =>
      if !idempotency_matches_operation(existing, op) {
        return Err(IDEMPOTENCY_CONFLICT)
      }
    None => ()
  }
  if op.state == APPROVAL_PENDING {
    let has_bound = op.approval_id is Some(_)
    if op.risk.requires_approval() && (!has_bound || req.approval_id is None) {
      return Err(APPROVAL_REQUIRED)
    }
    return Err(APPROVAL_MISMATCH)
  }
  if op.state != APPROVED {
    if op.state == INIT || op.state == PREPARING || op.state == PREPARED ||
      op.state == CANCEL_REQUESTED || op.state == COMPENSATING {
      return Err(PRECONDITION_FAILED)
    }
    return Ok(Existing(op.operation_id, op.state))
  }
  if self.switches.blocks_write(op.tenant, op.agent_id, op.capability) {
    return Err(AUTHZ_DENIED)
  }
  let dry_run = match self.dry_runs.get(op.dry_run_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if req.now_ms >= dry_run.expires_at_ms || req.now_ms >= op.deadline_ms ||
    req.expected_version != op.base_version {
    return Err(PRECONDITION_FAILED)
  }
  if op.risk.requires_approval() {
    let requested_approval = match req.approval_id {
      Some(value) => value
      None => return Err(APPROVAL_REQUIRED)
    }
    let bound_approval = match op.approval_id {
      Some(value) => value
      None => return Err(APPROVAL_REQUIRED)
    }
    if requested_approval != bound_approval {
      return Err(APPROVAL_MISMATCH)
    }
    let approval = match self.approvals.get(bound_approval) {
      Some(value) => value
      None => return Err(APPROVAL_MISMATCH)
    }
    if approval.used || approval.consumed_at_ms is Some(_) {
      return Err(APPROVAL_MISMATCH)
    }
    match validate_approval_binding(op, approval.binding, req.now_ms) {
      Ok(_) => ()
      Err(err) => return Err(err)
    }
  } else if req.approval_id is Some(_) {
    return Err(APPROVAL_MISMATCH)
  }
  let parsed_params = match parse_json_text_strict(op.params_json) {
    Ok(value) => value
    Err(err) => return Err(err)
  }
  if op.capability == "order.refund.create" {
    if req.rows != 1L || req.amount_minor != params_refund_amount_minor(parsed_params) {
      return Err(PRECONDITION_FAILED)
    }
  }
  if !self.quota_capacity_ok(op, req.rows, req.amount_minor, req.now_ms) {
    return Err(QUOTA_EXCEEDED)
  }
  if self.quota_for_operation(op.operation_id) is Some(_) {
    return Err(PRECONDITION_FAILED)
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  let next_fence = op.fence_token + 1L
  let commit_payload = payload_from_pairs([
    ("fenceToken", next_fence.to_string()),
    ("operationId", op.operation_id),
    ("risk", op.risk.wire_name()),
  ])
  match AuditPort::append(
    self.audit,
    op.operation_id,
    CommitStarted,
    req.now_ms,
    "gateway:commit_coordinator",
    commit_payload,
  ) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  let reservation_id = "quota_" + op.operation_id
  let quota : QuotaReservation = {
    reservation_id,
    tenant: op.tenant,
    agent_id: op.agent_id,
    capability: op.capability,
    operation_id: op.operation_id,
    window_day: quota_day(req.now_ms),
    window_minute: quota_minute(req.now_ms),
    rows: req.rows,
    amount_minor: req.amount_minor,
    state: QuotaReserved,
    created_at_ms: req.now_ms,
    updated_at_ms: req.now_ms,
  }
  self.quotas[reservation_id] = quota
  if self.idempotency.get(key) is None {
    let idem_record : IdempotencyRecord = {
      tenant: op.tenant,
      agent_id: op.agent_id,
      capability: op.capability,
      idempotency_key: op.idempotency_key,
      operation_id: op.operation_id,
      user_id: op.user_id,
      session_id: op.session_id,
      task_id: op.task_id,
      params_hash: op.params_hash,
      contract_version: op.contract_version,
      policy_version: op.policy_version,
      state: Reserved,
      response_json: None,
      expires_at_ms: req.now_ms + 604800000L,
      created_at_ms: req.now_ms,
      updated_at_ms: req.now_ms,
    }
    self.idempotency[key] = idem_record
  } else if self.idempotency.get(key) is Some(existing) {
    existing.updated_at_ms = req.now_ms
  }
  if op.risk.requires_approval() {
    if op.approval_id is Some(approval_id) {
      if self.approvals.get(approval_id) is Some(approval) {
        approval.used = true
        approval.consumed_at_ms = Some(req.now_ms)
      }
    }
  }
  op.state = COMMITTING
  op.version = op.version + 1L
  op.fence_token = next_fence
  op.quota_reservation_id = Some(reservation_id)
  op.updated_at_ms = req.now_ms
  self.used_jtis[req.identity.token_jti] = true
  self.add_outbox(op.operation_id, "operation.commit_started", commit_payload, req.now_ms)
  Ok(Committed({
    operation_id: op.operation_id,
    fence_token: next_fence,
    version: op.version,
    base_version: op.base_version,
    idempotency_key: op.idempotency_key,
    params_hash: op.params_hash,
    params_json: op.params_json,
    adapter_version: op.adapter_version,
    policy_version: op.policy_version,
    risk: op.risk,
  }))
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn validate_adapter_commit(
  self : InMemoryStore[A],
  operation_id : String,
  fence_token : Int64,
) -> Result[Unit, ErrorCode] {
  let op = match self.operations.get(operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if op.state != COMMITTING || op.fence_token != fence_token ||
    self.active_recovery_fence(operation_id, fence_token) {
    return Err(PRECONDITION_FAILED)
  }
  Ok(())
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn validate_adapter_compensation(
  self : InMemoryStore[A],
  operation_id : String,
  fence_token : Int64,
) -> Result[Unit, ErrorCode] {
  let op = match self.operations.get(operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if op.state != COMPENSATING || op.fence_token != fence_token ||
    self.active_recovery_fence(operation_id, fence_token) {
    return Err(PRECONDITION_FAILED)
  }
  Ok(())
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn record_commit_result(
  self : InMemoryStore[A],
  update : CommitResultUpdate,
) -> Result[Operation, ErrorCode] {
  let op = match self.operations.get(update.operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if op.state != COMMITTING || op.fence_token != update.fence_token ||
    self.active_recovery_fence(update.operation_id, update.fence_token) {
    return Err(PRECONDITION_FAILED)
  }
  let mut clean_result : String? = None
  let mut clean_upstream_id : String? = None
  let mut clean_failure : String? = None
  match update.observation {
    Applied(upstream_id, result_json) => {
      if upstream_id.is_empty() || upstream_id.to_array().length() > 128 ||
        result_json.code_units().length() > 16384 {
        return Err(UPSTREAM_ERROR)
      }
      let parsed = match parse_json_text_strict(result_json) {
        Ok(value) => value
        Err(_) => return Err(UPSTREAM_ERROR)
      }
      let canonical = match canonicalize_jcs(parsed) {
        Ok(value) => value
        Err(_) => return Err(UPSTREAM_ERROR)
      }
      clean_upstream_id = Some(upstream_id)
      clean_result = Some(canonical)
    }
    Failed(reason) => {
      if !is_safe_reason(reason) {
        return Err(UPSTREAM_ERROR)
      }
      clean_failure = Some(reason)
    }
    Unknown => ()
    NotExecuted => clean_failure = Some("NOT_EXECUTED")
  }
  if clean_upstream_id is Some(upstream_id) {
    if self.upstream_id_in_use(op.tenant, upstream_id, op.operation_id) {
      return Err(PRECONDITION_FAILED)
    }
  }
  if !AuditPort::is_available(self.audit) {
    op.state = UNKNOWN
    op.version = op.version + 1L
    op.updated_at_ms = update.now_ms
    match update.observation {
      Applied(_, _) => {
        op.original_write_observed = true
        op.upstream_record_id = clean_upstream_id
        op.result_json = clean_result
      }
      Failed(_) => op.original_write_observed = true
      Unknown => ()
      NotExecuted => ()
    }
    if clean_failure is Some(reason) {
      op.failure_code = Some(reason)
    } else {
      op.failure_code = Some("AUDIT_UNAVAILABLE_AFTER_DISPATCH")
    }
    self.add_outbox(
      op.operation_id,
      "operation.unknown_audit_pending",
      payload_from_pairs([("reason", "audit_unavailable_after_dispatch")]),
      update.now_ms,
    )
    return Err(AUDIT_UNAVAILABLE)
  }
  match update.observation {
    Applied(upstream_id, _) => {
      let payload = payload_from_pairs([
        ("outcome", "APPLIED"),
        ("upstreamId", upstream_id),
      ])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        CommitObserved,
        update.now_ms,
        "adapter_observation",
        payload,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = SUCCEEDED
      op.version = op.version + 1L
      op.updated_at_ms = update.now_ms
      op.original_write_observed = true
      op.upstream_record_id = clean_upstream_id
      op.result_json = clean_result
      op.failure_code = None
      self.set_quota_state(op.operation_id, Settled, update.now_ms)
      self.complete_idempotency(op, op.result_json)
      self.add_outbox(op.operation_id, "operation.succeeded", payload, update.now_ms)
      Ok(op)
    }
    Failed(reason) => {
      let payload = payload_from_pairs([("outcome", "FAILED"), ("reason", reason)])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        CommitObserved,
        update.now_ms,
        "adapter_observation",
        payload,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = FAILED
      op.version = op.version + 1L
      op.updated_at_ms = update.now_ms
      op.original_write_observed = true
      op.failure_code = Some(reason)
      self.add_outbox(op.operation_id, "operation.failed", payload, update.now_ms)
      Ok(op)
    }
    Unknown => {
      let payload = payload_from_pairs([("outcome", "UNKNOWN")])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        OperationUnknown,
        update.now_ms,
        "adapter_observation",
        payload,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = UNKNOWN
      op.version = op.version + 1L
      op.updated_at_ms = update.now_ms
      self.add_outbox(op.operation_id, "operation.unknown", payload, update.now_ms)
      Ok(op)
    }
    NotExecuted => {
      let payload = payload_from_pairs([("outcome", "NOT_EXECUTED")])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        CommitObserved,
        update.now_ms,
        "adapter_observation",
        payload,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = FAILED
      op.version = op.version + 1L
      op.updated_at_ms = update.now_ms
      op.original_write_observed = false
      op.failure_code = Some("NOT_EXECUTED")
      self.set_quota_state(op.operation_id, Released, update.now_ms)
      let response = payload_from_pairs([("failure", "NOT_EXECUTED")])
      self.complete_idempotency(op, Some(response))
      self.add_outbox(op.operation_id, "operation.not_executed", payload, update.now_ms)
      Ok(op)
    }
  }
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn mark_operation_unknown(
  self : InMemoryStore[A],
  operation_id : String,
  fence_token : Int64,
  now_ms : Int64,
) -> Result[Operation, ErrorCode] {
  let op = match self.operations.get(operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if op.fence_token != fence_token || self.active_recovery_fence(operation_id, fence_token) {
    return Err(PRECONDITION_FAILED)
  }
  if op.state == UNKNOWN {
    return Ok(op)
  }
  if op.state != COMMITTING {
    return Err(PRECONDITION_FAILED)
  }
  if !AuditPort::is_available(self.audit) {
    op.state = UNKNOWN
    op.version = op.version + 1L
    op.updated_at_ms = now_ms
    self.add_outbox(
      op.operation_id,
      "operation.unknown_audit_pending",
      payload_from_pairs([("reason", "dispatch_outcome_unknown_audit_unavailable")]),
      now_ms,
    )
    return Err(AUDIT_UNAVAILABLE)
  }
  let payload = payload_from_pairs([("outcome", "UNKNOWN_AFTER_DISPATCH")])
  match AuditPort::append(
    self.audit,
    operation_id,
    OperationUnknown,
    now_ms,
    "gateway:commit_coordinator",
    payload,
  ) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  op.state = UNKNOWN
  op.version = op.version + 1L
  op.updated_at_ms = now_ms
  self.add_outbox(operation_id, "operation.unknown", payload, now_ms)
  Ok(op)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn acquire_recovery_lease(
  self : InMemoryStore[A],
  operation_id : String,
  worker_id : String,
  now_ms : Int64,
  ttl_ms : Int64,
) -> Result[LeaseRecord, ErrorCode] {
  let op = match self.operations.get(operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if worker_id.is_empty() || ttl_ms <= 0L || ttl_ms > 300000L {
    return Err(SCHEMA_INVALID)
  }
  if op.state != PREPARING && op.state != APPROVED && op.state != COMMITTING &&
    op.state != UNKNOWN {
    return Err(PRECONDITION_FAILED)
  }
  match self.leases.get(operation_id) {
    Some(existing) => if existing.expires_at_ms > now_ms { return Err(PRECONDITION_FAILED) }
    None => ()
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  let next_fence = op.fence_token + 1L
  let payload = payload_from_pairs([
    ("event", "RECOVERY_LEASE_ACQUIRED"),
    ("fenceToken", next_fence.to_string()),
    ("workerId", worker_id),
  ])
  match AuditPort::append(
    self.audit,
    operation_id,
    Reconciliation,
    now_ms,
    worker_id,
    payload,
  ) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  op.fence_token = next_fence
  op.version = op.version + 1L
  op.updated_at_ms = now_ms
  let lease : LeaseRecord = {
    operation_id,
    worker_id,
    fence_token: next_fence,
    expires_at_ms: now_ms + ttl_ms,
  }
  self.leases[operation_id] = lease
  Ok(lease)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn reconcile_observation(
  self : InMemoryStore[A],
  req : ReconcileRequest,
) -> Result[Operation, ErrorCode] {
  let op = match self.operations.get(req.operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  let lease = match self.leases.get(req.operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if lease.worker_id != req.worker_id || lease.fence_token != req.lease_fence ||
    op.fence_token != req.lease_fence || req.now_ms > lease.expires_at_ms ||
    (op.state != COMMITTING && op.state != UNKNOWN) {
    return Err(PRECONDITION_FAILED)
  }
  let mut clean_result : String? = None
  let mut clean_upstream_id : String? = None
  match req.observation {
    Applied(upstream_id, result_json) => {
      if upstream_id.is_empty() || upstream_id.to_array().length() > 128 ||
        result_json.code_units().length() > 16384 {
        return Err(UPSTREAM_ERROR)
      }
      let parsed = match parse_json_text_strict(result_json) {
        Ok(value) => value
        Err(_) => return Err(UPSTREAM_ERROR)
      }
      let canonical = match canonicalize_jcs(parsed) {
        Ok(value) => value
        Err(_) => return Err(UPSTREAM_ERROR)
      }
      clean_upstream_id = Some(upstream_id)
      clean_result = Some(canonical)
    }
    Failed(reason) => {
      if !is_safe_reason(reason) {
        return Err(UPSTREAM_ERROR)
      }
    }
    NotExecuted => ()
    StillUnknown => ()
    ManualReview(reason) => {
      if !is_safe_reason(reason) {
        return Err(UPSTREAM_ERROR)
      }
    }
  }
  if clean_upstream_id is Some(upstream_id) {
    if self.upstream_id_in_use(op.tenant, upstream_id, op.operation_id) {
      return Err(PRECONDITION_FAILED)
    }
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  match req.observation {
    Applied(upstream_id, _) => {
      let observed = payload_from_pairs([("outcome", "APPLIED"), ("upstreamId", upstream_id)])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        CommitObserved,
        req.now_ms,
        "reconciliation",
        observed,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      let reconciled = payload_from_pairs([("outcome", "RECONCILED"), ("state", "SUCCEEDED")])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        Reconciliation,
        req.now_ms,
        req.worker_id,
        reconciled,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = SUCCEEDED
      op.original_write_observed = true
      op.upstream_record_id = clean_upstream_id
      op.result_json = clean_result
      op.failure_code = None
      op.manual_review_reason = None
      op.recovery_attempts = op.recovery_attempts + 1L
      op.version = op.version + 1L
      op.updated_at_ms = req.now_ms
      self.set_quota_state(op.operation_id, Settled, req.now_ms)
      self.complete_idempotency(op, op.result_json)
      self.leases.remove(op.operation_id)
      self.add_outbox(op.operation_id, "operation.succeeded", reconciled, req.now_ms)
      Ok(op)
    }
    Failed(reason) => {
      let observed = payload_from_pairs([("outcome", "FAILED"), ("reason", reason)])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        CommitObserved,
        req.now_ms,
        "reconciliation",
        observed,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      let reconciled = payload_from_pairs([("outcome", "RECONCILED"), ("state", "FAILED")])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        Reconciliation,
        req.now_ms,
        req.worker_id,
        reconciled,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = FAILED
      op.original_write_observed = true
      op.failure_code = Some(reason)
      op.recovery_attempts = op.recovery_attempts + 1L
      op.version = op.version + 1L
      op.updated_at_ms = req.now_ms
      self.leases.remove(op.operation_id)
      self.add_outbox(op.operation_id, "operation.failed", reconciled, req.now_ms)
      Ok(op)
    }
    NotExecuted => {
      let observed = payload_from_pairs([("outcome", "NOT_EXECUTED")])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        CommitObserved,
        req.now_ms,
        "reconciliation",
        observed,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      let reconciled = payload_from_pairs([("outcome", "RECONCILED"), ("state", "FAILED")])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        Reconciliation,
        req.now_ms,
        req.worker_id,
        reconciled,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = FAILED
      op.original_write_observed = false
      op.failure_code = Some("NOT_EXECUTED")
      op.recovery_attempts = op.recovery_attempts + 1L
      op.version = op.version + 1L
      op.updated_at_ms = req.now_ms
      self.set_quota_state(op.operation_id, Released, req.now_ms)
      let response = payload_from_pairs([("failure", "NOT_EXECUTED")])
      self.complete_idempotency(op, Some(response))
      self.leases.remove(op.operation_id)
      self.add_outbox(op.operation_id, "operation.not_executed", reconciled, req.now_ms)
      Ok(op)
    }
    StillUnknown => {
      let reconciled = payload_from_pairs([("outcome", "STILL_UNKNOWN")])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        Reconciliation,
        req.now_ms,
        req.worker_id,
        reconciled,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = UNKNOWN
      op.recovery_attempts = op.recovery_attempts + 1L
      op.version = op.version + 1L
      op.updated_at_ms = req.now_ms
      self.add_outbox(op.operation_id, "operation.unknown", reconciled, req.now_ms)
      Ok(op)
    }
    ManualReview(reason) => {
      let manual_payload = payload_from_pairs([("reason", reason)])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        ManualReview,
        req.now_ms,
        req.worker_id,
        manual_payload,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      let reconciled = payload_from_pairs([("outcome", "MANUAL_REVIEW")])
      match AuditPort::append(
        self.audit,
        op.operation_id,
        Reconciliation,
        req.now_ms,
        req.worker_id,
        reconciled,
      ) {
        Ok(_) => ()
        Err(err) => return Err(err)
      }
      op.state = MANUAL_REVIEW
      op.manual_review_reason = Some(reason)
      op.recovery_attempts = op.recovery_attempts + 1L
      op.version = op.version + 1L
      op.updated_at_ms = req.now_ms
      self.leases.remove(op.operation_id)
      self.push_manual_item(op.operation_id, reason, req.now_ms)
      self.add_outbox(op.operation_id, "operation.manual_review", reconciled, req.now_ms)
      Ok(op)
    }
  }
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn request_cancel(
  self : InMemoryStore[A],
  operation_id : String,
  now_ms : Int64,
) -> Result[CancelDisposition, ErrorCode] {
  let op = match self.operations.get(operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  let previous = op.state
  if previous.is_terminal() || previous == CANCEL_REQUESTED {
    return Err(PRECONDITION_FAILED)
  }
  if !previous.is_pre_side_effect() && !previous.is_in_flight() {
    return Err(PRECONDITION_FAILED)
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  let payload = payload_from_pairs([
    ("previousState", previous.wire_name()),
    ("resumeState", previous.wire_name()),
  ])
  match AuditPort::append(
    self.audit,
    operation_id,
    CancelRequested,
    now_ms,
    "gateway:cancel",
    payload,
  ) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  if previous.is_pre_side_effect() {
    let cancelled_payload = payload_from_pairs([("state", "CANCELLED")])
    match AuditPort::append(
      self.audit,
      operation_id,
      Cancelled,
      now_ms,
      "gateway:cancel",
      cancelled_payload,
    ) {
      Ok(_) => ()
      Err(err) => return Err(err)
    }
    op.cancel_resume = Some(previous)
    op.state = CANCELLED
    op.version = op.version + 1L
    op.updated_at_ms = now_ms
    self.add_outbox(operation_id, "operation.cancelled", cancelled_payload, now_ms)
    return Ok(Cancelled)
  }
  op.cancel_resume = Some(previous)
  op.state = CANCEL_REQUESTED
  op.version = op.version + 1L
  op.updated_at_ms = now_ms
  self.add_outbox(operation_id, "operation.cancel_requested", payload, now_ms)
  Ok(MustResumeTracking(previous))
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn resume_cancelled_tracking(
  self : InMemoryStore[A],
  operation_id : String,
  now_ms : Int64,
) -> Result[Operation, ErrorCode] {
  let op = match self.operations.get(operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if op.state != CANCEL_REQUESTED {
    return Err(PRECONDITION_FAILED)
  }
  let resume_state = match op.cancel_resume {
    Some(value) if value.is_in_flight() => value
    _ => return Err(PRECONDITION_FAILED)
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  let payload = payload_from_pairs([
    ("event", "CANCEL_TRACKING_RESUMED"),
    ("resumeState", resume_state.wire_name()),
  ])
  match AuditPort::append(
    self.audit,
    operation_id,
    Reconciliation,
    now_ms,
    "gateway:cancel",
    payload,
  ) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  op.state = resume_state
  op.cancel_resume = None
  op.version = op.version + 1L
  op.updated_at_ms = now_ms
  self.add_outbox(operation_id, "operation.tracking_resumed", payload, now_ms)
  Ok(op)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn begin_compensation(
  self : InMemoryStore[A],
  operation_id : String,
  now_ms : Int64,
) -> Result[Operation, ErrorCode] {
  let op = match self.operations.get(operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if op.state != FAILED || !op.original_write_observed {
    return Err(PRECONDITION_FAILED)
  }
  let spec = match capability_spec(op.capability) {
    Some(value) => value
    None => return Err(AUTHZ_DENIED)
  }
  if spec.compensation_capability is None {
    return Err(PRECONDITION_FAILED)
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  let next_fence = op.fence_token + 1L
  let payload = payload_from_pairs([
    ("fenceToken", next_fence.to_string()),
    ("originalWriteObserved", "true"),
    ("state", "COMPENSATING"),
  ])
  match AuditPort::append(
    self.audit,
    operation_id,
    CompensationStarted,
    now_ms,
    "gateway:compensation",
    payload,
  ) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  op.state = COMPENSATING
  op.fence_token = next_fence
  op.version = op.version + 1L
  op.updated_at_ms = now_ms
  self.add_outbox(operation_id, "operation.compensating", payload, now_ms)
  Ok(op)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn finish_compensation(
  self : InMemoryStore[A],
  operation_id : String,
  fence_token : Int64,
  success : Bool,
  reason : String,
  now_ms : Int64,
) -> Result[Operation, ErrorCode] {
  let op = match self.operations.get(operation_id) {
    Some(value) => value
    None => return Err(PRECONDITION_FAILED)
  }
  if op.state != COMPENSATING || op.fence_token != fence_token || !is_safe_reason(reason) ||
    self.active_recovery_fence(operation_id, fence_token) {
    return Err(PRECONDITION_FAILED)
  }
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  let payload = payload_from_pairs([
    ("outcome", if success { "COMPENSATED" } else { "COMPENSATION_FAILED" }),
    ("reason", reason),
  ])
  let event_type = if success { Compensated } else { CompensationFailed }
  match AuditPort::append(
    self.audit,
    operation_id,
    event_type,
    now_ms,
    "gateway:compensation",
    payload,
  ) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  op.version = op.version + 1L
  op.updated_at_ms = now_ms
  if success {
    op.state = COMPENSATED
    op.failure_code = None
    op.manual_review_reason = None
    self.set_quota_state(operation_id, Released, now_ms)
    let response = payload_from_pairs([("state", "COMPENSATED"), ("originalWriteObserved", "true")])
    self.complete_idempotency(op, Some(response))
    self.add_outbox(operation_id, "operation.compensated", payload, now_ms)
  } else {
    op.state = COMPENSATION_FAILED
    op.manual_review_reason = Some(reason)
    self.push_manual_item(operation_id, reason, now_ms)
    self.add_outbox(operation_id, "operation.compensation_failed", payload, now_ms)
  }
  Ok(op)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn replay_audit_readonly(
  self : InMemoryStore[A],
  operation_id : String,
) -> Result[Array[AuditEntry], ErrorCode] {
  if !AuditPort::is_available(self.audit) {
    return Err(AUDIT_UNAVAILABLE)
  }
  match AuditPort::verify_chain(self.audit) {
    Ok(_) => Ok(AuditPort::entries_for_operation(self.audit, operation_id))
    Err(err) => Err(err)
  }
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn verify_audit(
  self : InMemoryStore[A],
) -> Result[Unit, ErrorCode] {
  AuditPort::verify_chain(self.audit)
}

///|
pub impl[A : AuditPort] StorePort for InMemoryStore[A] with fn last_audit_id(
  self : InMemoryStore[A],
  operation_id : String,
) -> String? {
  AuditPort::last_event_id(self.audit, operation_id)
}
