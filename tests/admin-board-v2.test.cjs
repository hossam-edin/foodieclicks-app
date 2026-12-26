// Admin board v2 (reviewer notes, 2026-12-25): counters, restaurant
// table + search/filter, suspend/reactivate, new users, honest support
// section, audit log, single sign-out, "Platform admin account" label.
// Mock data mirrors reality: ONE restaurant (Hossam's), Pro, Jan renewal.
const assert=require('assert');
const {w,T,errors}=require('./harness.cjs');
const b64=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt=`${b64({alg:'none'})}.${b64({sub:'admin1',email:'support@foodieclicks-in.com',aal:'aal2',exp:4102444800})}.sig`;
let suspended=false,suspendCall=null;
const restaurant=()=>({id:'r1',name:'Foodieclicks',nameAr:'فودي كليكس',slug:'foodieclicks',
 city:'Ras Al Khaimah',isPublished:true,archivedAt:null,
 suspendedAt:suspended?'2026-12-25T10:00:00Z':null,
 suspensionReason:suspended?'test reason':null,
 createdAt:'2026-12-22T00:00:00Z',ownerEmail:'hossam.badredin@gmail.com',
 planId:'pro',cycle:'monthly',status:'active',renewalDate:'2027-01-22',
 cancelAtPeriodEnd:false,pendingRequests:0,menuItems:10,
 aiUnitsThisMonth:0,lastActivityAt:'2026-12-25T09:00:00Z'});
w.fetch=async(url,opts={})=>{
  const u=String(url);
  const json=(data,status=200)=>({ok:status<300,status,text:async()=>JSON.stringify(data)});
  if(u.includes('/auth/v1/token'))return json({access_token:jwt,refresh_token:'r',expires_in:3600,user:{id:'admin1',email:'support@foodieclicks-in.com'}});
  if(u.includes('/rpc/get_my_context'))return json({user_id:'admin1',is_platform_admin:true,profile:{id:'admin1'},memberships:[]});
  if(u.includes('/auth/v1/user'))return json({id:'admin1',email:'support@foodieclicks-in.com',
    factors:[{id:'factor1',factor_type:'totp',status:'verified'}]});
  if(u.includes('/rpc/admin_overview'))return json({totalRestaurants:1,publishedRestaurants:suspended?0:1,
    suspendedRestaurants:suspended?1:0,newSignupsWeek:2,newRestaurantsWeek:0,
    restaurantsWithoutMenu:0,pendingRequests:0,aiUnitsThisMonth:0,aiUnitsAllTime:0,demoEntriesToday:3,demoEntriesWeek:11});
  if(u.includes('/rpc/admin_list_restaurants'))return json([restaurant()]);
  if(u.includes('/rpc/admin_list_plan_requests'))return json([]);
  if(u.includes('/rpc/admin_list_new_users'))return json([
    {email:'support@foodieclicks-in.com',createdAt:'2026-12-22T00:00:00Z',lastSignInAt:'2026-12-25T09:30:00Z',restaurantCount:0,isPlatformAdmin:true},
    {email:'hossam.badredin@gmail.com',createdAt:'2026-12-22T00:00:00Z',lastSignInAt:'2026-12-25T09:00:00Z',restaurantCount:1,isPlatformAdmin:false}]);
  if(u.includes('/rpc/admin_audit_log'))return json(suspended?[
    {id:1,action:'restaurant.suspended',actorEmail:'support@foodieclicks-in.com',
     restaurantName:'Foodieclicks',restaurantSlug:'foodieclicks',
     metadata:{reason:'test reason'},createdAt:'2026-12-25T10:00:00Z'}]:[]);
  if(u.includes('/rpc/admin_set_restaurant_suspended')){
    suspendCall=JSON.parse(opts.body||'{}');
    suspended=!!suspendCall.p_suspended;
    return json({id:'r1',slug:'foodieclicks',suspendedAt:suspended?'2026-12-25T10:00:00Z':null});
  }
  return json({},200);
};
const tick=()=>new Promise(r=>setTimeout(r,80));
const txt=sel=>{const e=w.document.querySelector(sel);return e?e.textContent:''};
(async()=>{
  w.fcAuthMode('signin');
  w.document.querySelector('#authEmail').value='support@foodieclicks-in.com';
  w.document.querySelector('#authPassword').value='long-password-123';
  await w.fcAuthSubmit();await tick();await tick();await tick();await tick();
  let c=txt('#content');
  // overview counters, honest numbers
  for(const label of ['Published restaurants','New signups this week','Restaurants without a menu','AI usage this month','Demo entries','3 today','11 in the last 7 days'])
    assert(c.includes(label),'counter: '+label);
  assert(!c.includes('migration 018'),'no v2-missing notice when 018 data loads');
  // single sign-out: sidebar Log out only, no header Sign out
  // one on desktop (sidebar), one in the mobile drawer, none in header
  const signOutBtns=[...w.document.querySelectorAll('aside:not(.mobile-drawer) button,#content button,.topbar button')]
    .filter(b=>/^(Sign out|Log out)$/.test(b.textContent.trim()));
  assert.strictEqual(signOutBtns.length,1,
    'exactly one desktop sign-out control: '+signOutBtns.map(b=>b.textContent.trim()));
  const drawerOut=[...w.document.querySelectorAll('.mobile-drawer button')]
    .filter(b=>/^(Sign out|Log out)$/.test(b.textContent.trim()));
  assert.strictEqual(drawerOut.length,1,'exactly one drawer sign-out');
  assert(txt('.side-foot').includes('Platform admin account'),'admin label, not workspace: '+txt('.side-foot'));
  assert(!txt('.shell').includes('your own workspace'),'no workspace label for admin');
  // sidebar sections
  const nav=txt('#mainNav');
  for(const item of ['Overview','Restaurants','Plan requests','New users','Support','Audit log'])
    assert(nav.includes(item),'sidebar section: '+item);
  // restaurants table + search/filter
  w.fcAdminSection('restaurants');await tick();
  c=txt('#content');
  assert(c.includes('Foodieclicks')&&c.includes('hossam.badredin@gmail.com'),'table row');
  assert(c.includes('Last activity')&&c.includes('Menu items'),'table columns');
  assert(w.document.querySelector('#content table'),'rows are a table, not cards');
  w.fcAdminSearch('nomatch');await tick();
  assert(txt('#content').includes('No restaurant matches'),'search filters out');
  w.fcAdminSearch('foodie');await tick();
  assert(txt('#content').includes('Foodieclicks'),'search matches slug/name');
  w.fcAdminSearch('');w.fcAdminFilter('plan','emenu');await tick();
  assert(txt('#content').includes('No restaurant matches'),'plan filter');
  w.fcAdminFilter('plan','');w.fcAdminFilter('status','suspended');await tick();
  assert(txt('#content').includes('No restaurant matches'),'status filter');
  w.fcAdminFilter('status','');await tick();
  // suspend with confirm + reason
  w.fcAdminSuspend('r1',true);await tick();
  assert(w.document.body.textContent.includes('Guests will no longer see its menu'),'suspend confirm explains guest block');
  w.document.querySelector('#fcSuspendReason').value='test reason';
  await w.fcAdminSuspendConfirm('r1',true);await tick();await tick();await tick();
  assert(suspendCall&&suspendCall.p_suspended===true&&suspendCall.p_reason==='test reason','suspend RPC with reason');
  c=txt('#content');
  assert(c.includes('Suspended')&&c.includes('Reactivate'),'suspended state + reactivate action');
  // audit log shows decision
  w.fcAdminSection('audit');await tick();
  c=txt('#content');
  assert(c.includes('Restaurant suspended')&&c.includes('support@foodieclicks-in.com'),'audit entry with actor');
  // new users
  w.fcAdminSection('users');await tick();
  c=txt('#content');
  assert(c.includes('hossam.badredin@gmail.com')&&c.includes('Platform admin'),'users list');
  // support honesty
  w.fcAdminSection('support');await tick();
  c=txt('#content');
  assert(c.includes('no support access into restaurant data yet'),'honest support copy');
  assert(!c.includes('approves time-limited support access'),'no unimplemented promise');
  // reactivate
  w.fcAdminSection('restaurants');await tick();
  await w.fcAdminSuspendConfirm('r1',false);await tick();await tick();await tick();
  assert(suspendCall.p_suspended===false,'reactivate RPC');
  assert(txt('#content').includes('Suspend'),'back to active with Suspend action');
  // Arabic overview
  T.lang='ar';w.fcAdminSection('overview');await tick();
  c=txt('#content');
  for(const label of ['مطاعم منشورة','تسجيلات جديدة هذا الأسبوع','مطاعم بدون قائمة','سجل التدقيق'])
    assert(c.includes(label),'Arabic: '+label);
  console.log('admin-board-v2.test.cjs PASS; page errors:',errors.length);
  assert.strictEqual(errors.length,0,'no page errors: '+errors.slice(0,3));
  process.exit(0);
})().catch(e=>{console.error(e);process.exit(1)});
