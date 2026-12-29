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
  let leftLen = left.length()
  let rightLen = right.length()
  let mut i = 0
  let mut j = 0
  while i < leftLen && j < rightLen {
    let mut lc = left[i].to_int()
    let mut rc = right[j].to_int()
    let mut lStep = 1
    let mut rStep = 1
    if lc >= 0xD800 && lc <= 0xDBFF && i + 1 < leftLen {
      let low = left[i + 1].to_int()
      if low >= 0xDC00 && low <= 0xDFFF {
        lc = 0x10000 + ((lc - 0xD800) << 10) + (low - 0xDC00)
        lStep = 2
      }
    }
    if rc >= 0xD800 && rc <= 0xDBFF && j + 1 < rightLen {
      let low = right[j + 1].to_int()
      if low >= 0xDC00 && low <= 0xDFFF {
        rc = 0x10000 + ((rc - 0xD800) << 10) + (low - 0xDC00)
        rStep = 2
      }
    }
    if lc != rc {
      return if lc < rc { -1 } else { 1 }
    }
    i += lStep
    j += rStep
  }
  if i < leftLen {
    1
  } else if j < rightLen {
    -1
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
  let chars = text.trim()
  if chars.is_empty() {
    return None
  }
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
fn report_digits_at(text : StringView, start : Int32, count : Int32) -> Int32? {
  if start < 0 || count <= 0 || start + count > text.length() {
    return None
  }
  let mut value = 0
  for offset in 0..<count {
    let c = text[start + offset]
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
  let chars = text.trim()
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
/// Pre-parsed right-hand operand of a report comparison. Filter bounds are
/// fixed for the whole row scan, so parsing them once per filter instead of
/// once per row avoids repeated date/number scans on every dataset row.
priv struct PreparedCompareValue {
  json : Json
  dateMillis : Int64?
  number : Double?
  text : String
}

///|
fn report_prepare_compare_value(value : Json) -> PreparedCompareValue {
  {
    json: value,
    dateMillis: report_date_millis(value),
    number: report_numeric_value(value),
    text: report_value_text(value),
  }
}

///|
/// Filters compare according to the value domain: dates chronologically,
/// numeric strings/numbers numerically, and other text lexicographically.
/// Comparing against a prepared operand preserves that order exactly.
fn report_compare_values_prepared(left : Json, right : PreparedCompareValue) -> Int32 {
  match (left, right.json) {
    (Number(x, ..), Number(y, ..)) => report_compare_doubles(x, y)
    _ => {
      if right.dateMillis is Some(rightDate) {
        if report_date_millis(left) is Some(leftDate) {
          return report_compare_ints(leftDate, rightDate)
        }
      }
      if right.number is Some(rightNumber) {
        if report_numeric_value(left) is Some(leftNumber) {
          return report_compare_doubles(leftNumber, rightNumber)
        }
      }
      report_compare_text(report_value_text(left), right.text)
    }
  }
}

///|
/// Row-side operand of a multi-operand filter (BETWEEN/IN), parsed at most
/// once per row instead of once per comparison bound. Date and numeric parsing
/// is only performed when the filter's constant operands require that domain.
priv struct PreparedLeftValue {
  json : Json
  dateMillis : Int64?
  number : Double?
}

///|
fn report_prepare_left_value(
  value : Json,
  needsDate : Bool,
  needsNumber : Bool,
) -> PreparedLeftValue {
  {
    json: value,
    dateMillis: if needsDate { report_date_millis(value) } else { None },
    number: if needsNumber { report_numeric_value(value) } else { None },
  }
}

///|
fn report_compare_left_prepared(
  left : PreparedLeftValue,
  right : PreparedCompareValue,
) -> Int32 {
  match (left.json, right.json) {
    (Number(x, ..), Number(y, ..)) => report_compare_doubles(x, y)
    _ => {
      if right.dateMillis is Some(rightDate) {
        if left.dateMillis is Some(leftDate) {
          return report_compare_ints(leftDate, rightDate)
        }
      }
      if right.number is Some(rightNumber) {
        if left.number is Some(leftNumber) {
          return report_compare_doubles(leftNumber, rightNumber)
        }
      }
      report_compare_text(report_value_text(left.json), right.text)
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
#warnings("-unused_value")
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
priv struct PreparedFilter {
  field : String
  fieldSensitive : Bool
  shapeOk : Bool
  operator_ : String
  containsText : String
  upperExclusive : Bool
  compares : Array[PreparedCompareValue]
  needsDate : Bool
  needsNumber : Bool
}

///|
/// Validates the filter value shape and pre-parses its comparison operands
/// once, so the row loop does not repeat shape checks and constant parsing.
fn report_prepare_filter(filter : Json, field : String) -> PreparedFilter {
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
  let compares : Array[PreparedCompareValue] = []
  let mut upperExclusive = false
  let mut containsText = ""
  if shapeOk {
    match operator_ {
      "BETWEEN" => {
        let items = arr(expected)
        compares.push(report_prepare_compare_value(items[0]))
        compares.push(report_prepare_compare_value(items[1]))
        upperExclusive = report_is_date_like(items[1])
      }
      "IN" => {
        for item in arr(expected) {
          compares.push(report_prepare_compare_value(item))
        }
      }
      "CONTAINS" => {
        containsText = report_value_text(expected)
      }
      _ => {
        compares.push(report_prepare_compare_value(expected))
      }
    }
  }
  let mut needsDate = false
  let mut needsNumber = false
  for item in compares {
    if item.dateMillis is Some(_) {
      needsDate = true
    }
    if item.number is Some(_) {
      needsNumber = true
    }
  }
  {
    field: field,
    fieldSensitive: report_sensitive_field(field),
    shapeOk: shapeOk,
    operator_: operator_,
    containsText: containsText,
    upperExclusive: upperExclusive,
    compares: compares,
    needsDate: needsDate,
    needsNumber: needsNumber,
  }
}

///|
fn report_prepared_filter_matches(row : Json, plan : PreparedFilter) -> Bool {
  if plan.field.is_empty() {
    return false
  }
  if plan.fieldSensitive {
    return false
  }
  let value = get(row, plan.field)
  if value == @json.null {
    return false
  }
  if !plan.shapeOk {
    return false
  }
  match plan.operator_ {
    "BETWEEN" => {
      if plan.needsDate || plan.needsNumber {
        let left = report_prepare_left_value(
          value,
          plan.needsDate,
          plan.needsNumber,
        )
        let upper = if plan.upperExclusive {
          report_compare_left_prepared(left, plan.compares[1]) < 0
        } else {
          report_compare_left_prepared(left, plan.compares[1]) <= 0
        }
        report_compare_left_prepared(left, plan.compares[0]) >= 0 && upper
      } else {
        let upper = if plan.upperExclusive {
          report_compare_values_prepared(value, plan.compares[1]) < 0
        } else {
          report_compare_values_prepared(value, plan.compares[1]) <= 0
        }
        report_compare_values_prepared(value, plan.compares[0]) >= 0 && upper
      }
    }
    "EQ" => report_compare_values_prepared(value, plan.compares[0]) == 0
    "NE" => report_compare_values_prepared(value, plan.compares[0]) != 0
    "IN" =>
      if plan.needsDate || plan.needsNumber {
        let left = report_prepare_left_value(
          value,
          plan.needsDate,
          plan.needsNumber,
        )
        plan.compares.iter().any(item => report_compare_left_prepared(left, item) == 0)
      } else {
        plan.compares.iter().any(item => report_compare_values_prepared(value, item) == 0)
      }
    "GTE" => report_compare_values_prepared(value, plan.compares[0]) >= 0
    "LTE" => report_compare_values_prepared(value, plan.compares[0]) <= 0
    "GT" => report_compare_values_prepared(value, plan.compares[0]) > 0
    "LT" => report_compare_values_prepared(value, plan.compares[0]) < 0
    "CONTAINS" => report_value_text(value).contains(plan.containsText)
    _ => false
  }
}

///|
fn report_is_date_like(value : Json) -> Bool {
  if value is String(_) {
    let text = str(value).trim()
    if text.length() < 7 {
      return false
    }
    text[0] >= '0' && text[0] <= '9' && text[1] >= '0' && text[1] <= '9' &&
    text[2] >= '0' && text[2] <= '9' && text[3] >= '0' && text[3] <= '9' &&
    text[4] == '-'
  } else {
    false
  }
}

///|
priv struct PreparedRowFilter {
  descriptorValid : Bool
  sourceField : String
  plan : PreparedFilter
}

///|
priv struct PreparedMetricRowFilter {
  enabled : Bool
  checkField : String
  plan : PreparedFilter
  key : String
}

///|
fn report_prepare_metric_row_filter(metric : Json) -> PreparedMetricRowFilter {
  let rowFilter = get(metric, "rowFilter")
  if !(rowFilter is Object(_)) || s(rowFilter, "field").is_empty() {
    return {
      enabled: false,
      checkField: "",
      plan: report_prepare_filter(@json.null, ""),
      key: "",
    }
  }
  let checkField = s(rowFilter, "field")
  let resolved = report_primary_desc_source_field(rowFilter, Json::empty_object(), "")
  {
    enabled: true,
    checkField: checkField,
    plan: report_prepare_filter(rowFilter, resolved),
    key: checkField + "|" + resolved + "|" + rowFilter.stringify(),
  }
}

///|
fn report_metric_row_filter_ok_plan(row : Json, plan : PreparedMetricRowFilter) -> Bool {
  if !plan.enabled {
    return true
  }
  if get(row, plan.checkField) == @json.null {
    return false
  }
  report_prepared_filter_matches(row, plan.plan)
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
fn report_row_owner_fields(capability : Json, entity : Json) -> Array[String] {
  let declared = report_owner_field(capability, entity)
  if !declared.is_empty() {
    [declared]
  } else {
    ["ownerId", "owner_id", "employeeId", "salesperson", "salesRep", "createdBy", "created_by"]
  }
}

///|
fn report_row_owner_from_fields(row : Json, fields : Array[String]) -> String? {
  for key in fields {
    let value = get(row, key)
    if value != @json.null {
      let text = report_value_text(value)
      if !text.is_empty() {
        return Some(text)
      }
    }
  }
  None
}

///|
/// Per-row reference wrapper kept for whitebox tests; production scope
/// filtering uses `report_row_owner_from_fields` with a prepared scope plan.
#warnings("-unused_value")
fn report_row_owner(row : Json, capability : Json, entity : Json) -> String? {
  report_row_owner_from_fields(row, report_row_owner_fields(capability, entity))
}

///|
/// Row-invariant parts of row scope filtering, resolved once per fetched
/// source instead of once per row. A source can hold up to
/// `REPORT_DATASET_ROW_LIMIT` rows; rebuilding the department field lookup,
/// owner-field candidates and the permitted-subject list per row dominates
/// scope filtering on large sources.
priv struct PreparedRowScope {
  departmentField : String
  explicitDepartment : Bool
  departmentScope : Bool
  policy : String
  ownerFields : Array[String]
  permittedSubjects : Map[String, Bool]
  subject : String
  department : String
}

///|
fn report_prepare_row_scope(
  a : Json,
  scope : Json,
  capability : Json,
  entity : Json,
) -> PreparedRowScope {
  let policy = s(scope, "rowPolicy")
  let (departmentField, explicitDepartment) = report_department_field(capability, entity)
  let permittedSubjects : Map[String, Bool] = Map([])
  if policy == "AUTHORIZED_SUBORDINATES" {
    for subject in strings(get(scope, "permittedSubjects")) {
      permittedSubjects[subject] = true
    }
  }
  {
    departmentField: departmentField,
    explicitDepartment: explicitDepartment,
    departmentScope: policy == "CURRENT_DEPARTMENT",
    policy: policy,
    ownerFields: report_row_owner_fields(capability, entity),
    permittedSubjects: permittedSubjects,
    subject: s(a, "subject"),
    department: s(a, "department"),
  }
}

///|
fn report_row_in_scope_prepared(row : Json, plan : PreparedRowScope) -> Bool {
  let departmentValue = get(row, plan.departmentField)
  if departmentValue != @json.null {
    let departmentText = report_value_text(departmentValue)
    if !departmentText.is_empty() {
      if departmentText != plan.department {
        return false
      }
    } else if plan.explicitDepartment || plan.departmentScope {
      // Department-wide rows require a verifiable department value; a missing
      // or empty value must fail closed instead of being treated as in-scope.
      return false
    }
  } else if plan.explicitDepartment || plan.departmentScope {
    return false
  }
  if plan.policy == "CURRENT_USER_ONLY" {
    match report_row_owner_from_fields(row, plan.ownerFields) {
      Some(owner) => owner == plan.subject
      None => false
    }
  } else if plan.policy == "AUTHORIZED_SUBORDINATES" {
    match report_row_owner_from_fields(row, plan.ownerFields) {
      Some(owner) => plan.permittedSubjects.get(owner).unwrap_or(false)
      None => false
    }
  } else if plan.policy == "CURRENT_DEPARTMENT" {
    true
  } else {
    false
  }
}

///|
/// Per-row contract wrapper kept for whitebox tests and direct callers.
/// Production source scoping prepares one plan per fetch with
/// `report_prepare_row_scope` and calls `report_row_in_scope_prepared`.
#warnings("-unused_value")
fn report_row_in_scope(
  row : Json,
  a : Json,
  scope : Json,
  capability : Json,
  entity : Json,
) -> Bool {
  report_row_in_scope_prepared(
    row,
    report_prepare_row_scope(a, scope, capability, entity),
  )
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
  let rowScope = report_prepare_row_scope(a, scope, capability, entity)
  let departmentField = rowScope.departmentField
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
  let preparedFilters : Array[PreparedRowFilter] = []
  for filter in arr(get(spec, "filters")) {
    let field = s(filter, "field")
    let descriptor = report_find_filter_def(filterDefs, field, metricAgentId)
    if descriptor == @json.null {
      preparedFilters.push({
        descriptorValid: false,
        sourceField: "",
        plan: report_prepare_filter(filter, ""),
      })
    } else {
      let definition = get(descriptor, "definition")
      let sourceField = report_primary_desc_source_field(definition, entity, interfaceId)
      preparedFilters.push({
        descriptorValid: true,
        sourceField: sourceField,
        plan: report_prepare_filter(filter, sourceField),
      })
    }
  }
  for row in rawRows {
    if !report_row_in_scope_prepared(row, rowScope) {
      continue
    }
    let mut matches = true
    for item in preparedFilters {
      check(item.descriptorValid, 422, "REPORT_FILTER_INVALID")
      check(get(row, item.sourceField) != @json.null, 502, "REPORT_FILTER_FIELD_MISSING")
      if !report_prepared_filter_matches(row, item.plan) {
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
fn report_dimension_transform_code(text : String) -> Int32 {
  if text == "MONTH" {
    1
  } else if text == "DAY" {
    2
  } else if text == "YEAR" {
    3
  } else if text == "QUARTER" {
    4
  } else {
    0
  }
}

///|
fn report_dimension_transform_value(raw : String, transform : Int32) -> String {
  if raw.is_empty() {
    return ""
  }
  if transform == 1 {
    raw[:7].to_owned()
  } else if transform == 2 {
    raw[:10].to_owned()
  } else if transform == 3 {
    raw[:4].to_owned()
  } else if transform == 4 {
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
/// Row-invariant projection of one report dimension: whether it belongs to the
/// current metric source and which row field/transform it reads. Resolving this
/// once per source instead of per row avoids repeated descriptor lookups and
/// sensitive-field checks in the 50k-row aggregation loop.
priv struct PreparedDimension {
  code : String
  field : String
  transform : Int32
  usable : Bool
}

///|
fn report_prepare_dimensions(
  context : Json,
  metricCtx : Json,
) -> Array[PreparedDimension] {
  let entity = get(metricCtx, "entity")
  let interfaceId = s(metricCtx, "interfaceId")
  let prepared : Array[PreparedDimension] = []
  let indexByCode : Map[String, Int32] = Map([])
  for item in arr(get(context, "dimensions")) {
    let code = s(item, "code")
    let descriptor = get(item, "dimension")
    let mut field = ""
    let mut usable = false
    if report_detail_dimension_matches(descriptor, metricCtx) {
      field = report_primary_desc_source_field(descriptor, entity, interfaceId)
      usable = !field.is_empty() && !report_sensitive_field(field)
    }
    let transform = report_dimension_transform_code(s(descriptor, "transform"))
    let dim : PreparedDimension = {
      code: code,
      field: field,
      transform: transform,
      usable: usable,
    }
    // A duplicated dimension code overwrites the earlier value while keeping
    // its first position in the dimension object; normalize once here so the
    // ordered values and cached group key follow the same contract.
    match indexByCode.get(code) {
      Some(index) => prepared[index] = dim
      None => {
        indexByCode[code] = prepared.length()
        prepared.push(dim)
      }
    }
  }
  prepared
}

///|
fn report_dimension_value_prepared(row : Json, dim : PreparedDimension) -> String {
  if !dim.usable {
    return ""
  }
  report_dimension_transform_value(
    report_value_text(get(row, dim.field)),
    dim.transform,
  )
}

///|
/// Appends one JSON string token for a dimension value. Plain values (the
/// common case: dates and business codes) are written directly; anything with
/// JSON-special or control code units falls back to the canonical encoder so
/// the generated group key stays byte-for-byte identical to JSON.stringify.
fn report_append_json_string(builder : StringBuilder, text : String) -> Unit {
  let length = text.length()
  let mut needsEscaping = false
  for i in 0..<length {
    let code = text[i].to_int()
    if code < 0x20 || code == 0x22 || code == 0x5C {
      needsEscaping = true
      break
    }
  }
  if needsEscaping {
    builder.write_string(@json.to_json(text).stringify())
  } else {
    builder.write_char('"')
    builder.write_string(text)
    builder.write_char('"')
  }
}

///|
/// Builds one row's dimension object and its stable group key once for the
/// whole source. Dimension values and the key are rebuilt without allocating
/// an intermediate Json object/array per row; only a newly seen group
/// materializes its Json dimension object and caches it by key.
fn report_row_dimensions_cached(
  row : Json,
  dimensions : Array[PreparedDimension],
  values : Array[String],
  builder : StringBuilder,
  cache : Map[String, Json],
) -> (Json, String) {
  for i in 0..<dimensions.length() {
    values[i] = report_dimension_value_prepared(row, dimensions[i])
  }
  builder.reset(keep_capacity=true)
  builder.write_char('[')
  for i in 0..<values.length() {
    if i > 0 {
      builder.write_char(',')
    }
    report_append_json_string(builder, values[i])
  }
  builder.write_char(']')
  let key = builder.to_string()
  match cache.get(key) {
    Some(dims) => (dims, key)
    None => {
      let dimsMap : Map[String, Json] = Map([])
      for i in 0..<dimensions.length() {
        dimsMap[dimensions[i].code] = @json.to_json(values[i])
      }
      let dims = Json::object(dimsMap)
      cache[key] = dims
      (dims, key)
    }
  }
}

///|
/// Builds one row's dimension object and its stable group key from scratch.
/// Production aggregation uses `report_row_dimensions_cached`; this wrapper
/// keeps the original per-row contract for reference and whitebox tests.
#warnings("-unused_value")
fn report_row_dimensions(
  row : Json,
  dimensions : Array[PreparedDimension],
) -> (Json, String) {
  if dimensions.is_empty() {
    return (Json::empty_object(), "[]")
  }
  let values = Array::make(dimensions.length(), "")
  let builder = StringBuilder(capacity=64)
  let cache : Map[String, Json] = Map([])
  let built = report_row_dimensions_cached(
    row,
    dimensions,
    values,
    builder,
    cache,
  )
  (built.0, report_group_key(built.0))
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
priv struct MetricAccumulator {
  metric : Json
  aggregation : String
  kind : Int32
  field : String
  fieldEmpty : Bool
  fieldSensitive : Bool
  expressionPresent : Bool
  expressionAdd : Bool
  expressionBlocked : Bool
  leftField : String
  rightField : String
  rowFilter : PreparedMetricRowFilter
  sums : Map[String, Double]
  counts : Map[String, Int32]
  distincts : Map[String, Map[String, Bool]]
  maxs : Map[String, Double]
  mins : Map[String, Double]
  dimMaps : Map[String, Json]
  seen : Map[String, Bool]
  mut allCount : Int32
  mut allSum : Double
  mut allMaximum : Double
  mut allMinimum : Double
  mut allFirst : Bool
}

///|
priv struct MetricAggregationResult {
  aggregation : Json
  value : Double
}

///|
fn report_metric_kind(aggregation : String) -> Int32 {
  if aggregation == "COUNT" {
    1
  } else if aggregation == "DISTINCT_COUNT" {
    2
  } else if aggregation == "SUM" {
    3
  } else if aggregation == "AVG" {
    4
  } else if aggregation == "MAX" {
    5
  } else if aggregation == "MIN" {
    6
  } else {
    0
  }
}

///|
/// Row-invariant metric metadata: aggregation kind, field/expression names and
/// sensitive-field decisions are resolved once per metric instead of per row.
fn report_new_metric_accumulator(metricCtx : Json) -> MetricAccumulator {
  let metric = get(metricCtx, "metric")
  let aggregation = s(metricCtx, "aggregation")
  let field = s(metric, "field")
  let expression = get(metric, "expression")
  let expressionPresent = expression is Object(_)
  let leftField = if expressionPresent { s(expression, "left") } else { "" }
  let rightField = if expressionPresent { s(expression, "right") } else { "" }
  {
    metric: metric,
    aggregation: aggregation,
    kind: report_metric_kind(aggregation),
    field: field,
    fieldEmpty: field.is_empty(),
    fieldSensitive: !field.is_empty() && report_sensitive_field(field),
    expressionPresent: expressionPresent,
    expressionAdd: expressionPresent && s(expression, "op") == "ADD",
    expressionBlocked: expressionPresent &&
      (report_sensitive_field(leftField) || report_sensitive_field(rightField)),
    leftField: leftField,
    rightField: rightField,
    rowFilter: report_prepare_metric_row_filter(metric),
    sums: Map([]),
    counts: Map([]),
    distincts: Map([]),
    maxs: Map([]),
    mins: Map([]),
    dimMaps: Map([]),
    seen: Map([]),
    allCount: 0,
    allSum: 0.0,
    allMaximum: 0.0,
    allMinimum: 0.0,
    allFirst: true,
  }
}

///|
fn report_metric_row_field_present(row : Json, field : String) -> Bool {
  let value = get(row, field)
  value != @json.null && (!(value is String(_)) || !str(value).is_empty())
}

///|
/// Prepared equivalent of `report_metric_field_values_present` with the
/// expression/field names and sensitive-field gate resolved up front.
fn report_metric_field_values_present_prepared(
  row : Json,
  acc : MetricAccumulator,
) -> Bool {
  if acc.expressionPresent {
    if !report_metric_row_field_present(row, acc.leftField) {
      return false
    }
    return report_metric_row_field_present(row, acc.rightField)
  }
  if acc.fieldEmpty {
    return true
  }
  if acc.fieldSensitive {
    return false
  }
  report_metric_row_field_present(row, acc.field)
}

///|
/// Prepared equivalent of `report_metric_value`; only called for non-COUNT
/// aggregations after the row filter and field-presence check passed.
fn report_metric_value_prepared(row : Json, acc : MetricAccumulator) -> Double {
  if acc.expressionPresent {
    if acc.expressionBlocked {
      return 0.0
    }
    let left = report_json_double(get(row, acc.leftField))
    let right = report_json_double(get(row, acc.rightField))
    if acc.expressionAdd {
      left + right
    } else {
      left - right
    }
  } else if acc.fieldEmpty {
    if acc.kind == 1 {
      1.0
    } else {
      0.0
    }
  } else if acc.fieldSensitive {
    0.0
  } else {
    report_json_double(get(row, acc.field))
  }
}

///|
/// Accumulates one row into both the grouped aggregation and the all-rows KPI
/// scalar of a metric. The row loop already verified the row filter, and
/// field-presence/value parsing runs once instead of once per output.
fn report_accumulate_metric_row(
  acc : MetricAccumulator,
  row : Json,
  dims : Json,
  key : String,
) -> Unit {
  if !acc.dimMaps.contains(key) {
    acc.dimMaps[key] = dims
  }
  if acc.kind == 1 {
    if !acc.fieldEmpty && !report_metric_field_values_present_prepared(row, acc) {
      return
    }
    acc.counts[key] = acc.counts.get(key).unwrap_or(0) + 1
    acc.allCount += 1
    return
  }
  if acc.kind == 2 {
    if !report_metric_field_values_present_prepared(row, acc) {
      return
    }
    let valueText = if acc.fieldEmpty {
      row.stringify()
    } else {
      report_value_text(get(row, acc.field))
    }
    match acc.distincts.get(key) {
      Some(map) => map[valueText] = true
      None => {
        let map : Map[String, Bool] = Map([])
        map[valueText] = true
        acc.distincts[key] = map
      }
    }
    acc.counts[key] = acc.counts.get(key).unwrap_or(0) + 1
    if !acc.seen.contains(valueText) {
      acc.seen[valueText] = true
      acc.allCount += 1
    }
    return
  }
  // Unknown aggregation kinds keep the original reference path; known kinds
  // use the row-invariant metadata prepared above.
  let present = if acc.kind == 0 {
    report_metric_field_values_present(row, acc.metric)
  } else {
    report_metric_field_values_present_prepared(row, acc)
  }
  if !present {
    return
  }
  let value = if acc.kind == 0 {
    report_metric_value(row, acc.metric)
  } else {
    report_metric_value_prepared(row, acc)
  }
  // Each aggregation only reads the accumulators it actually uses. Updating
  // every map/scalar for every row added three unused map writes per metric
  // per row (for example MAX/MIN only need one extreme map).
  match acc.kind {
    3 => {
      // SUM
      acc.sums[key] = acc.sums.get(key).unwrap_or(0.0) + value
      acc.allSum += value
    }
    4 => {
      // AVG
      acc.sums[key] = acc.sums.get(key).unwrap_or(0.0) + value
      acc.counts[key] = acc.counts.get(key).unwrap_or(0) + 1
      acc.allSum += value
      acc.allCount += 1
    }
    5 => {
      // MAX
      match acc.maxs.get(key) {
        Some(old) => if value > old { acc.maxs[key] = value }
        None => acc.maxs[key] = value
      }
      if acc.allFirst || value > acc.allMaximum {
        acc.allMaximum = value
      }
      acc.allFirst = false
    }
    6 => {
      // MIN
      match acc.mins.get(key) {
        Some(old) => if value < old { acc.mins[key] = value }
        None => acc.mins[key] = value
      }
      if acc.allFirst || value < acc.allMinimum {
        acc.allMinimum = value
      }
      acc.allFirst = false
    }
    _ => {
      acc.counts[key] = acc.counts.get(key).unwrap_or(0) + 1
      acc.sums[key] = acc.sums.get(key).unwrap_or(0.0) + value
      match acc.maxs.get(key) {
        Some(old) => if value > old { acc.maxs[key] = value }
        None => acc.maxs[key] = value
      }
      match acc.mins.get(key) {
        Some(old) => if value < old { acc.mins[key] = value }
        None => acc.mins[key] = value
      }
      acc.allCount += 1
      acc.allSum += value
      if acc.allFirst || value > acc.allMaximum {
        acc.allMaximum = value
      }
      if acc.allFirst || value < acc.allMinimum {
        acc.allMinimum = value
      }
      acc.allFirst = false
    }
  }
}

///|
fn report_metric_group_result(acc : MetricAccumulator) -> Json {
  let keys = if acc.dimMaps.length() > 0 {
    acc.dimMaps.keys().collect()
  } else {
    []
  }
  let values : Map[String, Json] = Map([])
  for key in keys {
    let value = if acc.aggregation == "COUNT" {
      acc.counts.get(key).unwrap_or(0).to_double()
    } else if acc.aggregation == "DISTINCT_COUNT" {
      match acc.distincts.get(key) {
        Some(map) => map.length().to_double()
        None => 0.0
      }
    } else if acc.aggregation == "SUM" {
      acc.sums.get(key).unwrap_or(0.0)
    } else if acc.aggregation == "AVG" {
      let count = acc.counts.get(key).unwrap_or(0)
      if count == 0 { 0.0 } else { acc.sums.get(key).unwrap_or(0.0) / count.to_double() }
    } else if acc.aggregation == "MAX" {
      acc.maxs.get(key).unwrap_or(0.0)
    } else if acc.aggregation == "MIN" {
      acc.mins.get(key).unwrap_or(0.0)
    } else {
      0.0
    }
    values[key] = @json.to_json(value)
  }
  { "values": Json::object(values), "dimensions": Json::object(acc.dimMaps) }
}

///|
fn report_metric_all_rows_value(acc : MetricAccumulator) -> Double {
  if acc.aggregation == "COUNT" || acc.aggregation == "DISTINCT_COUNT" {
    acc.allCount.to_double()
  } else if acc.aggregation == "SUM" {
    acc.allSum
  } else if acc.aggregation == "AVG" {
    if acc.allCount == 0 { 0.0 } else { acc.allSum / acc.allCount.to_double() }
  } else if acc.aggregation == "MAX" {
    acc.allMaximum
  } else if acc.aggregation == "MIN" {
    acc.allMinimum
  } else {
    0.0
  }
}

///|
/// Aggregates all metrics bound to one fetched row source in a single row
/// scan. Dimensions and group keys are built once per row and shared by every
/// metric on that source; row filters, field-presence checks and metric value
/// parsing run once per metric per row for both grouped and KPI outputs.
fn report_aggregate_metrics(
  rows : Array[Json],
  metrics : Array[Json],
  context : Json,
) -> Array[MetricAggregationResult] {
  let accumulators : Array[MetricAccumulator] = []
  for metricCtx in metrics {
    accumulators.push(report_new_metric_accumulator(metricCtx))
  }
  if accumulators.is_empty() {
    return []
  }
  let dimensions = report_prepare_dimensions(context, metrics[0])
  // Metrics on one source often share the same rowFilter (or have none).
  // Resolve each distinct active filter once, then evaluate it once per row
  // instead of once per metric per row.
  let filterPlans : Array[PreparedMetricRowFilter] = []
  let filterSlots : Map[String, Int32] = Map([])
  let metricFilterSlot : Array[Int32] = []
  for acc in accumulators {
    if !acc.rowFilter.enabled {
      metricFilterSlot.push(-1)
    } else {
      match filterSlots.get(acc.rowFilter.key) {
        Some(slot) => metricFilterSlot.push(slot)
        None => {
          let slot = filterPlans.length()
          filterSlots[acc.rowFilter.key] = slot
          filterPlans.push(acc.rowFilter)
          metricFilterSlot.push(slot)
        }
      }
    }
  }
  let dimCache : Map[String, Json] = Map([])
  let dimValues = Array::make(dimensions.length(), "")
  let keyBuilder = StringBuilder(capacity=64)
  if filterPlans.is_empty() {
    for row in rows {
      let mut dimsReady = false
      let mut dims : Json = @json.null
      let mut key = ""
      for acc in accumulators {
        if !dimsReady {
          let built = report_row_dimensions_cached(
            row,
            dimensions,
            dimValues,
            keyBuilder,
            dimCache,
          )
          dims = built.0
          key = built.1
          dimsReady = true
        }
        report_accumulate_metric_row(acc, row, dims, key)
      }
    }
  } else {
    let filterResults : Array[Bool] = []
    for _ in 0..<filterPlans.length() {
      filterResults.push(true)
    }
    for row in rows {
      for index in 0..<filterPlans.length() {
        filterResults[index] = report_metric_row_filter_ok_plan(
          row,
          filterPlans[index],
        )
      }
      let mut dimsReady = false
      let mut dims : Json = @json.null
      let mut key = ""
      for index in 0..<accumulators.length() {
        let slot = metricFilterSlot[index]
        if slot >= 0 && !filterResults[slot] {
          continue
        }
        let acc = accumulators[index]
        if !dimsReady {
          let built = report_row_dimensions_cached(
            row,
            dimensions,
            dimValues,
            keyBuilder,
            dimCache,
          )
          dims = built.0
          key = built.1
          dimsReady = true
        }
        report_accumulate_metric_row(acc, row, dims, key)
      }
    }
  }
  let results : Array[MetricAggregationResult] = []
  for acc in accumulators {
    results.push({
      aggregation: report_metric_group_result(acc),
      value: report_metric_all_rows_value(acc),
    })
  }
  results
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
fn report_project_detail_rows_with_schema(
  rows : Array[Json],
  spec : Json,
  context : Json,
  primaryMetric : Json,
  allowedFields : Array[String],
  maxRows : Int32,
) -> (Array[Json], Json) {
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
  // Resolve every projected column once: dimension source fields/transforms
  // and the field whitelist/sensitive checks are row-invariant. The row loop
  // then only reads the row and applies the precomputed transform.
  let preparedColumns : Array[PreparedDimension] = []
  for column in columns {
    if dimensionMap.contains(column) {
      let descriptor = dimensionMap[column]
      let field = report_primary_desc_source_field(descriptor, entity, interfaceId)
      preparedColumns.push({
        code: column,
        field: field,
        transform: report_dimension_transform_code(s(descriptor, "transform")),
        usable: !field.is_empty() && !report_sensitive_field(field),
      })
    } else if report_field_allowed(detailFields, column) {
      preparedColumns.push({
        code: column,
        field: column,
        transform: -1,
        usable: true,
      })
    }
  }
  let rowCount = if rows.length() < maxRows {
    rows.length()
  } else {
    maxRows
  }
  let output : Array[Json] = []
  let schemaKeys : Array[String] = []
  let seenColumns : Array[Bool] = Array::make(preparedColumns.length(), false)
  for rowIndex in 0..<rowCount {
    let row = rows[rowIndex]
    let projected : Map[String, Json] = Map([])
    for columnIndex in 0..<preparedColumns.length() {
      let column = preparedColumns[columnIndex]
      if column.transform >= 0 {
        projected[column.code] = @json.to_json(
          report_dimension_value_prepared(row, column),
        )
        if !seenColumns[columnIndex] {
          seenColumns[columnIndex] = true
          schemaKeys.push(column.code)
        }
      } else {
        let value = get(row, column.field)
        if value != @json.null {
          projected[column.code] = value
          if !seenColumns[columnIndex] {
            seenColumns[columnIndex] = true
            schemaKeys.push(column.code)
          }
        }
      }
    }
    output.push(Json::object(projected))
  }
  let schemaItems : Array[Json] = []
  for key in schemaKeys {
    schemaItems.push({
      "key": key,
      "label": key,
      "type": "string",
    })
  }
  (output, Json::array(schemaItems))
}

///|
#warnings("-unused_value")
fn report_project_detail_rows(
  rows : Array[Json],
  spec : Json,
  context : Json,
  primaryMetric : Json,
  allowedFields : Array[String],
) -> Array[Json] {
  report_project_detail_rows_with_schema(
    rows,
    spec,
    context,
    primaryMetric,
    allowedFields,
    rows.length(),
  ).0
}

///|
#warnings("-unused_value")
fn report_dataset_schema(rows : Array[Json], context : Json) -> Json {
  let keys : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for row in rows {
    for key, _ in obj(row) {
      if !seen.contains(key) {
        seen[key] = true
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
  let successfulFetched : Array[Json] = []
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
    successfulMetrics.push(metricCtx)
    successfulFetched.push(fetched)
  }
  // Aggregate all metrics that share one fetched row source in a single pass.
  // Metrics arrive in binding order, so results are stored by index and the
  // KPI/grouped outputs keep their original deterministic order.
  let sourceOrder : Array[String] = []
  let sourceGroups : Map[String, Array[Int32]] = Map([])
  for index in 0..<successfulMetrics.length() {
    let metricCtx = successfulMetrics[index]
    let cacheKey = report_interface_cache_key(
      s(metricCtx, "interfaceId"),
      s(get(metricCtx, "entity"), "code"),
      s(metricCtx, "agentId"),
    )
    match sourceGroups.get(cacheKey) {
      Some(group) => group.push(index)
      None => {
        let group : Array[Int32] = [index]
        sourceGroups[cacheKey] = group
        sourceOrder.push(cacheKey)
      }
    }
  }
  let groupedByIndex : Array[Json] = []
  let valueByIndex : Array[Double] = []
  for _ in 0..<successfulMetrics.length() {
    groupedByIndex.push(@json.null)
    valueByIndex.push(0.0)
  }
  for cacheKey in sourceOrder {
    let group = sourceGroups[cacheKey]
    let groupMetrics : Array[Json] = []
    for index in group {
      groupMetrics.push(successfulMetrics[index])
    }
    let rows = arr(get(successfulFetched[group[0]], "rows"))
    let results = report_aggregate_metrics(rows, groupMetrics, context)
    for position in 0..<group.length() {
      let index = group[position]
      groupedByIndex[index] = results[position].aggregation
      valueByIndex[index] = results[position].value
    }
  }
  for index in 0..<successfulMetrics.length() {
    let metricCtx = successfulMetrics[index]
    let fetched = successfulFetched[index]
    successfulValues.push({
      "metric": metricCtx,
      "aggregation": groupedByIndex[index],
    })
    let metric = get(metricCtx, "metric")
    let value = valueByIndex[index]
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
  let allowedFields = strings(get(context, "allowedFields"))
  let detailResult : (Array[Json], Json) = if primaryMetric == @json.null {
    ([], Json::array([]))
  } else {
    let cacheKey = report_interface_cache_key(
      s(primaryMetric, "interfaceId"),
      s(get(primaryMetric, "entity"), "code"),
      s(primaryMetric, "agentId"),
    )
    let fetched = interfaceCache[cacheKey]
    let rawRows = arr(get(fetched, "rows"))
    report_project_detail_rows_with_schema(
      rawRows,
      spec,
      context,
      primaryMetric,
      allowedFields,
      REPORT_DATASET_ROW_LIMIT,
    )
  }
  let detailRows = detailResult.0
  let schema = detailResult.1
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
  let detailDatasets : Array[Json] = []
  let seenDetailSources : Array[String] = []
  for detailIndex in 0..<successfulMetrics.length() {
    let metricCtx = successfulMetrics[detailIndex]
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
    // The first source is the primary metric: both its limited detail rows and
    // its schema were already built above, so reuse them instead of projecting
    // and schema-scanning the same rows a second time.
    let sourceResult : (Array[Json], Json) = if detailIndex == 0 {
      (detailRows, schema)
    } else {
      report_project_detail_rows_with_schema(
        rawRows,
        spec,
        context,
        metricCtx,
        allowedFields,
        REPORT_DATASET_ROW_LIMIT,
      )
    }
    let sourceRows = sourceResult.0
    let sourceSchema = sourceResult.1
    detailDatasets.push({
      "sourceKey": sourceKey,
      "agentId": s(metricCtx, "agentId"),
      "interfaceId": s(metricCtx, "interfaceId"),
      "entity": s(get(metricCtx, "entity"), "code"),
      "entityLabel": s(get(metricCtx, "entity"), "label"),
      "schema": sourceSchema,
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
