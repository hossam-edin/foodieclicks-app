// Optional authenticator for regular restaurant users: card in Profile,
// enroll QR + secret, verify turns on, disable needs current code,
// wrong code keeps it on. Login gate already covered separately.
const assert=require('assert');
const {w,T,errors}=require('./harness.cjs');
const b64=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt=aal=>`${b64({alg:'none'})}.${b64({sub:'u1',email:'owner@example.com',aal,exp:4102444800})}.sig`;
let factors=[];
const calls=[];
w.fetch=async(url,opts={})=>{
  const u=String(url),method=opts.method||'GET';
  calls.push(method+' '+u);
  const json=(data,status=200)=>({ok:status<300,status,text:async()=>JSON.stringify(data)});
  if(u.includes('/auth/v1/token'))return json({access_token:jwt('aal1'),refresh_token:'r',user:{id:'u1',email:'owner@example.com'}});
  if(u.includes('/rpc/get_my_context'))return json({user_id:'u1',is_platform_admin:false,profile:{id:'u1'},
    memberships:[{membership_id:'m1',role:'owner',grants:[],restaurant:{id:'r1',slug:'test-kitchen',name:'Test Kitchen',name_ar:'مطبخ الاختبار',currency:'AED'}}]});
  if(u.includes('/auth/v1/user'))return json({id:'u1',email:'owner@example.com',factors});
  if(/\/auth\/v1\/factors$/.test(u)&&method==='POST'){
    const svg='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#ffffff"/></svg>';
    factors=[{id:'factor-1',factor_type:'totp',status:'unverified'}];
    return json({id:'factor-1',type:'totp',totp:{qr_code:svg /* GoTrue HTTP returns RAW svg, no data: prefix */,secret:'JBSWY3DPEHPK3PXP'}});
  }
  if(u.includes('/challenge'))return json({id:'ch-1'});
  if(u.includes('/verify')){
    const code=JSON.parse(opts.body).code;
    if(code!=='123456')return json({msg:'Invalid TOTP code'},422);
    factors=factors.map(f=>({...f,status:'verified'}));
    return json({access_token:jwt('aal2'),refresh_token:'r2',user:{id:'u1',email:'owner@example.com'}});
  }
  if(/\/auth\/v1\/factors\/factor-1$/.test(u)&&method==='DELETE'){factors=[];return json({});}
  return json({},200);
};
const tick=()=>new Promise(r=>setTimeout(r,80));
(async()=>{
  w.fcAuthMode('signin');
  w.document.querySelector('#authEmail').value='owner@example.com';
  w.document.querySelector('#authPassword').value='long-password-123';
  await w.fcAuthSubmit();await tick();await tick();await tick();
  T.view='profile';T.render();await tick();await tick();
  let body=w.document.body.textContent;
  assert(body.includes('Account security (authenticator)'),'security card in Profile');
  assert(body.includes('Authenticator off'),'status off shown');
  assert(body.includes('Show my QR code'),'enable button shown');
  // enroll -> QR + secret + lost-phone warning
  await w.fcUserMfaEnroll();await tick();
  const img=w.document.querySelector('#fcUserMfaCard img');
  assert(img&&img.getAttribute('src').startsWith('data:image/svg+xml;utf8,%3Csvg'),'QR rendered encoded');
  body=w.document.body.textContent;
  assert(body.includes('JBSWY3DPEHPK3PXP'),'manual secret shown');
  assert(body.includes('lose them'),'lost-phone warning shown');
  // wrong code: stays enrolling, error inline
  w.document.querySelector('#fcUserMfaCode').value='000000';
  await w.fcUserMfaVerifyEnroll();await tick();
  body=w.document.body.textContent;
  assert(body.includes('not correct'),'wrong code error inline');
  assert(!w.document.querySelector('#fcUserMfaCard .pill.green'),'not on after wrong code');
  // correct code: on
  w.document.querySelector('#fcUserMfaCode').value='123456';
  await w.fcUserMfaVerifyEnroll();await tick();await tick();
  body=w.document.body.textContent;
  assert(w.document.querySelector('#fcUserMfaCard .pill.green'),'on after correct code');
  assert(w.localStorage.getItem('fc-mfa-verified:u1')==='1','device remembers MFA for offline gate');
  // disable with wrong code: stays on
  w.fcUserMfaStartDisable();await tick();
  w.document.querySelector('#fcUserMfaDisableCode').value='000000';
  await w.fcUserMfaDisable();await tick();
  body=w.document.body.textContent;
  assert(body.includes('not correct'),'disable wrong code error');
  assert.strictEqual(factors.length,1,'factor still exists after wrong disable code');
  // disable with correct code: off, flag cleared
  w.document.querySelector('#fcUserMfaDisableCode').value='123456';
  await w.fcUserMfaDisable();await tick();await tick();
  body=w.document.body.textContent;
  assert(body.includes('Authenticator off'),'off after correct disable code');
  assert.strictEqual(factors.length,0,'factor deleted');
  assert(!w.localStorage.getItem('fc-mfa-verified:u1'),'remembered flag cleared');
  // Arabic labels
  T.lang='ar';T.render();await tick();
  body=w.document.body.textContent;
  assert(body.includes('حماية الحساب'),'Arabic card title');
  assert(body.includes('المصادقة غير مفعّلة'),'Arabic off status');
  console.log('user-mfa-option.test.cjs PASS; page errors:',errors.length);
  if(errors.length)console.log(errors.slice(0,5));
  assert.strictEqual(errors.length,0,'no page errors');
})().catch(e=>{console.error(e);process.exit(1)});
