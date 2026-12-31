///|
fn integration_catalog(a : Json) -> Json raise {
  enterprise_admin(a)
  let services = arr(db("select coalesce(jsonb_agg(to_jsonb(s) order by name),'[]') from bridge.service_catalog s"))
  let interfaces = arr(db("select coalesce(jsonb_agg(to_jsonb(i) order by service_id,module,id),'[]') from bridge.interface_catalog i"))
  {
    "services": Json::array(services.map(row => join(select_fields(row, ["id", "name", "description", "base_url", "auth_type", "status", "updated"]), { "credentialConfigured": get(row, "credential_encrypted") != @json.null }))),
    "interfaces": Json::array(interfaces.map(row => join(row, {
      "catalogStatus": s(row, "status"),
      "status": if s(row, "pending_status").is_empty() { s(row, "status") } else { s(row, "pending_status") },
    }))),
  }
}

///|
fn save_service(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id", "name", "description", "baseUrl", "authType", "credential", "status"])
  ignore(required(b, "name", limit=100))
  check(s(b, "description").length() <= 1000, 422, "IMPORT_DESCRIPTION_LIMIT")
  let url = required(b, "baseUrl", limit=1000)
  check(internal_service_url(url) && !url.contains("@") && !url.contains("#") && !url.contains("?"), 422, "SERVICE_URL_INVALID")
  check(["none", "bearer", "oauth2-password", "mes-website"].contains(s(b, "authType")), 422, "SERVICE_AUTH_INVALID")
  check(["active", "disabled"].contains(s(b, "status")), 422, "INVALID_STATUS")
  let id = if s(b, "id").is_empty() { "service-" + uuid() } else { s(b, "id") }
  let old = if s(b, "id").is_empty() { @json.null } else { db("select to_jsonb(s) from bridge.service_catalog s where id=$1::jsonb->>'id'", args={ "id": id }) }
  let configKey = model_config_key()
  let credential = if s(b, "authType") == "oauth2-password" {
    oauth2_credential_for_storage(old, s(b, "credential"), configKey)
  } else if s(b, "authType") == "mes-website" {
    mes_website_credential_for_storage(old, s(b, "credential"), configKey)
  } else {
    s(b, "credential")
  }
  check(credential.length() <= 16384, 422, "CREDENTIAL_LIMIT")
  let keep = credential.is_empty() && get(old, "credential_encrypted") != @json.null && s(old, "auth_type") == s(b, "authType")
  check(s(b, "authType") == "none" || credential.length() >= 24 || keep, 422, "CREDENTIAL_REQUIRED")
  if !credential.is_empty() { check(configKey.length() >= 32, 503, "MODEL_CONFIG_KEY_REQUIRED") }
  let args = join(b, { "id": id, "key": configKey, "credential": credential })
  if old != @json.null {
    let encrypted = if credential.is_empty() { "credential_encrypted" } else { "public.pgp_sym_encrypt($1::jsonb->>'credential',$1::jsonb->>'key')" }
    ignore(db("update bridge.service_catalog set name=$1::jsonb->>'name',description=$1::jsonb->>'description',base_url=$1::jsonb->>'baseUrl',auth_type=$1::jsonb->>'authType',credential_encrypted=" + encrypted + ",status=$1::jsonb->>'status',updated=now() where id=$1::jsonb->>'id'", args~))
  } else {
    let encrypted = if credential.is_empty() { "null" } else { "public.pgp_sym_encrypt($1::jsonb->>'credential',$1::jsonb->>'key')" }
    ignore(db("insert into bridge.service_catalog(id,name,description,base_url,auth_type,credential_encrypted,status) select $1::jsonb->>'id',$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->>'baseUrl',$1::jsonb->>'authType'," + encrypted + ",$1::jsonb->>'status'", args~))
  }
  oauth2_forget_service(id)
  mes_website_forget_service(id)
  event(s(a, "subject"), id, "integration.service.save")
  integration_catalog(a)
}

///|
fn delete_service(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  check(db("select to_jsonb(not exists(select 1 from bridge.interface_catalog where service_id=$1::jsonb->>'id'))", args={ "id": id }) == Json::boolean(true), 409, "SERVICE_IN_USE")
  let generatedIds = [id + ".employee", id + ".manager", id + ".coordinator", id + ".executor", id + ".summarizer", id + ".employee-agent", id + ".manager-agent"]
  check(db("select to_jsonb(not exists(select 1 from bridge.org_assignments where role_id in (select value from jsonb_array_elements_text($1::jsonb->'ids'))) and not exists(select 1 from bridge.org_roles where parent_id in (select value from jsonb_array_elements_text($1::jsonb->'ids')) and id not in (select value from jsonb_array_elements_text($1::jsonb->'ids'))) and not exists(select 1 from bridge.orchestration_steps where agent_id in (select value from jsonb_array_elements_text($1::jsonb->'ids'))) and not exists(select 1 from bridge.orchestration_apps where service_id=$1::jsonb->>'id'))", args={ "id": id, "ids": generatedIds }) == Json::boolean(true), 409, "SERVICE_ACCESS_IN_USE")
  ignore(db("delete from bridge.org_roles where id in (select value from jsonb_array_elements_text($1::jsonb->'ids'))", args={ "ids": [id + ".manager", id + ".employee"] }))
  ignore(db("delete from bridge.agent_registry where id in (select value from jsonb_array_elements_text($1::jsonb->'ids'))", args={ "ids": generatedIds }))
  ignore(db("delete from bridge.service_catalog where id=$1::jsonb->>'id'", args={ "id": id }))
  oauth2_forget_service(id)
  mes_website_forget_service(id)
  event(s(a, "subject"), id, "integration.service.delete")
  integration_catalog(a)
}

///|
fn service_access_view(a : Json, serviceId : String) -> Json raise {
  enterprise_admin(a)
  let service = db("select to_jsonb(s) from bridge.service_catalog s where id=$1::jsonb->>'id'", args={ "id": serviceId })
  check(service != @json.null, 404, "SERVICE_NOT_FOUND")
  let employee = db("select to_jsonb(r) from bridge.org_roles r where id=$1::jsonb->>'id'", args={ "id": serviceId + ".employee" })
  let manager = db("select to_jsonb(r) from bridge.org_roles r where id=$1::jsonb->>'id'", args={ "id": serviceId + ".manager" })
  let employeeAgent = db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id'", args={ "id": serviceId + ".employee-agent" })
  let managerAgent = db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id'", args={ "id": serviceId + ".manager-agent" })
  let agents = arr(db("select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'role',a.role,'scopes',a.scopes,'status',a.status) order by a.role,a.id),'[]') from bridge.agent_registry a where a.id in (select value from jsonb_array_elements_text($1::jsonb->'ids'))", args={ "ids": [serviceId + ".coordinator", serviceId + ".executor", serviceId + ".summarizer"] }))
  let configured = employee != @json.null || manager != @json.null || !agents.is_empty()
  let status = if employee != @json.null {
    s(employee, "status")
  } else if manager != @json.null {
    s(manager, "status")
  } else if !agents.is_empty() {
    s(agents[0], "status")
  } else {
    "active"
  }
  {
    "serviceId": serviceId,
    "serviceName": s(service, "name"),
    "configured": configured,
    "status": status,
    "employeeRoleId": serviceId + ".employee",
    "managerRoleId": serviceId + ".manager",
    "employeeScopes": if employeeAgent == @json.null { Json::array([]) } else { get(employeeAgent, "scopes") },
    "managerScopes": if managerAgent == @json.null { Json::array([]) } else { get(managerAgent, "scopes") },
    "agents": Json::array(agents),
  }
}

///|
fn service_access_scopes(input : Json, field : String) -> Array[String] raise {
  role_scope_list({ "scopes": get(input, field) }, "scopes")
}

///|
fn save_named_capability_agent(a : Json, service : Json, agentId : String, name : String, scopes : Array[String], status : String) -> Unit raise {
  let serviceId = s(service, "id")
  ignore(save_agent(a, {
    "id": agentId, "name": s(service, "name") + name, "role": "capability",
    "providerId": "", "model": "", "scopes": Json::array(scopes.map(scope => @json.to_json(scope))),
    "status": status, "reportCapability": @json.null,
    "category": s(service, "name"), "subcategory": "服务业务权限", "lifecycle": "published",
  }))
  let interfaces = arr(db("select coalesce(jsonb_agg(to_jsonb(i) order by i.id),'[]') from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.service_id=$1::jsonb->>'id' and i.status='active' and s.status='active'", args={ "id": serviceId }))
  let steps = interfaces.filter(row => scopes.contains(s(row, "scope"))).map(row => {
    ({ "interfaceId": s(row, "id"), "agentId": agentId, "input": {}, "dependsOn": [], "bindings": {} } : Json)
  })
  ignore(db("update bridge.agent_registry set definition=$1::jsonb->'definition' where id=$1::jsonb->>'id'", args={
    "id": agentId,
    "definition": { "description": s(service, "name") + name, "steps": Json::array(steps), "dataScope": "department", "riskLevel": "read" },
  }))
}

///|
fn save_service_capability_agent(a : Json, service : Json, suffix : String, name : String, scopes : Array[String], status : String) -> Unit raise {
  save_named_capability_agent(a, service, s(service, "id") + "." + suffix, name, scopes, status)
}

///|
fn save_service_access(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  need(a, "publish")
  exact(b, ["serviceId", "employeeScopes", "managerScopes", "status"])
  let serviceId = required(b, "serviceId")
  let service = db("select to_jsonb(s) from bridge.service_catalog s where id=$1::jsonb->>'id'", args={ "id": serviceId })
  check(service != @json.null, 404, "SERVICE_NOT_FOUND")
  let status = s(b, "status")
  check(["active", "disabled"].contains(status), 422, "INVALID_STATUS")
  let employeeScopes = service_access_scopes(b, "employeeScopes")
  let managerScopes = service_access_scopes(b, "managerScopes")
  let available = strings(db("select coalesce(jsonb_agg(i.scope),'[]') from bridge.interface_catalog i where i.service_id=$1::jsonb->>'id' and coalesce(i.scope,'')<>''", args={ "id": serviceId }))
  let combined = unique_scopes(employeeScopes + managerScopes)
  check(combined.length() <= 200, 422, "SERVICE_ACCESS_SCOPE_LIMIT")
  for scope in combined {
    check(available.contains(scope), 422, "SERVICE_ACCESS_SCOPE_INVALID")
  }
  let configured = db("select to_jsonb(exists(select 1 from bridge.org_roles where id in (select value from jsonb_array_elements_text($1::jsonb->'ids')) union select 1 from bridge.agent_registry where id in (select value from jsonb_array_elements_text($1::jsonb->'ids'))))", args={ "ids": [serviceId + ".employee", serviceId + ".manager", serviceId + ".coordinator", serviceId + ".executor", serviceId + ".summarizer"] })
  check(!combined.is_empty() || (status == "disabled" && configured == Json::boolean(true)), 422, "SERVICE_ACCESS_EMPTY")
  let employeeId = serviceId + ".employee"
  let managerId = serviceId + ".manager"
  let existingEmployee = db("select to_jsonb(r) from bridge.org_roles r where id=$1::jsonb->>'id'", args={ "id": employeeId })
  let existingManager = db("select to_jsonb(r) from bridge.org_roles r where id=$1::jsonb->>'id'", args={ "id": managerId })
  let serviceName = s(service, "name")
  ignore(save_org_role(a, {
    "id": employeeId, "parentId": "", "name": serviceName + "业务人员", "level": 20,
    "scopes": [], "denied": if existingEmployee == @json.null { Json::array([]) } else { get(existingEmployee, "denied") }, "status": status,
  }))
  ignore(save_org_role(a, {
    "id": managerId, "parentId": employeeId, "name": serviceName + "部门负责人", "level": 60,
    "scopes": [], "denied": if existingManager == @json.null { Json::array([]) } else { get(existingManager, "denied") }, "status": status,
  }))
  save_service_capability_agent(a, service, "employee-agent", "业务人员能力", employeeScopes, status)
  save_service_capability_agent(a, service, "manager-agent", "部门负责人追加能力", managerScopes, status)
  replace_role_agent_grants(a, employeeId, { "agentIds": [serviceId + ".employee-agent"], "deniedAgentIds": [] })
  replace_role_agent_grants(a, managerId, { "agentIds": [serviceId + ".manager-agent"], "deniedAgentIds": [] })
  let agentScopes = Json::array(combined.map(scope => @json.to_json(scope)))
  let agentDefinitions : Array[Json] = [
    { "suffix": "coordinator", "name": "任务协调 Agent", "role": "coordinator" },
    { "suffix": "executor", "name": "业务执行 Agent", "role": "executor" },
    { "suffix": "summarizer", "name": "结果汇总 Agent", "role": "summarizer" },
  ]
  for definition in agentDefinitions {
    let agentId = serviceId + "." + s(definition, "suffix")
    let existingAgent = db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id'", args={ "id": agentId })
    ignore(save_agent(a, {
      "id": agentId,
      "name": serviceName + s(definition, "name"),
      "role": s(definition, "role"),
      "providerId": if existingAgent == @json.null { "" } else { s(existingAgent, "provider_id") },
      "model": if existingAgent == @json.null { "" } else { s(existingAgent, "model") },
      "scopes": agentScopes,
      "status": status, "reportCapability": @json.null,
    }))
  }
  event(s(a, "subject"), serviceId, "integration.service.access.save", details={ "status": status, "employeeScopes": employeeScopes.length(), "managerScopes": managerScopes.length(), "agentCount": 3 })
  service_access_view(a, serviceId)
}

///|
fn save_interface(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id", "serviceId", "module", "name", "description", "method", "path", "action", "scope", "requestSchema", "responseMapping", "status"])
  ignore(required(b, "serviceId"))
  check(db("select to_jsonb(exists(select 1 from bridge.service_catalog where id=$1::jsonb->>'service'))", args={ "service": s(b, "serviceId") }) == Json::boolean(true), 404, "SERVICE_NOT_FOUND")
  ignore(required(b, "module", limit=100))
  ignore(required(b, "name", limit=160))
  check(["GET", "POST", "PUT", "DELETE"].contains(s(b, "method")), 422, "METHOD_INVALID")
  let path = required(b, "path", limit=1000)
  check(path.has_prefix("/") && !path.contains("..") && !path.contains("#") && !path.contains("?"), 422, "INTERFACE_PATH_INVALID")
  check(["read", "write"].contains(s(b, "action")), 422, "ACTION_INVALID")
  ignore(required(b, "scope"))
  check(get(b, "requestSchema") is Object(_) && get(b, "responseMapping") is Object(_), 422, "CONTRACT_INVALID")
  check(s(get(b, "requestSchema"), "type") == "object", 422, "REQUEST_OBJECT_REQUIRED")
  let semantic = get(get(b, "responseMapping"), "semantic")
  if @catalog.validate_interface_semantic(semantic) is Some(code) {
    check(false, 422, code)
  }
  if s(b, "action") == "read" && s(b, "status") == "active" {
    ignore(required(get(b, "responseMapping"), "departmentField"))
  }
  check(["draft", "validated", "reviewed", "active", "disabled"].contains(s(b, "status")), 422, "INVALID_STATUS")
  let id = if s(b, "id").is_empty() { s(b, "serviceId") + "." + s(b, "module") + "." + uuid() } else { s(b, "id") }
  let existing = if s(b, "id").is_empty() { @json.null } else { db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id'", args={ "id": id }) }
  let who = s(a, "subject")
  if env("MB_MODE") == "production" && s(b, "status") != "disabled" {
    let pending = join(b, { "id": id, "status": "draft", "author": who, "reviewer": "" })
    if existing == @json.null {
      ignore(db(
        "insert into bridge.interface_catalog(id,service_id,module,name,description,method,path,action,scope,request_schema,response_mapping,status,author,reviewer,pending,pending_status) select $1::jsonb->>'id',$1::jsonb->>'serviceId',$1::jsonb->>'module',$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->>'method',$1::jsonb->>'path',$1::jsonb->>'action',$1::jsonb->>'scope',$1::jsonb->'requestSchema',$1::jsonb->'responseMapping','disabled',$1::jsonb->>'author','',$1::jsonb,'draft'",
        args=pending,
      ))
    } else {
      ignore(db("update bridge.interface_catalog set pending=$1::jsonb,pending_status='draft',author=$1::jsonb->>'author',reviewer='',updated=now() where id=$1::jsonb->>'id'", args=pending))
    }
  } else {
    let effectiveStatus = if env("MB_MODE") == "production" { "disabled" } else { s(b, "status") }
    let input = join(b, { "id": id, "status": effectiveStatus, "author": who, "reviewer": if effectiveStatus == "active" { "local-demo" } else { "" } })
    ignore(db(
      "insert into bridge.interface_catalog(id,service_id,module,name,description,method,path,action,scope,request_schema,response_mapping,status,author,reviewer,pending,pending_status) select $1::jsonb->>'id',$1::jsonb->>'serviceId',$1::jsonb->>'module',$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->>'method',$1::jsonb->>'path',$1::jsonb->>'action',$1::jsonb->>'scope',$1::jsonb->'requestSchema',$1::jsonb->'responseMapping',$1::jsonb->>'status',$1::jsonb->>'author',$1::jsonb->>'reviewer','{}','' on conflict(id) do update set service_id=excluded.service_id,module=excluded.module,name=excluded.name,description=excluded.description,method=excluded.method,path=excluded.path,action=excluded.action,scope=excluded.scope,request_schema=excluded.request_schema,response_mapping=excluded.response_mapping,status=excluded.status,author=excluded.author,reviewer=excluded.reviewer,pending='{}',pending_status='',updated=now()",
      args=input,
    ))
    sync_interface_definition(id, who)
  }
  event(who, id, "integration.interface.save", details={ "action": s(b, "action"), "scope": s(b, "scope"), "status": if env("MB_MODE") == "production" && s(b, "status") != "disabled" { "draft" } else { s(b, "status") } })
  integration_catalog(a)
}

///|
fn delete_interface(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  ignore(db("update bridge.definitions set status='RETIRED',canary='{}'::jsonb where code=$1::jsonb->>'id' and status in ('PUBLISHED','CANARY')", args={ "id": id }))
  ignore(db("delete from bridge.interface_catalog where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "integration.interface.delete")
  integration_catalog(a)
}

///|
fn sync_interface_definition(id : String, who : String) -> Unit raise {
  let row = db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id'", args={ "id": id })
  check(row != @json.null, 404, "INTERFACE_NOT_FOUND")
  if ["active", "disabled"].contains(s(row, "status")) {
    ignore(db("update bridge.definitions set status='RETIRED',canary='{}'::jsonb where code=$1::jsonb->>'id' and status in ('PUBLISHED','CANARY')", args={ "id": id }))
  }
  if s(row, "status") == "active" {
    ignore(db(
      "insert into bridge.definitions(code,version,spec,status,author,reviewer) select i.id,coalesce((select max(version) from bridge.definitions where code=i.id),0)+1,jsonb_build_object('type','registered','name',i.name,'risk',case when i.action='read' then 'R1' else 'R2' end,'subject','interfaceId','metrics','[]'::jsonb,'period',false),'PUBLISHED',$1::jsonb->>'who',$1::jsonb->>'who' from bridge.interface_catalog i where i.id=$1::jsonb->>'id'",
      args={ "id": id, "who": who },
    ))
  }
}

///|
fn advance_interface(a : Json, b : Json) -> Json raise {
  console_only(a)
  need(a, "catalog")
  exact(b, ["id", "action"])
  let id = required(b, "id")
  let action = required(b, "action")
  let row = db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id' for update", args={ "id": id })
  check(row != @json.null, 404, "INTERFACE_NOT_FOUND")
  let pending = !s(row, "pending_status").is_empty()
  let candidate = if pending { get(row, "pending") } else { row }
  let state = if pending { s(row, "pending_status") } else { s(row, "status") }
  let who = s(a, "subject")
  let next = match (state, action) {
    ("draft", "validate") => {
      let schema = if pending { get(candidate, "requestSchema") } else { get(candidate, "request_schema") }
      check(s(schema, "type") == "object" && get(schema, "properties") is Object(_), 422, "CONTRACT_INVALID")
      for key in strings(get(schema, "required")) {
        check(obj(get(schema, "properties")).contains(key), 422, "CONTRACT_REQUIRED_MAPPING")
      }
      if s(candidate, "action") == "read" {
        let mapping = if pending { get(candidate, "responseMapping") } else { get(candidate, "response_mapping") }
        ignore(required(mapping, "departmentField"))
      }
      "validated"
    }
    ("validated", "review") => {
      check(who != s(candidate, "author"), 403, "NO_SELF_REVIEW")
      "reviewed"
    }
    ("reviewed", "publish") => {
      need(a, "publish")
      check(!s(row, "reviewer").is_empty() && s(row, "reviewer") != s(candidate, "author"), 409, "INDEPENDENT_REVIEW_REQUIRED")
      "active"
    }
    _ => raise Reject(409, "INTERFACE_STATE_CONFLICT")
  }
  if next == "active" && pending {
    ignore(db(
      "update bridge.interface_catalog i set service_id=x->>'serviceId',module=x->>'module',name=x->>'name',description=x->>'description',method=x->>'method',path=x->>'path',action=x->>'action',scope=x->>'scope',request_schema=x->'requestSchema',response_mapping=x->'responseMapping',status='active',pending='{}',pending_status='',updated=now() from (select $1::jsonb x)t where i.id=x->>'id'",
      args=candidate,
    ))
  } else if pending {
    ignore(db("update bridge.interface_catalog set pending_status=$1::jsonb->>'status',reviewer=case when $1::jsonb->>'action'='review' then $1::jsonb->>'who' else reviewer end,updated=now() where id=$1::jsonb->>'id'", args={ "id": id, "status": next, "action": action, "who": who }))
  } else {
    ignore(db("update bridge.interface_catalog set status=$1::jsonb->>'status',reviewer=case when $1::jsonb->>'action'='review' then $1::jsonb->>'who' else reviewer end,updated=now() where id=$1::jsonb->>'id'", args={ "id": id, "status": next, "action": action, "who": who }))
  }
  if next == "active" { sync_interface_definition(id, who) }
  event(who, id, "integration.interface." + action, details={ "status": next, "author": s(candidate, "author") })
  integration_catalog(a)
}

///|
fn agent_list(a : Json) -> Json raise {
  enterprise_admin(a)
  let rows = arr(db("select coalesce(jsonb_agg(to_jsonb(a) order by role,id),'[]') from bridge.agent_registry a"))
  Json::array(rows.map(agent => {
    let capability = get(agent, "report_capability")
    ({
      "id": s(agent, "id"),
      "name": s(agent, "name"),
      "role": s(agent, "role"),
      "providerId": s(agent, "provider_id"),
      "model": s(agent, "model"),
      "scopes": get(agent, "scopes"),
      "status": s(agent, "status"),
      "updated": s(agent, "updated"),
      "version": n(agent, "version"),
      "reportCapability": if capability is Object(_) { capability } else { { "enabled": false } },
      "report_capability": capability,
      "category": s(agent, "category"),
      "subcategory": s(agent, "subcategory"),
      "lifecycle": s(agent, "lifecycle"),
      "definition": get(agent, "definition"),
      "owner": s(agent, "owner"),
      "sourceRunId": s(agent, "source_run"),
      "approvedBy": s(agent, "approved_by"),
      "approvedAt": get(agent, "approved_at"),
    } : Json)
  }))
}

///|
fn save_agent(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id", "name", "role", "providerId", "model", "scopes", "status", "reportCapability", "category", "subcategory", "lifecycle"])
  ignore(required(b, "name", limit=100))
  ignore(required(b, "role", limit=60))
  check(["active", "disabled"].contains(s(b, "status")), 422, "INVALID_STATUS")
  check(strings(get(b, "scopes")).length() <= 200, 422, "AGENT_SCOPE_LIMIT")
  check(s(b, "category").length() <= 80 && s(b, "subcategory").length() <= 80, 422, "AGENT_CATEGORY_INVALID")
  check(s(b, "lifecycle").is_empty() || ["temporary", "pending", "published", "disabled", "retired"].contains(s(b, "lifecycle")), 422, "AGENT_LIFECYCLE_INVALID")
  let id = if s(b, "id").is_empty() { "agent-" + uuid() } else { s(b, "id") }
  let existing = if s(b, "id").is_empty() {
    @json.null
  } else {
    db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id'", args={ "id": id })
  }
  let scopeChanged = existing != @json.null && get(existing, "scopes").stringify() != get(b, "scopes").stringify()
  if scopeChanged { need(a, "publish") }
  let lifecycle = if s(b, "lifecycle").is_empty() {
    if existing != @json.null { s(existing, "lifecycle") } else { "published" }
  } else {
    s(b, "lifecycle")
  }
  let lifecycleChanged = existing != @json.null && lifecycle != s(existing, "lifecycle")
  if lifecycleChanged { need(a, "publish") }
  let category = if s(b, "category").is_empty() && existing != @json.null { s(existing, "category") } else { s(b, "category") }
  let subcategory = if s(b, "subcategory").is_empty() && existing != @json.null { s(existing, "subcategory") } else { s(b, "subcategory") }
  let capability = if get(b, "reportCapability") == @json.null {
    if existing != @json.null {
      get(existing, "report_capability")
    } else {
      { "enabled": false }
    }
  } else {
    report_validate_agent_capability(get(b, "reportCapability"))
  }
  ignore(db(
    "insert into bridge.agent_registry as ar(id,name,role,provider_id,model,scopes,status,report_capability,category,subcategory,lifecycle,version) select $1::jsonb->>'id',$1::jsonb->>'name',$1::jsonb->>'role',$1::jsonb->>'providerId',$1::jsonb->>'model',array(select jsonb_array_elements_text($1::jsonb->'scopes')),$1::jsonb->>'status',$1::jsonb->'reportCapability',$1::jsonb->>'category',$1::jsonb->>'subcategory',$1::jsonb->>'lifecycle',1 from (select $1::jsonb x)t on conflict(id) do update set name=excluded.name,role=excluded.role,provider_id=excluded.provider_id,model=excluded.model,scopes=excluded.scopes,status=excluded.status,report_capability=excluded.report_capability,category=excluded.category,subcategory=excluded.subcategory,lifecycle=excluded.lifecycle,version=ar.version+1,updated=now()",
    args=join(b, { "id": id, "reportCapability": capability, "category": category, "subcategory": subcategory, "lifecycle": lifecycle }),
  ))
  if scopeChanged || lifecycleChanged {
    ignore(db("insert into bridge.agent_approval_records(agent_id,version,action,actor,evidence) select $1::jsonb->>'id',($1::jsonb->>'version')::int,$1::jsonb->>'action',$1::jsonb->>'actor',jsonb_build_object('reason',$1::jsonb->>'reason')", args={ "id": id, "version": n(existing, "version") + 1, "action": if lifecycle == "retired" { "retired" } else { "approved" }, "actor": s(a, "subject"), "reason": if scopeChanged { "capability scope updated" } else { "lifecycle updated" } }))
  }
  event(s(a, "subject"), id, "agent.save", details={
    "role": s(b, "role"),
    "category": category,
    "lifecycle": lifecycle,
    "reportEnabled": flag(capability, "enabled"),
  })
  agent_list(a)
}

///|
fn delete_agent(a : Json, b : Json) -> Json raise {
  enterprise_admin(a)
  exact(b, ["id"])
  let id = required(b, "id")
  check(db("select to_jsonb(not exists(select 1 from bridge.role_agent_grants where agent_id=$1::jsonb->>'id') and not exists(select 1 from bridge.orchestration_steps where agent_id=$1::jsonb->>'id'))", args={ "id": id }) == Json::boolean(true), 409, "AGENT_IN_USE")
  ignore(db("delete from bridge.agent_registry where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "agent.delete")
  agent_list(a)
}

///|
fn validate_interface_input(schema : Json, input : Json) -> Unit raise {
  validate_value(schema, input, "input", 0)
}

///|
fn validate_value(schema : Json, value : Json, path : String, depth : Int32) -> Unit raise {
  check(depth <= 12, 422, "SCHEMA_DEPTH_LIMIT")
  let wrapper : Json = { "value": value }
  let valid = match s(schema, "type") {
    "object" => value is Object(_)
    "array" => value is Array(_)
    "string" => value is String(_)
    "integer" => value is Number(_) && value == @json.to_json(n(wrapper, "value"))
    "number" => value is Number(_)
    "boolean" => value is True || value is False
    "" => true
    _ => false
  }
  check(valid, 422, "INPUT_TYPE_" + path)
  let allowed = arr(get(schema, "enum"))
  check(allowed.is_empty() || allowed.contains(value), 422, "INPUT_ENUM_" + path)
  if value is String(_) {
    let size = str(value).length()
    check(size >= n(schema, "minLength") && (n(schema, "maxLength") == 0 || size <= n(schema, "maxLength")), 422, "INPUT_LENGTH_" + path)
  }
  if value is Number(_) {
    let actual = match value { Number(x, ..) => x
      _ => 0.0 }
    let minimum = match get(schema, "minimum") { Number(x, ..) => x
      _ => actual }
    let maximum = match get(schema, "maximum") { Number(x, ..) => x
      _ => actual }
    check(actual >= minimum && actual <= maximum, 422, "INPUT_RANGE_" + path)
  }
  if value is Array(_) {
    let items = arr(value)
    check(items.length() >= n(schema, "minItems") && (n(schema, "maxItems") == 0 || items.length() <= n(schema, "maxItems")), 422, "INPUT_ITEMS_" + path)
    if get(schema, "items") is Object(_) {
      for i in 0..<items.length() {
        validate_value(get(schema, "items"), items[i], path + "." + i.to_string(), depth + 1)
      }
    }
  }
  if value is Object(_) {
    let properties = get(schema, "properties")
    check(properties is Object(_), 422, "SCHEMA_PROPERTIES_" + path)
    for key in strings(get(schema, "required")) {
      let item = get(value, key)
      check(item != @json.null && (!(item is String(_)) || !str(item).trim().is_empty()), 422, "INPUT_REQUIRED_" + path + "." + key)
    }
    for key, item in obj(value) {
      check(obj(properties).contains(key), 422, "INPUT_UNEXPECTED_" + path + "." + key)
      validate_value(get(properties, key), item, path + "." + key, depth + 1)
    }
  }
}

///|
fn rendered_path(path : String, input : Json) -> String {
  let mut output = path
  for key, value in obj(input) {
    let raw = if str(value).is_empty() { value.stringify() } else { str(value) }
    output = output.replace_all(old="{" + key + "}", new=@percent.encode(raw))
  }
  output
}

///|
fn transport_request(path : String, httpMethod : String, input : Json) -> (String, Json) raise {
  let rendered = rendered_path(path, input)
  check(!rendered.contains("{") && !rendered.contains("}"), 422, "INPUT_PATH_PARAMETER")
  let query : Array[String] = []
  let body : Map[String, Json] = Map([])
  for key, value in obj(input) {
    if path.contains("{" + key + "}") { continue }
    let raw = if str(value).is_empty() { value.stringify() } else { str(value) }
    if httpMethod == "GET" {
      query.push(@percent.encode(key) + "=" + @percent.encode(raw))
    } else {
      body[key] = value
    }
  }
  let suffix = if query.is_empty() { "" } else { "?" + query.join("&") }
  (rendered + suffix, Json::object(body))
}

///|
fn project_interface_output(output : Json, mapping : Json) -> Json {
  let fields = strings(get(mapping, "fields"))
  if fields.is_empty() { return output }
  if output is Array(_) {
    return Json::array(arr(output).map(item => select_fields(item, fields)))
  }
  if get(output, "items") is Array(_) {
    return join(output, { "items": Json::array(arr(get(output, "items")).map(item => select_fields(item, fields))) })
  }
  select_fields(output, fields)
}

///|
async fn invoke_registered(a : Json, interfaceId : String, input : Json, agentId~ : String = "") -> Json {
  let row = db(
    "select to_jsonb(i)||jsonb_build_object('base_url',s.base_url,'auth_type',s.auth_type,'credential',case when s.credential_encrypted is null then '' else public.pgp_sym_decrypt(s.credential_encrypted,$1::jsonb->>'key') end) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active'",
    args={ "id": interfaceId, "key": model_config_key() },
  )
  check(row != @json.null, 404, "INTERFACE_NOT_FOUND")
  if agentId.is_empty() {
    need(a, s(row, "scope"))
  } else {
    check(agent_execution_allowed(a, agentId, interfaceId), 403, "AGENT_OR_INTERFACE_DENIED")
  }
  check(s(row, "action") == "read", 422, "WRITE_PREVIEW_REQUIRED")
  validate_interface_input(get(row, "request_schema"), input)
  if local_demo() && s(row, "service_id") == "demo-erp" {
    let delegation = issue_delegation(a, s(row, "service_id"), [s(row, "scope")], capabilityAgentId=agentId, capabilityInterfaceId=interfaceId)
    let claims = introspect_delegation(s(delegation, "accessToken"), s(row, "service_id"))
    check(s(claims, "sub") == s(a, "subject") && s(claims, "binding") == s(a, "id"), 403, "DELEGATION_IDENTITY_MISMATCH")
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
  if s(get(row, "response_mapping"), "transport") == "genero-soap" {
    return invoke_genero_soap(a, row, input)
  }
  let (path, transportBody) = transport_request(s(row, "path"), s(row, "method"), input)
  let url = s(row, "base_url") + path
  let token = service_access_token(row)
  let output = business_request_json(a, s(row, "service_id"), s(row, "scope"), s(row, "method"), url, token, transportBody, agentId=agentId, interfaceId=interfaceId)
  let departmentField = s(get(row, "response_mapping"), "departmentField")
  if !departmentField.is_empty() {
    let items = if get(output, "items") is Array(_) { arr(get(output, "items")) } else { arr(output) }
    for item in items { check(str(json_path(item, departmentField)) == s(a, "department"), 502, "RESPONSE_SCOPE_MISMATCH") }
  }
  project_interface_output(output, get(row, "response_mapping"))
}

///|
fn invoke_interface(req : @http.RequestHeader, input : Json) -> Json raise {
  exact(input, ["interfaceId", "input"])
  transaction(() => {
    let a = authenticate(req)
    once(a, api_path(req), header(req, "Idempotency-Key"), input, () => {
      console_only(a)
      let id = required(input, "interfaceId")
      let row = db("select to_jsonb(i) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active'", args={ "id": id })
      check(row != @json.null, 404, "INTERFACE_NOT_FOUND")
      need(a, s(row, "scope"))
      validate_interface_input(get(row, "request_schema"), get(input, "input"))
      if s(row, "action") == "write" {
        let operation = create_generic_write_operation(a, id, get(input, "input"))
        return join(public_resource(operation), {
          "state": "PREVIEW_REQUIRED",
          "status": "PREVIEW_REQUIRED",
          "interfaceId": id,
          "input": get(input, "input"),
          "executed": false,
          "operationId": s(operation, "id"),
          "operationState": s(operation, "state"),
        })
      }
      let job = create_resource(
        a,
        definition(id, department=s(a, "department")),
        "runs",
        "QUEUED",
        id,
        { "input": get(input, "input") },
        scope=s(row, "scope"),
      )
      event(s(a, "subject"), s(job, "id"), "integration.interface.queued", details={ "interfaceId": id })
      join(public_resource(job), { "runId": s(job, "id"), "executed": false })
    })
  })
}

///|
async fn orchestration_plan(a : Json, goal : String, exclude~ : Array[String] = [], hint~ : String = "") -> Json {
  let interfaces = arr(db("select coalesce(jsonb_agg(to_jsonb(i) order by i.id),'[]') from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.status='active' and s.status='active'"))
  let agents = if system_admin(a) {
    arr(db("select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]') from bridge.agent_registry a where status='active' and lifecycle='published'"))
  } else {
    assistant_accessible_agents(a)
  }
  let allowedInterfaces = if system_admin(a) {
    interfaces.filter(row => allowed(a, s(row, "scope")) && !exclude.contains(s(row, "id")))
  } else {
    interfaces.filter(row => !exclude.contains(s(row, "id")) && agents.iter().any(agent => agent_definition_steps(agent).iter().any(step => s(step, "interfaceId") == s(row, "id")) && strings(get(agent, "scopes")).contains(s(row, "scope"))))
  }
  if !system_admin(a) {
    return permanent_agent_plan(a, goal, agents, allowedInterfaces)
  }
  let semantic_plan = semantic_interface_plan(goal, allowedInterfaces, agents)
  if flag(semantic_plan, "handled") {
    return get(semantic_plan, "plan")
  }
  let applications = if system_admin(a) {
    let rows = arr(db("select coalesce(jsonb_agg(to_jsonb(a)),'[]') from bridge.orchestration_apps a where department=$1::jsonb->>'department' and status='active'", args={ "department": s(a, "department") }))
    rows.filter(app => strings(get(app, "permission_scopes")).filter(scope => !allowed(a, scope)).is_empty())
  } else {
    agents.map(agent => agent_application_view(agent))
  }
  let config = try { model_runtime_config() } catch { _ => @json.null }
  if flag(config, "enabled") && allowed(a, "model") {
    try {
      let response = post_model(a, config, {
        "model": s(config, "defaultModel"), "temperature": 0, "max_tokens": 1800,
        "messages": [
          { "role": "system", "content": "你是权限受限的多Agent任务编排器。只输出JSON对象{steps:[{interfaceId,agentId,input}]}，最多8步。只能使用输入中的接口和Agent，input必须满足requestSchema。可优先参考applications中的服务级步骤，但仍需按当前目标生成合法参数。只读任务选择read接口；write只能生成预检步骤，不得声称已执行。不得输出额外文本。" },
          { "role": "user", "content": ({ "goal": goal, "previousError": hint, "interfaces": allowedInterfaces, "agents": agents, "applications": applications } : Json).stringify() },
        ],
      }, kind="orchestration")
      let plan = @json.parse(s(get(arr(get(response, "choices"))[0], "message"), "content"), reject_duplicate_keys=true)
      if !arr(get(plan, "steps")).is_empty() {
        validate_orchestration_steps(a, arr(get(plan, "steps")))
        return join(plan, {
          "plannerMode": "model",
          "explanation": Json::array([Json::string("MODEL_PLAN")]),
        })
      }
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
            if key.to_lower().contains("month") {
              let month = normalized_month(goal)
              if !month.is_empty() { values[key] = @json.to_json(month) }
              else if local_demo() { values[key] = "2026-11" }
            }
            else if key.to_lower().contains("customer") {
              let target = find_target(goal, { "subject": "customerId" })
              if !target.is_empty() { values[key] = @json.to_json(target) }
            }
            else if key.to_lower().contains("supplier") {
              let target = find_target(goal, { "subject": "supplierId" })
              if !target.is_empty() { values[key] = @json.to_json(target) }
            }
          }
          Json::object(values)
        } else { {} }
        steps.push({ "interfaceId": s(row, "id"), "agentId": s(agent[0], "id"), "input": input })
      }
    }
    if steps.length() >= 8 { break }
  }
  {
    "steps": Json::array(steps),
    "plannerMode": "rules",
    "issue": if steps.is_empty() { "NO_MATCHING_INTERFACE" } else { "" },
    "explanation": Json::array([Json::string("LEGACY_KEYWORD_FALLBACK")]),
    "summary": if steps.is_empty() {
      "当前权限内没有语义匹配或关键词匹配的只读接口。"
    } else {
      "按接口名称与描述关键词匹配生成 " + steps.length().to_string() + " 个顺序步骤。"
    },
  }
}

///|
fn orchestration_runs(a : Json) -> Json raise {
  console_only(a)
  let runs = arr(db("select coalesce(jsonb_agg(to_jsonb(r) order by created desc),'[]') from (select * from bridge.orchestration_runs where binding=($1::jsonb->>'binding')::uuid order by created desc limit 50)r", args={ "binding": s(a, "id") }))
  let agents = arr(db("select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]') from bridge.agent_registry a"))
  Json::array(runs.map(run => {
    let steps = arr(db("select coalesce(jsonb_agg(to_jsonb(s) order by seq),'[]') from bridge.orchestration_steps s where run_id=($1::jsonb->>'id')::uuid", args={ "id": s(run, "id") }))
    join(run, {
      "steps": Json::array(steps),
      "agentGraph": agent_graph_view(run, steps, agents),
    })
  }))
}

///|
fn validate_orchestration_steps(a : Json, steps : Array[Json], earlier~ : Array[String] = []) -> Unit raise {
  check(!steps.is_empty() && steps.length() <= 8, 422, "ORCHESTRATION_NO_MATCH")
  let allowed_keys = ["interfaceId", "agentId", "input", "dependsOn", "bindings"]
  for step in steps {
    for key, _ in obj(step) {
      check(allowed_keys.contains(key), 422, "ORCHESTRATION_INVALID_STEP")
    }
    let interfaceId = required(step, "interfaceId")
    let agentId = required(step, "agentId")
    check(!earlier.contains(interfaceId), 422, "ORCHESTRATION_INVALID_STEP")
    check(
      get(step, "dependsOn") == @json.null || get(step, "dependsOn") is Json::Array(_),
      422,
      "ORCHESTRATION_INVALID_STEP",
    )
    let depends = strings(get(step, "dependsOn"))
    check(depends.length() <= 8, 422, "ORCHESTRATION_INVALID_STEP")
    for dependency in depends {
      check(
        dependency != interfaceId && earlier.contains(dependency),
        422,
        "ORCHESTRATION_INVALID_STEP",
      )
    }
    let interface = db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id' and status='active'", args={ "id": interfaceId })
    let agent = db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id' and status='active'", args={ "id": agentId })
    check(interface != @json.null && agent != @json.null, 422, "ORCHESTRATION_INVALID_STEP")
    check(agent_execution_allowed(a, agentId, interfaceId), 403, "AGENT_OR_INTERFACE_DENIED")
    check(strings(get(agent, "scopes")).contains(s(interface, "scope")), 403, "AGENT_OR_INTERFACE_DENIED")
    validate_orchestration_step_contract(
      get(interface, "request_schema"),
      get(step, "input"),
      get(step, "bindings"),
      earlier,
    )
    earlier.push(interfaceId)
  }
}

///|
fn queue_orchestration(req : @http.RequestHeader, input : Json) -> Json raise {
  exact(input, ["goal", "conversationId"])
  transaction(() => {
    let a = authenticate(req)
    once(a, api_path(req), header(req, "Idempotency-Key"), input, () => {
      console_only(a)
      let goal = required(input, "goal", limit=3000)
      let conversation = s(input, "conversationId")
      if !conversation.is_empty() { ignore(conversation_row(a, conversation)) }
      let job = create_resource(
        a,
        definition("orchestration.plan", department=s(a, "department")),
        "runs",
        "QUEUED",
        if conversation.is_empty() { "orchestration" } else { conversation },
        { "input": { "goal": goal, "conversationId": conversation } },
        scope=planning_scope(a),
      )
      join(public_resource(job), { "planningRunId": s(job, "id") })
    })
  })
}

///|
fn create_orchestration_from_plan(
  a : Json,
  goal : String,
  conversation : String,
  steps : Array[Json],
  explanation~ : Array[Json] = [],
  summary~ : String = "",
  agent_calls~ : Json = @json.null,
) -> Json raise {
  transaction(() => {
    validate_orchestration_steps(a, steps)
    let agents = arr(db("select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]') from bridge.agent_registry a"))
    let graph = compile_agent_graph(steps, agents, agent_calls~)
    if !conversation.is_empty() { ignore(conversation_row(a, conversation)) }
    let run = db(
      "insert into bridge.orchestration_runs(binding,department,goal,state,conversation_id,agent_graph) select ($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->>'goal','QUEUED',nullif($1::jsonb->>'conversation','')::uuid,$1::jsonb->'agentGraph' returning jsonb_build_object('id',id,'state',state)",
      args={ "binding": s(a, "id"), "department": s(a, "department"), "goal": goal, "conversation": conversation, "agentGraph": graph },
    )
    let runId = s(run, "id")
    for i in 0..<steps.length() {
      let step = steps[i]
      let interfaceId = s(step, "interfaceId")
      let version = n(definition(interfaceId, department=s(a, "department")), "version")
      let depends_on : Json = if get(step, "dependsOn") is Json::Array(_) {
        get(step, "dependsOn")
      } else {
        Json::array([])
      }
      let bindings : Json = if get(step, "bindings") is Json::Object(_) {
        get(step, "bindings")
      } else {
        Json::empty_object()
      }
      let checkpoint : Json = {
        "definitionVersion": @json.to_json(version),
        "dependsOn": depends_on,
        "bindings": bindings,
      }
      ignore(db(
        "insert into bridge.orchestration_steps(run_id,seq,agent_id,interface_id,input,state,checkpoint) select ($1::jsonb->>'run')::uuid,($1::jsonb->>'seq')::int,$1::jsonb->>'agent',$1::jsonb->>'interface',$1::jsonb->'input','PENDING',$1::jsonb->'checkpoint' from (select $1::jsonb x)t",
        args={ "run": runId, "seq": i, "agent": s(step, "agentId"), "interface": interfaceId, "input": get(step, "input"), "checkpoint": checkpoint },
      ))
    }
    let execution = create_resource(
      a,
      definition("orchestration.run", department=s(a, "department")),
      "runs",
      "QUEUED",
      runId,
      { "input": { "orchestrationId": runId } },
      scope=planning_scope(a),
    )
    ignore(db("update bridge.orchestration_runs set execution_id=($1::jsonb->>'execution')::uuid where id=($1::jsonb->>'run')::uuid", args={ "execution": s(execution, "id"), "run": runId }))
    event(s(a, "subject"), runId, "orchestration.queued", details={ "steps": steps.length(), "executionId": s(execution, "id") })
    let mut result : Json = {
      "status": "COMPLETED",
      "runId": runId,
      "orchestrationId": runId,
      "executionRunId": s(execution, "id"),
      "state": "QUEUED",
      "answer": "任务已排队，执行期间会逐步保存结果。",
      "explanation": Json::array(explanation),
      "summary": summary,
      "agentGraph": graph,
    }
    if !conversation.is_empty() {
      ignore(append_assistant_message(conversation, "assistant", s(result, "answer"), { "orchestrationId": runId, "state": "QUEUED", "plannerMode": "orchestrator" }))
      result = join(result, { "messages": conversation_messages(a, conversation) })
    }
    result
  })
}

///|
async fn execute_orchestration_plan_job(r : Json) -> Json {
  let a = authorized(r)
  let input = get(get(r, "data"), "input")
  let goal = s(input, "goal")
  let conversation = s(input, "conversationId")
  let plan = orchestration_plan(a, goal)
  let steps = arr(get(plan, "steps"))
  let explanation = arr(get(plan, "explanation"))
  let summary = s(plan, "summary")
  if steps.is_empty() {
    let dynamicTool = if allowed(a, "model") {
      let proposed = try { propose_dynamic_tool(a, goal) } catch { _ => @json.null }
      if proposed == @json.null {
        @json.null
      } else {
        transaction(() => queue_dynamic_tool(a, get(proposed, "code"), get(proposed, "input")))
      }
    } else {
      @json.null
    }
    let answer = if dynamicTool != @json.null {
      "现有工具无法直接完成该任务，已生成临时代码工具并进入只读沙箱验证；验证通过后可在动态工具池中查看和调用。"
    } else if summary.is_empty() {
      "当前员工与 Agent 的权限交集内没有匹配该任务的接口能力，请联系部门负责人或系统管理员配置。"
    } else {
      summary
    }
    let state = if dynamicTool != @json.null { "TOOL_SANDBOX_QUEUED" } else { "NEEDS_INPUT" }
    if !conversation.is_empty() {
      ignore(conversation_row(a, conversation))
      ignore(append_assistant_message(conversation, "assistant", answer, { "state": state, "plannerMode": "orchestrator", "dynamicTool": dynamicTool }))
    }
    return {
      "status": "COMPLETED",
      "state": state,
      "answer": answer,
      "dynamicTool": dynamicTool,
      "messages": if conversation.is_empty() { [] } else { conversation_messages(a, conversation) },
      "explanation": Json::array(explanation),
      "summary": summary,

    }
  }
  create_orchestration_from_plan(
    a,
    goal,
    conversation,
    steps,
    explanation~,
    summary~,
    agent_calls=get(plan, "agentCalls"),
  )
}

///|
fn orchestration_error_text(reason : String) -> String {
  match reason {
    "INTERFACE_ADAPTER_REQUIRED" => "该 T100 接口需要 Genero SOAP 适配器和已验证的服务地址，当前未执行调用。请管理员完成适配器配置后再试"
    "INTERFACE_HTTP_STATUS" => "上游接口返回了异常 HTTP 状态，请管理员核对接口地址、协议和授权配置"
    "RESPONSE_SCOPE_MISMATCH" => "接口返回数据未通过部门隔离校验，已停止展示"
    "DEPENDENCY_FAILED" => "前置步骤未成功，后续依赖步骤已停止"
    "UNRESOLVED_PARAMETER" => "步骤输入未能从上游输出解析，请检查接口语义与绑定配置"
    "BINDING_CONFLICT" => "步骤绑定字段与静态输入冲突"
    "TARGET_BUSY" => "该业务对象有待核对或正在提交的写入，请先处理原申请"
    "INTERFACE_CHANGED" => "接口或服务配置已变化，请重新发起"
    "INTERFACE_UNAVAILABLE" => "接口或服务已停用，无法生成变更申请"
    "UNSUPPORTED_WRITE" => "该接口不支持写入变更申请"
    _ => reason
  }
}

fn replace_orchestration_steps(a : Json, runId : String, steps : Array[Json], earlier~ : Array[String] = []) -> Array[Json] raise {
  let firstSeq = n(transaction(() => {
    validate_orchestration_steps(a, steps, earlier~)
    ignore(db("delete from bridge.orchestration_steps where run_id=($1::jsonb->>'run')::uuid and state not in ('SUCCEEDED','PREVIEW_REQUIRED')", args={ "run": runId }))
    let firstSeq = n(db("select jsonb_build_object('seq',coalesce(max(seq)+1,0)) from bridge.orchestration_steps where run_id=($1::jsonb->>'run')::uuid", args={ "run": runId }), "seq")
    let agents = arr(db("select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]') from bridge.agent_registry a"))
    for i in 0..<steps.length() {
      let step = steps[i]
      let interfaceId = s(step, "interfaceId")
      let version = n(definition(interfaceId, department=s(a, "department")), "version")
      let checkpoint : Json = {
        "definitionVersion": version,
        "dependsOn": if get(step, "dependsOn") is Json::Array(_) { get(step, "dependsOn") } else { [] },
        "bindings": if get(step, "bindings") is Json::Object(_) { get(step, "bindings") } else { {} },
      }
      ignore(db(
        "insert into bridge.orchestration_steps(run_id,seq,agent_id,interface_id,input,state,checkpoint) select ($1::jsonb->>'run')::uuid,($1::jsonb->>'seq')::int,$1::jsonb->>'agent',$1::jsonb->>'interface',$1::jsonb->'input','PENDING',$1::jsonb->'checkpoint' from (select $1::jsonb x)t",
        args={ "run": runId, "seq": firstSeq + i, "agent": s(step, "agentId"), "interface": interfaceId, "input": get(step, "input"), "checkpoint": checkpoint },
      ))
    }
    let allSteps = arr(db("select coalesce(jsonb_agg(to_jsonb(s) order by seq),'[]') from bridge.orchestration_steps s where run_id=($1::jsonb->>'run')::uuid", args={ "run": runId }))
    let graph = compile_agent_graph(allSteps.map(step => {
      ({ "interfaceId": s(step, "interface_id"), "agentId": s(step, "agent_id"), "input": get(step, "input"), "dependsOn": get(get(step, "checkpoint"), "dependsOn"), "bindings": get(get(step, "checkpoint"), "bindings") } : Json)
    }), agents)
    ignore(db("update bridge.orchestration_runs set agent_graph=$1::jsonb->'graph' where id=($1::jsonb->>'run')::uuid", args={ "run": runId, "graph": graph }))
    event(s(a, "subject"), runId, "orchestration.replanned", details={ "steps": steps.length(), "firstSeq": firstSeq })
    { "seq": firstSeq }
  }), "seq")
  arr(db("select coalesce(jsonb_agg(to_jsonb(s) order by seq),'[]') from bridge.orchestration_steps s where run_id=($1::jsonb->>'run')::uuid and seq>=($1::jsonb->>'seq')::int", args={ "run": runId, "seq": firstSeq }))
}

async fn execute_orchestration(r : Json) -> Json {
  let startedAt = @env.now()
  let runId = s(get(get(r, "data"), "input"), "orchestrationId")
  let run = db("select to_jsonb(o) from bridge.orchestration_runs o where id=($1::jsonb->>'id')::uuid", args={ "id": runId })
  check(run != @json.null && s(run, "binding") == s(r, "binding"), 404, "ORCHESTRATION_NOT_FOUND")
  ignore(db("update bridge.orchestration_runs set state='RUNNING',updated=now() where id=($1::jsonb->>'id')::uuid and state in ('QUEUED','RUNNING')", args={ "id": runId }))
  let steps = arr(db("select coalesce(jsonb_agg(to_jsonb(s) order by seq),'[]') from bridge.orchestration_steps s where run_id=($1::jsonb->>'id')::uuid", args={ "id": runId }))
  let mut executionSteps = steps
  let mut revisions = 0
  let mut replanning = true
  let failedInterfaceIds : Array[String] = []
  let mut failedAgentId = ""
  let shared = obj(get(run, "shared_state")).copy()
  let completed_interface_ids : Array[String] = []
  for step in steps {
    if ["SUCCEEDED", "PREVIEW_REQUIRED"].contains(s(step, "state")) {
      completed_interface_ids.push(s(step, "interface_id"))
    }
  }
  let mut completed = steps.filter(step => ["SUCCEEDED", "PREVIEW_REQUIRED"].contains(s(step, "state"))).length()
  let mut previews = steps.filter(step => s(step, "state") == "PREVIEW_REQUIRED").length()
  let mut failed = ""
  while replanning {
    replanning = false
  for step in executionSteps {
    if ["SUCCEEDED", "PREVIEW_REQUIRED"].contains(s(step, "state")) { continue }
    let interfaceId = s(step, "interface_id")
    let stepKey = n(step, "seq").to_string() + ":" + interfaceId
    ignore(db("update bridge.orchestration_steps set state='RUNNING',started_at=coalesce(started_at,now()),updated=now() where id=($1::jsonb->>'id')::int and state='PENDING'", args={ "id": n(step, "id") }))
    let output = try {
      let a = actor("id", s(r, "binding"))
      check(n(a, "epoch") == n(r, "epoch") && s(a, "department") == s(r, "department"), 409, "AUTH_OR_EXPIRY_CHANGED")
      let agent = db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id' and status='active'", args={ "id": s(step, "agent_id") })
      let interface = db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id' and status='active'", args={ "id": interfaceId })
      check(agent != @json.null && interface != @json.null, 422, "AGENT_OR_INTERFACE_DENIED")
      check(agent_execution_allowed(a, s(step, "agent_id"), interfaceId), 403, "AGENT_OR_INTERFACE_DENIED")
      check(strings(get(agent, "scopes")).contains(s(interface, "scope")), 403, "AGENT_OR_INTERFACE_DENIED")
      let budget = agent_budget(agent)
      check(@env.now() <= startedAt + n(budget, "timeoutSeconds").to_uint64() * 1000UL, 429, "AGENT_TIMEOUT")
      let checkpoint = get(step, "checkpoint")
      check(
        n(definition(interfaceId, department=s(r, "department")), "version") ==
        n(checkpoint, "definitionVersion"),
        409,
        "VERSION_CHANGED",
      )
      for dependency in strings(get(checkpoint, "dependsOn")) {
        check(completed_interface_ids.contains(dependency), 409, "DEPENDENCY_FAILED")
      }
      let resolved_input = resolve_orchestration_step_input(get(step, "input"), checkpoint, Json::object(shared))
      validate_interface_input(get(interface, "request_schema"), resolved_input)
      if s(interface, "action") == "write" {
        let operation = create_generic_write_operation(
          a,
          interfaceId,
          resolved_input,
          parent=s(r, "id"),
          originRun=s(r, "id"),
          originSeq=n(step, "seq"),
        )
        ({
          "state": "PREVIEW_REQUIRED",
          "executed": false,
          "input": resolved_input,
          "operationId": s(operation, "id"),
          "operationState": s(operation, "state"),
          "digest": s(operation, "digest"),
          "expires": get(operation, "expires"),
        } : Json)
      } else {
        invoke_agent_paged(a, s(step, "agent_id"), interfaceId, resolved_input, budget)
      }
    } catch {
      Reject(_, reason) => { "failed": reason }
      _ => { "failed": "INTERFACE_EXECUTION_FAILED" }
    }
    if s(output, "failed") != "" {
      failed = s(output, "failed")
      if !failedInterfaceIds.contains(interfaceId) { failedInterfaceIds.push(interfaceId) }
      failedAgentId = s(step, "agent_id")
      ignore(db("update bridge.orchestration_steps set state='FAILED',error=$1::jsonb->>'error',finished_at=now(),updated=now() where id=($1::jsonb->>'id')::int", args={ "id": n(step, "id"), "error": failed }))
      break
    }
    let state = if s(output, "state") == "PREVIEW_REQUIRED" { "PREVIEW_REQUIRED" } else { "SUCCEEDED" }
    shared[stepKey] = output
    ignore(transaction(() => {
      ignore(db("update bridge.orchestration_steps set state=$1::jsonb->>'state',output=$1::jsonb->'output',checkpoint=checkpoint||jsonb_build_object('stepKey',$1::jsonb->>'stepKey','completed',true),finished_at=now(),updated=now() where id=($1::jsonb->>'id')::int", args={ "id": n(step, "id"), "state": state, "output": output, "stepKey": stepKey }))
      ignore(db("update bridge.orchestration_runs set shared_state=$1::jsonb->'shared',updated=now() where id=($1::jsonb->>'run')::uuid", args={ "shared": Json::object(shared), "run": runId }))
      @json.null
    }))
    completed_interface_ids.push(interfaceId)
    completed += 1
    if state == "PREVIEW_REQUIRED" { previews += 1 }
  }
  if !failed.is_empty() {
    let a = actor("id", s(r, "binding"))
    let failedAgent = db("select to_jsonb(a) from bridge.agent_registry a where id=$1::jsonb->>'id'", args={ "id": failedAgentId })
    let maxReplans = n(agent_budget(failedAgent), "maxReplans")
    if system_admin(a) && revisions < maxReplans {
      let excluded = completed_interface_ids + failedInterfaceIds
      let nextPlan = orchestration_plan(a, s(run, "goal"), exclude=excluded, hint=failed)
      let replacements = arr(get(nextPlan, "steps"))
      if !replacements.is_empty() {
        executionSteps = try {
          replace_orchestration_steps(a, runId, replacements, earlier=completed_interface_ids)
        } catch {
          _ => []
        }
        if !executionSteps.is_empty() {
          revisions += 1
          shared["replanCount"] = @json.to_json(revisions)
          failed = ""
          replanning = true
        }
      }
    }
  }
  }
  let finalSteps = arr(db("select coalesce(jsonb_agg(to_jsonb(s) order by seq),'[]') from bridge.orchestration_steps s where run_id=($1::jsonb->>'run')::uuid", args={ "run": runId }))
  let agentIds : Array[String] = []
  for step in finalSteps {
    if !agentIds.contains(s(step, "agent_id")) { agentIds.push(s(step, "agent_id")) }
  }
  let resultAgents = arr(db("select coalesce(jsonb_agg(to_jsonb(a)),'[]') from bridge.agent_registry a where a.id in (select value from jsonb_array_elements_text($1::jsonb->'ids'))", args={ "ids": agentIds }))
  let business = agent_result_summary(resultAgents, Json::object(shared), s(run, "goal"), failed.is_empty())
  shared["businessMetrics"] = get(business, "metrics")
  shared["recordsRead"] = get(business, "recordsRead")
  shared["pagesRead"] = get(business, "pagesRead")
  let state = if failed.is_empty() && flag(business, "complete") { "COMPLETED" } else if completed > 0 { "PARTIAL" } else { "FAILED" }
  let answer = if failed.is_empty() {
    s(business, "answer") + (if revisions > 0 { "执行计划自动修订 " + revisions.to_string() + " 次。" } else { "" }) + (if previews > 0 { "其中 " + previews.to_string() + " 个跨系统写操作已生成独立变更申请，待独立审批后提交，未执行外部写入。" } else { "" })
  } else {
    "已完成 " + completed.to_string() + " 个步骤，后续步骤已停止：" + orchestration_error_text(failed) + "。已完成结果已保留。"
  }
  ignore(transaction(() => {
    ignore(db("update bridge.orchestration_runs set state=$1::jsonb->>'state',shared_state=$1::jsonb->'shared',answer=$1::jsonb->>'answer',updated=now() where id=($1::jsonb->>'run')::uuid", args={ "state": state, "shared": Json::object(shared), "answer": answer, "run": runId }))
    event("worker", runId, "orchestration.complete", details={ "state": state, "steps": completed, "previews": previews, "replans": revisions, "error": failed })
    let conversation = s(run, "conversation_id")
    if !conversation.is_empty() {
      ignore(append_assistant_message(conversation, "assistant", answer, { "orchestrationId": runId, "state": state, "sharedState": Json::object(shared), "plannerMode": "orchestrator", "orchestrationError": failed }))
    }
    @json.null
  }))
  { "status": state, "orchestrationId": runId, "sharedState": Json::object(shared), "answer": answer, "orchestrationError": failed }
}

///|
/// Generic write interfaces have no generic before-value contract, so their
/// preview records the exact interface snapshot and normalized input. The
/// operation is always created as a PREVIEWED draft and still goes through the
/// ordinary submit / independent approval / commit state machine.
fn interface_write_target(row : Json, input : Json) -> String {
  let semantic = get(get(row, "response_mapping"), "semantic")
  let target_field = s(semantic, "targetField")
  if !target_field.is_empty() {
    let value = s(input, target_field)
    if !value.trim().is_empty() && control_free(value) {
      return value[:200].to_owned()
    }
  }
  let schema = get(row, "request_schema")
  for key in strings(get(schema, "required")) {
    let value = s(input, key)
    if !value.trim().is_empty() && control_free(value) {
      return value[:200].to_owned()
    }
  }
  "interface:" + s(row, "id")
}

///|
fn interface_write_snapshot_matches(data : Json, row : Json) -> Bool {
  s(data, "interfaceId") == s(row, "id") &&
  s(data, "serviceId") == s(row, "service_id") &&
  s(data, "baseUrl") == s(row, "base_url") &&
  s(data, "authType") == s(row, "auth_type")
}

///|
/// A generic write has no automatic look-up contract. Only an explicit 2xx
/// response is treated as success; explicit client rejections are known not to
/// have executed; everything else stays UNKNOWN and is handed to a human
/// instead of replaying the request.
fn classify_interface_write_response(
  command : String,
  status : Int32,
  responseDigest : String,
) -> Json {
  if status >= 200 && status < 300 {
    {
      "outcome": "SUCCEEDED",
      "externalRef": command,
      "httpStatus": status,
      "responseDigest": responseDigest,
      "replayed": false,
    }
  } else if status >= 400 && status < 500 && status != 408 && status != 425 {
    {
      "outcome": "NOT_EXECUTED",
      "externalRef": command,
      "httpStatus": status,
      "replayed": false,
    }
  } else {
    { "outcome": "UNKNOWN", "httpStatus": status, "replayed": false }
  }
}

///|
fn generic_operation_busy(
  department : String,
  target : String,
  excludeId : String,
) -> Bool raise {
  db(
    "select to_jsonb(exists(select 1 from bridge.resources o where kind='operations' and coalesce(o.data->>'interfaceId','')<>'' and department=$1::jsonb->>'department' and target=$1::jsonb->>'target' and id<>nullif($1::jsonb->>'exclude','')::uuid and state in ('QUEUED','COMMITTING','UNKNOWN','MANUAL_REQUIRED')))",
    args={ "department": department, "target": target, "exclude": excludeId },
  ) == Json::boolean(true)
}

///|
fn create_generic_write_operation(
  a : Json,
  interfaceId : String,
  input : Json,
  parent~ : String = "",
  originRun~ : String = "",
  originSeq~ : Int32 = 0,
) -> Json raise {
  console_only(a)
  let row = db(
    "select to_jsonb(i)||jsonb_build_object('base_url',s.base_url,'auth_type',s.auth_type) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active'",
    args={ "id": interfaceId },
  )
  check(row != @json.null, 404, "INTERFACE_NOT_FOUND")
  check(s(row, "action") == "write", 422, "UNSUPPORTED_WRITE")
  let scope = s(row, "scope")
  need(a, scope)
  validate_interface_input(get(row, "request_schema"), input)
  if !originRun.is_empty() {
    let existing = db(
      "select to_jsonb(r) from bridge.resources r where kind='operations' and binding=($1::jsonb->>'binding')::uuid and capability=$1::jsonb->>'capability' and data->>'originRun'=$1::jsonb->>'originRun' and data->>'originSeq'=$1::jsonb->>'originSeq' order by created limit 1",
      args={
        "binding": s(a, "id"),
        "capability": interfaceId,
        "originRun": originRun,
        "originSeq": originSeq.to_string(),
      },
    )
    if existing != @json.null {
      return existing
    }
  }
  let cfg = settings()
  enforce_control(cfg, "dryrun", interfaceId)
  let d = definition(interfaceId, department=s(a, "department"))
  let target = interface_write_target(row, input)
  check(!generic_operation_busy(s(a, "department"), target, ""), 409, "TARGET_BUSY")
  let data : Json = {
    "input": input,
    "interfaceId": interfaceId,
    "serviceId": s(row, "service_id"),
    "baseUrl": s(row, "base_url"),
    "authType": s(row, "auth_type"),
    "method": s(row, "method"),
    "path": s(row, "path"),
    "policy": n(cfg, "revision"),
  }
  let data = if !originRun.is_empty() {
    join(data, { "originRun": originRun, "originSeq": originSeq })
  } else {
    data
  }
  let result : Json = {
    "risk": "R2",
    "interfaceId": interfaceId,
    "interfaceName": s(row, "name"),
    "method": s(row, "method"),
    "path": s(row, "path"),
    "input": input,
    "previewOnly": true,
  }
  let expires = str(db("select to_jsonb(now()+interval '10 minutes')"))
  let pseudo : Json = {
    "binding": s(a, "id"),
    "department": s(a, "department"),
    "owner_name": s(a, "subject"),
    "epoch": n(a, "epoch"),
    "version": n(d, "version"),
    "capability": interfaceId,
    "target": target,
    "expires": expires,
  }
  let digest = preview_digest(pseudo, data, result)
  create_resource(
    a,
    d,
    "operations",
    "PREVIEWED",
    target,
    data,
    scope=scope,
    result=result,
    digest=digest,
    parent=parent,
    expires=expires,
  )
}

///|
/// Executes one COMMITTING generic write interface exactly once. Any ambiguous
/// outcome is reported as UNKNOWN and never resent by a later observation.
async fn observe_interface_write(r : Json) -> Json {
  let data = get(r, "data")
  let command = s(r, "command")
  let interfaceId = s(data, "interfaceId")
  check(command != "" && !interfaceId.is_empty(), 409, "COMMAND_REQUIRED")
  if s(r, "state") != "COMMITTING" {
    return { "outcome": "UNKNOWN", "externalRef": command, "replayed": false }
  }
  let row = db(
    "select to_jsonb(i)||jsonb_build_object('base_url',s.base_url,'auth_type',s.auth_type,'credential',case when s.credential_encrypted is null then '' else public.pgp_sym_decrypt(s.credential_encrypted,$1::jsonb->>'key') end) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active'",
    args={ "id": interfaceId, "key": model_config_key() },
  )
  check(row != @json.null && s(row, "action") == "write", 409, "INTERFACE_UNAVAILABLE")
  check(interface_write_snapshot_matches(data, row), 409, "INTERFACE_CHANGED")
  let input = get(data, "input")
  validate_interface_input(get(row, "request_schema"), input)
  let (path, transportBody) = transport_request(s(row, "path"), s(row, "method"), input)
  let url = s(row, "base_url") + path
  let token = service_access_token(row)
  let response = try {
    outbound_guarded("service", url, async fn() {
      let proxy = outbound_proxy(OutboundService, url)
      let conn = if s(row, "auth_type") == "bearer" {
        @http.request_stream(@http.RequestMethod::Extension(s(row, "method")), url, headers={
          "Content-Type": "application/json",
          "Idempotency-Key": command,
          "Authorization": "Bearer " + token,
        }, proxy~)
      } else {
        @http.request_stream(@http.RequestMethod::Extension(s(row, "method")), url, headers={
          "Content-Type": "application/json",
          "Idempotency-Key": command,
        }, proxy~)
      }
      defer conn.close()
      if s(row, "method") != "GET" {
        conn.write(@utf8.encode(transportBody.stringify()))
      }
      let reply = conn.end_request()
      let buf = @buffer.Buffer()
      while conn.read() is Some(part) {
        check(
          buf.length() + part.length() <= 1048576,
          502,
          "INTERFACE_RESPONSE_LIMIT",
        )
        buf.write_bytesview(part)
      }
      (reply.code, @utf8.decode(buf.to_bytes()))
    })
  } catch {
    _ => (0, "")
  }
  let (status, body) = response
  if status == 0 {
    return { "outcome": "UNKNOWN", "externalRef": command, "replayed": false }
  }
  let digest = if status >= 200 && status < 300 {
    hash({ "status": status, "body": body })
  } else {
    ""
  }
  classify_interface_write_response(command, status, digest)
}

///|
fn fail_orchestration(r : Json, reason : String) -> Unit raise {
  if s(r, "capability") != "orchestration.run" { return }
  let runId = s(get(get(r, "data"), "input"), "orchestrationId")
  if runId.is_empty() { return }
  ignore(db("update bridge.orchestration_steps set state='FAILED',error=$1::jsonb->>'error',started_at=coalesce(started_at,now()),finished_at=now(),updated=now() where run_id=($1::jsonb->>'run')::uuid and seq=(select min(seq) from bridge.orchestration_steps where run_id=($1::jsonb->>'run')::uuid and state not in ('SUCCEEDED','PREVIEW_REQUIRED','FAILED'))", args={ "run": runId, "error": reason }))
  let run = db("update bridge.orchestration_runs as o set state='FAILED',answer=$1::jsonb->>'answer',updated=now() where id=($1::jsonb->>'run')::uuid returning to_jsonb(o)", args={ "run": runId, "answer": "任务已停止，已完成步骤保留。失败原因：" + reason })
  event("worker", runId, "orchestration.failed", details={ "error": reason })
  if run != @json.null && !s(run, "conversation_id").is_empty() {
    ignore(append_assistant_message(s(run, "conversation_id"), "assistant", s(run, "answer"), { "orchestrationId": runId, "state": "FAILED", "orchestrationError": reason, "plannerMode": "orchestrator" }))
  }
}
