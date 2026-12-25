// Approved plan split (2026-12-25): E-Menu menu+QR only; Menu +orders,
// Daily Post, free photo session; Growth +accounting/inventory/HR (no AI,
// no admin); Pro +AI, advanced admin/billing, dedicated account manager.
// Cards show ONLY included features, distinct EN/AR descriptions, and the
// owner can only REQUEST a plan/cycle/cancel change (no self-activation).
const assert=require('assert');
const fs=require('fs');const path=require('path');
const {w,T,errors}=require('./harness.cjs');
const html=fs.readFileSync(path.join(__dirname,'..','index.html'),'utf8');
const tick=()=>new Promise(r=>setTimeout(r,80));
const byId=id=>T.PLANS.find(p=>p.id===id);
(async()=>{
  // feature matrix (JSON compare: PLANS objects live in the jsdom realm)
  const eqF=(id,exp,msg)=>assert.strictEqual(
    JSON.stringify(byId(id).features),JSON.stringify(exp),msg||id);
  eqF('emenu',{menu:true,orders:false,accounting:false,hr:false,stock:false,dailyPost:false,ai:false,admin:false});
  eqF('menu',{menu:true,orders:true,accounting:false,hr:false,stock:false,dailyPost:true,ai:false,admin:false});
  eqF('growth',{menu:true,orders:true,accounting:true,hr:true,stock:true,dailyPost:true,ai:false,admin:false},
    'Growth has NO AI and NO admin');
  eqF('pro',{menu:true,orders:true,accounting:true,hr:true,stock:true,dailyPost:true,ai:true,admin:true});

  // distinct descriptions + included lists, EN and AR
  for(const lang of ['en','ar']){
    assert.strictEqual(new Set(T.PLANS.map(p=>p.copy[lang])).size,4,lang+' descriptions distinct');
    assert.strictEqual(new Set(T.PLANS.map(p=>p.includes[lang].join('|'))).size,4,lang+' includes distinct');
    T.PLANS.forEach(p=>assert(p.includes[lang].length>=3,p.id+' '+lang+' includes listed'));
  }
  assert(byId('menu').includes.en.join(' ').includes('photo session'),'Menu card mentions free photo session');
  assert(byId('menu').includes.ar.join(' ').includes('جلسة تصوير مجانية'),'Menu AR card mentions photo session');
  assert(byId('pro').includes.en.join(' ').includes('account manager'),'Pro card mentions account manager');
  assert(byId('pro').includes.ar.join(' ').includes('مدير حساب مخصص'),'Pro AR card mentions account manager');
  assert(byId('emenu').copy.ar.includes('رمز QR'),'E-Menu AR uses رمز QR');

  // planAllows gating incl. orders (no always-open exception) and AI Pro-only
  T.tenantId='crispy';
  const gate=(plan,view)=>{T.NEXT.crispy.subscription.planId=plan;return T.planAllows(view)};
  assert.strictEqual(gate('emenu','orders'),false,'E-Menu: Live Orders locked');
  assert.strictEqual(gate('emenu','dailyPost'),false);
  assert.strictEqual(gate('emenu','qrCode'),true,'E-Menu: QR open');
  assert.strictEqual(gate('menu','orders'),true);
  assert.strictEqual(gate('menu','accounting'),false);
  assert.strictEqual(gate('menu','stock'),false);
  assert.strictEqual(gate('menu','employees'),false);
  assert.strictEqual(gate('growth','accounting'),true);
  assert.strictEqual(gate('growth','stock'),true);
  assert.strictEqual(gate('growth','employees'),true);
  assert.strictEqual(gate('growth','ai'),false,'Growth: AI locked (Pro only)');
  assert.strictEqual(gate('pro','ai'),true);

  // cards: green check included list, then muted excluded list under a
  // subtle "Upgrade to unlock" heading. No cross, no dash rows, no red.
  for(const lang of ['en','ar']){
    T.lang=lang;T.NEXT.crispy.subscription.planId='emenu';
    const out=T.renderPlansView();
    const cards=out.split('plan-card').slice(1);
    assert.strictEqual(cards.length,4,lang+' four plan cards');
    cards.forEach((c,i)=>{
      assert(c.includes('plan-includes')&&c.includes('plan-check'),'card '+i+' green check included list');
      assert(!c.includes('✕'),'card '+i+' '+lang+' has no cross mark');
      assert(!c.includes('<li>—'),'card '+i+' '+lang+' has no dash feature rows');
    });
    const inc=cards.map(c=>(c.match(/plan-includes[\s\S]*?<\/ul>/)||[''])[0]);
    const exc=cards.map(c=>(c.match(/plan-excluded[\s\S]*?<\/ul>/)||[''])[0]);
    assert(!/Stock|Accounting|Daily Post|AI tools|Employees/.test(inc[0]),'E-Menu included list has none of the locked features');
    if(lang==='en')assert(/Orders/.test(exc[0])&&/Daily Post/.test(exc[0])&&/Accounting/.test(exc[0])&&/AI tools/.test(exc[0]),'E-Menu excluded list names locked features muted');
    if(lang==='en')assert(!/Orders/.test(exc[1])&&/Accounting/.test(exc[1]),'Menu excluded: accounting onward, not orders');
    if(lang==='en')assert(/AI tools/.test(exc[2])&&/Advanced admin/.test(exc[2])&&!/Accounting/.test(exc[2]),'Growth excluded: AI + admin only');
    assert.strictEqual(exc[3],'','Pro has no excluded section');
    assert(cards[3].includes('plan-all-included'),'Pro shows everything included');
    assert(out.includes(lang==='ar'?'الترقية تفتح':'Upgrade to unlock'),'subtle upgrade heading '+lang);
    assert(!out.includes('class="matrix"'),'no full feature matrix with dashes');
    assert(out.includes(lang==='ar'?'طلب هذه الباقة':'Request this plan'),'request-only button label '+lang);
  }
  assert(html.includes('.plan-check{color:#1e7d46'),'green check (light)');
  assert(html.includes('html[data-theme="dark"] .plan-check{color:#3ecf7a}'),'green check readable in dark');
  assert(html.includes('.plan-card ul.plan-excluded-list{margin:6px 0 10px;color:var(--mut)}'),'excluded muted, readable contrast both themes');
  T.lang='en';

  // request-only: no self-activation paths in the shipped app
  assert(!html.includes('onchange="setCycle'),'no cycle self-switch');
  assert(!html.includes('function setCycle'),'setCycle removed');
  assert(!html.includes('call("set_subscription"'),'app never calls set_subscription');
  assert(html.includes('rpc("request_plan_change"'),'app records requests via request_plan_change');

  // sending a request does not change plan/cycle/cancel state (demo path)
  T.NEXT.crispy.subscription={planId:'emenu',cycle:'monthly',status:'active',renewal:'2027-01-20',cancelAtPeriodEnd:false};
  T.confirmPlan('pro');await tick();
  assert.strictEqual(T.NEXT.crispy.subscription.planId,'emenu','plan unchanged after request');
  assert.strictEqual(T.NEXT.crispy.subscription.cycle,'monthly','cycle unchanged after request');
  await T.sendPlanRequest('cancel','emenu','monthly');await tick();
  assert.strictEqual(T.NEXT.crispy.subscription.cancelAtPeriodEnd,false,'cancel is request-only');

  // billing logic: cycle read-only, request-switch CTA, no reset, no fake card
  assert(!html.includes('planCycleRequest'),'no cycle dropdown');
  assert(!html.includes('planRequestCycle'),'no cycle dropdown in plan modal');
  assert(!html.includes('resetNext'),'Reset sections removed');
  assert(!html.includes('cardForm'),'fake add-card removed');
  assert(html.includes('requestSwitchYearly')&&html.includes('requestSwitchMonthly'),'request switch CTA');
  assert(html.includes('mailto:support@foodieclicks-in.com?subject='),'prefilled mailto CTA');
  assert(html.includes('planRequestDone'),'stored-request confirmation with email CTA');
  T.setPlansTab('billing');const bill=T.renderPlansView();
  assert(bill.includes('mailto:support@foodieclicks-in.com'),'billing email CTA');
  assert(!bill.includes('Add card'),'billing has no dead add-card button');
  T.setPlansTab('plans');
  console.log('plan-split.test.cjs PASS; page errors:',errors.length);
  if(errors.length)console.log(errors.slice(0,5));
})().catch(e=>{console.error(e);process.exit(1)});
