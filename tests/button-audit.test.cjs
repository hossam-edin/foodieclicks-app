// Full button/chip/tab/badge/link audit — every view, modal, login and guest
// menu, EN + AR RTL, light + dark, 360/390/768/1280 widths.
// Run: NODE_PATH=/tmp/fc-test/node_modules node tests/button-audit.test.cjs [--shots DIR] [--quick] [--live]
// Exits non-zero and prints every issue; prints "ISSUES: 0" only when clean.
const fs = require('fs'), path = require('path');
let chromium, firefox;
try { ({ firefox } = require('playwright-core')); } catch (e) { console.error('playwright-core not found (set NODE_PATH)'); process.exit(2); }
const args = process.argv.slice(2);
const shotsDir = args.includes('--shots') ? args[args.indexOf('--shots') + 1] : null;
const quick = args.includes('--quick');
const live = args.includes('--live');
const APP = 'file://' + path.join(__dirname, '..', 'index.html');
const VIEWS = ['dashboard','profile','menu','qrCode','publicMenu','orders','accounting','employees','stock','dailyPost','ai','profile','plans'];
const VIEWPORTS = quick ? [{w:390,h:844},{w:1280,h:800}] : [{w:360,h:740},{w:390,h:844},{w:768,h:1024},{w:1280,h:800}];
const MODALS = ['itemForm()','categoryForm()','recordForm("expense")','stockForm()','movementForm()','employeeForm()','cardForm()','docForm()','supplierForm()','sourceForm()','memberForm()','supportForm()','cmsForm()','artForm()','promptForm()','purchaseForm()','stockCategoryForm()','portfolioForm()'];

const AUDIT_FN = () => {
  const issues = [];
  const vw = innerWidth;
  const els = [...document.querySelectorAll('button,a,[role="button"],[role="tab"],.chip,.badge,.pill,input[type="submit"],input[type="button"]')];
  const vis = el => { const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    if (!(r.width > 0 && r.height > 0 && s.display !== 'none' && s.visibility !== 'hidden' && +s.opacity > 0.05)) return false;
    if (el.checkVisibility) return el.checkVisibility({checkOpacity:true, checkVisibilityCSS:true});
    return true; };
  const inHScroll = el => { for (let p = el.parentElement; p; p = p.parentElement) { const s = getComputedStyle(p);
    if ((s.overflowX === 'auto' || s.overflowX === 'scroll') && p.scrollWidth > p.clientWidth + 2) return true; } return false; };
  const label = el => (el.innerText || el.getAttribute('aria-label') || el.className || el.tagName).trim().replace(/\s+/g,' ').slice(0, 40);
  const seen = [];
  for (const el of els) {
    if (!vis(el)) continue;
    const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    const name = label(el) || '(icon)';
    // off-canvas drawer/sidebar fully outside viewport horizontally is hidden UI, skip
    if (r.right < 0 || r.left > vw) { if (!inHScroll(el)) continue; else continue; }
    if (!inHScroll(el) && (r.left < -1 || r.right > vw + 1))
      issues.push(`outside-viewport "${name}" [${el.className}] left=${Math.round(r.left)} right=${Math.round(r.right)} vw=${vw}`);
    // invisible mobile hit-area expansion (::before negative inset) is
    // counted in scroll size; subtract it before judging clipping
    const _b = getComputedStyle(el, '::before');
    const _ex = _b.content !== 'none' ? Math.abs(parseFloat(_b.left) || 0) + Math.abs(parseFloat(_b.right) || 0) : 0;
    const _ey = _b.content !== 'none' ? Math.abs(parseFloat(_b.top) || 0) + Math.abs(parseFloat(_b.bottom) || 0) : 0;
    // text clipped inside the control
    if (el.scrollWidth - _ex > el.clientWidth + 2 && (s.overflowX === 'hidden' || el.matches('button')) && !inHScroll(el))
      issues.push(`text-clipped-x "${name}" [${el.className}] scrollW=${el.scrollWidth} clientW=${el.clientWidth}`);
    const lab = el.querySelector('.btn__label');
    if (lab && lab.scrollWidth > lab.clientWidth + 2)
      issues.push(`label-clipped "${name}" scrollW=${lab.scrollWidth} clientW=${lab.clientWidth}`);
    if (el.scrollHeight - _ey > el.clientHeight + 3 && s.overflowY === 'hidden' && el.innerText && el.innerText.trim())
      issues.push(`text-clipped-y "${name}" [${el.className}] scrollH=${el.scrollHeight} clientH=${el.clientHeight}`);
    // tap target on mobile (interactive only, not badges/pills/inline prose links)
    const interactive = el.matches('button,[role="button"],[role="tab"],input');
    // Unified button system (2026-12-24): visual height 36px / icon 32px,
    // hit area expanded invisibly to 44px via ::before negative inset.
    const before = getComputedStyle(el, '::before');
    const expandY = before.content !== 'none' ? Math.abs(parseFloat(before.top) || 0) + Math.abs(parseFloat(before.bottom) || 0) : 0;
    const expandX = before.content !== 'none' ? Math.abs(parseFloat(before.left) || 0) + Math.abs(parseFloat(before.right) || 0) : 0;
    const navSurface = el.closest('nav,.mobile-taskbar,.ease-acc-head,.dash-acc-head');
    if (vw < 768 && interactive && !navSurface && (r.height + expandY < 39.5 || r.width + expandX < 39.5))
      issues.push(`tap-target "${name}" [${el.className}] ${Math.round(r.width)}x${Math.round(r.height)} +${expandX}x${expandY}`);
    // icon svg spilling outside control
    const svg = el.querySelector('svg');
    if (svg) { const sr = svg.getBoundingClientRect();
      if (sr.width && (sr.left < r.left - 2 || sr.right > r.right + 2 || sr.top < r.top - 2 || sr.bottom > r.bottom + 2))
        issues.push(`icon-spill "${name}" [${el.className}]`); }
    seen.push({ el, r, name });
  }
  // overlaps between interactive controls (not ancestor/descendant)
  const inter = seen.filter(x => x.el.matches('button,a,[role="button"],[role="tab"]') && getComputedStyle(x.el).display !== 'inline');
  for (let i = 0; i < inter.length; i++) for (let j = i + 1; j < inter.length; j++) {
    const a = inter[i], b = inter[j];
    if (a.el.contains(b.el) || b.el.contains(a.el)) continue;
    // intended layering: modal/drawer covers page; taskbar/cartbar floats over scrolling flow
    const layer = x => x.el.closest('#modalWrap,#drawerWrap') ? 'modal' : x.el.closest('.mobile-taskbar,.cartbar') ? 'bar' : 'page';
    if (layer(a) !== layer(b)) continue;
    const ox = Math.min(a.r.right, b.r.right) - Math.max(a.r.left, b.r.left);
    const oy = Math.min(a.r.bottom, b.r.bottom) - Math.max(a.r.top, b.r.top);
    if (ox > 4 && oy > 4) issues.push(`overlap "${a.name}" <> "${b.name}" ${Math.round(ox)}x${Math.round(oy)}`);
  }
  // horizontal page overflow
  if (document.documentElement.scrollWidth > vw + 1)
    issues.push(`page-h-overflow scrollW=${document.documentElement.scrollWidth} vw=${vw}`);
  // guest category bar: one row
  const gc = document.querySelector('.guest-cat');
  if (gc && gc.offsetParent !== null) { const chips = [...gc.children].filter(c => c.getBoundingClientRect().width);
    if (chips.length > 1) { const tops = new Set(chips.map(c => Math.round(c.getBoundingClientRect().top)));
      if (tops.size > 1) issues.push(`guest-cat wraps ${tops.size} rows`); } }
  // image aspect rule: content square, cover 820/312, logo square
  for (const img of document.querySelectorAll('img')) {
    const r = img.getBoundingClientRect(); if (r.width < 30 || r.height < 30) continue;
    const s = getComputedStyle(img); if (s.display === 'none' || s.visibility === 'hidden') continue;
    if (img.closest('#login,.login-art,.login-video') || img.classList.contains('wordmark') || img.classList.contains('mobile-wordmark')) continue;
    const ratio = r.width / r.height, cls = (img.className || '') + ' ' + (img.parentElement.className || '');
    const isCover = /cover|phone-hero/.test(cls), isLogo = /logo/.test(cls);
    const want = isCover ? 820/312 : 1;
    if (Math.abs(ratio - want) / want > 0.04)
      issues.push(`image-ratio ${isCover ? 'cover' : isLogo ? 'logo' : 'content'} [${cls.trim()}] ${Math.round(r.width)}x${Math.round(r.height)} ratio=${ratio.toFixed(2)} want=${want.toFixed(2)}`);
  }
  return issues;
};

(async () => {
  if (shotsDir) fs.mkdirSync(shotsDir, { recursive: true });
  const exe = fs.readdirSync(process.env.HOME + '/.cache/ms-playwright').find(d => d.startsWith('firefox'));
  const browser = await firefox.launch({ executablePath: `${process.env.HOME}/.cache/ms-playwright/${exe}/firefox/firefox` });
  const all = []; let checks = 0, shots = 0;
  const run = async (page, where) => { checks++; const iss = await page.evaluate(AUDIT_FN);
    for (const i of iss) all.push(`${where}: ${i}`); return iss; };
  const shot = async (page, name) => { if (shotsDir) { await page.screenshot({ path: path.join(shotsDir, name + '.png') }); shots++; } };

  for (const vp of VIEWPORTS) for (const lang of ['en','ar']) for (const theme of ['light','dark']) {
    if (quick && theme === 'dark' && lang === 'ar') continue;
    const ctx = await browser.newContext({ viewport: { width: vp.w, height: vp.h } });
    const page = await ctx.newPage();
    page.on('pageerror', e => all.push(`${vp.w}/${lang}/${theme} pageerror: ${e.message}`));
    await page.goto(APP); await page.waitForTimeout(600);
    await page.evaluate(t => { document.documentElement.dataset.theme = t;
      try { localStorage.setItem('foodieclicks-prototype-theme', t); } catch(e){} }, theme);
    if (lang === 'ar') { await page.evaluate(() => { const b=document.querySelector('[data-set-lang="ar"]'); if(b) b.click(); }); await page.waitForTimeout(300); }
    // login page
    await run(page, `${vp.w}/${lang}/${theme}/login`);
    if (theme === 'light') await shot(page, `login-${vp.w}-${lang}`);
    // enter demo
    await page.evaluate(() => { const b = document.getElementById('authDemoBtn'); if (b) b.click(); });
    await page.waitForTimeout(500);
    await page.waitForTimeout(300);
    for (const v of VIEWS) {
      await page.evaluate(view => { const s = document.createElement('script');
        s.textContent = `go(${JSON.stringify(view)})`; document.body.appendChild(s); }, v);
      await page.waitForTimeout(220);
      await run(page, `${vp.w}/${lang}/${theme}/${v}`);
      if ((lang==='en'&&theme==='light')||(lang==='ar'&&theme==='dark')) {
        const heads = await page.evaluate(() => document.querySelectorAll('.ease-acc-head,.dash-acc-head').length);
        for (let hi=0; hi<heads; hi++) {
          await page.evaluate(i => { const h=document.querySelectorAll('.ease-acc-head,.dash-acc-head')[i]; if(h) h.click(); }, hi);
          await page.waitForTimeout(650);
          await run(page, `${vp.w}/${lang}/${theme}/${v}/acc${hi}`);
          await page.evaluate(i => { const h=document.querySelectorAll('.ease-acc-head,.dash-acc-head')[i]; if(h) h.click(); }, hi);
          await page.waitForTimeout(250);
        }
      }
      if (theme === 'light') await shot(page, `${v}-${vp.w}-${lang}`);
    }
    // modals (subset of combos to keep runtime sane: every viewport, en light + ar dark)
    if ((lang === 'en' && theme === 'light') || (lang === 'ar' && theme === 'dark')) {
      for (const m of MODALS) {
        const ok = await page.evaluate(code => { try { const s = document.createElement('script');
          s.textContent = `window.__merr=null;try{${code}}catch(e){window.__merr=String(e)}`; document.body.appendChild(s);
          return !window.__merr; } catch(e) { return false; } }, m);
        await page.waitForTimeout(700);
        const open = await page.evaluate(() => document.querySelector('#modalWrap.show') !== null);
        if (open) { await run(page, `${vp.w}/${lang}/${theme}/modal:${m}`);
          if (theme === 'light' && vp.w === 390) await shot(page, `modal-${m.replace(/[^a-z]/gi,'')}-390-${lang}`);
          await page.evaluate(() => { const s = document.createElement('script'); s.textContent = 'closeModal()'; document.body.appendChild(s); });
          await page.waitForTimeout(450);
        } else all.push(`${vp.w}/${lang}/${theme}/modal:${m}: did not open`);
      }
      // dish detail modal from public menu
      await page.evaluate(() => { const s = document.createElement('script'); s.textContent = `go('publicMenu')`; document.body.appendChild(s); });
      await page.waitForTimeout(300);
      const dish = await page.evaluate(() => { const b = [...document.querySelectorAll('button')].find(x => /view dish|عرض/i.test(x.innerText||''));
        if (b) { b.click(); return true; } return false; });
      await page.waitForTimeout(400);
      if (dish) await run(page, `${vp.w}/${lang}/${theme}/modal:dishDetail`);
    }
    await ctx.close();
  }
  if (live) { // real guest menu, real data
    for (const vp of VIEWPORTS) {
      const ctx = await browser.newContext({ viewport: { width: vp.w, height: vp.h } });
      const page = await ctx.newPage();
      await page.goto('https://app.foodieclicks-in.com/?menu=foodieclicks', { waitUntil: 'networkidle', timeout: 30000 }).catch(()=>{});
      await page.waitForTimeout(1500);
      await run(page, `${vp.w}/live-guest`);
      await shot(page, `live-guest-${vp.w}`);
      await ctx.close();
    }
  }
  await browser.close();
  // dedupe identical issue kinds per view-ish for readability, keep counts
  const counts = {};
  for (const i of all) counts[i] = (counts[i] || 0) + 1;
  console.log(`CHECKS: ${checks} screens, SCREENSHOTS: ${shots}`);
  for (const [i, c] of Object.entries(counts)) console.log(`ISSUE x${c} ${i}`);
  console.log(`ISSUES: ${all.length} (${Object.keys(counts).length} unique)`);
  process.exitCode = all.length ? 1 : 0;
})().catch(e => { console.error(e); process.exit(2); });
