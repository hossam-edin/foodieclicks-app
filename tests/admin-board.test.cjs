const assert=require('assert');
const {w,T,errors}=require('./harness.cjs');
const b64=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt=aal=>`${b64({alg:'none'})}.${b64({sub:'admin1',email:'admin@example.com',aal,exp:4102444800})}.sig`;
let decided=null,challenged=false;
w.fetch=async(url,opts={})=>{
  const u=String(url);
  const json=(data,status=200)=>({ok:status<300,status,text:async()=>JSON.stringify(data)});
  if(u.includes('/auth/v1/token'))return json({access_token:jwt('aal1'),refresh_token:'ref',expires_in:3600,user:{id:'admin1',email:'admin@example.com'}});
  if(u.includes('/rpc/get_my_context'))return json({user_id:'admin1',is_platform_admin:true,profile:{id:'admin1'},memberships:[]});
  if(u.includes('/auth/v1/user'))return json({id:'admin1',email:'admin@example.com',
    factors:[{id:'factor1',factor_type:'totp',status:'verified',friendly_name:'Foodieclicks admin'}]});
  if(u.includes('/auth/v1/factors/factor1/challenge')){challenged=true;return json({id:'chal1',type:'totp',expires_at:4102444800});}
  if(u.includes('/auth/v1/factors/factor1/verify')){
    const body=JSON.parse(opts.body||'{}');
    assert.strictEqual(body.challenge_id,'chal1','verify uses the challenge');
    assert.strictEqual(body.code,'123456','code typed in app is sent');
    return json({access_token:jwt('aal2'),refresh_token:'ref2',expires_in:3600,user:{id:'admin1',email:'admin@example.com'}});
  }
  if(u.includes('/rpc/admin_list_restaurants'))return json([{id:'r1',name:'Potato Lab',nameAr:'',slug:'potato-lab',city:'',isPublished:true,archivedAt:null,createdAt:'2026-12-20T00:00:00Z',ownerEmail:'owner@potatolab.example',planId:'menu',cycle:'monthly',status:'active',renewalDate:'2027-01-20',cancelAtPeriodEnd:false,pendingRequests:1}]);
  if(u.includes('/rpc/admin_list_plan_requests'))return json(decided?[]:[{id:'req1',restaurantId:'r1',restaurantName:'Potato Lab',restaurantNameAr:'',slug:'potato-lab',kind:'plan_change',fromPlan:'menu',toPlan:'growth',cycle:'yearly',currentPlanId:'menu',currentCycle:'monthly',cancelAtPeriodEnd:false,requestedByEmail:'owner@potatolab.example',createdAt:'2026-12-25T00:00:00Z'}]);
  if(u.includes('/rpc/admin_decide_plan_request')){
    decided=JSON.parse(opts.body||'{}');
    return json({id:'req1',decision:decided.p_decision,restaurantId:'r1',subscription:{planId:'growth'}});
  }
  return json({},200);
};
const tick=()=>new Promise(r=>setTimeout(r,60));
(async()=>{
  w.fcAuthMode('signin');
  w.document.querySelector('#authEmail').value='admin@example.com';
  w.document.querySelector('#authPassword').value='long-password-123';
  await w.fcAuthSubmit();await tick();await tick();await tick();
  // MFA gate: verified factor + aal1 session => challenge, no board data
  let body=w.document.body.textContent;
  assert(body.includes('Enter your authenticator code'),'MFA gate blocks entry after password');
  assert(w.document.querySelector('#app').style.display==='none','app not entered before MFA');
  assert(!body.includes('Potato Lab'),'board data not loaded before MFA');
  // type the code in the app and open the board
  w.document.querySelector('#fcMfaGateCode').value='123456';
  await w.fcMfaGateVerify();await tick();await tick();
  assert(challenged,'TOTP challenge requested from Supabase Auth');
  body=w.document.body.textContent;
  assert(body.includes('Published restaurants'),'overview counters load after MFA (aal2)');
  assert(body.includes('Authenticator is on'),'MFA status shown as on');
  w.fcAdminSection('requests');await tick();
  body=w.document.body.textContent;
  assert(body.includes('Potato Lab'),'request restaurant shown');
  assert(body.includes('Approve & activate'),'pending request shown');
  // approve with confirm modal -> decide RPC -> request disappears
  w.fcAdminDecide('req1','approved');await tick();
  assert(w.document.body.textContent.includes('subscription changes immediately'),'confirm dialog explains activation');
  await w.fcAdminDecideConfirm('req1','approved');await tick();await tick();
  assert(decided&&decided.p_request_id==='req1'&&decided.p_decision==='approved','decide RPC called with request + decision');
  body=w.document.body.textContent;
  assert(body.includes('No pending requests'),'approved request leaves the pending list');
  console.log('admin-board.test.cjs PASS; page errors:',errors.length);
  if(errors.length)console.log(errors.slice(0,5));
})().catch(e=>{console.error(e);process.exit(1)});
