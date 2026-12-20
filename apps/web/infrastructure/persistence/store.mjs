import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { AsyncLocalStorage } from 'node:async_hooks';
import { resolveProjectFile } from '../../config/loader.mjs';
import { hashPassword, id, json, now, safeJson, sha256 } from '../../common/utils.mjs';

const TABLES = `
CREATE TABLE IF NOT EXISTS departments (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, name TEXT NOT NULL,
  parent_id VARCHAR(128), created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS users (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, username VARCHAR(190) NOT NULL UNIQUE,
  password_hash TEXT NOT NULL, display_name TEXT NOT NULL, department_id VARCHAR(128) NOT NULL,
  role VARCHAR(32) NOT NULL, active INTEGER NOT NULL DEFAULT 1, auth_epoch INTEGER NOT NULL DEFAULT 1,
  created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS sessions (
  token_hash VARCHAR(128) PRIMARY KEY, user_id VARCHAR(128) NOT NULL, auth_epoch INTEGER NOT NULL,
  expires_at TEXT NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS roles (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, code VARCHAR(128) NOT NULL,
  name VARCHAR(190) NOT NULL, description TEXT NOT NULL, level INTEGER NOT NULL,
  parent_role_id VARCHAR(128), built_in INTEGER NOT NULL DEFAULT 0, status VARCHAR(32) NOT NULL,
  permission_version INTEGER NOT NULL DEFAULT 1, created_by VARCHAR(128) NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
  UNIQUE(tenant_id, code)
);
CREATE TABLE IF NOT EXISTS permission_definitions (
  code VARCHAR(190) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, name VARCHAR(190) NOT NULL,
  domain VARCHAR(64) NOT NULL, resource VARCHAR(128) NOT NULL, action VARCHAR(64) NOT NULL,
  risk_level VARCHAR(16) NOT NULL, supported_scopes_json TEXT NOT NULL, delegable_by_json TEXT NOT NULL,
  menu_code VARCHAR(64), built_in INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE IF NOT EXISTS role_permissions (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, role_id VARCHAR(128) NOT NULL,
  permission_code VARCHAR(190) NOT NULL, effect VARCHAR(16) NOT NULL, constraints_json TEXT NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, UNIQUE(tenant_id, role_id, permission_code)
);
CREATE TABLE IF NOT EXISTS user_role_assignments (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, user_id VARCHAR(128) NOT NULL,
  role_id VARCHAR(128) NOT NULL, scope_type VARCHAR(32) NOT NULL, scope_id VARCHAR(128),
  valid_from TEXT NOT NULL, expires_at TEXT, assigned_by VARCHAR(128) NOT NULL,
  role_permission_version INTEGER NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS delegation_policies (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, name VARCHAR(190) NOT NULL,
  allowed_role_ids_json TEXT NOT NULL, allowed_permission_codes_json TEXT NOT NULL,
  max_scope VARCHAR(32) NOT NULL, max_role_level INTEGER NOT NULL, created_by VARCHAR(128) NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS department_managers (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, department_id VARCHAR(128) NOT NULL,
  user_id VARCHAR(128) NOT NULL, delegation_policy_id VARCHAR(128) NOT NULL,
  assigned_by VARCHAR(128) NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS permission_change_audits (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, actor_id VARCHAR(128) NOT NULL,
  target_type VARCHAR(64) NOT NULL, target_id VARCHAR(128) NOT NULL, department_id VARCHAR(128),
  before_json TEXT NOT NULL, after_json TEXT NOT NULL, request_id VARCHAR(128) NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS positions (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, code VARCHAR(128) NOT NULL,
  name VARCHAR(190) NOT NULL, department_id VARCHAR(128) NOT NULL, status VARCHAR(32) NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, UNIQUE(tenant_id, code)
);
CREATE TABLE IF NOT EXISTS position_roles (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, position_id VARCHAR(128) NOT NULL,
  role_id VARCHAR(128) NOT NULL, valid_from TEXT NOT NULL, expires_at TEXT,
  created_by VARCHAR(128) NOT NULL, created_at TEXT NOT NULL,
  UNIQUE(tenant_id, position_id, role_id)
);
CREATE TABLE IF NOT EXISTS user_org_assignments (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, user_id VARCHAR(128) NOT NULL,
  department_id VARCHAR(128) NOT NULL, position_id VARCHAR(128), is_primary INTEGER NOT NULL DEFAULT 0,
  valid_from TEXT NOT NULL, expires_at TEXT, assigned_by VARCHAR(128) NOT NULL,
  created_at TEXT NOT NULL, revoked_at TEXT
);
CREATE TABLE IF NOT EXISTS org_closure (
  tenant_id VARCHAR(128) NOT NULL, ancestor_id VARCHAR(128) NOT NULL, descendant_id VARCHAR(128) NOT NULL,
  depth INTEGER NOT NULL, PRIMARY KEY(tenant_id, ancestor_id, descendant_id)
);
CREATE TABLE IF NOT EXISTS role_interface_grants (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, role_id VARCHAR(128) NOT NULL,
  interface_code VARCHAR(190) NOT NULL, effect VARCHAR(16) NOT NULL, record_scope VARCHAR(32) NOT NULL,
  fields_json TEXT NOT NULL, custom_scope_json TEXT, valid_from TEXT NOT NULL, expires_at TEXT,
  status VARCHAR(32) NOT NULL, created_by VARCHAR(128) NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
  UNIQUE(tenant_id, role_id, interface_code)
);
CREATE TABLE IF NOT EXISTS iam_change_requests (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, request_type VARCHAR(64) NOT NULL,
  payload_json TEXT NOT NULL, reason TEXT NOT NULL, risk_level VARCHAR(16) NOT NULL,
  status VARCHAR(32) NOT NULL, requested_by VARCHAR(128) NOT NULL, reviewed_by VARCHAR(128),
  review_comment TEXT, created_at TEXT NOT NULL, reviewed_at TEXT
);
CREATE TABLE IF NOT EXISTS iam_sod_rules (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, code VARCHAR(128) NOT NULL,
  name VARCHAR(190) NOT NULL, left_permission_code VARCHAR(190) NOT NULL, right_permission_code VARCHAR(190) NOT NULL,
  enabled INTEGER NOT NULL DEFAULT 1, created_by VARCHAR(128) NOT NULL, created_at TEXT NOT NULL,
  UNIQUE(tenant_id, code)
);
CREATE TABLE IF NOT EXISTS model_providers (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, name TEXT NOT NULL,
  provider_type VARCHAR(64) NOT NULL, base_url TEXT NOT NULL, api_key_encrypted TEXT NOT NULL,
  default_model VARCHAR(190) NOT NULL, allowed_models_json TEXT NOT NULL, available_models_json TEXT NOT NULL,
  settings_json TEXT NOT NULL, status VARCHAR(32) NOT NULL, is_default INTEGER NOT NULL DEFAULT 0,
  health_status VARCHAR(32), health_error TEXT, health_at TEXT,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS services (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, code VARCHAR(128) NOT NULL UNIQUE,
  name TEXT NOT NULL, description TEXT NOT NULL, base_url TEXT, status VARCHAR(32) NOT NULL,
  sort_order INTEGER NOT NULL DEFAULT 100, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS service_modules (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, service_id VARCHAR(128) NOT NULL,
  code VARCHAR(128) NOT NULL, name TEXT NOT NULL, description TEXT NOT NULL,
  sort_order INTEGER NOT NULL DEFAULT 100, status VARCHAR(32) NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
  UNIQUE(service_id, code)
);
CREATE TABLE IF NOT EXISTS base_data (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, category VARCHAR(64) NOT NULL,
  code VARCHAR(128) NOT NULL, name TEXT NOT NULL, description TEXT NOT NULL,
  sort_order INTEGER NOT NULL DEFAULT 100, active INTEGER NOT NULL DEFAULT 1,
  built_in INTEGER NOT NULL DEFAULT 0, metadata_json TEXT NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
  UNIQUE(tenant_id, category, code)
);
CREATE TABLE IF NOT EXISTS interfaces (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, code VARCHAR(190) NOT NULL UNIQUE,
  name TEXT NOT NULL, resource_type VARCHAR(128) NOT NULL, action VARCHAR(64) NOT NULL,
  method VARCHAR(16) NOT NULL, path TEXT NOT NULL, risk VARCHAR(16) NOT NULL,
  enabled INTEGER NOT NULL DEFAULT 1, fields_json TEXT NOT NULL, connector_json TEXT NOT NULL,
  request_schema_json TEXT NOT NULL DEFAULT '{}', response_schema_json TEXT NOT NULL DEFAULT '{}',
  entity VARCHAR(64), operation VARCHAR(64), request_mapping_json TEXT, response_mapping_json TEXT,
  match_strategy VARCHAR(64), integration_enabled INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS permissions (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, interface_code VARCHAR(190) NOT NULL,
  subject_type VARCHAR(32) NOT NULL, subject_id VARCHAR(128) NOT NULL, effect VARCHAR(16) NOT NULL,
  record_scope VARCHAR(32) NOT NULL, fields_json TEXT NOT NULL, created_by VARCHAR(128),
  created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS records (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, resource_type VARCHAR(128) NOT NULL,
  title TEXT NOT NULL, content TEXT NOT NULL, department_id VARCHAR(128) NOT NULL,
  status VARCHAR(64) NOT NULL, owner TEXT, version INTEGER NOT NULL DEFAULT 1,
  created_by VARCHAR(128) NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
  deleted_at TEXT
);
CREATE TABLE IF NOT EXISTS agents (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, name TEXT NOT NULL,
  role VARCHAR(64) NOT NULL, description TEXT NOT NULL, department_id VARCHAR(128) NOT NULL,
  owner_user_id VARCHAR(128) NOT NULL, status VARCHAR(32) NOT NULL, version INTEGER NOT NULL DEFAULT 1,
  config_json TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS agent_runs (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, agent_id VARCHAR(128) NOT NULL,
  initiated_by VARCHAR(128) NOT NULL, template VARCHAR(64) NOT NULL, input_json TEXT NOT NULL,
  plan_json TEXT NOT NULL, shared_state_json TEXT NOT NULL, status VARCHAR(32) NOT NULL,
  current_step VARCHAR(128), error TEXT, evidence_key TEXT, created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL, completed_at TEXT
);
CREATE TABLE IF NOT EXISTS outbox_events (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, event_type VARCHAR(190) NOT NULL,
  payload_json TEXT NOT NULL, status VARCHAR(32) NOT NULL, attempts INTEGER NOT NULL DEFAULT 0,
  available_at TEXT NOT NULL, locked_by VARCHAR(128), locked_until TEXT, last_error TEXT,
  created_at TEXT NOT NULL, published_at TEXT
);
CREATE TABLE IF NOT EXISTS audit_chain_state (
  tenant_id VARCHAR(128) PRIMARY KEY, sequence INTEGER NOT NULL DEFAULT 0, last_hash TEXT
);
CREATE TABLE IF NOT EXISTS audits (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, request_id VARCHAR(128) NOT NULL,
  actor_type VARCHAR(32) NOT NULL, actor_id VARCHAR(128) NOT NULL, agent_id VARCHAR(128),
  run_id VARCHAR(128), step_id VARCHAR(128), interface_code VARCHAR(190), action VARCHAR(64),
  resource_id VARCHAR(128), decision VARCHAR(32) NOT NULL, reason TEXT NOT NULL,
  details_json TEXT NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS idempotency (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, actor_id VARCHAR(128) NOT NULL,
  interface_code VARCHAR(190) NOT NULL, key VARCHAR(190) NOT NULL, request_hash VARCHAR(128) NOT NULL,
  response_json TEXT NOT NULL, created_at TEXT NOT NULL,
  UNIQUE(actor_id, interface_code, key)
);
CREATE TABLE IF NOT EXISTS operations (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, interface_code VARCHAR(190) NOT NULL,
  request_json TEXT NOT NULL, state VARCHAR(32) NOT NULL, response_json TEXT,
  error TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS operation_approvals (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, operation_id VARCHAR(128) NOT NULL,
  approver_id VARCHAR(128) NOT NULL, decision VARCHAR(16) NOT NULL, params_hash VARCHAR(128) NOT NULL,
  base_version INTEGER NOT NULL, comment TEXT, created_at TEXT NOT NULL,
  UNIQUE(tenant_id, operation_id, approver_id)
);
CREATE TABLE IF NOT EXISTS knowledge_bases (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, name VARCHAR(190) NOT NULL,
  description TEXT NOT NULL, department_id VARCHAR(128) NOT NULL, owner_user_id VARCHAR(128) NOT NULL,
  embedding_provider_id VARCHAR(128) NOT NULL, embedding_model VARCHAR(190) NOT NULL, embedding_dimension INTEGER,
  vector_provider VARCHAR(32) NOT NULL, status VARCHAR(32) NOT NULL, remote_content_policy VARCHAR(32) NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS knowledge_documents (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, knowledge_base_id VARCHAR(128) NOT NULL,
  file_name VARCHAR(500) NOT NULL, mime_type VARCHAR(190), file_size INTEGER NOT NULL, checksum VARCHAR(128) NOT NULL,
  storage_key VARCHAR(1000) NOT NULL, parser VARCHAR(64), parser_status VARCHAR(32) NOT NULL,
  active_chunk_set_id VARCHAR(128), created_by VARCHAR(128) NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS knowledge_chunk_sets (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, document_id VARCHAR(128) NOT NULL,
  knowledge_base_id VARCHAR(128) NOT NULL, strategy VARCHAR(32) NOT NULL, strategy_config_json TEXT NOT NULL,
  embedding_provider_id VARCHAR(128) NOT NULL, embedding_model VARCHAR(190) NOT NULL, embedding_dimension INTEGER,
  status VARCHAR(32) NOT NULL, chunk_count INTEGER NOT NULL, vector_count INTEGER NOT NULL, error TEXT,
  created_at TEXT NOT NULL, activated_at TEXT
);
CREATE TABLE IF NOT EXISTS knowledge_chunks (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, chunk_set_id VARCHAR(128) NOT NULL,
  document_id VARCHAR(128) NOT NULL, knowledge_base_id VARCHAR(128) NOT NULL, ordinal INTEGER NOT NULL,
  content TEXT NOT NULL, content_hash VARCHAR(128) NOT NULL, heading_path TEXT, char_count INTEGER NOT NULL,
  created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS knowledge_ingest_jobs (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, knowledge_base_id VARCHAR(128) NOT NULL,
  document_id VARCHAR(128) NOT NULL, chunk_set_id VARCHAR(128), status VARCHAR(32) NOT NULL,
  current_stage VARCHAR(64) NOT NULL, total_chunks INTEGER NOT NULL, processed_chunks INTEGER NOT NULL,
  error TEXT, created_by VARCHAR(128) NOT NULL, created_at TEXT NOT NULL, started_at TEXT, completed_at TEXT
);
CREATE TABLE IF NOT EXISTS integration_auth_profiles (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, service_id VARCHAR(128) NOT NULL,
  type VARCHAR(64) NOT NULL, config_json TEXT NOT NULL, built_in INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS integration_credentials (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, user_id VARCHAR(128) NOT NULL,
  service_id VARCHAR(128) NOT NULL, auth_profile_id VARCHAR(128) NOT NULL,
  username_encrypted TEXT, password_encrypted TEXT, token_encrypted TEXT, token_expires_at TEXT,
  status VARCHAR(32) NOT NULL, last_test_status VARCHAR(32), last_tested_at TEXT,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS integration_runs (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, user_id VARCHAR(128) NOT NULL,
  agent_id VARCHAR(128) NOT NULL, ai_run_id VARCHAR(128), goal TEXT NOT NULL, goal_spec_json TEXT NOT NULL, plan_json TEXT NOT NULL,
  status VARCHAR(32) NOT NULL, result_json TEXT, error TEXT, created_at TEXT NOT NULL,
  started_at TEXT, completed_at TEXT
);
CREATE TABLE IF NOT EXISTS integration_steps (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, run_id VARCHAR(128) NOT NULL,
  capability_id VARCHAR(128) NOT NULL, service_id VARCHAR(128) NOT NULL, interface_code VARCHAR(190) NOT NULL,
  name VARCHAR(190) NOT NULL, depends_on_json TEXT NOT NULL, input_json TEXT NOT NULL,
  status VARCHAR(32) NOT NULL, attempts INTEGER NOT NULL, output_json TEXT, error TEXT,
  request_evidence_json TEXT, response_evidence_json TEXT, started_at TEXT, completed_at TEXT
);
CREATE TABLE IF NOT EXISTS knowledge_links (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, knowledge_base_id VARCHAR(128) NOT NULL,
  document_id VARCHAR(128), chunk_set_id VARCHAR(128), service_id VARCHAR(128) NOT NULL,
  module_id VARCHAR(128), interface_id VARCHAR(128), relation_type VARCHAR(64) NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS ai_sessions (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, project_id VARCHAR(128) NOT NULL,
  user_id VARCHAR(128) NOT NULL, agent_id VARCHAR(128) NOT NULL, knowledge_base_ids_json TEXT NOT NULL,
  title VARCHAR(500) NOT NULL, status VARCHAR(32) NOT NULL, current_goal TEXT, latest_summary_id VARCHAR(128),
  last_compressed_message_id VARCHAR(128), context_version INTEGER NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
  routing_mode VARCHAR(32) NOT NULL DEFAULT 'manual', routing_reason TEXT
);
CREATE TABLE IF NOT EXISTS ai_messages (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, session_id VARCHAR(128) NOT NULL,
  role VARCHAR(32) NOT NULL, content TEXT NOT NULL, status VARCHAR(32) NOT NULL, run_id VARCHAR(128),
  token_count INTEGER NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS ai_runs (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, session_id VARCHAR(128) NOT NULL,
  message_id VARCHAR(128) NOT NULL, agent_id VARCHAR(128) NOT NULL, project_id VARCHAR(128) NOT NULL,
  initiated_by VARCHAR(128) NOT NULL, status VARCHAR(32) NOT NULL, current_stage VARCHAR(64) NOT NULL,
  context_snapshot_id VARCHAR(128), retrieval_run_id VARCHAR(128), model_provider_id VARCHAR(128), model VARCHAR(190),
  error TEXT, created_at TEXT NOT NULL, started_at TEXT, completed_at TEXT
);
CREATE TABLE IF NOT EXISTS ai_run_events (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, run_id VARCHAR(128) NOT NULL,
  stage VARCHAR(64) NOT NULL, event_type VARCHAR(64) NOT NULL, payload_json TEXT NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS context_segments (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, session_id VARCHAR(128) NOT NULL,
  start_message_id VARCHAR(128) NOT NULL, end_message_id VARCHAR(128) NOT NULL, message_count INTEGER NOT NULL,
  original_token_count INTEGER NOT NULL, status VARCHAR(32) NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS context_summaries (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, segment_id VARCHAR(128) NOT NULL,
  session_id VARCHAR(128) NOT NULL, level INTEGER NOT NULL, summary_text TEXT NOT NULL,
  key_facts_json TEXT NOT NULL, open_tasks_json TEXT NOT NULL, citations_json TEXT NOT NULL,
  token_count INTEGER NOT NULL, summary_model VARCHAR(190) NOT NULL, source_hash VARCHAR(128) NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS memory_objects (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, session_id VARCHAR(128) NOT NULL,
  project_id VARCHAR(128) NOT NULL, object_type VARCHAR(64) NOT NULL, canonical_key VARCHAR(500) NOT NULL,
  aliases_json TEXT NOT NULL, value_json TEXT NOT NULL, source_message_ids_json TEXT NOT NULL,
  confidence REAL NOT NULL, sensitivity VARCHAR(32) NOT NULL, status VARCHAR(32) NOT NULL,
  occurrence_count INTEGER NOT NULL, hit_count INTEGER NOT NULL, first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL, expires_at TEXT NOT NULL, version INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS context_snapshots (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, run_id VARCHAR(128) NOT NULL,
  session_id VARCHAR(128) NOT NULL, policy_snapshot_json TEXT NOT NULL, recent_message_ids_json TEXT NOT NULL,
  summary_ids_json TEXT NOT NULL, memory_object_ids_json TEXT NOT NULL, retrieval_item_ids_json TEXT NOT NULL,
  tool_versions_json TEXT NOT NULL, token_budget_json TEXT NOT NULL, prompt_text TEXT NOT NULL,
  context_hash VARCHAR(128) NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS retrieval_runs (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, run_id VARCHAR(128) NOT NULL,
  knowledge_base_id VARCHAR(128) NOT NULL, query TEXT NOT NULL, model VARCHAR(190) NOT NULL,
  total_candidates INTEGER NOT NULL, rerank_status VARCHAR(32) NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS retrieval_items (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, retrieval_run_id VARCHAR(128) NOT NULL,
  chunk_id VARCHAR(128) NOT NULL, document_id VARCHAR(128) NOT NULL, vector_score REAL NOT NULL,
  keyword_score REAL NOT NULL, rerank_score REAL NOT NULL, final_rank INTEGER NOT NULL,
  content_snapshot TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tool_definitions (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, project_id VARCHAR(128) NOT NULL,
  tool_key VARCHAR(190) NOT NULL, version INTEGER NOT NULL, name VARCHAR(190) NOT NULL, description TEXT NOT NULL,
  manifest_json TEXT NOT NULL, manifest_hash VARCHAR(128) NOT NULL, input_schema_json TEXT NOT NULL,
  output_schema_json TEXT NOT NULL, connector_json TEXT NOT NULL, risk_level VARCHAR(32) NOT NULL,
  scope VARCHAR(32) NOT NULL, status VARCHAR(32) NOT NULL, created_by_agent_id VARCHAR(128),
  created_by_user_id VARCHAR(128) NOT NULL, approved_by VARCHAR(128), approved_at TEXT,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tool_usage_events (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, tool_id VARCHAR(128) NOT NULL,
  session_id VARCHAR(128), run_id VARCHAR(128), agent_id VARCHAR(128) NOT NULL, user_id VARCHAR(128) NOT NULL,
  status VARCHAR(32) NOT NULL, latency_ms INTEGER NOT NULL, idempotency_key VARCHAR(190),
  error_code VARCHAR(128), created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tool_usage_stats (
  tool_id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, project_id VARCHAR(128) NOT NULL,
  window_start TEXT NOT NULL, call_count INTEGER NOT NULL, success_count INTEGER NOT NULL,
  failure_count INTEGER NOT NULL, denied_count INTEGER NOT NULL, distinct_session_count INTEGER NOT NULL,
  distinct_user_count INTEGER NOT NULL, avg_latency_ms REAL NOT NULL, last_used_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tool_upgrade_records (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, tool_id VARCHAR(128) NOT NULL,
  from_status VARCHAR(32) NOT NULL, to_status VARCHAR(32) NOT NULL, from_version INTEGER NOT NULL,
  to_version INTEGER NOT NULL, trigger_snapshot_json TEXT NOT NULL, requested_by VARCHAR(128) NOT NULL,
  reviewed_by VARCHAR(128), review_comment TEXT, created_at TEXT NOT NULL, reviewed_at TEXT
);
CREATE TABLE IF NOT EXISTS knowledge_vectors (
  chunk_id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, model VARCHAR(190) NOT NULL,
  dimension INTEGER NOT NULL, vector_json TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS vectors (
  record_id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, model VARCHAR(190) NOT NULL,
  vector_json TEXT NOT NULL, updated_at TEXT NOT NULL
);
`;

function assertStatusTable(table) {
  if (!['agent_runs', 'operations', 'outbox_events'].includes(table)) throw new Error('Unsupported status table');
}

export class Store {
  constructor(databaseConfig) {
    this.config = databaseConfig;
    this.provider = databaseConfig.provider;
    this.client = null; this.transactionContext = new AsyncLocalStorage(); this.transactionQueue = Promise.resolve();
  }

  async init() {
    if (this.provider === 'sqlite') {
      const file = resolveProjectFile(this.config.file);
      fs.mkdirSync(path.dirname(file), { recursive: true });
      this.client = new DatabaseSync(file);
      this.client.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;');
      this.file = file;
    } else if (this.provider === 'postgres') {
      let pg;
      try { pg = await import('pg'); } catch { throw new Error('PostgreSQL provider 需要安装可选依赖：npm install pg'); }
      this.client = new pg.Client({
        host: this.config.host, port: Number(this.config.port), database: this.config.database,
        user: this.config.user, password: this.config.password, ssl: this.config.ssl || undefined,
        connectionTimeoutMillis: Number(this.config.connectionTimeoutMillis),
      });
      await this.client.connect();
    } else if (this.provider === 'mysql') {
      let mysql;
      try { mysql = await import('mysql2/promise'); } catch { throw new Error('MySQL provider 需要安装可选依赖：npm install mysql2'); }
      this.client = await mysql.createConnection({
        host: this.config.host, port: Number(this.config.port), database: this.config.database,
        user: this.config.user, password: this.config.password,
        connectTimeout: Number(this.config.connectionTimeoutMillis),
      });
    } else throw new Error(`Unsupported database provider: ${this.provider}`);
    await this.migrate();
    return this;
  }

  async migrate() {
    for (const statement of TABLES.split(';').map(item => item.trim()).filter(Boolean)) await this.execute(statement);
    for (const column of ['service_id', 'module_id']) {
      try { await this.execute(`ALTER TABLE interfaces ADD COLUMN ${column} VARCHAR(128)`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [{ column: 'entity', definition: 'VARCHAR(64)' }, { column: 'operation', definition: 'VARCHAR(64)' }, { column: 'request_mapping_json', definition: 'TEXT' }, { column: 'response_mapping_json', definition: 'TEXT' }, { column: 'match_strategy', definition: 'VARCHAR(64)' }, { column: 'integration_enabled', definition: 'INTEGER NOT NULL DEFAULT 0' }]) {
      try { await this.execute(`ALTER TABLE interfaces ADD COLUMN ${change.column} ${change.definition}`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [{ column: 'request_schema_json', definition: "TEXT NOT NULL DEFAULT '{}'" }, { column: 'response_schema_json', definition: "TEXT NOT NULL DEFAULT '{}'" }]) {
      try { await this.execute(`ALTER TABLE interfaces ADD COLUMN ${change.column} ${change.definition}`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [
      { column: 'worker_id', definition: 'VARCHAR(128)' },
      { column: 'lease_expires_at', definition: 'TEXT' },
      { column: 'fencing_token', definition: 'INTEGER NOT NULL DEFAULT 0' },
      { column: 'attempt', definition: 'INTEGER NOT NULL DEFAULT 0' },
    ]) {
      try { await this.execute(`ALTER TABLE agent_runs ADD COLUMN ${change.column} ${change.definition}`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [
      { column: 'org_type', definition: "VARCHAR(32) NOT NULL DEFAULT 'department'" }, { column: 'code', definition: 'VARCHAR(128)' },
      { column: 'status', definition: "VARCHAR(32) NOT NULL DEFAULT 'active'" }, { column: 'path', definition: 'TEXT' },
      { column: 'depth', definition: 'INTEGER NOT NULL DEFAULT 0' }, { column: 'version', definition: 'INTEGER NOT NULL DEFAULT 1' },
      { column: 'updated_at', definition: 'TEXT' },
    ]) {
      try { await this.execute(`ALTER TABLE departments ADD COLUMN ${change.column} ${change.definition}`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [{ column: 'custom_scope_json', definition: 'TEXT' }]) {
      try { await this.execute(`ALTER TABLE permissions ADD COLUMN ${change.column} TEXT`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [{ column: 'deleted_previous_status', definition: 'VARCHAR(64)' }]) {
      try { await this.execute('ALTER TABLE records ADD COLUMN deleted_previous_status VARCHAR(64)'); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [{ column: 'chain_sequence', definition: 'INTEGER' }, { column: 'previous_hash', definition: 'VARCHAR(128)' }, { column: 'entry_hash', definition: 'VARCHAR(128)' }]) {
      try { await this.execute(`ALTER TABLE audits ADD COLUMN ${change.column} ${change.definition}`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [{ column: 'last_operation_id', definition: 'VARCHAR(128)' }]) {
      try { await this.execute('ALTER TABLE records ADD COLUMN last_operation_id VARCHAR(128)'); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [
      { column: 'dry_run_id', definition: 'VARCHAR(128)' }, { column: 'user_id', definition: 'VARCHAR(128)' },
      { column: 'agent_id', definition: 'VARCHAR(128)' }, { column: 'request_hash', definition: 'VARCHAR(128)' },
      { column: 'base_version', definition: 'INTEGER' }, { column: 'risk_level', definition: 'VARCHAR(16)' },
      { column: 'department_id', definition: 'VARCHAR(128)' }, { column: 'contract_version', definition: 'TEXT' },
      { column: 'auth_epoch', definition: 'INTEGER' }, { column: 'agent_version', definition: 'INTEGER' },
      { column: 'approval_id', definition: 'VARCHAR(128)' }, { column: 'expires_at', definition: 'TEXT' },
      { column: 'preview_json', definition: 'TEXT' }, { column: 'idempotency_key', definition: 'VARCHAR(190)' },
      { column: 'reconciliation_json', definition: 'TEXT' }, { column: 'compensation_of', definition: 'VARCHAR(128)' }, { column: 'compensation_id', definition: 'VARCHAR(128)' },
    ]) {
      try { await this.execute(`ALTER TABLE operations ADD COLUMN ${change.column} ${change.definition}`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [{ column: 'ai_run_id', definition: 'VARCHAR(128)' }]) {
      try { await this.execute(`ALTER TABLE integration_runs ADD COLUMN ${change.column} ${change.definition}`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    for (const change of [{ column: 'routing_mode', definition: "VARCHAR(32) NOT NULL DEFAULT 'manual'" }, { column: 'routing_reason', definition: 'TEXT' }]) {
      try { await this.execute(`ALTER TABLE ai_sessions ADD COLUMN ${change.column} ${change.definition}`); }
      catch (error) { if (!/duplicate|already exists/i.test(error.message)) throw error; }
    }
    const indexes = [
      'CREATE INDEX IF NOT EXISTS idx_records_scope ON records(tenant_id, resource_type, department_id, deleted_at)',
      'CREATE INDEX IF NOT EXISTS idx_permissions_subject ON permissions(tenant_id, interface_code, subject_type, subject_id)',
      'CREATE INDEX IF NOT EXISTS idx_role_assignments_user ON user_role_assignments(tenant_id, user_id, role_id)',
      'CREATE INDEX IF NOT EXISTS idx_role_permissions_role ON role_permissions(tenant_id, role_id, permission_code)',
      'CREATE INDEX IF NOT EXISTS idx_department_managers_user ON department_managers(tenant_id, user_id, department_id)',
      'CREATE INDEX IF NOT EXISTS idx_permission_changes_target ON permission_change_audits(tenant_id, target_type, target_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_audits_time ON audits(tenant_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_outbox_dispatch ON outbox_events(status, available_at, locked_until)',
      'CREATE INDEX IF NOT EXISTS idx_runs_status ON agent_runs(tenant_id, status, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_runs_lease ON agent_runs(status, lease_expires_at)',
      'CREATE INDEX IF NOT EXISTS idx_operations_state ON operations(tenant_id, state, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_operation_approvals ON operation_approvals(tenant_id, operation_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_knowledge_documents_base ON knowledge_documents(tenant_id, knowledge_base_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_knowledge_chunks_set ON knowledge_chunks(tenant_id, chunk_set_id, ordinal)',
      'CREATE INDEX IF NOT EXISTS idx_knowledge_jobs_status ON knowledge_ingest_jobs(tenant_id, status, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_ai_messages_session ON ai_messages(tenant_id, session_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_ai_runs_session ON ai_runs(tenant_id, session_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_memory_session ON memory_objects(tenant_id, session_id, canonical_key)',
      'CREATE INDEX IF NOT EXISTS idx_tool_usage_tool ON tool_usage_events(tenant_id, tool_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_integration_runs_user ON integration_runs(tenant_id, user_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_integration_runs_ai ON integration_runs(tenant_id, ai_run_id)',
      'CREATE INDEX IF NOT EXISTS idx_integration_steps_run ON integration_steps(tenant_id, run_id, status)',
    ];
    for (const sql of indexes) {
      if (this.provider === 'mysql') {
        try { await this.execute(sql.replace(' IF NOT EXISTS', '')); } catch (error) { if (!/Duplicate key name/i.test(error.message)) throw error; }
      } else await this.execute(sql);
    }
  }

  convert(sql) {
    if (this.provider !== 'postgres') return sql;
    let index = 0;
    return sql.replace(/\?/g, () => `$${++index}`);
  }

  async all(sql, params = []) {
    if (this.provider === 'sqlite') return this.client.prepare(sql).all(...params);
    if (this.provider === 'postgres') return (await this.client.query(this.convert(sql), params)).rows;
    return (await this.client.query(sql, params))[0];
  }

  async get(sql, params = []) { return (await this.all(sql, params))[0] ?? null; }

  async execute(sql, params = []) {
    if (this.provider === 'sqlite') return this.client.prepare(sql).run(...params);
    if (this.provider === 'postgres') return this.client.query(this.convert(sql), params);
    return (await this.client.query(sql, params))[0];
  }

  affected(result) { return Number(result?.changes ?? result?.rowCount ?? result?.affectedRows ?? 0); }

  async insert(table, values, ignore = false) {
    const columns = Object.keys(values);
    const placeholders = columns.map(() => '?').join(',');
    let sql;
    if (this.provider === 'mysql') sql = `INSERT ${ignore ? 'IGNORE ' : ''}INTO ${table} (${columns.join(',')}) VALUES (${placeholders})`;
    else sql = `INSERT INTO ${table} (${columns.join(',')}) VALUES (${placeholders})${ignore ? ' ON CONFLICT DO NOTHING' : ''}`;
    return this.execute(sql, Object.values(values));
  }

  async upsert(table, values, conflictKey = 'id') {
    const columns = Object.keys(values);
    const placeholders = columns.map(() => '?').join(',');
    const changes = columns.filter(column => column !== 'id');
    let sql;
    if (this.provider === 'mysql') sql = `INSERT INTO ${table} (${columns.join(',')}) VALUES (${placeholders}) ON DUPLICATE KEY UPDATE ${changes.map(column => `${column}=VALUES(${column})`).join(',')}`;
    else sql = `INSERT INTO ${table} (${columns.join(',')}) VALUES (${placeholders}) ON CONFLICT(${conflictKey}) DO UPDATE SET ${changes.map(column => `${column}=excluded.${column}`).join(',')}`;
    return this.execute(sql, Object.values(values));
  }

  async update(table, key, patch) {
    const columns = Object.keys(patch);
    await this.execute(`UPDATE ${table} SET ${columns.map(column => `${column}=?`).join(',')} WHERE id=?`, [...Object.values(patch), key]);
  }

  async transaction(callback) {
    if (this.transactionContext.getStore()) return callback();
    const run = async () => this.transactionContext.run(true, async () => {
      await this.execute('BEGIN');
      try { const value = await callback(); await this.execute('COMMIT'); return value; }
      catch (error) { await this.execute('ROLLBACK'); throw error; }
    });
    const result = this.transactionQueue.then(run, run);
    this.transactionQueue = result.then(() => undefined, () => undefined);
    return result;
  }

  async seed(bootstrap) {
    const timestamp = now();
    for (const item of bootstrap.services ?? []) await this.insert('services', {
      id: item.id, tenant_id: 'default', code: item.code, name: item.name, description: item.description ?? '',
      base_url: item.baseUrl ?? '', status: item.status ?? 'active', sort_order: item.sortOrder ?? 100,
      created_at: timestamp, updated_at: timestamp,
    }, true);
    await this.execute("UPDATE services SET name='ERP 业务系统', description='客户、订单、出货与财务等 ERP 实时业务接口服务，可替换为实际企业 ERP 系统' WHERE id='service-legacy' AND name='老系统导入服务'");
    for (const item of bootstrap.modules ?? []) await this.insert('service_modules', {
      id: item.id, tenant_id: 'default', service_id: item.serviceId, code: item.code, name: item.name,
      description: item.description ?? '', sort_order: item.sortOrder ?? 100, status: item.status ?? 'active',
      created_at: timestamp, updated_at: timestamp,
    }, true);
    for (const item of bootstrap.baseData ?? []) await this.insert('base_data', {
      id: item.id ?? `base_${item.category}_${item.code}`, tenant_id: 'default', category: item.category,
      code: item.code, name: item.name, description: item.description ?? '', sort_order: item.sortOrder ?? 100,
      active: item.active === false ? 0 : 1, built_in: item.builtIn === false ? 0 : 1,
      metadata_json: safeJson(item.metadata ?? {}), created_at: timestamp, updated_at: timestamp,
    }, true);
    for (const item of bootstrap.departments ?? []) await this.upsert('departments', { id: item.id, tenant_id: 'default', name: item.name, parent_id: item.parentId, created_at: timestamp });
    for (const item of bootstrap.users ?? []) await this.insert('users', {
      id: item.id, tenant_id: 'default', username: item.username, password_hash: hashPassword(item.password),
      display_name: item.displayName, department_id: item.departmentId, role: item.role, active: 1,
      auth_epoch: 1, created_at: timestamp,
    }, true);
    for (const item of bootstrap.interfaces ?? []) await this.upsert('interfaces', {
      id: item.id ?? `if_${item.code}`, tenant_id: 'default', code: item.code, name: item.name,
      resource_type: item.resourceType, action: item.action, method: item.method, path: item.path,
      risk: item.risk, enabled: item.enabled === false ? 0 : 1, fields_json: safeJson(item.fields ?? []),
      connector_json: safeJson(item.connector ?? { type: 'internal' }), updated_at: timestamp,
      request_schema_json: safeJson(item.requestSchema ?? {}), response_schema_json: safeJson(item.responseSchema ?? {}),
      entity: item.entity ?? null, operation: item.operation ?? null, request_mapping_json: safeJson(item.requestMapping ?? {}), response_mapping_json: safeJson(item.responseMapping ?? {}),
      match_strategy: item.matchStrategy ?? 'first', integration_enabled: item.integrationEnabled ? 1 : 0,
      service_id: item.serviceId ?? (item.resourceType === 'permission' ? 'service-governance' : 'service-core'),
      module_id: item.moduleId ?? (['customer', 'asset', 'permission'].includes(item.resourceType) ? `module-${item.resourceType}` : 'module-general'),
    });
    for (const item of bootstrap.permissions ?? []) await this.insert('permissions', {
      id: item.id ?? id('perm'), tenant_id: 'default', interface_code: item.interfaceCode,
      subject_type: item.subjectType, subject_id: item.subjectId, effect: item.effect,
      record_scope: item.recordScope ?? 'own', fields_json: safeJson(item.fields ?? []),
      created_by: 'bootstrap', created_at: timestamp,
    }, true);
    for (const item of bootstrap.agents ?? []) await this.upsert('agents', {
      id: item.id, tenant_id: 'default', name: item.name, role: item.role, description: item.description,
      department_id: item.departmentId, owner_user_id: item.ownerUserId, status: item.status,
      version: item.version ?? 1, config_json: safeJson(item.config ?? {}), created_at: timestamp, updated_at: timestamp,
    });
    for (const [resourceType, serviceId, moduleId] of [['customer','service-core','module-customer'], ['asset','service-core','module-asset'], ['permission','service-governance','module-permission']]) {
      await this.execute('UPDATE interfaces SET service_id=COALESCE(service_id,?), module_id=COALESCE(module_id,?) WHERE resource_type=?', [serviceId, moduleId, resourceType]);
    }
    await this.execute("UPDATE interfaces SET service_id=COALESCE(service_id,'service-legacy'), module_id=COALESCE(module_id,'module-general')");
    for (const item of bootstrap.records ?? []) await this.insert('records', {
      id: item.id, tenant_id: 'default', resource_type: item.resourceType, title: item.title,
      content: item.content, department_id: item.departmentId, status: item.status ?? 'active',
      owner: item.owner ?? '', version: 1, created_by: item.createdBy, created_at: timestamp,
      updated_at: timestamp, deleted_at: null,
    }, true);
  }

  async baseData(category = null, includeInactive = true) {
    const where = ['tenant_id=?']; const params = ['default'];
    if (category) { where.push('category=?'); params.push(category); }
    if (!includeInactive) where.push('active=1');
    return this.all(`SELECT * FROM base_data WHERE ${where.join(' AND ')} ORDER BY category, sort_order, code`, params);
  }
  async baseDataValue(category, code) { return this.get('SELECT * FROM base_data WHERE tenant_id=? AND category=? AND code=?', ['default', category, code]); }
  async baseDataById(itemId) { return this.get('SELECT * FROM base_data WHERE tenant_id=? AND id=?', ['default', itemId]); }
  async resourceTypes() { return (await this.all('SELECT DISTINCT resource_type FROM records ORDER BY resource_type')).map(row => row.resource_type); }
  async health() { await this.get('SELECT 1 AS healthy'); return { status: 'ready', provider: this.provider, file: this.file }; }
  async close() { if (this.client?.end) await this.client.end(); else this.client?.close(); }

  async userByName(username) { return this.get('SELECT * FROM users WHERE username=?', [username]); }
  async user(userId) { return this.get('SELECT * FROM users WHERE id=?', [userId]); }
  async users() { return this.all('SELECT * FROM users ORDER BY username'); }
  async departments() { return this.all('SELECT * FROM departments ORDER BY id'); }
  async department(departmentId) { return this.get('SELECT * FROM departments WHERE id=?', [departmentId]); }
  async modelProviders() { return this.all('SELECT * FROM model_providers ORDER BY is_default DESC, name'); }
  async modelProvider(providerId) { return this.get('SELECT * FROM model_providers WHERE id=?', [providerId]); }
  async services() { return this.all('SELECT * FROM services ORDER BY sort_order, code'); }
  async serviceById(serviceId) { return this.get('SELECT * FROM services WHERE id=?', [serviceId]); }
  async modules(serviceId = null) { return serviceId ? this.all('SELECT * FROM service_modules WHERE service_id=? ORDER BY sort_order, code', [serviceId]) : this.all('SELECT * FROM service_modules ORDER BY service_id, sort_order, code'); }
  async moduleById(moduleId) { return this.get('SELECT * FROM service_modules WHERE id=?', [moduleId]); }
  async interfaceByCode(code) { return this.get('SELECT * FROM interfaces WHERE code=?', [code]); }
  async interfaces() { return this.all('SELECT * FROM interfaces ORDER BY resource_type, action, code'); }
  async permissions() { return this.all('SELECT * FROM permissions ORDER BY created_at DESC'); }
  async permission(permissionId) { return this.get('SELECT * FROM permissions WHERE id=?', [permissionId]); }
  async agents() { return this.all('SELECT * FROM agents ORDER BY role, id'); }
  async agent(agentId) { return this.get('SELECT * FROM agents WHERE id=?', [agentId]); }
  async record(recordId) { return this.get('SELECT * FROM records WHERE id=?', [recordId]); }
  async records(resourceType) { return this.all('SELECT * FROM records WHERE resource_type=? AND deleted_at IS NULL ORDER BY updated_at DESC', [resourceType]); }

  async createSession(tokenHash, userId, authEpoch, expiresAt) {
    await this.insert('sessions', { token_hash: tokenHash, user_id: userId, auth_epoch: authEpoch, expires_at: expiresAt, created_at: now() });
  }
  async session(tokenHash) { return this.get('SELECT * FROM sessions WHERE token_hash=?', [tokenHash]); }
  async removeSession(tokenHash) { await this.execute('DELETE FROM sessions WHERE token_hash=?', [tokenHash]); }

  auditValues(entry) {
    return {
      id: entry.id ?? id('au'), tenant_id: entry.tenantId ?? 'default', request_id: entry.requestId,
      actor_type: entry.agentId ? 'agent' : 'user', actor_id: entry.actorId, agent_id: entry.agentId ?? null,
      run_id: entry.runId ?? null, step_id: entry.stepId ?? null, interface_code: entry.interfaceCode ?? null,
      action: entry.action ?? null, resource_id: entry.resourceId ?? null, decision: entry.decision,
      reason: entry.reason, details_json: safeJson(entry.details ?? {}), created_at: entry.createdAt ?? now(),
    };
  }
  auditHash(values, sequence, previousHash) { return sha256(safeJson({ ...values, chain_sequence: sequence, previous_hash: previousHash })); }
  async audit(entry) {
    const values = this.auditValues(entry); const tenantId = values.tenant_id;
    await this.transaction(async () => {
      await this.insert('audit_chain_state', { tenant_id: tenantId, sequence: 0, last_hash: null }, true);
      await this.execute('UPDATE audit_chain_state SET sequence=sequence+1 WHERE tenant_id=?', [tenantId]);
      const state = await this.get('SELECT * FROM audit_chain_state WHERE tenant_id=?', [tenantId]);
      const sequence = Number(state.sequence); const previousHash = state.last_hash ?? '';
      const entryHash = this.auditHash(values, sequence, previousHash);
      await this.insert('audits', { ...values, chain_sequence: sequence, previous_hash: previousHash, entry_hash: entryHash });
      await this.execute('UPDATE audit_chain_state SET last_hash=? WHERE tenant_id=?', [entryHash, tenantId]);
    });
  }
  async verifyAuditChain(tenantId = 'default') {
    const rows = await this.all('SELECT * FROM audits WHERE tenant_id=? AND chain_sequence IS NOT NULL ORDER BY chain_sequence', [tenantId]);
    const legacy = Number((await this.get('SELECT COUNT(*) AS count FROM audits WHERE tenant_id=? AND chain_sequence IS NULL', [tenantId])).count);
    let previousHash = '';
    for (const [index, row] of rows.entries()) {
      if (Number(row.chain_sequence) !== index + 1 || (row.previous_hash ?? '') !== previousHash) return { valid: false, checked: index, legacy, error: 'CHAIN_LINK_BROKEN', operationId: row.id };
      const values = this.auditValues({
        id: row.id, tenantId: row.tenant_id, requestId: row.request_id, actorId: row.actor_id, agentId: row.agent_id,
        runId: row.run_id, stepId: row.step_id, interfaceCode: row.interface_code, action: row.action, resourceId: row.resource_id,
        decision: row.decision, reason: row.reason, details: json(row.details_json, {}), createdAt: row.created_at,
      });
      if (this.auditHash(values, Number(row.chain_sequence), row.previous_hash ?? '') !== row.entry_hash) return { valid: false, checked: index, legacy, error: 'ENTRY_HASH_MISMATCH', operationId: row.id };
      previousHash = row.entry_hash;
    }
    const state = await this.get('SELECT * FROM audit_chain_state WHERE tenant_id=?', [tenantId]);
    if (Number(state?.sequence ?? 0) !== rows.length) return { valid: false, checked: rows.length, legacy, error: 'CHAIN_LENGTH_MISMATCH' };
    if (rows.length && (state?.last_hash ?? '') !== previousHash) return { valid: false, checked: rows.length - 1, legacy, error: 'CHAIN_HEAD_MISMATCH' };
    return { valid: true, checked: rows.length, legacy, headHash: previousHash || null };
  }

  async audits(filters = {}) {
    const where = ['tenant_id=?']; const params = ['default'];
    if (filters.decision) { where.push('decision=?'); params.push(filters.decision); }
    if (filters.agentId) { where.push('agent_id=?'); params.push(filters.agentId); }
    if (filters.interfaceCode) { where.push('interface_code=?'); params.push(filters.interfaceCode); }
    if (filters.runId) { where.push('run_id=?'); params.push(filters.runId); }
    const limit = Math.min(Number(filters.limit) || 100, 500);
    return this.all(`SELECT * FROM audits WHERE ${where.join(' AND ')} ORDER BY created_at DESC LIMIT ${limit}`, params);
  }

  async auditPage(filters = {}) {
    const where = ['a.tenant_id=?']; const params = ['default'];
    const joins = ' LEFT JOIN interfaces i ON i.tenant_id=a.tenant_id AND i.code=a.interface_code LEFT JOIN users u ON u.tenant_id=a.tenant_id AND u.id=a.actor_id LEFT JOIN agents g ON g.tenant_id=a.tenant_id AND g.id=a.agent_id';
    const fuzzy = value => `%${String(value).trim().toLowerCase()}%`;
    if (filters.actorId) { where.push('a.actor_id=?'); params.push(filters.actorId); }
    if (filters.actorDepartmentIds?.length) { where.push(`u.department_id IN (${filters.actorDepartmentIds.map(() => '?').join(',')})`); params.push(...filters.actorDepartmentIds); }
    if (filters.decision && filters.decision !== 'all') { where.push('a.decision=?'); params.push(filters.decision); }
    if (filters.actorType === 'agent') where.push('a.agent_id IS NOT NULL');
    if (filters.actorType === 'user') where.push('a.agent_id IS NULL');
    if (filters.agentId && filters.agentId !== 'all') { where.push('a.agent_id=?'); params.push(filters.agentId); }
    if (filters.runId) { where.push('a.run_id=?'); params.push(filters.runId); }
    if (filters.interfaceQuery?.trim()) {
      where.push(`(LOWER(a.interface_code) LIKE ? OR LOWER(COALESCE(i.name, '')) LIKE ?)`); const value = fuzzy(filters.interfaceQuery); params.push(value, value);
    }
    if (filters.query?.trim()) {
      where.push(`(LOWER(a.request_id) LIKE ? OR LOWER(COALESCE(a.run_id, '')) LIKE ? OR LOWER(a.interface_code) LIKE ? OR LOWER(COALESCE(i.name, '')) LIKE ? OR LOWER(a.reason) LIKE ? OR LOWER(a.actor_id) LIKE ? OR LOWER(COALESCE(a.agent_id, '')) LIKE ? OR LOWER(COALESCE(u.display_name, '')) LIKE ? OR LOWER(COALESCE(g.name, '')) LIKE ?)`);
      const value = fuzzy(filters.query); params.push(value, value, value, value, value, value, value, value, value);
    }
    if (filters.from) { where.push('a.created_at>=?'); params.push(filters.from); }
    if (filters.to) { where.push('a.created_at<=?'); params.push(filters.to); }
    const pageSize = Math.min(100, Math.max(1, Number(filters.pageSize) || 20));
    const total = Number((await this.get(`SELECT COUNT(*) AS count FROM audits a${joins} WHERE ${where.join(' AND ')}`, params)).count);
    const pageCount = Math.max(1, Math.ceil(total / pageSize));
    const page = Math.min(Math.max(1, Number(filters.page) || 1), pageCount);
    const items = await this.all(`SELECT a.* FROM audits a${joins} WHERE ${where.join(' AND ')} ORDER BY a.created_at DESC, a.id DESC LIMIT ? OFFSET ?`, [...params, pageSize, (page - 1) * pageSize]);
    return { items, total, page, pageSize, pageCount };
  }

  async createRun(run, event = null) {
    const write = async () => {
      await this.insert('agent_runs', {
        id: run.id, tenant_id: run.tenantId ?? 'default', agent_id: run.agentId, initiated_by: run.userId,
        template: run.template, input_json: safeJson(run.input), plan_json: safeJson(run.plan),
        shared_state_json: safeJson({ input: run.input, steps: {} }), status: 'queued', current_step: null,
        error: null, evidence_key: null, worker_id: null, lease_expires_at: null, fencing_token: 0, attempt: 0,
        created_at: now(), updated_at: now(), completed_at: null,
      });
      if (event) await this.enqueueOutbox(run.tenantId ?? 'default', event.type, event.payload);
    };
    if (event) return this.transaction(write);
    return write();
  }
  async enqueueOutbox(tenantId, eventType, payload) {
    const eventId = id('evt'); const timestamp = now();
    await this.insert('outbox_events', {
      id: eventId, tenant_id: tenantId, event_type: eventType, payload_json: safeJson(payload), status: 'pending', attempts: 0,
      available_at: timestamp, locked_by: null, locked_until: null, last_error: null, created_at: timestamp, published_at: null,
    });
    return eventId;
  }
  async updateRunWithOutbox(runId, patch, fencing, event, tenantId = 'default') {
    return this.transaction(async () => {
      const updated = await this.updateRun(runId, patch, fencing);
      if (updated && event) await this.enqueueOutbox(fencing?.tenantId ?? tenantId, event.type, event.payload);
      return updated;
    });
  }

  async updateRun(runId, patch, fencing = null) {
    const mapped = {};
    const names = {
      status: 'status', currentStep: 'current_step', sharedState: 'shared_state_json', plan: 'plan_json', error: 'error',
      evidenceKey: 'evidence_key', completedAt: 'completed_at', workerId: 'worker_id', leaseExpiresAt: 'lease_expires_at', attempt: 'attempt',
    };
    for (const [key, column] of Object.entries(names)) if (patch[key] !== undefined) mapped[column] = ['sharedState', 'plan'].includes(key) ? safeJson(patch[key]) : patch[key];
    mapped.updated_at = now();
    const where = ['id=?']; const params = [...Object.values(mapped), runId];
    if (fencing) { where.push('worker_id=?', 'fencing_token=?'); params.push(fencing.workerId, fencing.token); }
    const result = await this.execute(`UPDATE agent_runs SET ${Object.keys(mapped).map(column => `${column}=?`).join(',')} WHERE ${where.join(' AND ')}`, params);
    return this.affected(result) === 1;
  }
  async run(runId) { return this.get('SELECT * FROM agent_runs WHERE id=?', [runId]); }
  async runs(limit = 50) { return this.all(`SELECT * FROM agent_runs ORDER BY created_at DESC LIMIT ${Math.min(Number(limit) || 50, 200)}`); }
  async queuedRuns(limit = 100) { return this.all(`SELECT * FROM agent_runs WHERE status='queued' ORDER BY created_at LIMIT ${Math.min(Number(limit) || 100, 200)}`); }
  async expiredRuns(timestamp, limit = 100) {
    return this.all(`SELECT * FROM agent_runs WHERE status IN ('running','cancelling') AND lease_expires_at IS NOT NULL AND lease_expires_at<=? ORDER BY lease_expires_at LIMIT ${Math.min(Number(limit) || 100, 200)}`, [timestamp]);
  }
  async claimQueuedRun(runId, workerId, leaseExpiresAt) {
    const result = await this.execute(`UPDATE agent_runs SET status='running', worker_id=?, lease_expires_at=?, fencing_token=fencing_token+1, attempt=attempt+1, error=NULL, updated_at=? WHERE id=? AND status='queued'`, [workerId, leaseExpiresAt, now(), runId]);
    return this.affected(result) === 1 ? this.run(runId) : null;
  }
  async renewRunLease(runId, workerId, token, leaseExpiresAt) {
    const result = await this.execute("UPDATE agent_runs SET lease_expires_at=?, updated_at=? WHERE id=? AND status='running' AND worker_id=? AND fencing_token=?", [leaseExpiresAt, now(), runId, workerId, token]);
    return this.affected(result) === 1;
  }
  async requeueExpiredRun(runId, token, timestamp) {
    const result = await this.execute(`UPDATE agent_runs SET status=CASE WHEN status='cancelling' THEN 'cancelled' ELSE 'queued' END,
      error=NULL, fencing_token=fencing_token+1, worker_id=NULL, lease_expires_at=NULL, current_step=NULL,
      completed_at=CASE WHEN status='cancelling' THEN ? ELSE NULL END, updated_at=?
      WHERE id=? AND fencing_token=? AND status IN ('running','cancelling') AND lease_expires_at IS NOT NULL AND lease_expires_at<=?`, [timestamp, timestamp, runId, token, timestamp]);
    return this.affected(result) === 1;
  }
  async expireRun(runId, token, timestamp) {
    const result = await this.execute(`UPDATE agent_runs SET status=CASE WHEN status='cancelling' THEN 'cancelled' ELSE 'unknown' END,
      error=CASE WHEN status='cancelling' THEN error ELSE 'Worker 租约已过期；为防止重复写，任务需要查询对账' END,
      fencing_token=fencing_token+1, worker_id=NULL, lease_expires_at=NULL, current_step=NULL,
      completed_at=CASE WHEN status='cancelling' THEN ? ELSE completed_at END, updated_at=?
      WHERE id=? AND fencing_token=? AND status IN ('running','cancelling') AND lease_expires_at IS NOT NULL AND lease_expires_at<=?`, [timestamp, timestamp, runId, token, timestamp]);
    return this.affected(result) === 1;
  }

  async outboxReady(timestamp, limit = 50) {
    return this.all(`SELECT * FROM outbox_events WHERE ((status='pending' AND available_at<=?) OR (status='publishing' AND locked_until<=?)) AND attempts<100 ORDER BY created_at LIMIT ${Math.min(Number(limit) || 50, 200)}`, [timestamp, timestamp]);
  }
  async claimOutboxEvent(eventId, workerId, lockedUntil, timestamp) {
    const result = await this.execute(`UPDATE outbox_events SET status='publishing', locked_by=?, locked_until=?, attempts=attempts+1, last_error=NULL WHERE id=? AND ((status='pending' AND available_at<=?) OR (status='publishing' AND locked_until<=?))`, [workerId, lockedUntil, eventId, timestamp, timestamp]);
    return this.affected(result) === 1 ? this.get('SELECT * FROM outbox_events WHERE id=?', [eventId]) : null;
  }
  async completeOutboxEvent(eventId, workerId) {
    const result = await this.execute("UPDATE outbox_events SET status='published', locked_by=NULL, locked_until=NULL, published_at=?, last_error=NULL WHERE id=? AND status='publishing' AND locked_by=?", [now(), eventId, workerId]);
    return this.affected(result) === 1;
  }
  async failOutboxEvent(eventId, workerId, availableAt, error) {
    const result = await this.execute("UPDATE outbox_events SET status='pending', locked_by=NULL, locked_until=NULL, available_at=?, last_error=? WHERE id=? AND status='publishing' AND locked_by=?", [availableAt, String(error).slice(0, 1000), eventId, workerId]);
    return this.affected(result) === 1;
  }
  async deadLetterOutbox(eventId, workerId, error) {
    const result = await this.execute("UPDATE outbox_events SET status='dead_letter', locked_by=NULL, locked_until=NULL, last_error=? WHERE id=? AND status='publishing' AND locked_by=?", [String(error).slice(0, 1000), eventId, workerId]);
    return this.affected(result) === 1;
  }
  async outboxEvents(limit = 200) { return this.all(`SELECT * FROM outbox_events ORDER BY created_at, id LIMIT ${Math.min(Number(limit) || 200, 500)}`); }

  async idempotency(actorId, interfaceCode, key, tenantId = 'default') { return this.get('SELECT * FROM idempotency WHERE tenant_id=? AND actor_id=? AND interface_code=? AND key=?', [tenantId, actorId, interfaceCode, key]); }
  async saveIdempotency(actorId, interfaceCode, key, requestHash, response, tenantId = 'default') {
    await this.insert('idempotency', { id: id('idem'), tenant_id: tenantId, actor_id: actorId, interface_code: interfaceCode, key, request_hash: requestHash, response_json: safeJson(response), created_at: now() });
  }
  async createOperation(interfaceCode, input, tenantId = 'default') { const operationId = id('op'); await this.insert('operations', { id: operationId, tenant_id: tenantId, interface_code: interfaceCode, request_json: safeJson(input), state: 'COMMITTING', response_json: null, error: null, created_at: now(), updated_at: now() }); return operationId; }
  async updateOperation(operationId, state, response, error = null) { await this.update('operations', operationId, { state, response_json: response == null ? null : safeJson(response), error, updated_at: now() }); }
  async operation(operationId) { return this.get('SELECT * FROM operations WHERE id=?', [operationId]); }
  async createWriteOperation(operation) { await this.insert('operations', operation); }
  async operations(status = null, limit = 500) { return status ? this.all(`SELECT * FROM operations WHERE state=? ORDER BY created_at DESC LIMIT ${Math.min(Number(limit) || 500, 1000)}`, [status]) : this.all(`SELECT * FROM operations ORDER BY created_at DESC LIMIT ${Math.min(Number(limit) || 500, 1000)}`); }
  async transitionOperation(operationId, fromStates, patch) {
    const columns = Object.keys(patch); const states = Array.isArray(fromStates) ? fromStates : [fromStates];
    const result = await this.execute(`UPDATE operations SET ${columns.map(column => `${column}=?`).join(',')}, updated_at=? WHERE id=? AND state IN (${states.map(() => '?').join(',')})`, [...Object.values(patch), now(), operationId, ...states]);
    return this.affected(result) === 1;
  }
  async addOperationApproval(approval) { await this.insert('operation_approvals', approval); }
  async operationApprovals(operationId) { return this.all('SELECT * FROM operation_approvals WHERE operation_id=? ORDER BY created_at, id', [operationId]); }


  async putVector(recordId, model, vector) { await this.upsert('vectors', { record_id: recordId, tenant_id: 'default', model, vector_json: safeJson(vector), updated_at: now() }, 'record_id'); }
  async vectors() { return this.all('SELECT * FROM vectors'); }

  async statusCounts(table) {
    assertStatusTable(table);
    const column = table === 'operations' ? 'state' : 'status';
    return this.all(`SELECT ${column} AS status, COUNT(*) AS count FROM ${table} GROUP BY ${column} ORDER BY ${column}`);
  }

  async overview() {
    const count = async (table) => Number((await this.get(`SELECT COUNT(*) AS count FROM ${table}`)).count);
    const allowed = Number((await this.get("SELECT COUNT(*) AS count FROM audits WHERE decision='ALLOW'")).count);
    const denied = Number((await this.get("SELECT COUNT(*) AS count FROM audits WHERE decision='DENY'")).count);
    return { records: await count('records'), interfaces: await count('interfaces'), agents: Number((await this.get("SELECT COUNT(*) AS count FROM agents WHERE status != 'deleted'")).count), permissions: await count('permissions'), runs: await count('agent_runs'), allowed, denied };
  }
}

export async function createStore(config, bootstrap) {
  const store = new Store(config);
  await store.init();
  await store.seed(bootstrap);
  return store;
}
