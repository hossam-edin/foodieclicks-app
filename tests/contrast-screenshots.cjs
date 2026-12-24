// Contrast before/after screenshots: node tests/contrast-screenshots.cjs <outDir>
const fs=require('fs'),path=require('path');
const {firefox}=require('playwright-core');
const out=process.argv[2];if(!out){console.error('outDir required');process.exit(2)}
fs.mkdirSync(out,{recursive:true});
const APP='file://'+path.join(__dirname,'..','index.html');
const VIEWS=['menu','orders','publicMenu'];
const VPS=[{n:'mobile',w:390,h:844},{n:'desktop',w:1280,h:800}];
(async()=>{
 const exe=fs.readdirSync(process.env.HOME+'/.cache/ms-playwright').find(d=>d.startsWith('firefox'));
 const browser=await firefox.launch({executablePath:`${process.env.HOME}/.cache/ms-playwright/${exe}/firefox/firefox`});
 let n=0;
 for(const vp of VPS)for(const lang of ['en','ar'])for(const theme of ['light','dark']){
  const ctx=await browser.newContext({viewport:{width:vp.w,height:vp.h}});
  const page=await ctx.newPage();
  await page.goto(APP);await page.waitForTimeout(600);
  await page.addStyleTag({content:'*{animation:none!important;transition:none!important}'});
  await page.evaluate(t=>{document.documentElement.dataset.theme=t;try{localStorage.setItem('foodieclicks-prototype-theme',t)}catch(e){}},theme);
  if(lang==='ar'){await page.evaluate(()=>{const b=document.querySelector('[data-set-lang="ar"]');if(b)b.click()});await page.waitForTimeout(300)}
  await page.screenshot({path:path.join(out,`login-${vp.n}-${lang}-${theme}.png`)});n++;
  await page.evaluate(()=>{const b=document.getElementById('authDemoBtn');if(b)b.click()});
  await page.waitForTimeout(700);
  for(const v of VIEWS){
   await page.evaluate(view=>{const s=document.createElement('script');s.textContent=`go(${JSON.stringify(view)})`;document.body.appendChild(s)},v);
   await page.waitForTimeout(450);
   await page.evaluate(()=>{const h=document.querySelector('.ease-acc-head,.dash-acc-head');if(h&&h.getAttribute('aria-expanded')!=='true')h.click()});
   await page.waitForTimeout(400);
   await page.screenshot({path:path.join(out,`${v}-${vp.n}-${lang}-${theme}.png`)});n++;
  }
  await ctx.close();
 }
 await browser.close();console.log('screenshots:',n,'->',out);
})().catch(e=>{console.error(e);process.exit(2)});
