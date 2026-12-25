const assert=require('assert');const {w,T,errors}=require('./harness.cjs');
const MT=w.FC_MENU_THEMES;assert(MT,'themes loaded');
assert.strictEqual(MT.PRESETS.length,10,'10 presets');
for(const p of MT.PRESETS){const d=MT.derive(p.primary,p.accent);
 assert(MT.contrast(d.text,d.bg)>=7,p.id+' text contrast '+MT.contrast(d.text,d.bg));
 assert(MT.contrast(d.muted,d.bg)>=4.5,p.id+' muted');
 assert(MT.contrast(d.onPrimary,d.primary)>=4.5,p.id+' onPrimary');
 assert(MT.contrast(d.onAccent,d.accent)>=4.5,p.id+' onAccent');
 assert(MT.contrast(d.accentInk,d.bg)>=4.5,p.id+' accentInk');
 const k=MT.deriveDark(p.primary,p.accent);
 assert(MT.contrast(k.text,k.bg)>=7,p.id+' dark text');
 assert(MT.contrast(k.muted,k.bg)>=4.5,p.id+' dark muted');
 assert(MT.contrast(k.onPrimary,k.primary)>=4.5,p.id+' dark onPrimary');
 assert(MT.contrast(k.accentInk,k.bg)>=4.5,p.id+' dark accentInk');}
// night navy is app navy, never black (Hossam, 2026-12-24)
const nb=MT.deriveDark('#262d3d','#f5a600');
const rgb=h=>[1,3,5].map(i=>parseInt(h.slice(i,i+2),16));
const[r,g,b]=rgb(nb.bg);assert(b-r>=8&&Math.max(r,g,b)>=40,'dark bg navy not black '+nb.bg);
const[pr,pg,pb]=rgb(nb.primary);assert(pb-pr>=8,'dark primary navy not grey '+nb.primary);
// custom light brand colors still readable
const c=MT.derive('#ffe08a','#bfe3ff');
assert(MT.contrast(c.text,c.bg)>=7,'custom text');assert(MT.contrast(c.onPrimary,c.primary)>=4.5,'custom btn');
// menu view contains picker + preview
T.view='menu';const html=T.renderMenuView();
assert(html.includes('menuThemeCard'),'theme card in menu');
assert((html.match(/theme-swatch/g)||[]).length>=10,'swatches');
assert(html.includes('themePreview'),'preview');
assert(html.includes('type="color"'),'custom pickers');
assert(html.includes('fcLogoTheme'),'logo extraction');
assert(html.includes('fcRestoreTheme')&&html.includes('Restore default'),'restore default button');
// guest view themed
T.DATA[T.tenantId].settings.theme={id:'teal-coral'};
const pub=T.renderPublicView();assert(pub.includes('fc-menu-theme'),'public themed');
assert(pub.includes('--mt-primary:'),'vars inline');
// migration + whitelist
const fs=require('fs'),path=require('path');
const mig=fs.readFileSync(path.join(__dirname,'..','supabase/migrations/202612240015_menu_themes.sql'),'utf8');
assert(mig.includes('save_menu_theme')&&mig.includes('can_edit_menu'),'rpc guarded');
assert(mig.includes("grant execute on function public.save_menu_theme(uuid, jsonb) to authenticated"),'grant');
const iso=fs.readFileSync(path.join(__dirname,'..','supabase/tests/run_isolation_tests.py'),'utf8');
assert(iso.includes('"save_menu_theme"'),'whitelisted');
(async()=>{
 // restore default returns navy-amber and persists (demo save path)
 T.DATA[T.tenantId].settings.theme={id:'custom',primary:'#123456',accent:'#abcdef'};
 T.lang='en';T.view='menu';T.render();
 await w.fcRestoreTheme();
 assert.strictEqual(T.DATA[T.tenantId].settings.theme.id,'navy-amber','restore sets default');
 const pressed=w.document.querySelector('#menuThemeCard .theme-swatch[aria-pressed="true"]');
 assert(pressed&&pressed.textContent.includes('Navy'),'default swatch pressed after restore');
 const stored=Object.values(w.localStorage).join(' ');
 assert(stored.includes('navy-amber'),'restore persisted to storage');
 console.log('menu-themes OK; errors',errors.length);
})().catch(e=>{console.error(e);process.exit(1)});
