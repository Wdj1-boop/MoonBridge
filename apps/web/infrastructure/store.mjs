import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { resolveProjectFile } from '../config/loader.mjs';
import { hashPassword, id, now, safeJson } from '../common/utils.mjs';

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
CREATE TABLE IF NOT EXISTS interfaces (
  id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, code VARCHAR(190) NOT NULL UNIQUE,
  name TEXT NOT NULL, resource_type VARCHAR(128) NOT NULL, action VARCHAR(64) NOT NULL,
  method VARCHAR(16) NOT NULL, path TEXT NOT NULL, risk VARCHAR(16) NOT NULL,
  enabled INTEGER NOT NULL DEFAULT 1, fields_json TEXT NOT NULL, connector_json TEXT NOT NULL,
  updated_at TEXT NOT NULL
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
CREATE TABLE IF NOT EXISTS vectors (
  record_id VARCHAR(128) PRIMARY KEY, tenant_id VARCHAR(128) NOT NULL, model VARCHAR(190) NOT NULL,
  vector_json TEXT NOT NULL, updated_at TEXT NOT NULL
);
`;

export class Store {
  constructor(databaseConfig) {
    this.config = databaseConfig;
    this.provider = databaseConfig.provider;
    this.client = null;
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
    const indexes = [
      'CREATE INDEX IF NOT EXISTS idx_records_scope ON records(tenant_id, resource_type, department_id, deleted_at)',
      'CREATE INDEX IF NOT EXISTS idx_permissions_subject ON permissions(tenant_id, interface_code, subject_type, subject_id)',
      'CREATE INDEX IF NOT EXISTS idx_audits_time ON audits(tenant_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_runs_status ON agent_runs(tenant_id, status, created_at)',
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
    await this.execute('BEGIN');
    try { const value = await callback(); await this.execute('COMMIT'); return value; }
    catch (error) { await this.execute('ROLLBACK'); throw error; }
  }

  async seed(bootstrap) {
    const timestamp = now();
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
    for (const item of bootstrap.records ?? []) await this.insert('records', {
      id: item.id, tenant_id: 'default', resource_type: item.resourceType, title: item.title,
      content: item.content, department_id: item.departmentId, status: item.status ?? 'active',
      owner: item.owner ?? '', version: 1, created_by: item.createdBy, created_at: timestamp,
      updated_at: timestamp, deleted_at: null,
    }, true);
  }

  async health() { await this.get('SELECT 1 AS healthy'); return { status: 'ready', provider: this.provider, file: this.file }; }
  async close() { if (this.client?.end) await this.client.end(); else this.client?.close(); }

  async userByName(username) { return this.get('SELECT * FROM users WHERE username=?', [username]); }
  async user(userId) { return this.get('SELECT * FROM users WHERE id=?', [userId]); }
  async users() { return this.all('SELECT * FROM users ORDER BY username'); }
  async departments() { return this.all('SELECT * FROM departments ORDER BY id'); }
  async department(departmentId) { return this.get('SELECT * FROM departments WHERE id=?', [departmentId]); }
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

  async audit(entry) {
    await this.insert('audits', {
      id: entry.id ?? id('au'), tenant_id: 'default', request_id: entry.requestId,
      actor_type: entry.agentId ? 'agent' : 'user', actor_id: entry.actorId, agent_id: entry.agentId ?? null,
      run_id: entry.runId ?? null, step_id: entry.stepId ?? null, interface_code: entry.interfaceCode ?? null,
      action: entry.action ?? null, resource_id: entry.resourceId ?? null, decision: entry.decision,
      reason: entry.reason, details_json: safeJson(entry.details ?? {}), created_at: now(),
    });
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

  async createRun(run) {
    await this.insert('agent_runs', {
      id: run.id, tenant_id: 'default', agent_id: run.agentId, initiated_by: run.userId,
      template: run.template, input_json: safeJson(run.input), plan_json: safeJson(run.plan),
      shared_state_json: safeJson({ input: run.input, steps: {} }), status: 'queued', current_step: null,
      error: null, evidence_key: null, created_at: now(), updated_at: now(), completed_at: null,
    });
  }
  async updateRun(runId, patch) {
    const mapped = {};
    const names = { status: 'status', currentStep: 'current_step', sharedState: 'shared_state_json', plan: 'plan_json', error: 'error', evidenceKey: 'evidence_key', completedAt: 'completed_at' };
    for (const [key, column] of Object.entries(names)) if (patch[key] !== undefined) mapped[column] = ['sharedState', 'plan'].includes(key) ? safeJson(patch[key]) : patch[key];
    mapped.updated_at = now();
    await this.update('agent_runs', runId, mapped);
  }
  async run(runId) { return this.get('SELECT * FROM agent_runs WHERE id=?', [runId]); }
  async runs(limit = 50) { return this.all(`SELECT * FROM agent_runs ORDER BY created_at DESC LIMIT ${Math.min(Number(limit) || 50, 200)}`); }

  async idempotency(actorId, interfaceCode, key) { return this.get('SELECT * FROM idempotency WHERE actor_id=? AND interface_code=? AND key=?', [actorId, interfaceCode, key]); }
  async saveIdempotency(actorId, interfaceCode, key, requestHash, response) {
    await this.insert('idempotency', { id: id('idem'), tenant_id: 'default', actor_id: actorId, interface_code: interfaceCode, key, request_hash: requestHash, response_json: safeJson(response), created_at: now() });
  }
  async createOperation(interfaceCode, input) { const operationId = id('op'); await this.insert('operations', { id: operationId, tenant_id: 'default', interface_code: interfaceCode, request_json: safeJson(input), state: 'COMMITTING', response_json: null, error: null, created_at: now(), updated_at: now() }); return operationId; }
  async updateOperation(operationId, state, response, error = null) { await this.update('operations', operationId, { state, response_json: response == null ? null : safeJson(response), error, updated_at: now() }); }
  async operation(operationId) { return this.get('SELECT * FROM operations WHERE id=?', [operationId]); }

  async putVector(recordId, model, vector) { await this.upsert('vectors', { record_id: recordId, tenant_id: 'default', model, vector_json: safeJson(vector), updated_at: now() }, 'record_id'); }
  async vectors() { return this.all('SELECT * FROM vectors'); }

  async overview() {
    const count = async (table) => Number((await this.get(`SELECT COUNT(*) AS count FROM ${table}`)).count);
    const allowed = Number((await this.get("SELECT COUNT(*) AS count FROM audits WHERE decision='ALLOW'")).count);
    const denied = Number((await this.get("SELECT COUNT(*) AS count FROM audits WHERE decision='DENY'")).count);
    return { records: await count('records'), interfaces: await count('interfaces'), agents: await count('agents'), permissions: await count('permissions'), runs: await count('agent_runs'), allowed, denied };
  }
}

export async function createStore(config, bootstrap) {
  const store = new Store(config);
  await store.init();
  await store.seed(bootstrap);
  return store;
}
