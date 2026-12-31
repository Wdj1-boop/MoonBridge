///|
fn publish_agent(a : Json, input : Json) -> Json raise {
  enterprise_admin(a)
  need(a, "publish")
  exact(input, ["sourceRunId", "name", "description", "category", "subcategory", "serviceId", "steps", "inputSchema", "outputContract", "dataScope", "riskLevel", "budget"])
  let sourceRunId = required(input, "sourceRunId")
  let run = db("select to_jsonb(o) from bridge.orchestration_runs o where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid", args={ "id": sourceRunId, "binding": s(a, "id") })
  check(run != @json.null, 404, "ORCHESTRATION_NOT_FOUND")
  check(s(run, "state") == "COMPLETED", 409, "AGENT_PUBLISH_REQUIRES_SUCCESS")
  let name = required(input, "name", limit=100)
  check(s(input, "description").length() <= 2000, 422, "IMPORT_DESCRIPTION_LIMIT")
  let category = required(input, "category", limit=80)
  check(s(input, "subcategory").length() <= 80, 422, "AGENT_CATEGORY_INVALID")
  let serviceId = s(input, "serviceId")
  if !serviceId.is_empty() {
    check(db("select to_jsonb(exists(select 1 from bridge.service_catalog where id=$1::jsonb->>'id'))", args={ "id": serviceId }) == Json::boolean(true), 404, "SERVICE_NOT_FOUND")
  }
  check(s(input, "dataScope") == "department", 422, "AGENT_DATA_SCOPE_INVALID")
  check(["read", "write", "mixed"].contains(s(input, "riskLevel")), 422, "AGENT_RISK_INVALID")
  let steps = arr(get(input, "steps"))
  check(!steps.is_empty() && steps.length() <= 8, 422, "ORCHESTRATION_NO_MATCH")
  validate_orchestration_steps(a, steps)
  let budget = get(input, "budget")
  exact(budget, ["maxPages", "maxRows", "timeoutSeconds", "maxReplans"])
  let maxPages = n(budget, "maxPages")
  let maxRows = n(budget, "maxRows")
  let timeoutSeconds = n(budget, "timeoutSeconds")
  let maxReplans = n(budget, "maxReplans")
  check(maxPages >= 1 && maxPages <= 100 && maxRows >= 1 && maxRows <= 100000 && timeoutSeconds >= 1 && timeoutSeconds <= 300 && maxReplans >= 0 && maxReplans <= 2, 422, "AGENT_BUDGET_INVALID")
  check(get(input, "inputSchema") is Object(_) && get(input, "outputContract") is Object(_), 422, "AGENT_CONTRACT_INVALID")
  for metric in arr(get(get(input, "outputContract"), "metrics")) {
    exact(metric, ["name", "label", "kind", "field"])
    ignore(required(metric, "name", limit=80))
    check(s(metric, "label").length() <= 80, 422, "AGENT_CONTRACT_INVALID")
    check(["count", "distinctCount", "sum", "avg"].contains(s(metric, "kind")), 422, "AGENT_CONTRACT_INVALID")
    if s(metric, "kind") != "count" { ignore(required(metric, "field", limit=190)) }
  }
  let agentId = "agent-" + uuid()
  let scopes : Array[String] = []
  let publishedSteps : Array[Json] = []
  for step in steps {
    let interfaceId = s(step, "interfaceId")
    let scope = s(db("select jsonb_build_object('scope',i.scope) from bridge.interface_catalog i where id=$1::jsonb->>'id'", args={ "id": interfaceId }), "scope")
    if !scopes.contains(scope) { scopes.push(scope) }
    publishedSteps.push(join(step, { "agentId": agentId }))
  }
  let definition : Json = {
    "description": s(input, "description"),
    "goal": s(run, "goal"),
    "serviceId": serviceId,
    "steps": Json::array(publishedSteps),
    "inputSchema": get(input, "inputSchema"),
    "outputContract": get(input, "outputContract"),
    "dataScope": s(input, "dataScope"),
    "riskLevel": s(input, "riskLevel"),
    "budget": budget,
  }
  ignore(db(
    "insert into bridge.agent_registry(id,name,role,scopes,status,category,subcategory,lifecycle,definition,owner,source_run,approved_by,approved_at,version) select $1::jsonb->>'id',$1::jsonb->>'name','capability',array(select jsonb_array_elements_text($1::jsonb->'scopes')),'active',$1::jsonb->>'category',$1::jsonb->>'subcategory','published',$1::jsonb->'definition',$1::jsonb->>'actor',($1::jsonb->>'sourceRun')::uuid,$1::jsonb->>'actor',now(),1",
    args={ "id": agentId, "name": name, "scopes": Json::array(scopes.map(scope => @json.to_json(scope))), "category": category, "subcategory": s(input, "subcategory"), "definition": definition, "actor": s(a, "subject"), "sourceRun": sourceRunId },
  ))
  ignore(db(
    "insert into bridge.agent_approval_records(agent_id,version,source_run,action,actor,evidence) select $1::jsonb->>'agent',1,($1::jsonb->>'sourceRun')::uuid,'approved',$1::jsonb->>'actor',jsonb_build_object('goal',$1::jsonb->>'goal','steps',$1::jsonb->>'steps','state',$1::jsonb->>'state')",
    args={ "agent": agentId, "sourceRun": sourceRunId, "actor": s(a, "subject"), "goal": s(run, "goal"), "steps": steps.length(), "state": s(run, "state") },
  ))
  event(s(a, "subject"), agentId, "agent.publish", details={ "name": name, "category": category, "sourceRunId": sourceRunId, "steps": steps.length() })
  {
    "agentId": agentId,
    "name": name,
    "category": category,
    "subcategory": s(input, "subcategory"),
    "lifecycle": "published",
    "version": 1,
    "definition": definition,
    "approvedBy": s(a, "subject"),
  }
}

///|
fn agent_approval_list(a : Json) -> Json raise {
  enterprise_admin(a)
  db("select coalesce(jsonb_agg(to_jsonb(r) order by r.created desc),'[]') from (select * from bridge.agent_approval_records order by created desc limit 200) r")
}
