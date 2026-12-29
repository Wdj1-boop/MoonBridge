///|
/// Resolve and authorize a ReportSpec against the current actor. Every report
/// operation (preview, run, refresh, view, export, drilldown, schedule) goes
/// through this function so permissions are always recomputed server-side.

fn report_capability_scopes(capability : Json) -> Array[String] {
  match get(capability, "allowedDataScopes") {
    Array(_) => strings(get(capability, "allowedDataScopes"))
    _ =>
      if !s(capability, "defaultDataScope").is_empty() {
        [s(capability, "defaultDataScope")]
      } else {
        ["CURRENT_USER"]
      }
  }
}

///|
/// Resolve a metric/dimension code uniquely across all bound Agents. Two Agents
/// may declare the same code with different sources, permissions or grouping
/// rules; a spec-level code reference cannot be disambiguated, so fail closed
/// instead of letting the first bound Agent shadow the other.
fn report_find_unique_by_code(
  items : Array[Json],
  code : String,
  conflictCode : String,
) -> Json raise {
  let mut found = @json.null
  let mut matches = 0
  for item in items {
    if s(item, "code") == code {
      matches += 1
      if found == @json.null {
        found = item
      }
    }
  }
  check(matches <= 1, 422, conflictCode)
  found
}

///|
/// Capability filters stay scoped to the Agent that declared them. A shared
/// public field name may exist on several bound Agents with different source
/// mappings or permission scopes; keeping only the first definition let a
/// lower-scoped Agent shadow another Agent's descriptor and read its rows.
fn report_register_filter_def(
  filterDefs : Array[Json],
  filter : Json,
  agentId : String,
) -> Unit {
  let field = s(filter, "field")
  if report_find_filter_def(filterDefs, field, agentId) != @json.null {
    return
  }
  filterDefs.push({
    "field": field,
    "definition": filter,
    "agentId": agentId,
  })
}

///|
/// Resolve a filter descriptor only from the Agent whose source rows are being
/// read. Cross-Agent fallback would apply another Agent's source mapping and
/// bypass the owning descriptor's permission scope.
fn report_find_filter_def(
  filterDefs : Array[Json],
  field : String,
  agentId : String,
) -> Json {
  for item in filterDefs {
    if s(item, "field") == field && s(item, "agentId") == agentId {
      return item
    }
  }
  @json.null
}

///|
/// Evaluate a stored permission scope with fail-closed JSON typing. Optional
/// descriptor scopes (dimensions/filters) may be absent, null or empty; a
/// required metric scope must be a non-empty string. Any malformed legacy
/// value such as a number or array denies access instead of collapsing to an
/// empty scope through `s()` and becoming ungated.
fn report_scope_allowed(
  a : Json,
  scopeValue : Json,
  allowEmpty : Bool,
) -> Bool {
  match scopeValue {
    Json::Null => allowEmpty
    String(scope) =>
      if scope.is_empty() {
        allowEmpty
      } else {
        allowed(a, scope)
      }
    _ => false
  }
}

///|
/// Optional descriptor scope gate shared by dimension and filter whitelists.
fn report_descriptor_scope_allowed(a : Json, descriptor : Json) -> Bool {
  report_scope_allowed(a, get(descriptor, "permissionScope"), true)
}

///|
fn report_metric_interface_id(metric : Json, capability : Json) -> String {
  let source = s(metric, "sourceAgentCapability")
  let entities = arr(get(capability, "entities"))
  for entity in entities {
    if s(entity, "code") == source && !s(entity, "interfaceId").is_empty() {
      return s(entity, "interfaceId")
    }
  }
  if !s(metric, "entityCode").is_empty() {
    for entity in entities {
      if s(entity, "code") == s(metric, "entityCode") &&
        !s(entity, "interfaceId").is_empty() {
        return s(entity, "interfaceId")
      }
    }
  }
  if !source.is_empty() && !entities.iter().any(entity => s(entity, "code") == source) {
    return source
  }
  match get(capability, "sourceExecution") {
    String(text) => text
    Object(_) => s(get(capability, "sourceExecution"), "interfaceId")
    _ => ""
  }
}

///|
fn report_entity_for_metric(
  metric : Json,
  interfaceId : String,
  capability : Json,
) -> Json {
  let entities = arr(get(capability, "entities"))
  let entityCode = s(metric, "entityCode")
  if !entityCode.is_empty() {
    for entity in entities {
      if s(entity, "code") == entityCode {
        return join(entity, { "interfaceId": if s(entity, "interfaceId").is_empty() { interfaceId } else { s(entity, "interfaceId") } })
      }
    }
  }
  for entity in entities {
    if s(entity, "interfaceId") == interfaceId {
      return entity
    }
  }
  { "code": interfaceId, "label": interfaceId, "interfaceId": interfaceId }
}

///|
let report_sensitive_keywords : ReadOnlyArray[String] = [
  "password", "passwd", "secret", "token", "credential", "apikey",
  "api_key", "private_key", "connection_string",
]

///|
/// ASCII case-insensitive substring scan used by the sensitive-field fast
/// path. Both inputs are already known to be ASCII and `needle` is lowercase.
fn report_ascii_contains_ci(haystack : String, needle : String) -> Bool {
  let hlen = haystack.length()
  let nlen = needle.length()
  if nlen == 0 {
    return true
  }
  if nlen > hlen {
    return false
  }
  let mut start = 0
  while start + nlen <= hlen {
    let mut matched = true
    for offset in 0..<nlen {
      let mut hc = haystack[start + offset].to_int()
      if hc >= 65 && hc <= 90 {
        hc += 32
      }
      if hc != needle[offset].to_int() {
        matched = false
        break
      }
    }
    if matched {
      return true
    }
    start += 1
  }
  false
}

///|
fn report_sensitive_field(name : String) -> Bool {
  // Field names are overwhelmingly ASCII. Scan them in place without
  // allocating a lowercase copy or keyword array; anything containing a
  // non-ASCII code unit keeps the exact `to_lower` semantics below.
  let len = name.length()
  let mut ascii = true
  for index in 0..<len {
    if name[index].to_int() > 127 {
      ascii = false
      break
    }
  }
  if ascii {
    for keyword in report_sensitive_keywords {
      if report_ascii_contains_ci(name, keyword) {
        return true
      }
    }
    return false
  }
  let lower = name.to_lower()
  report_sensitive_keywords.iter().any(item => lower.contains(item))
}

///|
fn report_field_allowed(allowedFields : Array[String], name : String) -> Bool {
  if !report_safe_id(name) || report_sensitive_field(name) {
    return false
  }
  allowedFields.contains(name)
}

///|
/// Add a capability-derived field to the resolved field whitelist only when it
/// is a safe identifier and not sensitive. Field references from entities,
/// metrics, dimensions and filters go through the same predicate as explicit
/// `fields` so a sensitive source name never becomes an allowed column.
fn report_add_allowed_field(allowedFields : Array[String], field : String) -> Unit {
  if !field.is_empty() && report_safe_id(field) &&
    !report_sensitive_field(field) && !allowedFields.contains(field) {
    allowedFields.push(field)
  }
}

///|
/// Add a field to both the union whitelist and the owning Agent's whitelist.
/// Detail projection and historical dataset visibility must use the owning
/// Agent's list so a same-named field granted by another Agent cannot widen the
/// current source.
fn report_add_agent_field(
  allowedFields : Array[String],
  agentFields : Array[String],
  field : String,
) -> Unit {
  report_add_allowed_field(allowedFields, field)
  report_add_allowed_field(agentFields, field)
}

///|
fn report_agent_allowed_fields(
  allowedByAgent : Array[Json],
  agentId : String,
) -> Array[String] {
  for item in allowedByAgent {
    if s(item, "agentId") == agentId {
      return strings(get(item, "fields"))
    }
  }
  []
}

///|
fn report_policy_snapshot(a : Json) -> Json raise {
  let cfg = settings()
  {
    "bindingId": s(a, "id"),
    "subject": s(a, "subject"),
    "department": s(a, "department"),
    "epoch": n(a, "epoch"),
    "policyRevision": n(cfg, "revision"),
    "installation": s(cfg, "installation"),
    "computedAt": str(db("select to_jsonb(now())")),
  }
}

///|
fn report_resolve_spec(a : Json, spec : Json) -> Json raise {
  report_resolve_spec_memo(a, spec, Map([]))
}

///|
/// Memoized resolution for callers that resolve several run specs in one
/// request (for example the export list source re-authorization pass). The
/// memo caches only read-only lookups that depend on the single acting
/// identity `a` and the resolved JSON result for a scope type; callers must
/// create one memo per request/identity and never share it across requests.
/// Keys are prefixed: `agent:`, `interface:`, `time`, `datascope:`, `policy`.
fn report_resolve_spec_memo(
  a : Json,
  spec : Json,
  memo : Map[String, Json],
) -> Json raise {
  report_validate_spec_shape(spec)
  // 1. Resolve agents and report capabilities.
  let agentBindings = arr(get(spec, "agentBindings"))
  let agents : Array[Json] = []
  for binding in agentBindings {
    let agentId = s(binding, "agentId")
    let agentKey = "agent:" + agentId
    let agent = match memo.get(agentKey) {
      Some(row) => row
      None => {
        let row = db(
          "select to_jsonb(a) from bridge.agent_registry a where a.id=$1::jsonb->>'id' and a.status='active'",
          args={ "id": agentId },
        )
        memo[agentKey] = row
        row
      }
    }
    check(agent != @json.null, 403, "REPORT_AGENT_DENIED")
    let capability = get(agent, "report_capability")
    check(
      capability is Object(_) && flag(capability, "enabled"),
      403,
      "REPORT_AGENT_DENIED",
    )
    let scopes = strings(get(agent, "scopes"))
    check(!scopes.is_empty(), 403, "REPORT_AGENT_DENIED")
    check(
      scopes.iter().any(scope => allowed(a, scope)),
      403,
      "REPORT_AGENT_DENIED",
    )
    let declaredCapability = s(binding, "capability")
    agents.push({
      "agentId": agentId,
      "capability": if declaredCapability.is_empty() { "agent.report" } else { declaredCapability },
      "version": n(agent, "version"),
      "name": s(agent, "name"),
      "role": s(agent, "role"),
      "scopes": Json::array(scopes.map(x => Json::string(x))),
      "reportCapability": capability,
      "requestedVersion": get(binding, "version"),
    })
  }
  // 2. Collect metric, dimension and filter descriptors available from bound agents.
  let metricDefs : Array[Json] = []
  let dimensionDefs : Array[Json] = []
  let filterDefs : Array[Json] = []
  let allowedFields : Array[String] = []
  let allowedByAgent : Array[Json] = []
  for record in agents {
    let agentId = s(record, "agentId")
    let agentScopes = strings(get(record, "scopes"))
    let capability = get(record, "reportCapability")
    let localFields : Array[String] = []
    for field in strings(get(capability, "fields")) {
      report_add_agent_field(allowedFields, localFields, field)
    }
    for entity in arr(get(capability, "entities")) {
      for field in strings(get(entity, "fields")) {
        report_add_agent_field(allowedFields, localFields, field)
      }
      for key in [s(entity, "ownerField"), s(entity, "departmentField")] {
        report_add_agent_field(allowedFields, localFields, key)
      }
    }
    for metric in arr(get(capability, "metrics")) {
      // Keep every Agent's descriptor; code collisions are rejected at
      // resolution instead of silently keeping the first bound Agent.
      metricDefs.push({
        "code": s(metric, "code"),
        "metric": metric,
        "agentId": agentId,
        "agentScopes": Json::array(agentScopes.map(x => Json::string(x))),
        "reportCapability": capability,
      })
      let metricScope = s(metric, "permissionScope")
      let metricCode = s(metric, "code")
      if !metricScope.is_empty() && allowed(a, metricScope) &&
        metric_allowed(a, metricScope, metricCode) &&
        metric_allowed(a, s(metric, "sourceAgentCapability"), metricCode) {
        for field in [s(metric, "field"), s(metric, "timeField")] {
          report_add_agent_field(allowedFields, localFields, field)
        }
        match get(metric, "expression") {
          Object(_) => {
            for key in ["left", "right"] {
              report_add_agent_field(allowedFields, localFields, s(get(metric, "expression"), key))
            }
          }
          _ => ()
        }
      }
    }
    for dimension in arr(get(capability, "dimensions")) {
      dimensionDefs.push(join(dimension, {
        "agentId": agentId,
        "reportCapability": capability,
      }))
      if report_descriptor_scope_allowed(a, dimension) {
        report_add_agent_field(allowedFields, localFields, s(dimension, "sourceField"))
        match get(dimension, "sourceFields") {
          Object(fields) => {
            for _, value in fields {
              report_add_agent_field(allowedFields, localFields, str(value))
            }
          }
          _ => ()
        }
      }
    }
    for filter in arr(get(capability, "filters")) {
      report_register_filter_def(filterDefs, filter, agentId)
      if report_descriptor_scope_allowed(a, filter) {
        for key in [s(filter, "sourceField"), s(filter, "field")] {
          report_add_agent_field(allowedFields, localFields, key)
        }
        match get(filter, "sourceFields") {
          Object(fields) => {
            for _, value in fields {
              report_add_agent_field(allowedFields, localFields, str(value))
            }
          }
          _ => ()
        }
      }
    }
    allowedByAgent.push({
      "agentId": agentId,
      "fields": Json::array(localFields.map(x => Json::string(x))),
    })
  }
  // 3. Resolve data scope and re-check agent scope ceiling.
  let requestedScope = s(get(spec, "dataScope"), "type")
  for record in agents {
    let capability = get(record, "reportCapability")
    check(
      report_capability_scopes(capability).contains(requestedScope),
      403,
      "REPORT_DATA_SCOPE_DENIED",
    )
  }
  let scopeKey = "datascope:" + requestedScope
  let scopeSnapshot = match memo.get(scopeKey) {
    Some(value) => value
    None => {
      let value = report_data_scope_context(a, requestedScope)
      memo[scopeKey] = value
      value
    }
  }
  let permittedSubjects = strings(get(scopeSnapshot, "permittedSubjects"))
  let timeContext = match memo.get("time") {
    Some(value) => value
    None => {
      let value = report_time_context()
      memo["time"] = value
      value
    }
  }
  let policySnapshot = match memo.get("policy") {
    Some(value) => value
    None => {
      let value = report_policy_snapshot(a)
      memo["policy"] = value
      value
    }
  }
  // 4. Resolve filters against every Agent whose metrics are selected.
  let selectedMetricAgents : Array[String] = []
  for item in arr(get(spec, "metrics")) {
    let descriptor = report_find_unique_by_code(
      metricDefs,
      s(item, "code"),
      "REPORT_SPEC_INVALID",
    )
    if descriptor != @json.null {
      let agentId = s(descriptor, "agentId")
      if !selectedMetricAgents.contains(agentId) {
        selectedMetricAgents.push(agentId)
      }
    }
  }
  let resolvedFilters : Array[Json] = []
  for filter in arr(get(spec, "filters")) {
    let field = s(filter, "field")
    let operator_ = s(filter, "operator")
    check(report_filter_operators_list.contains(operator_), 422, "REPORT_FILTER_INVALID")
    for agentId in selectedMetricAgents {
      let descriptor = report_find_filter_def(filterDefs, field, agentId)
      check(descriptor != @json.null, 422, "REPORT_FILTER_INVALID")
      let definition = get(descriptor, "definition")
      let allowedOperators = report_filter_operators(definition)
      if !allowedOperators.is_empty() {
        check(allowedOperators.contains(operator_), 422, "REPORT_FILTER_INVALID")
      }
      check(
        report_descriptor_scope_allowed(a, definition),
        403,
        "REPORT_FILTER_DENIED",
      )
    }
    let value = report_resolve_filter_value(
      get(filter, "value"),
      operator_,
      a,
      timeContext,
      permittedSubjects,
    )
    resolvedFilters.push({
      "field": field,
      "operator": operator_,
      "value": value,
    })
  }
  // 5. Resolve metrics and their Agent interface bindings.
  let resolvedMetrics : Array[Json] = []
  for item in arr(get(spec, "metrics")) {
    let code = s(item, "code")
    let descriptor = report_find_unique_by_code(
      metricDefs,
      code,
      "REPORT_SPEC_INVALID",
    )
    check(descriptor != @json.null, 422, "REPORT_METRIC_UNAVAILABLE")
    let metric = get(descriptor, "metric")
    check(s(item, "aggregation") == s(metric, "aggregation"), 422, "REPORT_SPEC_INVALID")
    let permissionScope = match get(metric, "permissionScope") {
      String(scope) if !scope.is_empty() => {
        check(allowed(a, scope), 403, "REPORT_METRIC_DENIED")
        scope
      }
      _ => {
        check(false, 403, "REPORT_METRIC_DENIED")
        ""
      }
    }
    let agentId = s(descriptor, "agentId")
    let agentScopes = strings(get(descriptor, "agentScopes"))
    let capability = get(descriptor, "reportCapability")
    check(
      metric_allowed(a, permissionScope, code) &&
      metric_allowed(a, s(metric, "sourceAgentCapability"), code),
      403,
      "REPORT_METRIC_DENIED",
    )
    let interfaceId = report_metric_interface_id(metric, capability)
    check(!interfaceId.is_empty(), 422, "REPORT_METRIC_UNAVAILABLE")
    let interfaceKey = "interface:" + interfaceId
    let interfaceRow = match memo.get(interfaceKey) {
      Some(row) => row
      None => {
        let row = db(
          "select to_jsonb(i)||jsonb_build_object('service_status',s.status,'service_name',s.name) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active' and i.action='read'",
          args={ "id": interfaceId },
        )
        memo[interfaceKey] = row
        row
      }
    }
    check(interfaceRow != @json.null, 422, "REPORT_METRIC_UNAVAILABLE")
    let interfaceScope = s(interfaceRow, "scope")
    check(agentScopes.contains(interfaceScope), 403, "REPORT_AGENT_DENIED")
    check(allowed(a, interfaceScope), 403, "REPORT_METRIC_DENIED")
    check(metric_allowed(a, interfaceScope, code), 403, "REPORT_METRIC_DENIED")
    let entity = report_entity_for_metric(metric, interfaceId, capability)
    resolvedMetrics.push({
      "code": code,
      "aggregation": s(metric, "aggregation"),
      "metric": metric,
      "agentId": agentId,
      "agentScopes": Json::array(agentScopes.map(x => Json::string(x))),
      "sourceAllowedFields": Json::array(
        report_agent_allowed_fields(allowedByAgent, agentId).map(x => Json::string(x)),
      ),
      "interfaceId": interfaceId,
      "interface": interfaceRow,
      "entity": entity,
      "reportCapability": capability,
    })
  }
  // 6. Resolve dimensions.
  let resolvedDimensions : Array[Json] = []
  for item in arr(get(spec, "dimensions")) {
    let code = str(item)
    let descriptor = report_find_unique_by_code(
      dimensionDefs,
      code,
      "REPORT_SPEC_INVALID",
    )
    check(descriptor != @json.null, 422, "REPORT_DIMENSION_UNAVAILABLE")
    check(
      report_descriptor_scope_allowed(a, descriptor),
      403,
      "REPORT_DIMENSION_DENIED",
    )
    check(get(descriptor, "groupable") != Json::boolean(false), 422, "REPORT_DIMENSION_NOT_GROUPABLE")
    resolvedDimensions.push({
      "code": code,
      "dimension": descriptor,
    })
  }
  // 7. Validate TABLE columns against allowed fields, metrics and dimensions.
  let selectedMetricCodes = arr(get(spec, "metrics")).map(item => s(item, "code"))
  let selectedDimensionCodes = arr(get(spec, "dimensions")).map(str)
  for visualization in arr(get(spec, "visualizations")) {
    if s(visualization, "type") == "TABLE" {
      for item in arr(get(visualization, "columns")) {
        let column = str(item)
        let known = selectedMetricCodes.contains(column) ||
          selectedDimensionCodes.contains(column) ||
          report_field_allowed(allowedFields, column)
        check(known, 422, "REPORT_FIELD_DENIED")
      }
    }
  }
  // 8. Build normalized, resolved ReportSpec and execution context.
  let resolvedBindings : Array[Json] = []
  for record in agents {
    resolvedBindings.push({
      "agentId": s(record, "agentId"),
      "capability": s(record, "capability"),
      "version": n(record, "version"),
    })
  }
  let normalizedMetrics : Array[Json] = []
  for item in arr(get(spec, "metrics")) {
    normalizedMetrics.push({
      "code": s(item, "code"),
      "aggregation": s(item, "aggregation"),
    })
  }
  let normalizedDimensions = selectedDimensionCodes.map(code => Json::string(code))
  let resolvedSpec : Json = {
    "schemaVersion": REPORT_SCHEMA_VERSION,
    "name": s(spec, "name"),
    "description": s(spec, "description"),
    "agentBindings": Json::array(resolvedBindings),
    "dataScope": { "type": requestedScope },
    "filters": Json::array(resolvedFilters),
    "metrics": Json::array(normalizedMetrics),
    "dimensions": Json::array(normalizedDimensions),
    "visualizations": get(spec, "visualizations"),
    "comparisons": if get(spec, "comparisons") == @json.null { [] } else { get(spec, "comparisons") },
  }
  {
    "spec": resolvedSpec,
    "agents": Json::array(agents),
    "metrics": Json::array(resolvedMetrics),
    "dimensions": Json::array(resolvedDimensions),
    "filterDefinitions": Json::array(filterDefs),
    "allowedFields": Json::array(allowedFields.map(x => Json::string(x))),
    "dataScope": scopeSnapshot,
    "timeContext": timeContext,
    "policy": policySnapshot,
  }
}

///|
fn report_context_schedule_allowed(context : Json) -> Bool {
  let agents = arr(get(context, "agents"))
  if agents.is_empty() {
    return false
  }
  for agent in agents {
    let capability = get(agent, "reportCapability")
    if !(capability is Object(_)) || !flag(capability, "scheduleAllowed") {
      return false
    }
  }
  true
}

///|
fn report_context_export_allowed(context : Json) -> Bool {
  let agents = arr(get(context, "agents"))
  if agents.is_empty() {
    return false
  }
  for agent in agents {
    let capability = get(agent, "reportCapability")
    if capability is Object(_) && get(capability, "exportAllowed") == Json::boolean(false) {
      return false
    }
  }
  for metric in arr(get(context, "metrics")) {
    if get(get(metric, "metric"), "exportable") == Json::boolean(false) {
      return false
    }
  }
  true
}

///|
fn report_context_has_drilldown(context : Json) -> Bool {
  for item in arr(get(context, "dimensions")) {
    let descriptor = get(item, "dimension")
    if descriptor is Object(_) &&
      get(descriptor, "drilldownAllowed") != Json::boolean(false) {
      return true
    }
  }
  false
}
///|
/// Raw fields visible in a stored dataset must be authorized for every selected
/// metric source. Detail rows originate from a single primary source, but the
/// stored run does not retain which Agent produced them when a partial failure
/// changes the first successful metric; intersecting source-scoped fields is the
/// only fail-closed union that cannot resurrect a revoked field through a
/// same-named grant from another Agent. Contexts resolved before per-Agent
/// whitelists existed fall back to the union list.
fn report_context_source_allowed_fields(context : Json) -> Array[String] {
  if !(context is Object(_)) {
    return []
  }
  let metrics = arr(get(context, "metrics"))
  let mut found = false
  let mut result : Array[String] = []
  for item in metrics {
    match get(item, "sourceAllowedFields") {
      Array(_) => {
        let fields = strings(get(item, "sourceAllowedFields"))
        if !found {
          found = true
          result = fields
        } else {
          let kept : Array[String] = []
          for field in result {
            if fields.contains(field) {
              kept.push(field)
            }
          }
          result = kept
        }
      }
      _ => ()
    }
  }
  if found {
    result
  } else {
    strings(get(context, "allowedFields"))
  }
}

///|
/// Keys a stored report dataset row may expose under the current resolved
/// context: currently allowed capability fields plus selected metric and
/// dimension codes. It is deliberately rebuilt from the live context so a
/// capability field removal immediately hides historical extra columns.
fn report_visible_dataset_keys(context : Json) -> Array[String] {
  let keys : Array[String] = []
  if !(context is Object(_)) {
    return keys
  }
  let seen : Map[String, Bool] = Map([])
  for field in report_context_source_allowed_fields(context) {
    if report_safe_id(field) && !report_sensitive_field(field) &&
      !seen.contains(field) {
      seen[field] = true
      keys.push(field)
    }
  }
  for item in arr(get(context, "metrics")) {
    let code = s(item, "code")
    if !code.is_empty() && !seen.contains(code) {
      seen[code] = true
      keys.push(code)
    }
  }
  for item in arr(get(context, "dimensions")) {
    let code = s(item, "code")
    if !code.is_empty() && !seen.contains(code) {
      seen[code] = true
      keys.push(code)
    }
  }
  keys
}

///|
/// Hash-set view of `report_visible_dataset_keys`, so row, schema and column
/// checks test membership once per field instead of scanning the key array for
/// every field of every row.
fn report_visible_dataset_key_set(context : Json) -> Map[String, Bool] {
  let allowed : Map[String, Bool] = Map([])
  for key in report_visible_dataset_keys(context) {
    allowed[key] = true
  }
  allowed
}

///|
fn report_dataset_row_visible(row_ : Json, allowed : Map[String, Bool]) -> Json {
  if row_ is Object(_) {
    let mut allVisible = true
    for key, _ in obj(row_) {
      if !allowed.contains(key) {
        allVisible = false
        break
      }
    }
    if allVisible {
      // Every key is authorized: the immutable projection equals the source
      // object (same keys, same insertion order), so reuse it instead of
      // allocating a per-row Map.
      return row_
    }
    let projected : Map[String, Json] = Map([])
    for key, value in obj(row_) {
      if allowed.contains(key) {
        projected[key] = value
      }
    }
    return Json::object(projected)
  }
  Json::object(Map([]))
}

///|
fn report_dataset_rows_visible(rows : Array[Json], context : Json) -> Array[Json] {
  let allowed = report_visible_dataset_key_set(context)
  let output : Array[Json] = []
  for row_ in rows {
    output.push(report_dataset_row_visible(row_, allowed))
  }
  output
}

///|
/// Filters `rows` by `dimension == value`, applies field visibility and
/// returns `(totalVisible, pageRows)`. Equivalent to filtering, projecting the
/// whole array with `report_dataset_rows_visible` and then slicing with
/// `report_page_items`, but it never allocates the intermediate arrays and
/// only projects the rows that land on the requested page.
fn report_dataset_rows_visible_page(
  rows : Array[Json],
  context : Json,
  dimension : String,
  value : String,
  page : Int32,
  pageSize : Int32,
) -> (Int32, Array[Json]) {
  let allowed = report_visible_dataset_key_set(context)
  let output : Array[Json] = []
  let normalizedPage = if page < 1 { 1 } else { page }
  if pageSize <= 0 {
    let mut total = 0
    for row_ in rows {
      if report_value_text(get(row_, dimension)) != value {
        continue
      }
      total += 1
    }
    return (total, output)
  }
  let start = report_page_offset(normalizedPage, pageSize)
  let mut total = 0
  for row_ in rows {
    if report_value_text(get(row_, dimension)) != value {
      continue
    }
    if total >= start && output.length() < pageSize {
      output.push(report_dataset_row_visible(row_, allowed))
    }
    total += 1
  }
  (total, output)
}

///|
fn report_dataset_schema_visible(schema : Json, context : Json) -> Json {
  let allowed = report_visible_dataset_key_set(context)
  let columns : Array[Json] = []
  if schema is Array(items) {
    for item in items {
      if allowed.contains(s(item, "key")) {
        columns.push(item)
      }
    }
  }
  Json::array(columns)
}

fn report_detail_datasets_visible(items : Json, context : Json) -> Json {
  if !(items is Array(_)) { return Json::array([]) }
  let visible : Array[Json] = []
  for item in arr(items) {
    visible.push(join(item, {
      "rows": Json::array(report_dataset_rows_visible(arr(get(item, "rows")), context)),
      "schema": report_dataset_schema_visible(get(item, "schema"), context),
    }))
  }
  Json::array(visible)
}

///|
fn report_dataset_rows_within_context(rows : Array[Json], context : Json) -> Bool {
  let allowed = report_visible_dataset_key_set(context)
  if allowed.is_empty() {
    return rows.is_empty()
  }
  for row_ in rows {
    if row_ is Object(_) {
      for key, _ in obj(row_) {
        if !allowed.contains(key) {
          return false
        }
      }
    } else {
      return false
    }
  }
  true
}

///|
fn report_dataset_schema_within_context(schema : Json, context : Json) -> Bool {
  let allowed = report_visible_dataset_key_set(context)
  if schema is Array(items) {
    for item in items {
      let key = s(item, "key")
      if key.is_empty() || !allowed.contains(key) {
        return false
      }
    }
  }
  true
}

///|
fn report_dataset_visible_unit_metadata(unitMeta : Json, context : Json) -> Json {
  if unitMeta is Object(_) {
    let allowed : Json = if context is Object(_) {
      Json::array(
        report_context_source_allowed_fields(context).map(x => Json::string(x)),
      )
    } else {
      Json::array([])
    }
    join(unitMeta, { "allowedFields": allowed })
  } else {
    unitMeta
  }
}
///|
fn report_columns_within_context(columns : Array[String], context : Json) -> Bool {
  let allowed = report_visible_dataset_key_set(context)
  for column in columns {
    if !allowed.contains(column) {
      return false
    }
  }
  true
}
///|
/// Compare a run's stored data-scope snapshot with the scope resolved from the
/// current identity. Returns true only when the current scope still covers
/// every row the stored scope covered; a narrowed, changed, unknown or missing
/// snapshot returns false so historical datasets, drilldowns and exports fail
/// closed until the report is regenerated under the current permissions.
fn report_data_scope_covers(stored : Json, current : Json) -> Bool {
  if !(stored is Object(_)) || !(current is Object(_)) {
    return false
  }
  let storedDepartment = s(stored, "department")
  let currentDepartment = s(current, "department")
  if storedDepartment.is_empty() || currentDepartment.is_empty() ||
    storedDepartment != currentDepartment {
    return false
  }
  let storedPolicy = s(stored, "rowPolicy")
  let currentPolicy = s(current, "rowPolicy")
  if currentPolicy == "CURRENT_DEPARTMENT" {
    return [
      "CURRENT_DEPARTMENT", "CURRENT_USER_ONLY", "AUTHORIZED_SUBORDINATES",
    ].contains(storedPolicy)
  }
  let storedSubjects : Array[String] = if storedPolicy == "CURRENT_USER_ONLY" {
    [s(stored, "subjectId")]
  } else if storedPolicy == "AUTHORIZED_SUBORDINATES" {
    strings(get(stored, "permittedSubjects"))
  } else {
    // Department-wide, unknown or missing snapshots are not covered by a
    // narrower subject-level policy.
    return false
  }
  let currentSubjects : Array[String] = if currentPolicy == "CURRENT_USER_ONLY" {
    [s(current, "subjectId")]
  } else if currentPolicy == "AUTHORIZED_SUBORDINATES" {
    strings(get(current, "permittedSubjects"))
  } else {
    return false
  }
  for subject in storedSubjects {
    if subject.is_empty() || !currentSubjects.contains(subject) {
      return false
    }
  }
  true
}
