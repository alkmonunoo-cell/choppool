const { chromium, phone, ok } = require('./h');
(async () => { const b = await chromium.launch();
  for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-11-09T09:00:00Z', hash: '#admin', scheme, viewport: { width: 390, height: 900 } });
  await p.waitForTimeout(1200);
  const r = await p.evaluate(async () => {
    const a = await api.placeBasket({ site: 's1', lines: [{ item: 'i1', qty: 1 }, { item: 'i2', qty: 1 }], name: 'Ama', phone: '0244111201', ref: '5123456711' });
    const c = await api.placeOrder({ site: 's1', item: 'i1', qty: 1, name: 'Kofi', phone: '0244111202', ref: '5123456712' });
    const d = await api.placeOrder({ site: 's1', item: 'i1', qty: 1, name: 'Esi', phone: '0244111203', ref: '5123456713' });
    let all = (await api.adminData(today())).orders; const mine = all.filter(o => [a.id, c.id, d.id].includes(o.id) || [a.id].includes(o.parent_id));
    for (const o of mine) await api.updateOrder(o.id, { status: 'paid' });
    const pid = mine[0].pool_id; await api.updatePool(pid, { status: 'delivered', delivered_at: new Date().toISOString() });
    for (const id of [a.id, c.id, d.id]) await api.confirmReceived(id);
    all = (await api.adminData(today())).orders;
    return { pid, plates: all.filter(o => o.pool_id === pid).length, received: all.filter(o => o.pool_id === pid && o.received_at).length };
  });
  ok(r.plates === 4 && r.received === 4, 'x1', scheme + ': one Got my food receives the extra plate too', JSON.stringify(r));
  await p.evaluate(() => { location.hash = '#home'; }); await p.waitForTimeout(400); await p.evaluate(() => { location.hash = '#admin'; }); await p.waitForTimeout(1500);
  await p.getByRole('button', { name: 'Today', exact: true }).first().click().catch(() => {}); await p.waitForTimeout(800); await p.getByRole('button', { name: 'Pools', exact: true }).first().click().catch(() => {}); await p.waitForTimeout(1500);
  const t = await p.evaluate(() => [...document.querySelectorAll('.handline')].map(x => x.innerText).join(' | ') || ('NONE: ' + document.body.innerText.replace(/\n+/g, ' | ').slice(0, 600)));
  ok(/All 4 meals received/.test(t), 'x2', scheme + ': team card counts every meal', t);
  console.log(p.errs); await p.close(); }
  await b.close(); })();
