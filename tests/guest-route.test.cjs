const assert=require('assert'),fs=require('fs'),path=require('path');
const {JSDOM}=require('jsdom');
const html=fs.readFileSync(path.join(__dirname,'..','index.html'),'utf8');
const menu={settings:{currency:'AED',vat_rate:5,vat_inclusive:true,ordering_enabled:true,table_ordering:true},
 categories:[{id:'c1',name_en:'Mains',name_ar:'الرئيسية',is_active:true,sort_order:0}],
 items:[{id:'22222222-2222-4222-8222-222222222222',category_id:'c1',name_en:'Real grilled fish',name_ar:'سمك',price:55,is_available:true,options:[]}]};
async function run(slug,published,networkFail){
 const calls=[];
 const dom=new JSDOM(html,{url:'https://app.foodieclicks-in.com/?menu='+slug,runScripts:'dangerously',pretendToBeVisual:true,beforeParse(w){
  w.localStorage.setItem('foodieclicks-supabase-session-v1',JSON.stringify({access_token:'stale.invalid.token',refresh_token:'x',expires_at:1,user:{id:'u1',email:'o@e.com'}}));
  w.matchMedia=q=>({matches:false,media:q,addEventListener(){},removeEventListener(){},addListener(){},removeListener(){}});
  w.scrollTo=()=>{};w.HTMLElement.prototype.scrollTo=function(){};w.HTMLElement.prototype.scrollIntoView=function(){};
  w.HTMLCanvasElement.prototype.getContext=()=>({fillRect(){},drawImage(){},fillText(){},clearRect(){},beginPath(){},arc(){},fill(){},save(){},restore(){},translate(){},rotate(){},measureText:()=>({width:10})});
  w.HTMLCanvasElement.prototype.toDataURL=()=>'data:image/png;base64,AAAA';
  w.URL.createObjectURL=()=>'blob:t';w.URL.revokeObjectURL=()=>{};w.confirm=()=>true;w.alert=()=>{};w.print=()=>{};
  w.AudioContext=class{createOscillator(){return{connect(){},start(){},stop(){},frequency:{value:0}}}createGain(){return{connect(){},gain:{value:0}}}get destination(){return{}}};
  w.fetch=async(url,opts={})=>{const u=String(url);calls.push({url:u,headers:opts.headers||{}});
   const json=(d,st=200)=>({ok:st<300,status:st,text:async()=>JSON.stringify(d)});
   if(opts.headers&&opts.headers.Authorization)return json({message:'JWT failed'},401); // stale token breaks authed calls
   if(u.includes('/rpc/get_public_menu')){if(networkFail)throw new Error('network');return json(published?{restaurant:{id:'r1',slug,name:'Test Kitchen',currency:'AED',logo_path:'r1/logo.png',cover_path:'r1/cover.jpg'},menu}:null);}
   if(u.includes('/rpc/place_guest_order'))return json({order_number:9,total:55});
   return json({message:'not mocked '+u},404);};
 }});
 const w=dom.window;
 await new Promise(r=>setTimeout(r,600));
 return{w,calls};
}
(async()=>{
 let {w,calls}=await run('test-kitchen',true);
 assert.strictEqual(w.document.getElementById('login').style.display,'none','login hidden guest');
 assert.strictEqual(w.document.getElementById('app').style.display,'block','app shown');
 const gc=w.document.querySelector('#content');
 assert(gc.textContent.includes('Real grilled fish'),'guest menu direct, no sign-in');
 assert(!gc.querySelector('.phone-slot,.phone'),'no phone frame in guest menu');
 assert(!gc.textContent.includes('?menu='),'no ?menu= bar in guest menu');
 assert(gc.querySelector('.guest-clean'),'clean full-screen guest menu');
 const glogo=gc.querySelector('.guest-logo-halo img');assert(glogo&&glogo.src.includes('restaurant-public/r1/logo.png'),'guest profile logo shown in halo');
 const gcover=gc.querySelector('.guest-cover');assert(gcover&&gcover.getAttribute('width')==='820'&&gcover.getAttribute('height')==='312','cover 820x312');
 assert(html.includes('aspect-ratio:820/312'),'cover aspect css');
 assert(!html.includes('height:min(42vh,360px)'),'no tall cropped cover');
 assert(html.includes('.guest-clean .guest-cat{background:transparent'),'no white All card');
 assert(html.includes('.guest-clean .cartbar{position:fixed;left:16px;right:16px;margin:0 auto'),'guest cart centered safe margins');
 assert(calls.some(c=>c.url.includes('get_public_menu')),'public rpc called');
 assert(!calls.some(c=>c.headers.Authorization),'no stale Authorization sent');
 // cart + order
 const form=new w.FormData();form.set('type','dine-in');form.set('table','4');
 // seed cart via exposed globals if available else direct submit guard
 w.eval("CARTS.guest=[{id:'l1',itemId:'22222222-2222-4222-8222-222222222222',qty:1,options:[],notes:''}]");
 await w.submitGuestOrder(form);
 assert(calls.some(c=>c.url.includes('place_guest_order')&&!c.headers.Authorization),'guest order anon');
 w.close();
 ({w,calls}=await run('unpublished-place',false));
 assert.strictEqual(w.document.getElementById('login').style.display,'none','unpublished: never sign-in');
 const uc=w.document.querySelector('#content');
 assert(uc.textContent.includes('not available yet'),'unpublished EN message');
 assert(uc.textContent.includes('غير متاحة بعد'),'unpublished AR message');
 assert(!/sign in|تسجيل الدخول/i.test(uc.textContent),'no login button/text unpublished');
 w.close();
 ({w,calls}=await run('test-kitchen',true,true));
 assert.strictEqual(w.document.getElementById('login').style.display,'none','network: never sign-in');
 const nc=w.document.querySelector('#content');
 assert(nc.textContent.includes('Connection problem')&&nc.textContent.includes('مشكلة في الاتصال'),'bilingual network message');
 assert([...nc.querySelectorAll('button')].some(b=>/Retry/.test(b.textContent)),'retry button');
 w.close();
 console.log('guest-route.test.cjs PASS');
 process.exit(0);
})().catch(e=>{console.error(e);process.exit(1)});
