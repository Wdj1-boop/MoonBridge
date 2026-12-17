///| Deterministic transactional-outbox consumer projection. It persists only
/// sequence watermarks and seen event IDs; it never invokes a business Adapter.

///|
pub struct EventInbox {
  mut next_sequence : Int64
  seen_ids : Map[String, Bool]
  buffered : Map[Int64, OutboxEvent]
  applied : Array[String]
}

///|
pub fn EventInbox::new() -> EventInbox {
  {
    next_sequence: 1L,
    seen_ids: Map([]),
    buffered: Map([]),
    applied: [],
  }
}

///|
pub fn EventInbox::next_expected_sequence(self : EventInbox) -> Int64 {
  self.next_sequence
}

///|
pub fn EventInbox::applied_event_types(self : EventInbox) -> Array[String] {
  let output : Array[String] = []
  for event_type in self.applied {
    output.push(event_type)
  }
  output
}

///|
/// Accepts duplicate and out-of-order events. Duplicate IDs are ignored,
/// events are applied in ascending sequence order, and a conflicting event
/// payload for an already buffered sequence fails closed.
pub fn EventInbox::consume(self : EventInbox, event : OutboxEvent) -> Result[Array[String], ErrorCode] {
  if event.sequence < 1L || event.event_id.is_empty() {
    return Err(SCHEMA_INVALID)
  }
  if self.seen_ids.get_or_default(event.event_id, false) {
    return Ok([])
  }
  if event.sequence < self.next_sequence {
    self.seen_ids[event.event_id] = true
    return Ok([])
  }
  match self.buffered.get(event.sequence) {
    Some(existing) =>
      if existing.event_id == event.event_id {
        return Ok([])
      } else {
        return Err(PRECONDITION_FAILED)
      }
    None => self.buffered[event.sequence] = event
  }
  let newly_applied : Array[String] = []
  let mut drain = true
  while drain {
    match self.buffered.get(self.next_sequence) {
      Some(next_event) => {
        self.buffered.remove(self.next_sequence)
        if !self.seen_ids.get_or_default(next_event.event_id, false) {
          self.seen_ids[next_event.event_id] = true
          self.applied.push(next_event.event_type)
          newly_applied.push(next_event.event_type)
        }
        self.next_sequence = self.next_sequence + 1L
      }
      None => drain = false
    }
  }
  Ok(newly_applied)
}
