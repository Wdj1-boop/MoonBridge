///|
/// External alert notification channel.
///
/// The worker evaluates the same deterministic alert rules as the authorized
/// metrics endpoint and pushes firing episodes to an operator configured
/// webhook. Delivery state lives in `bridge.alert_deliveries` so:
///   - each active episode is delivered at most once (dedup survives worker
///     restarts and multiple workers);
///   - transient webhook failures retry with bounded exponential backoff and
///     stop after a fixed attempt budget instead of spinning forever;
///   - resolving an alert clears the episode so a later recurrence notifies
///     again with a fresh `notificationId`;
///   - malformed configuration fails closed at worker startup and never
///     silently disables monitoring.
const ALERT_WEBHOOK_MAX_ATTEMPTS : Int32 = 6

///|
priv struct AlertWebhookConfig {
  url : String
  token : String
}

///|
fn alert_webhook_token_valid(token : String) -> Bool {
  token.length() >= 24 &&
  token.length() <= 512 &&
  token.iter().all(c => c.to_int() > 32 && c.to_int() < 127)
}

///|
fn alert_webhook_url_valid(url : String) -> Bool {
  if url.contains("@") || url.contains("#") || url.contains("?") {
    return false
  }
  match parse_url_target(url) {
    Some(target) =>
      if target.scheme == "https" {
        !url_denies_loopback(target.host)
      } else if target.scheme == "http" {
        env("MB_MODE") == "test" &&
        target.port != 0 &&
        (target.host == "127.0.0.1" ||
        target.host == "localhost" ||
        target.host == "::1")
      } else {
        false
      }
    None => false
  }
}

///|
fn alert_webhook_token_source_configured() -> Bool {
  !env("MB_ALERT_WEBHOOK_TOKEN").trim().is_empty() ||
  !env("MB_ALERT_WEBHOOK_TOKEN_FILE").trim().is_empty()
}

///|
fn alert_webhook_config() -> AlertWebhookConfig raise {
  let url = env("MB_ALERT_WEBHOOK_URL").trim().to_owned()
  if url.is_empty() {
    // A token without an endpoint would silently disable external alerting.
    check(
      !alert_webhook_token_source_configured(),
      503,
      "ALERT_WEBHOOK_CONFIG_INVALID",
    )
    return { url: "", token: "" }
  }
  let token = env_secret(
    "MB_ALERT_WEBHOOK_TOKEN",
    "ALERT_WEBHOOK_CONFIG_INVALID",
  ).trim().to_owned()
  check(
    alert_webhook_url_valid(url) && alert_webhook_token_valid(token),
    503,
    "ALERT_WEBHOOK_CONFIG_INVALID",
  )
  { url: url, token: token }
}

///|
/// Non-secret status for operators: whether the webhook is configured and
/// whether its URL and token pass the same validation used by the worker.
fn alert_webhook_status_json(url : String, token : String) -> Json {
  let trimmed_url = url.trim().to_owned()
  if trimmed_url.is_empty() {
    return { "configured": false, "valid": true, "reason": "" }
  }
  if !alert_webhook_url_valid(trimmed_url) {
    return { "configured": true, "valid": false, "reason": "URL_INVALID" }
  }
  let trimmed_token = token.trim().to_owned()
  if !alert_webhook_token_valid(trimmed_token) {
    return { "configured": true, "valid": false, "reason": "TOKEN_INVALID" }
  }
  { "configured": true, "valid": true, "reason": "" }
}

///|
fn alert_webhook_config_status() -> Json {
  let url = env("MB_ALERT_WEBHOOK_URL")
  if url.trim().is_empty() {
    if alert_webhook_token_source_configured() {
      { "configured": false, "valid": false, "reason": "URL_REQUIRED" }
    } else {
      alert_webhook_status_json(url, "")
    }
  } else {
    let token : String = env_secret(
      "MB_ALERT_WEBHOOK_TOKEN",
      "ALERT_WEBHOOK_CONFIG_INVALID",
    ) catch {
      _ => ""
    }
    alert_webhook_status_json(url, token)
  }
}

///|
/// Worker-side view persisted into the database; API processes may have a
/// different environment (the webhook token is normally worker-only).
fn alert_webhook_status_view() -> Json raise {
  let stored = db("select alert_webhook from bridge.settings where id=true")
  match stored {
    { "configured": True, .. } | { "configured": False, .. } => stored
    _ => alert_webhook_config_status()
  }
}

///|
fn alert_webhook_record_status() -> Unit raise {
  let status = alert_webhook_config_status()
  ignore(
    db(
      (
        #|update bridge.settings set alert_webhook=$1::jsonb
        #|where id=true and alert_webhook is distinct from $1::jsonb
        #|returning id
      ),
      args={ "status": status },
    ),
  )
}

///|
fn alert_retry_delay_seconds(attempt : Int32) -> Int32 {
  let mut delay = 30
  let mut index = 1
  while index < attempt && delay < 1800 {
    delay = delay * 2
    index += 1
  }
  if delay > 1800 {
    1800
  } else {
    delay
  }
}

///|
fn alert_delivery_payload(alert : Json, episode : String, attempt : Int32) -> Json {
  {
    "format": "moonbridge-alert-notification/1",
    "notificationId": episode,
    "status": "firing",
    "code": s(alert, "code"),
    "severity": s(alert, "severity"),
    "metric": s(alert, "metric"),
    "value": get(alert, "value"),
    "threshold": get(alert, "threshold"),
    "message": s(alert, "message"),
    "attempt": alert_number(attempt.to_int64()),
  }
}

///|
fn alert_webhook_success(status : Int32) -> Bool {
  status >= 200 && status < 300
}

///|
/// Failure reason persisted for operators: `0` means the webhook could not be
/// reached or timed out, any other non-success status keeps the HTTP code.
fn alert_delivery_failure_code(status : Int32, attempt : Int32) -> String {
  if alert_webhook_success(status) {
    ""
  } else if attempt >= ALERT_WEBHOOK_MAX_ATTEMPTS {
    "DELIVERY_EXHAUSTED"
  } else if status == 0 {
    "DELIVERY_UNREACHABLE"
  } else {
    "DELIVERY_HTTP_\{status}"
  }
}

///|
async fn alert_webhook_status(
  config : AlertWebhookConfig,
  payload : Json,
) -> Int32 {
  try {
    @async.with_timeout(5000, () => {
      let proxy = outbound_proxy(OutboundService, config.url)
      let conn = @http.post_stream(config.url, headers={
        "Content-Type": "application/json",
        "Authorization": "Bearer " + config.token,
      }, proxy~)
      defer conn.close()
      conn.write(@utf8.encode(payload.stringify()))
      let response = conn.end_request()
      let mut consumed = 0
      while conn.read() is Some(chunk) {
        consumed += chunk.length()
        if consumed > 65536 {
          break
        }
      }
      response.code
    })
  } catch {
    _ => 0
  }
}

///|
fn alert_sync_deliveries(alerts : Array[Json]) -> Json raise {
  db(
    (
      #|with incoming as (
      #|  select e->>'code' as code, e->>'severity' as severity, e as payload
      #|  from jsonb_array_elements($1::jsonb->'alerts') e
      #|),
      #|upserted as (
      #|  insert into bridge.alert_deliveries as d(code,severity,active,payload,first_seen,last_seen,attempts,due,lease,notified_at,last_error)
      #|  select code,severity,true,payload,now(),now(),0,now(),null,null,null from incoming
      #|  on conflict(code) do update set
      #|    severity=excluded.severity,
      #|    active=true,
      #|    payload=excluded.payload,
      #|    last_seen=now(),
      #|    first_seen=case when d.active then d.first_seen else now() end,
      #|    episode=case when d.active then d.episode else gen_random_uuid() end,
      #|    attempts=case when d.active then d.attempts else 0 end,
      #|    due=case when d.active then d.due else now() end,
      #|    lease=case when d.active then d.lease else null end,
      #|    notified_at=case when d.active then d.notified_at else null end,
      #|    last_error=case when d.active then d.last_error else null end,
      #|    last_attempt_at=case when d.active then d.last_attempt_at else null end
      #|  returning 1
      #|),
      #|resolved as (
      #|  update bridge.alert_deliveries d set active=false,lease=null,last_seen=now()
      #|  where d.active and not exists(select 1 from incoming i where i.code=d.code)
      #|  returning d.code as code,d.episode as episode
      #|),
      #|resolved_history as (
      #|  insert into bridge.alert_delivery_history(code,episode,event,attempt)
      #|  select code,episode,'resolved',0 from resolved
      #|  returning 1
      #|)
      #|select jsonb_build_object(
      #|  'active',(select count(*) from upserted),
      #|  'resolved',(select count(*) from resolved)
      #|)
    ),
    args={ "alerts": Json::array(alerts) },
  )
}

///|
fn alert_claim_delivery() -> Json raise {
  db(
    (
      #|with next as (
      #|  select code from bridge.alert_deliveries
      #|  where active and notified_at is null and attempts<6
      #|  and due<=now() and (lease is null or lease<=now())
      #|  order by due,first_seen limit 1 for update skip locked
      #|)
      #|update bridge.alert_deliveries d
      #|set attempts=d.attempts+1,last_attempt_at=now(),lease=now()+interval '30 seconds'
      #|from next where d.code=next.code
      #|returning jsonb_build_object('code',d.code,'episode',d.episode::text,'severity',d.severity,'attempt',d.attempts,'payload',d.payload)
    ),
  )
}

///|
fn alert_finish_delivery(delivery : Json, ok : Bool, error : String) -> Json raise {
  let attempt = n(delivery, "attempt")
  let delay = alert_retry_delay_seconds(attempt)
  db(
    (
      #|update bridge.alert_deliveries set
      #|lease=null,
      #|notified_at=case when ($1::jsonb->>'ok')::boolean then now() else notified_at end,
      #|last_error=case when ($1::jsonb->>'ok')::boolean then null else $1::jsonb->>'error' end,
      #|due=case when ($1::jsonb->>'ok')::boolean then due else now()+make_interval(secs=>($1::jsonb->>'delay')::int) end
      #|where code=$1::jsonb->>'code' and attempts=($1::jsonb->>'attempt')::int and episode=($1::jsonb->>'episode')::uuid
      #|returning jsonb_build_object('code',code,'notified',notified_at is not null,'attempts',attempts,'lastError',last_error)
    ),
    args={
      "code": s(delivery, "code"),
      "episode": s(delivery, "episode"),
      "attempt": attempt,
      "ok": ok,
      "error": error,
      "delay": delay,
    },
  )
}

///|
fn alert_delivery_summary() -> Json raise {
  db(
    (
      #|select jsonb_build_object(
      #|  'active',count(*) filter (where active),
      #|  'pending',count(*) filter (where active and notified_at is null and attempts<6),
      #|  'delivered',count(*) filter (where active and notified_at is not null),
      #|  'exhausted',count(*) filter (where active and notified_at is null and attempts>=6),
      #|  'resolved24h',count(*) filter (where not active and last_seen >= now() - interval '24 hours'),
      #|  'delivered24h',count(*) filter (where notified_at >= now() - interval '24 hours'),
      #|  'failed24h',count(*) filter (where last_attempt_at >= now() - interval '24 hours' and last_error is not null),
      #|  'lastNotifiedAt',max(notified_at),
      #|  'lastAttemptAt',max(last_attempt_at)
      #|) from bridge.alert_deliveries
    ),
  )
}

///|
/// Event name persisted for one finished webhook attempt. Exhaustion keeps its
/// own event so operators can tell a retryable failure from an episode that
/// used up its whole retry budget.
fn alert_history_event_from_result(ok : Bool, attempt : Int32) -> String {
  if ok {
    "notified"
  } else if attempt >= ALERT_WEBHOOK_MAX_ATTEMPTS {
    "exhausted"
  } else {
    "failed"
  }
}

///|
/// Append one delivery event to the bounded history table. History is
/// observability data only, so callers log a write failure and keep delivering
/// instead of failing the alert tick.
fn alert_history_record(
  code : String,
  episode : String,
  event : String,
  attempt : Int32,
  error : String,
) -> Json raise {
  db(
    (
      #|insert into bridge.alert_delivery_history(code,episode,event,attempt,error)
      #|select $1::jsonb->>'code',($1::jsonb->>'episode')::uuid,$1::jsonb->>'event',
      #|  ($1::jsonb->>'attempt')::int,nullif($1::jsonb->>'error','')
      #|returning id
    ),
    args={
      "code": code,
      "episode": episode,
      "event": event,
      "attempt": attempt,
      "error": error,
    },
  )
}

///|
/// Keep the history bounded: drop events older than the 30 day retention
/// window in one bounded batch so an idle deployment cannot grow without limit.
fn alert_history_cleanup() -> Unit raise {
  ignore(
    db(
      (
        #|delete from bridge.alert_delivery_history
        #|where id in (
        #|  select id from bridge.alert_delivery_history
        #|  where at < now() - interval '30 days'
        #|  order by id limit 5000
        #|)
      ),
    ),
  )
}

///|
async fn alert_dispatch_tick() -> Unit {
  alert_webhook_record_status() catch {
    _ => ()
  }
  let config = alert_webhook_config()
  if config.url.is_empty() {
    return
  }
  let thresholds = alert_thresholds()
  let snapshot = join(metrics_snapshot(), model_cost_snapshot())
  let alerts = evaluate_alerts(snapshot, thresholds)
  ignore(alert_sync_deliveries(alerts))
  let mut delivered = 0
  while delivered < 7 {
    let delivery = alert_claim_delivery()
    if delivery == @json.null {
      break
    }
    let code = s(delivery, "code")
    let attempt = n(delivery, "attempt")
    let payload = alert_delivery_payload(
      get(delivery, "payload"),
      s(delivery, "episode"),
      attempt,
    )
    let status = alert_webhook_status(config, payload)
    let ok = alert_webhook_success(status)
    let failure = alert_delivery_failure_code(status, attempt)
    let finished = alert_finish_delivery(delivery, ok, failure)
    if finished != @json.null {
      let event = alert_history_event_from_result(ok, attempt)
      ignore(
        alert_history_record(
          code,
          s(delivery, "episode"),
          event,
          attempt,
          if ok { "" } else { failure },
        ) catch {
          _ => {
            log_event("alert.history.error", code)
            @json.null
          }
        },
      )
    }
    if ok {
      log_event("alert.notified", code)
    } else if attempt >= ALERT_WEBHOOK_MAX_ATTEMPTS {
      log_event("alert.delivery.exhausted", code)
    } else {
      log_event("alert.delivery.retry", code)
    }
    delivered += 1
  }
}
