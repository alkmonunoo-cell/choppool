const { chromium, phone, ok } = require('./h');
(async () => { const b = await chromium.launch();
  for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-11-09T09:00:00Z', scheme });
  await p.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('d70@x.com', 'secret12', 'Albert'); await api.verifyCode('d70@x.com', '123456'); await refreshUser(); setTab('home'); });
  await p.waitForTimeout(700);
  ok(await p.evaluate(() => $('#secDay').classList.contains('hidden')), 'd1', scheme + ': nothing closed yet: no section');
  await p.evaluate(async () => {
    const a = await api.placeOrder({ site: 's1', item: 'i1', qty: 3, name: 'Ama', phone: '0244111201', ref: '5123456711' });
    const c = await api.placeOrder({ site: 's1', item: 'i2', qty: 1, name: 'Kofi', phone: '0244111202', ref: '5123456712' });
    for (const o of (await api.adminData(a.order_date)).orders.filter(o => [a.id, c.id].includes(o.id))) await api.updateOrder(o.id, { status: 'paid' });
    const pid = (await api.adminData(a.order_date)).orders.find(o => o.id === a.id).pool_id; await api.updatePool(pid, { status: 'arriving' });
    // after cut-off the app orders for tomorrow
    await refreshBoard(); S.dayPools = null; S.date = new Date(Date.now() + 864e5).toISOString().slice(0, 10); renderPools(); });
  await p.waitForTimeout(1200); 
  const r = await p.evaluate(() => { S.date = new Date(Date.now() + 864e5).toISOString().slice(0, 10); renderPools(); return { shown: !$('#secDay').classList.contains('hidden'), rows: [...document.querySelectorAll('#dayPools .dayrow')].map(e => e.innerText.replace(/\n+/g, ' | ')),
    empty: ($('#pools .emptyrow') || {}).innerText || '', html: $('#dayPools').innerHTML }; });
  ok(r.shown && r.rows.length === 1, 'd2', scheme + ': Ordered here today shows the closed pool', JSON.stringify(r.rows));
  ok(/4 meals/.test(r.rows[0] || '') && /Jollof rice with grilled chicken × 3/.test(r.rows[0] || '') && /Waakye with egg, gari and shito × 1/.test(r.rows[0] || ''), 'd3', scheme + ': meals and top dishes as Dish × n', r.rows[0]);
  ok(/On the way · GHS [\d.]+ delivery each/.test(r.rows[0] || ''), 'd4', scheme + ': status and delivery each', r.rows[0]);
  ok(!/Ama|Kofi|0244|code/i.test(r.html), 'd5', scheme + ': nothing personal shown');
  ok(/No pools for tomorrow yet\./.test(r.empty) && /1 pool closed here today\./.test(r.empty), 'd6', scheme + ': empty state says tomorrow and how many closed today', r.empty.replace(/\n/g, ' '));
  await p.locator('#dayPools .dayrow').first().evaluate(e => e.scrollIntoView({ block: 'center' }));
  await p.evaluate(() => document.querySelectorAll('body *').forEach(x => { if (getComputedStyle(x).position === 'fixed' && x.getBoundingClientRect().top > 400) x.style.visibility = 'hidden'; }));
  await p.waitForTimeout(300); await p.locator('#secDay').screenshot({ path: `/tmp/e2e/d70-${scheme}.png` });
  await p.locator('#dayPools .dayrow').first().click(); await p.waitForTimeout(800);
  ok(await p.evaluate(() => !!S.vp && S.vp.k === 'k1' || !!document.querySelector('#vpage')), 'd7', scheme + ': tapping opens the vendor to order for tomorrow');
  console.log(p.errs); await p.close(); }
  await b.close(); })();
