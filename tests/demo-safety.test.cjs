// Demo safety evidence (2026-12-26): a full demo session must write
// nothing to the server except the one anonymous demo-entry counter
// ping, upload no files, place no real order, send no email, and
// consume zero AI units (image generation blocked in demo).
const assert = require('assert');
const { w, T, errors } = require('./harness.cjs');

const calls = [];
w.fetch = async (url, opts = {}) => {
  calls.push({ url: String(url), method: opts.method || 'GET',
               body: opts.body || '' });
  return { ok: true, status: 200,
           text: async () => 'true', json: async () => true };
};
const tick = () => new Promise(r => setTimeout(r, 60));

(async () => {
  assert.deepStrictEqual(errors, [], 'page errors: ' + errors);

  // Enter demo twice: counter ping fires once per browser session.
  w.fcEnterDemo(); await tick();
  w.fcEnterDemo(); await tick();
  assert.strictEqual(T.tenantId, 'crispy', 'demo tenant active');
  const pings = calls.filter(c => c.url.includes('/rpc/record_demo_entry'));
  assert.strictEqual(pings.length, 1, 'exactly one demo-entry ping');
  assert.deepStrictEqual(JSON.parse(pings[0].body), { p_source: 'login' },
    'ping payload is source label only, no personal data');
  assert(!/Authorization/.test(JSON.stringify(pings[0])),
    'ping carries no auth header');

  // Exercise demo mutations: add item, guest order, order state,
  // payment toggle, AI assistant, AI image generation.
  const aiBefore = T.NEXT.crispy.ai.used;
  const artBefore = T.NEXT.crispy.art.length;
  const ordersBefore = T.DATA.crispy.orders.length;
  if (typeof w.addDemoItem === 'function') w.addDemoItem();
  T.cart; // cart lives in page scope; use guest order path directly
  const form = new Map([['type', 'dine-in'], ['table', '8'],
                        ['customer', 'Demo Guest'], ['phone', '']]);
  try { T.submitGuestOrder({ get: k => form.get(k) }); } catch (e) {}
  if (typeof w.askAi === 'function') w.askAi('revenue today?');
  const gen = w.generateArt('a burger photo', 'Photorealistic', '1:1');
  const form2 = w.artForm();
  await tick();

  // AI image generation fully disabled in demo: blocked, no units,
  // no new art item.
  assert.strictEqual(gen, false, 'generateArt blocked in demo');
  assert.strictEqual(form2, false, 'artForm blocked in demo');
  assert.strictEqual(T.NEXT.crispy.art.length, artBefore,
    'no art item created in demo');
  assert.strictEqual(T.NEXT.crispy.ai.used, aiBefore + 1,
    'only the local assistant counter moved (+1 local, never sent); ' +
    'image generation added 0 units');

  // Network: the ONLY request in the whole session is the counter
  // ping. No DB writes, no storage uploads, no order RPC, no email,
  // no record_ai_usage.
  const others = calls.filter(c => !c.url.includes('/rpc/record_demo_entry'));
  assert.deepStrictEqual(others, [],
    'no other network calls in demo session: ' + JSON.stringify(others));
  for (const bad of ['/storage/v1', 'place_guest_order', 'sync_menu',
                     'record_ai_usage', '/auth/v1', 'save_'])
    assert(!calls.some(c => c.url.includes(bad)),
      'demo never calls ' + bad);

  // Demo data is local seed, not server rows: tenants are the two
  // sample restaurants, ids are not UUIDs, employees are .example.
  assert.deepStrictEqual(Object.keys(T.DATA).filter(
    k => ['crispy', 'golden'].includes(k)), ['crispy', 'golden']);
  assert(!/^[0-9a-f-]{36}$/.test(T.DATA.crispy.id || 'crispy'),
    'demo restaurant id is not a DB uuid');
  const emails = (T.OPS.crispy.employees || []).map(e => e.email);
  assert(emails.every(e => !e || e.endsWith('.example')),
    'demo employee emails are .example fixtures: ' + emails);

  console.log('demo-safety: PASS — 1 anonymous counter ping, ' +
    '0 other network calls, 0 AI image units, demo data local-only');
})().catch(e => { console.error('demo-safety: FAIL', e.message);
                  process.exit(1); });
