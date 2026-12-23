const assert=require('assert');
const {T,errors}=require('./harness.cjs');
let n=0;const check=(name,fn)=>{fn();n++;console.log('ok',name)};
// demo tenant with seeded daily post
const dp=T.dailyPostData();
check('uploaded/seeded image shows',()=>{const h=T.dailyPostHero(true);assert.ok(h.includes('<img'),'img present')});
check('deleted image: owner preview empty state, no img, no fallback',()=>{
  dp.image='';dp.imageMeta=null;dp.published=true;
  const h=T.dailyPostHero(true);
  assert.ok(h.includes('daily-hero-empty'),'empty state');
  assert.ok(!h.includes('<img'),'no img tag');
  assert.ok(!/coffee|crispy-fried-chicken|double-burger|spicy-wings/i.test(h),'no fallback asset');
});
check('deleted image: guest sees nothing automatic',()=>{assert.strictEqual(T.dailyPostHero(false),'')});
check('uploaded image shows again',()=>{
  dp.image='data:image/png;base64,AAAA';
  const h=T.dailyPostHero(false);
  assert.ok(h.includes('data:image/png;base64,AAAA'),'uploaded img');
});
check('no selected dish: no auto dish',()=>{
  dp.image='';dp.itemId=null;
  const h=T.dailyPostHero(true);
  assert.ok(h.includes('daily-hero-empty')&&!h.includes('<img'));
  assert.strictEqual(T.dailyPostHero(false),'');
});
check('daily view renders with empty image',()=>{
  const h=T.renderDailyPostView();
  assert.ok(h.includes('daily-hero-empty'),'empty in view');
});
assert.deepStrictEqual(errors,[],'page errors: '+errors.join(';'));
console.log(`daily-post-empty: ${n} checks PASS`);
// chips touch swipe CSS regression
const html=require('fs').readFileSync(require('path').join(__dirname,'..','index.html'),'utf8');
assert.ok(/\.guest-cat \.chip[^{]*\{touch-action:pan-x pan-y\}/.test(html),'chip pan-x');
assert.ok(/\.guest-cat\{[^}]*touch-action:pan-x pan-y/.test(html),'bar pan-x');
console.log('ok chips touch-action pan-x pan-y');
