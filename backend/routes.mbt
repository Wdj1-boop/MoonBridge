///|
fn catalog(a : Json, planner~ : Bool = false) -> Json raise {
  let rows = db(
    (
      #|select coalesce(jsonb_agg(to_jsonb(d) || jsonb_build_object('permissionScope',coalesce(i.scope,d.code)) order by d.code),'[]')
      #|from (
      #|  select distinct on (d.code) d.* from bridge.definitions d
      #|  where d.status='PUBLISHED'
      #|     or (d.status='CANARY' and (d.canary->'departments') ? ($1::jsonb->>'department'))
      #|  order by d.code, case when d.status='CANARY' then 0 else 1 end
      #|) d left join bridge.interface_catalog i on i.id=d.code
    ),
    args={ "department": s(a, "department") },
  )
  Json::array(
    arr(rows)
    // Imported interfaces use a stable definition code for execution, while
    // authorization is granted on their separately configured scope.
    .filter(d => allowed(a, s(d, "permissionScope")))
    .map(d => {
      let spec = get(d, "spec")
      let base : Json = {
        "code": s(d, "code"),
        "version": n(d, "version"),
        "name": s(spec, "name"),
        "subject": s(spec, "subject"),
        "risk": s(spec, "risk"),
        "metrics": metric_codes(spec).filter(m => {
          metric_allowed(a, s(d, "code"), m)
        }),
        "period": flag(spec, "period"),
      }
      if !planner {
        base
      } else {
        // Planner-only hints stay out of the public catalog contract.
        let metricInfo = arr(get(spec, "metrics"))
          .filter(m => metric_allowed(a, s(d, "code"), s(m, "code")))
          .map(m => {
            ({
              "code": s(m, "code"),
              "label": s(m, "label"),
              "keywords": strings(get(m, "keywords")),
            } : Json)
          })
        join(base, {
          "keywords": strings(get(spec, "keywords")),
          "metricInfo": Json::array(metricInfo),
        })
      }
    }),
  )
}

///|
fn accessible(a : Json, r : Json) -> Unit raise {
  check(visible(a, r), 404, "NOT_FOUND")
  if s(r, "capability") == "dynamic.tool" {
    let tool = db("select to_jsonb(t) from bridge.dynamic_tools t where id=($1::jsonb->>'id')::uuid", args={ "id": s(r, "target") })
    check(tool != @json.null, 404, "NOT_FOUND")
    need_dynamic_tool_scopes(a, get(tool, "code"))
  }
  for metric in strings(get(get(get(r, "data"), "input"), "metrics")) {
    check(metric_allowed(a, s(r, "capability"), metric), 403, "METRIC_DENIED")
  }
  if s(a, "binding") != s(r, "binding") &&
    s(a, "subject") == s(r, "owner_name") &&
    !allowed(a, "audit") {
    let original = actor("id", s(r, "binding"))
    check(
      n(original, "epoch") == n(r, "epoch") && allowed(original, s(r, "scope")),
      403,
      "DELEGATION_CHANGED",
    )
  }
  if s(a, "binding") == s(r, "binding") && !allowed(a, "audit") {
    check(n(a, "epoch") == n(r, "epoch"), 403, "DELEGATION_CHANGED")
  }
}

///|
fn read_route(
  a : Json,
  path : Array[String],
  query~ : String = "",
) -> Json raise {
  match path {
    ["outbox"] => outbox_events(a, query)
    ["reports", "catalog"] => report_catalog(a)
    ["reports", "metrics"] => report_metrics_view(a)
    ["reports"] => report_my_list(a, query)
    ["reports", "runs"] => report_run_list(a, query)
    ["reports", "runs", id] => report_run_view(a, id)
    ["reports", "runs", id, "dataset"] => report_run_dataset_page(a, id, query)
    ["reports", "runs", id, "compare"] => report_run_compare(a, id, query)
    ["report-templates"] => report_template_list(a, query)
    ["report-templates", id] => report_template_view(a, id)
    ["report-templates", id, "versions"] => report_template_versions_view(a, id)
    ["report-template-drafts"] => report_template_draft_list(a, query)
    ["report-template-drafts", id] => report_template_draft_view(a, id)
    ["report-exports"] => report_export_list(a, query)
    ["report-exports", id] => report_export_view(a, id)
    ["report-exports", id, "download"] => report_export_download(a, id)
    ["report-storage-options"] => report_storage_options(a)
    ["report-schedules"] => report_schedule_list(a, query)
    ["report-notifications"] => report_notification_list(a, query)
    ["alerts", "deliveries"] => alert_deliveries(a, query)
    ["alerts", "deliveries", "export"] => alert_history_export(a, query)
    ["audit", "events"] => audit_events(a, query)
    ["audit", "events", "export"] => audit_events_export(a, query)
    ["audit", "integrity"] => audit_chain_integrity(a)
    ["org", "roles"] => org_roles(a)
    ["org", "personnel"] => personnel_list(a, query=query)
    ["org", "changes"] => org_changes(a)
    ["middleware"] => middleware_list(a)
    ["setup"] => setup_status(a)
    ["rag", "options"] => rag_options(a)
    ["rag", "documents"] => rag_documents(a)
    ["rag", "documents", id, "content"] => rag_document_content(a, id)
    ["rag", "uploads", id] => rag_upload_view(a, id)
    ["agents"] => agent_list(a)
    ["integration", "catalog"] => integration_catalog(a)
    ["integration", "scan-rules"] => scan_rules(a)
    ["integration", "remote-sources"] => remote_source_list(a)
    ["integration", "remote-scans"] => remote_scan_list(a)
    ["integration", "remote-results"] => remote_result_list(a)
    ["integration", "remote-results", id] => remote_result_view(a, id)
    ["integration", "remote-scans", id] => remote_scan_view(a, id)
    ["orchestration", "apps"] => orchestration_app_list(a)
    ["tools"] => dynamic_tool_list(a)
    ["orchestrations"] => orchestration_runs(a)
    ["conversations"] => list_conversations(a)
    ["conversations", id, "messages"] => conversation_messages(a, id)
    ["assistant", "turns", id] => assistant_turn_view(a, id)
    ["assistant", "intent-policy"] => assistant_intent_policy_view(a)
    ["assistant", "evaluations"] => assistant_evaluation_list(a)
    ["model-config"] => model_provider_list(a)
    ["model-status"] => model_config_view(a, false)
    ["me"] => {
      let rights = [
        "audit", "approve", "catalog", "publish", "resolve", "operate", "org.manage",
      ]
      let displayName = str(db("select to_jsonb(coalesce((select p.display_name from bridge.personnel p where p.subject=$1::jsonb->>'subject'),$1::jsonb->>'subject'))", args={ "subject": s(a, "subject") }))
      let departments = db(
        "select coalesce(jsonb_agg(jsonb_build_object('id',department,'name',department,'role',role_name) order by department),'[]') from (" +
        "select b.department,coalesce(r.name,case when 'catalog'=any(b.person_scopes) then '系统管理员' when 'approve'=any(b.person_scopes) then '复核审批员' else '企业业务员' end) role_name " +
        "from bridge.bindings b left join bridge.org_assignments oa on oa.subject=b.subject and oa.department=b.department " +
        "left join bridge.org_roles r on r.id=oa.role_id and r.status='active' " +
        "where b.subject=$1::jsonb->>'subject' and b.client='console' and b.agent='' and b.active and b.valid_until>now()" +
        ") identities",
        args={ "subject": s(a, "subject") },
      )
      let cfg = settings()
      {
        "name": s(a, "subject"),
        "displayName": displayName,
        "client": s(a, "client"),
        "department": s(a, "department"),
        "departments": departments,
        "rights": rights.filter(x => allowed(a, x)),
        "capabilities": catalog(a),
        "model": model_config_view(a, false),
        "writes": flag(cfg, "writes") &&
        write_contract_verified(),
        "controls": control_view(cfg),
        "setupRequired": allowed(a, "catalog") && !setup_complete(),
      }
    }
    ["capabilities"] => catalog(a)
    ["definitions"] => {
      console_only(a)
      need(a, "catalog")
      db(
        "select coalesce(jsonb_agg(to_jsonb(d) order by code,version desc),'[]') from bridge.definitions d",
      )
    }
    ["bindings"] => {
      console_only(a)
      need(a, "audit")
      db(
        "select coalesce(jsonb_agg(to_jsonb(t)),'[]') from (select id,subject,client,agent,department,epoch,active,valid_until from bridge.bindings where department=$1::jsonb->>'department' order by subject limit 500)t",
        args={ "department": s(a, "department") },
      )
    }
    ["metrics"] => {
      console_only(a)
      need(a, "operate")
      let thresholds = alert_thresholds()
      let snapshot = join(join(join(join(metrics_snapshot(), {
        "alertDeliveries": alert_delivery_summary(),
      }), model_cost_snapshot()), {
        "outboundGuard": outbound_guard_snapshot(),
      }), {
        "alertWebhook": alert_webhook_status_view(),
      })
      metrics_view(snapshot, thresholds)
    }
    ["history"] => {
      console_only(a)
      let rows = db(
        (
          #|select coalesce(jsonb_agg(to_jsonb(t)),'[]') from
          #|(select r.* from bridge.resources r where department=$1::jsonb->>'department'
          #|and (owner_name=$1::jsonb->>'subject' or ($1::jsonb->>'all')::boolean or (kind in ('operations','tickets') and ($1::jsonb->>'staff')::boolean))
          #|order by updated desc limit 100)t
        ),
        args={
          "subject": s(a, "subject"),
          "department": s(a, "department"),
          "all": allowed(a, "audit"),
          "staff": allowed(a, "approve") || allowed(a, "resolve"),
        },
      )
      let items : Array[Json] = []
      for r in arr(rows) {
        if (try {
            accessible(a, r)
            true
          } catch {
            _ => false
          }) {
          items.push(public_resource(r))
        }
      }
      Json::array(items)
    }
    [kind, id, "timeline"] => {
      let r = row(id)
      accessible(a, r)
      check(kind == s(r, "kind"), 404, "NOT_FOUND")
      run_timeline(a, r)
    }
    [kind, id] => {
      let r = row(id)
      accessible(a, r)
      if kind == "evidence" {
        let timeline = db(
          "select jsonb_agg(to_jsonb(e) order by seq) from bridge.events e where ref=$1::jsonb->>'id'",
          args={ "id": id },
        )
        event(s(a, "subject"), id, "evidence.view")
        return { "resource": public_resource(r), "events": timeline }
      }
      check(kind == s(r, "kind"), 404, "NOT_FOUND")
      public_resource(r)
    }
    _ => raise Reject(404, "NOT_FOUND")
  }
}

///|
fn command(
  a : Json,
  path : Array[String],
  b : Json,
  etag : String,
) -> Json raise {
  match path {
    ["reports", "assistant:generate"] => report_assistant_generate(a, b)
    ["reports", "preview"] => report_preview_run(a, b)
    ["reports", "runs"] => report_create_run(a, b)
    ["reports", "runs", id, "export"] => report_export_create(a, id, b)
    ["reports", "runs", id, "export-preview"] => report_export_preview(a, id, b)
    ["reports", "runs", id, "drilldown"] => report_run_drilldown(a, id, b)
    ["reports", "runs", id, "cancel"] => report_run_cancel(a, b, routeId=id)
    // Console cancels a run by id in the request body (draft stop and the run
    // history action), so the id-in-body form is a first-class route too.
    ["reports", "cancel"] => report_run_cancel(a, b)
    ["reports", "save"] => report_my_save(a, b, etag)
    ["reports", "delete"] => report_my_delete(a, b, etag)
    ["reports", "refresh"] => report_my_refresh(a, b)
    ["report-templates", "save"] => report_template_save(a, b, etag)
    ["report-templates", "delete"] => report_template_delete(a, b, etag)
    ["report-templates", "copy"] => report_template_copy(a, b)
    ["report-templates", "publish"] => report_template_publish(a, b)
    ["report-templates", "review"] => report_template_review(a, b)
    ["report-template-drafts"] => report_template_draft_create(a, b)
    ["report-template-drafts", id, "cancel"] => report_template_draft_cancel(a, b, routeId=id)
    ["report-template-drafts", id, "apply"] => report_template_draft_apply(a, b, routeId=id)
    ["report-templates", "grants", "save"] => report_template_grant_save(a, b, etag)
    ["report-templates", "grants", "delete"] => report_template_grant_delete(a, b, etag)
    ["report-schedules", "save"] => report_schedule_save(a, b, etag)
    ["report-schedules", "delete"] => report_schedule_delete(a, b, etag)
    ["report-notifications", "read"] => report_notification_read(a, b)
    ["report-notifications", "read-all"] => report_notification_read_all(a, b)
    ["report-notifications", "subscription"] => report_notification_subscription(a, b)
    ["outbox", id, "retry"] => retry_outbox(a, id, b)
    ["alerts", "deliveries", id, "retry"] => retry_alert_delivery(a, id, b)
    ["rag", "documents", "delete"] => delete_rag_document(a, b)
    ["rag", "uploads"] => create_rag_upload(a, b)
    ["rag", "uploads", id, "chunks"] => save_rag_upload_chunk(a, id, b)
    ["rag", "uploads", id, "complete"] => complete_rag_upload(a, id, b)
    ["org", "roles", "save"] => save_org_role(a, b)
    ["org", "roles", "delete"] => delete_org_role(a, b)
    ["org", "assignments", "save"] => assign_org_role(a, b)
    ["org", "assignments", "delete"] => delete_org_assignment(a, b)
    ["org", "personnel", "save"] => personnel_save(a, b)
    ["middleware", "save"] => save_middleware(a, b)
    ["setup", "complete"] => complete_setup(a, b)
    ["middleware", "delete"] => delete_middleware(a, b)
    ["agents", "save"] => save_agent(a, b)
    ["agents", "delete"] => delete_agent(a, b)
    ["integration", "services", "save"] => save_service(a, b)
    ["integration", "services", "delete"] => delete_service(a, b)
    ["integration", "interfaces", "save"] => save_interface(a, b)
    ["integration", "interfaces", "advance"] => advance_interface(a, b)
    ["integration", "interfaces", "delete"] => delete_interface(a, b)
    ["integration", "document-import", "apply"] => apply_integration_import(a, b)
    ["integration", "remote-sources", "save"] => save_remote_source(a, b)
    ["integration", "remote-sources", "delete"] => delete_remote_source(a, b)
    ["integration", "remote-scans"] => start_remote_scan(a, b)
    ["integration", "remote-scans", "cancel"] => cancel_remote_scan(a, b)
    ["integration", "remote-results", "status"] => remote_result_status(a, b)
    ["orchestration", "apps", "delete"] => delete_orchestration_app(a, b)
    ["conversations"] => create_conversation(a, b)
    ["conversations", id, "messages"] => chat(a, id, b)
    ["conversations", id, "delete"] => delete_conversation(a, id)
    ["assistant", "chat"] => chat(a, "", b)
    ["assistant", "feedback"] => save_assistant_feedback(a, b)
    ["assistant", "intent-policy"] => save_assistant_intent_policy(a, b)
    ["assistant", "evaluations"] => run_assistant_evaluation(a, b)
    ["model-config"] => save_model_config(a, b)
    ["model-config", "default"] => default_model_provider(a, b)
    ["model-config", "delete"] => delete_model_provider(a, b)
    ["plans"] => compile_plan(a, b)
    ["runs"] => run_plan(a, b)
    ["delegation", "revoke"] => revoke_delegation(a, b)
    ["tools", "invoke"] => invoke_dynamic_tool(a, b)
    ["tools", "revalidate"] => revalidate_dynamic_tool(a, b)
    ["tools", "review"] => review_dynamic_tool(a, b)
    ["tools", "suspend"] => suspend_dynamic_tool(a, b)
    ["operations"] => preview(a, b)
    ["definitions"] => publish(a, b)
    ["policy", "evaluate"] => {
      let scope = required(b, "scope")
      let principal = if s(b, "binding") != "" {
        console_only(a)
        need(a, "audit")
        let binding = s(b, "binding")
        check(valid_uuid(binding), 404, "NOT_FOUND")
        let target = db("select to_jsonb(b) from bridge.bindings b where id=($1::jsonb->>'id')::uuid and active", args={ "id": binding })
        check(target != @json.null && s(target, "department") == s(a, "department"), 404, "NOT_FOUND")
        target
      } else {
        a
      }
      {
        "allowed": allowed(principal, scope),
        "department": s(principal, "department"),
        "person": strings(get(principal, "person_scopes")).contains(scope),
        "client": strings(get(principal, "client_scopes")).contains(scope),
        "agent": strings(get(principal, "agent_scopes")).contains(scope),
        "denied": strings(get(principal, "denied")).contains(scope),
        "excludedMetrics": strings(get(principal, "denied")).filter(x => {
          x.has_prefix(scope + "#")
        }),
      }
    }
    ["controls"] => {
      console_only(a)
      need(a, "operate")
      let update = control_update(b)
      if flag(update, "writes") {
        check(
          write_contract_verified(),
          409,
          "UNVERIFIED_CONNECTOR",
        )
      }
      let cfg = db(
        (
          #|update bridge.settings set
          #|writes=coalesce(($1::jsonb->>'writes')::boolean,writes),
          #|stop_new_tasks=coalesce(($1::jsonb->>'stopNewTasks')::boolean,stop_new_tasks),
          #|stop_new_dryrun=coalesce(($1::jsonb->>'stopNewDryrun')::boolean,stop_new_dryrun),
          #|capability_write_kills=coalesce($1::jsonb->'capabilityWriteKills',capability_write_kills),
          #|revision=revision+1
          #|returning to_jsonb(settings)
        ),
        args=update,
      )
      let view = control_view(cfg)
      event(s(a, "subject"), "settings", "writes", details=view)
      view
    }
    [kind, id, action] => {
      let r = row(id)
      check(
        kind == s(r, "kind") ||
        (kind == "cases" && s(r, "kind") == "operations"),
        404,
        "NOT_FOUND",
      )
      accessible(a, r)
      check(etag != "", 428, "IF_MATCH_REQUIRED")
      check(
        etag == "\"" + n(r, "rev").to_string() + "\"",
        412,
        "REVISION_CHANGED",
      )
      operate(a, r, action, b)
    }
    _ => raise Reject(404, "NOT_FOUND")
  }
}

///|
/// A stored create response that carries a resource id must resolve to a live
/// accessible resource on replay; otherwise a deleted resource would replay
/// as a phantom success to the same binding.
fn once_replay_resource_missing(res : Json, resource : Json) -> Bool {
  s(res, "id") != "" && resource == @json.null
}

///|
fn once(
  a : Json,
  route : String,
  key : String,
  body : Json,
  handler : () -> Json raise,
) -> Json raise {
  check(
    key.length() > 0 && key.length() <= 160,
    422,
    "IDEMPOTENCY_KEY_REQUIRED",
  )
  let p : Json = {
    "actor": s(a, "id"),
    "route": route,
    "key": key,
    "digest": hash(body),
  }
  ignore(
    db(
      "select to_jsonb(1) from pg_advisory_xact_lock(hashtextextended(($1::jsonb-'digest')::text,0))",
      args=p,
    ),
  )
  let old = db(
    "select to_jsonb(t) from bridge.requests t where binding=($1::jsonb->>'actor')::uuid and route=$1::jsonb->>'route' and key=$1::jsonb->>'key'",
    args=p,
  )
  if old != @json.null {
    check(s(old, "digest") == s(p, "digest"), 409, "KEY_CONFLICT")
    let res = get(old, "response")
    if s(res, "id") != "" {
      let maybe = db(
        "select to_jsonb(r) from bridge.resources r where r.id::text=$1::jsonb->>'id'",
        args={ "id": s(res, "id") },
      )
      if once_replay_resource_missing(res, maybe) {
        raise Reject(404, "NOT_FOUND")
      }
      let current = row(s(res, "id"))
      accessible(a, current)
      let replay = join(
        select_fields(res, ["jobId", "runId", "planningRunId", "planId", "documentId", "uploadId", "orchestrationId", "executionRunId", "issue", "executable", "retryOf", "operationId", "interfaceId", "executed"]),
        public_resource(current),
      )
      if s(res, "operationId") != "" {
        return join(replay, { "operationState": s(current, "state") })
      }
      return replay
    }
    if res is Array(_) { return res }
    check(n(res, "authEpoch") == n(a, "epoch"), 409, "AUTH_CHANGED")
    return res
  }
  let out = match handler() {
    Array(_) as rows => rows
    result => join(result, { "authEpoch": n(a, "epoch") })
  }
  ignore(
    db(
      "insert into bridge.requests(binding,route,key,digest,response) select (x->>'actor')::uuid,x->>'route',x->>'key',x->>'digest',x->'response' from (select $1::jsonb x)t",
      args=join(p, { "response": out }),
    ),
  )
  out
}

///|
fn tool(name : String, keys : Array[String]) -> Json {
  let props : Map[String, Json] = Map([])
  for k in keys {
    props[k] = if k == "metrics" {
      { "type": "array", "items": { "type": "string" } }
    } else {
      { "type": "string" }
    }
  }
  {
    "name": name,
    "description": "MoonBridge " + name,
    "inputSchema": {
      "type": "object",
      "properties": props,
      "required": keys,
      "additionalProperties": false,
    },
  }
}

///|
/// Full machine-facing tool directory: built-in capabilities plus any archived
/// dynamic tools that survive current scope and contract checks.
fn tool_catalog(a : Json) -> Array[Json] raise {
  let list = tools(a)
  for item in dynamic_tool_mcp_catalog(a) { list.push(item) }
  list
}

///|
fn tool_catalog_page(a : Json, params : Json) -> Json raise {
  let cursor = dynamic_tool_mcp_cursor(params)
  let page = dynamic_tool_mcp_catalog_page(a, cursor)
  let dynamicTools = arr(get(page, "tools"))
  let items = if cursor.is_empty() {
    let list = tools(a)
    for item in dynamicTools {
      list.push(item)
    }
    list
  } else {
    dynamicTools
  }
  let nextCursor = s(page, "nextCursor")
  if nextCursor.is_empty() {
    { "tools": Json::array(items) }
  } else {
    { "tools": Json::array(items), "nextCursor": nextCursor }
  }
}

///|
fn tools(a : Json) -> Array[Json] {
  let list : Array[Json] = []
  if allowed(a, "sales.customer_month") {
    list.push(
      tool("sales_customer_month", [
        "customerId", "month", "metrics", "requestKey",
      ]),
    )
    list.push(tool("run_status", ["runId"]))
  }
  if allowed(a, "crm.customer_note_update") {
    list.push(
      tool("customer_note_preview", ["customerId", "note", "requestKey"]),
    )
    list.push(tool("preview_status", ["jobId"]))
    list.push(tool("operation_status", ["operationId"]))
  }
  list
}

///|
fn mcp_string_array_ok(value : Json, max_items : Int32, max_length : Int32) -> Bool {
  match value {
    Json::Array(items) => {
      if items.length() > max_items {
        return false
      }
      for item in items {
        match item {
          Json::String(text) =>
            if text.is_empty() || text.length() > max_length {
              return false
            }
          _ => return false
        }
      }
      true
    }
    _ => false
  }
}

///|
/// Built-in MCP tools use their fixed required key list as the closed contract.
/// Archived dynamic tools keep their projected `requestSchema` (including
/// optional properties) and are validated by `dynamic_tool_mcp_arguments`.
fn validate_mcp_tool_arguments(name : String, tool : Json, args : Json) -> Unit raise {
  if !name.has_prefix("tool_") {
    let required = strings(get(get(tool, "inputSchema"), "required"))
    exact(args, required)
    let present = obj(args)
    for key in required {
      check(present.contains(key), 422, "INVALID_TOOL_CALL")
    }
  }
}

///|
fn mcp_dynamic_tool_route(name : String) -> String {
  "mcp/tool/" + name
}

///|
fn mcp(
  a : Json,
  b : Json,
  idempotencyKey~ : String = "",
) -> Json raise {
  check(s(b, "jsonrpc") == "2.0", 400, "BAD_RPC")
  let rpcMethod = match get(b, "method") {
    Json::String(value) => value
    _ => raise Reject(400, "BAD_RPC")
  }
  let id = get(b, "id")
  let params = get(b, "params")
  let result : Json = match rpcMethod {
    "initialize" =>
      {
        "protocolVersion": "2025-11-25",
        "capabilities": { "tools": { "listChanged": false } },
        "serverInfo": { "name": "MoonBridge", "version": "1.0.0" },
      }
    "notifications/initialized" | "ping" => Json::empty_object()
    "tools/list" => tool_catalog_page(a, params)
    "tools/call" => {
      check(get(params, "name") is Json::String(_), 422, "INVALID_TOOL_CALL")
      let name = required(params, "name")
      let args = get(params, "arguments")
      check(args is Json::Object(_), 422, "INVALID_TOOL_CALL")
      let t = if name.has_prefix("tool_") {
        [dynamic_tool_mcp_descriptor(a, name)]
      } else {
        tool_catalog(a).filter(item => s(item, "name") == name)
      }
      check(t.length() == 1, 403, "TOOL_NOT_ALLOWED")
      validate_mcp_tool_arguments(name, t[0], args)
      if name == "sales_customer_month" {
        check(mcp_string_array_ok(get(args, "metrics"), 12, 80), 422, "INVALID_TOOL_CALL")
      }
      let out = match name {
        name if name.has_prefix("tool_") =>
          if idempotencyKey.is_empty() {
            dynamic_tool_mcp_call(a, name, args)
          } else {
            once(
              a,
              mcp_dynamic_tool_route(name),
              idempotencyKey,
              args,
              () => dynamic_tool_mcp_call(a, name, args),
            )
          }
        "run_status" => read_route(a, ["runs", required(args, "runId")])
        "operation_status" =>
          read_route(a, ["operations", required(args, "operationId")])
        "preview_status" => read_route(a, ["jobs", required(args, "jobId")])
        _ =>
          once(a, name, required(args, "requestKey"), args, () => {
            if name == "customer_note_preview" {
              preview(a, {
                "capability": "crm.customer_note_update",
                "input": select_fields(args, ["customerId", "note"]),
              })
            } else {
              let plan = compile_plan(a, {
                "capability": "sales.customer_month",
                "input": select_fields(args, ["customerId", "month", "metrics"]),
              })
              if flag(plan, "executable") {
                run_plan(a, { "planId": s(plan, "id") })
              } else {
                plan
              }
            }
          })
      }
      {
        "content": [{ "type": "text", "text": out.stringify() }],
        "structuredContent": out,
        "isError": [
          "FAILED", "BLOCKED", "INVALIDATED", "PARTIAL", "UNKNOWN", "MANUAL_REQUIRED",
        ].contains(s(out, "state")),
      }
    }
    _ => raise Reject(404, "METHOD_NOT_FOUND")
  }
  { "jsonrpc": "2.0", "id": id, "result": result }
}
