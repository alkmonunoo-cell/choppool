const { chromium, phone, ok, txt } = require('./h');
(async () => { const b = await chromium.launch();
for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-12-02T08:00:00Z', scheme });
  await p.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('fam@x.com', 'secret12', 'Ama Mensah'); await api.verifyCode('fam@x.com', '123456'); await refreshUser(); });
  const set = o => p.evaluate(o => { local.set('cp_fam', { site: S.siteId, uid: S.user.id, members: 36, at: Date.now(), ...o }); renderFam(); }, o);
  const toastTxt = () => p.evaluate(() => [...document.querySelectorAll('.toast, #toast')].map(x => x.innerText).join(' '));
  await set({ saved: 74, month: 16.5, last_month: 57.5, month_key: '2026-12' });   // first look: no toast
  await p.waitForTimeout(300);
  ok(!/as a ChopPooler/.test(await toastTxt()), 'm1', scheme + ' first look: no toast');
  await p.evaluate(() => setTab('wallet')); await p.waitForTimeout(900);
  ok(/You've saved GHS 16\.50 this month as a ChopPooler/.test(await txt(p, '.wcard')), 'm2', scheme + ' this month on the wallet card', await txt(p, '.wcard'));
  await p.locator('.wcard').screenshot({ path: `/tmp/fam62-${scheme}.png` });
  await set({ saved: 74, month: 0, last_month: 57.5, month_key: '2026-12' });
  ok(/You saved GHS 57\.50 last month as a ChopPooler/.test(await txt(p, '.wcard')), 'm3', scheme + ' nothing yet this month: last month');
  await set({ saved: 74, month: 0, last_month: 0, month_key: '2026-12' });
  ok(!/ChopPooler/.test(await txt(p, '.wcard')), 'm4', scheme + ' nothing either month: no line');
  // new month: toast once
  await set({ saved: 90, month: 0, last_month: 16.5, month_key: '2027-01' });
  let t = ''; for (let i = 0; i < 10 && !/ChopPooler/.test(t); i++) { await p.waitForTimeout(100); t = await toastTxt(); }
  ok(/You saved GHS 16\.50 last month as a ChopPooler/.test(t), 'm5', scheme + ' new month: one toast', t);
  ok(await p.evaluate(() => local.get('cp_fam_mo_' + S.user.id) === '2027-01'), 'm6', scheme + ' shown once per month');
  ok(!p.errs.length, 'm7', scheme + ' no errors', p.errs.join('|'));
  await p.context().close(); }
await b.close(); })();
