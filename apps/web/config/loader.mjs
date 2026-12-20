import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { assert, interpolateEnv, mergeDeep } from '../common/utils.mjs';

export const projectRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
export const DEFAULT_CONFIG_ENCRYPTION_KEY = 'moonbridge-local-demo-key-change-in-production';
const readJson = (file) => JSON.parse(fs.readFileSync(file, 'utf8'));

function readWithExtends(file, seen = new Set()) {
  const absolute = path.resolve(file);
  assert(!seen.has(absolute), 500, 'CONFIG_CYCLE', `配置 extends 存在循环：${absolute}`);
  seen.add(absolute);
  const raw = readJson(absolute);
  if (!raw.extends) return raw;
  const parent = readWithExtends(path.resolve(path.dirname(absolute), raw.extends), seen);
  const { extends: _ignored, ...patch } = raw;
  return mergeDeep(parent, patch);
}

export function loadConfig(options = {}) {
  const file = options.configFile ?? process.env.MOONBRIDGE_CONFIG ?? path.join(projectRoot, 'config', 'app.json');
  const localConfigFile = path.resolve(options.localConfigFile ?? (options.databaseFile ? path.join(path.dirname(options.databaseFile), 'app.local.json') : path.join(projectRoot, 'config', 'app.local.json')));
  let raw = readWithExtends(file); if (fs.existsSync(localConfigFile)) raw = mergeDeep(raw, readJson(localConfigFile));
  let config = interpolateEnv(raw);
  config.environment = String(process.env.MOONBRIDGE_ENV ?? config.environment ?? (process.env.NODE_ENV === 'production' ? 'production' : 'development')).toLowerCase();
  if (process.env.PORT) config.server.port = Number(process.env.PORT);
  if (process.env.HOST) config.server.host = process.env.HOST;
  if (options.databaseFile) config.database = { ...config.database, provider: 'sqlite', file: options.databaseFile, fallback: 'sqlite' };
  if (options.objectDirectory) config.objectStore = { ...config.objectStore, provider: 'local', directory: options.objectDirectory, fallback: 'local' };
  config = validateConfig(config);
  const bootstrapFile = options.bootstrapFile ?? process.env.MOONBRIDGE_BOOTSTRAP ?? path.join(projectRoot, 'config', 'bootstrap.json');
  const bootstrap = readJson(bootstrapFile);
  validateProductionBootstrap(config, bootstrap);
  return { config, bootstrap, configFile: path.resolve(file), bootstrapFile: path.resolve(bootstrapFile), localConfigFile };
}

const loopbackHttp = value => {
  try {
    const url = new URL(value);
    return url.protocol === 'http:' && ['127.0.0.1', 'localhost', '[::1]', '::1'].includes(url.hostname);
  } catch { return false; }
};

function assertSecureRemoteUrl(value, name) {
  if (!value) return;
  let url;
  try { url = new URL(value); } catch { assert(false, 500, 'CONFIG_INVALID', `${name} 不是有效 URL`); }
  assert(url.protocol === 'https:' || loopbackHttp(value), 500, 'CONFIG_INVALID', `生产模式要求 ${name} 使用 HTTPS；仅本机回环地址允许 HTTP`);
}

export function validateProductionBootstrap(config, bootstrap) {
  if (config.environment !== 'production') return;
  for (const user of bootstrap.users ?? []) {
    assert(user.password !== 'Demo@12345', 500, 'PRODUCTION_CONFIG_UNSAFE', `生产模式不能初始化演示账号 ${user.username ?? user.id} 的默认密码`);
  }
}

export function validateConfig(config) {
  config.environment = String(config.environment ?? 'development').toLowerCase();
  assert(['demo', 'development', 'test', 'production'].includes(config.environment), 500, 'CONFIG_INVALID', 'environment 仅支持 demo、development、test 或 production');
  assert(config.server?.port >= 0 && config.server.port <= 65535, 500, 'CONFIG_INVALID', 'server.port 必须在 0–65535 之间');
  assert(config.server.requestBodyLimit > 0 && config.server.requestBodyLimit <= 10 * 1024 * 1024, 500, 'CONFIG_INVALID', 'requestBodyLimit 必须在 1B–10MB 之间');
  const providers = {
    database: ['sqlite', 'postgres', 'mysql'],
    cache: ['memory', 'redis'],
    vectorModel: ['local', 'openai-compatible'],
    agentModel: ['deterministic', 'openai-compatible'],
    vectorStore: ['sqlite', 'qdrant'],
    objectStore: ['local', 'minio'],
    queue: ['local', 'rabbitmq'],
    registry: ['static', 'nacos'],
  };
  for (const [section, allowed] of Object.entries(providers)) {
    assert(config[section] && allowed.includes(config[section].provider), 500, 'CONFIG_INVALID', `${section}.provider 仅支持 ${allowed.join(', ')}`);
  }
  if (config.agentModel.provider === 'openai-compatible') {
    assert(config.agentModel.baseUrl && config.agentModel.apiKey && config.agentModel.model, 500, 'CONFIG_INVALID', 'Agent 远程模型需要 AGENT_MODEL_BASE_URL、AGENT_MODEL_API_KEY 和 AGENT_MODEL');
  }
  if (config.vectorModel.provider === 'openai-compatible') {
    assert(config.vectorModel.baseUrl && config.vectorModel.apiKey, 500, 'CONFIG_INVALID', '远程向量模型需要 EMBEDDING_BASE_URL 和 EMBEDDING_API_KEY');
  }
  if (config.objectStore.provider === 'minio') {
    assert(config.objectStore.accessKey && config.objectStore.secretKey, 500, 'CONFIG_INVALID', 'MinIO 需要 accessKey/secretKey');
  }
  if (config.registry.provider === 'nacos') assert(config.registry.dataId && config.registry.group, 500, 'CONFIG_INVALID', 'Nacos 需要 dataId 和 group');
  config.auth.sessionTtlSeconds = Number(config.auth.sessionTtlSeconds);
  assert(Number.isFinite(config.auth.sessionTtlSeconds) && config.auth.sessionTtlSeconds >= 60 && config.auth.sessionTtlSeconds <= 7 * 86400, 500, 'CONFIG_INVALID', 'auth.sessionTtlSeconds 必须在 60 秒至 7 天之间');
  assert(Number.isInteger(config.legacy.maxResponseBytes) && config.legacy.maxResponseBytes > 0 && config.legacy.maxResponseBytes <= 50 * 1024 * 1024, 500, 'CONFIG_INVALID', 'legacy.maxResponseBytes 必须在 1B–50MB 之间');
  if (config.environment === 'production') {
    assert(config.auth.demoMode === false, 500, 'PRODUCTION_CONFIG_UNSAFE', '生产模式必须关闭 auth.demoMode');
    assert(config.security.tenantMode === 'single' && config.security.tenantId === 'default', 500, 'PRODUCTION_CONFIG_UNSAFE', '完整多租户迁移完成前，生产模式必须使用 security.tenantMode=single 且 tenantId=default');
    assert(config.operations?.enforcePreparedWrites === true, 500, 'PRODUCTION_CONFIG_UNSAFE', '生产模式必须启用 operations.enforcePreparedWrites，禁止绕过审批直接执行 R2/R3 写入');
    assert(typeof config.security.configEncryptionKey === 'string' && config.security.configEncryptionKey.length >= 32 && config.security.configEncryptionKey !== DEFAULT_CONFIG_ENCRYPTION_KEY, 500, 'PRODUCTION_CONFIG_UNSAFE', '生产模式必须通过 MODEL_CONFIG_ENCRYPTION_KEY 提供至少 32 字符的非默认密钥');
    assert(config.database.provider === 'sqlite' || config.database.fallback !== 'sqlite', 500, 'PRODUCTION_CONFIG_UNSAFE', '生产模式禁止外部主数据库故障时回退到本地 SQLite，以避免多实例数据分叉');
    assertSecureRemoteUrl(config.agentModel.baseUrl, 'agentModel.baseUrl');
    if (config.auth.oidc?.enabled) assertSecureRemoteUrl(config.auth.oidc.jwksUrl, 'auth.oidc.jwksUrl');
    assertSecureRemoteUrl(config.vectorModel.baseUrl, 'vectorModel.baseUrl');
    assertSecureRemoteUrl(config.knowledge.reranker?.baseUrl, 'knowledge.reranker.baseUrl');
    for (const origin of config.legacy.allowedOrigins ?? []) assertSecureRemoteUrl(origin, 'legacy.allowedOrigins');
  }
  if (config.auth.oidc?.enabled) {
    assert(config.auth.oidc.issuer && config.auth.oidc.audience && config.auth.oidc.jwksUrl, 500, 'CONFIG_INVALID', '启用 OIDC 时必须配置 issuer、audience 和 jwksUrl');
    config.auth.oidc.cacheSeconds = Number(config.auth.oidc.cacheSeconds);
    assert(Number.isFinite(config.auth.oidc.cacheSeconds) && config.auth.oidc.cacheSeconds >= 30 && config.auth.oidc.cacheSeconds <= 3600, 500, 'CONFIG_INVALID', 'auth.oidc.cacheSeconds 必须在 30–3600 秒之间');
    config.auth.oidc.staleIfErrorSeconds = Number(config.auth.oidc.staleIfErrorSeconds ?? 900);
    assert(Number.isFinite(config.auth.oidc.staleIfErrorSeconds) && config.auth.oidc.staleIfErrorSeconds >= config.auth.oidc.cacheSeconds && config.auth.oidc.staleIfErrorSeconds <= 86400, 500, 'CONFIG_INVALID', 'auth.oidc.staleIfErrorSeconds 不得小于 cacheSeconds 或超过 24 小时');
  }
  if (config.operations) {
    config.operations.approvalTtlSeconds = Number(config.operations.approvalTtlSeconds);
    assert(Number.isFinite(config.operations.approvalTtlSeconds) && config.operations.approvalTtlSeconds >= 60 && config.operations.approvalTtlSeconds <= 86400, 500, 'CONFIG_INVALID', 'operations.approvalTtlSeconds 必须在 60 秒至 24 小时之间');
    config.operations.commitUnknownAfterSeconds = Number(config.operations.commitUnknownAfterSeconds);
    assert(Number.isFinite(config.operations.commitUnknownAfterSeconds) && config.operations.commitUnknownAfterSeconds * 1000 > config.legacy.requestTimeoutMillis && config.operations.commitUnknownAfterSeconds <= 3600, 500, 'CONFIG_INVALID', 'operations.commitUnknownAfterSeconds 必须大于老系统请求超时且不超过 3600 秒');
    assert(typeof config.operations.enforcePreparedWrites === 'boolean', 500, 'CONFIG_INVALID', 'operations.enforcePreparedWrites 必须是布尔值');
  }
  if (config.orchestration?.worker) {
    const worker = config.orchestration.worker;
    for (const key of ['leaseMs', 'heartbeatMs', 'pollMs']) worker[key] = Number(worker[key]);
    worker.recoveryBatchSize = Number(worker.recoveryBatchSize);
    assert(Number.isFinite(worker.leaseMs) && worker.leaseMs >= 100, 500, 'CONFIG_INVALID', 'orchestration.worker.leaseMs 不能小于 100ms');
    assert(Number.isFinite(worker.heartbeatMs) && worker.heartbeatMs >= 25 && worker.heartbeatMs < worker.leaseMs, 500, 'CONFIG_INVALID', 'worker.heartbeatMs 必须至少为 25ms 且小于 leaseMs');
    assert(Number.isFinite(worker.pollMs) && worker.pollMs >= 25, 500, 'CONFIG_INVALID', 'worker.pollMs 不能小于 25ms');
    assert(Number.isInteger(worker.recoveryBatchSize) && worker.recoveryBatchSize >= 1 && worker.recoveryBatchSize <= 200, 500, 'CONFIG_INVALID', 'worker.recoveryBatchSize 必须是 1–200 的整数');
    assert(Number.isInteger(worker.outboxMaxAttempts) && worker.outboxMaxAttempts >= 1 && worker.outboxMaxAttempts <= 100, 500, 'CONFIG_INVALID', 'worker.outboxMaxAttempts 必须是 1–100 的整数');
    assert(Number.isFinite(worker.outboxLeaseMs) && worker.outboxLeaseMs >= 100, 500, 'CONFIG_INVALID', 'worker.outboxLeaseMs 不能小于 100ms');
    assert(Number.isFinite(worker.outboxRetryBaseMs) && worker.outboxRetryBaseMs >= 1, 500, 'CONFIG_INVALID', 'worker.outboxRetryBaseMs 不能小于 1ms');
    assert(Number.isInteger(worker.maxReadOnlyAttempts) && worker.maxReadOnlyAttempts >= 1 && worker.maxReadOnlyAttempts <= 10, 500, 'CONFIG_INVALID', 'worker.maxReadOnlyAttempts 必须是 1–10 的整数');
  }
  if (config.integration) {
    config.integration.maxSteps = Number(config.integration.maxSteps); config.integration.credentialRefreshSkewSeconds = Number(config.integration.credentialRefreshSkewSeconds);
    assert(Number.isInteger(config.integration.maxSteps) && config.integration.maxSteps >= 1 && config.integration.maxSteps <= 50, 500, 'CONFIG_INVALID', 'integration.maxSteps 必须是 1–50 的整数');
    assert(Number.isFinite(config.integration.credentialRefreshSkewSeconds) && config.integration.credentialRefreshSkewSeconds >= 0 && config.integration.credentialRefreshSkewSeconds <= 3600, 500, 'CONFIG_INVALID', 'integration.credentialRefreshSkewSeconds 必须在 0–3600 之间');
  }
  config.vectorModel.dimension = Number(config.vectorModel.dimension);
  assert(Number.isInteger(config.vectorModel.dimension) && config.vectorModel.dimension >= 8 && config.vectorModel.dimension <= 4096, 500, 'CONFIG_INVALID', '向量维度必须是 8–4096 的整数');
  return config;
}

export function resolveProjectFile(file) {
  return path.isAbsolute(file) ? file : path.join(projectRoot, file);
}
