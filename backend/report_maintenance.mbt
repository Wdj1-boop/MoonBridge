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
  if changedRuns + deletedDatasets + clearedExports > 0 {
    log_event("report.retention.cleanup", "runs=" + changedRuns.to_string() + ",datasets=" + deletedDatasets.to_string() + ",exports=" + clearedExports.to_string())
  }
  {
    "changedRuns": changedRuns,
    "deletedDatasets": deletedDatasets,
    "clearedExports": clearedExports,
  }
}
