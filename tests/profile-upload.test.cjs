const assert=require('assert');
const {w,T,errors}=require('./harness.cjs');
const calls=[];
const today=new Date().toISOString().slice(0,10);
const hrPayload={employees:[{
 id:'emp-1',name:'Sara Test',initials:'ST',role:'Cashier',department:'FOH',
 location:'Main',phone:'+971500000001',phone2:'',email:'',nationality:'',
 dob:'',address:'',emergency:'',joining:today,noticeDays:30,
 expectedLeaving:'',contractStart:today,contractEnd:'',salary:5000,
 salaryDay:1,status:'active',leaveEntitlement:30,leaveTaken:0,
 passportNo:'••••67',passportExpiry:'2028-01-01',idExpiry:'',photo:'',
 entitlements:{salaryDue:5000,salaryPaid:0,advancesTaken:300,
  advancesRepaid:0,advancesOutstanding:300,deductions:100,bonuses:200,
  balance:4800},
 documents:[{id:'doc-1',type:'passport',name:'passport.pdf',
  expiry:'2028-01-01',storagePath:'r1/emp-1/doc-1-passport.pdf',size:10}],
 notes:[{id:'note-1',type:'note',date:today,text:'Hello'}]}],
 permissions:{hr:true,salaryDetails:true,identityDetails:true,role:'owner'},
 documentAlertCount:3,entitlementsTotalOwed:4800};
const wsPayload={
 permissions:{role:'owner',plan:'growth',features:{menu:true,orders:true,
  accounting:true,hr:true,stock:true,dailyPost:true,ai:true,admin:false}},
 profile:{nameEn:'Test Kitchen',nameAr:'مطبخ الاختبار',slug:'test-kitchen',
  tagline:{en:'Fresh',ar:'طازج'},description:{en:'',ar:''},
  phone:'+971500000002',whatsapp:'+971500000002',email:'',
  address:{en:'Corniche',ar:''},city:{en:'RAK',ar:''},
  logoPath:'r1/logo.png',coverPath:'r1/cover.jpg',publicVisible:true,
  opening:'11:00',closing:'23:30',openDays:{en:'Mon–Sun',ar:'كل يوم'},
  timezone:'Asia/Dubai',currency:'AED',language:'en',notifications:true},
 subscription:{planId:'growth',cycle:'monthly',status:'active',
  renewal:'2027-01-22',cancelAtPeriodEnd:false},
 billingHistory:[{id:'ev1',date:today,
  title:{en:'growth plan — monthly (no payment taken)',ar:'growth'},
  amount:0,status:'recorded'}],
 dailyPost:{itemId:'item-uuid-1',headline:'popular',
  caption:{en:'Favourite',ar:'المفضل'},image:'',date:today,published:true},
 posts:[],ai:{used:6,limit:1000,settings:{assistantEnabled:true,
  imageStudioEnabled:true,monthlyLimit:1000},messages:[]},
 prompts:[],art:[],settings:{branding:{brandName:'Test Kitchen'},cms:[],
  portfolio:[],docs:[],supportRequests:[]},
 members:[{id:'m1',userId:'u1',name:'Owner',email:'owner@example.com',
  role:'owner',grants:[],status:'approved'}],audit:[]};
const opsPayload={permissions:{inventory:true,accounting:true,
 supplierCosts:true,salaryDetails:true,role:'owner'},
 inventory:{canSupplierCosts:true,stockCategories:[],suppliers:[],
  stock:[{id:'stk-1',name:'Chicken',unit:'kg',qty:10,threshold:2,cost:20,
   categoryId:'',category:'Food',supplierId:'',archived:false}],
  purchases:[],movements:[]},
 accounting:{sources:[],records:[],trash:[],closings:{},lockedThrough:'',
  foodCostMethod:'recipe',inventorySnapshots:{},acctCategories:{},
  summary:null}};
w.fetch=async(url,opts={})=>{
 const u=String(url),body=opts.body&&typeof opts.body==='string'?
   JSON.parse(opts.body):null;
 calls.push({url:u,method:opts.method||'GET',body,headers:opts.headers||{}});
 const json=(data,status=200)=>({ok:status<300,status,
   text:async()=>JSON.stringify(data),json:async()=>data});
 if(u.includes('/auth/v1/token')){
   if(u.includes('grant_type=refresh_token'))
     return json({access_token:'tok-2',refresh_token:'ref-2',expires_in:3600,
       user:{id:'u1',email:'owner@example.com'}});
   return json({access_token:'tok-1',refresh_token:'ref-1',expires_in:3600,
     user:{id:'u1',email:'owner@example.com'}});}
 if(u.includes('/rpc/get_my_context'))return json({user_id:'u1',
   is_platform_admin:false,profile:{id:'u1'},
   memberships:[{membership_id:'m1',role:'owner',grants:[],
   restaurant:{id:'r1',slug:'test-kitchen',name:'Test Kitchen',
     name_ar:'مطبخ الاختبار',currency:'AED'}}]});
 if(u.includes('/rpc/get_menu_orders'))return json({is_published:true,
   menu:{settings:{currency:'AED',vat_rate:5,vat_inclusive:true,
     service_rate:0,ordering_enabled:true,table_ordering:true,
     pickup_pay_first:false,whatsapp:null},
    categories:[{id:'cat-1',name_en:'Mains',name_ar:'رئيسي',is_active:true}],
    items:[{id:'item-uuid-1',category_id:'cat-1',name_en:'Grilled Chicken',
     name_ar:'دجاج مشوي',desc_en:'',desc_ar:'',recipe_en:'',recipe_ar:'',
     price:40,image_url:'',is_available:true,is_featured:true,allergens:[],
     spice_level:0,prep_minutes:15,sort_order:0,options:[],
     recipe_ingredients:[{stockId:'stk-1',qty:0.25}]}]},
   orders:[]});
 if(u.includes('/rpc/get_inventory_accounting'))
   return json(JSON.parse(JSON.stringify(opsPayload)));
 if(u.includes('/rpc/get_hr'))
   return json(JSON.parse(JSON.stringify(hrPayload)));
 if(u.includes('/rpc/get_workspace'))
   return json(JSON.parse(JSON.stringify(wsPayload)));
 if(u.includes('/rpc/reveal_employee_identity'))
   return json({passportNo:'P1234567',idNumber:''});
 if(u.includes('/storage/v1/object/sign/'))
   return json({signedURL:'/object/sign/employee-documents/x?token=t'});
 if(u.includes('/storage/v1/object/'))return json({Key:'ok'});
 if(u.includes('/rpc/upsert_employee')&&!u.includes('document')&&!u.includes('note')){
   Object.assign(hrPayload.employees[0],body.p_payload);return json({saved:true})}
 if(u.includes('/rpc/upsert_employee_note')){
   hrPayload.employees[0].notes.unshift(body.p_payload);return json({saved:true})}
 if(u.includes('/rpc/upsert_employee_document')){
   hrPayload.employees[0].documents.push({...body.p_payload,
     storagePath:body.p_payload.storagePath});return json({saved:true})}
 if(u.includes('/rpc/save_profile')){
   Object.assign(wsPayload.profile,body.p_payload);
   wsPayload.profile.logoPath=body.p_payload.logoPath;
   wsPayload.profile.coverPath=body.p_payload.coverPath;
   return json({saved:true})}
 if(u.includes('/rpc/set_subscription')){
   wsPayload.subscription.planId=body.p_payload.planId;return json({saved:true})}
 if(u.includes('/rpc/save_daily_post')){
   wsPayload.dailyPost=body.p_payload.dailyPost;return json({saved:true})}
 if(u.includes('/rpc/record_ai_usage')){
   wsPayload.ai.used+=body.p_units;return json({used:wsPayload.ai.used,limit:1000})}
 if(u.includes('/rpc/'))return json({saved:true});
 return json({message:'not mocked: '+u},404);
};
const tick=ms=>new Promise(r=>setTimeout(r,ms||30));
const rpcCalls=name=>calls.filter(c=>c.url.endsWith('/rpc/'+name));
(async()=>{
 await tick(100);
 w.fcAuthMode('signin');
 w.document.querySelector('#authEmail').value='owner@example.com';
 w.document.querySelector('#authPassword').value='long-password-123';
 await w.fcAuthSubmit();
 await tick(2600);
 assert.strictEqual(w.FC_WORKSPACE.loaded,true,'workspace loaded');
 await tick(500);
 assert(!w.document.documentElement.classList.contains('fc-booting'),
   'boot gate lifted once, dashboard shown stable');
 assert(T.N().profile.logo.includes('r1/logo.png'),'existing logo loaded');
 assert(T.N().profile.cover.includes('r1/cover.jpg'),'existing cover loaded');
 // Session access token expires while the page stays open (owner
 // reviewing for over an hour), then he replaces logo+cover+details.
 w.FC_AUTH.session.expires_at=Math.floor(Date.now()/1000)-10;
 calls.length=0;
 T.N().profile.logo='data:image/png;base64,iVBORw0KGgo=';
 T.N().profile.cover='data:image/jpeg;base64,/9j/4AAQ';
 // Drive the real Profile edit form: open Step 3, change phone, Save.
 T.go('profile');
 w.profileToggleStep('details');
 assert(w.document.querySelector('[data-profile-step="details"]').classList.contains('open'),
   'details edit step open before save');
 w.document.querySelector('#profileForm [name="phone"]').value='+971500000777';
 w.document.querySelector('#profileForm [name="nameEn"]').value='Updated Kitchen';
 w.document.querySelector('#profileForm').dispatchEvent(
   new w.Event('submit',{bubbles:true,cancelable:true}));
 // Reviewer fix: form stays open with Saving until server replies,
 // then Saved shows and the edit page closes back to Profile view.
 assert.strictEqual(w.document.querySelectorAll('.profile-steps .ease-acc.open').length,1,
   'profile form stays open while saving');
 await tick(1200);
 assert.strictEqual(T.view,'profile','returns to Profile view after save');
 assert.strictEqual(w.document.querySelectorAll('.profile-steps .ease-acc.open').length,0,
   'all profile edit steps closed after Saved');
 assert(w.document.body.textContent.includes('Saved'),
   'Saved confirmation visible after save');
 assert(w.document.body.textContent.includes('Updated Kitchen'),
   'new name visible immediately on Profile after save');
 await w.FC_WORKSPACE.syncNow();
 assert.strictEqual(w.document.querySelectorAll('.profile-steps .ease-acc.open').length,0,
   'profile edit steps stay closed after server sync');
 const ups=calls.filter(c=>c.url.includes('/storage/v1/object/restaurant-public/'));
 assert.strictEqual(ups.length,2,'logo+cover uploaded: '+ups.map(c=>c.url));
 ups.forEach(c=>assert.strictEqual(c.headers.Authorization,'Bearer tok-2',
   'upload used refreshed token: '+c.headers.Authorization));
 assert(/\/r1\/logo-\d+\.png$/.test(ups[0].url),'unique logo path '+ups[0].url);
 assert(/\/r1\/cover-\d+\.jpg$/.test(ups[1].url),'unique cover path '+ups[1].url);
 const sp=rpcCalls('save_profile');
 assert.strictEqual(sp.length,1,'profile saved once');
 assert(/r1\/logo-\d+\.png/.test(sp[0].body.p_payload.logoPath),'logoPath saved');
 assert(/r1\/cover-\d+\.jpg/.test(sp[0].body.p_payload.coverPath),'coverPath saved');
 assert.strictEqual(sp[0].body.p_payload.phone,'+971500000777','details saved');
 // syncNow reloads from server: photos survive refresh.
 assert(T.N().profile.logo.includes(sp[0].body.p_payload.logoPath),
   'logo survives reload: '+T.N().profile.logo);
 assert(T.N().profile.cover.includes(sp[0].body.p_payload.coverPath),
   'cover survives reload: '+T.N().profile.cover);
 assert.strictEqual(sp[0].body.p_payload.nameEn,'Updated Kitchen','name saved to backend');
 // Dashboard header must show saved name + server cover/logo (public URLs).
 T.go('dashboard'); await tick(100);
 const dash=w.document.body.innerHTML;
 assert(dash.includes('Updated Kitchen'),'dashboard shows updated name');
 assert(dash.includes(sp[0].body.p_payload.coverPath),'dashboard cover uses saved server photo');
 assert(dash.includes(sp[0].body.p_payload.logoPath),'dashboard logo uses saved server photo');
 console.log('profile-upload.test.cjs PASS',calls.length,'calls; errors:',errors.length);
 process.exit(errors.length?1:0);
})().catch(e=>{console.error(e);process.exit(1)});
