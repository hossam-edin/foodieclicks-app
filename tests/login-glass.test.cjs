// Login glass v2: wordmark above card, centered, pill inputs, breathing glow.
const assert=require('assert');const {w}=require('./harness.cjs');
const d=w.document;
const wm=d.querySelector('#login .login-wordmark');
const card=d.querySelector('#login .login-box');
assert(wm,'wordmark exists');
assert(!card.contains(wm),'wordmark outside/above card');
assert(wm.compareDocumentPosition(card)&4,'wordmark before card');
const css=d.querySelector('#login-glass-v2').textContent;
assert(css.includes('fcLoginBreathe'),'breathing amber glow');
assert(css.includes('border-radius:999px'),'pill inputs/buttons');
assert(css.includes('rgba(38,45,61,.68)'),'glass navy card');
assert(css.includes('#login .login-copy{display:none!important}'),'no side copy, centered stack');
for(const m of ['signin','signup','forgot']){w.fcAuthMode(m);
 assert(d.getElementById('authTitle').textContent.length>0,m+' title');}
w.setLang('ar');w.fcAuthMode('signin');
assert.strictEqual(d.getElementById('authTitle').textContent,'مرحبًا بعودتك');
assert.strictEqual(typeof w.fcEnterDemo,'function','demo entry intact');
console.log('login-glass ok');
