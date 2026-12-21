///|
fn integration_catalog(a : Json) -> Json raise {
  enterprise_admin(a)
  let services = arr(db("select coalesce(jsonb_agg(to_jsonb(s) order by name),'[]') from bridge.service_catalog s"))
  let interfaces = arr(db("select coalesce(jsonb_agg(to_jsonb(i) order by service_id,module,id),'[]') from bridge.interface_catalog i"))
  {
    "services": Json::array(services.map(row => join(select_fields(row, ["id", "name", "base_url", "auth_type", "status", "updated"]), { "credentialConfigured": get(row, "credential_encrypted") != @json.null }))),
    "interfaces": interfaces,
  }
}

///|
fn save_service(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id", "name", "baseUrl", "authType", "credential", "status"])
  ignore(required(b, "name", limit=100))
  let url = required(b, "baseUrl", limit=1000)
  check((url.has_prefix("https://") || (env("MB_MODE") == "test" && local_model_url(url))) && !url.contains("@") && !url.contains("#") && !url.contains("?"), 422, "SERVICE_URL_INVALID")
  check(["none", "bearer"].contains(s(b, "authType")), 422, "SERVICE_AUTH_INVALID")
  check(["active", "disabled"].contains(s(b, "status")), 422, "INVALID_STATUS")
  let id = if s(b, "id").is_empty() { "service-" + uuid() } else { s(b, "id") }
  let old = if s(b, "id").is_empty() { @json.null } else { db("select to_jsonb(s) from bridge.service_catalog s where id=$1::jsonb->>'id'", args={ "id": id }) }
  let credential = s(b, "credential")
  check(credential.length() <= 4096, 422, "CREDENTIAL_LIMIT")
  let keep = credential.is_empty() && get(old, "credential_encrypted") != @json.null
  check(s(b, "authType") == "none" || credential.length() >= 24 || keep, 422, "CREDENTIAL_REQUIRED")
  if !credential.is_empty() { check(env("MB_MODEL_CONFIG_KEY").length() >= 32, 503, "MODEL_CONFIG_KEY_REQUIRED") }
  let args = join(b, { "id": id, "key": env("MB_MODEL_CONFIG_KEY") })
  if old != @json.null {
    let encrypted = if credential.is_empty() { "credential_encrypted" } else { "public.pgp_sym_encrypt($1::jsonb->>'credential',$1::jsonb->>'key')" }
    ignore(db("update bridge.service_catalog set name=$1::jsonb->>'name',base_url=$1::jsonb->>'baseUrl',auth_type=$1::jsonb->>'authType',credential_encrypted=" + encrypted + ",status=$1::jsonb->>'status',updated=now() where id=$1::jsonb->>'id'", args~))
  } else {
    let encrypted = if credential.is_empty() { "null" } else { "public.pgp_sym_encrypt($1::jsonb->>'credential',$1::jsonb->>'key')" }
    ignore(db("insert into bridge.service_catalog(id,name,base_url,auth_type,credential_encrypted,status) select $1::jsonb->>'id',$1::jsonb->>'name',$1::jsonb->>'baseUrl',$1::jsonb->>'authType'," + encrypted + ",$1::jsonb->>'status'", args~))
  }
  event(s(a, "subject"), id, "integration.service.save")
  integration_catalog(a)
}

///|
fn delete_service(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  check(db("select to_jsonb(not exists(select 1 from bridge.interface_catalog where service_id=$1::jsonb->>'id'))", args={ "id": id }) == Json::boolean(true), 409, "SERVICE_IN_USE")
  ignore(db("delete from bridge.service_catalog where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "integration.service.delete")
  integration_catalog(a)
}

///|
fn save_interface(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id", "serviceId", "module", "name", "description", "method", "path", "action", "scope", "requestSchema", "responseMapping", "status"])
  ignore(required(b, "serviceId"))
  check(db("select to_jsonb(exists(select 1 from bridge.service_catalog where id=$1::jsonb->>'service'))", args={ "service": s(b, "serviceId") }) == Json::boolean(true), 404, "SERVICE_NOT_FOUND")
  ignore(required(b, "module", limit=100))
  ignore(required(b, "name", limit=160))
  check(["GET", "POST"].contains(s(b, "method")), 422, "METHOD_INVALID")
  let path = required(b, "path", limit=1000)
  check(path.has_prefix("/") && !path.contains("..") && !path.contains("#"), 422, "INTERFACE_PATH_INVALID")
  check(["read", "write"].contains(s(b, "action")), 422, "ACTION_INVALID")
  ignore(required(b, "scope"))
  check(get(b, "requestSchema") is Object(_) && get(b, "responseMapping") is Object(_), 422, "CONTRACT_INVALID")
  check(["active", "disabled"].contains(s(b, "status")), 422, "INVALID_STATUS")
  let id = if s(b, "id").is_empty() { s(b, "serviceId") + "." + s(b, "module") + "." + uuid() } else { s(b, "id") }
  ignore(db(
    "insert into bridge.interface_catalog(id,service_id,module,name,description,method,path,action,scope,request_schema,response_mapping,status) select $1::jsonb->>'id',$1::jsonb->>'serviceId',$1::jsonb->>'module',$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->>'method',$1::jsonb->>'path',$1::jsonb->>'action',$1::jsonb->>'scope',$1::jsonb->'requestSchema',$1::jsonb->'responseMapping',$1::jsonb->>'status' on conflict(id) do update set module=excluded.module,name=excluded.name,description=excluded.description,method=excluded.method,path=excluded.path,action=excluded.action,scope=excluded.scope,request_schema=excluded.request_schema,response_mapping=excluded.response_mapping,status=excluded.status,updated=now()",
    args=join(b, { "id": id }),
  ))
  event(s(a, "subject"), id, "integration.interface.save", details={ "action": s(b, "action"), "scope": s(b, "scope") })
  integration_catalog(a)
}

///|
fn delete_interface(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  ignore(db("delete from bridge.interface_catalog where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "integration.interface.delete")
  integration_catalog(a)
}

///|
fn agent_list(a : Json) -> Json raise {
  enterprise_admin(a)
  db("select coalesce(jsonb_agg(to_jsonb(a) order by role,id),'[]') from bridge.agent_registry a")
}

///|
fn save_agent(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id", "name", "role", "providerId", "model", "scopes", "status"])
  ignore(required(b, "name", limit=100))
  ignore(required(b, "role", limit=60))
  check(["active", "disabled"].contains(s(b, "status")), 422, "INVALID_STATUS")
  check(strings(get(b, "scopes")).length() <= 200, 422, "AGENT_SCOPE_LIMIT")
  let id = if s(b, "id").is_empty() { "agent-" + uuid() } else { s(b, "id") }
  ignore(db(
    "insert into bridge.agent_registry(id,name,role,provider_id,model,scopes,status) select $1::jsonb->>'id',$1::jsonb->>'name',$1::jsonb->>'role',$1::jsonb->>'providerId',$1::jsonb->>'model',array(select jsonb_array_elements_text($1::jsonb->'scopes')),$1::jsonb->>'status' on conflict(id) do update set name=excluded.name,role=excluded.role,provider_id=excluded.provider_id,model=excluded.model,scopes=excluded.scopes,status=excluded.status,updated=now()",
    args=join(b, { "id": id }),
  ))
  event(s(a, "subject"), id, "agent.save", details={ "role": s(b, "role") })
  agent_list(a)
}

///|
fn delete_agent(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  ignore(db("delete from bridge.agent_registry where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "agent.delete")
  agent_list(a)
}

///|
fn validate_interface_input(schema : Json, input : Json) -> Unit raise {
  check(input is Object(_), 422, "INPUT_OBJECT_REQUIRED")
  let properties = get(schema, "properties")
  for key in strings(get(schema, "required")) {
    let value = get(input, key)
    check(value != @json.null && ((value is String(_) && !str(value).trim().is_empty()) || !(value is String(_))), 422, "INPUT_REQUIRED_" + key)
  }
  if properties is Object(_) && !obj(properties).is_empty() {
    for key, _ in obj(input) {
      check(obj(properties).contains(key), 422, "INPUT_UNEXPECTED_" + key)
    }
  }
}

///|
fn rendered_path(path : String, input : Json) -> String {
  let mut output = path
  for key, value in obj(input) {
    let raw = if str(value).is_empty() { value.stringify() } else { str(value) }
    output = output.replace(old="{" + key + "}", new=@percent.encode(raw))
  }
  output
}

///|
async fn invoke_registered(a : Json, interfaceId : String, input : Json) -> Json {
  let row = db(
    "select to_jsonb(i)||jsonb_build_object('base_url',s.base_url,'auth_type',s.auth_type,'credential',case when s.credential_encrypted is null then '' else public.pgp_sym_decrypt(s.credential_encrypted,$1::jsonb->>'key') end) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active'",
    args={ "id": interfaceId, "key": env("MB_MODEL_CONFIG_KEY") },
  )
  check(row != @json.null, 404, "INTERFACE_NOT_FOUND")
  need(a, s(row, "scope"))
  check(s(row, "action") == "read", 422, "WRITE_PREVIEW_REQUIRED")
  validate_interface_input(get(row, "request_schema"), input)
  if local_demo() && s(row, "service_id") == "demo-erp" {
    let target = if s(input, "supplierId").is_empty() { s(input, "customerId") } else { s(input, "supplierId") }
    if s(row, "id") == "demo.customer.resolve" {
      return local_erp("resolve", { "subject": "customerId", "target": target, "department": s(a, "department") })
    }
    let source = match s(row, "id") {
      "demo.sales.orders" => "orders"
      "demo.sales.shipments" => "shipments"
      "demo.finance.postings" => "postings"
      "demo.procurement.purchases" => "purchases"
      _ => ""
    }
    check(!source.is_empty(), 404, "SOURCE_UNAVAILABLE")
    return local_erp("read", { "source": source, "target": target, "department": s(a, "department") })
  }
  let path = rendered_path(s(row, "path"), input)
  check(!path.contains("{") && !path.contains("}"), 422, "INPUT_PATH_PARAMETER")
  let url = s(row, "base_url") + path
  let token = s(row, "credential")
  let conn = if s(row, "auth_type") == "bearer" {
    @http.request_stream(@http.RequestMethod::Extension(s(row, "method")), url, headers={ "Content-Type": "application/json", "Authorization": "Bearer " + token })
  } else {
    @http.request_stream(@http.RequestMethod::Extension(s(row, "method")), url, headers={ "Content-Type": "application/json" })
  }
  defer conn.close()
  if s(row, "method") == "POST" { conn.write(@utf8.encode(input.stringify())) }
  let response = conn.end_request()
  check(response.code >= 200 && response.code < 300, 502, "INTERFACE_HTTP_STATUS")
  let buf = @buffer.Buffer()
  while conn.read() is Some(part) {
    check(buf.length() + part.length() <= 1048576, 502, "INTERFACE_RESPONSE_LIMIT")
    buf.write_bytesview(part)
  }
  let output = @json.parse(@utf8.decode(buf.to_bytes()), reject_duplicate_keys=true)
  let departmentField = s(get(row, "response_mapping"), "departmentField")
  if !departmentField.is_empty() {
    let items = if get(output, "items") is Array(_) { arr(get(output, "items")) } else { arr(output) }
    for item in items { check(s(item, departmentField) == s(a, "department"), 502, "RESPONSE_SCOPE_MISMATCH") }
  }
  output
}

///|
async fn invoke_interface(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["interfaceId", "input"])
  let a = transaction(() => authenticate(req))
  console_only(a)
  let id = required(input, "interfaceId")
  let row = db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id'", args={ "id": id })
  check(row != @json.null, 404, "INTERFACE_NOT_FOUND")
  need(a, s(row, "scope"))
  if s(row, "action") == "write" {
    validate_interface_input(get(row, "request_schema"), get(input, "input"))
    return { "state": "PREVIEW_REQUIRED", "interfaceId": id, "input": get(input, "input"), "executed": false }
  }
  let output = invoke_registered(a, id, get(input, "input"))
  event(s(a, "subject"), id, "integration.interface.invoke")
  { "state": "SUCCEEDED", "interfaceId": id, "output": output, "executed": true }
}

///|
async fn orchestration_plan(a : Json, goal : String) -> Json {
  let interfaces = arr(db("select coalesce(jsonb_agg(to_jsonb(i) order by id),'[]') from bridge.interface_catalog i where status='active'"))
  let agents = arr(db("select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]') from bridge.agent_registry a where status='active'"))
  let allowedInterfaces = interfaces.filter(row => allowed(a, s(row, "scope")))
  let config = try { model_runtime_config() } catch { _ => @json.null }
  if flag(config, "enabled") && allowed(a, "model") {
    try {
      let response = post_model(config, {
        "model": s(config, "defaultModel"), "temperature": 0, "max_tokens": 1800,
        "messages": [
          { "role": "system", "content": "你是权限受限的多Agent任务编排器。只输出JSON对象{steps:[{interfaceId,agentId,input}]}，最多8步。只能使用输入中的接口和Agent，input必须满足requestSchema。只读任务选择read接口；write只能生成预检步骤，不得声称已执行。不得输出额外文本。" },
          { "role": "user", "content": ({ "goal": goal, "interfaces": allowedInterfaces, "agents": agents } : Json).stringify() },
        ],
      })
      let plan = @json.parse(s(get(arr(get(response, "choices"))[0], "message"), "content"), reject_duplicate_keys=true)
      return plan
    } catch {
      _ => ()
    }
  }
  let steps : Array[Json] = []
  for row in allowedInterfaces {
    let text = s(row, "name") + s(row, "description")
    if embedding_keywords.iter().any(keyword => goal.contains(keyword) && text.contains(keyword)) {
      let agent = agents.filter(candidate => strings(get(candidate, "scopes")).contains(s(row, "scope")))
      if !agent.is_empty() {
        let input : Json = if get(row, "request_schema") is Object(_) {
          let values : Map[String, Json] = Map([])
          for key in strings(get(get(row, "request_schema"), "required")) {
            if key.to_lower().contains("month") { values[key] = "2026-11" }
            else if key.to_lower().contains("customer") { values[key] = "C-102" }
            else if key.to_lower().contains("supplier") { values[key] = "V-102" }
          }
          Json::object(values)
        } else { {} }
        steps.push({ "interfaceId": s(row, "id"), "agentId": s(agent[0], "id"), "input": input })
      }
    }
    if steps.length() >= 8 { break }
  }
  { "steps": steps }
}

///|
fn orchestration_runs(a : Json) -> Json raise {
  console_only(a)
  let runs = arr(db("select coalesce(jsonb_agg(to_jsonb(r) order by created desc),'[]') from (select * from bridge.orchestration_runs where binding=($1::jsonb->>'binding')::uuid order by created desc limit 50)r", args={ "binding": s(a, "id") }))
  Json::array(runs.map(run => join(run, {
    "steps": db("select coalesce(jsonb_agg(to_jsonb(s) order by seq),'[]') from bridge.orchestration_steps s where run_id=($1::jsonb->>'id')::uuid", args={ "id": s(run, "id") }),
  })))
}

///|
async fn orchestrate(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["goal", "conversationId"])
  let a = transaction(() => authenticate(req))
  console_only(a)
  let goal = required(input, "goal", limit=3000)
  let plan = orchestration_plan(a, goal)
  let steps = arr(get(plan, "steps"))
  if steps.is_empty() && !s(input, "conversationId").is_empty() {
    return transaction(() => {
      let fresh = authenticate(req)
      let conversation = s(input, "conversationId")
      ignore(conversation_row(fresh, conversation))
      let answer = "当前员工与 Agent 的权限交集内没有匹配该任务的接口能力，请联系部门负责人或系统管理员配置。"
      ignore(append_assistant_message(conversation, "assistant", answer, { "state": "NEEDS_INPUT", "plannerMode": "orchestrator" }))
      { "state": "NEEDS_INPUT", "answer": answer, "messages": conversation_messages(fresh, conversation) }
    })
  }
  check(!steps.is_empty() && steps.length() <= 8, 422, "ORCHESTRATION_NO_MATCH")
  let run = transaction(() => {
    let fresh = authenticate(req)
    db("insert into bridge.orchestration_runs(binding,department,goal,state) select ($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->>'goal','RUNNING' returning jsonb_build_object('id',id,'state',state)", args={ "binding": s(fresh, "id"), "department": s(fresh, "department"), "goal": goal })
  })
  let runId = s(run, "id")
  let shared : Map[String, Json] = Map([])
  let mut completed = 0
  let mut previews = 0
  let mut failed = ""
  for i in 0..<steps.length() {
    let step = steps[i]
    let interfaceId = s(step, "interfaceId")
    let agentId = s(step, "agentId")
    let current = transaction(() => authenticate(req))
    let agent = db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id' and status='active'", args={ "id": agentId })
    let interface = db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id' and status='active'", args={ "id": interfaceId })
    if agent == @json.null || interface == @json.null || !strings(get(agent, "scopes")).contains(s(interface, "scope")) {
      failed = "AGENT_OR_INTERFACE_DENIED"
      break
    }
    if s(interface, "action") == "write" {
      validate_interface_input(get(interface, "request_schema"), get(step, "input"))
      let preview : Json = { "state": "PREVIEW_REQUIRED", "executed": false, "input": get(step, "input") }
      ignore(db("insert into bridge.orchestration_steps(run_id,seq,agent_id,interface_id,input,state,output) select ($1::jsonb->>'run')::uuid,($1::jsonb->>'seq')::int,$1::jsonb->>'agent',$1::jsonb->>'interface',$1::jsonb->'input','PREVIEW_REQUIRED',$1::jsonb->'output'", args={ "run": runId, "seq": i, "agent": agentId, "interface": interfaceId, "input": get(step, "input"), "output": preview }))
      shared[interfaceId] = preview
      previews += 1
      continue
    }
    let output = try {
      let result = invoke_registered(current, interfaceId, get(step, "input"))
      ignore(transaction(() => {
        ignore(db("insert into bridge.orchestration_steps(run_id,seq,agent_id,interface_id,input,state,output) select ($1::jsonb->>'run')::uuid,($1::jsonb->>'seq')::int,$1::jsonb->>'agent',$1::jsonb->>'interface',$1::jsonb->'input','SUCCEEDED',$1::jsonb->'output'", args={ "run": runId, "seq": i, "agent": agentId, "interface": interfaceId, "input": get(step, "input"), "output": result }))
        result
      }))
      result
    } catch {
      _ => {
        ignore(db("insert into bridge.orchestration_steps(run_id,seq,agent_id,interface_id,input,state,error) select ($1::jsonb->>'run')::uuid,($1::jsonb->>'seq')::int,$1::jsonb->>'agent',$1::jsonb->>'interface',$1::jsonb->'input','FAILED',$1::jsonb->>'error'", args={ "run": runId, "seq": i, "agent": agentId, "interface": interfaceId, "input": get(step, "input"), "error": "INTERFACE_EXECUTION_FAILED" }))
        failed = "INTERFACE_EXECUTION_FAILED"
        @json.null
      }
    }
    if output == @json.null { break }
    shared[interfaceId] = output
    completed += 1
  }
  let state = if failed.is_empty() { "COMPLETED" } else if completed > 0 { "PARTIAL" } else { "FAILED" }
  let answer = if failed.is_empty() {
    "已完成 " + completed.to_string() + " 个只读步骤" + (if previews > 0 { "，生成 " + previews.to_string() + " 个写操作预检（未执行）" } else { "" }) + "，结果已写入共享状态。"
  } else {
    "已完成 " + completed.to_string() + " 个步骤，后续步骤因 " + failed + " 停止，请查看证据。"
  }
  transaction(() => {
    ignore(db("update bridge.orchestration_runs set state=$1::jsonb->>'state',shared_state=$1::jsonb->'shared',answer=$1::jsonb->>'answer',updated=now() where id=($1::jsonb->>'run')::uuid", args={ "state": state, "shared": Json::object(shared), "answer": answer, "run": runId }))
    let fresh = authenticate(req)
    event(s(fresh, "subject"), runId, "orchestration.complete", details={ "state": state, "steps": completed, "previews": previews, "error": failed })
    let mut result : Json = { "runId": runId, "state": state, "answer": answer, "sharedState": Json::object(shared) }
    let conversation = s(input, "conversationId")
    if !conversation.is_empty() {
      ignore(conversation_row(fresh, conversation))
      let steps = db("select coalesce(jsonb_agg(to_jsonb(s) order by seq),'[]') from bridge.orchestration_steps s where run_id=($1::jsonb->>'run')::uuid", args={ "run": runId })
      ignore(append_assistant_message(conversation, "assistant", answer, {
        "orchestrationId": runId,
        "state": state,
        "sharedState": Json::object(shared),
        "steps": steps,
        "plannerMode": "orchestrator",
      }))
      ignore(db("update bridge.conversations set updated=now() where id=($1::jsonb->>'id')::uuid", args={ "id": conversation }))
      result = join(result, { "messages": conversation_messages(fresh, conversation) })
    }
    result
  })
}
