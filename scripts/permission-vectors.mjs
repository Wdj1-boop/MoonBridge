import fs from 'node:fs';
import path from 'node:path';

const root = process.cwd();
const vectorsPath = path.join(root, 'kernel', 'spec', 'permission-vectors.json');
const generatedPath = path.join(root, 'kernel', 'permission_vectors_wbtest.mbt');
const raw = fs.readFileSync(vectorsPath, 'utf8');
const vectors = JSON.parse(raw);
if (vectors.version !== 1) throw new Error('PERMISSION_VECTORS_VERSION: expected version 1');
for (const section of ['fieldRestrictions', 'scopeIntersection', 'projection', 'webSubjectDecisions']) {
  if (!Array.isArray(vectors[section]) || !vectors[section].length) throw new Error(`PERMISSION_VECTORS_SECTION: missing ${section}`);
  const names = new Set();
  for (const vector of vectors[section]) {
    if (!vector || typeof vector.name !== 'string' || !vector.name.trim()) throw new Error(`PERMISSION_VECTORS_NAME: ${section}`);
    if (names.has(vector.name)) throw new Error(`PERMISSION_VECTORS_DUPLICATE: ${section}/${vector.name}`);
    names.add(vector.name);
  }
}
const block = raw.replace(/\r\n/g, '\n').trimEnd().split('\n').map(line => `  #|${line}`).join('\n');
const generated = fs.readFileSync(generatedPath, 'utf8').replace(/\r\n/g, '\n');
if (!generated.includes(block)) {
  console.error('PERMISSION_VECTORS_OUT_OF_DATE: regenerate kernel/permission_vectors_wbtest.mbt from kernel/spec/permission-vectors.json');
  process.exit(1);
}
console.log(`Shared permission vectors are current (${vectors.fieldRestrictions.length + vectors.scopeIntersection.length + vectors.projection.length} kernel vectors, ${vectors.webSubjectDecisions.length} Web decisions).`);
