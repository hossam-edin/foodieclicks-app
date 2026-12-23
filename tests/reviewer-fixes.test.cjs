const assert=require('assert');const fs=require('fs');const path=require('path');
const {w,errors}=require('./harness.cjs');
const html=fs.readFileSync(path.join(__dirname,'..','index.html'),'utf8');
const version=JSON.parse(fs.readFileSync(path.join(__dirname,'..','version.json'),'utf8'));
// version.json matches embedded build (stale-cache guard can work)
assert(html.includes('window.FC_BUILD="'+version.build+'"'),'FC_BUILD matches version.json');
assert(html.includes('fcUpdateBanner'),'reload prompt on version mismatch');
assert(html.includes('"profileForm"'),'profile form is save-gated');
// friendly errors: no raw tech text, correct reason per cause
const cases=[
 [{code:'format',message:'unsupported image format image/gif'},/PNG, JPEG or WEBP/],
 [{code:'size',message:'image too large'},/larger than the allowed size/],
 [{status:401,message:'JWT expired blah'},/session has ended/],
 [new TypeError('Failed to fetch'),/connection looks weak/],
 [{status:500,message:'relation xyz does not exist'},/Something went wrong/]];
for(const [err,re] of cases){
 const msg=w.FC_FRIENDLY_ERROR(Object.assign(new Error(err.message),err));
 assert(re.test(msg),'friendly reason: '+msg);
 assert(/not uploaded/.test(msg),'says photo not uploaded + changes not saved: '+msg);
 assert(!/xyz|JWT|blah|gif/.test(msg),'no raw tech text: '+msg);
}
assert(html.includes('إعادة المحاولة')&&html.includes('"Retry"'),'retry button bilingual');
assert(html.includes('image/webp'),'format allowlist includes WEBP');
console.log('reviewer-fixes.test.cjs PASS; errors:',errors.length);
process.exit(errors.length?1:0);
