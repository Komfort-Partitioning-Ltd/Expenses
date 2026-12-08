const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'expenses-storage-test-'));
process.env.DATA_DIR = dir;
process.env.BACKUP_KEEP = '6';
const MiB = 1024 * 1024;
const backups = () => fs.readdirSync(path.join(dir, 'backups')).filter(f => /^expenses-.*\.db$/.test(f)).sort();
const today = () => `expenses-${new Date().toISOString().slice(0, 10)}.db`;
let store, logs = [];

test.before(async () => {
  for (const k of ['log', 'warn', 'error']) console[k] = (...a) => logs.push(a.join(' '));
  store = require('../database');
  await store.initDb();
});
test.after(() => fs.rmSync(dir, { recursive: true, force: true }));
function fakeOlderBackups(n) {
  for (const f of backups()) if (f !== today()) fs.unlinkSync(path.join(dir, 'backups', f));
  for (let i = 1; i <= n; i++) fs.writeFileSync(path.join(dir, 'backups', `expenses-2020-01-${String(i).padStart(2, '0')}.db`), 'old');
}
function withFreeSpace(freeFor, fn) {
  const real = fs.statfsSync;
  fs.statfsSync = () => ({ bsize: 1, bavail: freeFor(backups().length) });
  try { return fn(); } finally { fs.statfsSync = real; }
}

test('a failed save leaves the previous database file intact and keeps the change for a retry', () => {
  store.put('settings', 'k', { key: 'k', value: 'saved' });
  assert.equal(store.save(), true);
  const before = fs.readFileSync(store.DB_PATH);
  store.put('settings', 'k', { key: 'k', value: 'not yet saved' });
  const real = fs.writeFileSync;
  fs.writeFileSync = (file, data) => { real(file, data.subarray(0, 10)); const e = new Error('ENOSPC: no space left on device'); e.code = 'ENOSPC'; throw e; };
  try { assert.equal(store.save(), false); } finally { fs.writeFileSync = real; }
  assert.deepEqual(fs.readFileSync(store.DB_PATH), before);
  assert.equal(fs.existsSync(store.DB_PATH + '.tmp'), false);
  assert.ok(logs.some(l => l.includes('DATABASE SAVE FAILED')));
  assert.equal(store.save(), true);
  assert.notDeepEqual(fs.readFileSync(store.DB_PATH), before);
});

test('keeps at most BACKUP_KEEP backups when there is room', () => {
  fakeOlderBackups(9);
  withFreeSpace(() => 10_000 * MiB, () => store.backupDb());
  assert.equal(backups().length, 6);
  assert.ok(backups().includes(today()));
  assert.deepEqual(backups().slice(0, 5), ['expenses-2020-01-05.db', 'expenses-2020-01-06.db', 'expenses-2020-01-07.db', 'expenses-2020-01-08.db', 'expenses-2020-01-09.db']);
});

test('removes the oldest backups to keep room for the next backup and the next save', () => {
  fakeOlderBackups(5);
  logs = [];
  // Pretend each backup file uses 30 MB, with room for only 2 older ones plus the new copy.
  withFreeSpace(n => (3 - n) * 30 * MiB + 25 * MiB, () => store.backupDb());
  assert.deepEqual(backups(), ['expenses-2020-01-04.db', 'expenses-2020-01-05.db', today()]);
  assert.ok(logs.some(l => l.includes('only 3 of 6 backups fit')));
});

test('skips the backup (keeping the newest older one) rather than filling the disk', () => {
  fakeOlderBackups(4);
  fs.unlinkSync(path.join(dir, 'backups', today()));
  logs = [];
  withFreeSpace(() => 0, () => store.backupDb());
  assert.deepEqual(backups(), ['expenses-2020-01-04.db']);
  assert.ok(logs.some(l => l.includes('BACKUP SKIPPED: disk nearly full')));
});
