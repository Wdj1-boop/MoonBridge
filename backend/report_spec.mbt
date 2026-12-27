///|
/// ReportSpec standard library. The report engine never accepts SQL, URLs,
/// HTML/scripts, arbitrary expressions or client supplied permission fields.

const REPORT_SCHEMA_VERSION : String = "moonbridge.report/v1"

///|
let report_chart_types : ReadOnlyArray[String] = [
  "KPI", "LINE", "BAR", "TABLE", "AREA", "PIE",
]

///|
let report_data_scopes : ReadOnlyArray[String] = [
  "CURRENT_USER", "CURRENT_DEPARTMENT", "AUTHORIZED_SUBORDINATES",
]

///|
let report_aggregations : ReadOnlyArray[String] = [
  "COUNT", "SUM", "AVG", "MAX", "MIN", "DISTINCT_COUNT",
]

///|
let report_filter_operators_list : ReadOnlyArray[String] = [
  "BETWEEN", "EQ", "NE", "IN", "GTE", "LTE", "GT", "LT", "CONTAINS",
]

///|
let report_variables : ReadOnlyArray[String] = [
  "currentUser", "currentDepartment", "authorizedSubordinates",
  "currentYear", "currentYearStart", "currentYearEnd", "currentMonth",
  "currentMonthStart", "currentMonthEnd", "nextMonthStart", "currentDate",
  "previousYearStart", "previousYearEnd", "previousMonthStart",
]

///|
let report_forbidden_tokens : ReadOnlyArray[String] = [
  "<script", "</", "<html", "<iframe", "<img", "javascript:", "vbscript:",
  "data:text", "http://", "https://", "file://", "ftp://", "select ",
  "insert into", "update ", "delete from", "drop ", "alter ", "truncate ",
  "create table", "union select", "/*", "*/", "../", "..\\", "\\",
  "onerror=", "onload=", "eval(", "exec(", "system(",
]

///|
fn report_safe_id(value : String) -> Bool {
  if value.is_empty() || value.length() > 120 {
    return false
  }
  let mut has_name = false
  for c in value.to_array() {
    let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' || c == ':'
    if !ok {
      return false
    }
    if c != '.' && c != ':' && c != '-' && c != '_' {
      has_name = true
    }
  }
  has_name
}

///|
fn report_count_occurrences(value : String, needle : String) -> Int32 {
  value.split(needle).count() - 1
}

///|
fn report_variables_ok(value : String) -> Bool {
  let opens = report_count_occurrences(value, "{{")
  let closes = report_count_occurrences(value, "}}")
  if opens != closes {
    return false
  }
  if opens == 0 {
    return true
  }
  let parts = value.split("{{").to_array()
  if parts.is_empty() || parts[0].contains("}}") {
    return false
  }
  for i in 1..<parts.length() {
    let part = parts[i].to_owned()
    let closed = part.split("}}").to_array()
    if closed.length() < 2 {
      return false
    }
    let name = closed[0].trim().to_owned()
    if !report_variables.contains(name) {
      return false
    }
    if closed.length() > 2 && closed[1].contains("}}") {
      return false
    }
  }
  true
}

///|
fn report_validate_text(
  value : String,
  limit : Int32,
  allow_vars~ : Bool = false,
) -> Unit raise {
  check(value.length() <= limit, 422, "REPORT_SPEC_INVALID")
  for c in value.to_array() {
    let code = c.to_int()
    check(
      code >= 32 || c == '\n' || c == '\t' || c == '\r',
      422,
      "REPORT_SPEC_INVALID",
    )
  }
  let lower = value.to_lower()
  for token in report_forbidden_tokens {
    check(!lower.contains(token), 422, "REPORT_SPEC_FORBIDDEN")
  }
  if allow_vars {
    check(report_variables_ok(value), 422, "REPORT_SPEC_INVALID")
  } else {
    check(
      !value.contains("{{") && !value.contains("}}"),
      422,
      "REPORT_SPEC_FORBIDDEN",
    )
  }
}

///|
fn report_time_context() -> Json raise {
  db(
    (
      #|select jsonb_build_object(
      #| 'currentDate',to_char(now() at time zone 'Asia/Shanghai','YYYY-MM-DD'),
      #| 'currentYear',to_char(now() at time zone 'Asia/Shanghai','YYYY'),
      #| 'currentMonth',to_char(now() at time zone 'Asia/Shanghai','YYYY-MM'),
      #| 'currentYearStart',to_char(date_trunc('year',now() at time zone 'Asia/Shanghai'),'YYYY-MM-DD"T"HH24:MI:SS')||'+08:00',
      #| 'currentYearEnd',to_char(date_trunc('year',now() at time zone 'Asia/Shanghai')+interval '1 year','YYYY-MM-DD"T"HH24:MI:SS')||'+08:00',
      #| 'currentMonthStart',to_char(date_trunc('month',now() at time zone 'Asia/Shanghai'),'YYYY-MM-DD"T"HH24:MI:SS')||'+08:00',
      #| 'currentMonthEnd',to_char(date_trunc('month',now() at time zone 'Asia/Shanghai')+interval '1 month','YYYY-MM-DD"T"HH24:MI:SS')||'+08:00',
      #| 'nextMonthStart',to_char(date_trunc('month',now() at time zone 'Asia/Shanghai')+interval '1 month','YYYY-MM-DD"T"HH24:MI:SS')||'+08:00',
      #| 'previousYearStart',to_char(date_trunc('year',now() at time zone 'Asia/Shanghai')-interval '1 year','YYYY-MM-DD"T"HH24:MI:SS')||'+08:00',
      #| 'previousYearEnd',to_char(date_trunc('year',now() at time zone 'Asia/Shanghai'),'YYYY-MM-DD"T"HH24:MI:SS')||'+08:00',
      #| 'previousMonthStart',to_char(date_trunc('month',now() at time zone 'Asia/Shanghai')-interval '1 month','YYYY-MM-DD"T"HH24:MI:SS')||'+08:00'
      #|)
    ),
  )
}

///|
fn report_variable_value(
  name : String,
  a : Json,
  ctx : Json,
  subjects : Array[String],
) -> String? {
  match name {
    "currentUser" => Some(s(a, "subject"))
    "currentDepartment" => Some(s(a, "department"))
    "authorizedSubordinates" => Some(subjects.join(","))
    "currentYear" => Some(s(ctx, "currentYear"))
    "currentYearStart" => Some(s(ctx, "currentYearStart"))
    "currentYearEnd" => Some(s(ctx, "currentYearEnd"))
    "currentMonth" => Some(s(ctx, "currentMonth"))
    "currentMonthStart" => Some(s(ctx, "currentMonthStart"))
    "currentMonthEnd" => Some(s(ctx, "currentMonthEnd"))
    "previousMonthStart" => Some(s(ctx, "previousMonthStart"))
    "nextMonthStart" => Some(s(ctx, "nextMonthStart"))
    "currentDate" => Some(s(ctx, "currentDate"))
    "previousYearStart" => Some(s(ctx, "previousYearStart"))
    "previousYearEnd" => Some(s(ctx, "previousYearEnd"))
    _ => None
  }
}

///|
/// Resolves every validated `{{ variable }}` token, tolerating whitespace just
/// inside the braces exactly as `report_variables_ok` accepts it. Unknown or
/// malformed tokens are preserved verbatim instead of silently disappearing.
fn report_resolve_variables(
  value : String,
  a : Json,
  ctx : Json,
  subjects : Array[String],
) -> String {
  if !value.contains("{{") || !value.contains("}}") {
    return value
  }
  let parts = value.split("{{").to_array()
  if parts.is_empty() {
    return value
  }
  let out = StringBuilder()
  out.write_string(parts[0].to_owned())
  for i in 1..<parts.length() {
    let part = parts[i].to_owned()
    let closed = part.split("}}").to_array()
    if closed.length() < 2 {
      out.write_string("{{")
      out.write_string(part)
      continue
    }
    let rawName = closed[0].to_owned()
    match report_variable_value(rawName.trim().to_owned(), a, ctx, subjects) {
      Some(resolved) => out.write_string(resolved)
      None => {
        out.write_string("{{")
        out.write_string(rawName)
        out.write_string("}}")
      }
    }
    for j in 1..<closed.length() {
      if j > 1 {
        out.write_string("}}")
      }
      out.write_string(closed[j].to_owned())
    }
  }
  out.to_string()
}

///|
fn report_parse_double(text : String) -> Double {
  let trimmed = text.trim()
  if trimmed.is_empty() {
    return 0.0
  }
  let chars = trimmed.to_array()
  let mut index = 0
  let mut negative = false
  if index < chars.length() && (chars[index] == '-' || chars[index] == '+') {
    negative = chars[index] == '-'
    index += 1
  }
  let mut whole = 0.0
  let mut any = false
  while index < chars.length() && chars[index] >= '0' && chars[index] <= '9' {
    whole = whole * 10.0 + (chars[index].to_int() - 48).to_double()
    index += 1
    any = true
  }
  let mut fraction = 0.0
  let mut scale = 1.0
  if index < chars.length() && chars[index] == '.' {
    index += 1
    while index < chars.length() && chars[index] >= '0' && chars[index] <= '9' {
      scale *= 10.0
      fraction = fraction * 10.0 + (chars[index].to_int() - 48).to_double()
      index += 1
      any = true
    }
  }
  if !any {
    return 0.0
  }
  let value = whole + fraction / scale
  if negative {
    -value
  } else {
    value
  }
}

///|
fn report_json_double(value : Json) -> Double {
  match value {
    Number(x, ..) => x
    String(text) => report_parse_double(text)
    True => 1.0
    _ => 0.0
  }
}

///|
/// Round a scaled value using Int64: fixed-point formatting multiplies by up to
/// 10^6, so an Int32 result silently clamped every KPI above ~21.47M (currency,
/// 2 decimals) or ~2147.48 (anomaly baselines, 6 decimals).
fn report_round_int(value : Double) -> Int64 {
  if value >= 0.0 {
    (value + 0.5).to_int64()
  } else {
    -((-value + 0.5).to_int64())
  }
}

///|
fn report_format_number(value : Double, decimals : Int32) -> String {
  let mut factor = 1.0
  for _ in 0..<decimals {
    factor *= 10.0
  }
  let scaled = report_round_int(value * factor)
  if decimals == 0 {
    return scaled.to_string()
  }
  let negative = scaled < 0L
  let digits = if negative { (-scaled).to_string() } else { scaled.to_string() }
  let padded = if digits.length() <= decimals {
    let zeros = StringBuilder()
    for _ in 0..<(decimals + 1 - digits.length()) {
      zeros.write_string("0")
    }
    zeros.to_string() + digits
  } else {
    digits
  }
  let cut = padded.length() - decimals
  let result = padded[:cut].to_owned() + "." + padded[cut:].to_owned()
  if negative {
    "-" + result
  } else {
    result
  }
}

///|
fn report_metric_value(row : Json, metric : Json) -> Double {
  let aggregation = s(metric, "aggregation")
  // COUNT/DISTINCT_COUNT metrics contribute one per qualifying row; the
  // field value itself is never added or parsed as a number.
  if aggregation == "COUNT" || aggregation == "DISTINCT_COUNT" {
    return 1.0
  }
  let expression = get(metric, "expression")
  if expression is Object(_) {
    let leftField = s(expression, "left")
    let rightField = s(expression, "right")
    if report_sensitive_field(leftField) || report_sensitive_field(rightField) {
      return 0.0
    }
    let left = report_json_double(get(row, leftField))
    let right = report_json_double(get(row, rightField))
    if s(expression, "op") == "ADD" {
      return left + right
    }
    return left - right
  }
  let field = s(metric, "field")
  if field.is_empty() {
    return if s(metric, "aggregation") == "COUNT" { 1.0 } else { 0.0 }
  }
  if report_sensitive_field(field) {
    return 0.0
  }
  report_json_double(get(row, field))
}

///|
fn report_validate_scope(scope : String, required~ : Bool = false) -> Unit raise {
  if scope.is_empty() {
    check(!required, 422, "REPORT_AGENT_CAPABILITY_INVALID")
    return
  }
  check(valid_role_scope(scope), 422, "REPORT_AGENT_CAPABILITY_INVALID")
}

///|
fn report_validate_string_list(
  input : Json,
  key : String,
  limit : Int32,
  allowed~ : ReadOnlyArray[String] = [],
) -> Array[String] raise {
  let value = get(input, key)
  if value == @json.null {
    return []
  }
  let items = match value {
    Array(items) => items
    _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
  }
  check(items.length() <= limit, 422, "REPORT_AGENT_CAPABILITY_INVALID")
  let output : Array[String] = []
  for item in items {
    match item {
      String(text) => {
        check(report_safe_id(text), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        check(!output.contains(text), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        if !allowed.is_empty() {
          check(allowed.contains(text), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        }
        output.push(text)
      }
      _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
  }
  output
}

///|
fn report_validate_capability_source_field(name : String) -> Unit raise {
  check(report_safe_id(name), 422, "REPORT_AGENT_CAPABILITY_INVALID")
  check(!report_sensitive_field(name), 422, "REPORT_AGENT_CAPABILITY_INVALID")
}

///|
fn report_validate_source_fields(input : Json) -> Unit raise {
  match get(input, "sourceFields") {
    Json::Null => ()
    Object(fields) => {
      for _, value in fields {
        match value {
          String(text) => report_validate_capability_source_field(text)
          _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
        }
      }
    }
    _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
  }
}

///|
fn report_capability_exact(value : Json, keys : Array[String]) -> Unit raise {
  check(value == select_fields(value, keys), 422, "REPORT_AGENT_CAPABILITY_INVALID")
}

///|
fn report_spec_exact(value : Json, keys : Array[String]) -> Unit raise {
  check(value == select_fields(value, keys), 422, "REPORT_SPEC_INVALID")
}

///|
fn report_validate_agent_capability(input : Json) -> Json raise {
  if input == @json.null {
    return { "enabled": false }
  }
  check(input is Object(_), 422, "REPORT_AGENT_CAPABILITY_INVALID")
  report_capability_exact(input, [
    "enabled", "entities", "metrics", "dimensions", "filters",
    "defaultDataScope", "allowedDataScopes", "exportAllowed",
    "scheduleAllowed", "sourceExecution", "ownerField", "departmentField",
    "fields", "defaultInput",
  ])
  let enabled = get(input, "enabled")
  check(
    enabled == Json::boolean(true) || enabled == Json::boolean(false) ||
    enabled == @json.null,
    422,
    "REPORT_AGENT_CAPABILITY_INVALID",
  )
  let defaultScope = if s(input, "defaultDataScope").is_empty() {
    "CURRENT_USER"
  } else {
    s(input, "defaultDataScope")
  }
  check(report_data_scopes.contains(defaultScope), 422, "REPORT_AGENT_CAPABILITY_INVALID")
  let allowedScopes = if get(input, "allowedDataScopes") == @json.null {
    [defaultScope]
  } else {
    report_validate_string_list(
      input,
      "allowedDataScopes",
      8,
      allowed=report_data_scopes,
    )
  }
  check(!allowedScopes.is_empty() && allowedScopes.contains(defaultScope), 422, "REPORT_AGENT_CAPABILITY_INVALID")
  for flagKey in ["exportAllowed", "scheduleAllowed"] {
    let value = get(input, flagKey)
    check(
      value == @json.null || value == Json::boolean(true) ||
      value == Json::boolean(false),
      422,
      "REPORT_AGENT_CAPABILITY_INVALID",
    )
  }
  for key in ["ownerField", "departmentField"] {
    let value = s(input, key)
    if !value.is_empty() {
      check(report_safe_id(value), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
  }
  let _ = report_validate_string_list(input, "fields", 80)
  match get(input, "defaultInput") {
    Json::Null => ()
    Object(_) => ()
    _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
  }
  match get(input, "sourceExecution") {
    Json::Null => ()
    Object(_) => {
      let source = get(input, "sourceExecution")
      report_capability_exact(source, [
        "type", "kind", "interfaceId", "capabilities", "defaultInput",
        "ownerField", "departmentField",
      ])
      for key in ["interfaceId", "ownerField", "departmentField"] {
        let value = s(source, key)
        if !value.is_empty() {
          check(report_safe_id(value), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        }
      }
      match get(source, "defaultInput") {
        Json::Null => ()
        Object(_) => ()
        _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
      }
      match get(source, "capabilities") {
        Json::Null => ()
        Array(_) => ignore(report_validate_string_list(source, "capabilities", 30))
        _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
      }
    }
    String(text) => check(report_safe_id(text), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
  }
  // Entities
  let entities = match get(input, "entities") {
    Json::Null => []
    Array(items) => items
    _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
  }
  check(entities.length() <= 30, 422, "REPORT_AGENT_CAPABILITY_INVALID")
  let entityCodes : Array[String] = []
  for item in entities {
    check(item is Object(_), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    report_capability_exact(item, [
      "code", "label", "interfaceId", "defaultInput", "ownerField",
      "departmentField", "fields",
    ])
    let code = required(item, "code", limit=80)
    check(report_safe_id(code) && !entityCodes.contains(code), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    entityCodes.push(code)
    report_validate_text(s(item, "label"), 100)
    let interfaceId = s(item, "interfaceId")
    if !interfaceId.is_empty() {
      check(report_safe_id(interfaceId), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
    for key in ["ownerField", "departmentField"] {
      let value = s(item, key)
      if !value.is_empty() {
        check(report_safe_id(value), 422, "REPORT_AGENT_CAPABILITY_INVALID")
      }
    }
    match get(item, "defaultInput") {
      Json::Null => ()
      Object(_) => ()
      _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
    ignore(report_validate_string_list(item, "fields", 80))
  }
  // Metrics
  let metrics = match get(input, "metrics") {
    Json::Null => []
    Array(items) => items
    _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
  }
  check(metrics.length() <= 60, 422, "REPORT_AGENT_CAPABILITY_INVALID")
  let metricCodes : Array[String] = []
  for item in metrics {
    check(item is Object(_), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    report_capability_exact(item, [
      "code", "label", "description", "unit", "currency", "timeField",
      "formulaVersion", "aggregation", "sourceAgentCapability",
      "permissionScope", "exportable", "entityCode", "field", "expression",
      "rowFilter",
    ])
    let code = required(item, "code", limit=80)
    check(report_safe_id(code) && !metricCodes.contains(code), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    metricCodes.push(code)
    report_validate_text(s(item, "label"), 120)
    report_validate_text(s(item, "description"), 500)
    report_validate_text(s(item, "unit"), 30)
    report_validate_text(s(item, "currency"), 12)
    let aggregation = s(item, "aggregation")
    check(report_aggregations.contains(aggregation), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    let source = s(item, "sourceAgentCapability")
    check(!source.is_empty() && report_safe_id(source), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    let scope = s(item, "permissionScope")
    report_validate_scope(scope, required=true)
    for key in ["timeField", "entityCode", "field", "formulaVersion"] {
      let value = s(item, key)
      if !value.is_empty() {
        if key == "timeField" || key == "field" {
          report_validate_capability_source_field(value)
        } else {
          check(report_safe_id(value), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        }
      }
    }
    let exportable = get(item, "exportable")
    check(
      exportable == @json.null || exportable == Json::boolean(true) ||
      exportable == Json::boolean(false),
      422,
      "REPORT_AGENT_CAPABILITY_INVALID",
    )
    match get(item, "expression") {
      Json::Null => ()
      Object(_) => {
        let expression = get(item, "expression")
        report_capability_exact(expression, ["op", "left", "right"])
        check(["ADD", "SUBTRACT"].contains(s(expression, "op")), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        report_validate_capability_source_field(s(expression, "left"))
        report_validate_capability_source_field(s(expression, "right"))
      }
      _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
    match get(item, "rowFilter") {
      Json::Null => ()
      Object(_) => {
        let rowFilter = get(item, "rowFilter")
        report_capability_exact(rowFilter, ["field", "operator", "value"])
        report_validate_capability_source_field(s(rowFilter, "field"))
        check(report_filter_operators_list.contains(s(rowFilter, "operator")), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        validate_report_value_literal(get(rowFilter, "value")) catch {
          _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
        }
      }
      _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
  }
  // Dimensions
  let dimensions = match get(input, "dimensions") {
    Json::Null => []
    Array(items) => items
    _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
  }
  check(dimensions.length() <= 60, 422, "REPORT_AGENT_CAPABILITY_INVALID")
  let dimensionCodes : Array[String] = []
  for item in dimensions {
    check(item is Object(_), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    report_capability_exact(item, [
      "code", "label", "dataType", "allowedValuesSource", "permissionScope",
      "defaultSort", "groupable", "drilldownAllowed", "sourceField",
      "sourceFields", "transform", "entityCode",
    ])
    let code = required(item, "code", limit=80)
    check(report_safe_id(code) && !dimensionCodes.contains(code), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    dimensionCodes.push(code)
    report_validate_text(s(item, "label"), 120)
    report_validate_text(s(item, "dataType"), 40)
    let scope = s(item, "permissionScope")
    report_validate_scope(scope)
    for key in ["sourceField", "entityCode"] {
      let value = s(item, key)
      if !value.is_empty() {
        if key == "sourceField" {
          report_validate_capability_source_field(value)
        } else {
          check(report_safe_id(value), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        }
      }
    }
    report_validate_source_fields(item)
    for key in ["defaultSort"] {
      let value = s(item, key)
      check(["", "asc", "desc"].contains(value), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
    let transform = s(item, "transform")
    check(["", "NONE", "MONTH", "DAY", "YEAR", "QUARTER"].contains(transform), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    for key in ["groupable", "drilldownAllowed"] {
      let value = get(item, key)
      check(
        value == @json.null || value == Json::boolean(true) ||
        value == Json::boolean(false),
        422,
        "REPORT_AGENT_CAPABILITY_INVALID",
      )
    }
    let source = get(item, "allowedValuesSource")
    check(
      source == @json.null || source is String(_) || source is Array(_),
      422,
      "REPORT_AGENT_CAPABILITY_INVALID",
    )
  }
  // Filters
  let filters = match get(input, "filters") {
    Json::Null => []
    Array(items) => items
    _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
  }
  check(filters.length() <= 60, 422, "REPORT_AGENT_CAPABILITY_INVALID")
  let filterFields : Array[String] = []
  for item in filters {
    check(item is Object(_), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    report_capability_exact(item, [
      "field", "label", "dataType", "operators", "operator", "operation",
      "permissionScope", "required", "defaultValue", "sourceField",
      "sourceFields",
    ])
    let field = required(item, "field", limit=80)
    check(report_safe_id(field) && !filterFields.contains(field), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    filterFields.push(field)
    report_validate_text(s(item, "label"), 120)
    let scope = s(item, "permissionScope")
    report_validate_scope(scope)
    let sourceField = s(item, "sourceField")
    if !sourceField.is_empty() {
      report_validate_capability_source_field(sourceField)
    }
    report_validate_source_fields(item)
    let operatorsJson = match get(item, "operators") {
      Json::Null => get(item, "operator")
      _ => get(item, "operators")
    }
    if operatorsJson != @json.null && operatorsJson != get(item, "operation") {
      match operatorsJson {
        String(text) =>
          check(report_filter_operators_list.contains(text), 422, "REPORT_AGENT_CAPABILITY_INVALID")
        Array(items) => {
          check(!items.is_empty() && items.length() <= 12, 422, "REPORT_AGENT_CAPABILITY_INVALID")
          for op in items {
            check(op is String(_) && report_filter_operators_list.contains(str(op)), 422, "REPORT_AGENT_CAPABILITY_INVALID")
          }
        }
        _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
      }
    } else if !s(item, "operation").is_empty() {
      check(report_filter_operators_list.contains(s(item, "operation")), 422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
    let requiredFlag = get(item, "required")
    check(
      requiredFlag == @json.null || requiredFlag == Json::boolean(true) ||
      requiredFlag == Json::boolean(false),
      422,
      "REPORT_AGENT_CAPABILITY_INVALID",
    )
    validate_report_value_literal(get(item, "defaultValue")) catch {
      _ => raise Reject(422, "REPORT_AGENT_CAPABILITY_INVALID")
    }
  }
  // Return the normalized object untouched apart from defaults.
  join(input, {
    "enabled": if enabled == Json::boolean(true) { true } else { false },
    "defaultDataScope": defaultScope,
    "allowedDataScopes": Json::array(allowedScopes.map(x => Json::string(x))),
    "exportAllowed": if get(input, "exportAllowed") == Json::boolean(false) { false } else { true },
    "scheduleAllowed": get(input, "scheduleAllowed") == Json::boolean(true),
  })
}

///|
fn validate_report_value_literal(value : Json) -> Unit raise {
  if value == @json.null {
    return
  }
  match value {
    String(text) => report_validate_text(text, 500, allow_vars=true)
    Number(_) | True | False => ()
    Array(items) => {
      check(items.length() <= 50, 422, "REPORT_SPEC_INVALID")
      for item in items {
        match item {
          String(text) => report_validate_text(text, 500, allow_vars=true)
          Number(_) | True | False => ()
          _ => raise Reject(422, "REPORT_SPEC_INVALID")
        }
      }
    }
    _ => raise Reject(422, "REPORT_SPEC_INVALID")
  }
}

///|
fn report_validate_spec_shape(spec : Json) -> Unit raise {
  check(spec is Object(_), 422, "REPORT_SPEC_INVALID")
  report_spec_exact(spec, [
    "schemaVersion", "name", "description", "agentBindings", "dataScope",
    "filters", "metrics", "dimensions", "visualizations", "comparisons",
  ])
  check(s(spec, "schemaVersion") == REPORT_SCHEMA_VERSION, 422, "REPORT_SPEC_INVALID")
  let name = required(spec, "name", limit=120)
  report_validate_text(name, 120)
  report_validate_text(s(spec, "description"), 1000)
  let bindings = match get(spec, "agentBindings") {
    Array(items) => items
    _ => raise Reject(422, "REPORT_SPEC_INVALID")
  }
  check(!bindings.is_empty() && bindings.length() <= 8, 422, "REPORT_SPEC_INVALID")
  for binding in bindings {
    check(binding is Object(_), 422, "REPORT_SPEC_INVALID")
    report_spec_exact(binding, ["agentId", "capability", "version"])
    let agentId = required(binding, "agentId", limit=120)
    check(report_safe_id(agentId), 422, "REPORT_SPEC_INVALID")
    let capability = s(binding, "capability")
    if !capability.is_empty() {
      check(report_safe_id(capability), 422, "REPORT_SPEC_INVALID")
    }
    if get(binding, "version") != @json.null {
      check(get(binding, "version") is Number(_), 422, "REPORT_SPEC_INVALID")
      check(report_json_double(get(binding, "version")) >= 0.0, 422, "REPORT_SPEC_INVALID")
    }
  }
  let scope = get(spec, "dataScope")
  check(scope is Object(_), 422, "REPORT_SPEC_INVALID")
  report_spec_exact(scope, ["type"])
  check(report_data_scopes.contains(s(scope, "type")), 422, "REPORT_SPEC_INVALID")
  // Filters
  let filters = match get(spec, "filters") {
    Json::Null => []
    Array(items) => items
    _ => raise Reject(422, "REPORT_SPEC_INVALID")
  }
  check(filters.length() <= 20, 422, "REPORT_SPEC_INVALID")
  for filter in filters {
    check(filter is Object(_), 422, "REPORT_SPEC_INVALID")
    report_spec_exact(filter, ["field", "operator", "value"])
    check(report_safe_id(required(filter, "field", limit=80)), 422, "REPORT_SPEC_INVALID")
    check(report_filter_operators_list.contains(s(filter, "operator")), 422, "REPORT_SPEC_INVALID")
    let value = get(filter, "value")
    if value == @json.null {
      raise Reject(422, "REPORT_SPEC_INVALID")
    }
    validate_report_value_literal(value)
    if s(filter, "operator") == "BETWEEN" {
      let items = match value {
        Array(items) => items
        _ => raise Reject(422, "REPORT_SPEC_INVALID")
      }
      check(items.length() == 2, 422, "REPORT_SPEC_INVALID")
    }
    if s(filter, "operator") == "IN" {
      check(value is Array(_), 422, "REPORT_SPEC_INVALID")
    }
  }
  let metrics = match get(spec, "metrics") {
    Array(items) => items
    _ => raise Reject(422, "REPORT_SPEC_INVALID")
  }
  check(!metrics.is_empty() && metrics.length() <= 20, 422, "REPORT_SPEC_INVALID")
  let metricCodes : Array[String] = []
  for metric in metrics {
    check(metric is Object(_), 422, "REPORT_SPEC_INVALID")
    report_spec_exact(metric, ["code", "aggregation"])
    let code = required(metric, "code", limit=80)
    check(report_safe_id(code) && !metricCodes.contains(code), 422, "REPORT_SPEC_INVALID")
    metricCodes.push(code)
    check(report_aggregations.contains(s(metric, "aggregation")), 422, "REPORT_SPEC_INVALID")
  }
  let dimensions = match get(spec, "dimensions") {
    Json::Null => []
    Array(items) => items
    _ => raise Reject(422, "REPORT_SPEC_INVALID")
  }
  check(dimensions.length() <= 10, 422, "REPORT_SPEC_INVALID")
  let dimensionCodes : Array[String] = []
  for item in dimensions {
    match item {
      String(code) => {
        check(report_safe_id(code) && !dimensionCodes.contains(code), 422, "REPORT_SPEC_INVALID")
        dimensionCodes.push(code)
      }
      _ => raise Reject(422, "REPORT_SPEC_INVALID")
    }
  }
  let visualizations = match get(spec, "visualizations") {
    Array(items) => items
    _ => raise Reject(422, "REPORT_SPEC_INVALID")
  }
  check(!visualizations.is_empty() && visualizations.length() <= 10, 422, "REPORT_SPEC_INVALID")
  for visualization in visualizations {
    check(visualization is Object(_), 422, "REPORT_SPEC_INVALID")
    let kind = s(visualization, "type")
    check(report_chart_types.contains(kind), 422, "REPORT_SPEC_INVALID")
    match kind {
      "KPI" => {
        report_spec_exact(visualization, ["type", "metrics", "title"])
        let items = match get(visualization, "metrics") {
          Array(items) => items
          _ => raise Reject(422, "REPORT_SPEC_INVALID")
        }
        check(!items.is_empty() && items.length() <= 6, 422, "REPORT_SPEC_INVALID")
        for item in items {
          check(item is String(_) && report_safe_id(str(item)), 422, "REPORT_SPEC_INVALID")
        }
      }
      "LINE" | "BAR" | "AREA" | "PIE" => {
        report_spec_exact(visualization, ["type", "x", "y", "limit", "title"])
        check(report_safe_id(s(visualization, "x")) && dimensionCodes.contains(s(visualization, "x")), 422, "REPORT_SPEC_INVALID")
        let y = match get(visualization, "y") {
          Array(items) => items
          _ => raise Reject(422, "REPORT_SPEC_INVALID")
        }
        check(!y.is_empty() && y.length() <= 4, 422, "REPORT_SPEC_INVALID")
        for item in y {
          check(item is String(_) && report_safe_id(str(item)) && metricCodes.contains(str(item)), 422, "REPORT_SPEC_INVALID")
        }
        if get(visualization, "limit") != @json.null {
          let limit = n_from_json(get(visualization, "limit"))
          check(limit >= 1 && limit <= 100, 422, "REPORT_SPEC_INVALID")
        }
        if !s(visualization, "title").is_empty() {
          report_validate_text(s(visualization, "title"), 120)
        }
      }
      "TABLE" => {
        report_spec_exact(visualization, ["type", "columns", "title", "pageSize"])
        let columns = match get(visualization, "columns") {
          Array(items) => items
          _ => raise Reject(422, "REPORT_SPEC_INVALID")
        }
        check(!columns.is_empty() && columns.length() <= 30, 422, "REPORT_SPEC_INVALID")
        for item in columns {
          check(item is String(_) && report_safe_id(str(item)), 422, "REPORT_SPEC_INVALID")
        }
        if get(visualization, "pageSize") != @json.null {
          let size = n_from_json(get(visualization, "pageSize"))
          check(size >= 1 && size <= 100, 422, "REPORT_SPEC_INVALID")
        }
        if !s(visualization, "title").is_empty() {
          report_validate_text(s(visualization, "title"), 120)
        }
      }
      _ => raise Reject(422, "REPORT_SPEC_INVALID")
    }
  }
  let comparisons = match get(spec, "comparisons") {
    Json::Null => []
    Array(items) => items
    _ => raise Reject(422, "REPORT_SPEC_INVALID")
  }
  check(comparisons.length() <= 6, 422, "REPORT_SPEC_INVALID")
  for item in comparisons {
    check(item is Object(_), 422, "REPORT_SPEC_INVALID")
    report_spec_exact(item, ["metric", "type"])
    check(report_safe_id(s(item, "metric")) && metricCodes.contains(s(item, "metric")), 422, "REPORT_SPEC_INVALID")
    check(["YOY", "MOM"].contains(s(item, "type")), 422, "REPORT_SPEC_INVALID")
  }
}

///|
fn n_from_json(value : Json) -> Int32 {
  match value {
    Number(x, ..) => x.to_int()
    _ => 0
  }
}

///|
fn report_user_can_department(a : Json) -> Bool {
  system_admin(a) || allowed(a, "org.manage") || allowed(a, "approve") ||
  allowed(a, "audit") || allowed(a, "catalog")
}

///|
fn report_authorized_subordinates(a : Json) -> Array[String] raise {
  let department = s(a, "department")
  let subject = s(a, "subject")
  let levelRows = db(
    "select to_jsonb(coalesce((select r.level from bridge.org_assignments oa join bridge.org_roles r on r.id=oa.role_id where oa.subject=$1::jsonb->>'subject' and oa.department=$1::jsonb->>'department' limit 1),-1))",
    args={ "subject": subject, "department": department },
  )
  let actorLevel = n_from_json(levelRows)
  let hasAssignments = db(
    "select to_jsonb(exists(select 1 from bridge.org_assignments where department=$1::jsonb->>'department'))",
    args={ "department": department },
  ) == Json::boolean(true)
  if hasAssignments && actorLevel >= 0 {
    return strings(
      db(
        "select coalesce(jsonb_agg(distinct oa.subject),'[]') from bridge.org_assignments oa join bridge.org_roles r on r.id=oa.role_id join bridge.bindings b on b.subject=oa.subject and b.department=oa.department and b.client='console' and b.agent='' and b.active and b.valid_until>clock_timestamp() where oa.department=$1::jsonb->>'department' and r.status='active' and r.level<($1::jsonb->>'level')::int",
        args={ "department": department, "level": actorLevel },
      ),
    )
  }
  // Local/demo departments may have no explicit assignments; an authorized
  // department manager may view the other active members of the department.
  strings(
    db(
      "select coalesce(jsonb_agg(distinct subject),'[]') from bridge.bindings where department=$1::jsonb->>'department' and client='console' and agent='' and active and valid_until>clock_timestamp() and subject<>$1::jsonb->>'subject'",
      args={ "department": department, "subject": subject },
    ),
  )
}

///|
fn report_data_scope_context(a : Json, requested : String) -> Json raise {
  if requested == "CURRENT_USER" {
    return {
      "type": "CURRENT_USER",
      "subjectType": "EMPLOYEE",
      "subjectId": s(a, "subject"),
      "department": s(a, "department"),
      "rowPolicy": "CURRENT_USER_ONLY",
      "permittedSubjects": [s(a, "subject")],
    }
  }
  if requested == "CURRENT_DEPARTMENT" {
    check(report_user_can_department(a), 403, "REPORT_DATA_SCOPE_DENIED")
    return {
      "type": "CURRENT_DEPARTMENT",
      "subjectType": "DEPARTMENT",
      "subjectId": s(a, "department"),
      "department": s(a, "department"),
      "rowPolicy": "CURRENT_DEPARTMENT",
      "permittedSubjects": [],
    }
  }
  check(
    system_admin(a) || allowed(a, "org.manage") || allowed(a, "catalog"),
    403,
    "REPORT_DATA_SCOPE_DENIED",
  )
  let subjects = report_authorized_subordinates(a)
  {
    "type": "AUTHORIZED_SUBORDINATES",
    "subjectType": "ORGANIZATION",
    "subjectId": s(a, "department"),
    "department": s(a, "department"),
    "rowPolicy": "AUTHORIZED_SUBORDINATES",
    "permittedSubjects": subjects,
  }
}

///|
fn report_filter_operators(filter : Json) -> Array[String] {
  match get(filter, "operators") {
    String(text) => [text]
    Array(items) => items.map(str)
    _ =>
      match get(filter, "operator") {
        String(text) => [text]
        _ => []
      }
  }
}

///|
fn report_variable_only_name(text : String) -> String {
  let trimmed = text.trim()
  let length = trimmed.length()
  if length < 4 || !trimmed.has_prefix("{{") || !trimmed.has_suffix("}}") {
    return ""
  }
  let inner = trimmed[2:length - 2].to_owned()
  if inner.contains("{{") || inner.contains("}}") {
    return ""
  }
  inner.trim().to_owned()
}

///|
fn report_resolve_filter_value(
  value : Json,
  operator_ : String,
  a : Json,
  ctx : Json,
  subjects : Array[String],
) -> Json raise {
  match value {
    String(text) => {
      if report_variable_only_name(text) == "authorizedSubordinates" {
        check(operator_ == "IN" || operator_ == "EQ", 422, "REPORT_SPEC_INVALID")
        if operator_ == "EQ" {
          return @json.to_json(s(a, "subject"))
        }
        return Json::array(subjects.map(x => Json::string(x)))
      }
      @json.to_json(report_resolve_variables(text, a, ctx, subjects))
    }
    Array(items) => {
      let out : Array[Json] = []
      for item in items {
        if item is String(text) &&
          report_variable_only_name(text) == "authorizedSubordinates" {
          if operator_ == "IN" {
            for subject in subjects {
              out.push(Json::string(subject))
            }
          } else {
            out.push(@json.to_json(subjects.join(",")))
          }
        } else if item is String(_) {
          out.push(@json.to_json(report_resolve_variables(str(item), a, ctx, subjects)))
        } else {
          out.push(item)
        }
      }
      Json::array(out)
    }
    _ => value
  }
}
