///|
/// Metrics snapshot query whose `workers` and `staleWorkers` fields only count
/// heartbeats inside the validated retention window, so rows of disappeared
/// instances are ignored even before the Worker prunes them.
fn metrics_snapshot_sql(ttlSeconds : Int32) -> String raise {
  let ttl = worker_heartbeat_ttl_sql(ttlSeconds)
  let stale = "interval '" + WORKER_HEARTBEAT_STALE_SECONDS.to_string() + " seconds'"
  "select jsonb_build_object('states',(select jsonb_object_agg(state,c) from(select state,count(*) c from bridge.resources group by state)t),'deadLetters',(select count(*) from bridge.outbox where dead),'oldestQueued',(select min(created) from bridge.resources where state='QUEUED'),'oldestQueuedAgeSeconds',(select coalesce(greatest(floor(extract(epoch from now()-min(created)))::bigint,0),0) from bridge.resources where state='QUEUED'),'oldestUnknown',(select min(updated) from bridge.resources where state in ('UNKNOWN','MANUAL_REQUIRED')),'oldestUnknownAgeSeconds',(select coalesce(greatest(floor(extract(epoch from now()-min(updated)))::bigint,0),0) from bridge.resources where state in ('UNKNOWN','MANUAL_REQUIRED')),'unresolved',(select count(*) from bridge.resources where state in ('UNKNOWN','MANUAL_REQUIRED')),'outboxBacklog',(select count(*) from bridge.outbox where delivered is null and not dead),'workers',(select coalesce(jsonb_agg(to_jsonb(w) order by id),'[]') from bridge.worker_heartbeats w where w.seen_at>=now()-" + ttl + "),'staleWorkers',(select count(*) from bridge.worker_heartbeats where seen_at<now()-" + stale + " and seen_at>=now()-" + ttl + "),'auditArchiveFailures',(select count(*) from bridge.audit_archive_runs where status='FAILED' and finished>now()-interval '24 hours'),'lastAuditArchive',(select to_jsonb(a) from bridge.audit_archive_runs a order by started desc limit 1),'auditChainEntries',(select coalesce((select entries from bridge.audit_chain_state where id=true),0)),'auditChainUnsealed',(select count(*) from bridge.events e where not exists(select 1 from bridge.audit_chain_entries c where c.event_seq=e.seq)),'auditChainOldestUnsealedAgeSeconds',(select coalesce(greatest(floor(extract(epoch from now()-min(e.at)))::bigint,0),0) from bridge.events e where not exists(select 1 from bridge.audit_chain_entries c where c.event_seq=e.seq)),'writes',(select writes from bridge.settings),'controls',(select jsonb_build_object('writes',writes,'stopNewTasks',stop_new_tasks,'stopNewDryrun',stop_new_dryrun,'capabilityWriteKills',capability_write_kills,'revision',revision) from bridge.settings))"
}

///|
/// Shared metrics snapshot used by the authorized metrics endpoint and the
/// worker alert dispatcher so alert evaluation always runs on the same data.
fn metrics_snapshot() -> Json raise {
  db(metrics_snapshot_sql(worker_heartbeat_ttl_seconds()))
}
