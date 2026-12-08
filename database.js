// Shared, server-side data store for the Komfort Expenses System.
// A single SQLite database (via sql.js) persisted to a file on DATA_DIR.
// Every front-end "store" (users, reports, lines, …) is kept as JSON rows in
// one generic `records` table, so the front-end's data model stays authoritative.
const initSqlJs = require('sql.js');
const fs = require('fs');
const path = require('path');
const bcrypt = require('bcryptjs');
const { randomUUID: uuidv4 } = require('crypto');

// DATA_DIR points at the persistent disk in production (e.g. /var/data on Render),
// falling back to a local ./data folder for development.
const DATA_DIR = process.env.DATA_DIR || path.join(__dirname, 'data');
const DB_PATH = path.join(DATA_DIR, 'expenses-system.db');

let db = null;
let SQL = null;
let dirty = false;

function save() {
  if (!db) return;
  fs.writeFileSync(DB_PATH, Buffer.from(db.export()));
  dirty = false;
}
// Flush to disk shortly after writes (debounced by the interval) so a burst of
// writes doesn't rewrite the file on every call.
setInterval(() => { if (dirty) save(); }, 4000).unref(); // unref: never keeps the process alive on its own (the HTTP server does)

async function initDb() {
  if (db) return db;
  if (!fs.existsSync(DATA_DIR)) fs.mkdirSync(DATA_DIR, { recursive: true });
  SQL = await initSqlJs();
  db = fs.existsSync(DB_PATH) ? new SQL.Database(fs.readFileSync(DB_PATH)) : new SQL.Database();
  db.run(`CREATE TABLE IF NOT EXISTS records (
    store TEXT NOT NULL,
    key   TEXT NOT NULL,
    data  TEXT NOT NULL,
    PRIMARY KEY (store, key)
  )`);
  db.run(`CREATE TABLE IF NOT EXISTS counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL)`);
  // Finds a claim's lines without reading every line (and every receipt image) in the database.
  db.run(`CREATE INDEX IF NOT EXISTS idx_lines_report ON records(json_extract(data,'$.report_id')) WHERE store='lines'`);
  seedBootstrapAdmin();
  save();
  backupDb();          // take a snapshot on every startup
  return db;
}

// ── Automatic backups ──
// Keep a rolling set of dated snapshots of the database file on the persistent
// disk, so data can be recovered after an accidental bad edit or deletion.
// A new snapshot is taken on startup and once every 24h; the newest BACKUP_KEEP
// are retained. For off-site/disaster recovery, download a copy periodically via
// the finance-only /api/backup endpoint.
const BACKUP_DIR = path.join(DATA_DIR, 'backups');
const BACKUP_KEEP = 14;
function backupDb() {
  try {
    if (!db) return;
    save();
    if (!fs.existsSync(BACKUP_DIR)) fs.mkdirSync(BACKUP_DIR, { recursive: true });
    const stamp = new Date().toISOString().slice(0, 10);
    fs.copyFileSync(DB_PATH, path.join(BACKUP_DIR, `expenses-${stamp}.db`));
    const files = fs.readdirSync(BACKUP_DIR)
      .filter(f => /^expenses-\d{4}-\d{2}-\d{2}\.db$/.test(f)).sort();
    while (files.length > BACKUP_KEEP) {
      try { fs.unlinkSync(path.join(BACKUP_DIR, files.shift())); } catch (e) {}
    }
    console.log('DB backup written for', stamp, '(' + files.length + ' kept)');
  } catch (e) { console.warn('Backup failed:', e.message); }
}
setInterval(backupDb, 24 * 60 * 60 * 1000).unref();

// ── Generic record access ──
function getAll(store) {
  const stmt = db.prepare('SELECT data FROM records WHERE store = ?');
  stmt.bind([store]);
  const rows = [];
  while (stmt.step()) rows.push(JSON.parse(stmt.getAsObject().data));
  stmt.free();
  return rows;
}
function get(store, key) {
  const stmt = db.prepare('SELECT data FROM records WHERE store = ? AND key = ?');
  stmt.bind([store, String(key)]);
  let out = null;
  if (stmt.step()) out = JSON.parse(stmt.getAsObject().data);
  stmt.free();
  return out;
}
function rows(sql, params) {
  const stmt = db.prepare(sql);
  stmt.bind(params);
  const out = [];
  while (stmt.step()) out.push(JSON.parse(stmt.get()[0]));
  stmt.free();
  return out;
}
// Receipts are stored inline as base64 images (up to 8 MB each). Lists, totals and reports only
// need to know how many there are, so "light" lines keep each receipt's name/mime but drop its data.
// The stripping happens inside SQLite, so the images are never parsed into JavaScript.
const LIGHT_LINE = `CASE WHEN json_type(data,'$.receipts')='array'
  THEN json_set(data,'$.receipts',json((SELECT json_group_array(json_remove(value,'$.data')) FROM json_each(data,'$.receipts'))))
  ELSE data END`;
function getAllLightLines() {
  return rows(`SELECT ${LIGHT_LINE} FROM records WHERE store = 'lines'`, []);
}
// Uses idx_lines_report: the expression must match the index exactly.
function linesForReport(reportId, light = false) {
  return rows(`SELECT ${light ? LIGHT_LINE : 'data'} FROM records WHERE store = 'lines' AND json_extract(data,'$.report_id') = ?`, [String(reportId)]);
}
function put(store, key, obj) {
  db.run('INSERT OR REPLACE INTO records (store, key, data) VALUES (?,?,?)',
    [store, String(key), JSON.stringify(obj)]);
  dirty = true;
}
function del(store, key) {
  db.run('DELETE FROM records WHERE store = ? AND key = ?', [store, String(key)]);
  dirty = true;
}
function nextCounter(name) {
  const stmt = db.prepare('SELECT value FROM counters WHERE name = ?');
  stmt.bind([name]);
  let cur = 0;
  if (stmt.step()) cur = Number(stmt.getAsObject().value) || 0;
  stmt.free();
  const n = cur + 1;
  db.run('INSERT OR REPLACE INTO counters (name, value) VALUES (?, ?)', [name, n]);
  dirty = true;
  return n;
}

// ── One-time bootstrap: create a single admin so someone can log in on day one.
// A random temporary password is printed to the server log (visible only to the
// workspace owner); the admin is forced to change it on first login.
function seedBootstrapAdmin() {
  const hasUsers = getAll('users').length > 0;
  if (hasUsers) return;
  const id = uuidv4();
  const tempPassword = process.env.ADMIN_PASSWORD ||
    ('Komfort-' + Math.random().toString(36).slice(2, 8) + Math.floor(Math.random() * 90 + 10));
  put('users', id, {
    id,
    username: 'admin',
    password_hash: bcrypt.hashSync(tempPassword, 10),
    full_name: 'System Administrator',
    email: null,
    roles: ['employee', 'manager', 'finance', 'credit_card'],
    department_id: null,
    location_id: null,
    approver1_id: null,
    approver2_id: null,
    active: 1,
    must_change_password: true,
    created_at: new Date().toISOString(),
  });
  console.log('──────────────────────────────────────────────');
  console.log(' Bootstrap admin created');
  console.log('   username: admin');
  console.log('   password: ' + tempPassword);
  console.log('   (you will be asked to change it on first login)');
  console.log('──────────────────────────────────────────────');
}

module.exports = { initDb, getAll, get, put, del, getAllLightLines, linesForReport, nextCounter, save, backupDb, DB_PATH, BACKUP_DIR };
