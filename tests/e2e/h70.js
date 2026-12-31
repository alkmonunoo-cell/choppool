const { chromium, phone, ok } = require('./h');
(async () => { const b = await chromium.launch();
  for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-11-09T09:00:00Z', scheme });
  await p.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('h70@x.com', 'secret12', 'Albert'); await api.verifyCode('h70@x.com', '123456'); await refreshUser(); setTab('home'); });
  await p.waitForTimeout(800);
  await p.evaluate(async () => { const a = await api.placeOrder({ site: 's1', item: 'i3', qty: 1, name: 'Albert', phone: '0244111222', ref: '5123456781' });
    local.set('cp_orders', [{ id: a.id, order_date: a.order_date }]);
    for (const o of (await api.adminData(a.order_date)).orders.filter(o => o.id === a.id)) await api.updateOrder(o.id, { status: 'paid' });
    await refreshBoard(); await refreshMine(); renderPools(); renderHero(); });
  await p.waitForTimeout(800);
  const r = await p.evaluate(() => { const row = [...document.querySelectorAll('#pools .prow')].find(e => e.querySelector('.l2.warn')); if (!row) return null; const l2 = row.querySelector('.l2');
    return { text: l2.innerText, icon: !!l2.querySelector('.hic svg'), col: getComputedStyle(l2).color, icol: getComputedStyle(l2.querySelector('.hic')).color, price: getComputedStyle(l2.querySelector('b')).color, hero: (document.querySelector('#hero') || {}).innerText || '' }; });
  ok(r && /^Invite others · delivery drops to GHS [\d.]+ a meal$/.test(r.text.trim()), 'h1', scheme + ': new wording', r && r.text);
  ok(r && r.icon, 'h2', scheme + ': small icon shows');
  ok(r && r.col !== r.icol, 'h3', scheme + ': text grey, icon amber', r && [r.col, r.icol, r.price].join(' / '));
  ok(r && !/share it/i.test(r.hero), 'h4', scheme + ': no "share it" wording left', r && r.hero.replace(/\n/g, ' ').slice(0, 160));
  const row = p.locator('#pools .prow').filter({ has: p.locator('.l2.warn') }).first(); await row.evaluate(e => e.scrollIntoView({ block: 'start' })); await p.evaluate(() => document.querySelectorAll('body *').forEach(x => { const c = getComputedStyle(x); if (c.position === 'fixed' && x.getBoundingClientRect().top > 400) x.style.visibility = 'hidden'; })); await p.waitForTimeout(300); await row.screenshot({ path: `/tmp/e2e/h70-${scheme}.png` });
  console.log(p.errs); await p.close(); }
  await b.close(); })();
