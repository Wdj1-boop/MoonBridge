///|
/// Controlled report dataset execution. Only authorized Agent interface
/// capabilities are invoked through `invoke_registered`; the report layer never
/// constructs raw ERP/CRM requests, SQL or arbitrary URLs.

const REPORT_DATASET_ROW_LIMIT : Int32 = 50000

///|
const REPORT_PREVIEW_ROW_LIMIT : Int32 = 100

///|
fn report_value_text(value : Json) -> String {
  match value {
    String(text) => text
    Number(x, ..) => x.to_string()
    True => "true"
    False => "false"
    _ => ""
  }
}

///|
fn report_compare_doubles(left : Double, right : Double) -> Int32 {
  if left < right {
    -1
  } else if left > right {
    1
  } else {
    0
  }
}

///|
fn report_compare_ints(left : Int64, right : Int64) -> Int32 {
  if left < right {
    -1
  } else if left > right {
    1
  } else {
    0
  }
}

///|
/// Plain code-point lexicographic order. `String.compare` is shortlex (length
/// first), which would order `"b"` before `"aa"` and break text range filters.
fn report_compare_text(left : String, right : String) -> Int32 {
  let a = left.to_array()
  let b = right.to_array()
  let short = if a.length() < b.length() { a.length() } else { b.length() }
  for i in 0..<short {
    let x = a[i].to_int()
    let y = b[i].to_int()
    if x < y {
      return -1
    }
    if x > y {
      return 1
    }
  }
  if a.length() < b.length() {
    -1
  } else if a.length() > b.length() {
    1
  } else {
    0
  }
}

///|
/// Aggregate rows follow the first dimension's default sort using plain
/// code-point text order, matching report_compare_text instead of shortlex
/// String.compare (which would place "b" before "aa").
fn report_aggregate_sort_compare(left : String, right : String, descending : Bool) -> Int32 {
  let cmp = report_compare_text(left, right)
  if descending {
    -cmp
  } else {
    cmp
  }
}

///|
/// Strict decimal number parser used only for filter comparison. Unlike
/// `report_parse_double`, invalid text is rejected instead of becoming 0.0.
fn report_try_parse_number(text : String) -> Double? {
  let trimmed = text.trim()
  if trimmed.is_empty() {
    return None
  }
  let chars = trimmed.to_array()
  let len = chars.length()
  let mut index = 0
  let mut negative = false
  if chars[index] == '-' || chars[index] == '+' {
    negative = chars[index] == '-'
    index += 1
  }
  let mut whole = 0.0
  let mut digits = 0
  while index < len && chars[index] >= '0' && chars[index] <= '9' {
    whole = whole * 10.0 + (chars[index].to_int() - 48).to_double()
    index += 1
    digits += 1
  }
  let mut fraction = 0.0
  let mut scale = 1.0
  if index < len && chars[index] == '.' {
    index += 1
    while index < len && chars[index] >= '0' && chars[index] <= '9' {
      scale *= 10.0
      fraction = fraction * 10.0 + (chars[index].to_int() - 48).to_double()
      index += 1
      digits += 1
    }
  }
  if digits == 0 {
    return None
  }
  let mut exponent = 0
  if index < len && (chars[index] == 'e' || chars[index] == 'E') {
    index += 1
    let mut expNegative = false
    if index < len && (chars[index] == '-' || chars[index] == '+') {
      expNegative = chars[index] == '-'
      index += 1
    }
    let mut expDigits = 0
    while index < len && chars[index] >= '0' && chars[index] <= '9' {
      if exponent < 1000 {
        exponent = exponent * 10 + (chars[index].to_int() - 48)
      }
      index += 1
      expDigits += 1
    }
    if expDigits == 0 {
      return None
    }
    if expNegative {
      exponent = -exponent
    }
  }
  if index != len {
    return None
  }
  let safeExponent = if exponent > 308 {
    308
  } else if exponent < -308 {
    -308
  } else {
    exponent
  }
  let mut value = whole + fraction / scale
  if safeExponent > 0 {
    for _ in 0..<safeExponent {
      value = value * 10.0
    }
  } else if safeExponent < 0 {
    for _ in 0..<(-safeExponent) {
      value = value / 10.0
    }
  }
  Some(if negative { -value } else { value })
}

///|
fn report_digits_at(chars : Array[Char], start : Int32, count : Int32) -> Int32? {
  if start < 0 || count <= 0 || start + count > chars.length() {
    return None
  }
  let mut value = 0
  for offset in 0..<count {
    let c = chars[start + offset]
    if c < '0' || c > '9' {
      return None
    }
    value = value * 10 + (c.to_int() - 48)
  }
  Some(value)
}

///|
/// Parses ISO-style business date/time text into UTC epoch milliseconds so
/// date-only bounds and timestamps with offsets compare chronologically
/// instead of by string length. Date/time without an explicit offset uses the
/// platform business timezone (Asia/Shanghai, UTC+8).
fn report_parse_timestamp_millis(text : String) -> Int64? {
  let chars = text.trim().to_array()
  let len = chars.length()
  if len < 7 || chars[4] != '-' {
    return None
  }
  let year = match report_digits_at(chars, 0, 4) {
    Some(value) => value
    None => return None
  }
  let month = match report_digits_at(chars, 5, 2) {
    Some(value) => value
    None => return None
  }
  if month < 1 || month > 12 {
    return None
  }
  let mut day = 1
  let mut position = 7
  let mut hasDay = false
  if position < len && chars[position] == '-' {
    match report_digits_at(chars, position + 1, 2) {
      Some(value) => day = value
      None => return None
    }
    if day < 1 || day > 31 {
      return None
    }
    position += 3
    hasDay = true
  } else if position < len {
    return None
  }
  let days = report_schedule_days_from_civil(year.to_int64(), month, day)
  let (backYear, backMonth, backDay) = report_schedule_civil_from_days(days)
  if backYear != year.to_int64() || backMonth != month || backDay != day {
    return None
  }
  let mut hour = 0
  let mut minute = 0
  let mut second = 0
  let mut millis = 0
  let mut offsetSeconds = 28800
  if position < len {
    if !hasDay || (chars[position] != 'T' && chars[position] != ' ') {
      return None
    }
    position += 1
    hour = match report_digits_at(chars, position, 2) {
      Some(value) => value
      None => return None
    }
    if position + 2 >= len || chars[position + 2] != ':' {
      return None
    }
    minute = match report_digits_at(chars, position + 3, 2) {
      Some(value) => value
      None => return None
    }
    position += 5
    if hour > 23 || minute > 59 {
      return None
    }
    if position < len && chars[position] == ':' {
      second = match report_digits_at(chars, position + 1, 2) {
        Some(value) => value
        None => return None
      }
      position += 3
      if second > 59 {
        return None
      }
      if position < len && chars[position] == '.' {
        position += 1
        let mut fractionDigits = 0
        let mut factor = 100
        while position < len && chars[position] >= '0' && chars[position] <= '9' {
          if fractionDigits < 3 {
            millis += (chars[position].to_int() - 48) * factor
            factor = factor / 10
            fractionDigits += 1
          }
          position += 1
        }
        if position > 0 && chars[position - 1] == '.' {
          return None
        }
      }
    }
    if position < len {
      if chars[position] == 'Z' || chars[position] == 'z' {
        offsetSeconds = 0
        position += 1
      } else if chars[position] == '+' || chars[position] == '-' {
        let sign = if chars[position] == '-' { -1 } else { 1 }
        position += 1
        let offsetHour = match report_digits_at(chars, position, 2) {
          Some(value) => value
          None => return None
        }
        position += 2
        let mut offsetMinute = 0
        if position < len && chars[position] == ':' {
          position += 1
        }
        if position < len {
          offsetMinute = match report_digits_at(chars, position, 2) {
            Some(value) => value
            None => return None
          }
          position += 2
        }
        if offsetHour > 14 || offsetMinute > 59 {
          return None
        }
        offsetSeconds = sign * (offsetHour * 3600 + offsetMinute * 60)
      } else {
        return None
      }
    }
    if position != len {
      return None
    }
  }
  let localSeconds = days * 86400L +
    (hour * 3600 + minute * 60 + second).to_int64()
  Some((localSeconds - offsetSeconds.to_int64()) * 1000L + millis.to_int64())
}

///|
fn report_date_millis(value : Json) -> Int64? {
  match value {
    String(text) => report_parse_timestamp_millis(text)
    _ => None
  }
}

///|
fn report_numeric_value(value : Json) -> Double? {
  match value {
    Number(x, ..) => Some(x)
    String(text) => report_try_parse_number(text)
    _ => None
  }
}

///|
/// Filters compare according to the value domain: dates chronologically,
/// numeric strings/numbers numerically, and other text lexicographically.
fn report_compare_values(left : Json, right : Json) -> Int32 {
  match (left, right) {
    (Number(x, ..), Number(y, ..)) => report_compare_doubles(x, y)
    _ =>
      match (report_date_millis(left), report_date_millis(right)) {
        (Some(a), Some(b)) => report_compare_ints(a, b)
        _ =>
          match (report_numeric_value(left), report_numeric_value(right)) {
            (Some(a), Some(b)) => report_compare_doubles(a, b)
            _ =>
              report_compare_text(report_value_text(left), report_value_text(right))
          }
      }
  }
}

///|
fn report_desc_source_field(descriptor : Json, entity : Json, interfaceId : String) -> String {
  let sourceFields = get(descriptor, "sourceFields")
  if sourceFields is Object(_) {
    let byEntity = s(sourceFields, s(entity, "code"))
    if !byEntity.is_empty() {
      return byEntity
    }
    let byInterface = s(sourceFields, interfaceId)
    if !byInterface.is_empty() {
      return byInterface
    }
    for entityItem in arr(get(descriptor, "sourceFields")) {
      ignore(entityItem)
    }
  }
  let source = s(descriptor, "sourceField")
  if !source.is_empty() {
    source
  } else {
    s(descriptor, "field")
  }
}

///|
fn report_dimension_value(row : Json, dimension : Json, entity : Json, interfaceId : String) -> String {
  let field = report_primary_desc_source_field(dimension, entity, interfaceId)
  if field.is_empty() || report_sensitive_field(field) {
    return ""
  }
  let raw = report_value_text(get(row, field))
  let transform = s(dimension, "transform")
  if raw.is_empty() {
    ""
  } else if transform == "MONTH" {
    raw[:7].to_owned()
  } else if transform == "DAY" {
    raw[:10].to_owned()
  } else if transform == "YEAR" {
    raw[:4].to_owned()
  } else if transform == "QUARTER" {
    let month = if raw.length() >= 7 {
      let m = @string.parse_int(raw[5:7].to_owned()) catch { _ => 0 }
      if m <= 0 { 0 } else { (m - 1) / 3 + 1 }
    } else {
      0
    }
    raw[:4].to_owned() + "-Q" + month.to_string()
  } else {
    raw
  }
}

///|
fn report_metric_field_values_present(row : Json, metric : Json) -> Bool {
  let expression = get(metric, "expression")
  if expression is Object(_) {
    for key in ["left", "right"] {
      let value = get(row, s(expression, key))
      if value == @json.null || (value is String(_) && str(value).is_empty()) {
        return false
      }
    }
    return true
  }
  let field = s(metric, "field")
  if field.is_empty() {
    return true
  }
  if report_sensitive_field(field) {
    return false
  }
  let value = get(row, field)
  value != @json.null && (!(value is String(_)) || !str(value).is_empty())
}

///|
fn report_metric_row_filter_ok(row : Json, metric : Json) -> Bool {
  let rowFilter = get(metric, "rowFilter")
  if !(rowFilter is Object(_)) || s(rowFilter, "field").is_empty() {
    return true
  }
  let field = s(rowFilter, "field")
  if get(row, field) == @json.null {
    return false
  }
  report_filter_matches(row, rowFilter, rowFilter, {}, "")
}

///|
fn report_is_date_like(value : Json) -> Bool {
  if value is String(_) {
    let text = str(value).trim()
    if text.length() < 7 {
      return false
    }
    let chars = text.to_array()
    chars[0] >= '0' && chars[0] <= '9' && chars[1] >= '0' && chars[1] <= '9' &&
    chars[2] >= '0' && chars[2] <= '9' && chars[3] >= '0' && chars[3] <= '9' &&
    chars[4] == '-'
  } else {
    false
  }
}

///|
fn report_filter_matches(row : Json, filter : Json, descriptor : Json, entity : Json, interfaceId : String) -> Bool {
  let field = report_primary_desc_source_field(descriptor, entity, interfaceId)
  if field.is_empty() {
    return false
  }
  if report_sensitive_field(field) {
    return false
  }
  let value = get(row, field)
  if value == @json.null {
    return false
  }
  let operator_ = s(filter, "operator")
  let expected = get(filter, "value")
  // Fail closed on a value whose shape does not match its operator (for
  // example an array passed to CONTAINS or a range operator, which would
  // otherwise compare against empty text and match every non-null row).
  let shapeOk = match operator_ {
    "BETWEEN" =>
      match expected {
        Array(items) =>
          items.length() == 2 &&
          items.iter().all(item => report_filter_value_scalar(item))
        _ => false
      }
    "IN" =>
      match expected {
        Array(items) =>
          items.length() <= 50 &&
          items.iter().all(item => report_filter_value_scalar(item))
        _ => false
      }
    _ => report_filter_value_scalar(expected)
  }
  if !shapeOk {
    return false
  }
  match operator_ {
    "BETWEEN" => {
      let items = arr(expected)
      if items.length() != 2 {
        return false
      }
      let upper = if report_is_date_like(items[1]) {
        report_compare_values(value, items[1]) < 0
      } else {
        report_compare_values(value, items[1]) <= 0
      }
      report_compare_values(value, items[0]) >= 0 && upper
    }
    "EQ" => report_compare_values(value, expected) == 0
    "NE" => report_compare_values(value, expected) != 0
    "IN" => arr(expected).iter().any(item => report_compare_values(value, item) == 0)
    "GTE" => report_compare_values(value, expected) >= 0
    "LTE" => report_compare_values(value, expected) <= 0
    "GT" => report_compare_values(value, expected) > 0
    "LT" => report_compare_values(value, expected) < 0
    "CONTAINS" => report_value_text(value).contains(report_value_text(expected))
    _ => false
  }
}

///|
fn report_department_field(capability : Json, entity : Json) -> (String, Bool) {
  for key in [
    s(entity, "departmentField"),
    s(capability, "departmentField"),
  ] {
    if !key.is_empty() {
      return (key, true)
    }
  }
  match get(capability, "sourceExecution") {
    Object(_) => {
      let key = s(get(capability, "sourceExecution"), "departmentField")
      if !key.is_empty() {
        return (key, true)
      }
    }
    _ => ()
  }
  ("department", false)
}

///|
fn report_owner_field(capability : Json, entity : Json) -> String {
  for key in [s(entity, "ownerField"), s(capability, "ownerField")] {
    if !key.is_empty() {
      return key
    }
  }
  match get(capability, "sourceExecution") {
    Object(_) => {
      let key = s(get(capability, "sourceExecution"), "ownerField")
      if !key.is_empty() {
        return key
      }
    }
    _ => ()
  }
  ""
}

///|
fn report_row_owner(row : Json, capability : Json, entity : Json) -> String? {
  let declared = report_owner_field(capability, entity)
  let candidates : Array[String] = if !declared.is_empty() {
    [declared]
  } else {
    ["ownerId", "owner_id", "employeeId", "salesperson", "salesRep", "createdBy", "created_by"]
  }
  for key in candidates {
    let value = get(row, key)
    if value != @json.null && !report_value_text(value).is_empty() {
      return Some(report_value_text(value))
    }
  }
  None
}

///|
fn report_row_in_scope(
  row : Json,
  a : Json,
  scope : Json,
  capability : Json,
  entity : Json,
) -> Bool {
  let policy = s(scope, "rowPolicy")
  let (departmentField, explicitDepartment) = report_department_field(capability, entity)
  let departmentValue = get(row, departmentField)
  if departmentValue != @json.null && !report_value_text(departmentValue).is_empty() {
    if report_value_text(departmentValue) != s(a, "department") {
      return false
    }
  } else if explicitDepartment || policy == "CURRENT_DEPARTMENT" {
    // Department-wide rows require a verifiable department value; a missing
    // or empty value must fail closed instead of being treated as in-scope.
    return false
  }
  if policy == "CURRENT_USER_ONLY" {
    match report_row_owner(row, capability, entity) {
      Some(owner) => owner == s(a, "subject")
      None => false
    }
  } else if policy == "AUTHORIZED_SUBORDINATES" {
    match report_row_owner(row, capability, entity) {
      Some(owner) => strings(get(scope, "permittedSubjects")).contains(owner)
      None => false
    }
  } else if policy == "CURRENT_DEPARTMENT" {
    true
  } else {
    false
  }
}

///|
fn report_interface_input(
  a : Json,
  metricCtx : Json,
  context : Json,
  spec : Json,
) -> Json raise {
  ignore(a)
  let interfaceRow = get(metricCtx, "interface")
  let entity = get(metricCtx, "entity")
  let capability = get(metricCtx, "reportCapability")
  let schema = get(interfaceRow, "request_schema")
  let properties = match get(schema, "properties") {
    Object(map) => map
    _ => raise Reject(422, "REPORT_INTERFACE_SCHEMA_INVALID")
  }
  let output : Map[String, Json] = Map([])
  // Base input templates declared by the administrator, from broad to narrow.
  let inputs : Array[Json] = []
  match get(capability, "defaultInput") {
    Object(_) => inputs.push(get(capability, "defaultInput"))
    _ => ()
  }
  match get(capability, "sourceExecution") {
    Object(_) => {
      match get(get(capability, "sourceExecution"), "defaultInput") {
        Object(_) => inputs.push(get(get(capability, "sourceExecution"), "defaultInput"))
        _ => ()
      }
    }
    _ => ()
  }
  match get(entity, "defaultInput") {
    Object(_) => inputs.push(get(entity, "defaultInput"))
    _ => ()
  }
  for source in inputs {
    for key, value in obj(source) {
      if properties.contains(key) {
        output[key] = value
      }
    }
  }
  // Map resolved report filters to matching interface properties.
  let filterDefs = arr(get(context, "filterDefinitions"))
  for filter in arr(get(spec, "filters")) {
    let field = s(filter, "field")
    if !properties.contains(field) {
      continue
    }
    let value = get(filter, "value")
    if value is String(_) || value is Number(_) || value is True || value is False {
      output[field] = value
    } else if s(filter, "operator") == "BETWEEN" && arr(value).length() == 2 {
      let low = report_value_text(arr(value)[0])
      if field.to_lower().contains("month") && low.length() >= 7 {
        output[field] = @json.to_json(low[:7].to_owned())
      } else {
        output[field] = arr(value)[0]
      }
    } else if s(filter, "operator") == "EQ" && arr(value).length() == 1 {
      output[field] = arr(value)[0]
    }
  }
  // Fill required fields declaratively; demo fallback stays explicit.
  let timeContext = get(context, "timeContext")
  for key in strings(get(schema, "required")) {
    let current = output.get(key).unwrap_or(@json.null)
    if current != @json.null && !(current is String(_) && str(current).is_empty()) {
      continue
    }
    let lower = key.to_lower()
    if local_demo() && lower.contains("month") && !s(timeContext, "currentMonth").is_empty() {
      output[key] = @json.to_json(s(timeContext, "currentMonth"))
    } else if local_demo() && lower.contains("customer") {
      output[key] = @json.to_json("C-102")
    } else if local_demo() && lower.contains("supplier") {
      output[key] = @json.to_json("V-102")
    } else {
      let fieldDef = filterDefs.iter().any(item => s(item, "field") == key)
      ignore(fieldDef)
      raise Reject(422, "REPORT_INPUT_MISSING")
    }
  }
  Json::object(output)
}

///|
fn report_extract_rows(output : Json) -> Array[Json] raise {
  let raw = if output is Array(_) {
    arr(output)
  } else if get(output, "items") is Array(_) {
    arr(get(output, "items"))
  } else if get(output, "rows") is Array(_) {
    arr(get(output, "rows"))
  } else if get(output, "data") is Array(_) {
    arr(get(output, "data"))
  } else if output is Object(_) && !obj(output).is_empty() {
    [output]
  } else {
    []
  }
  let rows : Array[Json] = []
  for item in raw {
    check(item is Object(_), 502, "REPORT_SOURCE_INVALID")
    rows.push(item)
  }
  rows
}

///|
async fn report_fetch_scoped_rows(
  a : Json,
  metricCtx : Json,
  context : Json,
  spec : Json,
) -> Json raise {
  let interfaceId = s(metricCtx, "interfaceId")
  let entity = get(metricCtx, "entity")
  let capability = get(metricCtx, "reportCapability")
  let input = report_interface_input(a, metricCtx, context, spec)
  let output = invoke_registered(a, interfaceId, input)
  let rawRows = report_extract_rows(output)
  let scope = get(context, "dataScope")
  let departmentScope = s(scope, "rowPolicy") == "CURRENT_DEPARTMENT"
  let (departmentField, _) = report_department_field(capability, entity)
  for row in rawRows {
    let departmentValue = get(row, departmentField)
    let departmentText = report_value_text(departmentValue)
    if departmentValue != @json.null && !departmentText.is_empty() {
      if departmentText != s(a, "department") {
        raise Reject(502, "REPORT_SCOPE_MISMATCH")
      }
    } else if departmentScope {
      // A department-scoped report cannot verify rows from a source that
      // omits the department field; stop instead of returning partial data.
      raise Reject(502, "REPORT_SCOPE_MISMATCH")
    }
  }
  let filterDefs = arr(get(context, "filterDefinitions"))
  let rows : Array[Json] = []
  let metricAgentId = s(metricCtx, "agentId")
  for row in rawRows {
    if !report_row_in_scope(row, a, scope, capability, entity) {
      continue
    }
    let mut matches = true
    for filter in arr(get(spec, "filters")) {
      let field = s(filter, "field")
      let descriptor = report_find_filter_def(
        filterDefs,
        field,
        metricAgentId,
      )
      check(descriptor != @json.null, 422, "REPORT_FILTER_INVALID")
      let definition = get(descriptor, "definition")
      let sourceField = report_primary_desc_source_field(definition, entity, interfaceId)
      check(get(row, sourceField) != @json.null, 502, "REPORT_FILTER_FIELD_MISSING")
      if !report_filter_matches(row, filter, definition, entity, interfaceId) {
        matches = false
        break
      }
    }
    if matches {
      rows.push(row)
    }
  }
  let meta : Json = {
    "snapshot": s(output, "snapshot"),
    "asOf": s(output, "asOf"),
    "evidenceId": s(output, "evidenceId"),
    "version": n(output, "version"),
    "total": n(output, "total"),
    "sourceRowCount": rawRows.length(),
    "scopedRowCount": rows.length(),
    "inputHash": hash(input),
  }
  { "rows": Json::array(rows), "meta": meta, "input": input }
}

///|
fn report_dimensions_for_row(
  row : Json,
  context : Json,
  metricCtx : Json,
) -> Json {
  let entity = get(metricCtx, "entity")
  let interfaceId = s(metricCtx, "interfaceId")
  let values : Map[String, Json] = Map([])
  for item in arr(get(context, "dimensions")) {
    let code = s(item, "code")
    let descriptor = get(item, "dimension")
    let value = if report_detail_dimension_matches(descriptor, metricCtx) {
      report_dimension_value(row, descriptor, entity, interfaceId)
    } else {
      ""
    }
    values[code] = @json.to_json(value)
  }
  Json::object(values)
}

///|
fn report_group_key(dimensions : Json) -> String {
  let values : Array[Json] = []
  for _, value in obj(dimensions) {
    values.push(value)
  }
  Json::array(values).stringify()
}

///|
fn report_metric_group_values(
  rows : Array[Json],
  metricCtx : Json,
  context : Json,
) -> Json {
  let metric = get(metricCtx, "metric")
  let aggregation = s(metricCtx, "aggregation")
  let sums : Map[String, Double] = Map([])
  let counts : Map[String, Int32] = Map([])
  let distincts : Map[String, Map[String, Bool]] = Map([])
  let maxs : Map[String, Double] = Map([])
  let mins : Map[String, Double] = Map([])
  let dimMaps : Map[String, Json] = Map([])
  let field = s(metric, "field")
  for row in rows {
    if !report_metric_row_filter_ok(row, metric) {
      continue
    }
    let dims = report_dimensions_for_row(row, context, metricCtx)
    let key = report_group_key(dims)
    if !dimMaps.contains(key) {
      dimMaps[key] = dims
    }
    if aggregation == "COUNT" {
      if !field.is_empty() && !report_metric_field_values_present(row, metric) {
        continue
      }
      counts[key] = counts.get(key).unwrap_or(0) + 1
      continue
    }
    if aggregation == "DISTINCT_COUNT" {
      if !report_metric_field_values_present(row, metric) {
        continue
      }
      let valueText = if field.is_empty() {
        row.stringify()
      } else {
        report_value_text(get(row, field))
      }
      let bucket = distincts.get(key)
      match bucket {
        Some(map) => map[valueText] = true
        None => {
          let map : Map[String, Bool] = Map([])
          map[valueText] = true
          distincts[key] = map
        }
      }
      counts[key] = counts.get(key).unwrap_or(0) + 1
      continue
    }
    if !report_metric_field_values_present(row, metric) {
      continue
    }
    let value = report_metric_value(row, metric)
    counts[key] = counts.get(key).unwrap_or(0) + 1
    sums[key] = sums.get(key).unwrap_or(0.0) + value
    match maxs.get(key) {
      Some(old) => if value > old { maxs[key] = value }
      None => maxs[key] = value
    }
    match mins.get(key) {
      Some(old) => if value < old { mins[key] = value }
      None => mins[key] = value
    }
  }
  let keys = if dimMaps.length() > 0 {
    dimMaps.keys().collect()
  } else {
    []
  }
  let values : Map[String, Json] = Map([])
  for key in keys {
    let value = if aggregation == "COUNT" {
      counts.get(key).unwrap_or(0).to_double()
    } else if aggregation == "DISTINCT_COUNT" {
      match distincts.get(key) {
        Some(map) => map.length().to_double()
        None => 0.0
      }
    } else if aggregation == "SUM" {
      sums.get(key).unwrap_or(0.0)
    } else if aggregation == "AVG" {
      let count = counts.get(key).unwrap_or(0)
      if count == 0 { 0.0 } else { sums.get(key).unwrap_or(0.0) / count.to_double() }
    } else if aggregation == "MAX" {
      maxs.get(key).unwrap_or(0.0)
    } else if aggregation == "MIN" {
      mins.get(key).unwrap_or(0.0)
    } else {
      0.0
    }
    values[key] = @json.to_json(value)
  }
  { "values": Json::object(values), "dimensions": Json::object(dimMaps) }
}

///|
fn report_aggregate_all_rows(rows : Array[Json], metricCtx : Json, context : Json) -> Double {
  ignore(context)
  let metric = get(metricCtx, "metric")
  let aggregation = s(metricCtx, "aggregation")
  let field = s(metric, "field")
  let entity = get(metricCtx, "entity")
  let interfaceId = s(metricCtx, "interfaceId")
  ignore(entity)
  ignore(interfaceId)
  let seen : Map[String, Bool] = Map([])
  let mut count = 0
  let mut sum = 0.0
  let mut maximum = 0.0
  let mut minimum = 0.0
  let mut first = true
  for row in rows {
    if !report_metric_row_filter_ok(row, metric) {
      continue
    }
    if aggregation == "COUNT" {
      if !field.is_empty() && !report_metric_field_values_present(row, metric) {
        continue
      }
      count += 1
      continue
    }
    if aggregation == "DISTINCT_COUNT" {
      if !report_metric_field_values_present(row, metric) {
        continue
      }
      let valueText = if field.is_empty() {
        row.stringify()
      } else {
        report_value_text(get(row, field))
      }
      if !seen.contains(valueText) {
        seen[valueText] = true
        count += 1
      }
      continue
    }
    if !report_metric_field_values_present(row, metric) {
      continue
    }
    let value = report_metric_value(row, metric)
    count += 1
    sum += value
    if first || value > maximum {
      maximum = value
    }
    if first || value < minimum {
      minimum = value
    }
    first = false
  }
  if aggregation == "COUNT" || aggregation == "DISTINCT_COUNT" {
    count.to_double()
  } else if aggregation == "SUM" {
    sum
  } else if aggregation == "AVG" {
    if count == 0 { 0.0 } else { sum / count.to_double() }
  } else if aggregation == "MAX" {
    maximum
  } else if aggregation == "MIN" {
    minimum
  } else {
    0.0
  }
}

///|
/// A metric's source is the combination of Agent, interface and entity. Two
/// bound Agents may expose the same field names over different interfaces or
/// default inputs, so detail rows may only compute and project metrics from
/// the primary metric's own source.
fn report_metric_source_key(metricCtx : Json) -> String {
  s(metricCtx, "agentId") + "|" + s(metricCtx, "interfaceId") + "|" +
  s(get(metricCtx, "entity"), "code")
}

///|
/// True when a capability entity is the primary metric's own entity source.
/// Field/owner/department whitelists must not widen to sibling entities of the
/// same Agent that use a different entity code or interface.
fn report_detail_entity_matches(
  item : Json,
  entity : Json,
  interfaceId : String,
) -> Bool {
  let code = s(entity, "code")
  if !code.is_empty() && s(item, "code") == code {
    return true
  }
  !interfaceId.is_empty() && code == interfaceId &&
  s(item, "interfaceId") == interfaceId
}

///|
/// True when a dimension descriptor belongs to the primary metric's own
/// Agent/entity source. A foreign-source dimension must not read or project a
/// same-named field from the primary source's detail rows.
fn report_detail_dimension_matches(
  descriptor : Json,
  primaryMetric : Json,
) -> Bool {
  let descriptorAgent = s(descriptor, "agentId")
  if !descriptorAgent.is_empty() &&
    descriptorAgent != s(primaryMetric, "agentId") {
    return false
  }
  let descriptorEntity = s(descriptor, "entityCode")
  descriptorEntity.is_empty() ||
  descriptorEntity == s(get(primaryMetric, "entity"), "code")
}

///|
/// Resolves a descriptor's source field only when its `sourceFields` mapping
/// applies to the primary metric's entity/interface. A descriptor that maps
/// only other entities/interfaces returns empty instead of falling back to an
/// unscoped field name that could unlock another entity's row field.
fn report_primary_desc_source_field(
  descriptor : Json,
  entity : Json,
  interfaceId : String,
) -> String {
  match get(descriptor, "sourceFields") {
    Object(sourceFields) =>
      if sourceFields.length() > 0 {
        let byEntity = s(get(descriptor, "sourceFields"), s(entity, "code"))
        if !byEntity.is_empty() {
          return byEntity
        }
        let byInterface = s(get(descriptor, "sourceFields"), interfaceId)
        if !byInterface.is_empty() {
          return byInterface
        }
        return ""
      }
    _ => ()
  }
  report_desc_source_field(descriptor, entity, interfaceId)
}

///|
/// Field whitelist for detail rows of the primary metric's source. The
/// resolved context unions fields across every bound Agent; reusing that union
/// for detail projection would let another Agent's field declaration expose an
/// undeclared field from the primary source's rows. The same rule applies to
/// sibling entities/interfaces of the primary Agent: only the primary entity's
/// fields and descriptors mapped to that entity/interface stay allowed.
fn report_detail_source_fields(
  primaryMetric : Json,
  context : Json,
  allowedFields : Array[String],
) -> Array[String] {
  // The resolver records the field whitelist authorized for this metric's own
  // Agent. The union list also contains fields granted by other bound Agents; a
  // same-named grant there must not widen the primary source's projection.
  let scopedAllowed : Array[String] = match get(primaryMetric, "sourceAllowedFields") {
    Array(_) => strings(get(primaryMetric, "sourceAllowedFields"))
    _ => allowedFields
  }
  let capability = get(primaryMetric, "reportCapability")
  if !(capability is Object(_)) || obj(capability).is_empty() {
    return scopedAllowed
  }
  let fields : Array[String] = []
  let entity = get(primaryMetric, "entity")
  let interfaceId = s(primaryMetric, "interfaceId")
  let primarySource = report_metric_source_key(primaryMetric)
  for field in strings(get(capability, "fields")) {
    report_add_allowed_field(fields, field)
  }
  for item in arr(get(capability, "entities")) {
    if !report_detail_entity_matches(item, entity, interfaceId) {
      continue
    }
    for field in strings(get(item, "fields")) {
      report_add_allowed_field(fields, field)
    }
    for key in [s(item, "ownerField"), s(item, "departmentField")] {
      report_add_allowed_field(fields, key)
    }
  }
  for key in [
    s(entity, "ownerField"),
    s(entity, "departmentField"),
    s(capability, "ownerField"),
    s(capability, "departmentField"),
  ] {
    report_add_allowed_field(fields, key)
  }
  match get(capability, "sourceExecution") {
    Object(_) => {
      let source = get(capability, "sourceExecution")
      for key in [s(source, "ownerField"), s(source, "departmentField")] {
        report_add_allowed_field(fields, key)
      }
    }
    _ => ()
  }
  for item in arr(get(context, "metrics")) {
    if report_metric_source_key(item) != primarySource {
      continue
    }
    let metric = get(item, "metric")
    for field in [s(metric, "field"), s(metric, "timeField")] {
      report_add_allowed_field(fields, field)
    }
    match get(metric, "expression") {
      Object(_) => {
        let expression = get(metric, "expression")
        for key in ["left", "right"] {
          report_add_allowed_field(fields, s(expression, key))
        }
      }
      _ => ()
    }
  }
  for item in arr(get(context, "dimensions")) {
    let descriptor = get(item, "dimension")
    if !report_detail_dimension_matches(descriptor, primaryMetric) {
      continue
    }
    report_add_allowed_field(
      fields,
      report_primary_desc_source_field(descriptor, entity, interfaceId),
    )
  }
  for filter in arr(get(capability, "filters")) {
    report_add_allowed_field(
      fields,
      report_primary_desc_source_field(filter, entity, interfaceId),
    )
  }
  // The capability-derived whitelist is still bounded by the caller's resolved
  // field permissions: descriptors whose permission scope the caller lacks
  // never entered `allowedFields`, so their source columns stay unprojectable.
  let permitted : Array[String] = []
  for field in fields {
    if scopedAllowed.contains(field) && !permitted.contains(field) {
      permitted.push(field)
    }
  }
  permitted
}

///|
fn report_project_detail_rows(
  rows : Array[Json],
  spec : Json,
  context : Json,
  primaryMetric : Json,
  allowedFields : Array[String],
) -> Array[Json] {
  let entity = get(primaryMetric, "entity")
  let interfaceId = s(primaryMetric, "interfaceId")
  let capability = get(primaryMetric, "reportCapability")
  let primarySource = report_metric_source_key(primaryMetric)
  let detailFields = report_detail_source_fields(
    primaryMetric,
    context,
    allowedFields,
  )
  let columns : Array[String] = []
  for visualization in arr(get(spec, "visualizations")) {
    if s(visualization, "type") == "TABLE" {
      for item in arr(get(visualization, "columns")) {
        let column = str(item)
        if !columns.contains(column) {
          columns.push(column)
        }
      }
    }
  }
  for code in arr(get(spec, "dimensions")) {
    let code = str(code)
    if !columns.contains(code) {
      columns.push(code)
    }
  }
  for field in strings(get(capability, "fields")) {
    if !columns.contains(field) && report_field_allowed(detailFields, field) {
      columns.push(field)
    }
  }
  for item in arr(get(context, "metrics")) {
    if report_metric_source_key(item) != primarySource {
      continue
    }
    let metric = get(item, "metric")
    for field in [s(metric, "field"), s(metric, "timeField")] {
      if !field.is_empty() && !columns.contains(field) &&
        report_field_allowed(detailFields, field) {
        columns.push(field)
      }
    }
    match get(metric, "expression") {
      Object(_) => {
        for key in ["left", "right"] {
          let field = s(get(metric, "expression"), key)
          if !field.is_empty() && !columns.contains(field) &&
            report_field_allowed(detailFields, field) {
            columns.push(field)
          }
        }
      }
      _ => ()
    }
  }
  for item in arr(get(context, "dimensions")) {
    let descriptor = get(item, "dimension")
    let field = report_primary_desc_source_field(descriptor, entity, interfaceId)
    if !field.is_empty() && !columns.contains(field) &&
      report_field_allowed(detailFields, field) {
      columns.push(field)
    }
  }
  let dimensionMap : Map[String, Json] = Map([])
  for item in arr(get(context, "dimensions")) {
    let descriptor = get(item, "dimension")
    if report_detail_dimension_matches(descriptor, primaryMetric) {
      dimensionMap[s(item, "code")] = descriptor
    }
  }
  let output : Array[Json] = []
  for row in rows {
    let projected : Map[String, Json] = Map([])
    for column in columns {
      if dimensionMap.contains(column) {
        let value = report_dimension_value(row, dimensionMap[column], entity, interfaceId)
        projected[column] = @json.to_json(value)
      } else if get(row, column) != @json.null &&
        report_field_allowed(detailFields, column) {
        projected[column] = get(row, column)
      }
    }
    output.push(Json::object(projected))
  }
  output
}

///|
fn report_dataset_schema(rows : Array[Json], context : Json) -> Json {
  let keys : Array[String] = []
  for row in rows {
    for key, _ in obj(row) {
      if !keys.contains(key) {
        keys.push(key)
      }
    }
  }
  let columns : Array[Json] = []
  for key in keys {
    let label = key
    let dataType = "string"
    columns.push({
      "key": key,
      "label": label,
      "type": dataType,
    })
  }
  ignore(context)
  Json::array(columns)
}

///|
/// Each Agent's report capability can define its own default input and
/// row-scope fields for the same interface/entity. The fetch cache must
/// therefore be keyed by Agent as well so one Agent's scoped rows are never
/// reused as another Agent's metric source.
fn report_interface_cache_key(
  interfaceId : String,
  entityCode : String,
  agentId : String,
) -> String {
  interfaceId + "|" + entityCode + "|" + agentId
}

///|
async fn report_execute_context(
  a : Json,
  context : Json,
  spec : Json,
) -> Json raise {
  let metrics = arr(get(context, "metrics"))
  let interfaceCache : Map[String, Json] = Map([])
  let sourceExecutions : Array[Json] = []
  let partialErrors : Array[Json] = []
  let successfulMetrics : Array[Json] = []
  let successfulValues : Array[Json] = []
  let kpiList : Array[Json] = []
  let kpiMap : Map[String, Json] = Map([])
  let failedMetricCodes : Array[String] = []
  // Fetch each unique Agent interface capability once with row-level scope.
  for metricCtx in metrics {
    let interfaceId = s(metricCtx, "interfaceId")
    let entityCode = s(get(metricCtx, "entity"), "code")
    let cacheKey = report_interface_cache_key(
      interfaceId,
      entityCode,
      s(metricCtx, "agentId"),
    )
    if !interfaceCache.contains(cacheKey) {
      let executionId = "exec-" + uuid()
      let fetched : Json = try {
        let result = report_fetch_scoped_rows(a, metricCtx, context, spec)
        let meta = get(result, "meta")
        let record : Json = {
          "executionId": executionId,
          "interfaceId": interfaceId,
          "agentId": s(metricCtx, "agentId"),
          "capability": s(metricCtx, "interfaceId"),
          "state": "SUCCEEDED",
          "rowCount": arr(get(result, "rows")).length(),
          "sourceRowCount": n(meta, "sourceRowCount"),
          "scopedRowCount": n(meta, "scopedRowCount"),
          "snapshot": s(meta, "snapshot"),
          "asOf": s(meta, "asOf"),
          "evidenceId": s(meta, "evidenceId"),
          "version": n(meta, "version"),
          "inputHash": s(meta, "inputHash"),
          "error": "",
        }
        sourceExecutions.push(record)
        ({ "ok": true, "rows": get(result, "rows"), "meta": meta, "executionId": executionId } : Json)
      } catch {
        Reject(_, code) => {
          let record : Json = {
            "executionId": executionId,
            "interfaceId": interfaceId,
            "agentId": s(metricCtx, "agentId"),
            "capability": s(metricCtx, "interfaceId"),
            "state": "FAILED",
            "rowCount": 0,
            "sourceRowCount": 0,
            "scopedRowCount": 0,
            "snapshot": "",
            "asOf": "",
            "evidenceId": "",
            "version": 0,
            "inputHash": "",
            "error": code,
          }
          sourceExecutions.push(record)
          ({ "ok": false, "error": code, "rows": Json::array([]), "meta": Json::empty_object(), "executionId": executionId } : Json)
        }
        _ => {
          sourceExecutions.push({
            "executionId": executionId,
            "interfaceId": interfaceId,
            "agentId": s(metricCtx, "agentId"),
            "capability": s(metricCtx, "interfaceId"),
            "state": "FAILED",
            "rowCount": 0,
            "error": "REPORT_SOURCE_UNAVAILABLE",
          })
          ({ "ok": false, "error": "REPORT_SOURCE_UNAVAILABLE", "rows": Json::array([]), "meta": Json::empty_object(), "executionId": executionId } : Json)
        }
      }
      interfaceCache[cacheKey] = fetched
    }
    let fetched = interfaceCache[cacheKey]
    if !flag(fetched, "ok") {
      failedMetricCodes.push(s(metricCtx, "code"))
      let errorCode = s(fetched, "error")
      partialErrors.push({
        "metric": s(metricCtx, "code"),
        "label": s(get(metricCtx, "metric"), "label"),
        "agentId": s(metricCtx, "agentId"),
        "interfaceId": interfaceId,
        "executionId": s(fetched, "executionId"),
        "stage": "FETCH_OR_SCOPE",
        "error": errorCode,
        "hint": if errorCode.contains("DENIED") || errorCode.contains("FORBIDDEN") {
          "当前权限或数据范围不允许，请联系负责人确认授权"
        } else if errorCode.contains("FILTER") || errorCode.contains("INPUT") || errorCode.contains("PARAM") {
          "请检查筛选条件和接口参数映射"
        } else {
          "来源接口或数据返回异常，可携带执行编号重试"
        },
        "message": "指标 " + s(get(metricCtx, "metric"), "label") + " 获取失败",
      })
      continue
    }
    let rows = arr(get(fetched, "rows"))
    successfulMetrics.push(metricCtx)
    successfulValues.push({
      "metric": metricCtx,
      "aggregation": report_metric_group_values(rows, metricCtx, context),
    })
    let metric = get(metricCtx, "metric")
    let value = report_aggregate_all_rows(rows, metricCtx, context)
    let currency = s(metric, "currency")
    let decimals = if currency.is_empty() { 0 } else { 2 }
    let kpi : Json = {
      "code": s(metricCtx, "code"),
      "label": s(metric, "label"),
      "description": s(metric, "description"),
      "unit": s(metric, "unit"),
      "currency": currency,
      "aggregation": s(metric, "aggregation"),
      "formulaVersion": s(metric, "formulaVersion"),
      "permissionScope": s(metric, "permissionScope"),
      "exportable": get(metric, "exportable") != Json::boolean(false),
      "value": @json.to_json(value),
      "formatted": report_format_number(value, decimals),
      "executionId": s(fetched, "executionId"),
    }
    kpiList.push(kpi)
    kpiMap[s(metricCtx, "code")] = kpi
  }
  // Merge grouped metrics into one aggregated table.
  let merged : Map[String, Map[String, Json]] = Map([])
  let mergedDimensions : Map[String, Json] = Map([])
  for entry in successfulValues {
    let metricCtx = get(entry, "metric")
    let code = s(metricCtx, "code")
    let grouped = get(entry, "aggregation")
    for key, value in obj(get(grouped, "values")) {
      let row = match merged.get(key) {
        Some(existing) => existing
        None => {
          let map : Map[String, Json] = Map([])
          merged[key] = map
          map
        }
      }
      if !mergedDimensions.contains(key) {
        mergedDimensions[key] = get(get(grouped, "dimensions"), key)
      }
      row[code] = value
    }
  }
  // Keep rows with only dimensions + metrics; include missing metric as 0.
  let dimensionList = arr(get(context, "dimensions"))
  let metricCodes = successfulMetrics.map(item => s(item, "code"))
  let keys = merged.keys().collect()
  let firstDimension = if dimensionList.is_empty() {
    ""
  } else {
    s(dimensionList[0], "code")
  }
  let firstDesc = if dimensionList.is_empty() {
    @json.null
  } else {
    get(dimensionList[0], "dimension")
  }
  let descending = s(firstDesc, "defaultSort") == "desc"
  keys.sort_by((left, right) => {
    let leftDims = mergedDimensions.get(left).unwrap_or(@json.null)
    let rightDims = mergedDimensions.get(right).unwrap_or(@json.null)
    let l = report_value_text(get(leftDims, firstDimension))
    let r = report_value_text(get(rightDims, firstDimension))
    report_aggregate_sort_compare(l, r, descending)
  })
  let aggregatedRows : Array[Json] = []
  for key in keys {
    let rowMap = merged[key]
    let dims = mergedDimensions.get(key).unwrap_or(@json.null)
    let out = obj(dims).copy()
    for code in metricCodes {
      if rowMap.contains(code) {
        out[code] = rowMap[code]
      } else {
        out[code] = @json.to_json(0)
      }
    }
    aggregatedRows.push(Json::object(out))
  }
  let comparisons = report_compute_comparisons(spec, context, aggregatedRows)
  let allFailed = successfulMetrics.is_empty()
  let partial = !allFailed && !failedMetricCodes.is_empty()
  let state = if allFailed {
    "FAILED"
  } else if partial {
    "PARTIAL"
  } else {
    "COMPLETED"
  }
  let firstError = if partialErrors.is_empty() {
    ""
  } else {
    s(partialErrors[0], "error")
  }
  let primaryMetric = if successfulMetrics.is_empty() {
    @json.null
  } else {
    successfulMetrics[0]
  }
  let detailRows = if primaryMetric == @json.null {
    []
  } else {
    let cacheKey = report_interface_cache_key(
      s(primaryMetric, "interfaceId"),
      s(get(primaryMetric, "entity"), "code"),
      s(primaryMetric, "agentId"),
    )
    let fetched = interfaceCache[cacheKey]
    let rawRows = arr(get(fetched, "rows"))
    let projected = report_project_detail_rows(
      rawRows,
      spec,
      context,
      primaryMetric,
      strings(get(context, "allowedFields")),
    )
    let limit = REPORT_DATASET_ROW_LIMIT
    let limited : Array[Json] = []
    let max = if projected.length() < limit { projected.length() } else { limit }
    for i in 0..<max {
      limited.push(projected[i])
    }
    limited
  }
  let totalRows = if primaryMetric == @json.null {
    0
  } else {
    let cacheKey = report_interface_cache_key(
      s(primaryMetric, "interfaceId"),
      s(get(primaryMetric, "entity"), "code"),
      s(primaryMetric, "agentId"),
    )
    arr(get(interfaceCache[cacheKey], "rows")).length()
  }
  let truncated = detailRows.length() < totalRows
  let empty = totalRows == 0 || aggregatedRows.is_empty()
  let schema = report_dataset_schema(detailRows, context)
  let detailDatasets : Array[Json] = []
  let seenDetailSources : Array[String] = []
  for metricCtx in successfulMetrics {
    let sourceKey = report_metric_source_key(metricCtx)
    if seenDetailSources.contains(sourceKey) { continue }
    seenDetailSources.push(sourceKey)
    let cacheKey = report_interface_cache_key(
      s(metricCtx, "interfaceId"),
      s(get(metricCtx, "entity"), "code"),
      s(metricCtx, "agentId"),
    )
    let fetched = interfaceCache[cacheKey]
    let rawRows = arr(get(fetched, "rows"))
    let projected = report_project_detail_rows(
      rawRows,
      spec,
      context,
      metricCtx,
      strings(get(context, "allowedFields")),
    )
    let max = if projected.length() < REPORT_DATASET_ROW_LIMIT { projected.length() } else { REPORT_DATASET_ROW_LIMIT }
    let sourceRows : Array[Json] = []
    for index in 0..<max { sourceRows.push(projected[index]) }
    detailDatasets.push({
      "sourceKey": sourceKey,
      "agentId": s(metricCtx, "agentId"),
      "interfaceId": s(metricCtx, "interfaceId"),
      "entity": s(get(metricCtx, "entity"), "code"),
      "entityLabel": s(get(metricCtx, "entity"), "label"),
      "schema": report_dataset_schema(sourceRows, context),
      "rows": Json::array(sourceRows),
      "totalRows": rawRows.length(),
      "truncated": Json::boolean(sourceRows.length() < rawRows.length()),
    })
  }
  let dataAsOf = str(db("select to_jsonb(now())"))
  {
    "state": state,
    "errorCode": firstError,
    "errorMessage": if partialErrors.is_empty() {
      ""
    } else {
      "部分指标获取失败：" + partialErrors.map(item => s(item, "message") + "（" + s(item, "error") + "）").join("；")
    },
    "schema": schema,
    "rows": Json::array(detailRows),
    "totalRows": totalRows,
    "aggregatedRows": Json::array(aggregatedRows),
    "comparisons": Json::array(comparisons),
    "kpi": Json::object(kpiMap),
    "kpiList": Json::array(kpiList),
    "partialErrors": Json::array(partialErrors),
    "failedMetricCodes": Json::array(failedMetricCodes.map(x => Json::string(x))),
    "sourceExecutions": Json::array(sourceExecutions),
    "detailDatasets": Json::array(detailDatasets),
    "dataAsOf": dataAsOf,
    "empty": empty,
    "truncated": truncated,
    "completeness": if state == "PARTIAL" { "PARTIAL" } else if state == "COMPLETED" { "COMPLETE" } else { "FAILED" },
    "executionIds": Json::array(sourceExecutions.map(item => Json::string(s(item, "executionId")))),
  }
}
///|
/// Parse the leading `YYYY` or `YYYY-MM` period from a time dimension label.
/// Non-calendar or unsupported labels return `None` so comparisons fail closed
/// instead of silently choosing an unrelated row.
fn report_period_parse(label : String, granularity : String) -> (Int32, Int32)? {
  let length = label.length()
  if length < 4 {
    return None
  }
  for i in 0..<4 {
    let code = label[i]
    if code < '0' || code > '9' {
      return None
    }
  }
  let year = @string.parse_int(label[0:4].to_owned()) catch { _ => -1 }
  if year < 0 {
    return None
  }
  if granularity == "YEAR" {
    return Some((year, 0))
  }
  if granularity != "MONTH" || length < 7 || label[4] != '-' ||
    label[5] < '0' || label[5] > '9' || label[6] < '0' || label[6] > '9' {
    return None
  }
  let month = @string.parse_int(label[5:7].to_owned()) catch { _ => -1 }
  if month < 1 || month > 12 {
    return None
  }
  Some((year, month))
}

///|
fn report_period_pad(value : Int32, width : Int32) -> String {
  let text = value.to_string()
  let padding = width - text.length()
  if padding <= 0 {
    return text
  }
  let builder = StringBuilder()
  for _ in 0..<padding {
    builder.write_string("0")
  }
  builder.write_string(text)
  builder.to_string()
}

///|
fn report_period_key(year : Int32, month : Int32, granularity : String) -> String {
  if granularity == "MONTH" {
    report_period_pad(year, 4) + "-" + report_period_pad(month, 2)
  } else {
    report_period_pad(year, 4)
  }
}

///|
/// Calendar-adjacent base period: MOM is the exact previous month (wrapping
/// January to December of the previous year), YOY is the same month one year
/// earlier, and YEAR dimensions only support YOY. A missing calendar period
/// is never guessed from an arbitrary preceding row.
fn report_comparison_base_key(
  currentKey : String,
  kind : String,
  granularity : String,
) -> String? {
  match report_period_parse(currentKey, granularity) {
    None => None
    Some((year, month)) => {
      if granularity == "MONTH" {
        if kind == "YOY" {
          return Some(report_period_key(year - 1, month, granularity))
        }
        if kind == "MOM" {
          if month == 1 {
            return Some(report_period_key(year - 1, 12, granularity))
          }
          return Some(report_period_key(year, month - 1, granularity))
        }
        return None
      }
      if granularity == "YEAR" && kind == "YOY" {
        return Some(report_period_key(year - 1, 0, granularity))
      }
      None
    }
  }
}

///|
fn report_comparison_aggregation(context : Json, metric : String) -> String {
  for item in arr(get(context, "metrics")) {
    if s(item, "code") == metric {
      return s(item, "aggregation")
    }
  }
  ""
}

///|
/// Combine the already grouped rows of one period. Additive (SUM/COUNT) and
/// extreme (MAX/MIN) aggregations can be folded safely across the remaining
/// dimensions; AVG and DISTINCT_COUNT cannot be reconstructed from group
/// values and fail closed when several groups are present.
fn report_comparison_period_value(
  rows : Array[Json],
  metric : String,
  aggregation : String,
) -> Double? {
  if rows.is_empty() {
    return None
  }
  if rows.length() == 1 {
    let value = get(rows[0], metric)
    if value == @json.null {
      return None
    }
    return Some(report_json_double(value))
  }
  if aggregation == "SUM" || aggregation == "COUNT" {
    let mut total = 0.0
    for row in rows {
      let value = get(row, metric)
      if value == @json.null {
        return None
      }
      total += report_json_double(value)
    }
    return Some(total)
  }
  if aggregation == "MAX" || aggregation == "MIN" {
    let first = get(rows[0], metric)
    if first == @json.null {
      return None
    }
    let mut result = report_json_double(first)
    for row in rows {
      let value = get(row, metric)
      if value == @json.null {
        return None
      }
      let number = report_json_double(value)
      if (aggregation == "MAX" && number > result) ||
        (aggregation == "MIN" && number < result) {
        result = number
      }
    }
    return Some(result)
  }
  None
}

///|
/// Controlled period-over-period comparison (同比/环比). It only compares
/// already fetched, permission-filtered aggregate rows; if the exact calendar
/// base period is not present in the current scope it reports unavailable
/// instead of guessing from whichever row happens to precede it.
fn report_compute_comparisons(
  spec : Json,
  context : Json,
  aggregatedRows : Array[Json],
) -> Array[Json] {
  let output : Array[Json] = []
  let requested = arr(get(spec, "comparisons"))
  if requested.is_empty() {
    return output
  }
  let mut dimensionCode = ""
  let mut granularity = ""
  for item in arr(get(context, "dimensions")) {
    let descriptor = get(item, "dimension")
    let code = s(item, "code")
    let transform = s(descriptor, "transform")
    let lower = code.to_lower()
    if transform == "MONTH" || lower.contains("month") {
      dimensionCode = code
      granularity = "MONTH"
      break
    }
    if granularity.is_empty() &&
      (transform == "YEAR" || lower.contains("year")) {
      dimensionCode = code
      granularity = "YEAR"
    }
  }
  let mut currentKey = ""
  let mut currentYear = -1
  let mut currentMonth = -1
  if !dimensionCode.is_empty() && !granularity.is_empty() {
    for row in aggregatedRows {
      let label = report_value_text(get(row, dimensionCode))
      match report_period_parse(label, granularity) {
        Some((year, month)) => {
          if year > currentYear ||
            (year == currentYear && month > currentMonth) {
            currentYear = year
            currentMonth = month
            currentKey = report_period_key(year, month, granularity)
          }
        }
        None => ()
      }
    }
  }
  for comparison in requested {
    let metric = s(comparison, "metric")
    let kind = s(comparison, "type")
    let aggregation = report_comparison_aggregation(context, metric)
    let mut reason = ""
    let mut currentPeriod = ""
    let mut basePeriod = ""
    let mut currentValue : Double? = None
    let mut baseValue : Double? = None
    if dimensionCode.is_empty() || granularity.is_empty() ||
      currentKey.is_empty() {
      reason = "当前报表缺少可比较的月份或年度维度数据"
    } else if aggregation.is_empty() {
      reason = "当前报表指标未声明可比较的聚合方式"
    } else {
      match report_comparison_base_key(currentKey, kind, granularity) {
        None => reason = "当前对比类型需要月份维度数据"
        Some(baseKey) => {
          let currentRows : Array[Json] = []
          let baseRows : Array[Json] = []
          for row in aggregatedRows {
            let label = report_value_text(get(row, dimensionCode))
            match report_period_parse(label, granularity) {
              Some((year, month)) => {
                let key = report_period_key(year, month, granularity)
                if key == currentKey {
                  currentRows.push(row)
                  if currentPeriod.is_empty() || label > currentPeriod {
                    currentPeriod = label
                  }
                } else if key == baseKey {
                  baseRows.push(row)
                  if basePeriod.is_empty() || label > basePeriod {
                    basePeriod = label
                  }
                }
              }
              None => ()
            }
          }
          if currentRows.is_empty() {
            reason = "当前数据范围不包含最新统计周期"
          } else if baseRows.is_empty() {
            reason = "当前数据范围不包含上一周期，请选择包含对比周期的筛选范围"
          } else {
            match report_comparison_period_value(currentRows, metric, aggregation) {
              None => {
                reason = "当前报表的分组维度或指标聚合方式无法可靠计算对比"
              }
              Some(value) => {
                match report_comparison_period_value(baseRows, metric, aggregation) {
                  None => {
                    reason = "当前报表的分组维度或指标聚合方式无法可靠计算对比"
                  }
                  Some(base) => {
                    currentValue = Some(value)
                    baseValue = Some(base)
                  }
                }
              }
            }
          }
        }
      }
    }
    match (currentValue, baseValue) {
      (Some(current), Some(base)) => {
        let delta = current - base
        let pct = if base == 0.0 {
          ""
        } else {
          report_format_number(delta / base * 100.0, 2) + "%"
        }
        output.push({
          "metric": metric,
          "type": kind,
          "available": true,
          "reason": "",
          "currentPeriod": currentPeriod,
          "basePeriod": basePeriod,
          "current": @json.to_json(current),
          "base": @json.to_json(base),
          "delta": @json.to_json(delta),
          "deltaPercent": pct,
        })
      }
      _ => {
        if reason.is_empty() {
          reason = "当前数据范围不包含上一周期，请选择包含对比周期的筛选范围"
        }
        output.push({
          "metric": metric,
          "type": kind,
          "available": false,
          "reason": reason,
          "currentPeriod": currentPeriod,
          "basePeriod": "",
          "current": @json.null,
          "base": @json.null,
          "delta": @json.null,
          "deltaPercent": "",
        })
      }
    }
  }
  output
}
