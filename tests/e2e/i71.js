const { chromium, ok } = require('./h');
// Albert's December 2026 figures, fed to both versions' income statement
const DEC = { days: [{ day: '2026-12-15', service: 16, vendor_fee: 0, delivery_in: 207, trips_riders: 30, trips_apps: 28, cashback: 137, credits: 12, recovered: 12, paystack_fees: 0 }] };
const NOV = { days: [{ day: '2026-11-15', service: 28, vendor_fee: 1.48, delivery_in: 277, trips_riders: 40, trips_apps: 31, cashback: 202, credits: -10, recovered: 0, paystack_fees: 5.29 }] };
const COSTS = [{ id: 'c1', cost_date: '2026-12-10', category: 'Software & hosting', amount: 88.46, treatment: 'expense' }, { id: 'c2', cost_date: '2026-11-10', category: 'Software & hosting', amount: 11.70, treatment: 'expense' }];
const lines = async (url, scheme) => { process.env.CP_URL = url; delete require.cache[require.resolve('./h')]; const { phone } = require('./h');
  const b = await chromium.launch(), p = await phone(b, { time: '2026-12-31T13:00:00Z', hash: '#admin', scheme }); await p.waitForTimeout(1200);
  const r = await p.evaluate(([D, N, C]) => { const P = pnlCompute(D, C, '2026-12-01', '2026-12-31'), Q = pnlCompute(N, C, '2026-11-01', '2026-11-30');
    return { dec: pnlLines(P).filter(x => x[2] !== undefined).map(x => [x[1], x[2]]), nov: pnlLines(Q).filter(x => x[2] !== undefined).map(x => [x[1], x[2]]), revD: P.rev.total, grossD: P.gross }; }, [DEC, NOV, COSTS]);
  await b.close(); return r; };
(async () => {
  const N = await lines('http://localhost:8765/index.html', 'light'), O = await lines('' + (process.env.CP_BASE || 'http://localhost:8764/index.html') + '', 'light');
  const g = (L, l) => (L.find(x => x[0] === l) || [])[1];
  ok(g(O.dec, 'Total revenue') === 223 && g(O.dec, 'Gross profit') === 28 && g(O.dec, 'Net profit') === -60.46, 'i0', 'old version matches the screenshot (Dec)', JSON.stringify(O.dec));
  ok(g(O.nov, 'Total revenue') === 306.48 && g(O.nov, 'Net profit') === 26.49, 'i0b', 'old version matches the screenshot (Nov)');
  ok(g(N.dec, 'Gross profit') === 28 && g(N.dec, 'Net profit') === -60.46 && g(N.nov, 'Gross profit') === 38.19 && g(N.nov, 'Net profit') === 26.49, 'i1', 'profit unchanged both months');
  ok(g(N.dec, 'Delivery (after cashback)') === 70 && g(N.dec, 'Customer credits, net') === 0 && g(N.dec, 'Total revenue') === 86, 'i2', 'Dec revenue 86 (delivery 70 after cashback, credits net 0)', JSON.stringify(N.dec));
  ok(g(N.dec, 'Total direct costs') === -58, 'i3', 'Dec direct costs: trips only (58)');
  ok(g(N.nov, 'Total revenue') === 114.48 && g(N.nov, 'Customer credits, net') === 10, 'i4', 'Nov revenue 114.48; the +10 credit reversal shows as net credits', JSON.stringify(N.nov));
  console.log(JSON.stringify(N.dec));
})();
