///|
/// Native orchestration integration for the shared multi-entity query DAG
/// planner. Semantic metadata is configured on interfaces inside
/// `response_mapping.semantic`; the deterministic planner derives dependency
/// ordered steps and input binding templates, and the worker resolves those
/// templates from prior step outputs before validating and executing each
/// interface.

///|
fn semantic_interface_capability(row : Json) -> Json {
  let semantic = get(get(row, "response_mapping"), "semantic")
  if !(semantic is Json::Object(_)) || obj(semantic).is_empty() {
    return @json.null
  }
  {
    "id": s(row, "id"),
    "name": s(row, "name"),
    "action": s(row, "action"),
    "scope": s(row, "scope"),
    "requestSchema": get(row, "request_schema"),
    "semantic": semantic,
  }
}

///|
fn semantic_interface_capabilities(interfaces : Array[Json]) -> Array[Json] {
  let out : Array[Json] = []
  for row in interfaces {
    let capability = semantic_interface_capability(row)
    if capability != @json.null {
      out.push(capability)
    }
  }
  out
}

///|
fn semantic_plan_failure(
  plan : Json,
  issue : String,
  detail : String,
) -> Json {
  let explanation : Array[Json] = []
  for item in strings(get(plan, "explanation")) {
    explanation.push(@json.to_json(item))
  }
  explanation.push(@json.to_json("ISSUE:" + issue + ":" + detail))
  {
    "steps": Json::array([]),
    "plannerMode": "rules",
    "issue": issue,
    "detail": detail,
    "explanation": Json::array(explanation),
    "summary": "无法生成 DAG：" + issue + "（" + detail + "）。",
    "goal": get(plan, "goal"),
    "root": @json.null,
    "matchedMetrics": get(plan, "matchedMetrics"),
    "matchedWrite": get(plan, "matchedWrite"),
    "previewOnly": get(plan, "previewOnly"),
  }
}

///|
fn semantic_interface_plan(
  goal : String,
  interfaces : Array[Json],
  agents : Array[Json],
) -> Json {
  let capabilities = semantic_interface_capabilities(interfaces)
  if capabilities.is_empty() {
    return { "handled": false, "plan": @json.null }
  }
  let config : Json = { "capabilities": Json::array(capabilities) }
  let write_plan = @catalog.plan_write_preview_dag(goal, config)
  let write_matched = !s(write_plan, "matchedWrite").is_empty()
  let plan = if write_matched {
    write_plan
  } else {
    @catalog.plan_query_dag(goal, config)
  }
  let issue = s(plan, "issue")
  let matched = arr(get(plan, "matchedMetrics")).length() > 0 || write_matched
  let handled = matched ||
    ["AMBIGUOUS_ENTITY", "AMBIGUOUS_WRITE", "MISSING_RELATION",
      "UNRESOLVED_INPUT", "CARDINALITY_UNSUPPORTED", "WRITE_NOT_SUPPORTED",
      "INPUT_FIELD_MISSING", "INPUT_TYPE_UNSUPPORTED", "BINDING_CONFLICT",
      "CAPABILITY_ID", "REQUEST_SCHEMA", "DUPLICATE_ENTITY", "RELATION",
      "NO_ROOT_CAPABILITY", "PLANNER_CONFIG_INVALID"].contains(issue)
  if !handled {
    return { "handled": false, "plan": @json.null }
  }
  if !(get(plan, "supported") == Json::boolean(true)) {
    return {
      "handled": true,
      "plan": {
        "steps": Json::array([]),
        "plannerMode": "rules",
        "issue": issue,
        "detail": s(plan, "detail"),
        "explanation": get(plan, "explanation"),
        "summary": s(plan, "summary"),
        "goal": get(plan, "goal"),
        "root": @json.null,
        "matchedMetrics": get(plan, "matchedMetrics"),
        "matchedWrite": get(plan, "matchedWrite"),
        "previewOnly": get(plan, "previewOnly"),
      },
    }
  }
  let steps : Array[Json] = []
  for item in arr(get(plan, "steps")) {
    let id = s(item, "id")
    let row = interfaces.filter(candidate => s(candidate, "id") == id)
    if row.length() != 1 {
      return {
        "handled": true,
        "plan": semantic_plan_failure(plan, "INTERFACE_NOT_FOUND", id),
      }
    }
    let scope = s(row[0], "scope")
    let matched_agents = agents.filter(agent => strings(get(agent, "scopes")).contains(scope))
    if matched_agents.length() == 0 {
      return {
        "handled": true,
        "plan": semantic_plan_failure(plan, "AGENT_MISSING", id),
      }
    }
    let step : Json = {
      "interfaceId": id,
      "agentId": s(matched_agents[0], "id"),
      "input": get(item, "input"),
      "dependsOn": get(item, "dependsOn"),
      "bindings": get(item, "bindings"),
    }
    steps.push(step)
  }
  {
    "handled": true,
    "plan": {
      "steps": Json::array(steps),
      "plannerMode": "rules",
      "issue": "",
      "detail": "",
      "explanation": get(plan, "explanation"),
      "summary": s(plan, "summary"),
      "goal": get(plan, "goal"),
      "root": get(plan, "root"),
      "matchedMetrics": get(plan, "matchedMetrics"),
      "matchedWrite": get(plan, "matchedWrite"),
      "previewOnly": get(plan, "previewOnly"),
    },
  }
}

///|
fn valid_binding_template(template : String) -> Bool {
  if template.length() < 11 ||
    template.length() > 500 ||
    !template.has_prefix("{{steps.") ||
    !template.has_suffix("}}") ||
    !control_free(template) {
    return false
  }
  let inner = template[2:template.length() - 2].to_owned()
  if inner.contains("{{") || inner.contains("}}") || !inner.has_prefix("steps.") {
    return false
  }
  let rest = inner[6:].to_owned()
  match rest.split_once(".output.") {
    Some((step_id, path)) => {
      let step_id = step_id.trim().to_owned()
      let path = path.trim().to_owned()
      !step_id.is_empty() &&
      !path.is_empty() &&
      step_id.length() <= 160 &&
      path.length() <= 200 &&
      !step_id.contains(" ") &&
      !path.contains(" ") &&
      !path.contains("{") &&
      !path.contains("}")
    }
    None => false
  }
}

///|
fn binding_template_step_id(template : String) -> String? {
  if !valid_binding_template(template) {
    return None
  }
  let inner = template[2:template.length() - 2].to_owned()
  let rest = inner[6:].to_owned()
  match rest.split_once(".output.") {
    Some((step_id, _)) => Some(step_id.trim().to_owned())
    None => None
  }
}

///|
fn validate_orchestration_step_contract(
  schema : Json,
  input : Json,
  bindings : Json,
  earlier : Array[String],
) -> Unit raise {
  check(input is Json::Object(_), 422, "ORCHESTRATION_INVALID_STEP")
  check(get(schema, "properties") is Json::Object(_), 422, "ORCHESTRATION_INVALID_STEP")
  check(
    bindings == @json.null || bindings is Json::Object(_),
    422,
    "ORCHESTRATION_INVALID_STEP",
  )
  let props = obj(get(schema, "properties"))
  let binding_fields : Array[String] = []
  for field, template in obj(bindings) {
    check(props.contains(field), 422, "ORCHESTRATION_INVALID_STEP")
    check(!obj(input).contains(field), 422, "ORCHESTRATION_INVALID_STEP")
    check(template is Json::String(_), 422, "ORCHESTRATION_INVALID_STEP")
    let raw = str(template)
    check(valid_binding_template(raw), 422, "ORCHESTRATION_INVALID_BINDING")
    let referenced = match binding_template_step_id(raw) {
      Some(value) => value
      None => ""
    }
    check(
      !referenced.is_empty() && earlier.contains(referenced),
      422,
      "ORCHESTRATION_INVALID_BINDING",
    )
    binding_fields.push(field)
  }
  let filtered_required = strings(get(schema, "required"))
    .filter(field => !binding_fields.contains(field))
  let filtered = join(schema, {
    "required": Json::array(filtered_required.map(v => @json.to_json(v))),
  })
  validate_interface_input(filtered, input)
}

///|
fn orchestration_shared_outputs(shared : Json) -> Json {
  let outputs : Map[String, Json] = Map([])
  for key, value in obj(shared) {
    match key.split_once(":") {
      Some((_, interface_id)) => {
        outputs[interface_id.to_owned()] = value
      }
      None => ()
    }
  }
  Json::object(outputs)
}

///|
/// Resolves the merged runtime input of an orchestration step by applying its
/// saved input bindings against the outputs already stored in shared state.
fn resolve_orchestration_step_input(
  input : Json,
  checkpoint : Json,
  shared : Json,
) -> Json raise {
  let bindings = get(checkpoint, "bindings")
  let values = obj(input).copy()
  check(
    bindings == @json.null || bindings is Json::Object(_),
    422,
    "UNRESOLVED_PARAMETER",
  )
  if bindings is Json::Object(_) {
    let outputs = orchestration_shared_outputs(shared)
    for field, template in obj(bindings) {
      check(template is Json::String(_), 422, "UNRESOLVED_PARAMETER")
      check(!values.contains(field), 422, "BINDING_CONFLICT")
      let raw = str(template)
      check(!raw.trim().is_empty(), 422, "UNRESOLVED_PARAMETER")
      let resolved = @catalog.resolve_query_binding(raw, outputs)
      match resolved {
        Some(value) => values[field] = value
        None => check(false, 422, "UNRESOLVED_PARAMETER")
      }
    }
  }
  Json::object(values)
}
