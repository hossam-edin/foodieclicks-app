// Night mode covers the whole app (Hossam, 2026-12-24): with night mode
// on, guest menu / public menu / phone mockup render the chosen menu
// theme's dark variant (never a white island); mockup category header
// stays pinned while scrolling inside the phone.
// Run: NODE_PATH=/tmp/fc-test/node_modules node tests/night-mode.test.cjs
const fs=require('fs'),path=require('path');
let firefox;try{({firefox}=require('playwright-core'))}catch(e){console.error('playwright-core not found (set NODE_PATH)');process.exit(2)}
const APP='file://'+path.join(__dirname,'..','index.html');
const lum=c=>{const m=c.match(/\d+(\.\d+)?/g).map(Number);const f=v=>{v/=255;return v<=.03928?v/12.92:Math.pow((v+.055)/1.055,2.4)};return .2126*f(m[0])+.7152*f(m[1])+.0722*f(m[2])};
(async()=>{
 const exe=fs.readdirSync(process.env.HOME+'/.cache/ms-playwright').find(d=>d.startsWith('firefox'));
 const browser=await firefox.launch({executablePath:`${process.env.HOME}/.cache/ms-playwright/${exe}/firefox/firefox`});
 const issues=[];let checks=0;
 for(const vp of [{w:1280,h:900},{w:390,h:844}])for(const lang of ['en','ar'])for(const mode of ['dark','light']){
  const ctx=await browser.newContext({viewport:{width:vp.w,height:vp.h}});
  const page=await ctx.newPage();
  page.on('pageerror',e=>issues.push(`${vp.w}/${lang}/${mode} pageerror: ${e.message}`));
  await page.goto(APP);await page.waitForTimeout(500);
  await page.evaluate(m=>{localStorage.setItem('foodieclicks-prototype-theme',m);document.documentElement.dataset.theme=m},mode);
  if(lang==='ar'){await page.evaluate(()=>{const b=document.querySelector('[data-set-lang="ar"]');if(b)b.click()});await page.waitForTimeout(250)}
  await page.evaluate(()=>{const b=document.getElementById('authDemoBtn');if(b)b.click()});
  await page.waitForTimeout(700);
  await page.evaluate(()=>{const s=document.createElement('script');s.textContent=`go('publicMenu')`;document.body.appendChild(s)});
  await page.waitForTimeout(700);
  checks++;
  const m=await page.evaluate(()=>{
   const cs=s=>{const e=document.querySelector(s);if(!e)return null;const c=getComputedStyle(e);return{bg:c.backgroundColor,color:c.color}};
   const cat=document.querySelector('.phone .guest-cat');
   return{article:cs('.public-layout>article.fc-menu-theme'),phone:cs('.phone-screen'),
    phoneThemed:!!document.querySelector('.phone-screen.fc-menu-theme'),
    chip:cs('.phone .guest-cat .chip:not(.active)'),dish:cs('.phone .mini-dish h4'),
    catPos:cat?getComputedStyle(cat).position:null,catTop:cat?getComputedStyle(cat).top:null};
  });
  const tag=`${vp.w}/${lang}/${mode}`;
  if(!m.phoneThemed)issues.push(`${tag} mockup screen not menu-themed`);
  if(mode==='dark'){
   for(const k of ['article','phone'])if(!m[k]||lum(m[k].bg)>.08)issues.push(`${tag} ${k} bg not night: ${m[k]&&m[k].bg}`);
   // night ground is app navy, never black (Hossam, 2026-12-24): blue
   // channel clearly above red and not crushed to near-black, and the
   // guest preview panel matches the phone mockup exactly.
   const rgb=c=>c.match(/\d+/g).map(Number);
   for(const k of ['article','phone']){const[r,g,b]=rgb(m[k].bg);if(b-r<8||Math.max(r,g,b)<40)issues.push(`${tag} ${k} bg black/grey not app navy: ${m[k].bg}`)}
   if(m.article.bg!==m.phone.bg)issues.push(`${tag} preview/mockup bg mismatch: ${m.article.bg} vs ${m.phone.bg}`);
   if(m.chip&&lum(m.chip.bg)>.15)issues.push(`${tag} chip bg not night: ${m.chip.bg}`);
   if(m.chip&&lum(m.chip.color)<.4)issues.push(`${tag} chip text not light: ${m.chip.color}`);
   if(m.dish&&lum(m.dish.color)<.4)issues.push(`${tag} dish text not light: ${m.dish.color}`);
  }else{
   for(const k of ['article','phone'])if(!m[k]||lum(m[k].bg)<.5)issues.push(`${tag} ${k} bg not light theme: ${m[k]&&m[k].bg}`);
  }
  if(m.catPos!=='sticky')issues.push(`${tag} mockup cats not sticky: ${m.catPos}`);
  console.log(tag,JSON.stringify(m));
  // sticky actually pins while scrolling inside the phone (desktop scroll area)
  if(vp.w>760){
   const pin=await page.evaluate(async()=>{
    const sc=document.querySelector('.phone-scroll'),cat=document.querySelector('.phone .guest-cat');
    if(!sc||!cat)return null;
    const before=cat.getBoundingClientRect().top,scTop=sc.getBoundingClientRect().top;
    sc.scrollTop=600;await new Promise(r=>setTimeout(r,250));
    return{before,after:cat.getBoundingClientRect().top,scTop,scrollTop:sc.scrollTop};
   });
   console.log(tag,'pin',JSON.stringify(pin));
   if(!pin||pin.scrollTop<100)issues.push(`${tag} phone did not scroll`);
   else if(Math.abs(pin.after-pin.scTop)>2)issues.push(`${tag} cats not pinned at phone top: after=${pin.after} scTop=${pin.scTop}`);
  }
  await ctx.close();
 }
 await browser.close();
 console.log(`CHECKS: ${checks} screens`);
 issues.forEach(i=>console.log('ISSUE',i));
 console.log(`ISSUES: ${issues.length}`);
 process.exitCode=issues.length?1:0;
})();
