const assert=require('assert');
const {w,T,errors}=require('./harness.cjs');
const calls=[];
const CAT='11111111-1111-4111-8111-111111111111';
const ITEM='22222222-2222-4222-8222-222222222222';
const OPT='33333333-3333-4333-8333-333333333333';
const ORDER='44444444-4444-4444-8444-444444444444';
const menu={settings:{currency:'AED',vat_rate:5,vat_inclusive:true,service_rate:0,
  ordering_enabled:true,table_ordering:true,pickup_pay_first:false,whatsapp:'+971500000000'},
 categories:[{id:CAT,name_en:'Mains',name_ar:'الرئيسية',image_url:null,is_active:true,sort_order:0}],
 items:[{id:ITEM,category_id:CAT,name_en:'Real grilled fish',name_ar:'سمك مشوي حقيقي',
  desc_en:'From the server',desc_ar:'من الخادم',recipe_en:'',recipe_ar:'',price:55,
  image_url:null,is_available:true,is_featured:true,allergens:[],spice_level:0,
  prep_minutes:20,sort_order:0,
  options:[{id:OPT,name_en:'Extra sauce',name_ar:'صلصة إضافية',price_delta:3,sort_order:0}]}]};
let orders=[{id:ORDER,order_number:7,status:'pending',payment_status:'unpaid',
 payment_method:'cash',order_type:'dine_in',table_number:4,customer_name:'Guest',
 customer_phone:'',currency:'AED',subtotal:58,vat_amount:2.76,service_amount:0,total:58,
 cancel_reason:null,cancel_note:null,placed_at:new Date().toISOString(),
 lines:[{id:'l1',menu_item_id:ITEM,name_en:'Real grilled fish',name_ar:'سمك مشوي حقيقي',
  qty:1,unit_price:55,options:[{name_en:'Extra sauce',name_ar:'صلصة إضافية',price:3}],
  notes:'',line_total:58}]}];
w.fetch=async(url,opts={})=>{
  const u=String(url),body=opts.body?JSON.parse(opts.body):null;
  calls.push({url:u,method:opts.method||'GET',body});
  const json=(data,status=200)=>({ok:status<300,status,text:async()=>JSON.stringify(data)});
  if(u.includes('/auth/v1/user'))return json({id:'u1',email:'owner@example.com'});
  if(u.includes('/auth/v1/token'))return json({access_token:'tok',refresh_token:'ref',
    expires_at:Math.floor(Date.now()/1000)+3600,user:{id:'u1',email:'owner@example.com'}});
  if(u.includes('/rpc/get_my_context'))return json({user_id:'u1',is_platform_admin:false,
    profile:{id:'u1'},memberships:[{membership_id:'m1',role:'owner',grants:[],
    restaurant:{id:'r1',slug:'test-kitchen',name:'Test Kitchen',name_ar:'مطبخ الاختبار',currency:'AED'}}]});
  if(u.includes('/rpc/get_menu_orders'))return json({is_published:true,menu,orders});
  if(u.includes('/rpc/sync_menu'))return json(menu);
  if(u.includes('/rpc/get_public_menu'))return json({
    restaurant:{id:'r1',slug:'test-kitchen',name:'Test Kitchen',name_ar:'مطبخ الاختبار',
      currency:'AED',phone:'+971 50 000 0000',whatsapp:'+971 50 000 0000',
      logo_path:null,cover_path:null},menu});
  if(u.includes('/rpc/place_guest_order'))return json({id:ORDER,order_number:8,
    status:'pending',subtotal:58,vat_amount:2.76,service_amount:0,total:58,currency:'AED'});
  if(u.includes('/rest/v1/orders?id=eq.'))return json(null,204);
  if(u.includes('/rest/v1/restaurants?id=eq.'))return json(null,204);
  if(u.includes('/auth/v1/logout'))return json({});
  return json({message:'not mocked: '+u},404);
};
const tick=ms=>new Promise(r=>setTimeout(r,ms||30));
(async()=>{
  await tick(100); // let auth init settle before signing in
  // Real sign-in -> server menu/orders replace the sample workspace.
  w.fcAuthMode('signin');
  w.document.querySelector('#authEmail').value='owner@example.com';
  w.document.querySelector('#authPassword').value='long-password-123';
  await w.fcAuthSubmit();
  await tick(2600); // phase-2 boot poll loads the workspace
  assert(calls.some(c=>c.url.includes('/rpc/get_menu_orders')),'workspace loaded');
  assert.strictEqual(w.FC_MENU_ORDERS.realLoaded,true,'real menu/orders loaded');
  assert.strictEqual(T.R().items[0].name.en,'Real grilled fish','real dish in UI data');
  assert.strictEqual(T.R().orders[0].id,'7','real order number shown');
  assert.strictEqual(T.R().orders[0]._uuid,ORDER,'order uuid kept for PATCH');
  T.go('menu');await tick();
  assert(w.document.querySelector('#content').textContent.includes('Real grilled fish'),
    'menu view renders server dish');
  assert(w.document.querySelector('#content').textContent.includes('published'),
    'publish state card shown');
  assert.strictEqual(w.menuLink(),'https://app.foodieclicks-in.com/?menu=test-kitchen',
    'QR link uses guest route');

  // Menu edit -> debounced sync_menu with the edited payload.
  T.R().items[0].price=60;
  w.saveTenant();
  await tick(1000);
  const sync=calls.find(c=>c.url.includes('/rpc/sync_menu'));
  assert(sync,'menu sync called');
  assert.strictEqual(sync.body.p_payload.items[0].price,60,'edited price synced');
  assert.strictEqual(sync.body.p_payload.items[0].options[0].price_delta,3,'option delta synced');

  // Order action -> column PATCH, no demo accounting.
  T.go('orders');await tick();
  await w.setOrderState('7','preparing');
  const patch=calls.find(c=>c.url.includes('/rest/v1/orders?id=eq.'+ORDER));
  assert(patch&&patch.method==='PATCH','order PATCH sent');
  assert.strictEqual(patch.body.status,'preparing','status patched');
  await w.togglePayment('7',true);
  assert(calls.some(c=>c.body&&c.body.payment_status==='paid'),'payment patched');

  // Guest QR menu + server-priced order.
  await w.FC_MENU_ORDERS.loadGuest('test-kitchen');
  await tick();
  assert.strictEqual(w.FC_MENU_ORDERS.guestMode,true,'guest mode');
  assert(w.document.querySelector('#content').textContent.includes('Real grilled fish'),
    'guest sees published menu');
  T.CARTS.guest=[{id:'line1',itemId:ITEM,name:{en:'Real grilled fish',ar:'سمك مشوي حقيقي'},
    qty:1,unitPrice:1,options:[{name:{en:'Extra sauce',ar:'صلصة إضافية'},price:999}],notes:''}];
  const form=new w.FormData();
  form.set('type','dine-in');form.set('table','4');form.set('customer','Guest');form.set('phone','');
  await w.submitGuestOrder(form);await tick();
  const placed=calls.find(c=>c.url.includes('/rpc/place_guest_order'));
  assert(placed,'guest order RPC called');
  assert.strictEqual(placed.body.p_slug,'test-kitchen','slug sent');
  assert.strictEqual(placed.body.p_lines[0].item_id,ITEM,'item id sent, no client price');
  assert(!JSON.stringify(placed.body).includes('999'),'tampered client price not sent');
  assert(placed.body.p_idempotency_key,'idempotency key sent');
  assert(w.document.querySelector('#modalBox').textContent.includes('#8'),
    'confirmation shows server order number');
  const wa=w.document.querySelector('#modalBox a[href^="https://wa.me/"]');
  assert(wa,'WhatsApp handoff button shown');
  assert(wa.href.startsWith('https://wa.me/971500000000?text='),
    'WhatsApp link uses profile number, digits only');
  assert(decodeURIComponent(wa.href).includes('order #8'),
    'WhatsApp message carries order number');
  assert(decodeURIComponent(wa.href).includes('Real grilled fish'),
    'WhatsApp message carries dishes');

  // Owner alert: a new pending order appears on refresh, any view.
  orders=[{...orders[0],id:'55555555-5555-4555-8555-555555555555',order_number:9},...orders];
  T.go('publicMenu');await tick();
  await w.FC_MENU_ORDERS.refreshOrders();await tick();
  assert(w.document.querySelector('#toast').textContent.includes('#9'),
    'new-order toast alerts owner off the orders view');
  assert(w.document.title.includes('(2)'),'title badge counts pending orders');

  console.log('menu-orders.test.cjs PASS',calls.length,'calls; page errors:',errors.length);
  if(errors.length)console.log(errors.slice(0,5));
  process.exit(0);
})().catch(e=>{console.error(e);process.exit(1)});
