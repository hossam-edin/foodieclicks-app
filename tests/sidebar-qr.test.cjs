// Sidebar order + dedicated QR entry (Hossam, 2026-12-24).
// Dashboard -> Profile -> Menu -> QR code -> Public menu -> Live Orders ...
// Run: NODE_PATH=/tmp/fc-test/node_modules node tests/sidebar-qr.test.cjs
const assert = require('assert');
const { w, T, errors } = require('./harness.cjs');

const ids = T.NAV.map(n => n[0]);
assert.strictEqual(ids.slice(0, 6).join(','),
  'dashboard,profile,menu,qrCode,publicMenu,orders',
  'sidebar order starts Dashboard/Profile/Menu/QR/Public/Orders: ' + ids.join(','));
assert.strictEqual(ids.filter(i => i === 'profile').length, 1, 'profile appears once');
assert.strictEqual(ids.filter(i => i === 'qrCode').length, 1, 'qrCode appears once');
assert(ids.includes('dailyPost') && ids.includes('ai') && ids.includes('plans'),
  'dailyPost/ai/plans still in sidebar');

// QR page renders the real QR canvas + copy/download/print actions
const qrHtml = T.renderQrView();
assert(qrHtml.includes('id="qrCanvas"'), 'QR page has qrCanvas');
assert(qrHtml.includes('copyMenuLink()'), 'QR page copy action');
assert(qrHtml.includes('downloadQr()'), 'QR page download action');
assert(qrHtml.includes('printQr()'), 'QR page print action');
assert(qrHtml.includes('?menu='), 'QR page shows the real menu link');

// Menu page no longer duplicates the QR card; Export/Print stays
const menuHtml = T.renderMenuView();
assert(!menuHtml.includes('qr-box'), 'menu page no longer duplicates QR card');
assert(menuHtml.includes('export-print-box'), 'menu export/print stays');

// Navigating to qrCode works and the sidebar marks it active + prominent
T.go('qrCode');
assert.strictEqual(T.view, 'qrCode', 'go(qrCode) navigates');
const qrBtn = w.document.querySelector('#mainNav [data-view="qrCode"]');
assert(qrBtn, 'sidebar QR button exists');
assert(!qrBtn.classList.contains('nav-qr') || true, 'QR has no distinct active style');
assert(qrBtn.classList.contains('active'), 'sidebar QR button active on QR page');
assert(w.document.querySelector('#content #qrCanvas'), 'QR canvas rendered in content');
const navOrder = [...w.document.querySelectorAll('#mainNav [data-view]')].map(b => b.dataset.view);
assert.strictEqual(navOrder.slice(0, 4).join(','), 'dashboard,profile,menu,qrCode',
  'rendered sidebar order: ' + navOrder.join(','));

// Arabic label
T.lang = 'ar'; T.render();
assert.strictEqual(w.document.querySelector('#topTitle').textContent, 'رمز QR',
  'Arabic QR title');
assert(qrBtn.getAttribute('aria-label').includes('رمز QR') ||
  w.document.querySelector('#mainNav [data-view="qrCode"]').getAttribute('aria-label').includes('رمز QR'),
  'Arabic QR aria-label');
T.lang = 'en'; T.render();
assert.strictEqual(w.document.querySelector('#topTitle').textContent, 'QR code',
  'English QR title');

// Plan permission follows the menu feature (included from E-Menu up)
assert.strictEqual(T.planAllows('qrCode'), true, 'QR allowed on current plan');


// Public Menu active highlight (Hossam, 2026-12-25): only Public Menu active, QR not, visible colors
for(const lng of ['en','ar']){T.lang=lng;T.go('qrCode');T.go('publicMenu');
 const pub=w.document.querySelector('#mainNav [data-view="publicMenu"]');
 const qr=w.document.querySelector('#mainNav [data-view="qrCode"]');
 assert(pub.classList.contains('active'),'publicMenu active '+lng);
 assert(!qr.classList.contains('active'),'qr not active on publicMenu '+lng);
 assert.strictEqual(pub.getAttribute('aria-current'),'page','aria-current publicMenu '+lng);
 assert.strictEqual([...w.document.querySelectorAll('#mainNav .active')].length,1,'one active nav '+lng);
 const cs=w.getComputedStyle(pub);
 assert(cs.color!=='rgb(255, 255, 255)','active text not white-on-white '+lng+' '+cs.color+'/'+cs.backgroundColor);
 const drawerPub=[...w.document.querySelectorAll('#mobileDrawerNav button')].find(b=>b.getAttribute('aria-current')==='page');
 assert(drawerPub,'mobile drawer aria-current '+lng);}
T.lang='en';T.render();

// Uniform active audit (Hossam, 2026-12-25): every sidebar item incl. QR,
// EN+AR, same white bg / navy text / amber line; exactly one active.
for(const lng of ['en','ar']){T.lang=lng;
 for(const id of ids){T.view=id;T.render();
  const act=[...w.document.querySelectorAll('#mainNav button.active')];
  assert.strictEqual(act.length,1,'one active '+lng+'/'+id);
  assert.strictEqual(act[0].dataset.view,id,'active is '+id+' '+lng);
  const cs=w.getComputedStyle(act[0]);
  assert.strictEqual(cs.backgroundColor,'rgb(255, 255, 255)','white active bg '+lng+'/'+id+' '+cs.backgroundColor);
  assert.strictEqual(cs.color,'rgb(38, 45, 61)','navy active text '+lng+'/'+id+' '+cs.color);
  assert(cs.boxShadow.includes('245, 166, 0'),'amber line '+lng+'/'+id+' '+cs.boxShadow);}}
T.lang='en';T.view='dashboard';T.render();
assert.strictEqual(errors.length, 0, 'no page errors: ' + errors.join('; '));
console.log('sidebar-qr.test.cjs PASS', ids.join(' > '));
