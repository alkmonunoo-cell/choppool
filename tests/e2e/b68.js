const { chromium, phone, ok, txt } = require('./h');
const signIn = p => p.evaluate(async () => { S.settings.tester_terms_on = false; await api.signUp('b68@x.com', 'secret12', 'Ama Mensah'); await api.verifyCode('b68@x.com', '123456'); await refreshUser(); setTab('home'); });
(async () => { const b = await chromium.launch();
 for (const scheme of ['light', 'dark']) {
  let p = await phone(b, { time: '2026-11-09T09:00:00Z', scheme }); await signIn(p); await p.waitForTimeout(1000);
  const s1 = await p.evaluate(() => { const x = S.sites.find(hasPin); return { id: x.id, name: x.name, lat: x.lat, lng: x.lng }; });
  // 1. nothing filled: button waits, says what's missing
  await p.evaluate(() => openRequestSite(null)); await p.waitForTimeout(800);
  const a = await p.evaluate(() => ({ dis: document.querySelector('#bGo').disabled, need: document.querySelector('#bNeed').textContent, btn: document.querySelector('#bGo').textContent, sub: document.querySelector('#sheet').innerText }));
  if (scheme === 'light') { ok(a.dis && /drop a pin/.test(a.need) && /building's name/.test(a.need) && /dropped/.test(a.need), 'b1', 'button waits for pin, name and drop point', a.need);
    ok(a.btn === 'Add building' && /live straight away/.test(a.sub) && !/We check every request/.test(a.sub), 'b2', '"Add building", live straight away', a.btn); }
  // 2. similar name suggested
  const first = s1.name.split(',')[0].split(' ')[0];
  await p.fill('#bName', first.slice(0, -1) + 'x ' + 'Annex'); await p.waitForTimeout(300);
  await p.fill('#bName', first); await p.waitForTimeout(300);
  const sg = await txt(p, '#bSugg');
  if (scheme === 'light') ok(sg.includes(s1.name.split(',')[0]) && /Use this/.test(sg), 'b3', 'similar name suggested', sg);
  await p.fill('#bName', 'Zebra Crossing Plaza'); await p.waitForTimeout(300);
  if (scheme === 'light') ok(!(await txt(p, '#bSugg')), 'b4', 'no suggestion for an unrelated name');
  await p.evaluate(() => closeSheet()); await p.waitForTimeout(300);
  // 3. a building within 80 m: asks first; "No, it's different" adds it
  await p.evaluate(s => openRequestSite({ lat: s.lat + 0.0003, lng: s.lng }), s1); await p.waitForTimeout(900);
  await p.fill('#bName', 'Brand New Tower'); await p.fill('#bDrop', 'Front gate'); await p.waitForTimeout(200);
  if (scheme === 'light') ok(!(await p.evaluate(() => document.querySelector('#bGo').disabled)), 'b5', 'button ready once pin, name and drop point are in');
  await p.click('#bGo'); await p.waitForTimeout(600);
  const q = await txt(p, '#bSame');
  if (scheme === 'light') ok(/Is it the same building\?/.test(q) && q.includes(s1.name.split(',')[0]) && /No, it's different/.test(q), 'b6', 'asks "Same building?"', q);
  await p.screenshot({ path: `/tmp/b68-same-${scheme}.png` });
  const before = await p.evaluate(() => S.sites.length);
  await p.click('#bDiff'); await p.waitForTimeout(1500);
  const after = await p.evaluate(() => ({ n: S.sites.length, cur: siteOf(S.siteId).name, title: (document.querySelector('#sheetTitle') || {}).textContent }));
  if (scheme === 'light') ok(after.n === before + 1 && after.cur === 'Brand New Tower', 'b7', '"No, it\'s different" adds the new building', JSON.stringify(after));
  await p.evaluate(() => closeSheet()); await p.waitForTimeout(300);
  // "Yes, use it" picks the existing one
  await p.evaluate(s => openRequestSite({ lat: s.lat + 0.0002, lng: s.lng }), s1); await p.waitForTimeout(900);
  await p.fill('#bName', 'Another Name'); await p.fill('#bDrop', 'Gate'); await p.click('#bGo'); await p.waitForTimeout(500);
  await p.click('#bSame [data-use]'); await p.waitForTimeout(1000);
  if (scheme === 'light') ok(await p.evaluate(id => S.siteId === id || (siteOf(S.siteId).name === 'Brand New Tower'), s1.id), 'b8', '"Yes, use it" picks it');
  console.log(scheme, 'errors', p.errs); await p.context().close();
  // 4. team: pins required; vendor link sent automatically
  p = await phone(b, { time: '2026-11-09T09:00:00Z', scheme, hash: '#admin', viewport: { width: 390, height: 900 } }); await p.waitForTimeout(1200);
  await p.evaluate(() => { S.adminTab = 'buildings'; renderAdmin(true); }); await p.waitForTimeout(900);
  await p.evaluate(() => document.querySelector('[data-add]').click()); await p.waitForTimeout(1000);
  await p.fill('#nsName', 'Pinless Place'); await p.fill('#nsDrop', 'Lobby'); await p.locator('#nsName').evaluate(e => e.closest('form').requestSubmit()); await p.waitForTimeout(600);
  const e1 = await txt(p, 'form[data-form="site"] [data-err]');
  if (scheme === 'light') ok(/pin on the map/.test(e1), 'b9', 'team: building needs a pin', e1);
  await p.evaluate(() => { S.adminTab = 'menus'; S.adminSub.menus = 'list'; renderAdmin(true); }); await p.waitForTimeout(900);
  const kid = await p.evaluate(() => (S.admin.kitchens.find(k => k.whatsapp && !k.setup_status) || {}).id);
  await p.evaluate(id => { const d = document.querySelector(`[data-kitchen="${id}"]`); d.open = true; d.querySelector('[data-act="kitchen-send"]').click(); }, kid); await p.waitForTimeout(700);
  const ts = await p.evaluate(() => [...document.querySelectorAll('.toast, #toast')].map(x => x.innerText).join(' '));
  if (scheme === 'light') ok(/Link sent to 0\d\d \d\d\d \d\d\d\d on WhatsApp/.test(ts), 'b10', 'vendor link sent from the ChopPool number', ts);
  await p.evaluate(() => { S.adminTab = 'menus'; S.adminSub.menus = 'list'; renderAdmin(true); }); await p.waitForTimeout(700);
  await p.evaluate(() => document.querySelector('[data-add]').click()); await p.waitForTimeout(1000);
  await p.fill('#nkName', 'Pinless Kitchen'); await p.fill('#nkPub', 'Pinless'); await p.locator('#nkName').evaluate(e => e.closest('form').requestSubmit()); await p.waitForTimeout(600);
  const e2 = await txt(p, 'form[data-form="kitchen"] [data-err]');
  if (scheme === 'light') ok(/where they cook on the map/.test(e2), 'b11', 'team: vendor needs a pin', e2);
  console.log(scheme, 'errors', p.errs); await p.context().close();
  // 5. menu photo: drop on the box; setup link works without signing in
  p = await phone(b, { time: '2026-11-09T09:00:00Z', scheme, hash: '#kitchen-demok1', viewport: { width: 1280, height: 900 } }); await p.waitForTimeout(1500);
  await p.evaluate(() => { S.settings.tester_terms_on = false; location.hash = '#home'; }); await p.waitForTimeout(700); await p.evaluate(() => { location.hash = '#kitchen-demok1'; }); await p.waitForTimeout(1800);
  const got = await p.evaluate(async () => { let tok = 'none'; api.scanMenu = async (img, t) => { tok = t; return { dishes: [{ name: 'Test dish', price: 20 }] }; };
    const z = document.querySelector('.mscan'); if (!z) return { z: false };
    const hint = [...document.styleSheets].some(ss => { try { return [...ss.cssRules].some(r => /drag a photo/.test(r.cssText)); } catch (e) { return false; } }) ? 'drag a photo' : 'none';
    const dt = new DataTransfer(); const png = Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='), c => c.charCodeAt(0));
    dt.items.add(new File([png], 'menu.png', { type: 'image/png' }));
    z.dispatchEvent(new DragEvent('dragover', { dataTransfer: dt, bubbles: true, cancelable: true })); const lit = z.classList.contains('dropping');
    z.dispatchEvent(new DragEvent('drop', { dataTransfer: dt, bubbles: true, cancelable: true })); await new Promise(r => setTimeout(r, 1500));
    return { z: true, hint, lit, tok, sheet: (document.querySelector('#sheet') || {}).innerText || '' }; });
  if (scheme === 'light') ok(got.z && /drag a photo/.test(got.hint) && got.lit && /We found 1 dish/.test(got.sheet) && got.tok === 'demok1', 'b12', 'menu photo dropped on the box is read with her link', JSON.stringify({ ...got, sheet: got.sheet.slice(0, 40) }));
  await p.screenshot({ path: `/tmp/b68-drop-${scheme}.png` });
  const setupTok = await p.evaluate(async () => { closeSheet(); local.set('cp_vendor', { token: 'demok1', name: 'x' }); location.hash = '#vendor'; await new Promise(r => setTimeout(r, 300));
    let tok = 'none'; api.scanMenu = async (img, t) => { tok = t; return { dishes: [] }; }; const root = document.createElement('div'); root.dataset.medit = 'setup';
    menuDrop = new File([Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='), c => c.charCodeAt(0))], 'm.png', { type: 'image/png' }); startMenuScan(root); await new Promise(r => setTimeout(r, 800)); return tok; });
  if (scheme === 'light') ok(setupTok === 'demok1', 'b13', 'setup from the invite link sends her link (no sign-in)', setupTok);
  console.log(scheme, 'errors', p.errs); await p.context().close(); }
 await b.close(); })();
