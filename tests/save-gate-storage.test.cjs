const assert=require('assert');
const {w,T,errors}=require('./harness.cjs');
const calls=[];let failMenu=false;
const today=new Date().toISOString().slice(0,10);
let menuState={settings:{currency:'AED',vat_rate:5,vat_inclusive:true,
  service_rate:0,ordering_enabled:true,table_ordering:true,
  pickup_pay_first:false,whatsapp:null},
 categories:[{id:'cat-1',name_en:'Mains',name_ar:'رئيسي',is_active:true,image_url:null}],
 items:[{id:'item-1',category_id:'cat-1',name_en:'Chicken',name_ar:'دجاج',
  desc_en:'',desc_ar:'',recipe_en:'',recipe_ar:'',price:40,image_url:null,
  is_available:true,is_featured:true,allergens:[],spice_level:0,
  prep_minutes:15,sort_order:0,options:[],recipe_ingredients:[]}]};
const emptyOps={permissions:{},inventory:{stockCategories:[],suppliers:[],
 stock:[],purchases:[],movements:[]},accounting:{sources:[],records:[],
 trash:[],closings:{},lockedThrough:'',foodCostMethod:'recipe',
 inventorySnapshots:{},acctCategories:{},summary:null}};
const ws={profile:{nameEn:'Test Kitchen',nameAr:'مطبخ',slug:'test-kitchen',
 tagline:{en:'',ar:''},description:{en:'',ar:''},phone:'',whatsapp:'',
 email:'',address:{en:'',ar:''},city:{en:'',ar:''},logoPath:null,
 coverPath:null,publicVisible:true,opening:'11:00',closing:'23:00',
 openDays:{en:'',ar:''},timezone:'Asia/Dubai',currency:'AED',language:'en'},
 subscription:{planId:'growth',cycle:'monthly'},billingHistory:[],
 dailyPost:{itemId:null,headline:'item',caption:{en:'',ar:''},image:'',
 date:today,published:false},posts:[],
 ai:{used:0,limit:1000,settings:{},messages:[]},prompts:[],art:[],
 settings:{branding:{},cms:[],portfolio:[],docs:[],supportRequests:[]},
 members:[],audit:[]};
w.fetch=async(url,opts={})=>{
 const u=String(url);let body=null;
 try{body=opts.body&&typeof opts.body==='string'?JSON.parse(opts.body):null}catch(e){}
 calls.push({url:u,method:opts.method||'GET',body,
  bodyLen:opts.body?String(opts.body.length||''):''});
 const json=(data,status=200)=>({ok:status<300,status,
  text:async()=>JSON.stringify(data),json:async()=>data});
 if(u.includes('/auth/v1/token'))return json({access_token:'tok',
  refresh_token:'ref',expires_at:Math.floor(Date.now()/1000)+3600,
  user:{id:'u1',email:'owner@example.com'}});
 if(u.includes('/rpc/get_my_context'))return json({user_id:'u1',
  is_platform_admin:false,profile:{id:'u1'},memberships:[{membership_id:'m1',
  role:'owner',grants:[],restaurant:{id:'r1',slug:'test-kitchen',
  name:'Test Kitchen',name_ar:'مطبخ',currency:'AED'}}]});
 if(u.includes('/rpc/get_menu_orders'))
  return json({is_published:true,menu:JSON.parse(JSON.stringify(menuState)),orders:[]});
 if(u.includes('/rpc/sync_menu')){
  if(failMenu)return json({message:'server down'},500);
  const p=body.p_payload;
  menuState={settings:p.settings,
   categories:p.categories.map(c=>({id:c.id,name_en:c.name_en,
    name_ar:c.name_ar,is_active:c.is_active,image_url:c.image_url})),
   items:p.items.map(i=>({id:i.id,category_id:i.category_id,
    name_en:i.name_en,name_ar:i.name_ar,desc_en:i.desc_en,desc_ar:i.desc_ar,
    recipe_en:i.recipe_en,recipe_ar:i.recipe_ar,price:i.price,
    image_url:i.image_url,is_available:i.is_available,
    is_featured:i.is_featured,allergens:i.allergens,
    spice_level:i.spice_level,prep_minutes:i.prep_minutes,
    sort_order:i.sort_order,options:[],recipe_ingredients:[]}))};
  return json(JSON.parse(JSON.stringify(menuState)));}
 if(u.includes('/rpc/get_inventory_accounting'))
  return json(JSON.parse(JSON.stringify(emptyOps)));
 if(u.includes('/rpc/get_hr'))return json({employees:[],permissions:{}});
 if(u.includes('/rpc/get_workspace'))return json(JSON.parse(JSON.stringify(ws)));
 if(u.includes('/storage/v1/object/'))return json({Key:'ok'});
 if(u.includes('/rpc/'))return json({saved:true});
 return json({message:'not mocked '+u},404);
};
const tick=ms=>new Promise(r=>setTimeout(r,ms||30));
(async()=>{
 await tick(100);
 w.fcAuthMode('signin');
 w.document.querySelector('#authEmail').value='owner@example.com';
 w.document.querySelector('#authPassword').value='long-password-123';
 await w.fcAuthSubmit();await tick(2600);
 assert(w.FC_MENU_ORDERS.realLoaded,'menu loaded');
 // Large dish photo (>2M chars, previously silently dropped by menuPayload)
 const big='data:image/jpeg;base64,'+'A'.repeat(2100000);
 T.R().items[0].img=big;
 // jsdom cannot decode the fake image: shrink falls back to clear error in
 // real browsers; here stub shrink to the resized result a browser returns.
 const realShrink=w.FC_SHRINK_IMAGE;
 w.FC_SHRINK_IMAGE=async()=> 'data:image/jpeg;base64,'+'B'.repeat(4000);
 await w.FC_SAVE.syncAll();
 w.FC_SHRINK_IMAGE=realShrink;
 const ups=calls.filter(c=>c.url.includes('/storage/v1/object/restaurant-public/r1/menu/'));
 assert.strictEqual(ups.length,1,'large photo uploaded to Storage');
 const sync=calls.filter(c=>c.url.endsWith('/rpc/sync_menu')).pop();
 const sent=sync.body.p_payload.items[0].image_url;
 assert(sent&&sent.startsWith('r1/menu/item-'),'DB stores path only: '+sent);
 assert(sent.length<200,'path is short, no data URL in DB');
 assert(T.R().items[0].img.includes('/restaurant-public/'+sent),
  'state shows public URL after save');
 // Reload from server: photo survives.
 await w.FC_MENU_ORDERS.loadReal(w.FC_AUTH.membership);await tick(100);
 assert(T.R().items[0].img.includes(sent),'photo survives reload');
 // Save gate: server failure keeps the form open with a clear error.
 failMenu=true;T.go('menu');T.categoryForm('cat-1');await tick(50);
 const form=w.document.querySelector('#catForm');
 assert(form,'category form open');
 form.querySelector('[name="en"]').value='Mains Edited';
 form.dispatchEvent(new w.Event('submit',{bubbles:true,cancelable:true}));
 await tick(400);
 assert(w.document.querySelector('#modalWrap').classList.contains('show'),
  'form stays open on server failure');
 assert(w.document.querySelector('#catForm .fc-save-error'),
  'clear error shown inside form');
 // Retry succeeds: Saved + close.
 failMenu=false;
 w.document.querySelector('#catForm').dispatchEvent(
  new w.Event('submit',{bubbles:true,cancelable:true}));
 await tick(600);
 assert(!w.document.querySelector('#modalWrap').classList.contains('show'),
  'form closes after server confirms');
 assert.strictEqual(menuState.categories[0].name_en,'Mains Edited',
  'edit reached server');
 console.log('save-gate-storage.test.cjs PASS',calls.length,'calls; errors:',errors.length);
 process.exit(errors.length?1:0);
})().catch(e=>{console.error(e);process.exit(1)});
