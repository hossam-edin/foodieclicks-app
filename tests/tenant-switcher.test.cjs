// Restaurant switcher arrow: hidden with one account, shown with multiple.
// Run: NODE_PATH=/tmp/fc-test/node_modules node tests/tenant-switcher.test.cjs
const assert = require('assert');
const fs = require('fs'), path = require('path');
const { w, T } = require('./harness.cjs');
const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');
assert(html.includes('.tenant-box select.tenant-single{appearance:none'),
  'single-account select removes native arrow');
assert(html.includes('sel.classList.toggle("tenant-single",memberships.length<2)'),
  'real memberships toggle single class');

const sel = w.document.querySelector('#tenantSelect');
T.render();
const n = Object.keys(T.DATA).length;
if (n > 1) {
  assert(!sel.classList.contains('tenant-single'), 'multiple: arrow class absent');
  assert.strictEqual(sel.disabled, false, 'multiple: switcher enabled');
}
// Reduce to the active restaurant only, as a one-account user sees it.
Object.keys(T.DATA).forEach(k => { if (k !== T.tenantId) delete T.DATA[k]; });
T.render();
assert.strictEqual(sel.options.length, 1, 'single: one option');
assert(sel.classList.contains('tenant-single'), 'single: arrow hidden class');
assert.strictEqual(sel.disabled, true, 'single: switcher disabled');
console.log('tenant-switcher: OK');
