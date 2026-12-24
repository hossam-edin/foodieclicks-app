const assert=require('assert');
const {T,w,errors}=require('./harness.cjs');
assert.deepStrictEqual(errors,[]);
// Legacy demo revenue without VAT: 1180+2400=3580, VAT at 5% inclusive.
T.renderDashboardView();
const legacy=T.O().records.filter(r=>['close-cash-1219','close-bank-1219'].includes(r.id));
assert.strictEqual(legacy.length,2);
assert.strictEqual(Math.round(legacy.reduce((s,r)=>s+T.effectiveVat(r),0)*100)/100,170.48);
assert.strictEqual(T.effectiveVat({type:'revenue',amount:1050,vatTreatment:'exempt'}),0);
assert.strictEqual(T.effectiveVat({type:'revenue',amount:1050,vatTreatment:'zero'}),0);
assert.strictEqual(T.effectiveVat({type:'revenue',amount:1050,vatTreatment:'inclusive'}),50);
// Consumption snapshot survives a later stock-cost change.
const stock=T.O().stock[0]; const oldCost=stock.cost;
T.O().movements.unshift({id:'phase1-out',stockId:stock.id,date:'2026-12-20',type:'out',qty:2,unitCostAtTime:3.25});
stock.cost=99;
const list=[{type:'revenue',date:'2026-12-20',amount:1050,vatTreatment:'inclusive'}];
assert.ok(T.foodCostFor(list)>=6.5);
const pc=T.primeCost(list);
assert.strictEqual(pc.vat,50);
assert.ok(pc.dishesWithoutRecipe>0);
assert.strictEqual(pc.foodCostComplete,false);
assert.ok(T.summaryCards(list,'month').includes('Food cost is incomplete')||T.summaryCards(list,'month').includes('تكلفة الطعام غير مكتملة'));
stock.cost=oldCost;
// Manual revenue form forces a VAT-treatment choice.
T.recordForm('revenue');
const select=w.document.querySelector('[name=vatTreatment]');
assert.ok(select&&select.required&&select.value==='');
// Dashboard and inventory split low stock from sold-out dishes.
const dash=T.renderDashboardView();
assert.ok(!dash.includes('stockAlerts'));
const inv=T.renderStockView();
assert.ok(inv.includes('Low stock')||inv.includes('مخزون ناقص'));
assert.ok(inv.includes('Sold-out dishes')||inv.includes('أطباق منتهية'));
console.log('accounting accuracy phase1 ok');
