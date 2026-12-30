const { chromium, phone, ok, txt } = require('./h');
const signIn = p => p.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('t67@x.com', 'secret12', 'Ama Mensah'); await api.verifyCode('t67@x.com', '123456'); await refreshUser(); setTab('home'); });
(async () => { const b = await chromium.launch();
  // 1. Near you: only buildings within the set distance
  let p = await phone(b, { time: '2026-11-09T09:00:00Z' });
  const sites = await p.evaluate(() => S.sites.filter(hasPin).map(x => ({ id: x.id, name: x.name, lat: x.lat, lng: x.lng })));
  await p.context().close();
  const s0 = sites[0], dist = (a, c) => { const R = 6371e3, r = Math.PI / 180, dl = (c.lat - a.lat) * r, dn = (c.lng - a.lng) * r; const h = Math.sin(dl / 2) ** 2 + Math.cos(a.lat * r) * Math.cos(c.lat * r) * Math.sin(dn / 2) ** 2; return 2 * R * Math.asin(Math.sqrt(h)); };
  const here = { latitude: s0.lat + 0.0009, longitude: s0.lng };   // about 100 m from the first building
  const within = (m) => sites.filter(x => dist({ lat: here.latitude, lng: here.longitude }, x) <= m).length;
  for (const scheme of ['light', 'dark']) {
    p = await phone(b, { time: '2026-11-09T09:00:00Z', geo: here, scheme }); await signIn(p); await p.waitForTimeout(1200);
    const listNear = async () => { await p.evaluate(() => closeSheet && closeSheet()).catch(() => {}); await p.waitForTimeout(300); await p.click('#placeBtn'); await p.waitForTimeout(900);
      if (await p.locator('[data-nearask]').count()) { await p.click('[data-nearask]'); await p.waitForTimeout(1200); }
      return p.evaluate(() => { const g = [...document.querySelectorAll('.group-title')].find(e => /Near you/.test(e.textContent)); if (!g) return { n: 0, hint: (document.querySelector('#siteHint') || {}).textContent || '' };
        let n = 0, e = g.nextElementSibling; while (e && !e.classList.contains('group-title')) { if (e.matches('.siterow, label.place-row')) n++; e = e.nextElementSibling; } return { n, hint: (document.querySelector('#siteHint') || {}).textContent || '' }; }); };
    let r = await listNear();
    if (scheme === 'light') ok(r.n === Math.min(8, Math.max(0, within(400) - 1)) || r.n === Math.min(8, within(400)), 'n1', 'Near you lists only buildings within 400 m', JSON.stringify({ shown: r.n, within400: within(400), all: sites.length }));
    await p.screenshot({ path: `/tmp/near67-${scheme}.png` });
    await p.evaluate(() => { S.settings.near_m = 100000; }); r = await listNear();
    if (scheme === 'light') ok(r.n >= Math.min(8, sites.length - 2) && r.n > within(400) - 2, 'n2', 'a bigger distance in Settings lists more', JSON.stringify({ shown: r.n }));
    await p.evaluate(() => { S.settings.near_m = 50; }); r = await listNear();
    if (scheme === 'light') ok(/No ChopPool buildings within 50 m/.test(r.hint) || r.n <= 1, 'n3', 'none in range: says so', r.hint + ' ' + r.n);
    // 2. ChopPoolers threshold
    const fam = n => p.evaluate(([n]) => { closeSheet(); local.set('cp_fam', { site: S.siteId, uid: null, members: 3, month_key: today().slice(0, 7), at: Date.now() }); S.settings.fam_min = n; renderFam(); return document.querySelector('#famEyebrow').textContent; }, [n]);
    if (scheme === 'light') { ok(/Delivering to/.test(await fam(5)), 'f1', '3 people, threshold 5: hidden'); ok(/3 ChopPoolers here/.test(await fam(3)), 'f2', '3 people, threshold 3: shown'); }
    console.log(scheme, 'errors', p.errs); await p.context().close(); }
  // 3. Admin settings and the test vendor
  for (const scheme of ['light', 'dark']) {
    p = await phone(b, { time: '2026-11-09T09:00:00Z', hash: '#admin', scheme, viewport: { width: 390, height: 900 } });
    await p.waitForTimeout(1200);
    await p.evaluate(() => { S.adminTab = 'menus'; S.adminSub.menus = 'rules'; renderAdmin(true); }); await p.waitForTimeout(1200);
    const f = await p.evaluate(() => ({ near: !!document.querySelector('[name=near_m]'), fam: !!document.querySelector('[name=fam_min]'), test: !!document.querySelector('#testCard') }));
    if (scheme === 'light') ok(f.near && f.fam && f.test, 's1', 'settings: distance, ChopPoolers and Test vendor cards', JSON.stringify(f));
    await p.locator('#testCard').scrollIntoViewIfNeeded(); await p.screenshot({ path: `/tmp/set67-${scheme}.png` });
    if (scheme === 'light') {
      await p.fill('[name=near_m]', '600'); await p.fill('[name=fam_min]', '2');
      await p.locator('[name=near_m]').evaluate(e => e.closest('form').requestSubmit()); await p.waitForTimeout(1000);
      ok(await p.evaluate(() => S.settings.near_m === 600 && S.settings.fam_min === 2), 's2', 'saved');
      await p.fill('[name=near_m]', '10'); await p.locator('[name=near_m]').evaluate(e => e.closest('form').requestSubmit()); await p.waitForTimeout(600);
      ok(/50 to 5000/.test(await txt(p, '.setform [data-err]')), 's3', 'checks the distance', await txt(p, '.setform [data-err]'));
      // mark a vendor and a building as test (as the switches do), then order as the team
      const ids = await p.evaluate(async () => { const k = S.admin.kitchens.find(k => k.active && !k.added_by_customer), x = S.admin.sites.find(x => x.active && x.id !== 's1');
        await api.updateKitchen(k.id, { is_test: true }); await api.updateSite(x.id, { is_test: true }); Object.assign(S, await api.load()); return { k: k.id, x: x.id, kn: k.public_name }; });
      await p.evaluate(() => { S.adminTab = 'menus'; S.adminSub.menus = 'list'; renderAdmin(true); }); await p.waitForTimeout(900);
      ok(/Test/.test(await txt(p, `[data-kitchen="${ids.k}"] summary`)), 't1', 'vendor shows a Test badge');
      await p.locator(`[data-kitchen="${ids.k}"] summary`).click(); await p.waitForTimeout(300);
      ok(await p.locator(`[data-kitchen="${ids.k}"] [data-f="is_test"]`).isChecked(), 't2', 'Test vendor switch is on');
      await p.locator(`[data-kitchen="${ids.k}"]`).scrollIntoViewIfNeeded(); await p.screenshot({ path: `/tmp/vtest67.png` });
      // customer side at the test building
      await p.evaluate(() => { location.hash = ''; }); await p.waitForTimeout(1500); await signIn(p); await p.waitForTimeout(800);
      await p.evaluate(x => setSite(x), ids.x); await p.waitForTimeout(1500);
      const vis = await p.evaluate(k => ({ here: menusHere().map(m => m.id), eyebrow: document.querySelector('#famEyebrow').textContent }), ids.k);
      ok(vis.here.length === 1 && vis.here[0] === ids.k, 't3', 'test building lists only the test vendor', JSON.stringify(vis.here));
      ok(/Test building/.test(vis.eyebrow), 't4', 'header says Test building', vis.eyebrow);
      await p.evaluate(k => openOrder(k), ids.k); await p.waitForTimeout(900);
      const co = await p.evaluate(() => ({ note: (document.querySelector('#orderForm') || document.body).innerText.includes('Test order'), pay: document.querySelector('#payPart').classList.contains('hidden'), sub: document.querySelector('#totSub').textContent }));
      ok(co.note && co.pay && /no payment/.test(co.sub), 't5', 'checkout: test order, no payment', JSON.stringify(co));
      await p.screenshot({ path: `/tmp/checkout67.png` });
      await p.click('#submitBtn'); await p.waitForTimeout(1800);
      const o = await p.evaluate(async k => { const d = await api.adminData(S.date); return { real: d.orders.filter(o => o.kitchen_id === k).length, test: d.test.orders.length, paid: d.test.orders.every(o => o.status === 'paid'), pools: d.test.pools.length }; }, ids.k);
      ok(o.real === 0 && o.test >= 1 && o.paid && o.pools >= 1, 't6', 'order placed as paid test order, kept out of the team lists', JSON.stringify(o));
      await p.evaluate(() => { location.hash = '#admin'; }); await p.waitForTimeout(1200);
      await p.evaluate(() => { S.adminTab = 'menus'; S.adminSub.menus = 'rules'; renderAdmin(true); }); await p.waitForTimeout(1200);
      ok(/1 meal|meals/.test(await txt(p, '#testCard')), 't7', 'Test vendor card lists the test pool', await txt(p, '#testCard'));
      await p.locator('#testCard').scrollIntoViewIfNeeded(); await p.screenshot({ path: `/tmp/testcard67.png` });
      await p.click('[data-act="test-clear"]'); await p.waitForTimeout(400); await p.click('#yesRemove'); await p.waitForTimeout(1200);
      const c = await p.evaluate(async () => (await api.adminData(S.date)).test.orders.length);
      ok(c === 0, 't8', 'Clear test data removes them', c);
    }
    console.log(scheme, 'errors', p.errs); await p.context().close(); }
  await b.close(); })();
