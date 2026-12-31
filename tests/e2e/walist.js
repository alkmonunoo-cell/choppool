// update 66: the vendor's WhatsApp messages (the pure part of supabase/functions/sms/index.ts), no network.
// node tests/e2e/walist.js   (needs the typescript package: /opt/node22/lib/node_modules/typescript or ./node_modules)
const fs = require("fs"), path = require("path");
let ts; try { ts = require("typescript"); } catch (_) { ts = require("/opt/node22/lib/node_modules/typescript"); }
const src = fs.readFileSync(process.env.SMS_TS || path.join(__dirname, "../../supabase/functions/sms/index.ts"), "utf8");
const a = src.indexOf("// ---------- vendor day on WhatsApp: the messages"), b = src.indexOf("// ---------- end of vendor day messages");
const js = ts.transpileModule(src.slice(a, b), { compilerOptions: { target: "es2022", module: "commonjs" } }).outputText;
const M = new Function(js + "\nreturn { buildingBlocks, summaryBlock, singleBlock, outItems, closedLine, chunks, enc, dec, intent, title, inOrder };")();
const errors = [], ok = (c, m) => { if (!c) errors.push(m); console.log((c ? "ok   " : "FAIL ") + m); };
const o = (code, item, price, extras = [], qty = 1, more = {}) => ({ id: "o" + code + item, code, qty, item_name: item, unit_price: price, quote_price: null,
  addons_total: extras.reduce((t, x) => t + (x.price || 0) * (x.qty || 1), 0), addons: extras, note: null, special_request: null, status: "paid", paid: true, created_at: "2026-12-16T09:0" + code.slice(-1) + ":00Z", ...more });
const pools = [
  { id: "p2", seq: 1, status: "collecting", site: "Ridge Hostel", orders: [o("301", "Jollof", 40), o("302", "Jollof", 40, [{ name: "Extra fish", price: 15 }])] },
  { id: "p1", seq: 1, status: "collecting", site: "Heritage Tower", orders: [o("211", "Jollof", 40, [{ name: "Extra fish", price: 15 }]), o("212", "Waakye", 35, [{ name: "No shito", price: 0 }], 1, { note: "less pepper" }),
    o("213", "Jollof", 40, [{ name: "Egg", price: 5 }]), o("214", "Waakye", 35, [], 1, { status: "pending", paid: false })] },
  { id: "p3", seq: 2, status: "waiting", site: "Airport City", orders: [o("401", "Jollof", 40)] }];
pools[0].orders.forEach(x => { x.created_at = "2026-12-16T10:00:00Z"; });
const sh = [{ order_id: "o212Waakye", kind: "addon", name: "Wele", status: "swapped", swap_to: "Egg", credited: null }];
const B = M.buildingBlocks(pools, sh, "12:00");
ok(B.length === 2 && B[0].pool === "p1" && B[1].pool === "p2", "one message per building, pickup order, waiting pools left out");
ok(B[0].text.includes("*Heritage Tower* · ready by 12:00 pm") && B[0].text.includes("3 packs · 3 meals"), "building header: name, ready time, packs");
ok(B[0].text.includes("*211* · Jollof 40 + Extra fish 15 = *GHS 55.00*"), "pack line with each price");
ok(B[0].text.includes("Waakye 35 + No shito = *GHS 35.00*\n   _Note: less pepper_"), "free extras show no price; notes shown");
ok(!B[0].text.includes("214"), "unpaid orders not on the list");
ok(B[0].text.includes("↪ Pack Egg instead of Wele"), "swaps flagged on the pack");
ok(B[0].text.includes("Heritage Tower: *GHS 135.00*") && B[0].canPack, "building subtotal and Packed button");
const S = M.summaryBlock(pools, { food: 230, fee: 11.5, short: 0, receive: 218.5 }, "2026-12-16");
ok(S.text.includes("5 meals · 2 buildings") && S.text.includes("Jollof × 4 (40 each) = 160") && S.text.includes("Waakye × 1 (35 each) = 35"), "cook totals: count × price");
ok(S.text.includes("Extra fish × 2 (15 each) = 30") && S.text.includes("No shito × 1"), "extras totals");
ok(S.text.includes("ChopPool fee: −GHS 11.50") && S.text.includes("*You receive: GHS 218.50*") && !S.text.includes("didn't have"), "money; no deduction line at zero");
ok(S.text.endsWith("All set? Confirm to let customers know you're packing.") && S.canConfirm && S.canOut, "confirm step last");
const S0 = M.summaryBlock(pools, { food: 230, fee: 0, short: 5, receive: 225 }, "2026-12-16");
ok(S0.text.includes("No ChopPool fee today") && S0.text.includes("Items you didn't have: −GHS 5.00"), "no fee / deduction lines");
const acc = pools.map(p => ({ ...p, status: p.status === "collecting" ? "accepted" : p.status }));
const S2 = M.summaryBlock(acc, { food: 230, fee: 0, short: 0, receive: 230 }, "2026-12-16");
ok(!S2.canConfirm && S2.canOut && S2.text.includes("Batch confirmed ✓"), "after confirm: no Confirm button");
const rdy = pools.map(p => ({ ...p, status: p.status === "collecting" ? "ready" : p.status }));
ok(M.buildingBlocks(rdy, [], "12:00").every(b => !b.canPack && b.text.includes("✓ Packed")), "packed buildings: no button");
const X = M.outItems(pools);
ok(X[0].dish === "Jollof" && X[0].orders === 4 && X.some(x => x.addon === "Extra fish" && x.orders === 2) && !X.some(x => x.addon === "No shito"), "out-of list: dishes and paid extras only");
ok(M.closedLine(pools) === "Heritage Tower: Jollof × 2, Waakye × 1 (+ Extra fish × 1, Egg × 1) · Ridge Hostel: Jollof × 2 (+ Extra fish × 1)", "template line per building");
const big = { ...pools[1], orders: Array.from({ length: 60 }, (_, i) => o(String(500 + i), "Jollof", 40, [{ name: "Extra fish", price: 15 }, { name: "Egg", price: 5 }], 1, { note: "please pack with care" })) };
const BB = M.buildingBlocks([big], [], "12:00")[0], parts = M.chunks(BB.text);
ok(BB.text.length > 1000 && BB.short.length < 200 && parts.every(c => c.length <= 4000) && parts.join("\n") === BB.text, "long list splits under WhatsApp limits");
const id = M.enc({ k: "k1", d: "2026-12-16", i: "Kɔkɔnte", a: "Fish: big|1" });
ok(JSON.stringify(M.dec(id)) === JSON.stringify({ k: "k1", d: "2026-12-16", i: "Kɔkɔnte", a: "Fish: big|1" }) && /^[A-Za-z0-9_-]+$/.test(id), "button ids survive any name");
ok(M.intent("OK") === "list" && M.intent("See my orders") === "list" && M.intent("Okay!") === "list" && M.intent("confirm") === "confirm" && M.intent("Done") === "packed" && M.intent("yes") === "help" && M.intent("waakye finish") === "help", "typed replies");
ok(M.title("Extra fish (Jollof with shito)", 24).length === 24, "titles fit WhatsApp");
// One building: one message
const one = pools.filter((p) => p.id === "p1" || p.status === "waiting"), B1 = M.buildingBlocks(one, sh, "12:00"), S1 = M.summaryBlock(one, { food: 135, fee: 0, short: 0, receive: 135 }, "2026-12-16");
const O = M.singleBlock(B1[0], S1);
ok(O.text.startsWith("*ChopPool · ") && O.text.indexOf("*Heritage Tower* · ready by") < O.text.indexOf("*Cook in total*") && O.text.indexOf("*Cook in total*") < O.text.indexOf("*Today's money*"), "one building: title, packs, totals, money in one message");
ok(!O.text.includes("Heritage Tower: *GHS") && O.text.includes("Food: GHS 135.00"), "one building: no duplicate building total");
ok(O.pool === "p1" && O.canPack && O.short.startsWith("*Heritage Tower*"), "one building: Packed button and short form");
console.log("errors", errors);
