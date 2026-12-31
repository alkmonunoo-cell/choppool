const { chromium, phone, ok } = require('./h');
(async () => { const b = await chromium.launch();
  for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-11-09T09:00:00Z', scheme });
  await p.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('a72@x.com', 'secret12', 'Albert'); await api.verifyCode('a72@x.com', '123456'); await refreshUser(); setTab('home'); });
  await p.waitForTimeout(600);
  // the team gives the building an area: customers see "Name · Area"
  await p.evaluate(async () => { await api.updateSite(S.siteId, { area: 'Cantonments' }); Object.assign(S, await api.load()); renderPools(); if (typeof renderHome === 'function') renderHome(); renderWhen(); });
  await p.waitForTimeout(500);
  const h = await p.evaluate(() => ({ head: ($('#placeName') || {}).innerText || '', parea: ($('#placeName .parea') || {}).innerText || '', chip: ($('.locname') || {}).innerText || '' }));
  ok(/· Cantonments/.test(h.parea) && /Cantonments/.test(h.chip), 'a1', scheme + ': header and chips show the area', JSON.stringify(h));
  await p.evaluate(() => window.scrollTo(0, 0)); await p.locator('#placeBtn').screenshot({ path: `/tmp/e2e/a72-head-${scheme}.png` }).catch(() => {});
  // adding a building: the area fills itself from the pin
  await p.evaluate(() => { window.areaAt = async () => 'Dzorwulu'; openRequestSite({ lat: 5.6100, lng: -0.2000 }, {}); }); await p.waitForTimeout(1500);
  ok(await p.evaluate(() => $('#bArea') && $('#bArea').value === 'Dzorwulu'), 'a2', scheme + ': area filled in from the pin');
  await p.fill('#bName', 'InvestCorp'); await p.fill('#bDrop', 'Reception');
  await p.locator('#bForm').screenshot({ path: `/tmp/e2e/a72-form-${scheme}.png` });
  await p.evaluate(() => $('#bForm').requestSubmit()); await p.waitForTimeout(1200);
  const s1 = await p.evaluate(() => { const x = S.sites.find(y => y.name === 'InvestCorp'); return x ? { id: x.id, area: x.area, label: sLabel(x), cur: S.siteId === x.id } : null; });
  ok(s1 && s1.area === 'Dzorwulu' && s1.label === 'InvestCorp · Dzorwulu' && s1.cur, 'a3', scheme + ': new building saved with its area and chosen', JSON.stringify(s1));
  // the same name 3 km away is another office
  const r2 = await p.evaluate(async () => { const r = await api.requestSite({ name: 'InvestCorp', drop_point: 'Front desk', lat: 5.6050, lng: -0.1710, area: 'Airport' }); return r; });
  ok(!r2.joined && r2.id !== s1.id, 'a4', scheme + ': same name far away is a different building', JSON.stringify(r2));
  const r3 = await p.evaluate(async () => api.requestSite({ name: 'investcorp', drop_point: 'Gate', lat: 5.6102, lng: -0.2001, force_new: true }));
  ok(r3.joined && r3.id === s1.id, 'a5', scheme + ': same name next door is the same building');
  // vendor page names the building with its area
  await p.evaluate(async () => { const a = await api.placeOrder({ site: 's1', item: 'i1', qty: 1, name: 'Ama', phone: '0244111201', ref: '5123456711' }); });
  const kv = await p.evaluate(async () => (await api.kitchenView('demok1', today())).pools.map(x => x.site));
  ok(kv.some(x => /· Cantonments$/.test(x)), 'a6', scheme + ': vendor page shows Name · Area', JSON.stringify(kv));
  console.log(p.errs); await p.close();
  // team screen: area on the building card, fill-in button
  const t = await phone(b, { time: '2026-11-09T09:00:00Z', hash: '#admin', scheme, viewport: { width: 420, height: 1000 } }); await t.waitForTimeout(1200);
  await t.evaluate(() => { window.areaAt = async () => 'Ridge'; S.adminTab = 'buildings'; renderAdmin(true); }); await t.waitForTimeout(1000);
  ok(await t.locator('[data-act="areas-fill"]').count() === 1, 'a7', scheme + ': team sees "Fill in from the map" for buildings without an area');
  await t.locator('[data-act="areas-fill"]').click(); await t.waitForTimeout(1500 + 1200 * 3);
  const filled = await t.evaluate(async () => (await api.adminData(today())).sites.filter(x => x.area).length);
  ok(filled >= 1, 'a8', scheme + ': areas filled in and saved', filled);
  const card = t.locator('details[data-site]').first(); await card.locator('summary').click(); await t.waitForTimeout(300);
  ok(await card.locator('[data-f="area"]').count() === 1, 'a9', scheme + ': area editable on the building card');
  console.log(t.errs); await t.close(); }
  await b.close(); })();
