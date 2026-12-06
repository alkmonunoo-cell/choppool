const { chromium, phone, ok, txt } = require('./h');
(async () => { const b = await chromium.launch();
for (const scheme of ['light', 'dark']) {
  // wallet balances download
  const p = await phone(b, { time: '2026-12-06T08:00:00Z', scheme });
  await p.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('w@x.com', 'secret12', 'Esi W'); await api.verifyCode('w@x.com', '123456'); await refreshUser(); });
  await p.evaluate(() => { location.hash = '#admin'; }); await p.waitForTimeout(1500);
  await p.evaluate(() => { S.adminTab = 'today'; S.adminSub = S.adminSub || {}; S.adminSub.today = 'wallets'; renderAdmin(true); }); await p.waitForTimeout(1000);
  ok(!!(await p.$('#wbGo')), 'w1', scheme + ' download balances is there');
  await p.fill('#wbDay', '2026-12-06');
  const [dl] = await Promise.all([p.waitForEvent('download'), p.click('#wbGo')]);
  const path = await dl.path(), csv = require('fs').readFileSync(path, 'utf8');
  ok(dl.suggestedFilename() === 'wallet-balances-2026-12-06.csv' && /^Day,Name,Email,Phone,Opening balance,Added,Used,Closing balance/.test(csv) && /Total owed to customers/.test(csv), 'w2', scheme + ' CSV file', csv.split('\n').slice(0, 3).join(' | '));
  ok(/owed to customers at the end of/.test(await txt(p, '#wbState')), 'w3', scheme + ' summary line', await txt(p, '#wbState'));
  await p.locator('#wbGo').evaluate(e => e.closest('.card').scrollIntoView()); await p.clock.runFor(1200); await p.waitForTimeout(300);
  await p.locator('#wbGo').evaluate(e => e.closest('.card').id = 'wbCard'); await p.locator('#wbCard').screenshot({ path: `/tmp/wb-${scheme}.png` });
  ok(!p.errs.length, 'w4', scheme + ' no errors', p.errs.join('|')); await p.context().close();
  // year card
  const q = await phone(b, { time: '2026-12-21T08:00:00Z', scheme });
  await q.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('y@x.com', 'secret12', 'Kofi Y'); await api.verifyCode('y@x.com', '123456'); await refreshUser();
    const a = await api.placeOrder({ site: S.siteId, item: 'i2', qty: 2, name: 'Kofi', phone: '0240000777', ref: '51234567811' }); await api.updateOrder(a.id, { status: 'paid' }); });
  await q.evaluate(() => { location.hash = ''; }); await q.waitForTimeout(500); await q.evaluate(() => renderYear()); await q.waitForTimeout(800);
  const y = await txt(q, '#yearCard');
  ok(/Your 2026 with ChopPool/i.test(y) && /2\s*meals/.test(y) && /Favourite vendor/.test(y), 'y1', scheme + ' year card shows', y.replace(/\s+/g, ' ').slice(0, 200));
  await q.locator('#yearCard').scrollIntoViewIfNeeded(); await q.clock.runFor(1200); await q.waitForTimeout(300); await q.locator('#yearCard').screenshot({ path: `/tmp/year-${scheme}.png` });
  await q.click('#ycX'); await q.clock.runFor(500); await q.waitForTimeout(300); await q.evaluate(() => renderYear()); await q.waitForTimeout(300);
  ok(!(await txt(q, '#yearCard')), 'y2', scheme + ' closed stays closed');
  ok(!q.errs.length, 'y3', scheme + ' no errors', q.errs.join('|')); await q.context().close();
  // outside the window: nothing
  const r = await phone(b, { time: '2026-12-10T08:00:00Z', scheme });
  await r.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('z@x.com', 'secret12', 'Z'); await api.verifyCode('z@x.com', '123456'); await refreshUser(); await renderYear(); });
  ok(!(await txt(r, '#yearCard')), 'y4', scheme + ' 10 Dec: no card yet'); await r.context().close();
}
await b.close(); })();
