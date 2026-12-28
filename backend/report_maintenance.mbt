///| Physical retention cleanup for report datasets and export payloads.

///|
fn report_cleanup_expired() -> Json raise {
  let datasets = db(
    "with expired as (select id from bridge.report_datasets where expires_at<now()), changed as (update bridge.report_runs set state='EXPIRED',updated_at=now() where dataset_id in (select id from expired) and state in ('COMPLETED','PARTIAL') returning id), deleted as (delete from bridge.report_datasets where id in (select id from expired) returning id) select jsonb_build_object('changedRuns',(select count(*) from changed),'deletedDatasets',(select count(*) from deleted))",
  )
  let exports = db(
    "with cleared as (update bridge.report_exports set file_status='EXPIRED',content='',file_ref='' where expires_at<now() and (file_status='READY' or content<>'') returning id) select jsonb_build_object('clearedExports',(select count(*) from cleared))",
  )
  let changedRuns = n(datasets, "changedRuns")
  let deletedDatasets = n(datasets, "deletedDatasets")
  let clearedExports = n(exports, "clearedExports")
  let drafts = db(
    "with deleted as (delete from bridge.report_template_drafts d where d.expires_at<now() and d.template_id is null and not exists(select 1 from bridge.report_runs r where r.draft_id=d.id) returning id) select jsonb_build_object('deletedDrafts',(select count(*) from deleted))",
  )
  let deletedDrafts = n(drafts, "deletedDrafts")
  if changedRuns + deletedDatasets + clearedExports + deletedDrafts > 0 {
    log_event("report.retention.cleanup", "runs=" + changedRuns.to_string() + ",datasets=" + deletedDatasets.to_string() + ",exports=" + clearedExports.to_string() + ",drafts=" + deletedDrafts.to_string())
  }
  {
    "changedRuns": changedRuns,
    "deletedDatasets": deletedDatasets,
    "clearedExports": clearedExports,
    "deletedDrafts": deletedDrafts,
  }
}
