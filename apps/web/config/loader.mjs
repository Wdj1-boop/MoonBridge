import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { assert, interpolateEnv, mergeDeep } from '../common/utils.mjs';

export const projectRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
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
  let config = interpolateEnv(readWithExtends(file));
  if (process.env.PORT) config.server.port = Number(process.env.PORT);
  if (process.env.HOST) config.server.host = process.env.HOST;
  if (options.databaseFile) config.database = { ...config.database, provider: 'sqlite', file: options.databaseFile, fallback: 'sqlite' };
  if (options.objectDirectory) config.objectStore = { ...config.objectStore, provider: 'local', directory: options.objectDirectory, fallback: 'local' };
  config = validateConfig(config);
  const bootstrapFile = options.bootstrapFile ?? process.env.MOONBRIDGE_BOOTSTRAP ?? path.join(projectRoot, 'config', 'bootstrap.json');
  const bootstrap = readJson(bootstrapFile);
  return { config, bootstrap, configFile: path.resolve(file), bootstrapFile: path.resolve(bootstrapFile) };
}

export function validateConfig(config) {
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
  config.vectorModel.dimension = Number(config.vectorModel.dimension);
  assert(Number.isInteger(config.vectorModel.dimension) && config.vectorModel.dimension >= 8 && config.vectorModel.dimension <= 4096, 500, 'CONFIG_INVALID', '向量维度必须是 8–4096 的整数');
  return config;
}

export function resolveProjectFile(file) {
  return path.isAbsolute(file) ? file : path.join(projectRoot, file);
}
