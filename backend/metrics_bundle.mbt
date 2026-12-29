///|
/// Consolidated read backing `GET /api/v1/metrics`. It combines the runtime
/// snapshot, alert delivery summary, monthly model usage aggregate and stored
/// alert webhook status into one SQL statement so a console refresh (down to
/// every 5 seconds) costs one database round trip instead of four. Each nested
/// scalar subquery reuses the exact SQL builder of its standalone reader, so
/// the worker alert loop and this endpoint can never drift apart.
fn metrics_endpoint_sql(ttlSeconds : Int32) -> String raise {
  "select jsonb_build_object('snapshot',(" +
  metrics_snapshot_sql(ttlSeconds) +
  "),'alertDeliveries',(" +
  alert_delivery_summary_sql() +
  "),'modelUsage',(" +
  model_usage_sql() +
  "),'alertWebhook',(select alert_webhook from bridge.settings where id=true))"
}
