///|
/// Shared deterministic multi-entity relation planner for cross-system query
/// DAGs. Interface planning metadata lives in `response_mapping.semantic` and
/// is validated here for both interface registration and DAG generation.

///|
#derive(Debug)
priv suberror DagSemanticError {
  DagSemanticInvalid(String)
}

///|
fn dag_obj(j : Json) -> Map[String, Json] {
  match j {
    Json::Object(m) => m
    _ => {}
  }
}

///|
fn dag_arr(j : Json) -> Array[Json] {
  match j {
    Json::Array(a) => a
    _ => []
  }
}

///|
fn dag_get(j : Json, k : String) -> Json {
  dag_obj(j).get(k).unwrap_or(@json.null)
}

///|
fn dag_str(j : Json) -> String {
  match j {
    Json::String(s) => s
    _ => ""
  }
}

///|
fn dag_s(j : Json, k : String) -> String {
  dag_str(dag_get(j, k))
}

///|
fn dag_strings(j : Json) -> Array[String] {
  dag_arr(j).map(dag_str)
}

///|
fn dag_is_obj(j : Json) -> Bool {
  match j {
    Json::Object(_) => true
    _ => false
  }
}

///|
fn dag_bool(j : Json) -> Bool {
  j == Json::boolean(true)
}

///|
fn dag_json_strings(values : Array[String]) -> Json {
  Json::array(values.map(v => @json.to_json(v)))
}

///|
fn dag_need(ok : Bool, code : String) -> Unit raise DagSemanticError {
  if !ok {
    raise DagSemanticInvalid(code)
  }
}

///|
fn dag_string_cmp(a : String, b : String) -> Int32 {
  let ca = a.to_array()
  let cb = b.to_array()
  let limit = if ca.length() < cb.length() { ca.length() } else { cb.length() }
  for i in 0..<limit {
    let left = ca[i].to_int()
    let right = cb[i].to_int()
    if left < right {
      return -1
    }
    if left > right {
      return 1
    }
  }
  if ca.length() < cb.length() {
    -1
  } else if ca.length() > cb.length() {
    1
  } else {
    0
  }
}

///|
fn dag_id_ok(value : String) -> Bool {
  if value.is_empty() || value.length() > 128 {
    return false
  }
  for c in value {
    if !((c >= '0' && c <= '9') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= 'a' && c <= 'z') ||
      c == '_' ||
      c == '-' ||
      c == '.') {
      return false
    }
  }
  true
}

///|
fn dag_entity_ok(value : String) -> Bool {
  dag_id_ok(value) && value.length() <= 64
}

///|
fn dag_planner_text(value : String, limit : Int32) -> Bool {
  if value.trim().is_empty() || value.trim() != value || value.length() > limit {
    return false
  }
  for c in value {
    if c < ' ' || c.to_int() == 127 {
      return false
    }
  }
  true
}

///|
fn dag_path_ok(value : String) -> Bool {
  if value.is_empty() {
    return true
  }
  if value.length() > 128 {
    return false
  }
  for part in value.split(".").to_array() {
    let segment = part.to_owned()
    if !dag_id_ok(segment) || segment.length() > 64 {
      return false
    }
  }
  true
}

///|
fn dag_keywords_ok(value : Json, allow_empty : Bool) -> Bool {
  if value == @json.null {
    return true
  }
  match value {
    Json::Array(items) => {
      if (!allow_empty && items.is_empty()) || items.length() > 16 {
        return false
      }
      let seen : Array[String] = []
      for item in items {
        match item {
          Json::String(_) => ()
          _ => return false
        }
        let keyword = dag_str(item)
        if !dag_planner_text(keyword, 32) || seen.contains(keyword) {
          return false
        }
        seen.push(keyword)
      }
      true
    }
    _ => false
  }
}

///|
fn dag_field_ref(value : String) -> (String, String)? {
  let parts = value.split(".").to_array()
  if parts.length() != 2 {
    return None
  }
  let entity = parts[0].to_owned()
  let field = parts[1].to_owned()
  if !dag_entity_ok(entity) || !dag_entity_ok(field) {
    return None
  }
  Some((entity, field))
}

///|
fn dag_validate_semantic_inner(sem : Json) -> Unit raise DagSemanticError {
  dag_need(dag_is_obj(sem), "SEMANTIC_INVALID")
  let known = [
    "entity", "operation", "keywords", "root", "targetField", "resultPath",
    "metrics", "relations",
  ]
  for key, _ in dag_obj(sem) {
    dag_need(known.contains(key), "SEMANTIC_UNKNOWN_FIELD")
  }
  let entity = dag_s(sem, "entity")
  dag_need(dag_entity_ok(entity), "SEMANTIC_INVALID_ENTITY")
  let operation = dag_get(sem, "operation")
  if operation != @json.null {
    dag_need(
      operation is Json::String(_) && dag_id_ok(dag_s(sem, "operation")),
      "SEMANTIC_INVALID_OPERATION",
    )
  }
  dag_need(
    dag_keywords_ok(dag_get(sem, "keywords"), true),
    "SEMANTIC_INVALID_KEYWORDS",
  )
  let root = dag_get(sem, "root")
  if root != @json.null {
    dag_need(root is True || root is False, "SEMANTIC_INVALID_ROOT")
  }
  let target = dag_get(sem, "targetField")
  if target != @json.null {
    dag_need(
      target is Json::String(_) && dag_id_ok(dag_s(sem, "targetField")),
      "SEMANTIC_INVALID_TARGET",
    )
  }
  let result_path = dag_get(sem, "resultPath")
  if result_path != @json.null {
    dag_need(
      result_path is Json::String(_) && dag_path_ok(dag_s(sem, "resultPath")),
      "SEMANTIC_INVALID_RESULT_PATH",
    )
  }
  let metrics = dag_get(sem, "metrics")
  if metrics != @json.null {
    dag_need(metrics is Json::Array(_), "SEMANTIC_INVALID_METRICS")
    let items = dag_arr(metrics)
    dag_need(items.length() <= 12, "SEMANTIC_INVALID_METRICS")
    let metric_keys = ["code", "label", "keywords", "unit", "kind"]
    let codes : Array[String] = []
    for item in items {
      dag_need(dag_is_obj(item), "SEMANTIC_INVALID_METRICS")
      for key, _ in dag_obj(item) {
        dag_need(metric_keys.contains(key), "SEMANTIC_UNKNOWN_METRIC_FIELD")
      }
      let code = dag_s(item, "code")
      dag_need(
        dag_entity_ok(code) && !codes.contains(code),
        "SEMANTIC_INVALID_METRICS",
      )
      codes.push(code)
      let label = dag_get(item, "label")
      if label != @json.null {
        dag_need(
          label is Json::String(_) &&
          dag_planner_text(dag_s(item, "label"), 64),
          "SEMANTIC_INVALID_METRIC_LABEL",
        )
      }
      dag_need(
        dag_keywords_ok(dag_get(item, "keywords"), true),
        "SEMANTIC_INVALID_METRIC_KEYWORDS",
      )
      let unit = dag_get(item, "unit")
      if unit != @json.null {
        dag_need(
          unit is Json::String(_) &&
          dag_planner_text(dag_s(item, "unit"), 16),
          "SEMANTIC_INVALID_METRIC_UNIT",
        )
      }
      let kind = dag_get(item, "kind")
      if kind != @json.null {
        dag_need(
          kind is Json::String(_) &&
          ["count", "sum"].contains(dag_s(item, "kind")),
          "SEMANTIC_INVALID_METRIC_KIND",
        )
      }
    }
  }
  let relations = dag_get(sem, "relations")
  if relations != @json.null {
    dag_need(relations is Json::Array(_), "SEMANTIC_INVALID_RELATIONS")
    let items = dag_arr(relations)
    dag_need(items.length() <= 16, "SEMANTIC_INVALID_RELATIONS")
    let relation_keys = ["from", "to", "inputField"]
    let seen : Array[String] = []
    for item in items {
      dag_need(dag_is_obj(item), "SEMANTIC_INVALID_RELATIONS")
      for key, _ in dag_obj(item) {
        dag_need(relation_keys.contains(key), "SEMANTIC_UNKNOWN_RELATION_FIELD")
      }
      let from = dag_s(item, "from")
      let to = dag_s(item, "to")
      match (dag_field_ref(from), dag_field_ref(to)) {
        (Some((from_entity, _)), Some((to_entity, _))) => {
          dag_need(from_entity != to_entity, "SEMANTIC_INVALID_RELATIONS")
        }
        _ => dag_need(false, "SEMANTIC_INVALID_RELATIONS")
      }
      let input_field = dag_get(item, "inputField")
      if input_field != @json.null {
        dag_need(
          input_field is Json::String(_) &&
          dag_entity_ok(dag_s(item, "inputField")),
          "SEMANTIC_INVALID_RELATIONS",
        )
      }
      let key = from + "->" + to
      dag_need(!seen.contains(key), "SEMANTIC_INVALID_RELATIONS")
      seen.push(key)
    }
  }
}

///|
/// Validates planning metadata stored in an interface's
/// `response_mapping.semantic`. Returns `None` for absent/empty metadata or a
/// stable error code when the configuration is invalid.
pub fn validate_interface_semantic(sem : Json) -> String? {
  match sem {
    Json::Object(m) =>
      if m.is_empty() {
        return None
      }
    Json::Null => return None
    _ => return Some("SEMANTIC_INVALID")
  }
  try {
    dag_validate_semantic_inner(sem)
    None
  } catch {
    DagSemanticInvalid(code) => Some(code)
  }
}

///|
fn dag_metric_matches(metric : Json, goal : String) -> Bool {
  if dag_strings(dag_get(metric, "keywords"))
    .iter()
    .any(keyword => !keyword.is_empty() && goal.contains(keyword)) {
    return true
  }
  let label = dag_s(metric, "label")
  !label.is_empty() && goal.contains(label)
}

///|
fn dag_digits(value : String) -> Bool {
  if value.is_empty() {
    return false
  }
  for c in value {
    if c < '0' || c > '9' {
      return false
    }
  }
  true
}

///|
fn dag_valid_month(value : String) -> Bool {
  if value.length() != 7 || value[4] != '-' {
    return false
  }
  let year = value[:4].to_owned()
  let month = value[5:].to_owned()
  dag_digits(year) &&
  year >= "2000" &&
  year <= "2099" &&
  dag_digits(month) &&
  month >= "01" &&
  month <= "12"
}

///|
fn dag_normalize_month(goal : String) -> String {
  let chars = goal.to_array()
  let len = chars.length()
  let mut i = 0
  while i + 5 < len {
    let y0 = chars[i]
    if y0 >= '0' && y0 <= '9' &&
      chars[i + 1] >= '0' && chars[i + 1] <= '9' &&
      chars[i + 2] >= '0' && chars[i + 2] <= '9' &&
      chars[i + 3] >= '0' && chars[i + 3] <= '9' &&
      (chars[i + 4] == '-' || chars[i + 4] == '/' || chars[i + 4] == '年') &&
      chars[i + 5] >= '0' && chars[i + 5] <= '9' {
      let mut month_digits = 1
      if i + 6 < len && chars[i + 6] >= '0' && chars[i + 6] <= '9' {
        month_digits = 2
      }
      let next_index = i + 5 + month_digits
      if next_index < len && chars[next_index] >= '0' && chars[next_index] <= '9' {
        i += 1
        continue
      }
      let year_chars : Array[Char] = [chars[i], chars[i + 1], chars[i + 2], chars[i + 3]]
      let month_chars : Array[Char] = if month_digits == 2 {
        [chars[i + 5], chars[i + 6]]
      } else {
        [chars[i + 5]]
      }
      let year = String::from_array(year_chars)
      let month_raw = String::from_array(month_chars)
      let month = if month_raw.length() == 1 { "0" + month_raw } else { month_raw }
      let value = year + "-" + month
      if dag_valid_month(value) {
        return value
      }
    }
    i += 1
  }
  ""
}

///|
fn dag_id_char(c : Char) -> Bool {
  (c >= '0' && c <= '9') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= 'a' && c <= 'z') ||
  c == '_' ||
  c == '-' ||
  c == '.'
}

///|
fn dag_month_like(token : String) -> Bool {
  if dag_valid_month(token) {
    return true
  }
  // Skip YYYY-MM-DD style dates as well (for example 2026-11-01).
  let parts = token.split("-").to_array()
  parts.length() >= 2 &&
  parts.length() <= 3 &&
  parts[0].length() == 4 &&
  dag_digits(parts[0].to_owned()) &&
  parts[0].to_owned().has_prefix("20")
}

///|
fn dag_find_target(goal : String) -> String {
  let chars = goal.to_array()
  let len = chars.length()
  let mut i = 0
  while i < len {
    if !dag_id_char(chars[i]) {
      i += 1
      continue
    }
    let start = i
    let mut has_dash = false
    while i < len && dag_id_char(chars[i]) {
      if chars[i] == '-' {
        has_dash = true
      }
      i += 1
    }
    let slice : Array[Char] = []
    for index in start..<i {
      slice.push(chars[index])
    }
    let token = String::from_array(slice)
    if has_dash &&
      token.length() >= 3 &&
      token.length() <= 128 &&
      !dag_month_like(token) {
      return token
    }
  }
  ""
}

///|
fn dag_failure(
  issue : String,
  detail : String,
  target : String,
  month : String,
  matched : Array[String],
  explanation : Array[String],
  root : Json,
) -> Json {
  explanation.push(
    if detail.is_empty() {
      "ISSUE:" + issue
    } else {
      "ISSUE:" + issue + ":" + detail
    },
  )
  let matched_json = dag_json_strings(matched)
  {
    "plannerMode": "rules",
    "supported": false,
    "issue": issue,
    "detail": detail,
    "goal": { "target": target, "month": month, "metrics": matched_json },
    "root": root,
    "steps": Json::array([]),
    "parallelGroups": Json::array([]),
    "matchedMetrics": matched_json,
    "explanation": dag_json_strings(explanation),
    "summary": "无法生成查询 DAG：" + issue +
      (if detail.is_empty() { "" } else { "（" + detail + "）" }) +
      "。",
  }
}

///|
fn dag_relation_key(rel : Json) -> String {
  dag_s(rel, "fromEntity") + "." + dag_s(rel, "fromField") + "->" +
  dag_s(rel, "toEntity") + "." + dag_s(rel, "toField")
}

///|
fn dag_sort_relations(relations : Array[Json]) -> Array[Json] {
  relations..sort_by((a, b) => {
    let c1 = dag_string_cmp(dag_s(a, "fromEntity"), dag_s(b, "fromEntity"))
    if c1 != 0 {
      return c1
    }
    let c2 = dag_string_cmp(dag_s(a, "inputField"), dag_s(b, "inputField"))
    if c2 != 0 {
      return c2
    }
    dag_string_cmp(dag_s(a, "fromField"), dag_s(b, "fromField"))
  })
}

///|
fn dag_bfs_path(
  root : String,
  target : String,
  adjacency : Map[String, Array[Json]],
) -> Array[Json]? {
  if root == target {
    return Some([])
  }
  let visited : Map[String, Bool] = Map([])
  visited[root] = true
  let queue : Array[String] = [root]
  let previous : Map[String, Json] = Map([])
  let previous_node : Map[String, String] = Map([])
  let mut head = 0
  let mut found = false
  while head < queue.length() && !found {
    let current = queue[head]
    head += 1
    let edges = adjacency.get(current).unwrap_or([])
    for rel in edges {
      let child = dag_s(rel, "fromEntity")
      if !visited.contains(child) {
        visited[child] = true
        previous[child] = rel
        previous_node[child] = current
        if child == target {
          found = true
          break
        }
        queue.push(child)
      }
    }
  }
  if !found {
    return None
  }
  let backward : Array[Json] = []
  let mut node = target
  while node != root {
    backward.push(previous[node])
    node = previous_node[node]
  }
  let path : Array[Json] = []
  let mut index = backward.length() - 1
  while index >= 0 {
    path.push(backward[index])
    index -= 1
  }
  Some(path)
}

///|
fn dag_has_cycle(
  entities : Array[String],
  adjacency : Map[String, Array[Json]],
) -> Bool {
  let indegree : Map[String, Int32] = Map([])
  for entity in entities {
    indegree[entity] = 0
  }
  for entity in entities {
    for rel in adjacency.get(entity).unwrap_or([]) {
      let child = dag_s(rel, "fromEntity")
      indegree[child] = indegree.get(child).unwrap_or(0) + 1
    }
  }
  let queue : Array[String] = []
  for entity in entities {
    if indegree.get(entity).unwrap_or(0) == 0 {
      queue.push(entity)
    }
  }
  let mut head = 0
  let mut visited = 0
  while head < queue.length() {
    let current = queue[head]
    head += 1
    visited += 1
    for rel in adjacency.get(current).unwrap_or([]) {
      let child = dag_s(rel, "fromEntity")
      let next = indegree.get(child).unwrap_or(0) - 1
      indegree[child] = next
      if next == 0 {
        queue.push(child)
      }
    }
  }
  visited != entities.length()
}

///|
/// Deterministically derives a query DAG from configured capability semantics
/// and relations. A goal selects metrics by configured keywords/labels, a root
/// capability/entity is chosen, relation paths to every selected metric
/// capability are derived with BFS, and every input is either resolved from the
/// goal (target/month) or statically bound to an earlier step output. On any
/// missing relation, ambiguous root, unresolved input or cardinality conflict
/// it returns a structured explanation instead of guessing.
pub fn plan_query_dag(goal : String, config : Json) -> Json {
  let explanation : Array[String] = ["PLANNER:rules"]
  let target = dag_find_target(goal)
  let month = dag_normalize_month(goal)
  explanation.push(if target.is_empty() { "TARGET:missing" } else { "TARGET:" + target })
  explanation.push(if month.is_empty() { "MONTH:missing" } else { "MONTH:" + month })

  let raw_caps = dag_arr(dag_get(config, "capabilities"))
  if raw_caps.is_empty() {
    return dag_failure(
      "PLANNER_CONFIG_INVALID",
      "NO_CAPABILITIES",
      target,
      month,
      [],
      explanation,
      @json.null,
    )
  }
  let caps = raw_caps..sort_by((a, b) => dag_string_cmp(dag_s(a, "id"), dag_s(b, "id")))
  let cap_by_id : Map[String, Json] = Map([])
  let entity_cap : Map[String, String] = Map([])
  let cap_entity : Map[String, String] = Map([])
  let relations : Array[Json] = []
  let relation_keys : Array[String] = []
  for cap in caps {
    let id = dag_s(cap, "id")
    if !dag_id_ok(id) || cap_by_id.contains(id) {
      return dag_failure(
        "PLANNER_CONFIG_INVALID",
        "CAPABILITY_ID:" + id,
        target,
        month,
        [],
        explanation,
        @json.null,
      )
    }
    if !dag_is_obj(dag_get(cap, "requestSchema")) ||
      !dag_is_obj(dag_get(dag_get(cap, "requestSchema"), "properties")) {
      return dag_failure(
        "PLANNER_CONFIG_INVALID",
        "REQUEST_SCHEMA:" + id,
        target,
        month,
        [],
        explanation,
        @json.null,
      )
    }
    let semantic = dag_get(cap, "semantic")
    match validate_interface_semantic(semantic) {
      Some(code) => {
        return dag_failure(
          "PLANNER_CONFIG_INVALID",
          code,
          target,
          month,
          [],
          explanation,
          @json.null,
        )
      }
      None => ()
    }
    let entity = dag_s(semantic, "entity")
    if !dag_entity_ok(entity) {
      return dag_failure(
        "PLANNER_CONFIG_INVALID",
        "ENTITY:" + id,
        target,
        month,
        [],
        explanation,
        @json.null,
      )
    }
    if entity_cap.contains(entity) {
      return dag_failure(
        "PLANNER_CONFIG_INVALID",
        "DUPLICATE_ENTITY:" + entity,
        target,
        month,
        [],
        explanation,
        @json.null,
      )
    }
    cap_by_id[id] = cap
    entity_cap[entity] = id
    cap_entity[id] = entity
    for rel in dag_arr(dag_get(semantic, "relations")) {
      let from = dag_s(rel, "from")
      let to = dag_s(rel, "to")
      match (dag_field_ref(from), dag_field_ref(to)) {
        (Some((from_entity, from_field)), Some((to_entity, to_field))) => {
          let input_field = if dag_get(rel, "inputField") == @json.null {
            from_field
          } else {
            dag_s(rel, "inputField")
          }
          let normalized : Json = {
            "fromEntity": from_entity,
            "fromField": from_field,
            "toEntity": to_entity,
            "toField": to_field,
            "inputField": input_field,
          }
          let key = dag_relation_key(normalized)
          if relation_keys.contains(key) {
            return dag_failure(
              "PLANNER_CONFIG_INVALID",
              "DUPLICATE_RELATION:" + key,
              target,
              month,
              [],
              explanation,
              @json.null,
            )
          }
          relation_keys.push(key)
          relations.push(normalized)
        }
        _ =>
          return dag_failure(
            "PLANNER_CONFIG_INVALID",
            "RELATION:" + from + "->" + to,
            target,
            month,
            [],
            explanation,
            @json.null,
          )
      }
    }
  }
  for rel in relations {
    let from_entity = dag_s(rel, "fromEntity")
    let to_entity = dag_s(rel, "toEntity")
    if !entity_cap.contains(from_entity) {}
    if !entity_cap.contains(from_entity) || !entity_cap.contains(to_entity) {
      return dag_failure(
        "PLANNER_CONFIG_INVALID",
        "UNKNOWN_RELATION_ENTITY:" + from_entity + "->" + to_entity,
        target,
        month,
        [],
        explanation,
        @json.null,
      )
    }
  }
  let adjacency : Map[String, Array[Json]] = Map([])
  let child_entities : Array[String] = []
  let parent_entities : Array[String] = []
  for rel in relations {
    let parent = dag_s(rel, "toEntity")
    let child = dag_s(rel, "fromEntity")
    if !child_entities.contains(child) {
      child_entities.push(child)
    }
    if !parent_entities.contains(parent) {
      parent_entities.push(parent)
    }
    let current = adjacency.get(parent).unwrap_or([])
    current.push(rel)
    adjacency[parent] = dag_sort_relations(current)
  }
  let entities : Array[String] = []
  for entity, _ in entity_cap {
    entities.push(entity)
  }
  if dag_has_cycle(entities, adjacency) {
    return dag_failure(
      "PLANNER_CONFIG_INVALID",
      "RELATION_CYCLE",
      target,
      month,
      [],
      explanation,
      @json.null,
    )
  }
  let selected_by_cap : Map[String, Array[String]] = Map([])
  let metric_cap_ids : Array[String] = []
  let matched_codes : Array[String] = []
  for cap in caps {
    let id = dag_s(cap, "id")
    let semantic = dag_get(cap, "semantic")
    let selected : Array[String] = []
    for metric in dag_arr(dag_get(semantic, "metrics")) {
      if dag_metric_matches(metric, goal) {
        let code = dag_s(metric, "code")
        selected.push(code)
        if !matched_codes.contains(code) {
          matched_codes.push(code)
        }
      }
    }
    if !selected.is_empty() {
      selected_by_cap[id] = selected
      metric_cap_ids.push(id)
    }
  }
  if metric_cap_ids.is_empty() {
    let aggregate = ["汇总", "统计", "核对", "情况", "全部", "经营"]
      .iter()
      .any(word => goal.contains(word))
    if aggregate {
      for cap in caps {
        let id = dag_s(cap, "id")
        let semantic = dag_get(cap, "semantic")
        let keywords = dag_strings(dag_get(semantic, "keywords"))
        if keywords.iter().any(keyword => !keyword.is_empty() && goal.contains(keyword)) {
          let selected : Array[String] = []
          for metric in dag_arr(dag_get(semantic, "metrics")) {
            let code = dag_s(metric, "code")
            selected.push(code)
            if !matched_codes.contains(code) {
              matched_codes.push(code)
            }
          }
          if !selected.is_empty() {
            selected_by_cap[id] = selected
            metric_cap_ids.push(id)
            explanation.push("AGGREGATE_MATCH:" + id)
          }
        }
      }
    }
  }
  if metric_cap_ids.is_empty() {
    return dag_failure(
      "NEEDS_INPUT",
      "METRIC_REQUIRED",
      target,
      month,
      matched_codes,
      explanation,
      @json.null,
    )
  }
  for cap_id in metric_cap_ids {
    let selected = selected_by_cap[cap_id]
    for code in selected {
      explanation.push("METRIC:" + cap_id + "#" + code)
    }
  }
  if target.is_empty() {
    return dag_failure(
      "NEEDS_INPUT",
      "TARGET_REQUIRED",
      target,
      month,
      matched_codes,
      explanation,
      @json.null,
    )
  }

  let explicit_roots : Array[String] = []
  for cap in caps {
    if dag_bool(dag_get(dag_get(cap, "semantic"), "root")) {
      explicit_roots.push(dag_s(cap, "id"))
    }
  }
  let root_candidates : Array[String] = []
  if !explicit_roots.is_empty() {
    for id in explicit_roots {
      root_candidates.push(id)
    }
  } else {
    for cap in caps {
      let id = dag_s(cap, "id")
      let entity = cap_entity[id]
      if !child_entities.contains(entity) &&
        (entities.length() == 1 || parent_entities.contains(entity)) {
        root_candidates.push(id)
      }
    }
  }
  if root_candidates.is_empty() {
    return dag_failure(
      "PLANNER_CONFIG_INVALID",
      "NO_ROOT_CAPABILITY",
      target,
      month,
      matched_codes,
      explanation,
      @json.null,
    )
  }

  let reachable_roots : Array[String] = []
  for root_id in root_candidates {
    let root_entity = cap_entity[root_id]
    let mut reachable = true
    for metric_id in metric_cap_ids {
      let metric_entity = cap_entity[metric_id]
      match dag_bfs_path(root_entity, metric_entity, adjacency) {
        Some(_) => ()
        None => reachable = false
      }
    }
    if reachable {
      reachable_roots.push(root_id)
    }
  }
  if reachable_roots.is_empty() {
    let unreachable_entities : Array[String] = []
    let reference_root = if root_candidates.is_empty() {
      ""
    } else {
      cap_entity[root_candidates[0]]
    }
    for metric_id in metric_cap_ids {
      let entity = cap_entity[metric_id]
      let reachable = if reference_root.is_empty() {
        false
      } else {
        match dag_bfs_path(reference_root, entity, adjacency) {
          Some(_) => true
          None => false
        }
      }
      if !reachable && !unreachable_entities.contains(entity) {
        unreachable_entities.push(entity)
      }
    }
    return dag_failure(
      "MISSING_RELATION",
      "unreachable:" + unreachable_entities.join(","),
      target,
      month,
      matched_codes,
      explanation,
      @json.null,
    )
  }
  let mut root_id = reachable_roots[0]
  let mut root_reason = if reachable_roots.length() == 1 {
    "single_reachable"
  } else {
    "keyword"
  }
  if reachable_roots.length() > 1 {
    let mut best_score = -1
    let mut best_ids : Array[String] = []
    for candidate in reachable_roots {
      let semantic = dag_get(cap_by_id[candidate], "semantic")
      let keywords = dag_strings(dag_get(semantic, "keywords"))
      let score = keywords
        .iter()
        .filter(keyword => !keyword.is_empty() && goal.contains(keyword))
        .count()
      if score > best_score {
        best_score = score
        best_ids = [candidate]
      } else if score == best_score {
        best_ids.push(candidate)
      }
    }
    if best_score <= 0 || best_ids.length() > 1 {
      if best_score <= 0 {
        root_reason = "no_keyword_match"
      }
      return dag_failure(
        "AMBIGUOUS_ENTITY",
        "roots:" + best_ids.join(","),
        target,
        month,
        matched_codes,
        explanation,
        @json.null,
      )
    }
    root_id = best_ids[0]
  }
  let root_entity = cap_entity[root_id]
  explanation.push("ROOT:" + root_entity + ":" + root_id)
  explanation.push("ROOT_REASON:" + root_reason)

  let step_depth : Map[String, Int32] = Map([])
  let step_parent_rel : Map[String, Json] = Map([])
  step_depth[root_entity] = 0
  for metric_id in metric_cap_ids {
    let metric_entity = cap_entity[metric_id]
    match dag_bfs_path(root_entity, metric_entity, adjacency) {
      None =>
        return dag_failure(
          "MISSING_RELATION",
          "unreachable:" + metric_entity,
          target,
          month,
          matched_codes,
          explanation,
          @json.null,
        )
      Some(path) => {
        for rel in path {
          let parent_entity = dag_s(rel, "toEntity")
          let child_entity = dag_s(rel, "fromEntity")
          let depth = step_depth.get(parent_entity).unwrap_or(0) + 1
          let replace = !step_depth.contains(child_entity) ||
            step_depth.get(child_entity).unwrap_or(depth + 1) > depth
          if replace {
            step_depth[child_entity] = depth
            step_parent_rel[child_entity] = rel
          }
        }
      }
    }
  }
  let step_entities : Array[String] = []
  for entity, _ in step_depth {
    step_entities.push(entity)
  }
  step_entities.sort_by((a, b) => {
    let depth_a = step_depth.get(a).unwrap_or(0)
    let depth_b = step_depth.get(b).unwrap_or(0)
    let c1 = depth_a.compare(depth_b)
    if c1 != 0 {
      return c1
    }
    dag_string_cmp(entity_cap[a], entity_cap[b])
  })

  let steps : Array[Json] = []
  let levels : Array[Array[String]] = []
  let root_key_derived = {
    let mut key = ""
    for rel in dag_sort_relations(relations) {
      if key.is_empty() && dag_s(rel, "toEntity") == root_entity {
        key = dag_s(rel, "toField")
      }
    }
    key
  }
  let mut root_target_field = ""
  for entity in step_entities {
    let cap_id = entity_cap[entity]
    let cap = cap_by_id[cap_id]
    let semantic = dag_get(cap, "semantic")
    let action = {
      let value = dag_s(cap, "action")
      if value.is_empty() { "read" } else { value }
    }
    if action != "read" {
      return dag_failure(
        "WRITE_NOT_SUPPORTED",
        cap_id,
        target,
        month,
        matched_codes,
        explanation,
        @json.null,
      )
    }
    let schema = dag_get(cap, "requestSchema")
    let props = dag_obj(dag_get(schema, "properties"))
    let required = dag_strings(dag_get(schema, "required"))
    let depth = step_depth.get(entity).unwrap_or(0)
    let static_input : Map[String, Json] = Map([])
    let bindings : Map[String, Json] = Map([])
    let depends : Array[String] = []
    if depth == 0 {
      let mut target_field = dag_s(semantic, "targetField")
      if target_field.is_empty() {
        target_field = root_key_derived
      }
      if target_field.is_empty() && props.contains("id") {
        target_field = "id"
      }
      if target_field.is_empty() || !props.contains(target_field) {
        return dag_failure(
          "INPUT_FIELD_MISSING",
          cap_id + "." + (if target_field.is_empty() { "targetField" } else { target_field }),
          target,
          month,
          matched_codes,
          explanation,
          @json.null,
        )
      }
      root_target_field = target_field
      static_input[target_field] = @json.to_json(target)
    } else {
      let rel = step_parent_rel[entity]
      let parent_entity = dag_s(rel, "toEntity")
      let parent_id = entity_cap[parent_entity]
      let parent_semantic = dag_get(cap_by_id[parent_id], "semantic")
      let parent_result_path = if dag_obj(parent_semantic).contains("resultPath") {
        dag_s(parent_semantic, "resultPath")
      } else {
        "items"
      }
      let input_field = dag_s(rel, "inputField")
      let parent_field = dag_s(rel, "toField")
      if !props.contains(input_field) {
        return dag_failure(
          "INPUT_FIELD_MISSING",
          cap_id + "." + input_field,
          target,
          month,
          matched_codes,
          explanation,
          @json.null,
        )
      }
      let prop_type = dag_s(props[input_field], "type")
      let template = if prop_type == "array" {
        let path = if parent_result_path.is_empty() {
          "[*]." + parent_field
        } else {
          parent_result_path + "[*]." + parent_field
        }
        "{{steps." + parent_id + ".output." + path + "}}"
      } else if ["string", "integer", "number", "boolean"].contains(prop_type) {
        if !parent_result_path.is_empty() {
          return dag_failure(
            "CARDINALITY_UNSUPPORTED",
            cap_id + "." + input_field,
            target,
            month,
            matched_codes,
            explanation,
            @json.null,
          )
        }
        "{{steps." + parent_id + ".output." + parent_field + "}}"
      } else {
        return dag_failure(
          "INPUT_TYPE_UNSUPPORTED",
          cap_id + "." + input_field + ":" + prop_type,
          target,
          month,
          matched_codes,
          explanation,
          @json.null,
        )
      }
      bindings[input_field] = @json.to_json(template)
      depends.push(parent_id)
      explanation.push("RELATION:" + parent_entity + "->" + entity + ":" + dag_s(rel, "fromField"))
      explanation.push("BINDING:" + cap_id + "." + input_field + "=" + template)
    }
    if props.contains("month") {
      if !month.is_empty() {
        static_input["month"] = @json.to_json(month)
      } else if required.contains("month") {
        return dag_failure(
          "NEEDS_INPUT",
          "MONTH_REQUIRED",
          target,
          month,
          matched_codes,
          explanation,
          @json.null,
        )
      }
    }
    for key, _ in bindings {
      if static_input.contains(key) {
        return dag_failure(
          "PLANNER_CONFIG_INVALID",
          "BINDING_CONFLICT:" + cap_id + "." + key,
          target,
          month,
          matched_codes,
          explanation,
          @json.null,
        )
      }
    }
    for field in required {
      if !static_input.contains(field) && !bindings.contains(field) {
        return dag_failure(
          "UNRESOLVED_INPUT",
          cap_id + "." + field,
          target,
          month,
          matched_codes,
          explanation,
          @json.null,
        )
      }
    }
    let metric_codes = selected_by_cap.get(cap_id).unwrap_or([])
    while levels.length() <= depth {
      levels.push([])
    }
    levels[depth].push(cap_id)
    let name = {
      let value = dag_s(cap, "name")
      if value.is_empty() { cap_id } else { value }
    }
    let step : Json = {
      "id": cap_id,
      "capability": cap_id,
      "entity": entity,
      "name": name,
      "scope": dag_s(cap, "scope"),
      "dependsOn": dag_json_strings(depends),
      "input": Json::object(static_input),
      "bindings": Json::object(bindings),
      "metrics": dag_json_strings(metric_codes),
      "previewOnly": false,
    }
    steps.push(step)
    explanation.push("STEP:" + depth.to_string() + ":" + cap_id + ":" + entity)
  }

  let step_summary = step_entities.map(entity => entity).join(" -> ")
  let parallel_json : Json = Json::array(
    levels.map(level => dag_json_strings(level)),
  )
  {
    "plannerMode": "rules",
    "supported": true,
    "issue": "",
    "detail": "",
    "goal": { "target": target, "month": month, "metrics": dag_json_strings(matched_codes) },
    "root": { "entity": root_entity, "capability": root_id, "targetField": root_target_field },
    "steps": Json::array(steps),
    "parallelGroups": parallel_json,
    "matchedMetrics": dag_json_strings(matched_codes),
    "explanation": dag_json_strings(explanation),
    "summary": "按配置关键词匹配指标 " + matched_codes.join("、") + "；以 " +
      root_entity + " 为根沿关系 " + step_summary + " 生成 " +
      steps.length().to_string() + " 步只读查询 DAG。",
  }
}

///|
fn dag_tokens_with_wildcard(path : String) -> Array[String]? {
  let tokens : Array[String] = []
  for raw in path.split(".").to_array() {
    let token = raw.to_owned()
    if token.is_empty() {
      return None
    }
    if token.has_suffix("[*]") {
      let field = token[:token.length() - 3].to_owned()
      if field.is_empty() {
        tokens.push("[*]")
      } else {
        if !dag_id_ok(field) {
          return None
        }
        tokens.push(field)
        tokens.push("[*]")
      }
    } else {
      if !dag_id_ok(token) {
        return None
      }
      tokens.push(token)
    }
  }
  Some(tokens)
}

///|
fn dag_walk_path(
  value : Json,
  tokens : Array[String],
  index : Int32,
) -> Array[Json]? {
  if index >= tokens.length() {
    return Some([value])
  }
  let token = tokens[index]
  if token == "[*]" {
    match value {
      Json::Array(items) => {
        let out : Array[Json] = []
        for item in items {
          match dag_walk_path(item, tokens, index + 1) {
            Some(values) =>
              for entry in values {
                out.push(entry)
              }
            None => return None
          }
        }
        Some(out)
      }
      _ => None
    }
  } else {
    match value {
      Json::Object(map) =>
        match map.get(token) {
          Some(next) => dag_walk_path(next, tokens, index + 1)
          None => None
        }
      _ => None
    }
  }
}

///|
fn dag_eval_expression(expression : String, outputs : Json) -> Json? {
  let trimmed = expression.trim()
  if !trimmed.has_prefix("steps.") {
    return None
  }
  let rest = trimmed[6:].to_owned()
  let parts = rest.split_once(".output.")
  match parts {
    Some((step_id, path)) => {
      let step_id = step_id.trim().to_owned()
      if !dag_id_ok(step_id) {
        return None
      }
      let output = match outputs {
        Json::Object(map) =>
          match map.get(step_id) {
            Some(value) => value
            None => return None
          }
        _ => return None
      }
      if path.is_empty() {
        return Some(output)
      }
      match dag_tokens_with_wildcard(path.to_owned()) {
        Some(tokens) => {
          let has_wildcard = tokens.contains("[*]")
          match dag_walk_path(output, tokens, 0) {
            Some(values) =>
              if has_wildcard {
                let unique : Array[Json] = []
                let seen : Array[String] = []
                for value in values {
                  let key = value.stringify()
                  if !seen.contains(key) {
                    seen.push(key)
                    unique.push(value)
                  }
                }
                Some(Json::array(unique))
              } else if values.length() == 1 {
                Some(values[0])
              } else {
                None
              }
            None => None
          }
        }
        None => None
      }
    }
    None => None
  }
}

///|
fn dag_scalar_text(value : Json) -> String? {
  match value {
    Json::String(text) => Some(text)
    Json::Number(_, ..) => Some(value.stringify())
    True => Some("true")
    False => Some("false")
    _ => None
  }
}

///|
/// Resolves a step binding template against prior step outputs keyed by
/// capability/step id. Supports exact `{{steps.<id>.output.<path>}}` values
/// (preserving array/scalar JSON types), wildcard segments (`items[*].field`)
/// with stable de-duplication, and embedded scalar interpolation. Returns
/// `None` whenever a referenced step, path or value cannot be resolved.
pub fn resolve_query_binding(template : String, outputs : Json) -> Json? {
  let trimmed = template.trim()
  if trimmed.has_prefix("{{") && trimmed.has_suffix("}}") {
    let inner = trimmed[2:trimmed.length() - 2].to_owned()
    if !inner.contains("{{") && !inner.contains("}}") {
      return dag_eval_expression(inner, outputs)
    }
  }
  let chars = trimmed.to_array()
  let length = chars.length()
  let parts : Array[String] = []
  let mut cursor = 0
  let mut changed = false
  while cursor < length {
    let mut opened = -1
    let mut index = cursor
    while index + 1 < length {
      if chars[index] == '{' && chars[index + 1] == '{' {
        opened = index
        break
      }
      index += 1
    }
    if opened < 0 {
      parts.push(String::from_array(chars[cursor:length]))
      break
    }
    if opened > cursor {
      parts.push(String::from_array(chars[cursor:opened]))
    }
    let mut closed = -1
    let mut probe = opened + 2
    while probe + 1 < length {
      if chars[probe] == '}' && chars[probe + 1] == '}' {
        closed = probe
        break
      }
      probe += 1
    }
    if closed < 0 {
      return None
    }
    let expression = String::from_array(chars[opened + 2:closed])
    match dag_eval_expression(expression, outputs) {
      Some(value) =>
        match dag_scalar_text(value) {
          Some(text) => {
            parts.push(text)
            changed = true
          }
          None => return None
        }
      None => return None
    }
    cursor = closed + 2
  }
  if !changed {
    return Some(Json::string(template))
  }
  Some(Json::string(parts.join("")))
}
