///|
fn setup_complete() -> Bool raise {
  flag(db("select to_jsonb(s) from bridge.setup_state s where id=true"), "completed")
}

///|
fn setup_status(a : Json) -> Json raise {
  console_only(a)
  need(a, "catalog")
  let checks : Array[Json] = [
    { "id": "identity", "title": "企业身份与首批用户", "done": db("select to_jsonb(exists(select 1 from bridge.bindings where active))") == Json::boolean(true), "target": "组织与授权" },
    { "id": "organization", "title": "部门角色与授权", "done": db("select to_jsonb(exists(select 1 from bridge.org_assignments))") == Json::boolean(true), "target": "组织与授权" },
    { "id": "service", "title": "业务系统连接", "done": db("select to_jsonb(exists(select 1 from bridge.service_catalog where status='active'))") == Json::boolean(true), "target": "服务与接口" },
    { "id": "contract", "title": "已发布能力契约", "done": db("select to_jsonb(exists(select 1 from bridge.definitions where status='PUBLISHED'))") == Json::boolean(true), "target": "能力契约" },
    { "id": "verification", "title": "真实执行任务验证", "done": db("select to_jsonb(exists(select 1 from bridge.resources where kind='runs' and state='COMPLETED'))") == Json::boolean(true), "target": "业务办理" },
  ]
  let completed = setup_complete()
  { "steps": checks, "ready": checks.iter().all(step => flag(step, "done")), "completed": completed }
}

///|
fn complete_setup(a : Json, b : Json) -> Json raise {
  console_only(a)
  need(a, "catalog")
  exact(b, [])
  let status = setup_status(a)
  check(flag(status, "ready"), 409, "SETUP_DEPENDENCIES_INCOMPLETE")
  ignore(db("update bridge.setup_state set completed=true,completed_by=$1::jsonb->>'actor',completed_at=now(),revision=revision+1 where id=true", args={ "actor": s(a, "subject") }))
  event(s(a, "subject"), "setup", "setup.complete")
  setup_status(a)
}
