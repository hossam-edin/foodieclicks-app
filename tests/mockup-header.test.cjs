// Mockup header (Hossam, 2026-12-24): profile photo reflects in the
// phone mockup, category strip is a solid sticky header inside the
// phone (dishes slide under a plain bar), and chips swipe sideways.
// Run: NODE_PATH=/tmp/fc-test/node_modules node tests/mockup-header.test.cjs
const fs=require('fs'),path=require('path');
let firefox;try{({firefox}=require('playwright-core'))}catch(e){console.error('playwright-core not found (set NODE_PATH)');process.exit(2)}
const APP='file://'+path.join(__dirname,'..','index.html');
(async()=>{
 const exe=fs.readdirSync(process.env.HOME+'/.cache/ms-playwright').find(d=>d.startsWith('firefox'));
 const browser=await firefox.launch({executablePath:`${process.env.HOME}/.cache/ms-playwright/${exe}/firefox/firefox`});
 const issues=[];
 for(const vp of [{w:1280,h:900},{w:390,h:844}])for(const lang of ['en','ar']){
  const ctx=await browser.newContext({viewport:{width:vp.w,height:vp.h},hasTouch:vp.w<500,isMobile:vp.w<500});
  const page=await ctx.newPage();
  page.on('pageerror',e=>issues.push(`${vp.w}/${lang} pageerror: ${e.message}`));
  await page.goto(APP);await page.waitForTimeout(600);
  if(lang==='ar'){await page.evaluate(()=>{const b=document.querySelector('[data-set-lang="ar"]');if(b)b.click()});await page.waitForTimeout(300)}
  await page.evaluate(()=>{const b=document.getElementById('authDemoBtn');if(b)b.click()});
  await page.waitForTimeout(700);
  // set a profile photo + cover, then open public menu: mockup must reflect both
  await page.evaluate(()=>{const s=document.createElement('script');
   s.textContent=`N().profile.logo='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';N().profile.cover=N().profile.logo;for(let i=0;i<4;i++)R().categories.push({id:'extra'+i,name:{en:'Barbecue & Grill '+i,ar:'مشويات '+i},active:true,sort:90+i});go('publicMenu')`;
   document.body.appendChild(s)});
  await page.waitForTimeout(700);
  const m=await page.evaluate(async()=>{
   const q=s=>document.querySelector(s);
   const logo=q('.phone .guest-logo-inner img');
   const cover=q('.phone-hero img');
   const bar=q('.phone .guest-cat');
   const out={logoSrc:logo?logo.getAttribute('src').slice(0,22):null,
    coverSrc:cover?cover.getAttribute('src').slice(0,22):null,
    barOverflow:bar?bar.scrollWidth-bar.clientWidth:null,
    touch:bar?getComputedStyle(bar).touchAction:null,
    contentTouch:getComputedStyle(document.querySelector('.content')).touchAction};
   if(bar){bar.scrollLeft=(document.dir==='rtl'?-120:120);out.scrolled=Math.abs(bar.scrollLeft);
    const bg=getComputedStyle(bar).backgroundColor;out.bg=bg;
    out.sticky=getComputedStyle(bar).position;}
   // scroll inside phone (desktop) / page (mobile): header must pin solid
   const sc=q('.phone-scroll');
   if(sc&&sc.scrollHeight>sc.clientHeight+50){sc.scrollTop=600;await new Promise(r=>setTimeout(r,250));
    out.pinGap=Math.round(bar.getBoundingClientRect().top-q('.phone-screen').getBoundingClientRect().top);}
   return out;
  });
  const tag=`${vp.w}/${lang}`;
  console.log(tag,JSON.stringify(m));
  if(m.logoSrc!=='data:image/png;base64,')issues.push(`${tag} profile photo not in mockup (${m.logoSrc})`);
  if(m.coverSrc!=='data:image/png;base64,')issues.push(`${tag} profile cover not in mockup (${m.coverSrc})`);
  if(!(m.barOverflow>0))issues.push(`${tag} category strip does not overflow (${m.barOverflow})`);
  if(!(m.scrolled>0))issues.push(`${tag} category strip does not scroll sideways`);
  if(!/pan-x/.test(m.touch||''))issues.push(`${tag} strip touch-action ${m.touch}`);
  if(!/pan-x/.test(m.contentTouch||''))issues.push(`${tag} content touch-action ${m.contentTouch} blocks swipe`);
  if(m.sticky!=='sticky')issues.push(`${tag} strip position ${m.sticky}`);
  if(!m.bg||/rgba\(0, 0, 0, 0\)|transparent/.test(m.bg))issues.push(`${tag} strip background transparent ${m.bg}`);
  if(m.pinGap!==undefined&&Math.abs(m.pinGap)>2)issues.push(`${tag} header pin gap ${m.pinGap}px`);
  await ctx.close();
 }
 await browser.close();
 issues.forEach(i=>console.log('ISSUE',i));
 console.log(`ISSUES: ${issues.length}`);
 process.exitCode=issues.length?1:0;
})().catch(e=>{console.error(e);process.exit(2)});
