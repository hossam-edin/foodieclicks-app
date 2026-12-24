// Unified button system audit (reviewer 2026-12-24).
// Fails if any action button is taller than 40px, any row icon button
// exceeds 32px, any emoji/text glyph sits inside a button, an icon-only
// button lacks title/aria-label, or a button uses a gradient/heavy shadow.
// Run: NODE_PATH=/tmp/fc-test/node_modules node tests/button-system.test.cjs
const fs=require('fs'),path=require('path');
let firefox;try{({firefox}=require('playwright-core'))}catch(e){console.error('playwright-core not found (set NODE_PATH)');process.exit(2)}
const APP='file://'+path.join(__dirname,'..','index.html');
const VIEWS=['dashboard','profile','menu','qrCode','publicMenu','orders','accounting','employees','stock','dailyPost','ai','profile','plans'];
const VPS=[{w:390,h:844},{w:768,h:1024},{w:1280,h:800}];

const AUDIT=()=>{
 const issues=[];const vw=innerWidth;
 const EMOJI=/[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}️]/u;
 const vis=el=>{const r=el.getBoundingClientRect(),s=getComputedStyle(el);
  return r.width>0&&r.height>0&&s.display!=='none'&&s.visibility!=='hidden'&&+s.opacity>0.05&&(!el.checkVisibility||el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true}))};
 const name=el=>(el.innerText||el.getAttribute('aria-label')||el.className||'').trim().replace(/\s+/g,' ').slice(0,40);
 // action buttons (card accordion headers / bottom taskbar are navigation
 // surfaces, not action buttons, and are excluded by design)
 const els=[...document.querySelectorAll('.btn,.icon-btn,.chip,.lang,.add,.qty button,.theme-toggle,.lang-opt,aside nav button')];
 for(const el of els){
  if(!vis(el))continue;
  const r=el.getBoundingClientRect(),s=getComputedStyle(el);
  if(r.right<0||r.left>vw)continue;
  if(r.height>40.5)issues.push(`height ${Math.round(r.height)}px >40 "${name(el)}" [${el.className}]`);
  const iconOnly=el.classList.contains('icon-only')||el.classList.contains('cat-icon-btn');
  if(iconOnly&&(r.width>32.5||r.height>32.5))issues.push(`icon-btn ${Math.round(r.width)}x${Math.round(r.height)} >32 "${name(el)}"`);
  if(iconOnly){
   if(!el.getAttribute('title'))issues.push(`icon-btn no title [${el.className}]`);
   if(!el.getAttribute('aria-label'))issues.push(`icon-btn no aria-label [${el.className}]`);
   const svg=el.querySelector('svg');
   if(!svg)issues.push(`icon-btn no SVG "${name(el)}"`);
   else{const sr=svg.getBoundingClientRect();if(sr.width>18.5)issues.push(`icon svg ${Math.round(sr.width)}px >18 "${name(el)}"`);
    const want={'Move up':'chevron-up','Move down':'chevron-down','لأعلى':'chevron-up','لأسفل':'chevron-down'}[el.getAttribute('title')];
    if(want&&svg.dataset.lucide!==want)issues.push(`wrong icon ${svg.dataset.lucide} want ${want}`)}
  }
  if(EMOJI.test(el.innerText||''))issues.push(`emoji in button "${name(el)}"`);
  if(EMOJI.test(el.getAttribute('title')||'')||EMOJI.test(el.getAttribute('aria-label')||''))
   issues.push(`emoji in title/aria "${name(el)}"`);
  if(el.classList.contains('key-primary')&&s.backgroundColor==='rgba(0, 0, 0, 0)')issues.push(`primary transparent "${name(el)}"`);
  if(/gradient/.test(s.backgroundImage))issues.push(`gradient button "${name(el)}" [${el.className}]`);
  if(s.boxShadow&&s.boxShadow!=='none')issues.push(`shadow button "${name(el)}" ${s.boxShadow.slice(0,60)}`);
  const types=['key-primary','key-secondary','key-ghost','key-danger'].filter(c=>el.classList.contains(c));
  if((el.classList.contains('btn')||el.classList.contains('icon-btn'))&&types.length!==1)
   issues.push(`button type count ${types.length} "${name(el)}" [${el.className}]`);
 }
 // no emoji inside ANY button on the page
 for(const el of document.querySelectorAll('button')){
  if(!vis(el))continue;
  if(EMOJI.test(el.innerText||''))issues.push(`emoji in any button "${name(el)}" [${el.className}]`);
 }
 return issues;
};

(async()=>{
 const exe=fs.readdirSync(process.env.HOME+'/.cache/ms-playwright').find(d=>d.startsWith('firefox'));
 const browser=await firefox.launch({executablePath:`${process.env.HOME}/.cache/ms-playwright/${exe}/firefox/firefox`});
 const all=[];let checks=0;
 for(const vp of VPS)for(const lang of ['en','ar'])for(const theme of ['light','dark']){
  const ctx=await browser.newContext({viewport:{width:vp.w,height:vp.h}});
  const page=await ctx.newPage();
  page.on('pageerror',e=>all.push(`${vp.w}/${lang}/${theme} pageerror: ${e.message}`));
  await page.goto(APP);await page.waitForTimeout(600);
  await page.evaluate(t=>{document.documentElement.dataset.theme=t;try{localStorage.setItem('foodieclicks-prototype-theme',t)}catch(e){}},theme);
  if(lang==='ar'){await page.evaluate(()=>{const b=document.querySelector('[data-set-lang="ar"]');if(b)b.click()});await page.waitForTimeout(300)}
  checks++;(await page.evaluate(AUDIT)).forEach(i=>all.push(`${vp.w}/${lang}/${theme}/login: ${i}`));
  await page.evaluate(()=>{const b=document.getElementById('authDemoBtn');if(b)b.click()});
  await page.waitForTimeout(700);
  for(const v of VIEWS){
   await page.evaluate(view=>{const s=document.createElement('script');s.textContent=`go(${JSON.stringify(view)})`;document.body.appendChild(s)},v);
   await page.waitForTimeout(350);
   checks++;(await page.evaluate(AUDIT)).forEach(i=>all.push(`${vp.w}/${lang}/${theme}/${v}: ${i}`));
  }
  await ctx.close();
 }
 await browser.close();
 const counts={};for(const i of all){const k=i.replace(/^[^:]+: /,'').replace(/"[^"]*"/,'"…"');counts[k]=(counts[k]||0)+1}
 console.log(`CHECKS: ${checks} screens`);
 for(const[i,c]of Object.entries(counts).slice(0,60))console.log(`ISSUE x${c} ${i}`);
 if(all.length)console.log('EXAMPLES:\n'+all.slice(0,25).join('\n'));
 console.log(`ISSUES: ${all.length} (${Object.keys(counts).length} unique)`);
 process.exitCode=all.length?1:0;
})().catch(e=>{console.error(e);process.exit(2)});
