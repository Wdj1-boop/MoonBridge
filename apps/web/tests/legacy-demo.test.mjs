import test from 'node:test';
import assert from 'node:assert/strict';
import { createLegacyDemoServer } from '../../examples/legacy-server.mjs';

test('legacy demo serves real records for imported business interfaces', async () => {
  const server = createLegacyDemoServer(); await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    const port = server.address().port; const response = await fetch(`http://127.0.0.1:${port}/ui-import-1797562276997`);
    assert.equal(response.status, 200); const items = await response.json(); assert.equal(items.length, 1); assert.equal(items[0].departmentId, 'dept-finance'); assert.ok(items[0].content.includes('真实老系统数据'));
  } finally { await new Promise(resolve => server.close(resolve)); }
});
