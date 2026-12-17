///| Append-only audit hash chain with periodic signed checkpoints (design 8.1-8.2).
///| Hashing/signing are injected ports; P0 implementations are deterministic doubles.

///|
#derive(Eq)
pub(all) enum AuditEventType {
  Requested
  Prepared
  ApprovalPending
  Approved
  Rejected
  CommitStarted
  CommitObserved
  OperationUnknown
  Reconciliation
  CompensationStarted
  Compensated
  CompensationFailed
  ManualReview
  Resolved
  CancelRequested
  Cancelled
  ReadObserved
}

///|
pub fn AuditEventType::wire_name(self : AuditEventType) -> String {
  match self {
    Requested => "REQUESTED"
    Prepared => "PREPARED"
    ApprovalPending => "APPROVAL_PENDING"
    Approved => "APPROVED"
    Rejected => "REJECTED"
    CommitStarted => "COMMIT_STARTED"
    CommitObserved => "COMMIT_OBSERVED"
    OperationUnknown => "OPERATION_UNKNOWN"
    Reconciliation => "RECONCILIATION"
    CompensationStarted => "COMPENSATION_STARTED"
    Compensated => "COMPENSATED"
    CompensationFailed => "COMPENSATION_FAILED"
    ManualReview => "MANUAL_REVIEW"
    Resolved => "RESOLVED"
    CancelRequested => "CANCEL_REQUESTED"
    Cancelled => "CANCELLED"
    ReadObserved => "READ_OBSERVED"
  }
}

///|
pub(all) struct AuditEntry {
  seq : Int64
  event_id : String
  operation_id : String
  event_type : AuditEventType
  occurred_at_ms : Int64
  actor : String
  payload_json : String
  prev_hash : String
  entry_hash : String
}

///|
pub(all) struct AuditCheckpoint {
  seq : Int64
  entry_hash : String
  signature : String
}

///|
pub(open) trait AuditPort {
  fn is_available(Self) -> Bool
  fn set_available(Self, Bool) -> Unit
  fn append(
    Self,
    String,
    AuditEventType,
    Int64,
    String,
    String,
  ) -> Result[AuditEntry, ErrorCode]
  fn verify_chain(Self) -> Result[Unit, ErrorCode]
  fn entries_for_operation(Self, String) -> Array[AuditEntry]
  fn last_event_id(Self, String) -> String?
  fn checkpoints(Self) -> Array[AuditCheckpoint]
}

///|
pub struct AuditLedger[H, S] {
  entries : Array[AuditEntry]
  checkpoint_list : Array[AuditCheckpoint]
  hasher : H
  signer : S
  mut available : Bool
  checkpoint_every : Int
}

///|
pub fn[H, S] AuditLedger::new(
  hasher : H,
  signer : S,
  checkpoint_every? : Int,
) -> AuditLedger[H, S] {
  let interval = checkpoint_every.unwrap_or(4)
  let safe_interval = if interval < 1 { 1 } else { interval }
  {
    entries: [],
    checkpoint_list: [],
    hasher,
    signer,
    available: true,
    checkpoint_every: safe_interval,
  }
}

///|
fn chain_preimage(
  prev_hash : String,
  seq : Int64,
  event_id : String,
  operation_id : String,
  event_type : AuditEventType,
  occurred_at_ms : Int64,
  actor : String,
  payload_json : String,
) -> String {
  prev_hash + "\n" + seq.to_string() + "\n" + event_id + "\n" + operation_id + "\n" +
    event_type.wire_name() + "\n" + occurred_at_ms.to_string() + "\n" + actor + "\n" +
    payload_json
}

///|
pub fn[H : Hasher, S : Signer] verify_audit_entries(
  entries : Array[AuditEntry],
  checkpoint_list : Array[AuditCheckpoint],
  hasher : H,
  signer : S,
) -> Result[Unit, ErrorCode] {
  let mut prev_hash = "GENESIS"
  let mut index = 0
  for entry in entries {
    index = index + 1
    if entry.seq != index.to_int64() || entry.prev_hash != prev_hash {
      return Err(AUDIT_UNAVAILABLE)
    }
    let preimage = chain_preimage(
      entry.prev_hash,
      entry.seq,
      entry.event_id,
      entry.operation_id,
      entry.event_type,
      entry.occurred_at_ms,
      entry.actor,
      entry.payload_json,
    )
    let expected = Hasher::digest(hasher, @utf8.encode(preimage))
    if entry.entry_hash != expected {
      return Err(AUDIT_UNAVAILABLE)
    }
    prev_hash = entry.entry_hash
  }
  for checkpoint in checkpoint_list {
    if checkpoint.seq < 1L || checkpoint.seq > entries.length().to_int64() {
      return Err(AUDIT_UNAVAILABLE)
    }
    let entry = entries[(checkpoint.seq - 1L).to_int()]
    if entry.entry_hash != checkpoint.entry_hash {
      return Err(AUDIT_UNAVAILABLE)
    }
    if !Signer::verify(signer, @utf8.encode(entry.entry_hash), checkpoint.signature) {
      return Err(AUDIT_UNAVAILABLE)
    }
  }
  Ok(())
}

///|
pub impl[H : Hasher, S : Signer] AuditPort for AuditLedger[H, S] with fn is_available(
  self : AuditLedger[H, S],
) -> Bool {
  self.available
}

///|
pub impl[H : Hasher, S : Signer] AuditPort for AuditLedger[H, S] with fn set_available(
  self : AuditLedger[H, S],
  available : Bool,
) -> Unit {
  self.available = available
}

///|
pub impl[H : Hasher, S : Signer] AuditPort for AuditLedger[H, S] with fn append(
  self : AuditLedger[H, S],
  operation_id : String,
  event_type : AuditEventType,
  occurred_at_ms : Int64,
  actor : String,
  payload_json : String,
) -> Result[AuditEntry, ErrorCode] {
  if !self.available {
    return Err(AUDIT_UNAVAILABLE)
  }
  if payload_json.code_units().length() > 4096 || !is_valid_utf16_string(payload_json) {
    return Err(SCHEMA_INVALID)
  }
  let seq = (self.entries.length() + 1).to_int64()
  let prev_hash = if self.entries.length() == 0 {
    "GENESIS"
  } else {
    self.entries[self.entries.length() - 1].entry_hash
  }
  let event_id = "au_" + seq.to_string() + "_" + operation_id
  let hash_input = chain_preimage(
    prev_hash,
    seq,
    event_id,
    operation_id,
    event_type,
    occurred_at_ms,
    actor,
    payload_json,
  )
  let entry_hash = Hasher::digest(self.hasher, @utf8.encode(hash_input))
  let entry : AuditEntry = {
    seq,
    event_id,
    operation_id,
    event_type,
    occurred_at_ms,
    actor,
    payload_json,
    prev_hash,
    entry_hash,
  }
  self.entries.push(entry)
  if seq.to_int() % self.checkpoint_every == 0 {
    let signature = Signer::sign(self.signer, @utf8.encode(entry_hash))
    self.checkpoint_list.push({ seq, entry_hash, signature })
  }
  Ok(entry)
}

///|
pub impl[H : Hasher, S : Signer] AuditPort for AuditLedger[H, S] with fn verify_chain(
  self : AuditLedger[H, S],
) -> Result[Unit, ErrorCode] {
  verify_audit_entries(self.entries, self.checkpoint_list, self.hasher, self.signer)
}

///|
pub impl[H : Hasher, S : Signer] AuditPort for AuditLedger[H, S] with fn entries_for_operation(
  self : AuditLedger[H, S],
  operation_id : String,
) -> Array[AuditEntry] {
  let output : Array[AuditEntry] = []
  for entry in self.entries {
    if entry.operation_id == operation_id {
      output.push(entry)
    }
  }
  output
}

///|
pub impl[H : Hasher, S : Signer] AuditPort for AuditLedger[H, S] with fn last_event_id(
  self : AuditLedger[H, S],
  operation_id : String,
) -> String? {
  let mut result : String? = None
  for entry in self.entries {
    if entry.operation_id == operation_id {
      result = Some(entry.event_id)
    }
  }
  result
}

///|
pub impl[H : Hasher, S : Signer] AuditPort for AuditLedger[H, S] with fn checkpoints(
  self : AuditLedger[H, S],
) -> Array[AuditCheckpoint] {
  let output : Array[AuditCheckpoint] = []
  for checkpoint in self.checkpoint_list {
    output.push(checkpoint)
  }
  output
}
