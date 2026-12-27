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
fn report_find_by_code(items : Array[Json], code : String) -> Json {
  for item in items {
    if s(item, "code") == code {
      return item
    }
  }
  @json.null
}

///|
fn report_find_by_field(items : Array[Json], field : String) -> Json {
  for item in items {
    if s(item, "field") == field {
      return item
    }
  }
  @json.null
}

///|
/// Capability filters are keyed by their public `field`; duplicate fields across
/// bound Agents keep the first definition so runtime lookups and validation see
/// one canonical descriptor.
fn report_register_filter_def(
  filterDefs : Array[Json],
  filter : Json,
  agentId : String,
) -> Unit {
  let field = s(filter, "field")
  if report_find_by_field(filterDefs, field) != @json.null {
    return
  }
  filterDefs.push({
    "field": field,
    "definition": filter,
    "agentId": agentId,
  })
}

///|
/// Optional descriptor permission scopes are fail-open only when absent; a
/// configured scope must be held by the caller before the descriptor's source
/// fields may enter the detail/export field whitelist.
fn report_field_scope_allowed(a : Json, scope : String) -> Bool {
  scope.is_empty() || allowed(a, scope)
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
fn report_sensitive_field(name : String) -> Bool {
  let lower = name.to_lower()
  [
    "password", "passwd", "secret", "token", "credential", "apikey",
    "api_key", "private_key", "connection_string",
  ].iter().any(item => lower.contains(item))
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
  report_validate_spec_shape(spec)
  // 1. Resolve agents and report capabilities.
  let agentBindings = arr(get(spec, "agentBindings"))
  let agents : Array[Json] = []
  for binding in agentBindings {
    let agentId = s(binding, "agentId")
    let agent = db(
      "select to_jsonb(a) from bridge.agent_registry a where a.id=$1::jsonb->>'id' and a.status='active'",
      args={ "id": agentId },
    )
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
  for record in agents {
    let agentId = s(record, "agentId")
    let agentScopes = strings(get(record, "scopes"))
    let capability = get(record, "reportCapability")
    for field in strings(get(capability, "fields")) {
      report_add_allowed_field(allowedFields, field)
    }
    for entity in arr(get(capability, "entities")) {
      for field in strings(get(entity, "fields")) {
        report_add_allowed_field(allowedFields, field)
      }
      for key in [s(entity, "ownerField"), s(entity, "departmentField")] {
        report_add_allowed_field(allowedFields, key)
      }
    }
    for metric in arr(get(capability, "metrics")) {
      if report_find_by_code(metricDefs, s(metric, "code")) == @json.null {
        metricDefs.push({
          "code": s(metric, "code"),
          "metric": metric,
          "agentId": agentId,
          "agentScopes": Json::array(agentScopes.map(x => Json::string(x))),
          "reportCapability": capability,
        })
      }
      let metricScope = s(metric, "permissionScope")
      let metricCode = s(metric, "code")
      if !metricScope.is_empty() && allowed(a, metricScope) &&
        metric_allowed(a, metricScope, metricCode) &&
        metric_allowed(a, s(metric, "sourceAgentCapability"), metricCode) {
        for field in [s(metric, "field"), s(metric, "timeField")] {
          report_add_allowed_field(allowedFields, field)
        }
        match get(metric, "expression") {
          Object(_) => {
            for key in ["left", "right"] {
              report_add_allowed_field(allowedFields, s(get(metric, "expression"), key))
            }
          }
          _ => ()
        }
      }
    }
    for dimension in arr(get(capability, "dimensions")) {
      if report_find_by_code(dimensionDefs, s(dimension, "code")) == @json.null {
        dimensionDefs.push(join(dimension, {
          "agentId": agentId,
          "reportCapability": capability,
        }))
      }
      if report_field_scope_allowed(a, s(dimension, "permissionScope")) {
        report_add_allowed_field(allowedFields, s(dimension, "sourceField"))
        match get(dimension, "sourceFields") {
          Object(fields) => {
            for _, value in fields {
              report_add_allowed_field(allowedFields, str(value))
            }
          }
          _ => ()
        }
      }
    }
    for filter in arr(get(capability, "filters")) {
      report_register_filter_def(filterDefs, filter, agentId)
      if report_field_scope_allowed(a, s(filter, "permissionScope")) {
        for key in [s(filter, "sourceField"), s(filter, "field")] {
          report_add_allowed_field(allowedFields, key)
        }
        match get(filter, "sourceFields") {
          Object(fields) => {
            for _, value in fields {
              report_add_allowed_field(allowedFields, str(value))
            }
          }
          _ => ()
        }
      }
    }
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
  let scopeSnapshot = report_data_scope_context(a, requestedScope)
  let permittedSubjects = strings(get(scopeSnapshot, "permittedSubjects"))
  let timeContext = report_time_context()
  // 4. Resolve filters.
  let resolvedFilters : Array[Json] = []
  for filter in arr(get(spec, "filters")) {
    let field = s(filter, "field")
    let descriptor = report_find_by_field(filterDefs, field)
    check(descriptor != @json.null, 422, "REPORT_FILTER_INVALID")
    let definition = get(descriptor, "definition")
    let operator_ = s(filter, "operator")
    let allowedOperators = report_filter_operators(definition)
    if !allowedOperators.is_empty() {
      check(allowedOperators.contains(operator_), 422, "REPORT_FILTER_INVALID")
    }
    check(report_filter_operators_list.contains(operator_), 422, "REPORT_FILTER_INVALID")
    let permissionScope = s(definition, "permissionScope")
    if !permissionScope.is_empty() {
      check(allowed(a, permissionScope), 403, "REPORT_FILTER_DENIED")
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
    let descriptor = report_find_by_code(metricDefs, code)
    check(descriptor != @json.null, 422, "REPORT_METRIC_UNAVAILABLE")
    let metric = get(descriptor, "metric")
    check(s(item, "aggregation") == s(metric, "aggregation"), 422, "REPORT_SPEC_INVALID")
    let permissionScope = s(metric, "permissionScope")
    let agentId = s(descriptor, "agentId")
    let agentScopes = strings(get(descriptor, "agentScopes"))
    let capability = get(descriptor, "reportCapability")
    check(allowed(a, permissionScope), 403, "REPORT_METRIC_DENIED")
    check(
      metric_allowed(a, permissionScope, code) &&
      metric_allowed(a, s(metric, "sourceAgentCapability"), code),
      403,
      "REPORT_METRIC_DENIED",
    )
    let interfaceId = report_metric_interface_id(metric, capability)
    check(!interfaceId.is_empty(), 422, "REPORT_METRIC_UNAVAILABLE")
    let interfaceRow = db(
      "select to_jsonb(i)||jsonb_build_object('service_status',s.status,'service_name',s.name) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active' and i.action='read'",
      args={ "id": interfaceId },
    )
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
    let descriptor = report_find_by_code(dimensionDefs, code)
    check(descriptor != @json.null, 422, "REPORT_DIMENSION_UNAVAILABLE")
    let permissionScope = s(descriptor, "permissionScope")
    if !permissionScope.is_empty() {
      check(allowed(a, permissionScope), 403, "REPORT_DIMENSION_DENIED")
    }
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
    "policy": report_policy_snapshot(a),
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
/// Keys a stored report dataset row may expose under the current resolved
/// context: currently allowed capability fields plus selected metric and
/// dimension codes. It is deliberately rebuilt from the live context so a
/// capability field removal immediately hides historical extra columns.
fn report_visible_dataset_keys(context : Json) -> Array[String] {
  let keys : Array[String] = []
  if !(context is Object(_)) {
    return keys
  }
  for field in strings(get(context, "allowedFields")) {
    if report_safe_id(field) && !report_sensitive_field(field) &&
      !keys.contains(field) {
      keys.push(field)
    }
  }
  for item in arr(get(context, "metrics")) {
    let code = s(item, "code")
    if !code.is_empty() && !keys.contains(code) {
      keys.push(code)
    }
  }
  for item in arr(get(context, "dimensions")) {
    let code = s(item, "code")
    if !code.is_empty() && !keys.contains(code) {
      keys.push(code)
    }
  }
  keys
}

///|
fn report_dataset_row_visible(row_ : Json, keys : Array[String]) -> Json {
  let projected : Map[String, Json] = Map([])
  if row_ is Object(_) {
    for key, value in obj(row_) {
      if keys.contains(key) {
        projected[key] = value
      }
    }
  }
  Json::object(projected)
}

///|
fn report_dataset_rows_visible(rows : Array[Json], context : Json) -> Array[Json] {
  let keys = report_visible_dataset_keys(context)
  let output : Array[Json] = []
  for row_ in rows {
    output.push(report_dataset_row_visible(row_, keys))
  }
  output
}

///|
fn report_dataset_schema_visible(schema : Json, context : Json) -> Json {
  let keys = report_visible_dataset_keys(context)
  let columns : Array[Json] = []
  if schema is Array(items) {
    for item in items {
      if keys.contains(s(item, "key")) {
        columns.push(item)
      }
    }
  }
  Json::array(columns)
}

///|
fn report_dataset_rows_within_context(rows : Array[Json], context : Json) -> Bool {
  let keys = report_visible_dataset_keys(context)
  if keys.is_empty() {
    return rows.is_empty()
  }
  for row_ in rows {
    if row_ is Object(_) {
      for key, _ in obj(row_) {
        if !keys.contains(key) {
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
  let keys = report_visible_dataset_keys(context)
  if schema is Array(items) {
    for item in items {
      let key = s(item, "key")
      if key.is_empty() || !keys.contains(key) {
        return false
      }
    }
  }
  true
}

///|
fn report_dataset_visible_unit_metadata(unitMeta : Json, context : Json) -> Json {
  if unitMeta is Object(_) {
    let allowed : Json = if get(context, "allowedFields") is Array(_) {
      get(context, "allowedFields")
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
  let keys = report_visible_dataset_keys(context)
  for column in columns {
    if !keys.contains(column) {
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
