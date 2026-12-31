const { chromium, phone, ok } = require('./h');
(async () => { const b = await chromium.launch();
  for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-11-09T09:00:00Z', hash: '#admin', scheme, viewport: { width: 390, height: 900 } });
  await p.waitForTimeout(1200);
  await p.evaluate(() => { S.adminTab = 'menus'; S.adminSub.menus = 'list'; renderAdmin(true); }); await p.waitForTimeout(900);
  const card = p.locator('[data-kitchen="k1"]').first();
  await card.locator('summary').click(); await p.waitForTimeout(300);
  ok(await card.locator('[data-f="payout_momo"]').count() === 1 && await card.locator('[data-f="payout_network"]').count() === 1, 'p1', scheme + ': payment number and network on the team vendor card');
  await card.locator('[data-f="payout_momo"]').fill('0551234567'); await card.locator('[data-f="payout_network"]').selectOption('Telecel');
  await card.locator('[data-f="payout_momo"]').scrollIntoViewIfNeeded(); await card.screenshot({ path: `/tmp/e2e/p70-${scheme}.png` });
  await card.locator('[data-act="kitchen-save"]').click(); await p.waitForTimeout(900);
  const k = await p.evaluate(async () => { const d = await api.load(); return (S.kitchens || A.kitchens || []).find ? null : null; }).catch(() => null);
  const saved = await p.evaluate(async () => { const r = await api.adminData(today()); const k = (r.kitchens || []).find(x => x.id === 'k1'); return k ? [k.payout_momo, k.payout_network] : null; }).catch(e => String(e));
  ok(JSON.stringify(saved) === '["0551234567","Telecel"]', 'p2', scheme + ': saved', JSON.stringify(saved));
  // a WhatsApp number another vendor has is refused, with the vendor's name
  const card2 = p.locator('[data-kitchen="k1"]').first(); if (!(await card2.locator('[data-f="whatsapp"]').isVisible())) await card2.locator('summary').click();
  const other = await p.evaluate(async () => { const r = await api.adminData(today()); const o = (r.kitchens || []).find(x => x.id !== 'k1' && !x.parent_id && x.whatsapp); return [o.whatsapp, o.public_name]; });
  await card2.locator('[data-f="whatsapp"]').fill(other[0]); await card2.locator('[data-act="kitchen-save"]').click(); await p.waitForTimeout(700);
  const t = await p.evaluate(() => [...document.querySelectorAll('.toast, #toast')].map(x => x.innerText).join(' '));
  ok(t.includes('already ' + other[1]), 'p3', scheme + ': WhatsApp number of another vendor is refused with its name', t);
  const bad = await p.evaluate(async () => { const r = await api.adminData(today()); return (r.kitchens || []).find(x => x.id === 'k1').whatsapp; });
  ok(bad !== other[0], 'p4', scheme + ': nothing changed after the refusal');
  console.log(p.errs); await p.close(); }
  await b.close(); })();
