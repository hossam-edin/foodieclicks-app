// Phone mockup must match the real guest mobile view (Hossam, 2026-12-24):
// cover at true 820x312 ratio (not square-cropped), 76px logo halo
// overlapping the cover, 28px name below it, category chips present,
// 16px body gutters. Run: NODE_PATH=/tmp/fc-test/node_modules node tests/mockup-mobile.test.cjs
const fs=require('fs'),path=require('path');
let firefox;try{({firefox}=require('playwright-core'))}catch(e){console.error('playwright-core not found (set NODE_PATH)');process.exit(2)}
const APP='file://'+path.join(__dirname,'..','index.html');
(async()=>{
 const exe=fs.readdirSync(process.env.HOME+'/.cache/ms-playwright').find(d=>d.startsWith('firefox'));
 const browser=await firefox.launch({executablePath:`${process.env.HOME}/.cache/ms-playwright/${exe}/firefox/firefox`});
 const issues=[];let checks=0;
 for(const vp of [{w:1280,h:900},{w:768,h:1024},{w:390,h:844}])for(const lang of ['en','ar']){
  const ctx=await browser.newContext({viewport:{width:vp.w,height:vp.h}});
  const page=await ctx.newPage();
  page.on('pageerror',e=>issues.push(`${vp.w}/${lang} pageerror: ${e.message}`));
  await page.goto(APP);await page.waitForTimeout(600);
  if(lang==='ar'){await page.evaluate(()=>{const b=document.querySelector('[data-set-lang="ar"]');if(b)b.click()});await page.waitForTimeout(300)}
  await page.evaluate(()=>{const b=document.getElementById('authDemoBtn');if(b)b.click()});
  await page.waitForTimeout(700);
  await page.evaluate(()=>{const s=document.createElement('script');s.textContent=`go('publicMenu')`;document.body.appendChild(s)});
  await page.waitForTimeout(700);
  checks++;
  const m=await page.evaluate(()=>{
   const q=s=>document.querySelector(s);
   const r=s=>{const e=q(s);if(!e)return null;const b=e.getBoundingClientRect();return{w:b.width,h:b.height,top:b.top,bottom:b.bottom}};
   return{hero:r('.phone-hero'),logo:r('.phone .guest-logo-halo'),
    name:q('.phone .guest-identity h3')?parseFloat(getComputedStyle(q('.phone .guest-identity h3')).fontSize):null,
    chips:document.querySelectorAll('.phone .guest-cat .chip').length,
    pad:q('.phone-body')?getComputedStyle(q('.phone-body')).paddingLeft:null,
    titleOverlay:!!q('.phone-title')};
  });
  const tag=`${vp.w}/${lang}`;
  if(!m.hero)issues.push(`${tag} no phone hero`);
  else{const ratio=m.hero.w/m.hero.h,want=820/312;
   if(Math.abs(ratio-want)>0.03)issues.push(`${tag} cover ratio ${ratio.toFixed(2)} != ${want.toFixed(2)} (${Math.round(m.hero.w)}x${Math.round(m.hero.h)})`)}
  if(!m.logo)issues.push(`${tag} no logo halo`);
  else{if(Math.abs(m.logo.w-76)>1)issues.push(`${tag} logo ${Math.round(m.logo.w)}px != 76`);
   if(m.hero&&!(m.logo.top<m.hero.bottom&&m.logo.bottom>m.hero.bottom))issues.push(`${tag} logo does not overlap cover bottom`)}
  if(m.name!==28)issues.push(`${tag} name font ${m.name} != 28`);
  if(m.chips<2)issues.push(`${tag} chips ${m.chips} < 2`);
  if(m.pad!=='16px')issues.push(`${tag} body gutter ${m.pad} != 16px`);
  if(m.titleOverlay)issues.push(`${tag} legacy title overlay still present`);
  // sticky chips panel: solid, sticks to phone top when scrolled (desktop)
  if(vp.w===1280){
   const p=await page.evaluate(async()=>{
    const sc=document.querySelector('.phone-scroll'),wrap=document.querySelector('.phone .guest-cat-wrap');
    if(!sc||!wrap)return null;
    sc.scrollTop=900;await new Promise(r=>setTimeout(r,250));
    const cs=getComputedStyle(wrap);
    return{pos:cs.position,top:cs.top,bg:cs.backgroundColor,
     gap:Math.round(wrap.getBoundingClientRect().top-sc.getBoundingClientRect().top),
     arrow:!!wrap.querySelector('.guest-cat-more')};
   });
   console.log(tag,'panel',JSON.stringify(p));
   if(!p)issues.push(`${tag} no chips wrap`);
   else{
    if(p.pos!=='sticky'||p.top!=='0px')issues.push(`${tag} panel not sticky top0 (${p.pos}/${p.top})`);
    if(!p.bg||p.bg==='transparent'||/rgba\([^)]*,\s*0\)/.test(p.bg))issues.push(`${tag} panel transparent ${p.bg}`);
    if(Math.abs(p.gap)>2)issues.push(`${tag} panel gap above bar ${p.gap}px`);
    if(!p.arrow)issues.push(`${tag} more-arrow missing in mockup`);
   }
  }
  console.log(tag,JSON.stringify(m));
  await ctx.close();
 }
 await browser.close();
 console.log(`CHECKS: ${checks} screens`);
 issues.forEach(i=>console.log('ISSUE',i));
 console.log(`ISSUES: ${issues.length}`);
 process.exitCode=issues.length?1:0;
})().catch(e=>{console.error(e);process.exit(2)});
