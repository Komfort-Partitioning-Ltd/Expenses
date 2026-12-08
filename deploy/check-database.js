// Checks that a file is a complete, readable Expenses database, e.g. a copy downloaded from the live
// site before moving it to the server. Prints only how many records of each kind it holds, never their
// contents. Exit code 1 if the file can't be opened.
//   node deploy\check-database.js D:\KomfortExpenses\data\expenses-system.db
const fs = require('fs');
const file = process.argv[2];
if (!file) { console.error('Usage: node deploy/check-database.js <path to .db file>'); process.exit(2); }
require('sql.js')().then(SQL => {
  const db = new SQL.Database(fs.readFileSync(file));
  const integrity = db.exec('PRAGMA integrity_check')[0].values[0][0];
  if (integrity !== 'ok') throw new Error('integrity check failed: ' + integrity);
  const rows = db.exec("SELECT store, COUNT(*) FROM records WHERE store IN ('users','reports','lines') GROUP BY store");
  const counts = Object.fromEntries((rows[0]?.values || []).map(([store, n]) => [store, n]));
  console.log(`${counts.users || 0} users, ${counts.reports || 0} claims, ${counts.lines || 0} lines`);
}).catch(error => { console.log('UNREADABLE: ' + error.message); process.exit(1); });
