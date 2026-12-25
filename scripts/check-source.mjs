import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';

const roots = ['apps/console', 'apps/remote-worker', 'deploy', 'scripts'];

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

console.log('All JavaScript modules passed syntax and relative-import checks (' + sources.length + ' files).');
