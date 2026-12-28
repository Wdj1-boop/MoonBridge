///|
/// Persistent conversational template drafts. Model planning and cancellation
/// run on the worker; a draft can only be applied after a COMPLETED preview.

fn report_draft_row(id : String) -> Json raise {
  report_draft_row_locked(id, false)
}

fn report_draft_row_locked(id : String, lockRow : Bool) -> Json raise {
  check(valid_uuid(id), 404, "REPORT_DRAFT_NOT_FOUND")
  let suffix = if lockRow { " for update" } else { "" }
  let row_ = db(
    "select to_jsonb(d) from bridge.report_template_drafts d where d.id=($1::jsonb->>'id')::uuid" + suffix,
    args={ "id": id },
  )
  check(row_ != @json.null, 404, "REPORT_DRAFT_NOT_FOUND")
  row_
}

fn report_draft_require_owner(a : Json, row_ : Json) -> Unit raise {
  console_only(a)
  check(
    s(row_, "requested_by") == s(a, "subject") &&
      s(row_, "department") == s(a, "department"),
    403,
    "REPORT_DRAFT_FORBIDDEN",
  )
}

fn report_draft_spec_core(spec : Json) -> Json {
  select_fields(spec, [
    "schemaVersion", "agentBindings", "dataScope", "filters", "metrics",
    "dimensions", "visualizations", "comparisons",
  ])
}

fn report_draft_operations(baseSpec : Json, nextSpec : Json) -> Array[Json] {
  if !(baseSpec is Object(_)) || obj(baseSpec).is_empty() {
    return [{ "operation": "CREATE", "section": "template" }]
  }
  let operations : Array[Json] = []
  for section in ["metrics", "dimensions", "visualizations", "filters", "dataScope", "comparisons", "agentBindings"] {
    if get(baseSpec, section) != get(nextSpec, section) {
      operations.push({ "operation": "UPDATE", "section": section })
    }
  }
  operations
}

fn report_template_draft_sync_job_terminal(jobId : String) -> Unit raise {
  if !valid_uuid(jobId) { return }
  ignore(db(
    "update bridge.report_template_drafts d set status=case when j.state='CANCELLED' then 'CANCELLED' when j.state in ('INVALIDATED','EXPIRED') then 'PERMISSION_DENIED' else 'FAILED' end,error_code=case when j.state='CANCELLED' then 'REPORT_CANCELLED' when j.state in ('INVALIDATED','EXPIRED') then 'REPORT_PERMISSION_CHANGED' else coalesce(nullif(j.result->>'errorCode',''),nullif(j.result->>'error',''),'REPORT_DRAFT_WORKER_FAILED') end,error_message=case when j.state='CANCELLED' then '模板草案生成已取消' when j.state in ('INVALIDATED','EXPIRED') then '当前账号权限已变化，请重新登录或联系管理员确认权限' else '模板生成任务执行失败，请稍后重试' end,completed_at=now(),updated_at=now() from bridge.resources j where d.job_id=j.id and j.id=($1::jsonb->>'id')::uuid and d.preview_run_id is null and d.status in ('PLANNING','RUNNING') and j.state in ('FAILED','CANCELLED','INVALIDATED','EXPIRED')",
    args={ "id": jobId },
  ))
}

fn report_draft_public(a : Json, row_ : Json) -> Json raise {
  let mut row_ = row_
  if ["PLANNING", "RUNNING"].contains(s(row_, "status")) &&
    s(row_, "preview_run_id").is_empty() && !s(row_, "job_id").is_empty() {
    report_template_draft_sync_job_terminal(s(row_, "job_id"))
    row_ = report_draft_row(s(row_, "id"))
  }
  let mut status = s(row_, "status")
  let runId = s(row_, "preview_run_id")
  let mut previewRun : Json = @json.null
  if !runId.is_empty() && status != "CANCELLED" && status != "APPLIED" {
    previewRun = report_run_view(a, runId)
    let runState = s(previewRun, "state")
    status = match runState {
      "COMPLETED" => "READY"
      "PARTIAL" => "PARTIAL"
      "QUEUED" | "RUNNING" => "RUNNING"
      value => value
    }
  }
  {
    "id": s(row_, "id"),
    "draftId": s(row_, "id"),
    "parentDraftId": s(row_, "parent_draft_id"),
    "requestedBy": s(row_, "requested_by"),
    "department": s(row_, "department"),
    "revision": n(row_, "revision"),
    "status": status,
    "sourcePrompt": s(row_, "source_prompt"),
    "instruction": s(row_, "instruction"),
    "baseSpec": get(row_, "base_spec"),
    "spec": get(row_, "resolved_spec"),
    "resolvedSpec": get(row_, "resolved_spec"),
    "operations": get(row_, "operations"),
    "plannerMode": s(row_, "planner_mode"),
    "previewRunId": runId,
    "previewRun": previewRun,
    "templateId": s(row_, "template_id"),
    "errorCode": s(row_, "error_code"),
    "errorMessage": s(row_, "error_message"),
    "notice": s(row_, "notice"),
    "canApply": Json::boolean(status == "READY"),
    "createdAt": s(row_, "created_at"),
    "updatedAt": s(row_, "updated_at"),
    "expiresAt": s(row_, "expires_at"),
  }
}

fn report_template_draft_view(a : Json, id : String) -> Json raise {
  let row_ = report_draft_row(id)
  report_draft_require_owner(a, row_)
  report_draft_public(a, row_)
}

fn report_template_draft_list(a : Json, query : String) -> Json raise {
  console_only(a)
  let params = report_query_map(query)
  let rawPage = report_query_int(params, "page", 1)
  let rawSize = report_query_int(params, "pageSize", 20)
  let page = if rawPage < 1 { 1 } else { rawPage }
  let pageSize = if rawSize < 1 { 20 } else if rawSize > 50 { 50 } else { rawSize }
  let status = params.get("status").unwrap_or("")
  let allowedStatuses = ["PLANNING", "RUNNING", "READY", "PARTIAL", "NEEDS_INPUT", "PERMISSION_DENIED", "FAILED", "CANCELLED", "APPLIED"]
  check(status.is_empty() || allowedStatuses.contains(status), 422, "REPORT_DRAFT_INVALID")
  // Keep list filtering/pagination aligned with the effective preview status in
  // report_draft_public instead of filtering raw draft.status (which stays
  // RUNNING while a preview run is active or already completed).
  let effective = "case when d.status not in ('CANCELLED','APPLIED') and d.preview_run_id is not null then case r.state when 'COMPLETED' then 'READY' when 'PARTIAL' then 'PARTIAL' when 'QUEUED' then 'RUNNING' when 'RUNNING' then 'RUNNING' else r.state end when d.status in ('PLANNING','RUNNING') and d.preview_run_id is null and j.state='CANCELLED' then 'CANCELLED' when d.status in ('PLANNING','RUNNING') and d.preview_run_id is null and j.state in ('INVALIDATED','EXPIRED') then 'PERMISSION_DENIED' when d.status in ('PLANNING','RUNNING') and d.preview_run_id is null and j.state='FAILED' then 'FAILED' else d.status end"
  let subject = s(a, "subject")
  let department = s(a, "department")
  let queryArgs : Json = { "subject": subject, "department": department, "status": status, "limit": pageSize, "offset": (page - 1) * pageSize }
  let totalRow = db(
    "select to_jsonb(count(*)) from bridge.report_template_drafts d left join bridge.report_runs r on r.id=d.preview_run_id left join bridge.resources j on j.id=d.job_id where d.requested_by=$1::jsonb->>'subject' and d.department=$1::jsonb->>'department' and d.expires_at>now() and ($1::jsonb->>'status'='' or " + effective + "=$1::jsonb->>'status')",
    args=queryArgs,
  )
  let rows = db(
    "select coalesce(jsonb_agg(to_jsonb(d) order by d.created_at desc),'[]'::jsonb) from (select d.* from bridge.report_template_drafts d left join bridge.report_runs r on r.id=d.preview_run_id left join bridge.resources j on j.id=d.job_id where d.requested_by=$1::jsonb->>'subject' and d.department=$1::jsonb->>'department' and d.expires_at>now() and ($1::jsonb->>'status'='' or " + effective + "=$1::jsonb->>'status') order by d.created_at desc limit ($1::jsonb->>'limit')::int offset ($1::jsonb->>'offset')::int) d",
    args=queryArgs,
  )
  let items = arr(rows).map(row_ => report_draft_public(a, row_))
  let total = n({ "v": totalRow }, "v")
  { "items": Json::array(items), "total": total, "page": page, "pageSize": pageSize }
}

fn report_template_draft_create(a : Json, b : Json) -> Json raise {
  console_only(a)
  exact(b, ["question", "instruction", "baseDraftId", "baseSpec", "forceRules"])
  let sourcePrompt = required(b, "question", limit=3000)
  report_validate_text(sourcePrompt, 3000)
  let instruction = report_request_text(b, "instruction", "REPORT_SPEC_INVALID").trim().to_owned()
  if !instruction.is_empty() { report_validate_text(instruction, 1500) }
  let baseDraftId = report_request_text(b, "baseDraftId", "REPORT_DRAFT_INVALID")
  let mut revision = 1
  let mut baseSpec = get(b, "baseSpec")
  if !baseDraftId.is_empty() {
    let parent = report_draft_row(baseDraftId)
    report_draft_require_owner(a, parent)
    revision = n(parent, "revision") + 1
    if !(baseSpec is Object(_)) || obj(baseSpec).is_empty() {
      baseSpec = get(parent, "resolved_spec")
    }
  } else if !(baseSpec is Object(_)) {
    baseSpec = Json::empty_object()
  }
  if instruction.is_empty() { check(baseDraftId.is_empty(), 422, "REPORT_DRAFT_INPUT_REQUIRED") }
  let id = uuid()
  ignore(db(
    "insert into bridge.report_template_drafts(id,parent_draft_id,requested_by,binding,department,revision,status,source_prompt,instruction,base_spec,force_rules,expires_at) values(($1::jsonb->>'id')::uuid,nullif($1::jsonb->>'parentId','')::uuid,$1::jsonb->>'subject',($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',($1::jsonb->>'revision')::int,'PLANNING',$1::jsonb->>'sourcePrompt',$1::jsonb->>'instruction',$1::jsonb->'baseSpec',($1::jsonb->>'forceRules')::boolean,now()+interval '24 hours')",
    args={
      "id": id,
      "parentId": baseDraftId,
      "subject": s(a, "subject"),
      "binding": s(a, "id"),
      "department": s(a, "department"),
      "revision": revision,
      "sourcePrompt": sourcePrompt,
      "instruction": instruction,
      "baseSpec": baseSpec,
      "forceRules": flag(b, "forceRules"),
    },
  ))
  let job = create_resource(
    a,
    definition("report.generate", department=s(a, "department")),
    "runs",
    "QUEUED",
    id,
    { "input": { "templateDraftId": id } },
    scope=planning_scope(a),
  )
  ignore(db(
    "update bridge.report_template_drafts set job_id=($1::jsonb->>'job')::uuid,updated_at=now() where id=($1::jsonb->>'id')::uuid",
    args={ "job": s(job, "id"), "id": id },
  ))
  event(s(a, "subject"), id, "report.draft.queued", details={
    "revision": revision,
    "parentDraftId": baseDraftId,
    "source": "server-template-draft",
  })
  report_template_draft_view(a, id)
}

fn report_template_draft_cancel(a : Json, b : Json, routeId~ : String = "") -> Json raise {
  exact(b, ["id", "draftId"])
  let id = if !routeId.is_empty() { routeId } else { s(b, "id") }
  let row_ = report_draft_row(id)
  report_draft_require_owner(a, row_)
  let visibleStatus = s(report_draft_public(a, row_), "status")
  if !["PLANNING", "RUNNING"].contains(visibleStatus) {
    return report_template_draft_view(a, id)
  }
  let updated = db(
    "update bridge.report_template_drafts set status='CANCELLED',error_code='REPORT_CANCELLED',error_message='模板草案生成已取消',completed_at=now(),updated_at=now() where id=($1::jsonb->>'id')::uuid and status in ('PLANNING','RUNNING') returning to_jsonb(id)",
    args={ "id": id },
  )
  if updated == @json.null {
    return report_template_draft_view(a, id)
  }
  let runId = s(row_, "preview_run_id")
  if !runId.is_empty() {
    try {
      ignore(report_run_cancel(a, { "id": runId, "runId": runId }))
    } catch {
      _ => ()
    }
  }
  if !s(row_, "job_id").is_empty() {
    ignore(db(
      "update bridge.resources set state='CANCELLED',rev=rev+1,updated=clock_timestamp() where id=($1::jsonb->>'id')::uuid and state in ('QUEUED','RUNNING')",
      args={ "id": s(row_, "job_id") },
    ))
  }
  event(s(a, "subject"), id, "report.draft.cancel")
  report_template_draft_view(a, id)
}

fn report_template_name_conflict(a : Json, ownerType : String, name : String, excludeId~ : String = "") -> String raise {
  let ownerId = match ownerType {
    "PERSONAL" => s(a, "subject")
    "DEPARTMENT" => s(a, "department")
    _ => "system"
  }
  let department = if ownerType == "SYSTEM" { "" } else { s(a, "department") }
  let existing = db(
    "select to_jsonb(t) from bridge.report_templates t where t.owner_type=$1::jsonb->>'ownerType' and t.owner_id=$1::jsonb->>'ownerId' and t.department=$1::jsonb->>'department' and lower(btrim(t.name))=lower(btrim($1::jsonb->>'name')) and t.status in ('ACTIVE','DRAFT','PENDING_REVIEW') and ($1::jsonb->>'excludeId'='' or t.id::text<>$1::jsonb->>'excludeId') limit 1",
    args={ "ownerType": ownerType, "ownerId": ownerId, "department": department, "name": name, "excludeId": excludeId },
  )
  if existing == @json.null { "" } else { s(existing, "id") }
}

fn report_template_copy_name(a : Json, base : String) -> String raise {
  let mut name = base + "（副本）"
  for index in 2..<60 {
    if report_template_name_conflict(a, "PERSONAL", name).is_empty() { return name }
    name = base + "（副本 " + index.to_string() + "）"
  }
  name
}

fn report_template_draft_apply(a : Json, b : Json, routeId~ : String = "") -> Json raise {
  exact(b, [
    "id", "draftId", "name", "description", "ownerType", "spec",
    "changeNote",
  ])
  let id = if !routeId.is_empty() { routeId } else { s(b, "id") }
  // Serialize apply on the draft row for the whole request transaction so two
  // concurrent applies cannot both create templates before observing template_id.
  let row_ = report_draft_row_locked(id, true)
  report_draft_require_owner(a, row_)
  let existingTemplateId = s(row_, "template_id")
  if !existingTemplateId.is_empty() {
    let template = report_template_view(a, existingTemplateId)
    let latestRun = db(
      "select jsonb_build_object('id', r.id::text) from bridge.report_runs r where r.template_id=($1::jsonb->>'id')::uuid and r.draft_id=($1::jsonb->>'draft')::uuid order by r.created_at desc limit 1",
      args={ "id": existingTemplateId, "draft": id },
    )
    let runId = s(latestRun, "id")
    let run = if runId.is_empty() { @json.null } else { report_run_view(a, runId) }
    return { "template": template, "run": run, "draft": report_template_draft_view(a, id), "alreadyApplied": true }
  }
  let runId = s(row_, "preview_run_id")
  check(!runId.is_empty(), 409, "REPORT_DRAFT_NOT_READY")
  let preview = report_run_view(a, runId)
  check(s(preview, "state") == "COMPLETED", 409, "REPORT_DRAFT_PREVIEW_INCOMPLETE")
  // Compare against the draft's resolved spec (what the UI previews and edits)
  // rather than report_runs.resolved_spec, which adds execution defaults such
  // as materialized dataScope/filters. Core fields exclude editable display
  // metadata (name/description) that is applied together with the draft.
  let draftSpec = get(row_, "resolved_spec")
  let requestedSpec = get(b, "spec")
  report_validate_spec_shape(requestedSpec)
  check(
    hash(report_draft_spec_core(requestedSpec)) == hash(report_draft_spec_core(draftSpec)),
    409,
    "REPORT_DRAFT_SPEC_CHANGED",
  )
  let name = required(b, "name", limit=120)
  report_validate_text(name, 120)
  let ownerType = s(b, "ownerType")
  check(["PERSONAL", "DEPARTMENT", "SYSTEM"].contains(ownerType), 422, "REPORT_TEMPLATE_INVALID")
  let conflictId = report_template_name_conflict(a, ownerType, name)
  if !conflictId.is_empty() {
    event(s(a, "subject"), conflictId, "report.template.name_conflict")
    raise Reject(409, "REPORT_TEMPLATE_NAME_EXISTS")
  }
  let finalSpec = join(requestedSpec, {
    "name": name,
    "description": report_request_text(b, "description", "REPORT_SPEC_INVALID"),
  })
  let template = report_template_save(a, {
    "id": "",
    "templateId": "",
    "name": name,
    "description": report_request_text(b, "description", "REPORT_SPEC_INVALID"),
    "ownerType": ownerType,
    "spec": finalSpec,
    "changeNote": report_request_text(b, "changeNote", "REPORT_SPEC_INVALID"),
  }, "")
  let templateId = s(template, "id")
  ignore(db(
    "update bridge.report_templates set draft_id=($1::jsonb->>'draft')::uuid where id=($1::jsonb->>'template')::uuid",
    args={ "draft": id, "template": templateId },
  ))
  ignore(db(
    "update bridge.report_template_drafts set status='APPLIED',template_id=($1::jsonb->>'template')::uuid,updated_at=now() where id=($1::jsonb->>'id')::uuid and template_id is null",
    args={ "template": templateId, "id": id },
  ))
  let queued = report_queue_run(
    a,
    get(template, "spec"),
    question="应用模板：" + name,
    template_id=templateId,
    template_version=n(template, "version"),
    template_name=name,
    trigger="TEMPLATE",
  )
  ignore(db(
    "update bridge.report_runs set draft_id=($1::jsonb->>'draft')::uuid,planner_mode=$1::jsonb->>'mode' where id=($1::jsonb->>'id')::uuid",
    args={ "draft": id, "mode": s(row_, "planner_mode"), "id": s(queued, "runId") },
  ))
  event(s(a, "subject"), id, "report.draft.applied", details={
    "templateId": templateId,
    "runId": s(queued, "runId"),
    "revision": n(row_, "revision"),
  })
  {
    "template": template,
    "run": report_run_view(a, s(queued, "runId")),
    "draft": report_template_draft_view(a, id),
    "alreadyApplied": false,
  }
}

fn report_rule_removal_segment(segment : String) -> Bool {
  for verb in ["去掉", "删除", "移除", "不要", "取消", "删掉"] {
    if segment.contains(verb) { return true }
  }
  false
}

fn report_rule_patch_merge(a : Json, baseSpec : Json, patchSpec : Json, instruction : String) -> Json raise {
  if !(baseSpec is Object(_)) || obj(baseSpec).is_empty() {
    if patchSpec is Object(_) { return patchSpec }
    return Json::empty_object()
  }
  let agents = report_visible_agents(a)
  let text = instruction.trim().to_owned()
  let keepOnly = text.contains("只保留") || text.contains("仅保留")
  let normalized = text
    .replace(old="，", new=",")
    .replace(old="；", new=",")
    .replace(old=";", new=",")
    .replace(old="。", new=",")
    .replace(old="\n", new=",")
  let segments = normalized.split(",").to_array().map(seg => seg.to_owned()).filter(seg => !seg.trim().is_empty())
  let groupable : Array[Json] = []
  let authorizedMetrics : Array[Json] = []
  for agent in agents {
    for dimension in report_planner_groupable_dimensions(arr(get(agent, "dimensions"))) {
      groupable.push(dimension)
    }
    for metric in arr(get(agent, "metrics")) { authorizedMetrics.push(metric) }
  }
  let mDim = report_dimension_code_by(groupable, "month")
  let cDim = report_dimension_code_by(groupable, "customer")
  let oDim = report_dimension_code_by(groupable, "owner")
  let sDim = report_dimension_code_by(groupable, "supplier")

  let mut metrics = arr(get(baseSpec, "metrics"))
  let mut dimensions = strings(get(baseSpec, "dimensions"))
  let segmentMetricMatches = (segment : String) => {
    let matches : Array[Json] = []
    for metric in authorizedMetrics {
      let label = s(metric, "label")
      let code = s(metric, "code")
      if (!label.is_empty() && segment.contains(label)) || (!code.is_empty() && segment.contains(code)) {
        matches.push(metric)
      }
    }
    matches
  }
  let segmentDimensionMatches = (segment : String) => {
    let matches : Array[String] = []
    for dimension in groupable {
      let label = s(dimension, "label")
      let code = s(dimension, "code")
      if (!label.is_empty() && segment.contains(label)) || (!code.is_empty() && segment.contains(code)) {
        if !matches.contains(code) { matches.push(code) }
      }
    }
    matches
  }

  if keepOnly {
    let onlyMetrics = segmentMetricMatches(text)
    if !onlyMetrics.is_empty() { metrics = onlyMetrics }
  } else {
    for segment in segments {
      let segRemove = report_rule_removal_segment(segment)
      for item in segmentMetricMatches(segment) {
        let code = s(item, "code")
        if segRemove {
          metrics = metrics.filter(existing => s(existing, "code") != code)
        } else if !metrics.iter().any(existing => s(existing, "code") == code) {
          metrics.push(item)
        }
      }
      for code in segmentDimensionMatches(segment) {
        if segRemove {
          dimensions = dimensions.filter(existing => existing != code)
        } else if !dimensions.contains(code) {
          dimensions.push(code)
        }
      }
    }
  }
  if metrics.is_empty() { metrics = arr(get(baseSpec, "metrics")) }
  if (text.contains("按月") || text.contains("每月") || text.contains("月度")) && !mDim.is_empty() && !dimensions.contains(mDim) {
    dimensions.push(mDim)
  }
  if text.contains("按客户") && !cDim.is_empty() && !dimensions.contains(cDim) { dimensions.push(cDim) }
  if (text.contains("按人员") || text.contains("按业务员")) && !oDim.is_empty() && !dimensions.contains(oDim) { dimensions.push(oDim) }
  if text.contains("按供应商") && !sDim.is_empty() && !dimensions.contains(sDim) { dimensions.push(sDim) }

  let metricCodeStrings = metrics.map(metric => s(metric, "code"))
  let metricCodes = metricCodeStrings.map(code => Json::string(code))
  let firstMetric = metricCodes.get(0).unwrap_or(Json::string(""))
  let mut visualizations = arr(get(baseSpec, "visualizations"))
  for segment in segments {
    let segRemove = report_rule_removal_segment(segment)
    let removePie = segRemove && (segment.contains("饼图") || segment.contains("占比图"))
    let removeLine = segRemove && (segment.contains("折线") || segment.contains("趋势图"))
    let removeBar = segRemove && (segment.contains("柱状") || segment.contains("条形图") || segment.contains("排名图"))
    let removeTable = segRemove && (segment.contains("明细表") || segment.contains("表格") || segment.contains("明细列表"))
    let removeKpi = segRemove && (segment.contains("指标卡") || segment.contains("KPI"))
    visualizations = visualizations.filter(item => {
      let kind = s(item, "type")
      !(kind == "PIE" && removePie) &&
        !(kind == "LINE" && removeLine) &&
        !(kind == "BAR" && removeBar) &&
        !(kind == "TABLE" && removeTable) &&
        !(kind == "KPI" && removeKpi)
    })
    let firstDim = dimensions.get(0).unwrap_or("")
    let pieX = if !cDim.is_empty() { cDim } else if !firstDim.is_empty() { firstDim } else { mDim }
    let lineX = if !mDim.is_empty() { mDim } else { firstDim }
    let barX = if !cDim.is_empty() { cDim } else if !firstDim.is_empty() { firstDim } else { oDim }
    let requestedTypes : Array[String] = []
    if !removePie && (segment.contains("饼图") || segment.contains("占比")) && !pieX.is_empty() { requestedTypes.push("PIE") }
    if !removeLine && (segment.contains("折线") || segment.contains("趋势")) && !lineX.is_empty() { requestedTypes.push("LINE") }
    if !removeBar && (segment.contains("柱状") || segment.contains("排名") || segment.contains("排行")) && !barX.is_empty() { requestedTypes.push("BAR") }
    if !removeTable && (segment.contains("明细") || segment.contains("表格") || segment.contains("列表")) { requestedTypes.push("TABLE") }
    if !removeKpi && (segment.contains("指标卡") || segment.contains("KPI") || segment.contains("汇总卡")) { requestedTypes.push("KPI") }
    if keepOnly && !requestedTypes.is_empty() {
      visualizations = visualizations.filter(item => requestedTypes.contains(s(item, "type")))
    }
    for kind in requestedTypes {
      if visualizations.iter().any(existing => s(existing, "type") == kind) { continue }
      if kind == "KPI" {
        visualizations.push({ "type": "KPI", "metrics": Json::array(metricCodes) })
      } else if kind == "LINE" {
        if !lineX.is_empty() && !dimensions.contains(lineX) { dimensions.push(lineX) }
        visualizations.push({ "type": "LINE", "x": lineX, "y": [firstMetric] })
      } else if kind == "BAR" {
        if !barX.is_empty() && !dimensions.contains(barX) { dimensions.push(barX) }
        visualizations.push({ "type": "BAR", "x": barX, "y": [firstMetric], "limit": 10 })
      } else if kind == "PIE" {
        if !pieX.is_empty() && !dimensions.contains(pieX) { dimensions.push(pieX) }
        visualizations.push({ "type": "PIE", "x": pieX, "y": [firstMetric], "limit": 10 })
      } else if kind == "TABLE" {
        let columns : Array[Json] = []
        for dimension in dimensions { if !columns.contains(Json::string(dimension)) { columns.push(Json::string(dimension)) } }
        for agent in agents {
          for field in strings(get(agent, "fields")) {
            if columns.length() >= 8 { break }
            if !report_sensitive_field(field) && !columns.contains(Json::string(field)) { columns.push(Json::string(field)) }
          }
        }
        visualizations.push({ "type": "TABLE", "columns": Json::array(columns) })
      }
    }
  }
  visualizations = visualizations.map(view => {
    if ["LINE", "BAR", "PIE", "AREA"].contains(s(view, "type")) {
      let ys = arr(get(view, "y")).filter(y => metricCodeStrings.contains(str(y)))
      join(view, { "y": if ys.is_empty() { Json::array([firstMetric]) } else { Json::array(ys) } })
    } else if s(view, "type") == "KPI" {
      let ms = arr(get(view, "metrics")).filter(m => metricCodeStrings.contains(str(m)))
      join(view, { "metrics": if ms.is_empty() { Json::array(metricCodes) } else { Json::array(ms) } })
    } else { view }
  })
  if visualizations.is_empty() && !metricCodes.is_empty() {
    visualizations.push({ "type": "KPI", "metrics": Json::array(metricCodes) })
  }
  join(baseSpec, {
    "metrics": Json::array(metrics),
    "dimensions": Json::array(dimensions.map(x => Json::string(x))),
    "visualizations": Json::array(visualizations),
  })
}

async fn execute_template_draft_job(r : Json) -> Json {
  let draftId = s(get(get(r, "data"), "input"), "templateDraftId")
  let a = authorized(r)
  let row_ = report_draft_row(draftId)
  if s(row_, "status") == "CANCELLED" {
    return { "status": "COMPLETED", "draftId": draftId, "draftState": "CANCELLED" }
  }
  let started = db(
    "update bridge.report_template_drafts set status='RUNNING',updated_at=now() where id=($1::jsonb->>'id')::uuid and status='PLANNING' returning to_jsonb(id)",
    args={ "id": draftId },
  )
  if started == @json.null {
    return { "status": "COMPLETED", "draftId": draftId, "draftState": s(report_draft_row(draftId), "status") }
  }
  let baseSpec = get(row_, "base_spec")
  let hasBase = baseSpec is Object(_) && !arr(get(baseSpec, "metrics")).is_empty()
  let instruction = s(row_, "instruction")
  let plannerQuestion = if hasBase { instruction } else { s(row_, "source_prompt") }
  let plannerBase = if hasBase { baseSpec } else { @json.null }
  let mut plan : Json = Json::empty_object()
  if flag(row_, "force_rules") {
    if hasBase {
      plan = { "state": "READY", "spec": report_rule_patch_merge(a, baseSpec, @json.null, instruction), "plannerMode": "rules", "errorCode": "", "message": "已基于当前草案按规则调整，未提及的配置保持不变" }
    } else {
      plan = join(report_plan_from_question(a, plannerQuestion), { "plannerMode": "rules" })
    }
  } else { plan = report_plan_with_model(a, plannerQuestion, baseSpec=plannerBase) }
  let current = report_draft_row(draftId)
  if s(current, "status") == "CANCELLED" {
    event("worker", draftId, "report.draft.plan_discarded_cancelled")
    return { "status": "COMPLETED", "draftId": draftId, "draftState": "CANCELLED" }
  }
  let planState = s(plan, "state")
  if planState != "READY" {
    let nextStatus = if ["NEEDS_INPUT", "PERMISSION_DENIED"].contains(planState) { planState } else { "FAILED" }
    ignore(db(
      "update bridge.report_template_drafts set status=$1::jsonb->>'status',error_code=$1::jsonb->>'code',error_message=$1::jsonb->>'message',planner_mode=$1::jsonb->>'mode',completed_at=now(),updated_at=now() where id=($1::jsonb->>'id')::uuid and status not in ('CANCELLED','APPLIED')",
      args={ "id": draftId, "status": nextStatus, "code": s(plan, "errorCode"), "message": s(plan, "message"), "mode": s(plan, "plannerMode") },
    ))
    event("worker", draftId, "report.draft.plan_failed", details={ "state": nextStatus, "code": s(plan, "errorCode") })
    return { "status": "COMPLETED", "draftId": draftId, "draftState": nextStatus }
  }
  let spec = get(plan, "spec")
  let queued = try {
    report_queue_run(a, spec, question=s(row_, "source_prompt"), trigger="PREVIEW")
  } catch {
    Reject(statusCode, code) => {
      let failState = if statusCode == 403 { "PERMISSION_DENIED" } else if statusCode == 422 { "NEEDS_INPUT" } else { "FAILED" }
      ignore(db(
        "update bridge.report_template_drafts set status=$1::jsonb->>'state',error_code=$1::jsonb->>'code',error_message=$1::jsonb->>'message',completed_at=now(),updated_at=now() where id=($1::jsonb->>'id')::uuid and status not in ('CANCELLED','APPLIED')",
        args={ "id": draftId, "state": failState, "code": code, "message": report_error_message_for(code) },
      ))
      return { "status": "COMPLETED", "draftId": draftId, "draftState": failState }
    }
    _ => {
      ignore(db(
        "update bridge.report_template_drafts set status='FAILED',error_code='REPORT_EXECUTION_FAILED',error_message=$1::jsonb->>'message',completed_at=now(),updated_at=now() where id=($1::jsonb->>'id')::uuid and status not in ('CANCELLED','APPLIED')",
        args={ "id": draftId, "message": report_error_message_for("REPORT_EXECUTION_FAILED") },
      ))
      return { "status": "COMPLETED", "draftId": draftId, "draftState": "FAILED" }
    }
  }
  let runId = s(queued, "runId")
  ignore(db(
    "update bridge.report_runs set draft_id=($1::jsonb->>'draft')::uuid,planner_mode=$1::jsonb->>'mode' where id=($1::jsonb->>'id')::uuid",
    args={ "draft": draftId, "mode": s(plan, "plannerMode"), "id": runId },
  ))
  let operations = Json::array(report_draft_operations(baseSpec, spec))
  let mode = s(plan, "plannerMode")
  ignore(db(
    "update bridge.report_template_drafts set status='RUNNING',resolved_spec=$1::jsonb->'spec',operations=$1::jsonb->'operations',planner_mode=$1::jsonb->>'mode',preview_run_id=($1::jsonb->>'run')::uuid,error_code='',error_message='',updated_at=now() where id=($1::jsonb->>'id')::uuid and status='RUNNING'",
    args={ "id": draftId, "spec": spec, "operations": operations, "mode": mode, "run": runId },
  ))
  event("worker", draftId, "report.draft.planned", details={
    "plannerMode": mode,
    "operations": operations,
    "runId": runId,
  })
  { "status": "COMPLETED", "draftId": draftId, "draftState": "RUNNING", "runId": runId }
}
