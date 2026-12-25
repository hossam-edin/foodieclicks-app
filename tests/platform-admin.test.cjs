const assert=require('assert');
const {w,T,errors}=require('./harness.cjs');
const calls=[];
w.fetch=async(url,opts={})=>{
  calls.push({url:String(url),method:opts.method||'GET'});
  const json=(data,status=200)=>({ok:status<300,status,text:async()=>JSON.stringify(data)});
  if(String(url).includes('/auth/v1/token'))return json({access_token:'tok',refresh_token:'ref',expires_in:3600,user:{id:'admin1',email:'admin@example.com'}});
  if(String(url).includes('/rpc/get_my_context'))return json({user_id:'admin1',is_platform_admin:true,profile:{id:'admin1'},memberships:[]});
  if(String(url).includes('/auth/v1/user'))return json({id:'admin1',email:'admin@example.com',factors:[]});
  if(String(url).includes('/rpc/admin_list_restaurants'))return json([{id:'r1',name:'Potato Lab',nameAr:'مختبر البطاطس',slug:'potato-lab',city:'Ras Al Khaimah',isPublished:true,archivedAt:null,createdAt:'2026-12-20T00:00:00Z',ownerEmail:'owner@potatolab.example',planId:'menu',cycle:'monthly',status:'active',renewalDate:'2027-01-20',cancelAtPeriodEnd:false,pendingRequests:1}]);
  if(String(url).includes('/rpc/admin_list_plan_requests'))return json([{id:'req1',restaurantId:'r1',restaurantName:'Potato Lab',restaurantNameAr:'مختبر البطاطس',slug:'potato-lab',kind:'plan_change',fromPlan:'menu',toPlan:'growth',cycle:'yearly',currentPlanId:'menu',currentCycle:'monthly',cancelAtPeriodEnd:false,requestedByEmail:'owner@potatolab.example',createdAt:'2026-12-25T00:00:00Z'}]);
  return json({},200);
};
const tick=()=>new Promise(r=>setTimeout(r,60));
(async()=>{
  // non-admin on E-Menu stays locked
  T.tenantId='crispy';T.NEXT.crispy.subscription.planId='emenu';
  assert.strictEqual(T.planAllows('orders'),false,'E-Menu has no orders (plan split 2026-12-25)');assert.strictEqual(T.planAllows('accounting'),false,'emenu accounting locked for owner');
  assert.strictEqual(T.canAccessPlatformAdmin(),false,'owner is not platform admin');
  // sign in as platform admin with no restaurant
  w.fcAuthMode('signin');
  w.document.querySelector('#authEmail').value='admin@example.com';
  w.document.querySelector('#authPassword').value='long-password-123';
  await w.fcAuthSubmit();await tick();await tick();await tick();
  assert.strictEqual(w.document.querySelector('#app').style.display,'block','admin enters app, no forced onboarding');
  assert.strictEqual(T.CURRENT_USER.isSuperAdmin,true,'super admin flag from server context');
  assert.strictEqual(T.canAccessPlatformAdmin(),true,'platform admin access granted');
  const body=w.document.body.textContent;
  assert(body.includes('Platform administration'),'platform view shown');
  assert(!w.document.querySelector('#content').textContent.includes('Create test restaurant'),'no create-restaurant on clean admin board');
  // real admin board (migration 017 RPCs): restaurant + pending request
  assert(body.includes('Potato Lab'),'real restaurant listed on admin board');
  assert(body.includes('owner@potatolab.example'),'owner email shown');
  assert(body.includes('Approve & activate'),'pending request can be approved');
  assert(body.includes('Show my QR code'),'MFA enrollment offered to admin');
  // every feature unlocked for admin testing
  ['orders','accounting','employees','stock','dailyPost','ai'].forEach(v=>
    assert.strictEqual(T.planAllows(v),true,'admin unlocked: '+v));
  console.log('platform-admin.test.cjs PASS; page errors:',errors.length);
  if(errors.length)console.log(errors.slice(0,5));
})().catch(e=>{console.error(e);process.exit(1)});
