const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

test('light lines drop receipt images but keep counts; claim lookups use the report_id index', async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'expenses-db-test-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  process.env.DATA_DIR = dir;
  const logs = console.log; console.log = () => {};
  const store = require('../database');
  try { await store.initDb(); } finally { console.log = logs; }
  const receipt = { name: 'r.jpg', mime: 'image/jpeg', data: 'data:image/jpeg;base64,' + 'A'.repeat(4000) };
  store.put('lines', 'a', { id: 'a', report_id: 'r1', amount: 5, receipts: [receipt, { ...receipt, name: 'b.jpg' }] });
  store.put('lines', 'b', { id: 'b', report_id: 'r2', amount: 7 });
  store.put('lines', 'c', { id: 'c', report_id: 'r1', amount: 1, receipts: [] });
  store.put('reports', 'r1', { id: 'r1', report_id: 'r1' }); // not a line: must never be returned as one

  const light = Object.fromEntries(store.getAllLightLines().map(l => [l.id, l]));
  assert.deepEqual(Object.keys(light).sort(), ['a', 'b', 'c']);
  assert.deepEqual(light.a.receipts, [{ name: 'r.jpg', mime: 'image/jpeg' }, { name: 'b.jpg', mime: 'image/jpeg' }]);
  assert.equal(light.a.amount, 5);
  assert.deepEqual(light.c.receipts, []);
  assert.equal(light.b.receipts, undefined);
  assert.equal(store.get('lines', 'a').receipts[0].data, receipt.data); // stored data untouched

  assert.deepEqual(store.linesForReport('r1').map(l => l.id).sort(), ['a', 'c']);
  assert.equal(store.linesForReport('r1').find(l => l.id === 'a').receipts[0].data, receipt.data);
  assert.equal(store.linesForReport('r1', true).find(l => l.id === 'a').receipts[0].data, undefined);
  assert.deepEqual(store.linesForReport('missing'), []);
});
