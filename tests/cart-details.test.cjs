// Guest cart/checkout keeps photo, name, description, qty, price to final step.
const assert=require('assert');
const {w,T,errors}=require('./harness.cjs');
const item=T.R().items.find(i=>i.img&&i.desc&&i.desc.en&&i.desc.ar);
assert(item,'demo item with photo+desc');
// legacy line without img/desc must fall back to menu item
for(const lang of ['en','ar']){
  T.CARTS[T.tenantId]=[{id:'l1',itemId:item.id,name:{...item.name},qty:2,unitPrice:item.price,options:[],notes:'less spicy'}];
  T.lang=lang; w.openCart();
  const d=w.document.querySelector('#drawerBox');
  const line=d.querySelector('.cart-line');
  assert(line,'cart line '+lang);
  assert(line.querySelector('img')&&line.querySelector('img').getAttribute('src'),'photo '+lang);
  assert(line.textContent.includes(item.name[lang]),'name '+lang);
  assert(line.textContent.includes(item.desc[lang]),'desc '+lang);
  assert(line.textContent.includes('× 2'),'qty '+lang);
  assert(/AED|د\.إ/.test(line.textContent),'price '+lang);
  assert(d.querySelector('#checkoutForm'),'checkout form same drawer '+lang);
  // demo final confirmation keeps details
  const f=new w.FormData(); f.set('type','dine-in'); f.set('table','8'); f.set('customer',''); f.set('phone','');
  T.CARTS[T.tenantId]=[{id:'l2',itemId:item.id,name:{...item.name},desc:{...item.desc},img:item.img,qty:1,unitPrice:item.price,options:[],notes:''}];
  w.submitGuestOrder(f);
  const m=w.document.querySelector('#modalBox');
  assert(m.querySelector('.cart-summary .cart-line img'),'confirmation photo '+lang);
  assert(m.textContent.includes(item.desc[lang]),'confirmation desc '+lang);
}
console.log('cart-details.test.cjs PASS; page errors:',errors.length);
if(errors.length)console.log(errors.slice(0,5));
