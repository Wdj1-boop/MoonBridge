import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import YAML from 'yaml';

const roots = ['apps/console', 'apps/remote-worker', 'examples/t100-adapter', 'deploy', 'scripts'];

function files(directory) {
  if (!fs.existsSync(directory)) return [];
  return fs.readdirSync(directory, { withFileTypes: true }).flatMap(entry => {
    if (entry.isDirectory() && ['node_modules', 'dist', 'coverage', 'test-results'].includes(entry.name)) return [];
    const target = path.join(directory, entry.name);
    return entry.isDirectory() ? files(target) : target.endsWith('.mjs') ? [target] : [];
  });
}

const sources = roots.flatMap(files);
for (const file of sources) {
  const result = spawnSync(process.execPath, ['--check', file], { stdio: 'inherit' });
  if (result.status !== 0) process.exit(result.status ?? 1);
  const source = fs.readFileSync(file, 'utf8');
  for (const match of source.matchAll(/from\s+['"](\.[^'"]+)['"]/g)) {
    const target = path.resolve(path.dirname(file), match[1]);
    if (!fs.existsSync(target)) {
      console.error('RELATIVE_IMPORT_NOT_FOUND: ' + file + ': ' + match[1]);
      process.exit(1);
    }
  }
}

const compose = fs.readFileSync('deploy/compose.yaml', 'utf8');
const envExample = fs.readFileSync('deploy/.env.example', 'utf8');
const exampleKeys = [...envExample.matchAll(/^(MB_[A-Z0-9_]+)=/gm)].map(match => match[1]);
// Host-side maintenance tools, one-off CLI inputs and per-replica identifiers
// are intentionally not passed to Compose services.
const composeExcluded = new Set([
  'MB_WORKER_ID',
  'MB_EXPECT_DATABASE',
  'MB_AUDIT_ARCHIVE_DIR',
  'MB_MODEL_CONFIG_KEY_NEXT',
  'MB_MODEL_CONFIG_KEY_NEXT_FILE',
]);
const secretFileCompanions = [
  'MB_PROXY_SECRET',
  'MB_INTROSPECT_SECRET',
  'MB_OIDC_LOGIN_CLIENT_SECRET',
  'MB_ERP_READ_TOKEN',
  'MB_ERP_WRITE_TOKEN',
  'MB_ERP_LOOKUP_TOKEN',
  'MB_EVENTS_TOKEN',
  'MB_MODEL_TOKEN',
  'MB_MODEL_CONFIG_KEY',
  'MB_REMOTE_WORKER_TOKEN',
  'MB_ALERT_WEBHOOK_TOKEN',
  'MB_OTLP_TOKEN',
  'MB_VAULT_TOKEN',
  'MB_MODEL_CONFIG_KEY_WRAPPED',
];
const sharedRuntimeKeys = [
  'MB_MODEL_COST_INPUT_MICROS_PER_MILLION',
  'MB_MODEL_COST_OUTPUT_MICROS_PER_MILLION',
  'MB_MODEL_MONTHLY_BUDGET_MICROS',
  'MB_OUTBOUND_MAX_CONCURRENCY',
  'MB_OUTBOUND_FAILURE_THRESHOLD',
  'MB_OUTBOUND_COOLDOWN_SECONDS',
  'MB_OUTBOUND_RATE_LIMIT_PER_MINUTE',
  'MB_OUTBOUND_SHARED_RATE_LIMIT',
  'MB_OUTBOUND_SHARED_CIRCUIT',
  'MB_OUTBOUND_SHARED_BULKHEAD',
  'MB_OUTBOUND_BULKHEAD_LEASE_SECONDS',
];
for (const key of exampleKeys) {
  if (composeExcluded.has(key)) continue;
  if (!compose.includes('${' + key + ':') && !compose.includes('${' + key + '}')) {
    console.error('COMPOSE_ENV_NOT_PASSED: ' + key);
    process.exit(1);
  }
}
for (const key of sharedRuntimeKeys) {
  if (!exampleKeys.includes(key)) {
    console.error('ENV_EXAMPLE_MISSING: ' + key);
    process.exit(1);
  }
  const references = (compose.match(new RegExp('\\$\\{' + key + '[:-][^}]*\\}', 'g')) || []).length;
  if (references < 2) {
    console.error('COMPOSE_SHARED_ENV_NOT_PASSED: ' + key + ' (' + references + ')');
    process.exit(1);
  }
}

const composeDocument = YAML.parse(compose);
const composeServices = composeDocument?.services ?? {};
for (const serviceName of ['api', 'worker']) {
  const environment = composeServices[serviceName]?.environment;
  if (!environment || typeof environment !== 'object' || Array.isArray(environment)) {
    console.error('COMPOSE_SERVICE_ENV_INVALID: ' + serviceName);
    process.exit(1);
  }
}
for (const key of secretFileCompanions) {
  const companion = key + '_FILE';
  if (!exampleKeys.includes(companion)) {
    console.error('ENV_EXAMPLE_MISSING: ' + companion);
    process.exit(1);
  }
  for (const serviceName of ['api', 'worker']) {
    const environment = composeServices[serviceName].environment;
    if (!Object.prototype.hasOwnProperty.call(environment, key)) continue;
    const value = environment[companion];
    if (typeof value !== 'string' || (!value.includes('${' + companion + ':') && !value.includes('${' + companion + '}'))) {
      console.error('COMPOSE_SECRET_FILE_NOT_PASSED: ' + serviceName + ': ' + companion);
      process.exit(1);
    }
  }
}

const modelSource = fs.readFileSync('apps/console/model.ts', 'utf8');
const reportErrorCodes = new Set();
for (const name of fs.readdirSync('backend').filter(entry => entry.endsWith('.mbt'))) {
  const source = fs.readFileSync(path.join('backend', name), 'utf8');
  for (const line of source.split(/\r?\n/)) {
    if (!line.includes('Reject(') && !line.includes('check(')) continue;
    for (const match of line.matchAll(/"(REPORT_[A-Z0-9_]+)"/g)) reportErrorCodes.add(match[1]);
  }
}
for (const code of reportErrorCodes) {
  if (!new RegExp('(?:^|[^A-Z0-9_])' + code + '\\s*:').test(modelSource)) {
    console.error('REPORT_ERROR_CODE_UNMAPPED: ' + code);
    process.exit(1);
  }
}
console.log('All JavaScript modules passed syntax and relative-import checks (' + sources.length + ' files).');
console.log('Console maps ' + reportErrorCodes.size + ' report error codes.');
console.log('Compose passes through documented runtime environment keys (' + exampleKeys.length + ' checked).');
