///|
test "report export list selects only owner-ready source runs" {
  let a : Json = { "subject": "alice", "department": "dept-a" }
  let rows : Array[Json] = [
    {
      "requested_by": "alice",
      "department": "dept-a",
      "run_id": "11111111-1111-1111-1111-111111111111",
      "file_status": "READY",
      "__expired": false,
      "column_keys": ["amount"],
    },
    {
      "requested_by": "alice",
      "department": "dept-a",
      "run_id": "11111111-1111-1111-1111-111111111111",
      "file_status": "READY",
      "__expired": false,
      "column_keys": ["amount", "region"],
    },
    {
      "requested_by": "alice",
      "department": "dept-a",
      "run_id": "22222222-2222-2222-2222-222222222222",
      "file_status": "READY",
      "__expired": true,
      "column_keys": [],
    },
    {
      "requested_by": "bob",
      "department": "dept-a",
      "run_id": "33333333-3333-3333-3333-333333333333",
      "file_status": "READY",
      "__expired": false,
      "column_keys": ["amount"],
    },
    {
      "requested_by": "alice",
      "department": "dept-a",
      "run_id": "44444444-4444-4444-4444-444444444444",
      "file_status": "PENDING",
      "__expired": false,
      "column_keys": ["amount"],
    },
    {
      "requested_by": "alice",
      "department": "dept-a",
      "run_id": "55555555-5555-5555-5555-555555555555",
      "file_status": "READY",
      "__expired": false,
      "column_keys": [],
    },
  ]
  assert_eq(report_export_list_source_run_ids(a, rows), [
    "11111111-1111-1111-1111-111111111111",
    "55555555-5555-5555-5555-555555555555",
  ])
  // Expired exports (even with stored READY), non-owners and non-READY rows
  // never drive a source re-check; only legacy column exports need datasets.
  assert_eq(report_export_list_legacy_run_ids(a, rows), [
    "55555555-5555-5555-5555-555555555555",
  ])
}

///|
test "report export list prefetch queries stay single bound statements" {
  let runsSql = report_export_prefetch_runs_sql()
  assert_true(runsSql.contains("jsonb_object_agg(r.id::text, to_jsonb(r))"))
  assert_true(runsSql.contains("from bridge.report_runs r"))
  assert_true(runsSql.contains("jsonb_array_elements_text($1::jsonb->'ids')"))
  assert_true(runsSql.contains("::uuid"))
  assert_false(runsSql.contains(";"))
  let datasetsSql = report_export_prefetch_datasets_sql()
  assert_true(datasetsSql.contains("distinct on (d.run_id)"))
  assert_true(datasetsSql.contains("order by d.run_id, d.created_at desc"))
  assert_true(datasetsSql.contains("coalesce(d.expires_at<=now(),false)"))
  assert_true(datasetsSql.contains("from bridge.report_datasets d"))
  assert_true(datasetsSql.contains("jsonb_array_elements_text($1::jsonb->'ids')"))
  assert_false(datasetsSql.contains(";"))
}

///|
test "report export source memo reuses prefetched run and dataset rows" {
  let id = "11111111-1111-1111-1111-111111111111"
  let memo : Map[String, Json] = Map([])
  memo["runview:" + id] = { "id": id, "state": "COMPLETED" }
  memo["dataset:" + id] = { "run_id": id, "rows": [] }
  let row_ = report_export_run_view_memo(id, memo)
  assert_eq(s(row_, "id"), id)
  let dataset = report_export_dataset_row_memo(id, memo)
  assert_eq(s(dataset, "run_id"), id)
  // Missing prefetched rows keep the same 404 contract as the live lookup.
  let missing = "22222222-2222-2222-2222-222222222222"
  memo["runview:" + missing] = @json.null
  let rejected = try {
    ignore(report_export_run_view_memo(missing, memo))
    false
  } catch {
    Reject(404, code) => code == "REPORT_RUN_NOT_FOUND"
    _ => false
  }
  assert_true(rejected)
  // Invalid ids still fail before consulting the memo.
  let invalid = try {
    ignore(report_export_run_view_memo("not-a-uuid", memo))
    false
  } catch {
    Reject(404, code) => code == "REPORT_RUN_NOT_FOUND"
    _ => false
  }
  assert_true(invalid)
}
///|
test "report export list merges page and total into one SQL statement" {
  let predicate = report_export_list_status_predicate()
  let sql = report_export_list_sql(predicate)
  assert_false(sql.contains(";"))
  assert_true(sql.contains("with filtered as (select * from bridge.report_exports where "))
  assert_true(sql.contains("paged as (select * from filtered order by created_at desc limit ($1::jsonb->>'pageSize')::int offset ($1::jsonb->>'offset')::int)"))
  assert_true(sql.contains("'rows'"))
  assert_true(sql.contains("'total',(select count(*) from filtered)"))
  assert_true(sql.contains("jsonb_build_object('__expired',coalesce(e.expires_at<=now(),true))"))
  // The predicate and the exports table are each referenced once; both the
  // page and the total read from the shared materialized CTE.
  assert_eq(sql.split(predicate).collect().length(), 2)
  assert_eq(sql.split("from bridge.report_exports").collect().length(), 2)
  let mut depth = 0
  let mut balanced = true
  for c in sql {
    if c == '(' {
      depth += 1
    } else if c == ')' {
      depth -= 1
      if depth < 0 {
        balanced = false
      }
    }
  }
  assert_true(balanced && depth == 0)
}

///|
test "report export list reads rows and total from merged result" {
  let merged : Json = {
    "rows": [
      {
        "id": "e1",
        "file_status": "READY",
        "__expired": true,
        "run_id": "r1",
        "requested_by": "alice",
        "department": "dept-a",
        "created_at": "2026-01-01T00:00:00Z",
      },
    ],
    "total": 7,
  }
  let (rows, total) = report_export_list_rows_total(merged)
  assert_eq(rows.length(), 1)
  assert_eq(s(rows[0], "id"), "e1")
  assert_true(flag(rows[0], "__expired"))
  assert_eq(total, 7)
  let envelope = report_page_envelope(rows, total, 2, 20, "exports")
  assert_eq(n(envelope, "total"), 7)
  assert_eq(n(envelope, "page"), 2)
  assert_eq(arr(get(envelope, "items")).length(), 1)
  assert_eq(arr(get(envelope, "exports")).length(), 1)
  let (emptyRows, emptyTotal) = report_export_list_rows_total({
    "rows": [],
    "total": 0,
  })
  assert_eq(emptyRows.length(), 0)
  assert_eq(emptyTotal, 0)
}
