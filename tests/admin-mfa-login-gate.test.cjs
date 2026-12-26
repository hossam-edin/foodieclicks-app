// MFA login gate: password alone must NOT enter when a verified factor exists.
const assert=require('assert');
const {w,errors}=require('./harness.cjs');
const b64=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt=aal=>`${b64({alg:'none'})}.${b64({sub:'admin1',email:'support@foodieclicks-in.com',aal,exp:4102444800})}.sig`;
let verifyAttempts=0;
w.fetch=async(url,opts={})=>{
  const u=String(url);
  const json=(data,status=200)=>({ok:status<300,status,text:async()=>JSON.stringify(data)});
  if(u.includes('/auth/v1/token'))return json({access_token:jwt('aal1'),refresh_token:'r1',expires_in:3600,user:{id:'admin1',email:'support@foodieclicks-in.com'}});
  if(u.includes('/rpc/get_my_context'))return json({user_id:'admin1',is_platform_admin:true,profile:{id:'admin1'},memberships:[]});
  if(u.includes('/auth/v1/user'))return json({id:'admin1',email:'support@foodieclicks-in.com',
    factors:[{id:'factor1',factor_type:'totp',status:'verified',friendly_name:'Foodieclicks admin'}]});
  if(u.includes('/auth/v1/factors/factor1/challenge'))return json({id:'chal1',type:'totp',expires_at:4102444800});
  if(u.includes('/auth/v1/factors/factor1/verify')){
    verifyAttempts++;
    const body=JSON.parse(opts.body||'{}');
    if(body.code!=='123456')return json({msg:'Invalid TOTP code entered'},422);
    return json({access_token:jwt('aal2'),refresh_token:'r2',expires_in:3600,user:{id:'admin1',email:'support@foodieclicks-in.com'}});
  }
  if(u.includes('/rpc/admin_list_restaurants'))return json([]);
  if(u.includes('/rpc/admin_list_plan_requests'))return json([]);
  return json({},200);
};
const tick=()=>new Promise(r=>setTimeout(r,60));
(async()=>{
  w.fcAuthMode('signin');
  w.document.querySelector('#authEmail').value='support@foodieclicks-in.com';
  w.document.querySelector('#authPassword').value='long-password-123';
  await w.fcAuthSubmit();await tick();await tick();await tick();
  // blocked: gate visible, app hidden
  assert(w.document.querySelector('#fcMfaGate'),'blocking code screen shown after password login');
  assert(w.document.querySelector('#app').style.display==='none','app not entered with password alone');
  assert(w.document.body.textContent.includes('Enter the 6-digit code from your authenticator app.'),'clear explanation shown');
  assert(w.document.querySelector('#fcMfaGate .fc-mfa-card'),'glass MFA card shown');
  assert(w.document.querySelector('#fcMfaGate .fc-mfa-wordmark'),'wordmark above MFA card');
  // wrong code stays blocked with error
  w.document.querySelector('#fcMfaGateCode').value='000000';
  await w.fcMfaGateVerify();await tick();
  assert(w.document.querySelector('#fcMfaGate'),'wrong code stays blocked');
  assert(w.document.body.textContent.includes('not correct or has expired'),'wrong-code error shown');
  assert(w.document.querySelector('#app').style.display==='none','still not entered after wrong code');
  // correct code enters
  w.document.querySelector('#fcMfaGateCode').value='123456';
  await w.fcMfaGateVerify();await tick();await tick();await tick();
  assert(!w.document.querySelector('#fcMfaGate'),'gate removed after correct code');
  assert(w.document.querySelector('#app').style.display==='block','app entered after aal2 verification');
  assert(verifyAttempts===2,'both verify attempts reached Supabase Auth');
  console.log('admin-mfa-login-gate.test.cjs PASS; page errors:',errors.length);
  if(errors.length)console.log(errors.slice(0,5));
})().catch(e=>{console.error(e);process.exit(1)});
