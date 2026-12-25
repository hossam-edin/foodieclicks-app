const assert=require('assert');const {w,T,errors}=require('./harness.cjs');
// guest surface: chips wrap+arrow, search, layout toggle
w.__FC_GUEST_MODE=true;T.lang='en';T.view='publicMenu';
let html=T.renderPublicView();
assert(html.includes('guest-cat-wrap')&&html.includes('guest-cat-more'),'chips more arrow');
assert(html.includes('guestSearchMain'),'search field');
assert(html.includes("fcGuestLayout('grid')")&&html.includes("fcGuestLayout('list')"),'layout toggle');
assert(html.includes('<svg'),'svg icons, no emoji buttons');
// search filters by name/description, empty state
const first=T.DATA[T.tenantId].items[0];
w.fcGuestSearch({id:'guestSearchMain',value:first.name.en.split(' ')[0],selectionStart:3});
html=T.renderPublicView();
assert(html.includes(first.name.en),'search keeps match');
w.fcGuestSearch({id:'guestSearchMain',value:'zzzz-no-dish',selectionStart:4});
html=T.renderPublicView();
assert(html.includes('No dishes match'),'empty state EN');
w.fcGuestSearch({id:'guestSearchMain',value:'',selectionStart:0});
// grid toggle + session memory
w.fcGuestLayout('grid');
assert.strictEqual(w.sessionStorage.getItem('fc-guest-layout'),'grid','layout remembered in session');
html=T.renderPublicView();
assert(html.includes('guest-items grid'),'grid layout rendered');
assert(html.includes('aria-pressed="true"'),'grid pressed state');
w.fcGuestLayout('list');
assert(T.renderPublicView().includes('guest-items list'),'back to list');
// AR labels
T.lang='ar';html=T.renderPublicView();
assert(html.includes('ابحث عن طبق'),'AR search placeholder');
assert(html.includes('المزيد من التصنيفات'),'AR more label');
w.fcGuestSearch({id:'guestSearchMain',value:'zzzz',selectionStart:4});
assert(T.renderPublicView().includes('لا توجد أطباق مطابقة'),'empty state AR');
w.fcGuestSearch({id:'guestSearchMain',value:'',selectionStart:0});
T.lang='en';w.__FC_GUEST_MODE=false;
const fs=require('fs');const src=fs.readFileSync(__dirname+'/../index.html','utf8');
assert(src.includes('grid-template-columns:repeat(2,minmax(0,1fr))'),'grid columns cannot overflow');
assert(/\.guest-items\.grid \.mini-dish\{[^}]*min-width:0/.test(src),'grid cards shrink');
console.log('guest-menu-tools OK; errors',errors.length);
