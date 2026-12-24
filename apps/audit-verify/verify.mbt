///|
/// Offline verification of exported audit archive artifacts. The verifier
/// rebuilds the archive manifest's sequence chain from archive files and purge
/// receipts only: it needs no database connection and fails closed on any
/// missing file, digest mismatch, malformed event line, duplicate sequence, or
/// uncovered sequence gap.

///|
struct VerifyOutcome {
  errors : Array[String]
  succeeded_runs : Int
  failed_runs : Int
  running_runs : Int
  active_artifacts : Int
  purged_artifacts : Int
  empty_runs : Int
  events_active : Int64
  events_purged : Int64
  pending_final : Int64
  last_seq : Int64
  receipts : Int
  seqs_by_run : Map[String, Array[Int64]]
  purged : Map[String, Bool]
  receipt_details : Array[PurgeReceipt]
}

///|
fn outcome_ok(outcome : VerifyOutcome) -> Bool {
  outcome.errors.length() == 0
}

///|
fn intervals_from_seqs(seqs : Array[Int64]) -> Array[(Int64, Int64)] {
  let intervals : Array[(Int64, Int64)] = []
  for seq in seqs {
    if intervals.length() > 0 {
      let (start, end) = intervals[intervals.length() - 1]
      if end + 1L == seq {
        intervals[intervals.length() - 1] = (start, seq)
      } else {
        intervals.push((seq, seq))
      }
    } else {
      intervals.push((seq, seq))
    }
  }
  intervals
}

///|
fn intervals_contain(intervals : Array[(Int64, Int64)], value : Int64) -> Bool {
  let mut low = 0
  let mut high = intervals.length()
  while low < high {
    let middle = (low + high) / 2
    let (start, end) = intervals[middle]
    if value < start {
      high = middle
    } else if value > end {
      low = middle + 1
    } else {
      return true
    }
  }
  false
}

///|
/// Merge sorted, disjoint interval lists. Returns the first duplicated sequence
/// number when the addition overlaps an already archived range.
fn merge_intervals(
  existing : Array[(Int64, Int64)],
  additions : Array[(Int64, Int64)],
) -> Result[Array[(Int64, Int64)], Int64] {
  let merged : Array[(Int64, Int64)] = []
  let mut left = 0
  let mut right = 0
  while left < existing.length() || right < additions.length() {
    let take_existing = if right >= additions.length() {
      true
    } else if left >= existing.length() {
      false
    } else {
      existing[left].0 <= additions[right].0
    }
    let next = if take_existing {
      let value = existing[left]
      left = left + 1
      value
    } else {
      let value = additions[right]
      right = right + 1
      value
    }
    if merged.length() > 0 {
      let (start, end) = merged[merged.length() - 1]
      let (next_start, next_end) = next
      if next_start <= end {
        return Err(next_start)
      }
      if next_start == end + 1L {
        let new_end = if next_end > end { next_end } else { end }
        merged[merged.length() - 1] = (start, new_end)
      } else {
        merged.push(next)
      }
    } else {
      merged.push(next)
    }
  }
  Ok(merged)
}

///|
fn parse_event_line(
  line : StringView,
  path : String,
) -> (Int64, String) raise AuditError {
  let parsed = parse_json_document(line.to_owned(), path)
  let map = as_object(parsed, path)
  reject_unknown(
    map,
    ["seq", "eid", "at", "actor", "ref", "action", "details"],
    path,
  )
  let seq = as_int(field(map, "seq", path), path + ".seq")
  if seq < 1L {
    raise ArchiveRejected(path + ".seq must be positive")
  }
  let eid = as_string(field(map, "eid", path), path + ".eid")
  if eid.length() == 0 || eid.length() > 128 {
    raise ArchiveRejected(path + ".eid must be a non-empty identifier")
  }
  let at = as_string(field(map, "at", path), path + ".at")
  ignore(parse_time(at, path + ".at"))
  let actor = as_string(field(map, "actor", path), path + ".actor")
  ignore(actor)
  let reference = as_string(field(map, "ref", path), path + ".ref")
  ignore(reference)
  let action = as_string(field(map, "action", path), path + ".action")
  if action.trim().length() == 0 {
    raise ArchiveRejected(path + ".action must not be empty")
  }
  ignore(field(map, "details", path))
  (seq, eid)
}

///|
fn verify_artifact(
  run : RunInfo,
  bytes : Bytes,
  eid_seen : Map[String, Bool],
  errors : Array[String],
) -> Array[Int64]? {
  let artifact = run.artifact
  let text = try {
    @utf8.decode(bytes[:], ignore_bom=false)
  } catch {
    _ => {
      errors.push("artifact is not valid UTF-8: " + artifact)
      return None
    }
  }
  if !text.has_suffix("\n") {
    errors.push("artifact does not end with a newline: " + artifact)
    return None
  }
  let lines = text.split("\n").collect()
  if lines.length().to_int64() != run.item_count + 1L {
    errors.push("artifact line count does not match itemCount: " + artifact)
    return None
  }
  let seqs : Array[Int64] = []
  let mut previous = 0L
  let mut failed = false
  let total = lines.length() - 1
  for index in 0..<total {
    let line = lines[index]
    if line.length() == 0 {
      errors.push("artifact contains a blank line: " + artifact)
      failed = true
      break
    }
    let path = artifact + ":" + (index + 1).to_string()
    match (try parse_event_line(line, path) catch {
      ArchiveRejected(message) => {
        errors.push(message)
        failed = true
        break
      }
    }) {
      (seq, eid) => {
        if seq <= previous {
          errors.push(path + ".seq is not strictly increasing")
          failed = true
          break
        }
        if eid_seen.get(eid) is Some(_) {
          errors.push(path + ".eid is duplicated across archived runs")
        } else {
          eid_seen[eid] = true
        }
        if index == 0 {
          match run.first_seq {
            Some(first) =>
              if seq != first {
                errors.push("artifact first sequence does not match firstSeq: " + artifact)
              }
            None => ()
          }
        }
        match run.last_seq {
          Some(bound) =>
            if seq > bound {
              errors.push("artifact sequence exceeds lastSeq: " + artifact)
            }
          None => ()
        }
        previous = seq
        seqs.push(seq)
      }
    }
  }
  if failed {
    None
  } else {
    Some(seqs)
  }
}

///|
fn verify_archive(
  manifest : ArchiveManifest,
  artifacts : Map[String, Bytes],
  receipts : Array[PurgeReceipt],
  pre_errors : Array[String],
) -> VerifyOutcome {
  let errors : Array[String] = []
  for item in pre_errors {
    errors.push(item)
  }
  let seqs_by_run : Map[String, Array[Int64]] = Map([])
  let purged : Map[String, Bool] = Map([])
  let receipt_by_run : Map[String, PurgeReceipt] = Map([])
  let matched_receipt : Map[String, Bool] = Map([])
  let eid_seen : Map[String, Bool] = Map([])
  let mut succeeded = 0
  let mut failed = 0
  let mut running = 0
  let mut active_artifacts = 0
  let mut purged_artifacts = 0
  let mut empty_runs = 0
  let mut events_active = 0L
  let mut events_purged = 0L
  let mut chain_possible = true
  for receipt in receipts {
    if receipt_by_run.get(receipt.run_id) is Some(_) {
      errors.push("duplicate purge receipt for run " + receipt.run_id)
    } else {
      receipt_by_run[receipt.run_id] = receipt
    }
  }
  for run in manifest.runs {
    match run.status {
      "SUCCEEDED" => {
        succeeded = succeeded + 1
        match receipt_by_run.get(run.run_id) {
          Some(receipt) => {
            matched_receipt[run.run_id] = true
            purged[run.run_id] = true
            seqs_by_run[run.run_id] = receipt.seqs
            purged_artifacts = purged_artifacts + 1
            events_purged = events_purged + receipt.item_count
            if receipt.approved_at_ms > receipt.deleted_at_ms {
              errors.push("purge receipt approval postdates deletion: " + run.run_id)
            }
            if receipt.artifact != run.artifact ||
              receipt.digest != run.digest ||
              receipt.item_count != run.item_count {
              errors.push("purge receipt does not match manifest run: " + run.run_id)
            } else {
              match run.first_seq {
                Some(first) =>
                  if receipt.seqs[0] != first {
                    errors.push("purge receipt first sequence does not match manifest run: " + run.run_id)
                  }
                None => ()
              }
            }
            if run.artifact != "" && artifacts.get(run.artifact) is Some(_) {
              errors.push("purged artifact is still present: " + run.artifact)
            }
          }
          None => {
            if run.item_count == 0L {
              empty_runs = empty_runs + 1
              seqs_by_run[run.run_id] = []
            } else {
              active_artifacts = active_artifacts + 1
              events_active = events_active + run.item_count
              match artifacts.get(run.artifact) {
                None => {
                  errors.push("artifact is missing: " + run.artifact)
                  seqs_by_run[run.run_id] = []
                  chain_possible = false
                }
                Some(bytes) => {
                  let actual = sha256_hex(bytes[:])
                  if actual != run.digest {
                    errors.push("artifact digest mismatch: " + run.artifact)
                  }
                  match verify_artifact(run, bytes, eid_seen, errors) {
                    Some(seqs) => seqs_by_run[run.run_id] = seqs
                    None => {
                      seqs_by_run[run.run_id] = []
                      chain_possible = false
                    }
                  }
                }
              }
            }
          }
        }
      }
      "FAILED" => failed = failed + 1
      "RUNNING" => running = running + 1
      _ => ()
    }
  }
  for run_id, _ in receipt_by_run {
    if matched_receipt.get(run_id) is None {
      errors.push("purge receipt does not match a SUCCEEDED run: " + run_id)
    }
  }
  let ordered : Array[RunInfo] = []
  for run in manifest.runs {
    if run.status == "SUCCEEDED" {
      ordered.push(run)
    }
  }
  ordered.sort_by((left, right) => {
    if left.started_ms == right.started_ms {
      left.run_id.compare(right.run_id)
    } else {
      left.started_ms.compare(right.started_ms)
    }
  })
  let mut pending_final = 0L
  let mut last_seq_total = 0L
  if ordered.length() > 0 {
    let last_run = ordered[ordered.length() - 1]
    pending_final = last_run.pending.length().to_int64()
    match last_run.last_seq {
      Some(value) => last_seq_total = value
      None => ()
    }
  }
  if chain_possible {
    let mut intervals : Array[(Int64, Int64)] = []
    let mut archived_total = 0L
    for run in ordered {
      match run.last_seq {
        None => ()
        Some(bound) => {
          let seqs = match seqs_by_run.get(run.run_id) {
            Some(value) => value
            None => []
          }
          for seq in seqs {
            if seq > bound {
              errors.push("archived sequence exceeds run lastSeq: " + run.run_id)
              chain_possible = false
              break
            }
          }
          if !chain_possible {
            break
          }
          match merge_intervals(intervals, intervals_from_seqs(seqs)) {
            Ok(merged) => intervals = merged
            Err(overlap) => {
              errors.push("duplicate archived sequence " + overlap.to_string() + " in run " + run.run_id)
              chain_possible = false
              break
            }
          }
          for pending in run.pending {
            if intervals_contain(intervals, pending) {
              errors.push("pending sequence is already archived: " + pending.to_string() + " in run " + run.run_id)
              chain_possible = false
              break
            }
          }
          if !chain_possible {
            break
          }
          archived_total = archived_total + seqs.length().to_int64()
          if archived_total + run.pending.length().to_int64() != bound {
            errors.push("sequence coverage mismatch in run " + run.run_id)
            chain_possible = false
            break
          }
        }
      }
    }
  }
  {
    errors,
    succeeded_runs: succeeded,
    failed_runs: failed,
    running_runs: running,
    active_artifacts,
    purged_artifacts,
    empty_runs,
    events_active,
    events_purged,
    pending_final,
    last_seq: last_seq_total,
    receipts: receipts.length(),
    seqs_by_run,
    purged,
    receipt_details: receipts,
  }
}
