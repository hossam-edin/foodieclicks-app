// Clean admin view: admin-only sees only platform board; owner normal;
// admin+owner lands on board, restaurant via explicit switcher.
const assert=require('assert');
if(!process.env.SCENARIO){
  const {execFileSync}=require('child_process');
  for(const sc of ['admin','owner','both']){
    execFileSync(process.execPath,[__filename],{env:{...process.env,SCENARIO:sc},stdio:'inherit'});
  }
  console.log('admin-clean-view.test.cjs PASS (3 scenarios)');
  process.exit(0);
}
const scenario=process.env.SCENARIO;
const {w,T,errors}=require('./harness.cjs');
const b64=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt=`${b64({alg:'none'})}.${b64({sub:'u1',email:'u@example.com',aal:'aal1',exp:4102444800})}.sig`;
const membership={membership_id:'m1',role:'owner',grants:[],restaurant:{id:'r1',slug:'test-kitchen',name:'Test Kitchen',name_ar:'مطبخ الاختبار',currency:'AED'}};
w.fetch=async(url,opts={})=>{
  const u=String(url);
  const json=(data,status=200)=>({ok:status<300,status,text:async()=>JSON.stringify(data)});
  if(u.includes('/auth/v1/token'))return json({access_token:jwt,refresh_token:'r',user:{id:'u1',email:'u@example.com'}});
  if(u.includes('/rpc/get_my_context'))return json({user_id:'u1',
    is_platform_admin:scenario!=='owner',profile:{id:'u1'},
    memberships:scenario==='admin'?[]:[membership]});
  if(u.includes('/auth/v1/user'))return json({id:'u1',email:'u@example.com',factors:[]});
  if(u.includes('/rpc/admin_list_restaurants'))return json([{id:'r9',name:'Potato Lab',nameAr:'',slug:'potato-lab',city:'',isPublished:true,archivedAt:null,createdAt:'2026-12-20T00:00:00Z',ownerEmail:'o@x.example',planId:'menu',cycle:'monthly',status:'active',renewalDate:'2027-01-20',cancelAtPeriodEnd:false,pendingRequests:0}]);
  if(u.includes('/rpc/admin_list_plan_requests'))return json([]);
  return json({},200);
};
const tick=()=>new Promise(r=>setTimeout(r,80));
const txt=sel=>{const e=w.document.querySelector(sel);return e?e.textContent:''};
(async()=>{
  w.fcAuthMode('signin');
  w.document.querySelector('#authEmail').value='u@example.com';
  w.document.querySelector('#authPassword').value='long-password-123';
  await w.fcAuthSubmit();await tick();await tick();await tick();await tick();
  const content=txt('#content'),nav=txt('#mainNav'),bar=txt('#mobileTaskbar');
  if(scenario==='admin'){
    assert.strictEqual(T.view,'plans','admin lands on board');
    assert(content.includes('Platform administration'),'board heading');
    assert(content.includes('Published restaurants'),'overview counters');
    assert(content.includes('Admin security'),'MFA card on board');
    w.fcAdminSection('restaurants');await tick();
    assert(txt('#content').includes('Potato Lab'),'restaurants table listed');
    w.fcAdminSection('overview');await tick();
    for(const bad of ['Branding','Home CMS','Portfolio','Billing tool','Billing history','Users & roles','Support access','My restaurant','Create test restaurant'])
      assert(!content.includes(bad),'no restaurant tab/heading: '+bad);
    assert(nav.includes('Overview')&&nav.includes('Restaurants')&&nav.includes('Audit log')&&!nav.includes('Dashboard')&&!nav.includes('Live Orders'),'sidebar admin sections: '+nav);
    assert(bar.includes('Platform admin')&&!bar.includes('Live Orders')&&!bar.includes('QR'),'taskbar admin only: '+bar);
    assert.strictEqual(txt('#topTitle'),'Platform admin','top title admin');
    assert(!txt('#topEyebrow').includes('restaurant'),'no My Restaurant eyebrow');
    // trying to go to a restaurant view stays on board
    w.go('dashboard');await tick();
    assert.strictEqual(T.view,'plans','restaurant view blocked for admin-only');
    // Arabic
    T.lang='ar';T.render();await tick();
    assert(txt('#content').includes('إدارة المنصة'),'Arabic board');
    assert(!txt('#content').includes('الهوية البصرية'),'no Arabic branding tab');
  }
  if(scenario==='owner'){
    assert(!content.includes('Platform administration'),'owner no board');
    assert(!nav.includes('Platform admin'),'owner nav normal');
    T.view='plans';T.render();await tick();
    const c2=txt('#content');
    assert(c2.includes('Branding')||c2.includes('Plans'),'owner plans tabs present');
    assert(![...w.document.querySelectorAll('#content .subnav button')].some(b=>b.textContent.trim()==='Platform admin'),'owner no platform tab');
  }
  if(scenario==='both'){
    assert.strictEqual(T.view,'plans','admin+owner defaults to board');
    assert(content.includes('Platform administration'),'board first');
    assert(!content.includes('Branding'),'no restaurant tabs on board');
    assert(w.document.querySelector('#fcWsSwitch'),'explicit switcher present');
    w.fcSwitchWorkspace('restaurant');await tick();await tick();
    assert.strictEqual(T.view,'dashboard','switcher opens restaurant');
    assert(txt('#mainNav').includes('Dashboard'),'restaurant nav back');
    assert(txt('#mainNav').includes('Platform admin'),'switch back in nav');
    w.fcSwitchWorkspace('admin');await tick();await tick();
    assert.strictEqual(T.view,'plans','switch back to board');
    assert(txt('#content').includes('Platform administration'),'board again');
  }
  console.log('admin-clean-view['+scenario+'] PASS; page errors:',errors.length);
  assert.strictEqual(errors.length,0,'no page errors: '+errors.slice(0,3));
})().catch(e=>{console.error(scenario,e);process.exit(1)});
