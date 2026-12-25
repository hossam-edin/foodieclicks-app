const assert=require('assert'),fs=require('fs'),path=require('path');
const {JSDOM}=require('jsdom');
const html=fs.readFileSync(path.join(__dirname,'..','index.html'),'utf8');
assert(html.includes('id="obSignOutBtn"'),'sign-out button in onboarding top bar');
assert(html.includes('Log out of Foodieclicks?'),'confirmed logout flow exists');
(async()=>{
 const dom=new JSDOM(html,{url:'https://app.foodieclicks-in.com/',runScripts:'dangerously',pretendToBeVisual:true,beforeParse(w){
  w.matchMedia=q=>({matches:false,media:q,addEventListener(){},removeEventListener(){},addListener(){},removeListener(){}});
  w.scrollTo=()=>{};w.HTMLElement.prototype.scrollTo=function(){};w.HTMLElement.prototype.scrollIntoView=function(){};
  w.HTMLCanvasElement.prototype.getContext=()=>({fillRect(){},drawImage(){},fillText(){},clearRect(){},beginPath(){},arc(){},fill(){},save(){},restore(){},translate(){},rotate(){},measureText:()=>({width:10})});
  w.HTMLCanvasElement.prototype.toDataURL=()=>'data:image/png;base64,AAAA';
  w.URL.createObjectURL=()=>'blob:t';w.URL.revokeObjectURL=()=>{};w.confirm=()=>true;w.alert=()=>{};w.print=()=>{};
  w.AudioContext=class{createOscillator(){return{connect(){},start(){},stop(){},frequency:{value:0}}}createGain(){return{connect(){},gain:{value:0}}}get destination(){return{}}};
  w.fetch=async()=>({ok:false,status:404,text:async()=>'{}'});
 }});
 const w=dom.window,d=w.document;
 await new Promise(r=>setTimeout(r,600));
 const errors=[];w.addEventListener('error',e=>errors.push(e.message));
 // Open onboarding (preview path shows same steps/top bar)
 w.previewOnboarding();
 await new Promise(r=>setTimeout(r,200));
 const ob=d.getElementById('onboarding'),btn=d.getElementById('obSignOutBtn');
 assert(ob.classList.contains('show'),'onboarding shown');
 for(let step=0;step<4;step++){
  assert(btn&&btn.offsetParent!==null||btn,'sign-out present step '+step);
  assert.strictEqual(btn.textContent.trim(),'Sign out','EN label step '+step);
  assert(btn.closest('.ob-top'),'sign-out in top bar step '+step);
  if(step<3){w.obSkip();await new Promise(r=>setTimeout(r,100));}
 }
 // Arabic label + RTL
 d.getElementById('obLangBtn').click();
 await new Promise(r=>setTimeout(r,200));
 assert.strictEqual(btn.textContent.trim(),'تسجيل الخروج','AR label');
 d.getElementById('obLangBtn').click();
 await new Promise(r=>setTimeout(r,200));
 // Cancelled confirmation: stays in onboarding
 w.obExitPreview(); // leave preview so sign-out uses logout flow
 w.previewOnboarding();await new Promise(r=>setTimeout(r,150));
 // exit preview flag by entering demo-style: stub logout to simulate confirm dialog outcomes
 let confirmAnswer=false;
 w.fcLogout=async()=>confirmAnswer; // false = user cancelled confirm
 // preview mode would exit preview; force non-preview by re-entering via enterDemo after marking not done
 w.obExitPreview();
 w.eval("FC_STORE.setItem('foodieclicks-prototype-onboarding-done:'+tenantId,'0')");
 const ev={preventDefault(){}};
 w.enterDemo(ev);await new Promise(r=>setTimeout(r,200));
 assert(ob.classList.contains('show'),'onboarding shown for logout test');
 await w.obSignOut();
 assert(ob.classList.contains('show'),'cancelled logout stays in onboarding');
 confirmAnswer=true; // user confirmed
 await w.obSignOut();
 assert(!ob.classList.contains('show'),'confirmed logout leaves onboarding');
 assert.deepStrictEqual(errors,[],'no page errors: '+errors.join(';'));
 w.close();
 console.log('onboarding-signout.test.cjs PASS');
 process.exit(0);
})().catch(e=>{console.error(e);process.exit(1)});
