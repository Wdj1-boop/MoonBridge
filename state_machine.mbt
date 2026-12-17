///| Frozen 15-state write operation machine (design sections 6.1, 6.4, 6.5).

///|
#derive(Eq)
pub(all) enum OperationState {
  INIT
  PREPARING
  PREPARED
  APPROVAL_PENDING
  APPROVED
  COMMITTING
  SUCCEEDED
  FAILED
  COMPENSATING
  COMPENSATED
  COMPENSATION_FAILED
  CANCEL_REQUESTED
  CANCELLED
  UNKNOWN
  MANUAL_REVIEW
}

///|
pub fn all_operation_states() -> Array[OperationState] {
  [
    INIT,
    PREPARING,
    PREPARED,
    APPROVAL_PENDING,
    APPROVED,
    COMMITTING,
    SUCCEEDED,
    FAILED,
    COMPENSATING,
    COMPENSATED,
    COMPENSATION_FAILED,
    CANCEL_REQUESTED,
    CANCELLED,
    UNKNOWN,
    MANUAL_REVIEW,
  ]
}

///|
pub fn OperationState::wire_name(self : OperationState) -> String {
  match self {
    INIT => "INIT"
    PREPARING => "PREPARING"
    PREPARED => "PREPARED"
    APPROVAL_PENDING => "APPROVAL_PENDING"
    APPROVED => "APPROVED"
    COMMITTING => "COMMITTING"
    SUCCEEDED => "SUCCEEDED"
    FAILED => "FAILED"
    COMPENSATING => "COMPENSATING"
    COMPENSATED => "COMPENSATED"
    COMPENSATION_FAILED => "COMPENSATION_FAILED"
    CANCEL_REQUESTED => "CANCEL_REQUESTED"
    CANCELLED => "CANCELLED"
    UNKNOWN => "UNKNOWN"
    MANUAL_REVIEW => "MANUAL_REVIEW"
  }
}

///|
pub fn OperationState::from_wire_name(name : String) -> OperationState? {
  for state in all_operation_states() {
    if state.wire_name() == name {
      return Some(state)
    }
  }
  None
}

///|
pub fn OperationState::is_terminal(self : OperationState) -> Bool {
  match self {
    SUCCEEDED | FAILED | CANCELLED | COMPENSATED | COMPENSATION_FAILED => true
    _ => false
  }
}

///|
pub fn OperationState::is_exceptional_nonterminal(self : OperationState) -> Bool {
  match self {
    UNKNOWN | MANUAL_REVIEW => true
    _ => false
  }
}

///|
pub fn OperationState::is_pre_side_effect(self : OperationState) -> Bool {
  match self {
    INIT | PREPARING | PREPARED | APPROVAL_PENDING | APPROVED => true
    _ => false
  }
}

///|
pub fn OperationState::is_in_flight(self : OperationState) -> Bool {
  match self {
    COMMITTING | UNKNOWN | MANUAL_REVIEW => true
    _ => false
  }
}

///|
pub fn OperationState::can_cancel(self : OperationState) -> Bool {
  !self.is_terminal()
}

///|
/// Frozen transition table. CANCEL_REQUESTED is allowed to return to its
/// saved in-flight resume state; callers must enforce the resumeState guard
/// through transition_operation instead of using this edge directly.
pub fn OperationState::can_transition_to(
  self : OperationState,
  target : OperationState,
) -> Bool {
  match (self, target) {
    (INIT, PREPARING) | (INIT, CANCEL_REQUESTED) => true
    (PREPARING, PREPARED) | (PREPARING, FAILED) | (PREPARING, CANCEL_REQUESTED) => true
    (PREPARED, APPROVAL_PENDING) | (PREPARED, APPROVED) | (PREPARED, CANCEL_REQUESTED) => true
    (APPROVAL_PENDING, APPROVED) | (APPROVAL_PENDING, CANCEL_REQUESTED) => true
    (APPROVED, COMMITTING) | (APPROVED, CANCEL_REQUESTED) => true
    (COMMITTING, SUCCEEDED) | (COMMITTING, FAILED) | (COMMITTING, UNKNOWN) | (COMMITTING, MANUAL_REVIEW) | (COMMITTING, CANCEL_REQUESTED) => true
    (UNKNOWN, SUCCEEDED) | (UNKNOWN, FAILED) | (UNKNOWN, MANUAL_REVIEW) | (UNKNOWN, CANCEL_REQUESTED) => true
    (MANUAL_REVIEW, SUCCEEDED) | (MANUAL_REVIEW, FAILED) | (MANUAL_REVIEW, CANCEL_REQUESTED) => true
    (FAILED, COMPENSATING) => true
    (COMPENSATING, COMPENSATED) | (COMPENSATING, COMPENSATION_FAILED) => true
    (CANCEL_REQUESTED, CANCELLED) | (CANCEL_REQUESTED, COMMITTING) | (CANCEL_REQUESTED, UNKNOWN) | (CANCEL_REQUESTED, MANUAL_REVIEW) => true
    _ => false
  }
}

///|
pub fn legal_transition_count() -> Int {
  let mut count = 0
  for from in all_operation_states() {
    for to in all_operation_states() {
      if from.can_transition_to(to) {
        count = count + 1
      }
    }
  }
  count
}

///|
/// Guarded transition used by all state updates. A bare CANCEL_REQUESTED state
/// is never allowed to claim CANCELLED after side effect was dispatched.
pub fn transition_operation(
  current : OperationState,
  target : OperationState,
  cancel_resume : OperationState?,
) -> Result[OperationState, ErrorCode] {
  if current == CANCEL_REQUESTED {
    match cancel_resume {
      Some(previous) if previous.is_pre_side_effect() && target == CANCELLED => Ok(target)
      Some(previous) if previous.is_in_flight() && target == previous => Ok(target)
      _ => Err(PRECONDITION_FAILED)
    }
  } else if current.can_transition_to(target) {
    Ok(target)
  } else {
    Err(PRECONDITION_FAILED)
  }
}
