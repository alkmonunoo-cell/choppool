const { chromium, phone, ok } = require('./h');
(async () => { const b = await chromium.launch();
  for (const scheme of ['light', 'dark']) {
  const p = await phone(b, { time: '2026-11-09T09:00:00Z', scheme });
  await p.evaluate(() => { S.settings.tester_terms_on = false; }); await p.waitForTimeout(300);
  // 1. customer vendor page: section headings, no chips with 2 sections
  await p.evaluate(() => openVendor('k1')); await p.waitForTimeout(800);
  const h = await p.evaluate(() => [...document.querySelectorAll('#vpBody .vcat')].map(x => x.textContent));
  ok(h.includes('Rice meals') && h.includes('Local dishes'), 'm1b', scheme + ': section headings show', h.join(' | '));
  ok(await p.locator('.vjump').count() === 0, 'm2', 'no jump chips for 2 sections');
  // 3 sections -> chips, tap scrolls
  await p.evaluate(() => { const ds = S.items.filter(i => i.kitchen_id === 'k1'); ds[0].section = 'Starters'; drawVendor(); }); await p.waitForTimeout(400);
  ok(await p.locator('.vjump button').count() === 3, 'm3', 'jump chips for 3+ sections', await p.locator('.vjump').innerText().catch(() => ''));
  await p.screenshot({ path: `/tmp/e2e/m69-vp-${scheme}.png` });
  const y0 = await p.evaluate(() => $('#vpage').scrollTop);
  await p.locator('.vjump button', { hasText: 'Local dishes' }).click(); await p.waitForTimeout(900);
  ok(await p.evaluate(() => $('#vpage').scrollTop) > y0, 'm4', 'tapping a chip goes to that section');
  await p.evaluate(() => { closeVendor && closeVendor(); }).catch(() => {});
  if (scheme === 'dark') { await p.close(); continue; }
  // 2. vendor's own menu editor: section field, Add dish keeps the last section, save keeps it
  await p.evaluate(() => location.hash = '#kitchen-demok1'); await p.waitForTimeout(1600);
  const ed = await p.evaluate(() => { const r = document.querySelector('[data-medit^="vendor:"]'); if (!r) return null; return [...r.querySelectorAll('[data-f=section]')].map(x => x.value); });
  ok(ed && ed.includes('Rice meals'), 'm5', 'vendor menu shows each dish\'s section', JSON.stringify(ed));
  const r6 = await p.evaluate(async () => { const r = document.querySelector('[data-medit^="vendor:"]'); r.querySelector('[data-madd]').click(); await new Promise(z => setTimeout(z, 100));
    const last = [...r.querySelectorAll('.mdish')].pop(); const sec = last.querySelector('[data-f=section]').value;
    r.querySelectorAll('[data-f=section]')[0].value = 'Mains'; last.remove(); r.querySelector('[data-msave]').click(); await new Promise(z => setTimeout(z, 900));
    return { sec, saved: S.items ? null : null, demo: (await api.kitchenView('demok1', today())).menu.map(m => m.section) }; });
  ok(r6.sec === 'Local dishes', 'm6', '+ Add dish takes the last dish\'s section', r6.sec);
  ok(r6.demo.includes('Mains'), 'm7', 'Save menu keeps sections', JSON.stringify(r6.demo));
  // 3. menu photo: headings in the check list, sections arrive in the editor
  const r8 = await p.evaluate(async () => { const r = document.querySelector('[data-medit^="vendor:"]'); menuDrop = new File([Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='), c => c.charCodeAt(0))], 'm.png', { type: 'image/png' });
    r.querySelector('[data-mscan]').click(); await new Promise(z => setTimeout(z, 1800));
    const heads = [...document.querySelectorAll('#sheet .scansec')].map(x => x.textContent); document.querySelectorAll('#sheet .scanrow input[type=checkbox]').forEach(c => { c.checked = true; c.dispatchEvent(new Event('change', { bubbles: true })); });
    document.querySelector('#scanAdd').click(); await new Promise(z => setTimeout(z, 400));
    return { heads, secs: [...r.querySelectorAll('.mdish.scanned [data-f=section]')].map(x => x.value) }; });
  ok(r8.heads.join() === 'Rice meals,Local dishes', 'm8', 'menu photo groups dishes under its headings', JSON.stringify(r8.heads));
  ok(r8.secs.includes('Local dishes') && r8.secs.includes('Rice meals'), 'm9', 'scanned dishes keep their sections', JSON.stringify(r8.secs));
  await p.screenshot({ path: '/tmp/e2e/m69-editor.png', fullPage: false });
  // 4. test vendor tag
  const r10 = await p.evaluate(async () => { location.hash = '#home'; await new Promise(z => setTimeout(z, 500)); const k = S.menus.find(k => k.id === 'k2') || S.kitchens?.find(k => k.id === 'k2'); k.is_test = true;
    (typeof renderHome === "function") && renderHome(); await new Promise(z => setTimeout(z, 300)); openVendor('k2'); await new Promise(z => setTimeout(z, 600));
    return (document.querySelector('#vpage h1') || {}).innerText || ''; });
  ok(/Test · team only/.test(r10), 'm10', 'test vendor is tagged on its page', r10);
  await p.screenshot({ path: '/tmp/e2e/m69-test.png' });
  console.log(p.errs); }
  await b.close(); })();
