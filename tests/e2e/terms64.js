const { chromium, phone, ok, txt } = require('./h');
(async () => { const b = await chromium.launch();
for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-12-04T08:00:00Z', scheme });
  await p.evaluate(() => { S.settings.tester_terms_on = false; local.set('cp_vendor', { token: 'demok1', name: 'Local favourites' }); });
  await p.evaluate(() => { location.hash = '#kitchen-demok1'; }); await p.waitForTimeout(1800);
  ok(!/How the money works/.test(await txt(p, '#view')), 't1', scheme + ' vendor on current terms: nothing to accept');
  // an older vendor (terms version 0)
  await p.evaluate(async () => { const orig = api.kitchenTermsV; api.kitchenTermsV = async t => (window.__tv ?? 0); location.hash = '#vendor'; });
  await p.waitForTimeout(400); await p.evaluate(() => { location.hash = '#kitchen-demok1'; }); await p.waitForTimeout(1800);
  const v = await txt(p, '#view');
  ok(/Updated ChopPool terms/.test(v) && /collection agent/.test(v) && /You are the seller of the food/.test(v), 't2', scheme + ' older vendor sees the agent clause', v.slice(0, 300));
  ok(!/automatic cooking days are paused/.test(v), 't3', scheme + ' no false "paused" note');
  const btn = await p.$('#acceptTermsOnly') || await p.$('#acceptTerms'); ok(!!btn, 't4', scheme + ' accept button');
  await p.locator('.vbanner.o').first().screenshot({ path: `/tmp/terms64-${scheme}.png` });
  await p.evaluate(() => { window.__tv = 2; }); await btn.click(); await p.waitForTimeout(1500);
  ok(!/Updated ChopPool terms/.test(await txt(p, '#view')), 't5', scheme + ' accepted: card gone');
  ok(!p.errs.length, 't6', scheme + ' no errors', p.errs.join('|'));
  await p.context().close(); }
await b.close(); })();
