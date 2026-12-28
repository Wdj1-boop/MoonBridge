///| AI-generated tools use a deliberately small, data-only instruction set.
///| There is no eval, shell, file access, arbitrary URL or package loader.

///|
fn validate_tool_code(code : Json) -> Unit raise {
  exact(code, ["language", "name", "description", "requestSchema", "steps"])
  check(s(code, "language") == "moonbridge-tool/v1", 422, "TOOL_LANGUAGE_DENIED")
  ignore(required(code, "name", limit=100))
  check(s(code, "description").length() <= 500, 422, "TOOL_DESCRIPTION_LIMIT")
  check(get(code, "requestSchema") is Object(_), 422, "TOOL_SCHEMA_INVALID")
  // Validate the closed request schema up front so a malformed nested schema is
  // rejected before any sandbox job is queued, using the same rule the MCP
  // descriptor projects at runtime.
  try {
    ignore(dynamic_tool_mcp_input_schema(code))
  } catch {
    Reject(_, reason) => raise Reject(422, reason)
    _ => raise Reject(422, "TOOL_SCHEMA_INVALID")
  }
  let steps = match get(code, "steps") {
    Array(items) => items
    _ => {
      check(false, 422, "TOOL_STEP_LIMIT")
      []
    }
  }
  check(!steps.is_empty() && steps.length() <= 8, 422, "TOOL_STEP_LIMIT")
  let mut interfaces = 0
  let aliases : Array[String] = []
  for step in steps {
    check(step is Object(_), 422, "TOOL_OPERATION_DENIED")
    match s(step, "op") {
      "interface" => {
        exact(step, ["op", "interfaceId", "input", "as"])
        ignore(required(step, "interfaceId", limit=190))
        let alias_ = required(step, "as", limit=40)
        // A duplicate alias can never succeed; reject it before the first
        // downstream interface call instead of failing after side effects.
        check(!aliases.contains(alias_), 422, "TOOL_RESULT_DUPLICATE")
        aliases.push(alias_)
        check(get(step, "input") is Object(_), 422, "TOOL_INPUT_INVALID")
        interfaces += 1
      }
      "project" => {
        exact(step, ["op", "fields"])
        check(interfaces >= 1, 422, "TOOL_TRANSFORM_ORDER")
        let rawFields = match get(step, "fields") {
          Array(items) => items
          _ => {
            check(false, 422, "TOOL_PROJECTION_LIMIT")
            []
          }
        }
        check(!rawFields.is_empty() && rawFields.length() <= 20, 422, "TOOL_PROJECTION_LIMIT")
        for item in rawFields {
          match item {
            String(field) => check(
              !field.is_empty() && field.length() <= 100 && !field.contains("$"),
              422,
              "TOOL_FIELD_INVALID",
            )
            // Non-string projections previously collapsed to empty field
            // names via strings() instead of failing closed.
            _ => check(false, 422, "TOOL_FIELD_INVALID")
          }
        }
      }
      "limit" => {
        exact(step, ["op", "count"])
        check(interfaces >= 1, 422, "TOOL_TRANSFORM_ORDER")
        check(n(step, "count") >= 1 && n(step, "count") <= 100 && get(step, "count") == @json.to_json(n(step, "count")), 422, "TOOL_LIMIT_INVALID")
      }
      _ => check(false, 422, "TOOL_OPERATION_DENIED")
    }
  }
  check(interfaces >= 1 && interfaces <= 3, 422, "TOOL_INTERFACE_LIMIT")
}

///|
fn tool_resolve(value : Json, input : Json) -> Json raise {
  if value is String(raw) && raw.has_prefix("$input.") {
    let key = raw[7:].to_owned()
    check(!key.is_empty() && !key.contains(".") && obj(input).contains(key), 422, "TOOL_INPUT_MISSING")
    return get(input, key)
  }
  if value is Array(_) { return Json::array(arr(value).map(item => tool_resolve(item, input))) }
  if value is Object(_) {
    let output = obj(value).copy()
    for key, item in obj(value) { output[key] = tool_resolve(item, input) }
    return Json::object(output)
  }
  value
}

///|
fn limited_items(output : Json, count : Int) -> Json raise {
  let source = if output is Array(_) { arr(output) } else if get(output, "items") is Array(_) { arr(get(output, "items")) } else { [] }
  check(output is Array(_) || get(output, "items") is Array(_), 422, "TOOL_LIMIT_REQUIRES_LIST")
  let items : Array[Json] = []
  for i in 0..<count { if i < source.length() { items.push(source[i]) } }
  if output is Array(_) { Json::array(items) } else { join(output, { "items": Json::array(items), "total": items.length() }) }
}

///|
/// Re-read the archived tool before each downstream interface step. A
/// suspension, rejection or ownership change that lands after the run was
/// queued (or while the job is already executing) must stop further calls
/// instead of completing on the authorization captured at queue time.
fn dynamic_tool_execution_guard(
  toolId : String,
  department : String,
  binding : String,
  mode : String,
) -> Unit raise {
  if toolId.is_empty() {
    return
  }
  let tool = db(
    "select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'",
    args={ "id": toolId, "department": department },
  )
  check(tool != @json.null, 404, "TOOL_NOT_FOUND")
  if mode == "invoke" {
    check(dynamic_tool_invocable(tool, binding), 409, "TOOL_NOT_ACTIVE")
  } else {
    check(
      s(tool, "binding") == binding && s(tool, "status") == "SANDBOX_QUEUED",
      409,
      "TOOL_SANDBOX_STATE",
    )
  }
}

///|
/// Conditional sandbox failure transition. A concurrent suspension, rejection
/// or newer revalidation changes `status`/`version`, so a late job must not
/// overwrite that governance decision with SANDBOX_FAILED.
fn dynamic_tool_sandbox_failure_sql() -> String {
  "update bridge.dynamic_tools set status='SANDBOX_FAILED',sandbox_report=$1::jsonb->'report',updated=now() where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' and version=($1::jsonb->>'version')::int and status='SANDBOX_QUEUED'"
}

///|
/// Conditional sandbox success transition. Only the queued generation that ran
/// the sandbox may leave SANDBOX_QUEUED, and the stored contract hash is the
/// one the execution actually verified rather than a definition read at
/// completion time.
fn dynamic_tool_sandbox_success_sql() -> String {
  "update bridge.dynamic_tools set status=$1::jsonb->>'status',contract_hash=$1::jsonb->>'contract',sandbox_report=$1::jsonb->'report',updated=now() where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' and version=($1::jsonb->>'version')::int and status='SANDBOX_QUEUED' and contract_hash=$1::jsonb->>'expectedContract' returning to_jsonb(dynamic_tools)"
}

///|
async fn execute_tool_code(
  a : Json,
  code : Json,
  input : Json,
  toolId : String,
  toolDepartment : String,
  toolBinding : String,
  mode : String,
) -> Json {
  validate_tool_code(code)
  validate_tool_contracts(a, code, input)
  let contractBefore = tool_contract_hash(code)
  validate_interface_input(get(code, "requestSchema"), input)
  check(@utf8.encode(input.stringify()).length() <= 16384, 422, "TOOL_INPUT_LIMIT")
  let results : Map[String, Json] = Map([])
  let trace : Array[Json] = []
  let mut last : Json = @json.null
  let mut current = ""
  for step in arr(get(code, "steps")) {
    match s(step, "op") {
      "interface" => {
        dynamic_tool_execution_guard(toolId, toolDepartment, toolBinding, mode)
        let interfaceId = s(step, "interfaceId")
        let row = db("select to_jsonb(i) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active' and i.action='read'", args={ "id": interfaceId })
        check(row != @json.null, 403, "TOOL_INTERFACE_NOT_READABLE")
        need(a, s(row, "scope"))
        let resolved = tool_resolve(get(step, "input"), input)
        validate_interface_input(get(row, "request_schema"), resolved)
        last = invoke_registered(a, interfaceId, resolved)
        if last is Array(_) || get(last, "items") is Array(_) { last = limited_items(last, 100) }
        current = s(step, "as")
        check(results.contains(current) == false, 422, "TOOL_RESULT_DUPLICATE")
        results[current] = last
        trace.push({ "op": "interface", "interfaceId": interfaceId, "as": current, "status": "COMPLETED" })
      }
      "project" => {
        check(last != @json.null, 422, "TOOL_TRANSFORM_ORDER")
        last = project_interface_output(last, { "fields": get(step, "fields") })
        if !current.is_empty() { results[current] = last }
        trace.push({ "op": "project", "status": "COMPLETED" })
      }
      "limit" => {
        check(last != @json.null, 422, "TOOL_TRANSFORM_ORDER")
        last = limited_items(last, n(step, "count"))
        if !current.is_empty() { results[current] = last }
        trace.push({ "op": "limit", "status": "COMPLETED" })
      }
      _ => check(false, 422, "TOOL_OPERATION_DENIED")
    }
    check(@utf8.encode(last.stringify()).length() <= 65536, 422, "TOOL_OUTPUT_LIMIT")
  }
  dynamic_tool_execution_guard(toolId, toolDepartment, toolBinding, mode)
  check(tool_contract_hash(code) == contractBefore, 409, "TOOL_CONTRACT_CHANGED")
  { "output": last, "results": Json::object(results), "trace": Json::array(trace), "contract": contractBefore }
}

///|
fn need_dynamic_tool_scopes(a : Json, code : Json) -> Unit raise {
  for step in arr(get(code, "steps")) {
    if s(step, "op") == "interface" {
      let row = db("select to_jsonb(i) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active' and i.action='read'", args={ "id": s(step, "interfaceId") })
      check(row != @json.null, 403, "TOOL_INTERFACE_NOT_READABLE")
      need(a, s(row, "scope"))
    }
  }
}

///|
fn validate_tool_contracts(a : Json, code : Json, input : Json) -> Unit raise {
  for step in arr(get(code, "steps")) {
    if s(step, "op") == "interface" {
      let row = db("select to_jsonb(i) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active' and i.action='read'", args={ "id": s(step, "interfaceId") })
      check(row != @json.null, 403, "TOOL_INTERFACE_NOT_READABLE")
      need(a, s(row, "scope"))
      validate_interface_input(get(row, "request_schema"), tool_resolve(get(step, "input"), input))
    }
  }
}

///|
fn tool_public_view(row : Json, stats : Json, permitted : Bool) -> Json {
  if permitted {
    join(select_fields(row, ["id", "binding", "department", "owner_name", "name", "description", "language", "code", "input", "status", "sandbox_report", "reviewer", "review_comment", "version", "created", "updated"]), { "stats": stats })
  } else {
    join(select_fields(row, ["id", "binding", "department", "owner_name", "name", "description", "language", "status", "reviewer", "review_comment", "version", "created", "updated"]), { "stats": stats, "code": @json.null, "input": @json.null, "sandbox_report": { "state": "POLICY_CHANGED" } })
  }
}

///|
fn tool_public(a : Json, row : Json) -> Json raise {
  let stats = db("select jsonb_build_object('calls',count(*),'successfulCalls',count(*) filter(where status='succeeded'),'users',count(distinct binding) filter(where status='succeeded'),'sessions',count(distinct session_id) filter(where status='succeeded')) from bridge.dynamic_tool_events where tool_id=($1::jsonb->>'id')::uuid", args={ "id": s(row, "id") })
  let permitted = try {
    need_dynamic_tool_scopes(a, get(row, "code"))
    true
  } catch { _ => false }
  tool_public_view(row, stats, permitted)
}

///|
fn dynamic_tool_stats_empty() -> Json {
  { "calls": 0, "successfulCalls": 0, "users": 0, "sessions": 0 }
}

///|
fn dynamic_tool_stats_map_sql() -> String {
  "select coalesce(jsonb_object_agg(e.tool_id,e.stats),'{}') from (select e.tool_id::text as tool_id,jsonb_build_object('calls',count(*),'successfulCalls',count(*) filter(where status='succeeded'),'users',count(distinct binding) filter(where status='succeeded'),'sessions',count(distinct session_id) filter(where status='succeeded')) as stats from bridge.dynamic_tool_events e where e.tool_id::text in (select jsonb_array_elements_text($1::jsonb->'toolIds')) group by e.tool_id) e"
}

///|
fn dynamic_tool_stats_map(rows : Array[Json]) -> Map[String, Json] raise {
  let output : Map[String, Json] = Map([])
  if rows.is_empty() {
    return output
  }
  let ids = rows.map(row_ => Json::string(s(row_, "id")))
  let result = db(
    dynamic_tool_stats_map_sql(),
    args={ "toolIds": Json::array(ids) },
  )
  for id, stats in obj(result) {
    output[id] = stats
  }
  output
}

///|
fn dynamic_tool_list(a : Json) -> Json raise {
  console_only(a)
  let rows = db("select coalesce(jsonb_agg(to_jsonb(t) order by created desc),'[]') from (select * from bridge.dynamic_tools where department=$1::jsonb->>'department' and (binding=($1::jsonb->>'binding')::uuid or status='PROJECT_ACTIVE' or (($1::jsonb->>'reviewer')::boolean and status in ('PENDING_APPROVAL','SANDBOX_FAILED'))) order by created desc limit 100)t", args={ "department": s(a, "department"), "binding": s(a, "id"), "reviewer": allowed(a, "publish") })
  let toolRows = arr(rows)
  let interfaces = dynamic_tool_interface_map(toolRows)
  let stats = dynamic_tool_stats_map(toolRows)
  Json::array(toolRows.map(row_ => {
    let permitted = try {
      need_dynamic_tool_scopes_with_map(a, get(row_, "code"), interfaces)
      true
    } catch { _ => false }
    tool_public_view(
      row_,
      stats.get(s(row_, "id")).unwrap_or(dynamic_tool_stats_empty()),
      permitted,
    )
  }))
}

///|
/// Machine-facing MCP name for an archived tool. The tool id is embedded so a
/// call can be resolved back without trusting a client-supplied identifier, and
/// the prefix keeps archived tools in one namespace beside built-in capabilities.
fn dynamic_tool_mcp_name(row : Json) -> String raise {
  let id = s(row, "id")
  check(valid_uuid(id), 409, "TOOL_MCP_NAME_INVALID")
  "tool_" + id
}

///|
fn dynamic_tool_mcp_schema(schema : Json, depth : Int32) -> Json raise {
  check(depth <= 12, 409, "TOOL_SCHEMA_DEPTH_LIMIT")
  let projected = select_fields(schema, [
    "type", "description", "enum", "minLength", "maxLength", "minimum",
    "maximum", "minItems", "maxItems",
  ])
  let schemaType = match get(schema, "type") {
    Json::Null => ""
    String(text) => text
    // A non-string type cannot describe a JSON schema node; fail closed
    // instead of projecting the raw value into the closed MCP schema.
    _ => raise Reject(409, "TOOL_SCHEMA_INVALID")
  }
  if schemaType == "object" {
    let rawProperties = get(schema, "properties")
    check(rawProperties is Object(_), 409, "TOOL_SCHEMA_INVALID")
    let required : Array[String] = match get(schema, "required") {
      Json::Null => []
      Array(items) => {
        let names : Array[String] = []
        for item in items {
          match item {
            String(text) => names.push(text)
            _ => raise Reject(409, "TOOL_SCHEMA_INVALID")
          }
        }
        names
      }
      // A scalar `required` previously collapsed to an empty list via arr(),
      // silently accepting impossible schema shapes.
      _ => raise Reject(409, "TOOL_SCHEMA_INVALID")
    }
    let properties : Map[String, Json] = Map([])
    for key, item in obj(rawProperties) {
      properties[key] = dynamic_tool_mcp_schema(item, depth + 1)
    }
    for key in required {
      check(obj(rawProperties).contains(key), 409, "TOOL_SCHEMA_INVALID")
    }
    join(projected, {
      "properties": Json::object(properties),
      "required": Json::array(required.map(Json::string)),
      "additionalProperties": Json::boolean(false),
    })
  } else if schemaType == "array" && get(schema, "items") is Object(_) {
    join(projected, {
      "items": dynamic_tool_mcp_schema(get(schema, "items"), depth + 1),
    })
  } else {
    projected
  }
}

///|
fn dynamic_tool_mcp_input_schema(code : Json) -> Json raise {
  let schema = get(code, "requestSchema")
  check(s(schema, "type") == "object", 409, "TOOL_SCHEMA_INVALID")
  dynamic_tool_mcp_schema(schema, 0)
}

///|
/// Validate machine-facing dynamic tool arguments against the projected closed
/// request schema. Optional properties declared in `properties` remain callable,
/// while unknown properties and missing required fields are rejected before the
/// run is queued. The same 16 KiB input bound as Worker execution applies here
/// so oversized payloads fail fast instead of becoming failed queued runs.
fn dynamic_tool_mcp_arguments(code : Json, args : Json) -> Unit raise {
  validate_interface_input(dynamic_tool_mcp_input_schema(code), args)
  check(
    @utf8.encode(args.stringify()).length() <= 16384,
    422,
    "TOOL_INPUT_LIMIT",
  )
}

///|
fn dynamic_tool_mcp_tool_id(name : String) -> String raise {
  check(name.has_prefix("tool_"), 403, "TOOL_NOT_ALLOWED")
  let id = name[5:].to_owned()
  check(valid_uuid(id), 403, "TOOL_NOT_ALLOWED")
  id
}

///|
/// Runtime tool directory for Agent clients. Only department-wide archived tools
/// appear: sandbox drafts, failed reports, temporary tools and suspended entries
/// stay out of the machine catalog. Every entry is re-checked against the caller's
/// current scopes and the live interface contracts, so a revoked grant or a
/// drifted contract removes the tool from the list instead of exposing a stale
/// definition.
fn dynamic_tool_interface_ids(rows : Array[Json]) -> Array[String] {
  let ids : Array[String] = []
  for tool in rows {
    for step in arr(get(get(tool, "code"), "steps")) {
      let id = s(step, "interfaceId")
      if s(step, "op") == "interface" && !id.is_empty() && !ids.contains(id) {
        ids.push(id)
      }
    }
  }
  ids
}

///|
fn dynamic_tool_interface_map_sql() -> String {
  "select coalesce(jsonb_object_agg(i.id,to_jsonb(i)||jsonb_build_object('definition_version',(select d.version from bridge.definitions d where d.code=i.id and d.status='PUBLISHED' limit 1))),'{}') from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id in (select jsonb_array_elements_text($1::jsonb->'interfaceIds')) and i.status='active' and s.status='active' and i.action='read'"
}

///|
fn dynamic_tool_interface_map(
  rows : Array[Json],
) -> Map[String, Json] raise {
  let output : Map[String, Json] = Map([])
  let ids = dynamic_tool_interface_ids(rows)
  if ids.is_empty() {
    return output
  }
  let result = db(
    dynamic_tool_interface_map_sql(),
    args={ "interfaceIds": Json::array(ids.map(Json::string)) },
  )
  for id, row_ in obj(result) {
    output[id] = row_
  }
  output
}

///|
fn need_dynamic_tool_scopes_with_map(
  a : Json,
  code : Json,
  interfaces : Map[String, Json],
) -> Unit raise {
  for step in arr(get(code, "steps")) {
    if s(step, "op") == "interface" {
      match interfaces.get(s(step, "interfaceId")) {
        Some(row_) => need(a, s(row_, "scope"))
        None => raise Reject(403, "TOOL_INTERFACE_NOT_READABLE")
      }
    }
  }
}

///|
fn dynamic_tool_contracts_with_map(
  code : Json,
  interfaces : Map[String, Json],
) -> Array[Json] raise {
  let contracts : Array[Json] = []
  for step in arr(get(code, "steps")) {
    if s(step, "op") == "interface" {
      let id = s(step, "interfaceId")
      match interfaces.get(id) {
        Some(row_) =>
          contracts.push({
            "interfaceId": id,
            "version": n(row_, "definition_version"),
          })
        None => raise Reject(403, "TOOL_INTERFACE_NOT_READABLE")
      }
    }
  }
  contracts
}

///|
fn tool_contract_hash_with_map(
  code : Json,
  interfaces : Map[String, Json],
) -> String raise {
  hash(Json::array(dynamic_tool_contracts_with_map(code, interfaces)))
}

///|
fn dynamic_tool_mcp_cursor(params : Json) -> String raise {
  let value = get(params, "cursor")
  if value == @json.null {
    return ""
  }
  check(value is String(_), 422, "TOOL_CURSOR_INVALID")
  let cursor = str(value)
  if cursor.is_empty() {
    return ""
  }
  check(valid_uuid(cursor), 422, "TOOL_CURSOR_INVALID")
  cursor
}

///|
fn dynamic_tool_mcp_catalog_page_sql() -> String {
  "select coalesce(jsonb_agg(to_jsonb(t) order by t.updated desc,t.id desc),'[]') from (select * from bridge.dynamic_tools t where t.department=$1::jsonb->>'department' and t.status='PROJECT_ACTIVE' and ($1::jsonb->>'cursor'='' or (t.updated,t.id) < (select c.updated,c.id from bridge.dynamic_tools c where c.id=($1::jsonb->>'cursor')::uuid)) order by t.updated desc,t.id desc limit 51)t"
}

///|
fn dynamic_tool_mcp_catalog_entries(
  rows : Array[Json],
  a : Json,
) -> Array[Json] raise {
  let interfaces = dynamic_tool_interface_map(rows)
  let list : Array[Json] = []
  for row in rows {
    let code = get(row, "code")
    let usable = try {
      check(tool_contract_hash_with_map(code, interfaces) == s(row, "contract_hash"), 409, "TOOL_REVALIDATION_REQUIRED")
      need_dynamic_tool_scopes_with_map(a, code, interfaces)
      ignore(dynamic_tool_mcp_input_schema(code))
      ignore(dynamic_tool_mcp_name(row))
      true
    } catch { _ => false }
    if !usable { continue }
    list.push({
      "name": dynamic_tool_mcp_name(row),
      "description": s(code, "description"),
      "inputSchema": dynamic_tool_mcp_input_schema(code),
    })
  }
  list
}

///|
fn dynamic_tool_mcp_catalog_page(a : Json, cursor : String) -> Json raise {
  if !store_ready_flag() {
    return { "tools": [], "nextCursor": "" }
  }
  let rows = arr(db(
    dynamic_tool_mcp_catalog_page_sql(),
    args={ "department": s(a, "department"), "cursor": cursor },
  ))
  let hasNext = rows.length() > 50
  let pageRows : Array[Json] = []
  for index in 0..<50 {
    if index < rows.length() {
      pageRows.push(rows[index])
    }
  }
  let nextCursor = if hasNext && !pageRows.is_empty() {
    s(pageRows[pageRows.length() - 1], "id")
  } else {
    ""
  }
  {
    "tools": Json::array(dynamic_tool_mcp_catalog_entries(pageRows, a)),
    "nextCursor": nextCursor,
  }
}

///|
fn dynamic_tool_mcp_catalog(a : Json) -> Array[Json] raise {
  arr(get(dynamic_tool_mcp_catalog_page(a, ""), "tools"))
}

///|
/// Resolve a call target independently of directory pagination. This repeats
/// the same active, contract and scope checks used by the catalog entry.
fn dynamic_tool_mcp_descriptor(a : Json, name : String) -> Json raise {
  check(store_ready_flag(), 503, "TOOL_RUNTIME_UNAVAILABLE")
  let toolId = dynamic_tool_mcp_tool_id(name)
  let tool = db(
    "select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'",
    args={ "id": toolId, "department": s(a, "department") },
  )
  check(tool != @json.null, 404, "TOOL_NOT_FOUND")
  check(s(tool, "status") == "PROJECT_ACTIVE", 403, "TOOL_NOT_ACTIVE")
  let code = get(tool, "code")
  let interfaces = dynamic_tool_interface_map([tool])
  check(tool_contract_hash_with_map(code, interfaces) == s(tool, "contract_hash"), 409, "TOOL_REVALIDATION_REQUIRED")
  need_dynamic_tool_scopes_with_map(a, code, interfaces)
  {
    "name": dynamic_tool_mcp_name(tool),
    "description": s(code, "description"),
    "inputSchema": dynamic_tool_mcp_input_schema(code),
  }
}

///|
/// Queues an archived tool for an Agent client. Generation, review and suspension
/// remain console-only governance; this path reuses the same contract hash, scope
/// ceiling, resource creation and usage accounting as the console invocation.
fn dynamic_tool_mcp_call(a : Json, name : String, args : Json) -> Json raise {
  check(store_ready_flag(), 503, "TOOL_RUNTIME_UNAVAILABLE")
  let toolId = dynamic_tool_mcp_tool_id(name)
  let tool = db(
    "select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'",
    args={ "id": toolId, "department": s(a, "department") },
  )
  check(tool != @json.null, 404, "TOOL_NOT_FOUND")
  check(s(tool, "status") == "PROJECT_ACTIVE", 403, "TOOL_NOT_ACTIVE")
  let code = get(tool, "code")
  check(tool_contract_hash(code) == s(tool, "contract_hash"), 409, "TOOL_REVALIDATION_REQUIRED")
  dynamic_tool_mcp_arguments(code, args)
  need_dynamic_tool_scopes(a, code)
  let scope = dynamic_tool_scope(code)
  let execution = create_resource(
    a,
    definition("dynamic.tool"),
    "runs",
    "QUEUED",
    toolId,
    { "input": { "toolId": toolId, "mode": "invoke", "input": args, "sessionId": "mcp" } },
    scope~,
  )
  event(s(a, "subject"), toolId, "tool.mcp.invoke.queued", details={ "toolName": name })
  join(public_resource(execution), { "toolId": toolId, "runId": s(execution, "id") })
}

///|
fn dynamic_tool_scope(code : Json) -> String raise {
  let interfaces = arr(get(code, "steps")).filter(step => s(step, "op") == "interface")
  check(!interfaces.is_empty(), 422, "TOOL_INTERFACE_REQUIRED")
  let row = db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id' and status='active' and action='read'", args={ "id": s(interfaces[0], "interfaceId") })
  check(row != @json.null, 403, "TOOL_INTERFACE_NOT_READABLE")
  s(row, "scope")
}

///|
fn tool_contract_hash(code : Json) -> String raise {
  let contracts : Array[Json] = []
  for step in arr(get(code, "steps")) {
    if s(step, "op") == "interface" {
      let id = s(step, "interfaceId")
      let current = definition(id)
      contracts.push({ "interfaceId": id, "version": n(current, "version") })
    }
  }
  hash(Json::array(contracts))
}

///|
fn queue_dynamic_tool(a : Json, code : Json, input : Json) -> Json raise {
  console_only(a)
  validate_tool_code(code)
  validate_tool_contracts(a, code, input)
  validate_interface_input(get(code, "requestSchema"), input)
  let scope = dynamic_tool_scope(code)
  need(a, scope)
  let id = uuid()
  let execution = create_resource(a, definition("dynamic.tool"), "runs", "QUEUED", id, { "input": { "toolId": id, "mode": "sandbox", "sessionId": "sandbox" } }, scope~)
  ignore(db("insert into bridge.dynamic_tools(id,binding,department,owner_name,name,description,language,code,input,code_hash,contract_hash,status) select ($1::jsonb->>'id')::uuid,($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->>'owner',$1::jsonb->>'name',$1::jsonb->>'description','moonbridge-tool/v1',$1::jsonb->'code',$1::jsonb->'input',$1::jsonb->>'hash',$1::jsonb->>'contract','SANDBOX_QUEUED'", args={ "id": id, "binding": s(a, "id"), "department": s(a, "department"), "owner": s(a, "subject"), "name": s(code, "name"), "description": s(code, "description"), "code": code, "input": input, "hash": hash(code), "contract": tool_contract_hash(code) }))
  event(s(a, "subject"), id, "tool.sandbox.queued")
  { "toolId": id, "runId": s(execution, "id"), "status": "SANDBOX_QUEUED" }
}

///|
async fn propose_dynamic_tool(a : Json, goal : String) -> Json {
  let rows = arr(db("select coalesce(jsonb_agg(to_jsonb(i) order by i.id),'[]') from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.status='active' and s.status='active' and i.action='read'"))
  let candidates = rows.filter(row => allowed(a, s(row, "scope"))).map(row => select_fields(row, ["id", "module", "name", "description", "scope", "request_schema", "response_mapping"]))
  check(!candidates.is_empty(), 422, "TOOL_NO_SOURCE_INTERFACE")
  let config = model_runtime_config()
  check(flag(config, "enabled"), 409, "MODEL_REQUIRED")
  let response = post_model(a, config, {
    "model": s(config, "defaultModel"), "temperature": 0, "max_tokens": 3000,
    "messages": [
      { "role": "system", "content": "你是受限工具生成器。只输出 JSON，字段为 name,description,requestSchema,steps,input。只能使用输入中给出的只读接口。steps 最多8步且只能包含：{op:'interface',interfaceId,input,as}、{op:'project',fields}、{op:'limit',count}。接口 input 中可用 $input.字段 引用 requestSchema 输入；input 是本次沙箱真实调用的样例，必须由用户目标明确给出，禁止猜测业务编号。不得输出 URL、SQL、Shell、文件、依赖或其他代码。" },
      { "role": "user", "content": ({ "goal": goal, "interfaces": Json::array(candidates) } : Json).stringify() },
    ],
  })
  let parsed = parse_model_payload(s(get(arr(get(response, "choices"))[0], "message"), "content"))
  exact(parsed, ["name", "description", "requestSchema", "steps", "input"])
  let code : Json = { "language": "moonbridge-tool/v1", "name": get(parsed, "name"), "description": get(parsed, "description"), "requestSchema": get(parsed, "requestSchema"), "steps": get(parsed, "steps") }
  { "code": code, "input": get(parsed, "input") }
}

///|
async fn generate_dynamic_tool(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["goal"])
  let a = transaction(() => {
    let actor = authenticate(req)
    console_only(actor)
    need(actor, "model")
    actor
  })
  let key = header(req, "Idempotency-Key")
  let ticket = transaction(() => idempotency_begin(a, api_path(req), key, input))
  if !flag(ticket, "accepted") { return get(ticket, "response") }
  let reservation = s(ticket, "ticket")
  errdefer ignore(transaction(() => idempotency_abort(a, api_path(req), key, reservation)))
  let proposed = propose_dynamic_tool(a, required(input, "goal", limit=3000))
  transaction(() => {
    let current = identity_revalidate(req, a)
    console_only(current)
    need(current, "model")
    let created = queue_dynamic_tool(current, get(proposed, "code"), get(proposed, "input"))
    idempotency_finish(a, api_path(req), key, input, reservation, created)
  })
}

///|
/// Whether an archived tool may run an invocation under a caller binding.
/// Queue admission and worker execution share this predicate so a tool that
/// was suspended, rejected or otherwise left the invocable states after the
/// run was queued fails closed at execution time instead of running stale
/// authorization.
fn dynamic_tool_invocable(tool : Json, binding : String) -> Bool {
  let status = s(tool, "status")
  status == "PROJECT_ACTIVE" ||
  (s(tool, "binding") == binding &&
    ["TEMPORARY_ACTIVE", "PENDING_APPROVAL"].contains(status))
}

///|
fn invoke_dynamic_tool(a : Json, input : Json) -> Json raise {
  exact(input, ["toolId", "input", "sessionId"])
  console_only(a)
  let id = required(input, "toolId")
  let tool = db("select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'", args={ "id": id, "department": s(a, "department") })
  check(tool != @json.null, 404, "TOOL_NOT_FOUND")
  check(dynamic_tool_invocable(tool, s(a, "id")), 403, "TOOL_NOT_ACTIVE")
  check(tool_contract_hash(get(tool, "code")) == s(tool, "contract_hash"), 409, "TOOL_REVALIDATION_REQUIRED")
  let scope = dynamic_tool_scope(get(tool, "code"))
  need_dynamic_tool_scopes(a, get(tool, "code"))
  let execution = create_resource(a, definition("dynamic.tool"), "runs", "QUEUED", id, { "input": { "toolId": id, "mode": "invoke", "input": get(input, "input"), "sessionId": s(input, "sessionId") } }, scope~)
  event(s(a, "subject"), id, "tool.invoke.queued")
  join(public_resource(execution), { "toolId": id, "runId": s(execution, "id") })
}

///|
fn revalidate_dynamic_tool(a : Json, input : Json) -> Json raise {
  exact(input, ["toolId"])
  console_only(a)
  let tool = db("select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department' for update", args={ "id": required(input, "toolId"), "department": s(a, "department") })
  check(tool != @json.null, 404, "TOOL_NOT_FOUND")
  check(s(tool, "binding") == s(a, "id") || allowed(a, "publish"), 403, "TOOL_MANAGE_DENIED")
  check(["SANDBOX_FAILED", "TEMPORARY_ACTIVE", "PENDING_APPROVAL", "PROJECT_ACTIVE"].contains(s(tool, "status")), 409, "TOOL_STATE_INVALID")
  ignore(tool_contract_hash(get(tool, "code")))
  let previous = if s(tool, "status") == "SANDBOX_FAILED" { s(tool, "previous_status") } else { s(tool, "status") }
  ignore(db("update bridge.dynamic_tools set status='SANDBOX_QUEUED',previous_status=$1::jsonb->>'previous',version=version+1,sandbox_report='{}',reviewer='',review_comment='',reviewed_at=null,updated=now() where id=($1::jsonb->>'id')::uuid", args={ "id": s(tool, "id"), "previous": previous }))
  let scope = dynamic_tool_scope(get(tool, "code"))
  need_dynamic_tool_scopes(a, get(tool, "code"))
  let execution = create_resource(a, definition("dynamic.tool"), "runs", "QUEUED", s(tool, "id"), { "input": { "toolId": s(tool, "id"), "mode": "sandbox", "sessionId": "revalidation" } }, scope~)
  event(s(a, "subject"), s(tool, "id"), "tool.revalidation.queued")
  { "toolId": s(tool, "id"), "runId": s(execution, "id"), "status": "SANDBOX_QUEUED" }
}

///|
fn tool_promote_calls() -> Int32 raise {
  let text = env("MB_TOOL_PROMOTE_CALLS", fallback="20").trim().to_owned()
  check(!text.is_empty(), 503, "TOOL_CONFIG_INVALID")
  let value : Int32 = @string.from_str(text) catch {
    _ => raise Reject(503, "TOOL_CONFIG_INVALID")
  }
  check(value >= 1 && value <= 100000, 503, "TOOL_CONFIG_INVALID")
  value
}

///|
fn record_dynamic_tool_usage(tool : Json, a : Json, sessionId : String, status : String, latency : Int, error : String) -> String raise {
  ignore(db("insert into bridge.dynamic_tool_events(tool_id,binding,session_id,status,latency_ms,error) select ($1::jsonb->>'tool')::uuid,($1::jsonb->>'binding')::uuid,$1::jsonb->>'session',$1::jsonb->>'status',($1::jsonb->>'latency')::int,$1::jsonb->>'error'", args={ "tool": s(tool, "id"), "binding": s(a, "id"), "session": sessionId, "status": status, "latency": latency, "error": error }))
  if status != "succeeded" { return s(tool, "status") }
  let stats = db("select jsonb_build_object('count',count(*)) from bridge.dynamic_tool_events where tool_id=($1::jsonb->>'id')::uuid and status='succeeded'", args={ "id": s(tool, "id") })
  let threshold = tool_promote_calls()
  if s(tool, "status") == "TEMPORARY_ACTIVE" && n(stats, "count") >= threshold {
    ignore(db("update bridge.dynamic_tools set status='PENDING_APPROVAL',updated=now() where id=($1::jsonb->>'id')::uuid and status='TEMPORARY_ACTIVE'", args={ "id": s(tool, "id") }))
    event(s(a, "subject"), s(tool, "id"), "tool.approval.required", details={ "successfulCalls": get(stats, "count") })
    return "PENDING_APPROVAL"
  }
  s(tool, "status")
}

///|
fn tool_elapsed_ms(started : UInt64) -> Int {
  let elapsed = @env.now() - started
  if elapsed > 60000UL { 60000 } else { elapsed.to_int() }
}

///|
async fn execute_dynamic_tool_job(r : Json) -> Json {
  let a = authorized(r)
  let input = get(get(r, "data"), "input")
  let mode = s(input, "mode")
  let tool = db("select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'", args={ "id": s(input, "toolId"), "department": s(r, "department") })
  check(tool != @json.null, 404, "TOOL_NOT_FOUND")
  if mode == "invoke" {
    check(dynamic_tool_invocable(tool, s(r, "binding")), 409, "TOOL_NOT_ACTIVE")
    check(tool_contract_hash(get(tool, "code")) == s(tool, "contract_hash"), 409, "TOOL_REVALIDATION_REQUIRED")
  }
  if mode == "sandbox" { check(s(tool, "binding") == s(r, "binding") && s(tool, "status") == "SANDBOX_QUEUED", 409, "TOOL_SANDBOX_STATE") }
  let actualInput = if mode == "sandbox" { get(tool, "input") } else { get(input, "input") }
  let started = @env.now()
  let outcome = try {
    execute_tool_code(a, get(tool, "code"), actualInput, s(tool, "id"), s(tool, "department"), s(r, "binding"), mode)
  } catch {
    Reject(_, reason) => {
      if mode == "sandbox" {
        ignore(db(dynamic_tool_sandbox_failure_sql(), args={ "id": s(tool, "id"), "binding": s(r, "binding"), "department": s(tool, "department"), "version": n(tool, "version"), "report": { "passed": false, "readOnly": true, "dependencies": [], "error": reason } }))
      } else {
        ignore(record_dynamic_tool_usage(tool, a, s(input, "sessionId"), "failed", tool_elapsed_ms(started), reason))
      }
      return { "status": "FAILED", "error": reason, "toolId": s(tool, "id") }
    }
    e => raise e
  }
  if mode == "sandbox" {
    let nextStatus = if ["PROJECT_ACTIVE", "PENDING_APPROVAL"].contains(s(tool, "previous_status")) { "PENDING_APPROVAL" } else { "TEMPORARY_ACTIVE" }
    let report : Json = { "passed": true, "readOnly": true, "dependencies": [], "limits": { "steps": 8, "interfaces": 3, "inputBytes": 16384, "outputBytes": 65536, "rows": 100 }, "trace": get(outcome, "trace"), "output": get(outcome, "output") }
    let completed = db(
      dynamic_tool_sandbox_success_sql(),
      args={
        "id": s(tool, "id"),
        "binding": s(r, "binding"),
        "department": s(tool, "department"),
        "version": n(tool, "version"),
        "status": nextStatus,
        "contract": s(outcome, "contract"),
        "expectedContract": s(tool, "contract_hash"),
        "report": report,
      },
    )
    if completed == @json.null {
      return { "status": "FAILED", "error": "TOOL_SANDBOX_STATE", "toolId": s(tool, "id") }
    }
    event(s(a, "subject"), s(tool, "id"), "tool.sandbox.passed")
    return { "status": "COMPLETED", "toolId": s(tool, "id"), "toolStatus": nextStatus, "sandbox": report }
  }
  let status = record_dynamic_tool_usage(tool, a, s(input, "sessionId"), "succeeded", tool_elapsed_ms(started), "")
  { "status": "COMPLETED", "toolId": s(tool, "id"), "toolStatus": status, "output": get(outcome, "output"), "results": get(outcome, "results"), "trace": get(outcome, "trace") }
}

///|
fn review_dynamic_tool(a : Json, input : Json) -> Json raise {
  exact(input, ["toolId", "decision", "comment"])
  console_only(a)
  need(a, "publish")
  let tool = db("select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department' and status='PENDING_APPROVAL' for update", args={ "id": required(input, "toolId"), "department": s(a, "department") })
  check(tool != @json.null, 404, "TOOL_REVIEW_NOT_FOUND")
  check(tool_contract_hash(get(tool, "code")) == s(tool, "contract_hash"), 409, "TOOL_REVALIDATION_REQUIRED")
  check(s(tool, "owner_name") != s(a, "subject"), 403, "TOOL_INDEPENDENT_REVIEW_REQUIRED")
  let decision = s(input, "decision")
  check(["approve", "reject"].contains(decision), 422, "TOOL_DECISION_INVALID")
  let status = if decision == "approve" { "PROJECT_ACTIVE" } else { "REJECTED" }
  ignore(db("update bridge.dynamic_tools set status=$1::jsonb->>'status',previous_status='',reviewer=$1::jsonb->>'reviewer',review_comment=$1::jsonb->>'comment',reviewed_at=now(),updated=now() where id=($1::jsonb->>'id')::uuid", args={ "id": s(tool, "id"), "status": status, "reviewer": s(a, "subject"), "comment": s(input, "comment") }))
  event(s(a, "subject"), s(tool, "id"), "tool.review." + decision)
  tool_public(a, db("select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid", args={ "id": s(tool, "id") }))
}

///|
fn suspend_dynamic_tool(a : Json, input : Json) -> Json raise {
  exact(input, ["toolId", "comment"])
  console_only(a)
  let tool = db("select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department' for update", args={ "id": required(input, "toolId"), "department": s(a, "department") })
  check(tool != @json.null, 404, "TOOL_NOT_FOUND")
  check(s(tool, "binding") == s(a, "id") || allowed(a, "publish"), 403, "TOOL_MANAGE_DENIED")
  check(["TEMPORARY_ACTIVE", "PENDING_APPROVAL", "PROJECT_ACTIVE"].contains(s(tool, "status")), 409, "TOOL_STATE_INVALID")
  ignore(db("update bridge.dynamic_tools set status='SUSPENDED',review_comment=$1::jsonb->>'comment',updated=now() where id=($1::jsonb->>'id')::uuid", args={ "id": s(tool, "id"), "comment": s(input, "comment") }))
  event(s(a, "subject"), s(tool, "id"), "tool.suspended")
  tool_public(a, db("select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid", args={ "id": s(tool, "id") }))
}
