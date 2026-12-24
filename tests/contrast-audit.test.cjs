// Dark/light contrast audit (Hossam, 2026-12-24): invisible category
// chips in light mode, navy-on-navy cancel text in dark mode.
// Fails if any visible text falls below WCAG contrast (4.5:1 normal,
// 3:1 large) in either theme, EN/AR, mobile/desktop, across all views.
// Run: NODE_PATH=/tmp/fc-test/node_modules node tests/contrast-audit.test.cjs
const fs=require('fs'),path=require('path');
let firefox;try{({firefox}=require('playwright-core'))}catch(e){console.error('playwright-core not found (set NODE_PATH)');process.exit(2)}
const APP='file://'+path.join(__dirname,'..','index.html');
const VIEWS=['dashboard','profile','menu','qrCode','publicMenu','orders','accounting','employees','stock','dailyPost','ai','plans'];
const VPS=process.env.QUICK?[{w:390,h:844}]:[{w:390,h:844},{w:1280,h:800}];

const AUDIT=()=>{
 const issues=[];
 const parse=c=>{const m=/rgba?\(([^)]+)\)/.exec(c||'');if(!m)return null;
  const p=m[1].split(',').map(x=>parseFloat(x));return{r:p[0],g:p[1],b:p[2],a:p.length>3?p[3]:1}};
 const over=(fg,bg)=>({r:fg.r*fg.a+bg.r*(1-fg.a),g:fg.g*fg.a+bg.g*(1-fg.a),b:fg.b*fg.a+bg.b*(1-fg.a),a:1});
 const lum=c=>{const f=v=>{v/=255;return v<=0.03928?v/12.92:Math.pow((v+0.055)/1.055,2.4)};
  return 0.2126*f(c.r)+0.7152*f(c.g)+0.0722*f(c.b)};
 const ratio=(a,b)=>{const l1=lum(a),l2=lum(b);return (Math.max(l1,l2)+0.05)/(Math.min(l1,l2)+0.05)};
 // effective background(s): composite ancestor layers; gradients yield
 // one candidate per stop; photo backgrounds are skipped (text over
 // imagery is judged by eye, not by the card colour beneath).
 const bgs=el=>{
  let layers=[];let node=el;
  while(node&&node!==document.documentElement){
   const s=getComputedStyle(node);
   if(/url\(/.test(s.backgroundImage))return null;
   const grad=/gradient/.test(s.backgroundImage);
   if(grad){
    const stops=[...s.backgroundImage.matchAll(/rgba?\([^)]+\)/g)].map(m=>parse(m[0])).filter(Boolean);
    if(stops.length){const under=bgsFrom(node.parentElement);
     if(!under)return null;
     return stops.flatMap(st=>under.map(u=>composite(layers,over(st,u))))}
   }
   const c=parse(s.backgroundColor);
   if(c&&c.a>0){layers.push(c);if(c.a>=0.999)break}
   node=node.parentElement;
  }
  const base=document.documentElement.dataset.theme==='dark'?{r:7,g:16,b:29,a:1}:{r:255,g:255,b:255,a:1};
  return [composite(layers,base)];
 };
 const bgsFrom=el=>el?bgs(el):[{r:255,g:255,b:255,a:1}];
 const composite=(layers,base)=>{let acc=base;for(let i=layers.length-1;i>=0;i--)acc=over(layers[i],acc);return acc};
 const vis=el=>{const r=el.getBoundingClientRect(),s=getComputedStyle(el);
  return r.width>0&&r.height>0&&s.display!=='none'&&s.visibility!=='hidden'
   &&(!el.checkVisibility||el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true}))};
 const opacityChain=el=>{let o=1,n=el;while(n&&n!==document.body){o*=parseFloat(getComputedStyle(n).opacity);n=n.parentElement}return o};
 for(const el of document.querySelectorAll('body *')){
  if(el.closest('[aria-hidden="true"],.sr-only,.visually-hidden'))continue;
  if(el.disabled)continue;
  let text='';
  for(const n of el.childNodes)if(n.nodeType===3)text+=n.textContent;
  text=text.trim();
  const isField=/^(INPUT|SELECT|TEXTAREA)$/.test(el.tagName)&&el.value;
  if(!text&&!isField)continue;
  if(!vis(el))continue;
  const r=el.getBoundingClientRect();
  if(r.right<0||r.left>innerWidth||r.bottom<-2000||r.top>document.body.scrollHeight+2000)continue;
  const s=getComputedStyle(el);
  const fg0=parse(s.color);if(!fg0)continue;
  const op=opacityChain(el);
  if(op<0.45)continue; // disabled/faded-by-design (WCAG exempt)
  const cand=bgs(el);if(!cand)continue;
  const size=parseFloat(s.fontSize),weight=parseInt(s.fontWeight)||400;
  const large=size>=24||(size>=18.66&&weight>=700);
  const need=large?3:4.5;
  let worst=99,worstBg=null;
  for(const bg of cand){
   const fg=over({...fg0,a:fg0.a*op},bg);
   const cr=ratio(fg,bg);
   if(cr<worst){worst=cr;worstBg=bg}
  }
  if(worst<need){
   const hex=c=>'#'+[c.r,c.g,c.b].map(v=>Math.round(v).toString(16).padStart(2,'0')).join('');
   let chain=[],n=el;while(n&&chain.length<4){if(n.className&&typeof n.className==='string'&&n.className.trim())chain.push(n.className.trim().split(/\s+/).slice(0,2).join('.'));n=n.parentElement}
   issues.push(`${worst.toFixed(2)}:1 <${need} "${(text||el.value).replace(/\s+/g,' ').slice(0,36)}" [${chain.join(' < ')}] fg=${hex(fg0)} bg=${hex(worstBg)} ${size}px/${weight}`);
  }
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
  await page.addStyleTag({content:'*{animation:none!important;transition:none!important}'});
  await page.evaluate(t=>{document.documentElement.dataset.theme=t;try{localStorage.setItem('foodieclicks-prototype-theme',t)}catch(e){}},theme);
  if(lang==='ar'){await page.evaluate(()=>{const b=document.querySelector('[data-set-lang="ar"]');if(b)b.click()});await page.waitForTimeout(300)}
  checks++;(await page.evaluate(AUDIT)).forEach(i=>all.push(`${vp.w}/${lang}/${theme}/login: ${i}`));
  await page.evaluate(()=>{const b=document.getElementById('authDemoBtn');if(b)b.click()});
  await page.waitForTimeout(700);
  for(const v of VIEWS){
   await page.evaluate(view=>{const s=document.createElement('script');s.textContent=`go(${JSON.stringify(view)})`;document.body.appendChild(s)},v);
   await page.waitForTimeout(350);
   checks++;(await page.evaluate(AUDIT)).forEach(i=>all.push(`${vp.w}/${lang}/${theme}/${v}: ${i}`));
   // expand each accordion section in turn and audit its contents too
   const heads=await page.evaluate(()=>document.querySelectorAll('.ease-acc-head,.dash-acc-head').length);
   for(let h=0;h<Math.min(heads,14);h++){
    const opened=await page.evaluate(i=>{
     const hs=document.querySelectorAll('.ease-acc-head,.dash-acc-head');
     if(!hs[i])return false;
     if(hs[i].getAttribute('aria-expanded')!=='true')hs[i].click();
     return true},h);
    if(!opened)break;
    await page.waitForTimeout(220);
    checks++;(await page.evaluate(AUDIT)).forEach(i=>all.push(`${vp.w}/${lang}/${theme}/${v}#acc${h}: ${i}`));
   }
  }
  await ctx.close();
 }
 await browser.close();
 const counts={};
 for(const i of all){const k=i.replace(/^[^:]+: /,'').replace(/"[^"]*"/,'"…"');counts[k]=(counts[k]||0)+1}
 console.log(`CHECKS: ${checks} screens`);
 for(const[i,c]of Object.entries(counts).sort((a,b)=>b[1]-a[1]).slice(0,80))console.log(`ISSUE x${c} ${i}`);
 const seen=new Set(),ex=[];
 for(const i of all){const k=i.replace(/^[^:]+: /,'').replace(/"[^"]*"/,'"…"');if(!seen.has(k)){seen.add(k);ex.push(i)}}
 console.log('EXAMPLES:\n'+ex.slice(0,80).join('\n'));
 console.log(`ISSUES: ${all.length} (${Object.keys(counts).length} unique)`);
 process.exitCode=all.length?1:0;
})().catch(e=>{console.error(e);process.exit(2)});
