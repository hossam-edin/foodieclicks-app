// MFA enroll flow: QR must appear (raw SVG data URI with # must be encoded),
// secret fallback visible, card above board data, errors shown inline.
const assert=require('assert');
const {w,errors}=require('./harness.cjs');
const b64=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt=aal=>`${b64({alg:'none'})}.${b64({sub:'admin1',email:'admin@example.com',aal,exp:4102444800})}.sig`;
let enrollFails=false;
w.fetch=async(url,opts={})=>{
  const u=String(url);
  const json=(data,status=200)=>({ok:status<300,status,text:async()=>JSON.stringify(data)});
  if(u.includes('/auth/v1/token'))return json({access_token:jwt('aal1'),refresh_token:'r1',expires_in:3600,user:{id:'admin1',email:'admin@example.com'}});
  if(u.includes('/rpc/get_my_context'))return json({user_id:'admin1',is_platform_admin:true,profile:{id:'admin1'},memberships:[]});
  if(u.includes('/auth/v1/user'))return json({id:'admin1',email:'admin@example.com',factors:[]});
  if(u.includes('/auth/v1/factors')&&(opts.method||'GET')==='POST'){
    if(enrollFails)return json({msg:'MFA TOTP is disabled for this project'},422);
    // GoTrue-style raw SVG data URI containing # colors and quotes
    const svg='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#ffffff"/><rect width="5" height="5" fill="#000000"/></svg>';
    return json({id:'factor-new',type:'totp',totp:{qr_code:svg /* GoTrue HTTP returns RAW svg, no data: prefix */,secret:'JBSWY3DPEHPK3PXP',uri:'otpauth://totp/Foodieclicks:admin@example.com?secret=JBSWY3DPEHPK3PXP&issuer=Foodieclicks'}});
  }
  if(u.includes('/rpc/admin_list_restaurants'))return json([{id:'r1',name:'Potato Lab',nameAr:'',slug:'potato-lab',city:'',isPublished:true,archivedAt:null,createdAt:'2026-12-20T00:00:00Z',ownerEmail:'owner@potatolab.example',planId:'menu',cycle:'monthly',status:'active',renewalDate:'2027-01-20',cancelAtPeriodEnd:false,pendingRequests:0}]);
  if(u.includes('/rpc/admin_list_plan_requests'))return json([]);
  return json({},200);
};
const tick=()=>new Promise(r=>setTimeout(r,60));
(async()=>{
  w.fcAuthMode('signin');
  w.document.querySelector('#authEmail').value='admin@example.com';
  w.document.querySelector('#authPassword').value='long-password-123';
  await w.fcAuthSubmit();await tick();await tick();await tick();
  let body=w.document.body.textContent;
  assert(body.includes('Admin security (authenticator)'),'MFA card visible');
  assert(body.includes('Show my QR code'),'clear step-1 button visible');
  assert(w.document.querySelector('#fcAdminMfaCard'),'MFA card present in board');
  // press enroll -> QR + secret appear
  await w.fcAdminMfaEnroll();await tick();
  const img=w.document.querySelector('#fcAdminMfaCard img');
  assert(img,'QR img rendered after pressing the button');
  const src=img.getAttribute('src');
  assert(src.startsWith('data:image/svg+xml;utf8,%3Csvg'),'raw SVG QR is URL-encoded, got: '+src.slice(0,60));
  assert(!src.includes('#'),'no raw # truncating the data URI');
  body=w.document.body.textContent;
  assert(body.includes('JBSWY3DPEHPK3PXP'),'manual secret fallback shown');
  assert(body.includes('Step 2 of 3'),'step guidance shown');
  assert(body.includes('admin@example.com'),'account email label beside QR');
  // error path: inline plain error, not silent
  w.fcAdminMfaCancelEnroll();await tick();
  enrollFails=true;
  await w.fcAdminMfaEnroll();await tick();
  body=w.document.body.textContent;
  assert(body.includes('not enabled for this project'),'enroll error shown inline in the card');
  console.log('admin-mfa-enroll.test.cjs PASS; page errors:',errors.length);
  if(errors.length)console.log(errors.slice(0,5));
})().catch(e=>{console.error(e);process.exit(1)});
