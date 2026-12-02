const { chromium, phone, ok, txt } = require('./h');
(async () => { const b = await chromium.launch();
for (const [scheme, vw] of [['light', 390], ['dark', 390], ['light', 1280]]) {
  const p = await phone(b, { time: '2026-12-02T10:00:00Z', scheme, viewport: { width: vw, height: 900 }, hash: '#admin' });
  await p.waitForTimeout(1500);
  await p.evaluate(() => { S.adminTab = 'team'; S.adminSub.team = 'accounts'; renderAdmin(true); }); await p.waitForTimeout(1200);
  const t = await txt(p, '#growth');
  ok(/New sign-ups per week/.test(t) && /6 this week · 17 last week · 49 in 4 weeks/.test(t), 'g1', scheme + vw + ' chart and summary', t.slice(0, 120));
  ok(await p.locator('.gr-bar').count() === 12, 'g2', scheme + vw + ' 12 weeks');
  await p.locator('.gr-bar').nth(10).click(); await p.waitForTimeout(300);
  ok(/17 new sign-ups/.test(await txt(p, '#grTip')), 'g3', scheme + vw + ' tap a bar shows the week', await txt(p, '#grTip'));
  await p.clock.runFor(1500); await p.waitForTimeout(300); await p.locator('#growth').screenshot({ path: `/tmp/growth-${scheme}-${vw}.png` });
  ok(!p.errs.length, 'g4', scheme + vw + ' no errors', p.errs.join('|'));
  await p.context().close(); }
await b.close(); })();
