// Update banner regression: build ids must match (mismatch = banner on
// every load, forever), banner must be dismissible per build, and a
// matching build must clear stale markers/banner.
const fs=require('fs'),path=require('path');
const html=fs.readFileSync(path.join(__dirname,'..','index.html'),'utf8');
const version=JSON.parse(fs.readFileSync(path.join(__dirname,'..','version.json'),'utf8'));
const assert=(c,m)=>{if(!c){console.error('FAIL',m);process.exit(1)}};
assert(html.includes('window.FC_BUILD="'+version.build+'"'),'FC_BUILD matches version.json ('+version.build+')');
assert(html.includes('localStorage.getItem("fc-update-dismissed")===v.build'),'dismissed build does not re-show banner');
assert(html.includes('localStorage.setItem("fc-update-dismissed",v.build)'),'dismiss stores build');
assert(html.includes('aria-label",ar?"إغلاق تنبيه التحديث":"Dismiss update notice"'),'dismiss has aria-label EN/AR');
assert(html.includes('x.title=ar?"إغلاق":"Dismiss"'),'dismiss has title EN/AR');
assert(html.includes('if(v.build===window.FC_BUILD){try{localStorage.removeItem("fc-build-reload")'),'matching build clears stale markers');
assert(html.includes('btn.onclick=()=>{b.remove();'),'reload removes banner immediately');
assert(!/fcUpdateBanner[\s\S]{0,900}padding:10px 16px/.test(html),'reload button not oversized');
console.log('update-banner: OK build='+version.build);
