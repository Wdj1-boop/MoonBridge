///|
fn claim() -> Json raise {
  let candidate = db(
    (
      #|select to_jsonb(r)||jsonb_build_object('expired',coalesce(expires<=now(),false)) from bridge.resources r
      #|where (state in ('QUEUED','UNKNOWN') and due<=now() and (lease is null or lease<=now()))
      #|or (state in ('RUNNING','COMMITTING') and lease<=now())
      #|or (kind='operations' and state in ('PREVIEWED','PENDING_APPROVAL','APPROVED') and expires<=now())
      #|order by due,created limit 1 for update skip locked
    ),
  )
  if candidate == @json.null {
    return candidate
  }
  let state = s(candidate, "state")
  let result = get(candidate, "result")
  if state == "COMMITTING" {
    ignore(change(candidate, "UNKNOWN", result, "worker"))
    return @json.null
  }
  let writing = s(candidate, "kind") == "operations"
  if state != "UNKNOWN" {
    if flag(candidate, "expired") {
      ignore(change(candidate, "EXPIRED", result, "worker"))
      report_template_draft_sync_job_terminal(s(candidate, "id"))
      return @json.null
    }
    let valid = try {
      ignore(authorized(candidate))
      if writing {
        validate_commit(candidate)
      }
      true
    } catch {
      Reject(code, _) if code < 500 => false
      e => raise e
    }
    if !valid || n(candidate, "attempts") >= 3 {
      ignore(change(candidate, "INVALIDATED", result, "worker"))
      report_template_draft_sync_job_terminal(s(candidate, "id"))
      return @json.null
    }
  }
  let leased = db(
    (
      #|update bridge.resources r set fence=fence+1,attempts=attempts+1,lease=now()+case when capability='remote.scan' then interval '300 seconds' else interval '75 seconds' end
      #|where id=($1::jsonb->>'id')::uuid returning to_jsonb(r)
    ),
    args={ "id": s(candidate, "id") },
  )
  if state == "UNKNOWN" {
    return leased
  }
  change(
    leased,
    if writing {
      "COMMITTING"
    } else {
      "RUNNING"
    },
    result,
    "worker",
  )
}

///|
fn complete(job : Json, answer : Json) -> Json raise {
  let id = s(job, "id")
  let r = row(id)
  check(
    n(r, "fence") == n(job, "fence") && n(r, "rev") == n(job, "rev"),
    409,
    "STALE_WORK",
  )
  let op = s(r, "kind") == "operations"
  if op {
    let actual = if s(answer, "outcome") == "" {
      "UNKNOWN"
    } else {
      s(answer, "outcome")
    }
    let count = n(r, "attempts")
    let state = if actual == "UNKNOWN" && count >= 4 {
      "MANUAL_REQUIRED"
    } else {
      actual
    }
    let result = join(
      get(r, "result"),
      join(answer, {
        "outcome": state,
        "observations": count,
        "error": s(answer, "error"),
      }),
    )
    let delay = if env("MB_MODE") == "test" {
      1
    } else if count == 1 {
      5
    } else if count == 2 {
      30
    } else {
      120
    }
    return change(r, state, result, "worker", delay~)
  }
  let a = authorized(r) catch {
    Reject(code, reason) if code < 500 => {
      fail_orchestration(r, reason)
      return change(r, "INVALIDATED", @json.null, "worker")
    }
    e => raise e
  }
  if s(answer, "error") != "" {
    fail_orchestration(r, s(answer, "error"))
    let failed = change(r, "FAILED", answer, "worker")
    report_template_draft_sync_job_terminal(id)
    return failed
  }
  if s(r, "kind") == "runs" {
    return change(r, s(answer, "status"), answer, "worker")
  }
  let data = get(r, "data")
  let cfg = settings()
  let intent = join(data, {
    "jobId": id,
    "base": n(get(answer, "before"), "version"),
    "policy": n(cfg, "revision"),
    "erp": env("MB_ERP_ID"),
  })
  let expiry = str(db("select to_jsonb(now()+interval '10 minutes')"))
  let digest = preview_digest(join(r, { "expires": expiry }), intent, answer)
  let created = create_resource(
    a,
    definition(s(r, "capability"), department=s(r, "department")),
    "operations",
    "PREVIEWED",
    s(r, "target"),
    intent,
    result=answer,
    digest~,
    parent=s(data, "parent"),
  )
  change(r, "COMPLETED", { "operationId": s(created, "id") }, "worker")
}

///|
async fn deliver(endpoint : EventsEndpoint) -> Bool {
  if endpoint.url.is_empty() {
    return false
  }
  let ev = db(
    (
      #|with next as (select eid from bridge.outbox where delivered is null and not dead and due<=now()
      #|and (lease is null or lease<now()) order by due limit 1 for update skip locked)
      #|update bridge.outbox o set attempts=attempts+1,lease=now()+interval '30 seconds'
      #|from next,bridge.events e where o.eid=next.eid and o.eid=e.eid
      #|returning jsonb_build_object('eventId',e.eid,'action',e.action,'ref',e.ref,'at',e.at,'attempt',o.attempts)
    ),
  )
  if ev == @json.null {
    return false
  }
  let ok = try {
    let reply = post(endpoint.url, endpoint.token, ev)
    s(reply, "eventId") == s(ev, "eventId")
  } catch {
    _ => false
  }
  ignore(
    db(
      "update bridge.outbox set delivered=case when (x->>'ok')::boolean then now() end, dead=attempts>=8 and not (x->>'ok')::boolean,lease=null,due=now()+make_interval(secs=>least(1800,power(2,attempts)::int)) from (select $1::jsonb x)t where eid=(x->>'eventId')::uuid and attempts=(x->>'attempt')::int",
      args=join(ev, { "ok": ok }),
    ),
  )
  true
}

///|
async fn tick(endpoint : EventsEndpoint) -> Bool {
  let job = transaction(claim)
  if job == @json.null {
    return deliver(endpoint)
  }
  let id = s(job, "id")
  log_event(s(job, "state"), id)
  let timeout = if s(job, "capability") == "remote.scan" { 300000 } else if ["knowledge.index", "orchestration.run", "assistant.plan", "orchestration.plan", "report.generate", "dynamic.tool"].contains(s(job, "capability")) { 60000 } else { 30000 }
  let answer : Json = @async.with_timeout(timeout, () => {
    match s(job, "kind") {
      "runs" => execute_query(job)
      "jobs" => prepare(job)
      _ => observe(job)
    }
  }) catch {
    Reject(_, code) => { "error": code }
    e => {
      log_event("worker.exception." + e.to_string(), id)
      { "error": "TRANSPORT_FAILURE" }
    }
  }
  if @async.is_being_cancelled() {
    // Graceful shutdown cancelled the in-flight attempt; keep the durable
    // COMMITTING/UNKNOWN record for lease recovery instead of overwriting it
    // with a transport error that was caused by our own cancellation.
    return true
  }
  let result = transaction(() => complete(job, answer))
  log_event(s(result, "state"), id)
  true
}

///|
fn notify_overdue() -> Unit raise {
  ignore(db("delete from bridge.delegation_tokens where expires<now()-interval '1 day'"))
  ignore(
    db(
      (
        #|with due as (select id,case when updated < now()-interval '60 minutes' then 'case.escalate' else 'case.unclaimed' end as level
        #|from bridge.resources where state='MANUAL_REQUIRED' and updated < now()-interval '15 minutes' and
        #|(updated < now()-interval '60 minutes' or result->>'assignee' is null)),
        #|sent as (insert into bridge.notifications(resource,level) select id,level from due on conflict do nothing returning *)
        #|insert into bridge.events(actor,ref,action) select 'worker',resource::text,level from sent
      ),
    ),
  )
}

///|
pub async fn worker() -> Unit {
  check(
    env("MB_MODE") == "production" || env("MB_MODE") == "test",
    503,
    "MODE_REQUIRED",
  )
  vault_load_secrets()
  credential_key_load()
  model_env_validate()
  runtime_metadata_validate()
  ignore(cost_config())
  ignore(tool_promote_calls())
  let guardConfig = outbound_guard_config()
  let heartbeatTtl = worker_heartbeat_ttl_seconds()
  ignore(alert_thresholds())
  ignore(report_dataset_ttl_seconds())
  ignore(write_contract())
  alert_webhook_record_status() catch {
    _ => ()
  }
  ignore(alert_webhook_config())
  // Outbox event dispatch is optional, but a partial or malformed endpoint
  // must stop the Worker instead of silently dead-lettering every event.
  let eventsEndpoint = events_endpoint_config()
  ignore(remote_worker_endpoint_config())
  let otel = otel_config()
  erp_worker_config_validate()
  log_event("worker.start", s(settings(), "installation"))
  store_ready_mark()
  let workerId = match env("MB_WORKER_ID").trim() {
    "" => "worker-" + uuid()
    value => value.to_owned()
  }
  let workerVersion = build_version()
  @async.with_task_group(group => {
    // Heartbeat runs independently from task execution. A long-running job
    // must not silence the process heartbeat and falsely trigger
    // STALE_WORKERS.
    group.spawn_bg(no_wait=true, () => {
      while true {
        ignore(
          db(
            "insert into bridge.worker_heartbeats(id,version,seen_at) values($1::jsonb->>'id',$1::jsonb->>'version',now()) on conflict(id) do update set version=excluded.version,seen_at=now()",
            args={ "id": workerId, "version": workerVersion },
          ) catch {
            Reject(_, code) => {
              log_event("worker.heartbeat.error", code)
              @json.null
            }
            _ => {
              log_event("worker.heartbeat.error", "INTERNAL")
              @json.null
            }
          },
        )
        @async.sleep(WORKER_HEARTBEAT_INTERVAL_MS)
      }
    })
    // Alert delivery runs independently so a slow webhook endpoint cannot
    // delay task claiming or lease heartbeats.
    group.spawn_bg(no_wait=true, () => {
      while true {
        alert_dispatch_tick() catch {
          Reject(_, code) => log_event("alert.dispatch.error", code)
          _ => log_event("alert.dispatch.error", "INTERNAL")
        }
        @async.sleep(ALERT_DISPATCH_INTERVAL_MS)
      }
    })
    group.spawn_bg(no_wait=true, () => {
      while true {
        rag_vector_maintenance_tick() catch {
          Reject(_, code) => log_event("rag.vector.cleanup.error", code)
          _ => log_event("rag.vector.cleanup.error", "INTERNAL")
        }
        @async.sleep(RAG_VECTOR_CLEANUP_INTERVAL_MS)
      }
    })
    // Report export MinIO offload and expired object cleanup run on their own
    // coroutine so slow object storage never blocks task execution.
    group.spawn_bg(no_wait=true, () => {
      while true {
        report_object_storage_tick() catch {
          Reject(_, code) => log_event("report.export.storage.error", code)
          _ => log_event("report.export.storage.error", "INTERNAL")
        }
        @async.sleep(REPORT_OBJECT_STORAGE_INTERVAL_MS)
      }
    })
    // Periodic maintenance runs on its own scheduler coroutine. A long-running
    // job (up to 300 seconds for a remote scan) must not stall audit-chain
    // sealing, retention cleanup or overdue notifications. Each action is
    // synchronous inside its own transaction, so it never overlaps another
    // coroutine's transaction on the shared connection.
    group.spawn_bg(no_wait=true, () => {
      let mut last_notify = 0UL
      let mut lastReportScheduler = 0UL
      let mut lastGuardCleanup = 0UL
      let mut lastChainSeal = 0UL
      let mut lastAlertHistoryCleanup = 0UL
      let mut lastHeartbeatCleanup = 0UL
      while true {
        let now = @env.now()
        if maintenance_due(now, lastChainSeal, AUDIT_CHAIN_SEAL_INTERVAL_MS) {
          ignore(
            seal_audit_chain_batch() catch {
              Reject(_, code) => {
                log_event("audit.chain.seal.error", code)
                @json.null
              }
              _ => {
                log_event("audit.chain.seal.error", "INTERNAL")
                @json.null
              }
            },
          )
          lastChainSeal = @env.now()
        }
        if (guardConfig.shared_rate_limit || guardConfig.shared_circuit ||
          guardConfig.shared_bulkhead) &&
          maintenance_due(now, lastGuardCleanup, OUTBOUND_CLEANUP_INTERVAL_MS) {
          outbound_shared_cleanup() catch {
            Reject(_, code) => log_event("outbound.guard.cleanup.error", code)
            _ => log_event("outbound.guard.cleanup.error", "INTERNAL")
          }
          lastGuardCleanup = @env.now()
        }
        if maintenance_due(
          now,
          lastHeartbeatCleanup,
          WORKER_HEARTBEAT_PRUNE_INTERVAL_MS,
        ) {
          worker_heartbeat_prune(heartbeatTtl) catch {
            Reject(_, code) => log_event("worker.heartbeat.cleanup.error", code)
            _ => log_event("worker.heartbeat.cleanup.error", "INTERNAL")
          }
          lastHeartbeatCleanup = @env.now()
        }
        if maintenance_due(
          now,
          lastAlertHistoryCleanup,
          ALERT_HISTORY_CLEANUP_INTERVAL_MS,
        ) {
          alert_history_cleanup() catch {
            Reject(_, code) => log_event("alert.history.cleanup.error", code)
            _ => log_event("alert.history.cleanup.error", "INTERNAL")
          }
          lastAlertHistoryCleanup = @env.now()
        }
        if maintenance_due(now, last_notify, OVERDUE_NOTIFY_INTERVAL_MS) {
          notify_overdue() catch {
            _ => log_event("notify.failed", "store")
          }
          last_notify = @env.now()
        }
        if maintenance_due(now, lastReportScheduler, REPORT_SCHEDULER_INTERVAL_MS) {
          report_scheduler_tick() catch {
            Reject(_, code) => log_event("report.schedule.error", code)
            _ => log_event("report.schedule.error", "INTERNAL")
          }
          ignore(report_cleanup_expired()) catch {
            Reject(_, code) => log_event("report.retention.cleanup.error", code)
            _ => log_event("report.retention.cleanup.error", "INTERNAL")
          }
          lastReportScheduler = @env.now()
        }
        @async.sleep(WORKER_MAINTENANCE_TICK_MS)
      }
    })
    if !otel.endpoint.is_empty() {
      let otelConfig = otel
      group.spawn_bg(no_wait=true, () => {
        while true {
          otel_metrics_tick(otelConfig) catch {
            Reject(_, code) => log_event("otel.export.error", code)
            _ => log_event("otel.export.error", "INTERNAL")
          }
          @async.sleep(otelConfig.interval_ms)
        }
      })
    }
    let mut idle = 0
    while true {
      let result : (Bool, Int32) = try {
        (tick(eventsEndpoint), 0)
      } catch {
        Reject(_, code) => {
          log_event("worker.error", code)
          (false, 500)
        }
        _ => {
          log_event("worker.error", "INTERNAL")
          (false, 1000)
        }
      }
      let (worked, errorDelay) = result
      if errorDelay > 0 {
        idle = 0
        @async.sleep(errorDelay)
      } else if worked {
        idle = 0
      } else {
        idle += 1
        @async.sleep(worker_idle_sleep_ms(idle))
      }
    }
  })
}
