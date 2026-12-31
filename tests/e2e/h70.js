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
  // a second person joins: Invite leads, small + adds a meal, no separate share icon
  await p.evaluate(async () => { await api.placeOrder({ site: 's1', item: 'i3', qty: 2, name: 'Kofi', phone: '0244111333', ref: '5123456782' }); await refreshBoard(); await refreshMine(); renderPools(); });
  await p.waitForTimeout(600);
  const q = await p.evaluate(() => { const row = [...document.querySelectorAll('#pools .prow.mine')][0]; if (!row) return null; const a = row.querySelector('.acts');
    return { l2: row.querySelector('.l2').innerText.trim(), first: a.firstElementChild.innerText.trim(), primary: a.firstElementChild.matches('.btn[data-share]'), plus: !!a.querySelector('.padd[data-addplate]'), shareIcons: a.querySelectorAll('.iconround[data-share]').length, plusVisible: a.querySelector('.padd') && a.querySelector('.padd').getBoundingClientRect().width > 0 }; });
  ok(q && /^Invite others · delivery drops to GHS [\d.]+ a meal$/.test(q.l2), 'h5', scheme + ': your pool says Invite others', q && q.l2);
  ok(q && q.primary && q.first === 'Invite', 'h6', scheme + ': Invite is the main button', JSON.stringify(q));
  ok(q && q.plus && q.plusVisible && q.shareIcons === 0, 'h7', scheme + ': small + adds a meal, no extra share icon', JSON.stringify(q));
  const added = await p.evaluate(async () => { let hit = 0; const was = window.addToOrder; window.addToOrder = () => { hit++; }; document.querySelector('#pools .prow.mine .padd').click(); await new Promise(z => setTimeout(z, 200)); window.addToOrder = was; return hit || (document.querySelector('#sheet') && /add|meal/i.test(document.querySelector('#sheet').innerText) ? 1 : 0); });
  ok(added > 0, 'h8', scheme + ': + opens add a meal');
  let shared = await p.evaluate(async () => { let hit = 0; const was = window.sharePool; window.sharePool = () => { hit++; }; document.querySelector('#pools .prow.mine .binv').click(); await new Promise(z => setTimeout(z, 200)); window.sharePool = was; return hit; });
  ok(shared === 1, 'h9', scheme + ': Invite opens sharing');
  await p.keyboard.press('Escape').catch(() => {}); await p.evaluate(() => { if (typeof closeSheet === 'function') closeSheet(); }); await p.waitForTimeout(300);
  const row = p.locator('#pools .prow').filter({ has: p.locator('.binv') }).first(); await row.evaluate(e => e.scrollIntoView({ block: 'start' })); await p.evaluate(() => document.querySelectorAll('body *').forEach(x => { const c = getComputedStyle(x); if (c.position === 'fixed' && x.getBoundingClientRect().top > 400) x.style.visibility = 'hidden'; })); await p.waitForTimeout(300); await row.screenshot({ path: `/tmp/e2e/h70-${scheme}.png` });
  console.log(p.errs); await p.close(); }
  await b.close(); })();
