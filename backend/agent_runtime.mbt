///|
fn agent_goal_writes(goal : String) -> Bool {
  ["修改", "更新", "写入", "备注", "新增", "删除", "创建", "提交", "变更"].iter().any(keyword => goal.contains(keyword))
}

///|
fn agent_goal_relevant_steps(goal : String, agent : Json, interfaces : Array[Json]) -> Array[Json] {
  if interfaces.is_empty() { return agent_definition_steps(agent) }
  let write = agent_goal_writes(goal)
  agent_definition_steps(agent).filter(step => {
    let matched = interfaces.filter(row => s(row, "id") == s(step, "interfaceId"))
    !matched.is_empty() && s(matched[0], "action") == (if write { "write" } else { "read" })
  })
}

///|
fn agent_goal_score(goal : String, agent : Json, interfaces~ : Array[Json] = []) -> Int32 {
  let steps = agent_goal_relevant_steps(goal, agent, interfaces)
  if steps.is_empty() { return 0 }
  let definition = get(agent, "definition")
  let normalizedGoal = goal.to_lower()
  let text = (s(agent, "name") + " " + s(agent, "category") + " " + s(agent, "subcategory") + " " + s(definition, "description") + " " + s(definition, "goal")).to_lower()
  let mut score = 0
  if !s(definition, "goal").is_empty() && normalizedGoal == s(definition, "goal").to_lower() { score += 30 }
  for keyword in embedding_keywords {
    if normalizedGoal.contains(keyword.to_lower()) && text.contains(keyword.to_lower()) { score += 2 }
  }
  for part in [s(agent, "name"), s(agent, "category"), s(agent, "subcategory")] {
    if part.length() >= 2 && normalizedGoal.contains(part.to_lower()) { score += 4 }
  }
  score
}

///|
fn agent_choose_for_goal(goal : String, agents : Array[Json], interfaces~ : Array[Json] = []) -> Json {
  let candidates = agents.filter(agent => !agent_goal_relevant_steps(goal, agent, interfaces).is_empty())
  if candidates.length() == 1 { return candidates[0] }
  let mut best = 0
  let chosen : Array[Json] = []
  for agent in candidates {
    let score = agent_goal_score(goal, agent, interfaces~)
    if score > best {
      best = score
      chosen.clear()
      chosen.push(agent)
    } else if score > 0 && score == best {
      chosen.push(agent)
    }
  }
  if chosen.length() == 1 { chosen[0] } else { @json.null }
}

///|
fn agent_period(goal : String) -> Json raise {
  let year = n(db("select jsonb_build_object('year',extract(year from current_date))"), "year")
  if goal.contains("上半年") {
    return { "start": year.to_string() + "-01-01", "end": year.to_string() + "-06-30" }
  }
  if goal.contains("下半年") {
    return { "start": year.to_string() + "-07-01", "end": year.to_string() + "-12-31" }
  }
  let month = normalized_month(goal)
  if !month.is_empty() {
    let dates = db("select jsonb_build_object('start',($1::jsonb->>'month')::date,'end',(date_trunc('month',($1::jsonb->>'month')::date)+interval '1 month -1 day')::date)", args={ "month": month + "-01" })
    return { "start": s(dates, "start"), "end": s(dates, "end") }
  }
  { "start": "", "end": "" }
}

///|
fn agent_step_input(goal : String, step : Json, interface : Json, period : Json) -> Json {
  let values = obj(get(step, "input")).copy()
  let schema = get(interface, "request_schema")
  let properties = obj(get(schema, "properties"))
  for key in strings(get(schema, "required")) {
    if values.contains(key) { continue }
    let lower = key.to_lower()
    if lower.contains("month") {
      let month = normalized_month(goal)
      if !month.is_empty() { values[key] = @json.to_json(month) }
    } else if lower.contains("customer") {
      let target = find_target(goal, { "subject": "customerId" })
      if !target.is_empty() { values[key] = @json.to_json(target) }
    } else if lower.contains("supplier") {
      let target = find_target(goal, { "subject": "supplierId" })
      if !target.is_empty() { values[key] = @json.to_json(target) }
    } else if lower.contains("start") || lower.contains("begin") || lower == "from" {
      if !s(period, "start").is_empty() { values[key] = @json.to_json(s(period, "start")) }
    } else if lower.contains("end") || lower.contains("finish") || lower == "to" {
      if !s(period, "end").is_empty() { values[key] = @json.to_json(s(period, "end")) }
    } else if ["page", "pageno", "pagenumber", "pageindex"].contains(lower) {
      values[key] = 1
    } else if lower.contains("pagesize") || lower.contains("limit") {
      values[key] = 100
    }
  }
  if properties.contains("page") && !values.contains("page") { values["page"] = 1 }
  if properties.contains("pageSize") && !values.contains("pageSize") { values["pageSize"] = 100 }
  Json::object(values)
}

///|
fn agent_steps_for_goal(goal : String, agent : Json, interfaces : Array[Json]) -> Array[Json] raise {
  let period = agent_period(goal)
  agent_goal_relevant_steps(goal, agent, interfaces).map(step => {
    let interface = interfaces.filter(row => s(row, "id") == s(step, "interfaceId"))
    if interface.is_empty() {
      step
    } else {
      join(step, { "input": agent_step_input(goal, step, interface[0], period) })
    }
  })
}

///|
async fn permanent_agent_plan(a : Json, goal : String, agents : Array[Json], interfaces : Array[Json]) -> Json raise {
  let agent = agent_choose_for_goal(goal, agents, interfaces~)
  if agent == @json.null {
    return {
      "steps": [], "plannerMode": "approved-agent", "issue": "NO_MATCHING_AGENT",
      "summary": "当前账号已授权的 Agent 中没有匹配该任务的能力，请联系部门负责人或系统管理员。",
    }
  }
  let mut steps = agent_steps_for_goal(goal, agent, interfaces)
  let config = try { model_runtime_config() } catch { _ => @json.null }
  if flag(config, "enabled") && allowed(a, "model") {
    try {
      let response = post_model(a, config, {
        "model": s(config, "defaultModel"), "temperature": 0, "max_tokens": 1200,
        "messages": [
          { "role": "system", "content": "你只能为已批准的 Agent 步骤填充输入参数。只输出{inputs:[{interfaceId,input}]}，不得更换 interfaceId、agentId、步骤顺序、依赖或绑定。input 必须满足接口 requestSchema，不得编造业务对象编号。" },
          { "role": "user", "content": ({ "goal": goal, "agent": agent_application_view(agent), "steps": steps, "interfaces": interfaces } : Json).stringify() },
        ],
      }, kind="orchestration")
      let draft = @json.parse(s(get(arr(get(response, "choices"))[0], "message"), "content"), reject_duplicate_keys=true)
      let inputs = arr(get(draft, "inputs"))
      if !inputs.is_empty() {
        steps = steps.map(step => {
          let matched = inputs.filter(item => s(item, "interfaceId") == s(step, "interfaceId"))
          if matched.is_empty() { step } else { join(step, { "input": get(matched[0], "input") }) }
        })
      }
    } catch {
      _ => ()
    }
  }
  validate_orchestration_steps(a, steps)
  {
    "steps": Json::array(steps),
    "capabilityAgentId": s(agent, "id"),
    "plannerMode": "approved-agent",
    "issue": "",
    "summary": "按已发布 Agent「" + s(agent, "name") + "」执行固定编排。",
  }
}

///|
fn agent_budget(agent : Json) -> Json {
  let budget = get(get(agent, "definition"), "budget")
  if budget is Object(_) {
    budget
  } else {
    { "maxPages": 50, "maxRows": 10000, "timeoutSeconds": 60, "maxReplans": 2 }
  }
}

///|
fn agent_cursor_field(schema : Json, mapping : Json) -> String {
  let pagination = get(mapping, "pagination")
  let configured = s(pagination, "cursorField")
  if !configured.is_empty() { return configured }
  let properties = obj(get(schema, "properties"))
  for candidate in ["cursor", "page", "pageNo", "pageNumber", "offset"] {
    if properties.contains(candidate) { return candidate }
  }
  "cursor"
}

///|
async fn invoke_agent_paged(a : Json, agentId : String, interfaceId : String, input : Json, budget : Json) -> Json raise {
  let maxPages = n(budget, "maxPages")
  let maxRows = n(budget, "maxRows")
  check(maxPages >= 1 && maxPages <= 100 && maxRows >= 1 && maxRows <= 100000, 422, "AGENT_BUDGET_INVALID")
  let contract = db("select jsonb_build_object('schema',i.request_schema,'mapping',i.response_mapping) from bridge.interface_catalog i where i.id=$1::jsonb->>'id'", args={ "id": interfaceId })
  let cursorField = agent_cursor_field(get(contract, "schema"), get(contract, "mapping"))
  let nextField = s(get(get(contract, "mapping"), "pagination"), "nextField")
  let nextKey = if nextField.is_empty() { "next" } else { nextField }
  let mut current = input
  let allItems : Array[Json] = []
  let mut first = @json.null
  let mut pages = 0
  let mut previousNext = ""
  while pages < maxPages {
    let output = invoke_registered(a, interfaceId, current, agentId=agentId)
    if first == @json.null { first = output }
    let items = if output is Array(_) { arr(output) } else { arr(get(output, "items")) }
    for item in items { allItems.push(item) }
    check(allItems.length() <= maxRows, 429, "AGENT_BUDGET_EXCEEDED")
    pages += 1
    let nextValue = get(output, nextKey)
    let next = if nextValue is String(_) { str(nextValue) } else { nextValue.stringify() }
    let hasComplete = obj(output).contains("complete")
    let complete = flag(output, "complete") || next.is_empty()
    if complete {
      return join(first, { "items": Json::array(allItems), "pages": pages, "complete": (hasComplete && flag(output, "complete")) || next.is_empty(), "next": "" })
    }
    check(next != previousNext, 502, "PAGINATION_LOOP")
    previousNext = next
    let nextInput = obj(current).copy()
    nextInput[cursorField] = nextValue
    current = Json::object(nextInput)
  }
  raise Reject(429, "AGENT_BUDGET_EXCEEDED")
}

///|
fn agent_result_summary(agents : Array[Json], shared : Json, goal : String, successful : Bool) -> Json {
  let rows : Array[Json] = []
  let mut pages = 0
  let mut complete = successful
  for _, output in obj(shared) {
    let items = arr(get(output, "items"))
    for item in items { rows.push(item) }
    pages += n(output, "pages")
    if get(output, "complete") == Json::boolean(false) { complete = false }
  }
  let metricViews : Array[Json] = []
  for agent in agents {
    let metrics = arr(get(get(get(agent, "definition"), "outputContract"), "metrics"))
    for metric in metrics {
      let kind = s(metric, "kind")
      let field = s(metric, "field")
      let mut value = 0.0
      if kind == "count" {
        value = rows.length().to_double()
      } else if kind == "distinctCount" {
        let distinct : Array[String] = []
        for row in rows {
          let raw = str(json_path(row, field))
          if !raw.is_empty() && !distinct.contains(raw) { distinct.push(raw) }
        }
        value = distinct.length().to_double()
      } else if ["sum", "avg"].contains(kind) {
        let mut count = 0
        for row in rows {
          value += report_json_double(json_path(row, field))
          count += 1
        }
        if kind == "avg" && count > 0 { value = value / count.to_double() }
      } else {
        continue
      }
      metricViews.push(join(metric, { "value": Json::number(value) }))
    }
  }
  let answer = if !metricViews.is_empty() {
    goal + "：" + metricViews.map(metric => (if s(metric, "label").is_empty() { s(metric, "name") } else { s(metric, "label") }) + " " + get(metric, "value").stringify()).join("，") + "。"
  } else {
    goal + "：共读取 " + rows.length().to_string() + " 条业务记录。"
  }
  {
    "answer": if complete { answer } else { "已获得部分结果。" + answer },
    "metrics": Json::array(metricViews),
    "recordsRead": rows.length(),
    "pagesRead": pages,
    "complete": complete,
  }
}
