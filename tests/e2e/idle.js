const { chromium, phone, ok, txt } = require('./h');
(async () => { const b = await chromium.launch();
const p = await phone(b, { time: '2026-12-02T08:00:00Z' });
await p.goto('http://localhost:8766/index.html#admin'); await p.waitForTimeout(2000);
await p.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('boss@x.com', 'secret12', 'Boss'); await api.verifyCode('boss@x.com', '123456'); await refreshUser(); await viewAdmin(); });
await p.waitForTimeout(1200);
ok(!!(await p.$('[data-atab]')) && !!(await p.evaluate(() => S.adminTimer)), 'i1', 'team screens open, timer running');
// a fresh tap counts as activity
await p.click('[data-atab="vendors"]').catch(() => p.click('[data-atab]:nth-child(2)')); await p.waitForTimeout(600);
const t1 = await p.evaluate(() => S.adminTab);
ok(t1 !== 'dash' && await p.evaluate(() => !!S.user), 'i2', 'normal tap works', t1);
// the phone sleeps for 2 hours without the page reloading
await p.evaluate(() => { S.adminSeen = Date.now() - 2 * 3600e3; local.set('cp_admin_seen', S.adminSeen); });
await p.clock.fastForward('02:00:00'); await p.evaluate(() => { S.adminSeen = Date.now() - 2 * 3600e3; local.set('cp_admin_seen', S.adminSeen); });
const before = await p.evaluate(() => S.adminTab);
await p.click('[data-atab="dash"]').catch(() => {}); await p.waitForTimeout(800);
const r = await p.evaluate(() => ({ tab: S.adminTab, user: !!S.user, timer: !!S.adminTimer, toast: [...document.querySelectorAll('.toast, #toast')].map(x => x.innerText).join(' ') }));
ok(r.tab === before && /without activity/.test(r.toast), 'i3', 'first tap after sleeping: no change, signed out', JSON.stringify(r));
// the check used before anything is drawn
const ex = await p.evaluate(() => { const r = []; local.set('cp_admin_since', Date.now()); local.set('cp_admin_seen', Date.now() - 3 * 3600e3); r.push(adminExpired());
  local.set('cp_admin_seen', Date.now() - 60e3); r.push(adminExpired()); local.set('cp_admin_since', Date.now() - 13 * 3600e3); r.push(adminExpired()); return r; });
ok(/15 minutes without activity/.test(ex[0]) && ex[1] === '' && /12 hours/.test(ex[2]), 'i4', 'opening after the limit signs out before drawing; recent use stays in', JSON.stringify(ex));
ok(!p.errs.length, 'i5', 'no errors', p.errs.join('|'));
await b.close(); })();
