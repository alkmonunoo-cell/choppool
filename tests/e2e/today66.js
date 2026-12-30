const { chromium, phone, ok, txt } = require('./h');
(async () => { const b = await chromium.launch();
  for (const scheme of ['light', 'dark']) {
    const p = await phone(b, { time: '2026-11-09T10:00:00Z', scheme, viewport: { width: 390, height: 844 } });
    await p.evaluate(async () => { S.settings.tester_terms_on = false; const add = (site, item, q, n, ph) => api.placeOrder({ site, item, qty: q, name: n, phone: ph, ref: '51234567' + Math.floor(Math.random() * 90 + 10) });
      const a = await add('s1', 'i1', 2, 'Ama Owusu', '0244111201'); await add('s1', 'i2', 1, 'Kofi Boateng', '0244111202'); await add('s2', 'i2', 3, 'Yaw Darko', '0244111204');
      for (const o of (await api.adminData(a.order_date)).orders) await api.updateOrder(o.id, { status: 'paid' }); });
    await p.clock.fastForward('45:00');
    await p.evaluate(() => location.hash = '#kitchen-demok1'); await p.waitForSelector('[data-kall]', { timeout: 15000 }).catch(() => {}); await p.waitForTimeout(600);
    const nx = await txt(p, '.nextup'), pools = await p.locator('article.vpool').count();
    console.log('NX', nx); if (scheme === 'light') ok(/Orders are closed: \d+ meals( for \d buildings)?\. All set\? Confirm to let customers know you're packing\./.test(nx) && await p.locator('[data-kall]').count() === 1, 't.1', 'one Confirm batch for the day', nx.replace(/\n/g, ' | '));
    const recv = await txt(p, '.vrecv');
    if (scheme === 'light') ok(/You receive today\s*GHS\s?[\d.,]+/.test(recv) && /Food GHS/.test(recv), 't.2', 'You receive on the Make card', recv.replace(/\n/g, ' | '));
    await p.screenshot({ path: `/tmp/today66-${scheme}.png`, fullPage: false });
    await p.click('[data-kall]'); await p.waitForTimeout(1200);
    const readyBtns = await p.locator('button[data-k="ready"]').count(), confirmBtns = await p.locator('button[data-k="accepted"]').count();
    if (scheme === 'light') ok(readyBtns === pools && confirmBtns === 0 && /Customers know you're packing/.test(await txt(p, 'body')), 't.3', 'every building confirmed in one tap', { pools, readyBtns, confirmBtns });
    if (scheme === 'light') ok(/Pack each order/.test(await txt(p, '.nextup')), 't.4', 'next step: pack');
    await p.locator('.settingsfold summary').click(); await p.waitForTimeout(400);
    const sw = p.locator('#waOn');
    if (scheme === 'light') ok(await sw.count() === 1 && await sw.isChecked(), 't.5', 'Orders on WhatsApp switch, on by default');
    await sw.scrollIntoViewIfNeeded(); await p.screenshot({ path: `/tmp/wasw66-${scheme}.png` });
    await sw.click(); await p.waitForTimeout(1000);
    if (scheme === 'light') ok(!(await p.locator('#waOn').isChecked()) && /alerts at the top/.test(await txt(p, '.settingsfold')) && await p.evaluate(() => api.kitchenWa('demok1')) === false, 't.6', 'switched off; alerts reminder shown');
    console.log(scheme, p.errs); await p.context().close(); }
  await b.close(); })();
