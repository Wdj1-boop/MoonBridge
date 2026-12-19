import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';

const root = process.cwd();

function files(directory) {
  return fs.readdirSync(directory, { withFileTypes: true }).flatMap(entry => {
    const target = path.join(directory, entry.name);
    return entry.isDirectory() ? files(target) : target.endsWith('.mjs') ? [target] : [];
  });
}
for (const file of files('apps/web')) {
  const result = spawnSync(process.execPath, ['--check', file], { stdio: 'inherit' });
  if (result.status !== 0) process.exit(result.status ?? 1);
}
const clientSource = fs.readFileSync(path.join(root, 'apps/web/public/app.js'), 'utf8');
for (const helper of ['renderRoute', 'setRoute', 'runStatusLabel', 'uniqueOptions', 'listPager', 'listParams']) {
  if (!new RegExp(`function ${helper}\\s*\\(`).test(clientSource)) throw new Error(`CLIENT_HELPER_CONTRACT: missing ${helper}()`);
}
for (const file of files('apps/web')) {
  const source = fs.readFileSync(file, 'utf8');
  for (const match of source.matchAll(/from\s+['"](\.[^'"]+)['"]/g)) {
    const target = path.resolve(path.dirname(file), match[1]);
    if (!fs.existsSync(target)) {
      console.error(`RELATIVE_IMPORT_NOT_FOUND: ${file}: ${match[1]}`);
      process.exit(1);
    }
  }
}

console.log('All application modules passed syntax checks.');
