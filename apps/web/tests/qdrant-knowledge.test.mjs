import test from 'node:test';
import assert from 'node:assert/strict';
import { QdrantVectors } from '../infrastructure/middleware/manager.mjs';

test('Qdrant knowledge adapter creates dimension-specific collections and unique point IDs', async () => {
  const original = globalThis.fetch; const calls = [];
  globalThis.fetch = async (url, options = {}) => { calls.push({ url: String(url), options }); return new Response(JSON.stringify({ result: [] }), { status: 200, headers: { 'content-type': 'application/json' } }); };
  try {
    const driver = new QdrantVectors({ url: 'http://qdrant.test', collection: 'moonbridge_kb_1024', timeoutMillis: 1000 }, { dimension: 1024 });
    await driver.init(); await driver.upsert('chunk-a', 'bge-m3', [0.1, 0.2]); await driver.upsert('chunk-b', 'bge-m3', [0.2, 0.3]);
    assert.equal(calls[0].url, 'http://qdrant.test/collections/moonbridge_kb_1024');
    assert.equal(JSON.parse(calls[0].options.body).vectors.size, 1024);
    const first = JSON.parse(calls[1].options.body).points[0]; const second = JSON.parse(calls[2].options.body).points[0];
    assert.notEqual(first.id, second.id); assert.match(first.id, /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
    assert.equal(first.payload.recordId, 'chunk-a'); assert.equal(second.payload.recordId, 'chunk-b');
  } finally { globalThis.fetch = original; }
});
