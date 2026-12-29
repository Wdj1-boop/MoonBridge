///|
fn test_count_char(text : String, ch : Char) -> Int32 {
  let mut total = 0
  for i in 0..<text.length() {
    if text.get_char(i) is Some(c) && c == ch {
      total += 1
    }
  }
  total
}

///|
fn test_count_substring(text : String, needle : String) -> Int32 {
  text.split(needle).count() - 1
}

///|
test "report draft list merges rows and total into one shared CTE statement" {
  let sql = report_template_draft_list_sql()
  assert_true(sql.has_prefix("with filtered as "))
  assert_false(sql.contains(";"))
  assert_true(sql.contains("from bridge.report_template_drafts d"))
  assert_true(sql.contains("left join bridge.report_runs r on r.id=d.preview_run_id"))
  assert_true(sql.contains("left join bridge.resources j on j.id=d.job_id"))
  assert_true(sql.contains("d.requested_by=$1::jsonb->>'subject'"))
  assert_true(sql.contains("d.department=$1::jsonb->>'department'"))
  assert_true(sql.contains("d.expires_at>now()"))
  assert_true(
    sql.contains(
      "paged as (select d.* from filtered d order by d.created_at desc limit ($1::jsonb->>'limit')::int offset ($1::jsonb->>'offset')::int)",
    ),
  )
  assert_true(sql.contains("'rows',coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at desc) from paged d),'[]'::jsonb)"))
  assert_true(sql.contains("'total',(select count(*) from filtered)"))
  // The draft table is scanned once and the effective-status projection is
  // evaluated once, inside the shared CTE; paged rows and total both read it.
  assert_eq(test_count_substring(sql, "bridge.report_template_drafts"), 1)
  assert_eq(test_count_substring(sql, "case when d.status not in"), 1)
  assert_eq(test_count_substring(sql, "from filtered"), 2)
  assert_eq(test_count_char(sql, '('), test_count_char(sql, ')'))
}

///|
test "report draft batch sync shares the single-draft terminal mapping" {
  let set = report_draft_job_sync_set_sql()
  assert_true(set.has_prefix("set status=case when j.state='CANCELLED' then 'CANCELLED'"))
  assert_true(set.contains("when j.state in ('INVALIDATED','EXPIRED') then 'PERMISSION_DENIED' else 'FAILED' end"))
  assert_true(set.contains("'REPORT_CANCELLED'"))
  assert_true(set.contains("'REPORT_PERMISSION_CHANGED'"))
  assert_true(set.contains("'REPORT_DRAFT_WORKER_FAILED'"))
  assert_true(set.contains("'模板草案生成已取消'"))
  assert_true(set.contains("'当前账号权限已变化，请重新登录或联系管理员确认权限'"))
  assert_true(set.contains("'模板生成任务执行失败，请稍后重试'"))
  assert_true(set.contains("completed_at=now(),updated_at=now()"))
  let batch = report_draft_batch_sync_sql()
  assert_true(batch.has_prefix("update bridge.report_template_drafts d "))
  assert_true(batch.contains(set))
  assert_true(batch.contains("d.job_id=j.id"))
  assert_true(batch.contains("d.requested_by=$1::jsonb->>'subject'"))
  assert_true(batch.contains("d.department=$1::jsonb->>'department'"))
  assert_true(batch.contains("d.expires_at>now()"))
  assert_true(batch.contains("d.preview_run_id is null"))
  assert_true(batch.contains("d.status in ('PLANNING','RUNNING')"))
  assert_true(
    batch.contains("j.state in ('FAILED','CANCELLED','INVALIDATED','EXPIRED')"),
  )
  assert_false(batch.contains(";"))
}

///|
test "report draft list selects preview runs and active job ids for prefetch" {
  let rows : Array[Json] = [
    {
      "status": "READY",
      "preview_run_id": "11111111-1111-1111-1111-111111111111",
    },
    {
      "status": "PARTIAL",
      "preview_run_id": "11111111-1111-1111-1111-111111111111",
    },
    {
      "status": "CANCELLED",
      "preview_run_id": "22222222-2222-2222-2222-222222222222",
    },
    {
      "status": "APPLIED",
      "preview_run_id": "33333333-3333-3333-3333-333333333333",
    },
    { "status": "PLANNING", "preview_run_id": "" },
    {
      "status": "RUNNING",
      "preview_run_id": "44444444-4444-4444-4444-444444444444",
    },
  ]
  assert_eq(report_draft_preview_run_ids(rows), [
    "11111111-1111-1111-1111-111111111111",
    "44444444-4444-4444-4444-444444444444",
  ])
  let memo : Map[String, Json] = Map([])
  memo["runview:11111111-1111-1111-1111-111111111111"] = {
    "state": "COMPLETED",
    "job_id": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
  }
  memo["runview:44444444-4444-4444-4444-444444444444"] = {
    "state": "RUNNING",
    "job_id": "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
  }
  // Active runs whose job id is malformed or empty stay on the live lookup
  // contract instead of entering the batch prefetch query.
  memo["runview:55555555-5555-5555-5555-555555555555"] = {
    "state": "QUEUED",
    "job_id": "not-a-uuid",
  }
  memo["runview:66666666-6666-6666-6666-666666666666"] = {
    "state": "QUEUED",
    "job_id": "",
  }
  assert_eq(report_draft_preview_job_ids(memo, [
    "11111111-1111-1111-1111-111111111111",
    "44444444-4444-4444-4444-444444444444",
    "55555555-5555-5555-5555-555555555555",
    "66666666-6666-6666-6666-666666666666",
    "77777777-7777-7777-7777-777777777777",
  ]), ["bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"])
}

///|
test "report draft prefetch queries stay single bound statements" {
  let runsSql = report_draft_prefetch_runs_sql()
  assert_true(runsSql.contains("jsonb_object_agg(r.id::text, to_jsonb(r))"))
  assert_true(runsSql.contains("from bridge.report_runs r"))
  assert_true(runsSql.contains("jsonb_array_elements_text($1::jsonb->'ids')"))
  assert_true(runsSql.contains("::uuid"))
  assert_false(runsSql.contains(";"))
  assert_eq(test_count_char(runsSql, '('), test_count_char(runsSql, ')'))
  let datasetsSql = report_draft_prefetch_datasets_sql()
  assert_true(datasetsSql.contains("distinct on (d.run_id)"))
  assert_true(datasetsSql.contains("order by d.run_id, d.created_at desc"))
  assert_true(datasetsSql.contains("coalesce(d.expires_at<=now(),false)"))
  assert_true(datasetsSql.contains("jsonb_array_length(d.rows)"))
  assert_true(datasetsSql.contains("limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int"))
  assert_true(datasetsSql.contains("from bridge.report_datasets d"))
  assert_true(datasetsSql.contains("jsonb_array_elements_text($1::jsonb->'ids')"))
  assert_false(datasetsSql.contains(";"))
  assert_eq(test_count_char(datasetsSql, '('), test_count_char(datasetsSql, ')'))
  let jobsSql = report_draft_prefetch_jobs_sql()
  assert_true(jobsSql.contains("jsonb_object_agg(j.id::text, to_jsonb(j))"))
  assert_true(jobsSql.contains("from bridge.resources j"))
  assert_true(jobsSql.contains("jsonb_array_elements_text($1::jsonb->'ids')"))
  assert_false(jobsSql.contains(";"))
  assert_eq(test_count_char(jobsSql, '('), test_count_char(jobsSql, ')'))
  // Non-uuid ids never reach the ::uuid cast.
  assert_eq(report_draft_valid_ids(["bad", "11111111-1111-1111-1111-111111111111", "11111111-1111-1111-1111-111111111111"]), [
    "11111111-1111-1111-1111-111111111111",
  ])
}

///|
test "report run view memo reuses prefetched rows and keeps not-found contract" {
  let id = "11111111-1111-1111-1111-111111111111"
  let memo : Map[String, Json] = Map([])
  memo["runview:" + id] = { "id": id, "state": "COMPLETED", "job_id": "" }
  let row_ = report_run_view_row_memo(id, memo)
  assert_eq(s(row_, "id"), id)
  let missing = "22222222-2222-2222-2222-222222222222"
  memo["runview:" + missing] = @json.null
  let rejected = try {
    ignore(report_run_view_row_memo(missing, memo))
    false
  } catch {
    Reject(404, code) => code == "REPORT_RUN_NOT_FOUND"
    _ => false
  }
  assert_true(rejected)
  let invalid = try {
    ignore(report_run_view_row_memo("not-a-uuid", memo))
    false
  } catch {
    Reject(404, code) => code == "REPORT_RUN_NOT_FOUND"
    _ => false
  }
  assert_true(invalid)
  // Preview dataset page memo: seeded entries (including the null sentinel for
  // runs without a dataset) bypass SQL for the 100-row preview page only.
  memo["datasetpage:" + id] = { "id": "ds-1", "rows": [] }
  let dataset = report_dataset_page_row_memo(
    id,
    1,
    REPORT_PREVIEW_ROW_LIMIT,
    memo,
  )
  assert_eq(s(dataset, "id"), "ds-1")
  memo["datasetpage:" + missing] = @json.null
  let empty = report_dataset_page_row_memo(
    missing,
    1,
    REPORT_PREVIEW_ROW_LIMIT,
    memo,
  )
  assert_true(empty == @json.null)
  // Job rows and the read-only projection also come from the memo.
  memo["job:job-1"] = { "id": "job-1", "state": "FAILED" }
  let job = report_run_job_row_memo("job-1", memo)
  assert_eq(s(job, "state"), "FAILED")
  let running : Json = {
    "id": id,
    "state": "RUNNING",
    "job_id": "job-1",
    "error_code": "",
    "error_message": "",
  }
  let projected = report_run_projected_job_view_memo(running, memo)
  assert_eq(s(projected, "state"), "FAILED")
  assert_eq(s(projected, "error_code"), "REPORT_EXECUTION_FAILED")
}

///|
test "report draft list payload maps rows without per-row sync once batch ran" {
  let a : Json = {
    "client": "console",
    "subject": "alice",
    "department": "dept-a",
  }
  let rows : Array[Json] = [
    {
      "id": "11111111-1111-1111-1111-111111111111",
      "parent_draft_id": "",
      "requested_by": "alice",
      "department": "dept-a",
      "revision": 1,
      "status": "PLANNING",
      "source_prompt": "按月统计订单",
      "instruction": "",
      "base_spec": @json.null,
      "resolved_spec": { "name": "draft" },
      "operations": [],
      "planner_mode": "RULES",
      "preview_run_id": "",
      "template_id": "",
      "job_id": "job-1",
      "error_code": "",
      "error_message": "",
      "notice": "",
      "created_at": "2026-01-01T00:00:00Z",
      "updated_at": "2026-01-01T00:00:00Z",
      "expires_at": "2026-01-02T00:00:00Z",
    },
    {
      "id": "33333333-3333-3333-3333-333333333333",
      "parent_draft_id": "",
      "requested_by": "alice",
      "department": "dept-a",
      "revision": 2,
      "status": "APPLIED",
      "source_prompt": "按客户统计订单",
      "instruction": "",
      "base_spec": @json.null,
      "resolved_spec": { "name": "applied" },
      "operations": [],
      "planner_mode": "MODEL",
      "preview_run_id": "44444444-4444-4444-4444-444444444444",
      "template_id": "55555555-5555-5555-5555-555555555555",
      "job_id": "",
      "error_code": "",
      "error_message": "",
      "notice": "",
      "created_at": "2026-01-01T00:00:00Z",
      "updated_at": "2026-01-01T00:00:00Z",
      "expires_at": "2026-01-02T00:00:00Z",
    },
  ]
  let memo : Map[String, Json] = Map([])
  let payload = report_template_draft_list_payload(a, rows, 7, 2, 5, memo)
  let items = arr(get(payload, "items"))
  assert_eq(items.length(), 2)
  assert_eq(n(payload, "total"), 7)
  assert_eq(n(payload, "page"), 2)
  assert_eq(n(payload, "pageSize"), 5)
  // The list path already batch-synced PLANNING/RUNNING rows, so the active row
  // is projected without the per-row UPDATE+reload and its preview stays null.
  let active = items[0]
  assert_eq(s(active, "status"), "PLANNING")
  assert_true(get(active, "previewRun") == @json.null)
  assert_true(get(active, "canApply") == Json::boolean(false))
  assert_eq(s(active, "plannerMode"), "RULES")
  // APPLIED drafts never resolve a preview run even when a run id is stored.
  let applied = items[1]
  assert_eq(s(applied, "status"), "APPLIED")
  assert_true(get(applied, "previewRun") == @json.null)
  assert_true(mmemo_get_synced(memo))
}

///|
fn mmemo_get_synced(memo : Map[String, Json]) -> Bool {
  memo.get("draft:synced") == Some(Json::boolean(true))
}
