const { chromium, phone, ok } = require('./h');
(async () => { const b = await chromium.launch(); const p = await phone(b, { time: '2026-11-09T09:00:00Z' });
  await p.evaluate(() => { local.set('cp_intro_kitchen', null); local.set('cp_tt', null); S.settings.tester_terms_on = true; location.hash = '#kitchen-demok1'; }); await p.waitForTimeout(1500);
  const a = await p.evaluate(() => ({ terms: !!document.querySelector('#ttPage'), sheet: !!(document.querySelector('#sheetBg.open') && !!document.querySelector('#sheet .intro-list')) }));
  ok(a.terms && !a.sheet, 'v1', 'first time: agreement shows alone, no tour on top', JSON.stringify(a));
  await p.evaluate(() => { $('#ttCheck').checked = true; $('#ttCheck').dispatchEvent(new Event('change')); $('#ttAgree').click(); }); await p.waitForTimeout(1500);
  const b2 = await p.evaluate(() => ({ terms: !!document.querySelector('#ttPage'), tour: !!(document.querySelector('#sheetBg.open') && !!document.querySelector('#sheet .intro-list')) }));
  ok(!b2.terms && b2.tour, 'v2', 'after agreeing: the quick tour shows once', JSON.stringify(b2));
  // a new phone: nothing remembered locally, the server knows she agreed
  await p.evaluate(() => { closeSheet(); local.set('cp_intro_kitchen', null); local.set('cp_tt', null); location.hash = '#home'; }); await p.waitForTimeout(900); ok(await p.evaluate(() => !(document.querySelector('#sheetBg.open') && !!document.querySelector('#sheet .intro-list'))), 'v2b', 'tour closes');
  await p.evaluate(() => { location.hash = '#kitchen-demok1'; }); await p.waitForTimeout(1500);
  const c = await p.evaluate(() => ({ terms: !!document.querySelector('#ttPage'), tour: !!(document.querySelector('#sheetBg.open') && !!document.querySelector('#sheet .intro-list')), page: !!document.querySelector('[data-medit^="vendor:"], .vrecv, #waOn') }));
  ok(!c.terms && !c.tour && c.page, 'v3', 'new phone: straight to her page, no agreement or tour again', JSON.stringify(c));
  console.log(p.errs); await b.close(); })();
