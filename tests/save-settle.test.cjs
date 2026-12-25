// Save must settle gently (Hossam, 2026-12-25): same-view re-render after
// Save must NOT replay the rise animation (opacity 0 + 18px jump = flicker).
// Expect fc-settle fade (opacity >= .9, no transform), scroll preserved,
// toast shows. Run: NODE_PATH=/tmp/fc-test/node_modules node tests/save-settle.test.cjs
const fs=require('fs'),path=require('path');
let firefox;try{({firefox}=require('playwright-core'))}catch(e){console.error('playwright-core not found (set NODE_PATH)');process.exit(2)}
const APP='file://'+path.join(__dirname,'..','index.html');
(async()=>{
 const exe=fs.readdirSync(process.env.HOME+'/.cache/ms-playwright').find(d=>d.startsWith('firefox'));
 const browser=await firefox.launch({executablePath:`${process.env.HOME}/.cache/ms-playwright/${exe}/firefox/firefox`});
 const issues=[];
 for(const lang of ['en','ar']){
  const ctx=await browser.newContext({viewport:{width:1280,height:900}});
  const page=await ctx.newPage();
  page.on('pageerror',e=>issues.push(`${lang} pageerror: ${e.message}`));
  await page.goto(APP);await page.waitForTimeout(600);
  if(lang==='ar'){await page.evaluate(()=>{const b=document.querySelector('[data-set-lang="ar"]');if(b)b.click()});await page.waitForTimeout(300)}
  await page.evaluate(()=>{const b=document.getElementById('authDemoBtn');if(b)b.click()});
  await page.waitForTimeout(700);
  for(const view of ['menu','profile','dashboard']){
   await page.evaluate(v=>{const s=document.createElement('script');s.textContent=`go('${v}')`;document.body.appendChild(s)},view);
   await page.waitForTimeout(650);
   const m=await page.evaluate(async()=>{
    const main=document.querySelector('.shell>main');main.scrollTop=300;
    const before=main.scrollTop;
    const s=document.createElement('script');s.textContent=`render();toast('Saved ✓')`;document.body.appendChild(s);
    const sec=document.querySelector('#content section.view');
    const cs=getComputedStyle(sec);
    const samples=[];
    for(let i=0;i<5;i++){samples.push({o:+getComputedStyle(sec).opacity,t:getComputedStyle(sec).transform});await new Promise(r=>setTimeout(r,90))}
    return{cls:sec.className,anim:cs.animationName,before,after:main.scrollTop,
     minOpacity:Math.min(...samples.map(x=>x.o)),
     transforms:[...new Set(samples.map(x=>x.t))],
     toast:document.querySelector('#toast').classList.contains('show')};
   });
   console.log(lang,view,JSON.stringify(m));
   if(!m.cls.includes('fc-settle'))issues.push(`${lang}/${view} no fc-settle (${m.cls})`);
   if(m.anim==='rise')issues.push(`${lang}/${view} rise replayed on save`);
   if(m.minOpacity<0.9)issues.push(`${lang}/${view} opacity dipped ${m.minOpacity}`);
   if(m.transforms.some(t=>t!=='none'))issues.push(`${lang}/${view} transform jump ${m.transforms}`);
   if(Math.abs(m.after-m.before)>2)issues.push(`${lang}/${view} scroll moved ${m.before}->${m.after}`);
   if(!m.toast)issues.push(`${lang}/${view} toast not shown`);
  }
  await ctx.close();
 }
 await browser.close();
 issues.forEach(i=>console.log('ISSUE',i));
 console.log(`ISSUES: ${issues.length}`);
 process.exitCode=issues.length?1:0;
})().catch(e=>{console.error(e);process.exit(2)});
