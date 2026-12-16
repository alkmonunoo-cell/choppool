// update 66: the WhatsApp webhook end to end (signature, vendor buttons, typed replies) with a fake database and a fake WhatsApp.
// node tests/e2e/wahook.js
const fs = require("fs"), path = require("path"), crypto = require("crypto");
let ts; try { ts = require("typescript"); } catch (_) { ts = require("/opt/node22/lib/node_modules/typescript"); }
const src = fs.readFileSync(process.env.SMS_TS || path.join(__dirname, "../../supabase/functions/sms/index.ts"), "utf8");
const js = ts.transpileModule(src, { compilerOptions: { target: "es2022", module: "commonjs" } }).outputText;
const errors = [], ok = (c, m) => { if (!c) errors.push(m); console.log((c ? "ok   " : "FAIL ") + m); };
const ENV = { SUPABASE_URL: "https://db.test", SUPABASE_SERVICE_ROLE_KEY: "svc", WHATSAPP_TOKEN: "t", WHATSAPP_APP_SECRET: "appsecret", WHATSAPP_VERIFY_TOKEN: "vt" };
const today = new Date().toISOString().slice(0, 10);
// ---- fake data ----
const K = { id: "k1", token: "tok1", public_name: "Auntie Ama", delivery_mode: "rider" };
let pools, inbox, msglog, rpcs, sent, notified;
const o = (code, item, price, extras = []) => ({ id: "o" + code, code, qty: 1, item_name: item, unit_price: price, quote_price: null, addons_total: extras.reduce((t, x) => t + x.price, 0), addons: extras, note: null, special_request: null, status: "paid", paid: true, created_at: today + "T09:00:00Z" });
function reset() {
  pools = [{ id: "p1", kitchen_id: "k1", site_id: "s1", seq: 1, status: "collecting", site: "Heritage Tower", order_date: today, orders: [o("211", "Jollof", 40, [{ name: "Fish", price: 15 }]), o("212", "Waakye", 35)] },
           { id: "p2", kitchen_id: "k1", site_id: "s2", seq: 1, status: "collecting", site: "Ridge Hostel", order_date: today, orders: [o("301", "Jollof", 40)] }];
  inbox = new Set(); msglog = []; rpcs = []; sent = []; notified = [];
}
const sites = [{ id: "s1", name: "Heritage Tower" }, { id: "s2", name: "Ridge Hostel" }];
function rpc(name, a) {
  rpcs.push([name, a]);
  if (name === "wa_kitchens") return a.p_phone === "233244066001" ? [K] : [];
  if (name === "kitchen_view") return { pools: pools.map(p => ({ ...p })) };
  if (name === "kitchen_shortages") return { sold_out: [], shortages: [] };
  if (name === "kitchen_day_money") return { food: 130, fee: 0, short: 0, receive: 130 };
  if (name === "kitchen_update") { const p = pools.find(x => x.id === a.p_pool); p.status = a.p_status; return null; }
  if (name === "kitchen_unready") { const p = pools.find(x => x.id === a.p_pool); if (p.status !== "ready") return false; p.status = "accepted"; return true; }
  if (name === "kitchen_out_of") return { orders: 1, ids: ["o211"] };
  if (name === "pool_free") return false;
  throw new Error("unexpected rpc " + name);
}
function from(table) {
  const q = { t: table, f: [], op: "select", row: null };
  const rows = () => {
    let r = table === "pools" ? pools : table === "sites" ? sites : table === "settings" ? [{ id: 1, delivery_time: "12:30:00", msg_first: "whatsapp", wa_ready: true }] : table === "msg_log" ? msglog : [];
    for (const [k, op, v] of q.f) r = r.filter(x => op === "eq" ? x[k] === v : op === "in" ? v.includes(x[k]) : op === "notin" ? !v.includes(x[k]) : op === "gte" ? x[k] >= v : true);
    return r;
  };
  const done = () => {
    if (q.op === "upsert" && table === "wa_inbox") { if (inbox.has(q.row.id)) return { data: [] }; inbox.add(q.row.id); return { data: [{ id: q.row.id }] }; }
    if (q.op === "insert") { if (table === "msg_log") msglog.push({ ...q.row, created_at: new Date().toISOString() }); return { data: null }; }
    if (q.count) return { count: rows().length };
    if (q.one) return { data: rows()[0] || null };
    return { data: rows() };
  };
  const b = {
    select: (_, opt) => { if (opt && opt.count) q.count = true; return b; }, eq: (k, v) => (q.f.push([k, "eq", v]), b), in: (k, v) => (q.f.push([k, "in", v]), b),
    not: (k, _, v) => (q.f.push([k, "notin", v.replace(/[()]/g, "").split(",")]), b), gte: (k, v) => (q.f.push([k, "gte", v]), b), neq: () => b, lt: () => b, order: () => b, limit: () => b,
    single: () => (q.one = true, b), maybeSingle: () => (q.one = true, b), upsert: (row) => (q.op = "upsert", q.row = row, b), insert: (row) => (q.op = "insert", q.row = row, b),
    update: () => (q.op = "update", b), delete: () => (q.op = "delete", b), then: (res, rej) => Promise.resolve(done()).then(res, rej) };
  return b;
}
const db = { from, rpc: async (n, a) => { try { return { data: rpc(n, a), error: null }; } catch (e) { return { data: null, error: { message: e.message } }; } }, auth: { getUser: async () => ({ data: {} }) } };
// ---- fake WhatsApp and notify ----
global.fetch = async (url, init) => {
  const body = JSON.parse(init.body);
  if (String(url).includes("/functions/v1/notify")) { notified.push(body); return new Response("{}"); }
  sent.push(body); return new Response(JSON.stringify({ messages: [{ id: "wamid.out" + sent.length }] }), { status: 200 });
};
let handler; global.Deno = { env: { get: k => ENV[k] }, serve: h => { handler = h; } };
new Function("require", "exports", js)(m => (m.includes("supabase-js") ? { createClient: () => db } : require(m)), {});
let n = 0;
async function meta(msg, secret = "appsecret") {
  const body = JSON.stringify({ entry: [{ changes: [{ value: { messages: [{ from: "233244066001", id: "wamid.in" + (++n), ...msg }] } }] }] });
  const sig = crypto.createHmac("sha256", secret).update(body).digest("hex");
  return handler(new Request("https://fn.test/sms", { method: "POST", headers: { "x-hub-signature-256": "sha256=" + sig }, body }));
}
const enc = o2 => Buffer.from(JSON.stringify(o2)).toString("base64url");
const texts = () => sent.map(s => s.type === "text" ? s.text.body : s.interactive ? s.interactive.body.text : "");
const btns = i => (sent[i].interactive?.action?.buttons || []).map(x => x.reply.title);
(async () => {
  reset();
  // Meta's webhook check and a forged message
  ok((await handler(new Request("https://fn.test/sms?hub.mode=subscribe&hub.verify_token=vt&hub.challenge=42"))).status === 200, "Meta webhook check answers");
  ok((await meta({ type: "text", text: { body: "list" } }, "wrong")).status === 401 && !sent.length, "unsigned messages refused");
  // See my orders (template quick reply)
  await meta({ type: "button", button: { payload: "L." + enc({ k: "k1", d: today }), text: "See my orders" } });
  ok(sent.length === 3, "See my orders: 2 buildings + summary (" + sent.length + ")");
  ok(texts()[0].startsWith("*Heritage Tower*") && btns(0).join() === "Packed ✓" && sent[0].interactive.action.buttons[0].reply.id === "P.p1", "building message with Packed ✓");
  ok(texts()[2].includes("*You receive: GHS 130.00*") && btns(2).join() === "Confirm batch,Out of something?", "summary with Confirm batch and Out of something?");
  ok(pools.every(p => p.status === "collecting"), "opening the list confirms nothing");
  // Meta sends the same message twice: handled once
  const dupBody = JSON.stringify({ entry: [{ changes: [{ value: { messages: [{ from: "233244066001", id: "wamid.same", type: "text", text: { body: "list" } }] } }] }] });
  const sg = crypto.createHmac("sha256", "appsecret").update(dupBody).digest("hex"); sent = [];
  for (let i = 0; i < 2; i++) await handler(new Request("https://fn.test/sms", { method: "POST", headers: { "x-hub-signature-256": "sha256=" + sg }, body: dupBody }));
  ok(sent.length === 3, "a repeated delivery is handled once");
  // Confirm batch
  sent = []; await meta({ type: "interactive", interactive: { type: "button_reply", button_reply: { id: "C." + enc({ k: "k1", d: today }) } } });
  ok(pools.every(p => p.status === "accepted") && notified.filter(x => x.pool_id).length === 2 && texts()[0].startsWith("Batch confirmed ✓"), "Confirm batch: every building to Packing, customers told");
  // Packed ✓ then Undo
  sent = []; notified = []; await meta({ type: "interactive", interactive: { type: "button_reply", button_reply: { id: "P.p1" } } });
  ok(pools[0].status === "ready" && notified.some(x => x.pool_id === "p1") && texts()[0].includes("*Heritage Tower* marked ready ✓") && btns(0).join() === "Undo", "Packed ✓: food ready, rider told, Undo offered");
  sent = []; await meta({ type: "interactive", interactive: { type: "button_reply", button_reply: { id: "U.p1" } } });
  ok(pools[0].status === "accepted" && texts()[0].includes("back to packing"), "Undo: back to packing");
  // Packed ✓ before confirming does both steps in order
  pools[1].status = "collecting"; rpcs = [];
  await meta({ type: "interactive", interactive: { type: "button_reply", button_reply: { id: "P.p2" } } });
  ok(rpcs.filter(r => r[0] === "kitchen_update").map(r => r[1].p_status).join() === "accepted,ready" && pools[1].status === "ready", "Packed before Confirm: Packing then Food ready");
  // Out of something
  sent = []; await meta({ type: "interactive", interactive: { type: "button_reply", button_reply: { id: "O." + enc({ k: "k1", d: today }) } } });
  const rows = sent[0].interactive.action.sections[0].rows;
  ok(sent[0].interactive.type === "list" && rows.map(r => r.title).sort().join() === "Fish (Jollof),Jollof,Waakye" && rows[0].title === "Jollof", "Out of something: pick-list of today's items (" + rows.map(r => r.title) + ")");
  sent = []; await meta({ type: "interactive", interactive: { type: "list_reply", list_reply: { id: rows.find(r => r.title === "Fish (Jollof)").id } } });
  ok(texts()[0] === "Out of *Fish (Jollof)*? 1 customer will be asked to swap or get a refund." && btns(0).join() === "Yes, I'm out,Cancel", "asks before changing anything");
  const yes = sent[0].interactive.action.buttons[0].reply.id; sent = []; notified = []; rpcs = [];
  await meta({ type: "interactive", interactive: { type: "button_reply", button_reply: { id: yes } } });
  const oo = rpcs.find(r => r[0] === "kitchen_out_of");
  ok(oo && oo[1].p_item_name === "Jollof" && oo[1].p_addon === "Fish" && notified.some(x => x.order_id === "o211") && btns(0).join() === "Another item,No, that's all", "Yes, I'm out: same sold-out action, customer asked, Anything else?");
  sent = []; await meta({ type: "interactive", interactive: { type: "button_reply", button_reply: { id: "N" } } });
  ok(texts()[0] === "OK, nothing changed.", "Cancel");
  // Typed replies
  sent = []; await meta({ type: "text", text: { body: "OK" } });
  ok(sent.length === 3, "typed OK sends the list");
  sent = []; await meta({ type: "text", text: { body: "hello?" } }); await meta({ type: "text", text: { body: "anyone?" } });
  ok(sent.length === 1 && texts()[0].includes("Reply ORDERS"), "other text: one short pointer, not repeated");
  // Someone else's tap can't touch her pools
  const before = JSON.stringify(pools); sent = [];
  const body = JSON.stringify({ entry: [{ changes: [{ value: { messages: [{ from: "233200000000", id: "wamid.x", type: "interactive", interactive: { type: "button_reply", button_reply: { id: "P.p1" } } }] } }] }] });
  await handler(new Request("https://fn.test/sms", { method: "POST", headers: { "x-hub-signature-256": "sha256=" + crypto.createHmac("sha256", "appsecret").update(body).digest("hex") }, body }));
  ok(JSON.stringify(pools) === before && sent.length === 1 && sent[0].type === "text" && texts()[0].includes("nobody reads"), "another number can't mark her pools (gets the general auto-reply)");
  console.log("errors", errors);
})().catch(e => { console.log("CRASH", e); });
