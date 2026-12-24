// Before/after screenshots: node tests/button-screenshots.cjs <outDir>
const fs=require('fs'),path=require('path');
const {firefox}=require('playwright-core');
const out=process.argv[2]; if(!out){console.error('outDir required');process.exit(2)}
fs.mkdirSync(out,{recursive:true});
const APP='file://'+path.join(__dirname,'..','index.html');
const VIEWS=['menu','orders','accounting','employees','stock','profile','publicMenu'];
const VPS=[{n:'mobile',w:390,h:844},{n:'tablet',w:768,h:1024},{n:'desktop',w:1280,h:800}];
(async()=>{
 const exe=fs.readdirSync(process.env.HOME+'/.cache/ms-playwright').find(d=>d.startsWith('firefox'));
 const browser=await firefox.launch({executablePath:`${process.env.HOME}/.cache/ms-playwright/${exe}/firefox/firefox`});
 let n=0;
 for(const vp of VPS)for(const lang of ['en','ar']){
  const ctx=await browser.newContext({viewport:{width:vp.w,height:vp.h}});
  const page=await ctx.newPage();
  await page.goto(APP);await page.waitForTimeout(600);
  if(lang==='ar'){await page.evaluate(()=>{const b=document.querySelector('[data-set-lang="ar"]');if(b)b.click()});await page.waitForTimeout(300)}
  await page.evaluate(()=>{const b=document.getElementById('authDemoBtn');if(b)b.click()});
  await page.waitForTimeout(700);
  for(const v of VIEWS){
   await page.evaluate(view=>{const s=document.createElement('script');s.textContent=`go(${JSON.stringify(view)})`;document.body.appendChild(s)},v);
   await page.waitForTimeout(450);
   // open the first accordion section so its action buttons are visible
   await page.evaluate(()=>{const h=document.querySelector('.ease-acc-head,.dash-acc-head');if(h&&h.getAttribute('aria-expanded')!=='true')h.click()});
   await page.waitForTimeout(650);
   await page.screenshot({path:path.join(out,`${v}-${vp.n}-${lang}.png`)});n++;
  }
  await ctx.close();
 }
 await browser.close();console.log('screenshots:',n,'->',out);
})().catch(e=>{console.error(e);process.exit(2)});
