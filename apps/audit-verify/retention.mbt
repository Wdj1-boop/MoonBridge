///|
/// Retention evaluation for verified audit archive runs. The policy document is
/// an offline, approved artifact: it fixes the retention window, the approving
/// identity, and optional legal holds. Evaluation is deterministic for a given
/// --now instant and never expires an already purged run, an empty run, a held
/// run, or a run inside the retention window.

///|
struct RetentionDecision {
  run : RunInfo
  decision : String
  reason : String
  hold_id : String?
  hold_reason : String?
}

///|
struct RetentionPlan {
  cutoff_ms : Int64
  decisions : Array[RetentionDecision]
  expire_count : Int
  retain_count : Int
}

///|
fn hold_matches(hold : HoldInfo, run : RunInfo) -> Bool {
  if hold.all {
    return true
  }
  if hold.run_ids.contains(run.run_id) {
    return true
  }
  let has_window = hold.from_ms is Some(_) || hold.to_ms is Some(_)
  if !has_window {
    return false
  }
  match run.finished_ms {
    None => false
    Some(finished) => {
      let after = match hold.from_ms {
        Some(from) => finished >= from
        None => true
      }
      let before = match hold.to_ms {
        Some(to) => finished <= to
        None => true
      }
      after && before
    }
  }
}

///|
fn evaluate_retention(
  manifest : ArchiveManifest,
  outcome : VerifyOutcome,
  policy : RetentionPolicy,
  now_ms : Int64,
) -> RetentionPlan {
  let cutoff_ms = now_ms - policy.retention_days * 86400000L
  let decisions : Array[RetentionDecision] = []
  let mut expire_count = 0
  let mut retain_count = 0
  for run in manifest.runs {
    if run.status != "SUCCEEDED" {
      continue
    }
    if outcome.purged.get(run.run_id) is Some(_) {
      decisions.push({
        run,
        decision: "PURGED",
        reason: "ALREADY_PURGED",
        hold_id: None,
        hold_reason: None,
      })
      continue
    }
    if run.item_count == 0L {
      decisions.push({
        run,
        decision: "RETAIN",
        reason: "EMPTY_RUN",
        hold_id: None,
        hold_reason: None,
      })
      retain_count = retain_count + 1
      continue
    }
    let mut matched : HoldInfo? = None
    for hold in policy.holds {
      if matched is None && hold_matches(hold, run) {
        matched = Some(hold)
      }
    }
    match matched {
      Some(hold) => {
        decisions.push({
          run,
          decision: "RETAIN",
          reason: "LEGAL_HOLD",
          hold_id: Some(hold.id),
          hold_reason: Some(hold.reason),
        })
        retain_count = retain_count + 1
      }
      None => match run.finished_ms {
        Some(finished) =>
          if finished < cutoff_ms {
            decisions.push({
              run,
              decision: "EXPIRE",
              reason: "RETENTION_EXPIRED",
              hold_id: None,
              hold_reason: None,
            })
            expire_count = expire_count + 1
          } else {
            decisions.push({
              run,
              decision: "RETAIN",
              reason: "RETENTION_WINDOW",
              hold_id: None,
              hold_reason: None,
            })
            retain_count = retain_count + 1
          }
        None => {
          decisions.push({
            run,
            decision: "RETAIN",
            reason: "INCOMPLETE_METADATA",
            hold_id: None,
            hold_reason: None,
          })
          retain_count = retain_count + 1
        }
      }
    }
  }
  { cutoff_ms, decisions, expire_count, retain_count }
}
