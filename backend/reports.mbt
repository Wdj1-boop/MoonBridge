///| Fixed and AI-authored reports share one allow-listed query-plan executor.

///|
fn validate_metric_report_input(a : Json, capability : String, input : Json) -> String raise {
  let d = definition(capability)
  let spec = get(d, "spec")
  check(s(spec, "type") == "query", 422, "REPORT_CAPABILITY_NOT_QUERY")
  need(a, capability)
  let subject = s(spec, "subject")
  exact(input, [subject, "month", "metrics"])
  let target = required(input, subject)
  check(valid_month(s(input, "month")), 422, "REPORT_MONTH_INVALID")
  let metrics = strings(get(input, "metrics"))
  let available = metric_codes(spec)
  check(!metrics.is_empty() && metrics.length() <= 12, 422, "REPORT_METRIC_LIMIT")
  for metric in metrics {
    check(available.contains(metric) && metric_allowed(a, capability, metric), 403, "REPORT_METRIC_DENIED")
  }
  target
}

///|
fn validate_report_definition(a : Json, reportDefinition : Json) -> Unit raise {
  exact(reportDefinition, ["title", "sections"])
  ignore(required(reportDefinition, "title", limit=160))
  let sections = arr(get(reportDefinition, "sections"))
  check(!sections.is_empty() && sections.length() <= 8, 422, "REPORT_SECTION_LIMIT")
  for section in sections {
    ignore(required(section, "id", limit=60))
    ignore(required(section, "title", limit=160))
    check(get(section, "input") is Object(_), 422, "REPORT_INPUT_INVALID")
    match s(section, "kind") {
      "metrics" => {
        exact(section, ["id", "title", "kind", "capability", "metrics", "input"])
        let capability = required(section, "capability", limit=190)
        let d = definition(capability)
        check(s(get(d, "spec"), "type") == "query", 422, "REPORT_CAPABILITY_NOT_QUERY")
        need(a, capability)
        let available = metric_codes(get(d, "spec"))
        let metrics = strings(get(section, "metrics"))
        check(!metrics.is_empty() && metrics.length() <= 12, 422, "REPORT_METRIC_LIMIT")
        for metric in metrics { check(available.contains(metric) && metric_allowed(a, capability, metric), 403, "REPORT_METRIC_DENIED") }
      }
      "table" => {
        exact(section, ["id", "title", "kind", "interfaceId", "input", "columns"])
        let row = db("select to_jsonb(i) from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.id=$1::jsonb->>'id' and i.status='active' and s.status='active' and i.action='read'", args={ "id": required(section, "interfaceId", limit=190) })
        check(row != @json.null, 403, "REPORT_INTERFACE_NOT_READABLE")
        need(a, s(row, "scope"))
        let columns = strings(get(section, "columns"))
        check(!columns.is_empty() && columns.length() <= 20, 422, "REPORT_COLUMN_LIMIT")
        for column in columns { check(column.length() <= 100 && !column.contains("$"), 422, "REPORT_COLUMN_INVALID") }
      }
      _ => check(false, 422, "REPORT_SECTION_INVALID")
    }
  }
}

///|
fn validate_report_inputs(a : Json, definition : Json, input : Json) -> Unit raise {
  check(input is Object(_) && input.stringify().length() <= 16384, 422, "REPORT_INPUT_INVALID")
  for section in arr(get(definition, "sections")) {
    let resolved = tool_resolve(get(section, "input"), input)
    if s(section, "kind") == "metrics" {
      let withMetrics = join(resolved, { "metrics": get(section, "metrics") })
      ignore(validate_metric_report_input(a, s(section, "capability"), withMetrics))
    } else {
      let row = db("select to_jsonb(i) from bridge.interface_catalog i where id=$1::jsonb->>'id' and status='active' and action='read'", args={ "id": s(section, "interfaceId") })
      check(row != @json.null, 403, "REPORT_INTERFACE_NOT_READABLE")
      need(a, s(row, "scope"))
      validate_interface_input(get(row, "request_schema"), resolved)
    }
  }
}

///|
fn report_public(a : Json, row : Json) -> Json {
  let base = select_fields(row, ["id", "template_id", "binding", "department", "status", "input", "query_plan", "result", "error", "execution_id", "created", "finished", "name", "mode"])
  let visible = try {
    validate_report_definition(a, get(row, "query_plan"))
    true
  } catch { _ => false }
  if visible { base } else { join(base, { "input": {}, "query_plan": {}, "result": { "state": "POLICY_CHANGED" } }) }
}

///|
fn report_template_list(a : Json) -> Json raise {
  console_only(a)
  db("select coalesce(jsonb_agg(jsonb_build_object('id',id,'department',department,'name',name,'description',description,'mode',mode,'definition',definition,'status',status,'createdBy',created_by,'created',created,'updated',updated) order by mode,name),'[]') from bridge.report_templates where department=$1::jsonb->>'department' and (status='active' or (($1::jsonb->>'manage')::boolean and status='disabled')) and (mode='FIXED' or binding=($1::jsonb->>'binding')::uuid or ($1::jsonb->>'audit')::boolean)", args={ "department": s(a, "department"), "binding": s(a, "id"), "audit": allowed(a, "audit"), "manage": allowed(a, "catalog") })
}

///|
fn change_report_template_status(a : Json, input : Json) -> Json raise {
  exact(input, ["templateId", "action"])
  enterprise_admin(a)
  let id = required(input, "templateId")
  let action = s(input, "action")
  check(["disable", "enable"].contains(action), 422, "REPORT_TEMPLATE_ACTION_INVALID")
  let status = if action == "disable" { "disabled" } else { "active" }
  let updated = db("update bridge.report_templates set status=$1::jsonb->>'status',updated=now() where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department' returning jsonb_build_object('id',id,'status',status)", args={ "id": id, "department": s(a, "department"), "status": status })
  check(updated != @json.null, 404, "REPORT_TEMPLATE_NOT_FOUND")
  event(s(a, "subject"), id, "report.template." + action)
  report_template_list(a)
}

///|
fn save_report_template(a : Json, input : Json) -> Json raise {
  exact(input, ["id", "name", "description", "definition"])
  enterprise_admin(a)
  validate_report_definition(a, get(input, "definition"))
  let supplied = s(input, "id")
  let id = if supplied.is_empty() { uuid() } else { supplied }
  let existing = db("select to_jsonb(t) from bridge.report_templates t where id=($1::jsonb->>'id')::uuid", args={ "id": id })
  check(existing == @json.null || s(existing, "department") == s(a, "department"), 404, "REPORT_TEMPLATE_NOT_FOUND")
  ignore(db("insert into bridge.report_templates(id,department,binding,name,description,mode,definition,created_by) select ($1::jsonb->>'id')::uuid,$1::jsonb->>'department',($1::jsonb->>'binding')::uuid,$1::jsonb->>'name',$1::jsonb->>'description','FIXED',$1::jsonb->'definition',$1::jsonb->>'owner' on conflict(id) do update set name=excluded.name,description=excluded.description,definition=excluded.definition,updated=now() where bridge.report_templates.department=excluded.department", args={ "id": id, "department": s(a, "department"), "binding": s(a, "id"), "name": required(input, "name", limit=160), "description": s(input, "description"), "definition": get(input, "definition"), "owner": s(a, "subject") }))
  event(s(a, "subject"), id, "report.template.saved")
  report_template_list(a)
}

///|
fn queue_report_run(a : Json, templateId : String, input : Json) -> Json raise {
  console_only(a)
  let template = db("select to_jsonb(t) from bridge.report_templates t where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department' and status='active'", args={ "id": templateId, "department": s(a, "department") })
  check(template != @json.null, 404, "REPORT_TEMPLATE_NOT_FOUND")
  validate_report_definition(a, get(template, "definition"))
  validate_report_inputs(a, get(template, "definition"), input)
  let id = uuid()
  let execution = create_resource(a, definition("report.run"), "runs", "QUEUED", id, { "input": { "reportId": id } }, scope=planning_scope(a))
  ignore(db("insert into bridge.report_runs(id,template_id,binding,department,status,input,query_plan,execution_id) select ($1::jsonb->>'id')::uuid,($1::jsonb->>'template')::uuid,($1::jsonb->>'binding')::uuid,$1::jsonb->>'department','QUEUED',$1::jsonb->'input',$1::jsonb->'plan',($1::jsonb->>'execution')::uuid", args={ "id": id, "template": templateId, "binding": s(a, "id"), "department": s(a, "department"), "input": input, "plan": get(template, "definition"), "execution": s(execution, "id") }))
  event(s(a, "subject"), id, "report.queued", details={ "templateId": templateId, "mode": s(template, "mode") })
  { "reportId": id, "runId": s(execution, "id"), "status": "QUEUED", "mode": s(template, "mode") }
}

///|
fn run_report_template(a : Json, input : Json) -> Json raise {
  exact(input, ["templateId", "input"])
  queue_report_run(a, required(input, "templateId"), get(input, "input"))
}

///|
fn report_run_list(a : Json) -> Json raise {
  console_only(a)
  let rows = db("select coalesce(jsonb_agg(to_jsonb(x) order by created desc),'[]') from (select r.*,t.name,t.mode from bridge.report_runs r join bridge.report_templates t on t.id=r.template_id where r.department=$1::jsonb->>'department' and (r.binding=($1::jsonb->>'binding')::uuid or ($1::jsonb->>'audit')::boolean) order by r.created desc limit 100)x", args={ "department": s(a, "department"), "binding": s(a, "id"), "audit": allowed(a, "audit") })
  Json::array(arr(rows).map(row => report_public(a, row)))
}

///|
fn report_run_view(a : Json, id : String) -> Json raise {
  console_only(a)
  let row = db("select to_jsonb(r)||jsonb_build_object('name',t.name,'mode',t.mode) from bridge.report_runs r join bridge.report_templates t on t.id=r.template_id where r.id=($1::jsonb->>'id')::uuid and r.department=$1::jsonb->>'department' and (r.binding=($1::jsonb->>'binding')::uuid or ($1::jsonb->>'audit')::boolean)", args={ "id": id, "department": s(a, "department"), "binding": s(a, "id"), "audit": allowed(a, "audit") })
  check(row != @json.null, 404, "REPORT_NOT_FOUND")
  report_public(a, row)
}

///|
async fn generate_ai_report(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["prompt", "input"])
  let a = transaction(() => {
    let actor = authenticate(req)
    console_only(actor)
    need(actor, "model")
    actor
  })
  let prompt = required(input, "prompt", limit=3000)
  let metricRows = arr(db("select coalesce(jsonb_agg(to_jsonb(d) order by code),'[]') from bridge.definitions d where status='PUBLISHED' and spec->>'type'='query'"))
  let metrics = metricRows.filter(row => allowed(a, s(row, "code"))).map(row => {
    let spec = get(row, "spec")
    ({ "capability": s(row, "code"), "name": s(spec, "name"), "subject": s(spec, "subject"), "metrics": Json::array(metric_codes(spec).filter(code => metric_allowed(a, s(row, "code"), code)).map(code => @json.to_json(code))) } : Json)
  })
  let interfaceRows = arr(db("select coalesce(jsonb_agg(to_jsonb(i) order by i.id),'[]') from bridge.interface_catalog i join bridge.service_catalog s on s.id=i.service_id where i.status='active' and s.status='active' and i.action='read'"))
  let interfaces = interfaceRows.filter(row => allowed(a, s(row, "scope"))).map(row => select_fields(row, ["id", "module", "name", "description", "scope", "request_schema", "response_mapping"]))
  check(!metrics.is_empty() || !interfaces.is_empty(), 422, "REPORT_NO_DATA_SOURCE")
  let config = model_runtime_config()
  check(flag(config, "enabled"), 409, "MODEL_REQUIRED")
  let key = header(req, "Idempotency-Key")
  let ticket = transaction(() => idempotency_begin(a, req.path, key, input))
  if !flag(ticket, "accepted") { return get(ticket, "response") }
  errdefer ignore(transaction(() => idempotency_abort(a, req.path, key)))
  let response = post_model(config, {
    "model": s(config, "defaultModel"), "temperature": 0, "max_tokens": 3500,
    "messages": [
      { "role": "system", "content": "你是企业报表设计器。只输出 JSON：{name,description,definition:{title,sections}}。sections 最多8个，只能使用输入提供的指标能力和只读接口。指标区块格式 {id,title,kind:'metrics',capability,metrics,input}；明细区块格式 {id,title,kind:'table',interfaceId,input,columns}。input 中只能使用 $input.字段 引用用户输入或字面值，不得编造输入字段、接口、指标、列、SQL、URL 或代码。财务、客户、订单、物料等维度必须来自给定元数据。" },
      { "role": "user", "content": ({ "prompt": prompt, "runtimeInput": get(input, "input"), "metricCapabilities": Json::array(metrics), "interfaces": Json::array(interfaces) } : Json).stringify() },
    ],
  })
  let parsed = parse_model_payload(s(get(arr(get(response, "choices"))[0], "message"), "content"))
  exact(parsed, ["name", "description", "definition"])
  let id = uuid()
  let created = transaction(() => {
    let current = authenticate(req)
    check(s(current, "id") == s(a, "id") && n(current, "epoch") == n(a, "epoch"), 409, "IDENTITY_CHANGED")
    validate_report_definition(current, get(parsed, "definition"))
    validate_report_inputs(current, get(parsed, "definition"), get(input, "input"))
    ignore(db("insert into bridge.report_templates(id,department,binding,name,description,mode,definition,created_by) select ($1::jsonb->>'id')::uuid,$1::jsonb->>'department',($1::jsonb->>'binding')::uuid,$1::jsonb->>'name',$1::jsonb->>'description','AI',$1::jsonb->'definition',$1::jsonb->>'owner'", args={ "id": id, "department": s(current, "department"), "binding": s(current, "id"), "name": required(parsed, "name", limit=160), "description": s(parsed, "description"), "definition": get(parsed, "definition"), "owner": s(current, "subject") }))
    event(s(current, "subject"), id, "report.ai.generated")
    queue_report_run(current, id, get(input, "input"))
  })
  transaction(() => idempotency_finish(a, req.path, key, input, created))
}

///|
async fn execute_report_job(r : Json) -> Json {
  let a = authorized(r)
  let reportId = s(get(get(r, "data"), "input"), "reportId")
  let report = db("select to_jsonb(r) from bridge.report_runs r where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid", args={ "id": reportId, "binding": s(r, "binding") })
  check(report != @json.null, 404, "REPORT_NOT_FOUND")
  let template = db("select to_jsonb(t) from bridge.report_templates t where id=($1::jsonb->>'id')::uuid and status='active'", args={ "id": s(report, "template_id") })
  check(template != @json.null, 409, "REPORT_TEMPLATE_DISABLED")
  ignore(db("update bridge.report_runs set status='RUNNING',query_plan=$1::jsonb->'plan',error='' where id=($1::jsonb->>'id')::uuid", args={ "id": reportId, "plan": get(template, "definition") }))
  let results : Array[Json] = []
  try {
    validate_report_definition(a, get(template, "definition"))
    validate_report_inputs(a, get(template, "definition"), get(report, "input"))
    for section in arr(get(get(template, "definition"), "sections")) {
      let resolved = tool_resolve(get(section, "input"), get(report, "input"))
      if s(section, "kind") == "metrics" {
        let capability = s(section, "capability")
        let queryInput = join(resolved, { "metrics": get(section, "metrics") })
        let target = validate_metric_report_input(a, capability, queryInput)
        let child = create_resource(a, definition(capability), "runs", "RUNNING", target, { "input": queryInput }, scope=capability)
        ignore(db("update bridge.resources set lease=now()+interval '75 seconds' where id=($1::jsonb->>'id')::uuid", args={ "id": s(child, "id") }))
        let answer = execute_query(child)
        ignore(change(child, "COMPLETED", answer, "report"))
        results.push({ "id": s(section, "id"), "title": s(section, "title"), "kind": "metrics", "metrics": get(answer, "metrics"), "asOf": s(answer, "asOf"), "snapshot": s(answer, "snapshot"), "evidenceRunId": s(child, "id") })
      } else {
        let interfaceId = s(section, "interfaceId")
        let output = invoke_registered(a, interfaceId, resolved)
        let limited = limited_items(output, 200)
        let projected = project_interface_output(limited, { "fields": get(section, "columns") })
        results.push({ "id": s(section, "id"), "title": s(section, "title"), "kind": "table", "columns": get(section, "columns"), "rows": get(projected, "items"), "total": s(limited, "total"), "evidenceInterfaceId": interfaceId })
      }
    }
  } catch {
    Reject(_, reason) => {
      ignore(db("update bridge.report_runs set status='FAILED',error=$1::jsonb->>'error',finished=now() where id=($1::jsonb->>'id')::uuid", args={ "id": reportId, "error": reason }))
      return { "status": "FAILED", "reportId": reportId, "error": reason }
    }
    e => raise e
  }
  let result : Json = { "title": s(get(template, "definition"), "title"), "mode": s(template, "mode"), "sections": Json::array(results), "generatedAt": str(db("select to_jsonb(now())")) }
  ignore(db("update bridge.report_runs set status='COMPLETED',result=$1::jsonb->'result',finished=now() where id=($1::jsonb->>'id')::uuid", args={ "id": reportId, "result": result }))
  event(s(a, "subject"), reportId, "report.completed", details={ "mode": s(template, "mode"), "sections": results.length() })
  { "status": "COMPLETED", "reportId": reportId, "result": result }
}
