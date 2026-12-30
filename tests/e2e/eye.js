const { chromium, phone, ok } = require('./h');
(async () => { const b = await chromium.launch();
 for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-11-09T09:00:00Z', scheme });
  const n = await p.locator('input[type=password]').count(), eyes = await p.locator('.pweye').count();
  ok(n >= 1 && eyes === n, 'e1', scheme + ' every password box has an eye', n + '/' + eyes);
  await p.fill('input[type=password]', 'secret12'); await p.locator('.pweye').first().click(); await p.waitForTimeout(150);
  const st = await p.evaluate(() => { const i = document.querySelector('.pwwrap input'), b = document.querySelector('.pweye'); return [i.type, i.value, b.getAttribute('aria-label'), b.getAttribute('aria-pressed'), document.activeElement === i]; });
  ok(st[0] === 'text' && st[1] === 'secret12' && st[2] === 'Hide password' && st[3] === 'true' && st[4], 'e2', scheme + ' tap shows it', st.join(','));
  await p.locator('.pwwrap').first().screenshot({ path: `/tmp/eye-${scheme}.png` });
  await p.locator('.pweye').first().click(); await p.waitForTimeout(150);
  ok(await p.evaluate(() => document.querySelector('.pwwrap input').type) === 'password', 'e3', scheme + ' tap again hides it');
  // submits normally with the eye on
  await p.evaluate(async () => { S.settings.tester_terms_on = false; }); 
  await p.fill('#view input[type=email], input[autocomplete=email], input[type=email]', 'eye@x.com').catch(() => {});
  const r = await p.evaluate(() => { const f = document.querySelector('.pwwrap').closest('form'); return !!f; });
  ok(r, 'e4', scheme + ' password box still inside its form');
  // a box drawn later (team sign-in) also gets one
  await p.evaluate(() => { location.hash = '#admin'; }); await p.waitForTimeout(1500);
  console.log(scheme, 'later boxes', await p.locator('input[type=password]').count(), await p.locator('.pweye').count(), p.errs);
  await p.context().close(); }
 await b.close(); })();
