///|
fn digits(v : String) -> Bool {
  if v.is_empty() {
    return false
  }
  for c in v {
    if c < '0' || c > '9' {
      return false
    }
  }
  true
}

///|
fn valid_month(v : String) -> Bool {
  guard v.length() == 7 && v[4] == 45 else { return false }
  let year = v[:4].to_owned()
  let m = v[5:].to_owned()
  digits(year) &&
  year >= "2000" &&
  year <= "2099" &&
  digits(m) &&
  m >= "01" &&
  m <= "12"
}

///|
fn id_field(j : Json, key : String) -> String raise {
  let value = required(j, key)
  for c in value {
    check(
      (c >= '0' && c <= '9') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= 'a' && c <= 'z') ||
      c == '_' ||
      c == '-' ||
      c == '.',
      422,
      "INVALID_ID",
    )
  }
  value
}

///|
fn metric_codes(spec : Json) -> Array[String] {
  arr(get(spec, "metrics")).map(m => s(m, "code"))
}

///|
fn metric_allowed(a : Json, capability : String, metric : String) -> Bool {
  !permission_string_list_contains(
    get(a, "denied"),
    capability + "#" + metric,
  )
}

///|
fn compile_plan(a : Json, b : Json) -> Json raise {
  exact(b, ["capability", "input"])
  let code = required(b, "capability")
  need(a, permission_scope(code))
  let d = definition(code, department=s(a, "department"))
  let spec = get(d, "spec")
  check(["query", "registered"].contains(s(spec, "type")), 422, "NOT_QUERY")
  let input = get(b, "input")
  let field = s(spec, "subject")
  exact(input, [field, "month", "metrics"])
  let target = if field == "interfaceId" && get(input, field) == @json.null { "" } else { id_field(input, field) }
  let month = s(input, "month")
  let requested = strings(get(input, "metrics"))
  let available = metric_codes(spec)
  check(requested.length() <= 12, 422, "TOO_MANY_METRICS")
  let unique : Array[String] = []
  for m in requested {
    check(!unique.contains(m), 422, "DUPLICATE_METRIC")
    check(metric_allowed(a, code, m), 403, "METRIC_DENIED")
    unique.push(m)
  }
  let issue = if field == "interfaceId" && month.is_empty() && requested.is_empty() && target.is_empty() {
    ""
  } else if !valid_month(month) || requested.is_empty() {
    "NEEDS_INPUT"
  } else if !flag(spec, "period") {
    "UNSUPPORTED_FILTER"
  } else if requested.iter().any(m => !available.contains(m)) {
    "UNSUPPORTED_METRIC"
  } else {
    ""
  }
  let state = match issue {
    "" => "READY"
    "NEEDS_INPUT" => "NEEDS_INPUT"
    _ => "BLOCKED"
  }
  let coverage : Json = {
    "subject": target,
    "month": month,
    "metrics": requested,
    "timeZone": "Asia/Shanghai",
    "issue": issue,
  }
  let plan = create_resource(
    a,
    d,
    "plans",
    state,
    target,
    { "input": input },
    result=coverage,
  )
  join(public_resource(plan), {
    "planId": s(plan, "id"),
    "executable": state == "READY",
    "issue": issue,
  })
}

///|
fn authorized(r : Json) -> Json raise {
  let a = actor("id", s(r, "binding"))
  if s(r, "scope") == "agent.entitlement" {
    check(!assigned_agent_ids(a).is_empty(), 403, "NOT_AUTHORIZED")
  } else {
    need(a, s(r, "scope"))
  }
  check(
    (n(a, "epoch") == n(r, "epoch") || (s(r, "scope") == "agent.entitlement" && !assigned_agent_ids(a).is_empty())) &&
    s(a, "department") == s(r, "department") &&
    !flag(r, "expired"),
    409,
    "AUTH_OR_EXPIRY_CHANGED",
  )
  check(
    n(definition(s(r, "capability"), department=s(r, "department")), "version") ==
    n(r, "version"),
    409,
    "VERSION_CHANGED",
  )
  a
}

///|
fn run_plan(a : Json, b : Json) -> Json raise {
  exact(b, ["planId"])
  let p = row(required(b, "planId"))
  check(s(p, "binding") == s(a, "id"), 403, "NOT_AUTHORIZED")
  check(
    s(p, "kind") == "plans" && s(p, "state") == "READY",
    422,
    "PLAN_NOT_EXECUTABLE",
  )
  ignore(authorized(p))
  let run = create_resource(
    a,
    definition(s(p, "capability"), department=s(p, "department")),
    "runs",
    "QUEUED",
    s(p, "target"),
    join(get(p, "data"), b),
  )
  let consumed = db(
    "update bridge.resources p set state='CONSUMED',rev=rev+1,updated=clock_timestamp() where id=($1::jsonb->>'id')::uuid and state='READY' returning to_jsonb(p)",
    args={ "id": s(p, "id") },
  )
  check(consumed != @json.null, 409, "PLAN_ALREADY_USED")
  join(public_resource(run), { "runId": s(run, "id") })
}

///|
fn planning_scope(a : Json) -> String raise {
  let scopes = strings(get(a, "person_scopes")).filter(scope => allowed(a, scope))
  if scopes.is_empty() {
    check(!assigned_agent_ids(a).is_empty(), 403, "NOT_AUTHORIZED")
    return "agent.entitlement"
  }
  scopes[0]
}

///|
fn preview(
  a : Json,
  b : Json,
  parent~ : String = "",
  expected~ : Int32 = 0,
) -> Json raise {
  exact(b, ["capability", "input"])
  let code = required(b, "capability")
  if code != "crm.customer_note_update" {
    check(parent == "" && expected == 0, 422, "UNSUPPORTED_WRITE")
    let interface = db(
      "select to_jsonb(i) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.action='write' and i.status='active' and s.status='active'",
      args={ "id": code },
    )
    check(interface != @json.null, 422, "UNSUPPORTED_WRITE")
    let operation = create_generic_write_operation(a, code, get(b, "input"))
    return join(public_resource(operation), {
      "operationId": s(operation, "id"),
    })
  }
  need(a, code)
  enforce_control(settings(), "dryrun", code)
  let d = definition(code, department=s(a, "department"))
  let input = get(b, "input")
  exact(input, ["customerId", "note"])
  let target = id_field(input, "customerId")
  if parent == "" {
    ignore(required(input, "note", limit=500))
  }
  let manual = !write_contract_verified()
  let job = create_resource(
    a,
    d,
    if manual {
      "tickets"
    } else {
      "jobs"
    },
    if manual {
      "MANUAL_REQUIRED"
    } else {
      "QUEUED"
    },
    target,
    { "input": input, "expected": expected, "parent": parent },
  )
  join(public_resource(job), { "jobId": s(job, "id") })
}

///|
fn preview_digest(r : Json, intent : Json, preview : Json) -> String raise {
  hash({
    "installation": s(settings(), "installation"),
    "binding": s(r, "binding"),
    "department": s(r, "department"),
    "owner": s(r, "owner_name"),
    "epoch": n(r, "epoch"),
    "version": n(r, "version"),
    "capability": s(r, "capability"),
    "target": s(r, "target"),
    "expires": s(r, "expires"),
    "intent": intent,
    "preview": select_fields(preview, ["before", "after", "risk"]),
  })
}

///|
fn verify_saved_preview(r : Json) -> Unit raise {
  check(
    s(r, "digest") == preview_digest(r, get(r, "data"), get(r, "result")),
    409,
    "PREVIEW_CHANGED",
  )
}

///|
fn proof(a : Json, r : Json, b : Json) -> Unit raise {
  verify_saved_preview(r)
  console_only(a)
  check(
    s(r, "digest") != "" && s(b, "expectedDigest") == s(r, "digest"),
    409,
    "DIGEST_CHANGED",
  )
}

///|
fn validate_commit(r : Json) -> Unit raise {
  verify_saved_preview(r)
  let a = authorized(r)
  let cfg = settings()
  enforce_control(cfg, "commit", s(r, "capability"))
  let data = get(r, "data")
  if !s(data, "interfaceId").is_empty() {
    console_only(a)
    check(n(cfg, "revision") == n(data, "policy"), 409, "POLICY_CHANGED")
    let row = db(
      "select to_jsonb(i)||jsonb_build_object('base_url',s.base_url,'auth_type',s.auth_type) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active'",
      args={ "id": s(r, "capability") },
    )
    check(row != @json.null && s(row, "action") == "write", 409, "INTERFACE_UNAVAILABLE")
    check(interface_write_snapshot_matches(data, row), 409, "INTERFACE_CHANGED")
  } else {
    check(
      write_contract_verified(),
      409,
      "WRITE_PAUSED",
    )
    check(
      n(cfg, "revision") == n(data, "policy") &&
      env("MB_ERP_ID") == s(data, "erp"),
      409,
      "POLICY_CHANGED",
    )
  }
  let approvals = arr(
    db(
      "select jsonb_agg(to_jsonb(p)) from bridge.approvals p where resource=($1::jsonb->>'id')::uuid and decision='APPROVE'",
      args={ "id": s(r, "id") },
    ),
  )
  let high = s(get(r, "result"), "risk") == "R3"
  check(!high || env("MB_MODE") == "test", 403, "R3_DISABLED")
  check(
    approvals.length() == (if high { 2 } else { 1 }),
    409,
    "APPROVAL_INVALID",
  )
  for approval in approvals {
    check(
      s(approval, "digest") == s(r, "digest") &&
      s(approval, "reviewer") != s(r, "owner_name"),
      409,
      "APPROVAL_INVALID",
    )
    let reviewer = actor("id", s(approval, "binding"))
    need(reviewer, "approve")
    check(
      n(reviewer, "epoch") == n(approval, "epoch") &&
      s(reviewer, "department") == s(r, "department"),
      409,
      "APPROVER_CHANGED",
    )
  }
}

///|
fn operate(a : Json, r : Json, action : String, b : Json) -> Json raise {
  console_only(a)
  let who = s(a, "subject")
  let state = s(r, "state")
  let v = get(r, "result")
  let id = s(r, "id")
  let mine = who == s(r, "owner_name") && allowed(a, s(r, "scope"))
  check(s(a, "department") == s(r, "department"), 403, "OUT_OF_SCOPE")
  if ["cancel", "reconcile", "compensations", "claim", "retry"].contains(action) {
    exact(b, [])
  }
  if action == "retry" {
    return retry_run(a, r)
  }
  if action == "cancel" {
    check(
      mine &&
      ["PREVIEWED", "PENDING_APPROVAL", "APPROVED", "QUEUED", "RUNNING"].contains(
        state,
      ),
      409,
      "CANNOT_CANCEL",
    )
    return public_resource(change(r, "CANCELLED", v, who))
  }
  let ticket = s(r, "kind") == "tickets"
  check(
    s(r, "kind") == "operations" ||
    (ticket && ["proposals", "reviews", "claim"].contains(action)),
    409,
    "NOT_OPERATION",
  )
  if action == "claim" {
    need(a, "resolve")
    check(
      state == "MANUAL_REQUIRED" && s(v, "assignee") == "",
      409,
      "ALREADY_ASSIGNED",
    )
    return public_resource(change(r, state, join(v, { "assignee": who }), who))
  }
  if action == "reconcile" {
    need(a, "resolve")
    check(["UNKNOWN", "MANUAL_REQUIRED"].contains(state), 409, "NOT_UNCERTAIN")
    return public_resource(change(r, "UNKNOWN", v, who))
  }
  if action == "compensations" {
    check(
      mine && state == "SUCCEEDED" && n(v, "version") > 0,
      409,
      "COMPENSATION_CONFLICT",
    )
    return preview(
      a,
      {
        "capability": s(r, "capability"),
        "input": {
          "customerId": s(r, "target"),
          "note": s(get(v, "before"), "note"),
        },
      },
      parent=id,
      expected=n(v, "version"),
    )
  }
  if action == "proposals" || action == "reviews" {
    need(a, "resolve")
    check(state == "MANUAL_REQUIRED", 409, "NOT_MANUAL")
    if action == "proposals" {
      check(
        s(v, "assignee") == "" || s(v, "assignee") == who,
        403,
        "ASSIGNEE_REQUIRED",
      )
      let outcome = required(b, "outcome")
      check(
        ["SUCCEEDED", "NOT_EXECUTED"].contains(outcome),
        422,
        "INVALID_OUTCOME",
      )
      let external_ref = required(b, "externalRef")
      return public_resource(
        change(
          r,
          state,
          join(v, {
            "proposal": { "by": who, "ref": external_ref, "outcome": outcome },
          }),
          who,
        ),
      )
    }
    let proposal = get(v, "proposal")
    check(
      s(proposal, "by") != "" &&
      s(proposal, "by") != who &&
      required(b, "externalRef") == s(proposal, "ref"),
      403,
      "INDEPENDENT_REVIEW_REQUIRED",
    )
    let final_state = if ticket && s(proposal, "outcome") == "SUCCEEDED" {
      "MANUALLY_COMPLETED"
    } else {
      s(proposal, "outcome")
    }
    return public_resource(
      change(
        r,
        final_state,
        join(v, { "reviewedBy": who, "manual": true }),
        who,
      ),
    )
  }
  proof(a, r, b)
  ignore(authorized(r))
  if action == "decisions" {
    exact(b, ["decision", "reason", "expectedDigest"])
    need(a, "approve")
    check(who != s(r, "owner_name"), 403, "NO_SELF_APPROVAL")
    check(state == "PENDING_APPROVAL", 409, "NOT_PENDING")
    let decision = required(b, "decision")
    check(
      decision == "APPROVE" || decision == "REJECT",
      422,
      "INVALID_DECISION",
    )
    let reason = required(b, "reason", limit=500)
    ignore(
      db(
        "insert into bridge.approvals(resource,reviewer,binding,epoch,digest,decision,reason) select (x->>'id')::uuid,x->>'who',(x->>'binding')::uuid,(x->>'epoch')::int,x->>'digest',x->>'decision',x->>'reason' from (select $1::jsonb x)t",
        args={
          "id": id,
          "who": who,
          "binding": s(a, "id"),
          "epoch": n(a, "epoch"),
          "digest": s(r, "digest"),
          "decision": decision,
          "reason": reason,
        },
      ),
    )
    let count = n(v, "approvals") + 1
    let next = if decision == "REJECT" {
      "REJECTED"
    } else if s(v, "risk") == "R3" && count < 2 {
      "PENDING_APPROVAL"
    } else {
      "APPROVED"
    }
    return public_resource(
      change(
        r,
        next,
        join(v, { "reviewer": who, "reason": reason, "approvals": count }),
        who,
      ),
    )
  }
  exact(b, ["expectedDigest"])
  check(mine, 403, "ORIGINAL_ACTOR_ONLY")
  if action == "submit" && state == "PREVIEWED" {
    return public_resource(change(r, "PENDING_APPROVAL", v, who))
  }
  check(action == "commit" && state == "APPROVED", 409, "STATE_CONFLICT")
  validate_commit(r)
  if !s(get(r, "data"), "interfaceId").is_empty() {
    let key = hash({ "department": s(r, "department"), "target": s(r, "target") })
    ignore(
      db(
        "select to_jsonb(1) from pg_advisory_xact_lock(hashtextextended($1::jsonb->>'key', 11))",
        args={ "key": key },
      ),
    )
    check(!generic_operation_busy(s(r, "department"), s(r, "target"), id), 409, "TARGET_BUSY")
  }
  public_resource(change(r, "QUEUED", v, who))
}

///|
fn validate_spec(spec : Json) -> Unit raise {
  match @catalog.validate_definition_spec(spec) {
    Some(code) => check(false, 422, code)
    None => ()
  }
}

///|
fn publish(a : Json, b : Json) -> Json raise {
  console_only(a)
  need(a, "catalog")
  let code = id_field(b, "code")
  let who = s(a, "subject")
  let action = required(b, "action")
  check(code != "crm.customer_note_update", 403, "WRITE_CONTRACT_LOCKED")
  ignore(
    db(
      "select to_jsonb(1) from pg_advisory_xact_lock(hashtextextended($1::jsonb->>'code',1))",
      args=b,
    ),
  )
  if action == "draft" {
    let spec = get(b, "spec")
    validate_spec(spec)
    let draft = db(
      "insert into bridge.definitions as d(code,version,spec,status,author) select x->>'code',coalesce((select max(version) from bridge.definitions where code=x->>'code'),0)+1,x->'spec','DRAFT',x->>'who' from(select $1::jsonb x)t returning to_jsonb(d)",
      args=join(b, { "who": who }),
    )
    let compat = definition_compat(code, spec)
    let impact = contract_impact(code)
    event(
      who,
      code,
      action,
      details=definition_change_details(draft, compat, impact),
    )
    return join(draft, { "compatibility": compat, "impact": impact })
  }
  let v = db(
    "select to_jsonb(d) from bridge.definitions d where code=$1::jsonb->>'code' and version=($1::jsonb->>'version')::int for update",
    args=b,
  )
  if action == "rollback" {
    need(a, "publish")
    check(v != @json.null, 404, "NOT_FOUND")
    let current = db(
      "select to_jsonb(d) from bridge.definitions d where code=$1::jsonb->>'code' and status='PUBLISHED' for update",
      args=b,
    )
    let currentVersion = if current == @json.null {
      0
    } else {
      n(current, "version")
    }
    check(
      definition_rollback_allowed(
        currentVersion,
        n(v, "version"),
        s(v, "status"),
      ),
      409,
      "REVIEW_OR_STATE_REQUIRED",
    )
    validate_spec(get(v, "spec"))
    let compat = definition_compat(code, get(v, "spec"))
    let impact = contract_impact(code)
    ignore(
      db(
        "update bridge.definitions set status='RETIRED',canary='{}'::jsonb where code=$1::jsonb->>'code' and status in ('PUBLISHED','CANARY') and version<>($1::jsonb->>'version')::int",
        args=b,
      ),
    )
    let out = db(
      "update bridge.definitions d set status='PUBLISHED',canary='{}'::jsonb from (select $1::jsonb x)t where code=x->>'code' and version=(x->>'version')::int returning to_jsonb(d)",
      args=b,
    )
    event(who, code, action, details=join(
      definition_change_details(out, compat, impact),
      { "fromVersion": currentVersion },
    ))
    return join(out, {
      "compatibility": compat,
      "impact": impact,
      "rolledBackFrom": currentVersion,
    })
  }
  let compat = if s(v, "status") == "" {
    @json.null
  } else if ["validate", "publish", "canary", "promote", "cancel"].contains(
    action,
  ) {
    definition_compat(code, get(v, "spec"))
  } else {
    @json.null
  }
  let impact = if compat == @json.null {
    @json.null
  } else {
    contract_impact(code)
  }
  let canaryDepartments = if action == "canary" {
    need(a, "publish")
    definition_canary_departments(b)
  } else {
    @json.null
  }
  if action == "promote" || action == "cancel" {
    need(a, "publish")
  }
  if action == "canary" {
    let active = db(
      "select to_jsonb(d) from bridge.definitions d where d.code=$1::jsonb->>'code' and d.status='CANARY' and d.version<>($1::jsonb->>'version')::int for update",
      args=b,
    )
    check(active == @json.null, 409, "CANARY_ACTIVE")
  }
  let state = match (s(v, "status"), action) {
    ("DRAFT", "validate") => {
      validate_spec(get(v, "spec"))
      "VALIDATED"
    }
    ("VALIDATED", "review") if s(v, "author") != who => "REVIEWED"
    ("REVIEWED", "publish") => {
      need(a, "publish")
      ignore(
        db(
          "update bridge.definitions set status='RETIRED',canary='{}'::jsonb where code=$1::jsonb->>'code' and status in ('PUBLISHED','CANARY') and version<>($1::jsonb->>'version')::int",
          args=b,
        ),
      )
      "PUBLISHED"
    }
    ("REVIEWED", "canary") => "CANARY"
    ("CANARY", "promote") => {
      ignore(
        db(
          "update bridge.definitions set status='RETIRED',canary='{}'::jsonb where code=$1::jsonb->>'code' and status in ('PUBLISHED','CANARY') and version<>($1::jsonb->>'version')::int",
          args=b,
        ),
      )
      "PUBLISHED"
    }
    ("CANARY", "cancel") => "RETIRED"
    ("PUBLISHED", "suspend") => {
      need(a, "publish")
      ignore(
        db(
          "update bridge.definitions set status='RETIRED',canary='{}'::jsonb where code=$1::jsonb->>'code' and status='CANARY' and version<>($1::jsonb->>'version')::int",
          args=b,
        ),
      )
      "SUSPENDED"
    }
    _ => raise Reject(409, "REVIEW_OR_STATE_REQUIRED")
  }
  let nextCanary : Json = if state == "CANARY" {
    { "departments": canaryDepartments }
  } else {
    Json::empty_object()
  }
  let out = db(
    "update bridge.definitions d set status=x->>'status',canary=case when x->>'status'='CANARY' then x->'canary' else '{}'::jsonb end,reviewer=case when x->>'status'='REVIEWED' then x->>'who' else reviewer end from (select $1::jsonb x)t where code=x->>'code' and version=(x->>'version')::int returning to_jsonb(d)",
    args=join(b, { "who": who, "status": state, "canary": nextCanary }),
  )
  let auditDetails = if action == "canary" {
    join(definition_change_details(out, compat, impact), {
      "departments": canaryDepartments,
    })
  } else if action == "promote" || action == "cancel" {
    join(definition_change_details(out, compat, impact), {
      "departments": get(get(v, "canary"), "departments"),
    })
  } else {
    definition_change_details(out, compat, impact)
  }
  event(who, code, action, details=auditDetails)
  if compat == @json.null {
    out
  } else {
    join(out, { "compatibility": compat, "impact": impact })
  }
}
