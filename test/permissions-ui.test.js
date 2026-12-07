const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const html = fs.readFileSync(path.join(__dirname, '../public/index.html'), 'utf8');
test('pending users see the permissions screen without fetching expense data', async () => {
  const elements = new Map();
  const element = id => {
    if (!elements.has(id)) elements.set(id, { style: {}, classList: { add() {}, remove() {} } });
    return elements.get(id);
  };
  let ready = false;
  const context = {
    state: { user: { roles: [] } },
    document: { getElementById: element },
    refreshCaches() { throw new Error('Pending user must not fetch data'); },
    window: { KomfortAndroid: { postMessage() { ready = true; } } },
  };
  vm.createContext(context);
  vm.runInContext(html.slice(html.indexOf('function hasPermissions(){'), html.indexOf('async function refreshCaches(){')), context);
  await context.enterApp();
  assert.equal(element('permissions-pending').style.display, 'flex');
  assert.equal(element('login-view').style.display, 'none');
  assert.equal(ready, true);
  assert.match(html, /Ask an admin to assign you permissions/);
});
test('all inline website scripts parse', () => {
  for (const match of html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g)) new vm.Script(match[1]);
});

test('unlock dialog sends the reason and refreshes the editable claim only after success', async () => {
  const button = { disabled: false };
  const requests = [], opened = [], messages = [];
  let reason = '', finance = false, modal = '', closed = false, fail = false;
  const context = {
    isFinance: () => finance,
    openModal: markup => { modal = markup; },
    val: () => reason,
    document: { getElementById: () => button },
    _enc: encodeURIComponent,
    apiFetch: async (...args) => {
      assert.equal(button.disabled, true);
      requests.push(args);
      if (fail) throw new Error('Claim already locked');
    },
    closeModal: () => { closed = true; },
    toast: (...args) => messages.push(args),
    openReport: async id => opened.push(id),
  };
  vm.createContext(context);
  vm.runInContext(html.slice(html.indexOf('function unlockReport(id){'), html.indexOf('async function doRename(id){')), context);
  context.unlockReport('claim');
  assert.equal(modal, '');
  finance = true;
  context.unlockReport('claim');
  assert.match(modal, /Previous approvals will be cleared/);
  await context.confirmUnlockReport('claim');
  assert.equal(requests.length, 0);
  reason = 'Correct VAT';
  await context.confirmUnlockReport('claim');
  assert.equal(JSON.stringify(requests[0]), JSON.stringify(['POST', '/api/reports/claim/unlock', { reason }]));
  assert.equal(closed, true);
  assert.deepEqual(opened, ['claim']);
  assert.equal(button.disabled, false);
  fail = true; closed = false;
  await context.confirmUnlockReport('claim');
  assert.equal(closed, false);
  assert.equal(opened.length, 1);
  assert.equal(button.disabled, false);
  assert.deepEqual(messages.at(-1), ['Claim already locked', 'error']);
});
