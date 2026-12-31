// ChopPool messages: sign-in codes, vendor invites, branch checks and vendor "Forgot PIN" codes, by WhatsApp or SMS (updates 54-55).
//
// Who calls it:
//   1. Supabase Auth, through its "Send SMS" hook, whenever a customer needs a phone code (signed by Supabase).
//   2. The app: { action: "invite" } after a customer invites a vendor, { action: "vendor_code" } for a vendor's
//      Forgot PIN, and the team's { action: "test" } / { action: "status" } in Admin › Settings › Messages.
//   3. Meta (WhatsApp): delivery receipts and replies to the alerts number (webhook). Vendors run their day from it
//      (update 66: full order list, Confirm batch, Packed, Out of something); anyone else gets the auto-reply.
//
// Order: Admin › Settings › Messages says which channel goes first; the other is the backup. If both fail, a vendor
// invite goes to the team's New vendors list. Nothing is sent by a channel that isn't switched on and set up.
//
// Secrets (Supabase › Edge Functions › Secrets), never in the app or in chat:
//   WHATSAPP_TOKEN            permanent System User token from Meta
//   WHATSAPP_PHONE_ID         Phone number ID (default: ChopPool's alerts number)
//   WHATSAPP_APP_SECRET       Meta app › Settings › Basic › App secret (checks replies really come from Meta)
//   WHATSAPP_VERIFY_TOKEN     any long random words you choose, typed again in Meta's webhook setup
//   ARKESEL_API_KEY           SMS (Arkesel)
//   SEND_SMS_HOOK_SECRET      shown by Supabase when you create the Send SMS hook (v1,whsec_...)
//   Optional: SMS_SENDER (ChopPool), WHATSAPP_LANG (en), WHATSAPP_API_VERSION (v24.0), APP_URL (https://choppool.com)
// Deploy with "Verify JWT" OFF: this function checks every caller itself.
import { createClient } from "npm:@supabase/supabase-js@2";
// update 72: "InvestCorp · Dzorwulu", the building's name with its area (just the name when there's none, or the name already says it)
const label = (x: any): string => { if (!x || !x.name) return ""; const a = String(x.area || "").trim(); return a && !String(x.name).toLowerCase().includes(a.toLowerCase()) ? x.name + " · " + a : String(x.name); };

const env = (k: string, d = "") => Deno.env.get(k) || d;
const db = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
const APP = env("APP_URL", "https://choppool.com").replace(/\/$/, "");
const GRAPH = () => `https://graph.facebook.com/${env("WHATSAPP_API_VERSION", "v24.0")}/${env("WHATSAPP_PHONE_ID", "1452676334597552")}/messages`;
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, "content-type": "application/json" } });
const hookFail = (status: number, message: string) =>
  new Response(JSON.stringify({ error: { http_code: status, message } }), { status, headers: { "content-type": "application/json" } });

// ---------- small helpers ----------
function b64ToBytes(b64: string) { const s = atob(b64); return Uint8Array.from(s, c => c.charCodeAt(0)); }
function bytesToB64(b: Uint8Array) { let s = ""; b.forEach(x => { s += String.fromCharCode(x); }); return btoa(s); }
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map(x => x.toString(16).padStart(2, "0")).join("");
function same(a: string, b: string) {
  if (!a || !b || a.length !== b.length) return false;
  let d = 0; for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
const ghPhone = (p: unknown) => {   // 0241234567 / +233 24 123 4567 -> 233241234567 (Ghana only)
  const d = String(p || "").replace(/\D/g, "");
  return /^0\d{9}$/.test(d) ? "233" + d.slice(1) : /^233\d{9}$/.test(d) ? d : null;
};
const sha256 = async (s: string) => hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
const sixDigits = () => String(crypto.getRandomValues(new Uint32Array(1))[0] % 1000000).padStart(6, "0");

async function log(kind: string, phone: string | null, channel: string | null, status: string, detail = "", ref: string | null = null, kitchen: string | null = null) {
  try {
    await db.from("msg_log").insert({ kind, phone, channel, status, detail: detail.slice(0, 300) || null, ref, kitchen_id: kitchen });
    if (Math.random() < 0.02) await db.from("msg_log").delete().lt("created_at", new Date(Date.now() - 90 * 864e5).toISOString());
  } catch (_) { /* logging never stops a message */ }
}

async function settings() {
  const { data } = await db.from("settings").select("msg_first, wa_ready, sms_ready, msg_reply").eq("id", 1).single();
  return data || { msg_first: "whatsapp", wa_ready: true, sms_ready: false, msg_reply: null };
}
// The channels to try, in order: only those switched on in Settings and set up with a secret
async function channels(skip: string[] = []) {
  const s = await settings();
  const order = s.msg_first === "sms" ? ["sms", "whatsapp"] : ["whatsapp", "sms"];
  return order.filter(c => !skip.includes(c) && (c === "whatsapp" ? s.wa_ready && !!env("WHATSAPP_TOKEN") : s.sms_ready && !!env("ARKESEL_API_KEY")));
}

// ---------- senders ----------
type Sent = { ok: boolean; ref?: string; error?: string };
async function whatsapp(payload: Record<string, unknown>): Promise<Sent> {
  try {
    const r = await fetch(GRAPH(), { method: "POST", headers: { Authorization: "Bearer " + env("WHATSAPP_TOKEN"), "Content-Type": "application/json" },
      body: JSON.stringify({ messaging_product: "whatsapp", recipient_type: "individual", ...payload }) });
    const out = await r.json().catch(() => ({}));
    if (!r.ok) return failed(String(payload.to || ""), "whatsapp " + r.status + ": " + (out?.error?.error_data?.details || out?.error?.message || "error") + (out?.error?.code ? " (code " + out.error.code + ")" : ""));
    return { ok: true, ref: out?.messages?.[0]?.id };
  } catch (e) { return failed(String(payload.to || ""), "whatsapp: " + (e as Error).message); }
}
// Every failed WhatsApp send shows in the function's logs and in msg_log (kind wa_failed), so a missing reply can be traced
async function failed(to: string, error: string): Promise<Sent> {
  console.error("WhatsApp send failed", to, error);
  await log("wa_failed", to || null, "whatsapp", "failed", error);
  return { ok: false, error };
}
const waTemplate = (to: string, name: string, body: string[], button?: string) => whatsapp({
  to, type: "template",
  template: { name, language: { code: env("WHATSAPP_LANG", "en") }, components: [
    ...(body.length ? [{ type: "body", parameters: body.map(text => ({ type: "text", text })) }] : []),
    ...(button != null ? [{ type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: button }] }] : []) ] },
});
async function sms(to: string, message: string): Promise<Sent> {
  try {
    const r = await fetch("https://sms.arkesel.com/api/v2/sms/send", { method: "POST", headers: { "api-key": env("ARKESEL_API_KEY"), "Content-Type": "application/json" },
      body: JSON.stringify({ sender: env("SMS_SENDER", "ChopPool"), recipients: [to], message }) });
    const out = await r.json().catch(() => ({}));
    if (!r.ok || String(out.status || "success").toLowerCase() !== "success") return { ok: false, error: "sms " + r.status + ": " + JSON.stringify(out).slice(0, 200) };
    return { ok: true };
  } catch (e) { return { ok: false, error: "sms: " + (e as Error).message }; }
}

// One message, tried on each channel in turn. wa: [template, body params, button param]
async function deliver(kind: string, to: string, wa: [string, string[], string?], text: string, kitchen: string | null = null, skip: string[] = []) {
  const list = await channels(skip), errors: string[] = [];
  for (const c of list) {
    const r = c === "whatsapp" ? await waTemplate(to, wa[0], wa[1], wa[2]) : await sms(to, text);
    await log(kind, to, c, r.ok ? "sent" : "failed", r.error || "", r.ref || null, kitchen);
    if (r.ok) return { ok: true, channel: c };
    errors.push(r.error || c);
  }
  return { ok: false, channel: null, error: list.length ? errors.join(" | ") : "no channel is switched on" };
}
const codeMsg = (to: string, code: string, kind: string) =>
  deliver(kind, to, [env("WA_TEMPLATE_CODE", "login_code"), [code], code], `Your ChopPool code is ${code}. Don't share it with anyone.`);

// ---------- vendor invite ----------
async function sendInvite(kitchenId: string, skip: string[] = []) {
  const { data: k } = await db.from("kitchens").select("id, public_name, phone, site_id, invite_status, parent_id").eq("id", kitchenId).single();
  if (!k) return { status: "team", error: "no vendor" };
  if (k.parent_id) {   // a branch: ask the owner on her own number (update 55)
    const { data: m } = await db.from("kitchens").select("public_name, phone").eq("id", k.parent_id).single();
    k.phone = m?.phone || null; k.public_name = m?.public_name || k.public_name;
  }
  if (!k.phone) return { status: "team", error: "no vendor phone" };
  const [{ data: site }, { data: a }] = await Promise.all([
    db.from("sites").select("name,area").eq("id", k.site_id).maybeSingle(),
    db.from("vendor_auth").select("invite_code").eq("kitchen_id", k.id).maybeSingle()]);
  const code = a?.invite_code, siteName = label(site) || "a ChopPool building";
  if (!code) return { status: "team", error: "no setup code" };
  const r = k.parent_id
    ? await deliver("vendor_invite", k.phone, [env("WA_TEMPLATE_BRANCH", "branch_check"), [k.public_name, siteName], code],
        `Hello ${k.public_name}, a ChopPool customer wants to order from your branch near ${siteName}. Is it your branch? Add it or say it's not yours: ${APP}/?v=${code}`, k.id, skip)
    : await deliver("vendor_invite", k.phone, [env("WA_TEMPLATE_INVITE", "vendor_invite"), [k.public_name, siteName], code],
        `Hello ${k.public_name}, a customer at ${siteName} invited your kitchen to ChopPool so their building can order lunch from you together. Set up your menu for free: ${APP}/?v=${code}`, k.id, skip);
  await db.from("kitchens").update(r.ok
    ? { invite_status: "sent", invite_channel: r.channel, invite_sent_at: new Date().toISOString(), invite_error: null }
    : { invite_status: "team", invite_channel: "team", invite_error: (r.error || "").slice(0, 300) }).eq("id", k.id).in("invite_status", ["pending", "sent", "team"]);
  return r.ok ? { status: "sent", channel: r.channel } : { status: "team" };
}

// ---------- callers ----------
async function caller(req: Request) {
  const jwt = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (!jwt) return null;
  const { data } = await db.auth.getUser(jwt);
  return data?.user || null;
}
async function isTeam(user: { email?: string } | null) {
  if (!user?.email) return false;
  const { data } = await db.from("admins").select("email").eq("email", user.email.toLowerCase()).maybeSingle();
  return !!data;
}

// Standard Webhooks signature, as Supabase Auth hooks use: base64(HMAC-SHA256(secret, id.timestamp.body))
async function signedBySupabase(req: Request, body: string) {
  const secret = env("SEND_SMS_HOOK_SECRET").replace(/^v1,/, "").replace(/^whsec_/, "");
  const id = req.headers.get("webhook-id") || "", ts = req.headers.get("webhook-timestamp") || "", sigs = req.headers.get("webhook-signature") || "";
  if (!secret || !id || !ts || !sigs) return false;
  if (Math.abs(Date.now() / 1000 - Number(ts)) > 300) return false;   // older than 5 minutes: refuse (replays)
  const key = await crypto.subtle.importKey("raw", b64ToBytes(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = bytesToB64(new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(id + "." + ts + "." + body))));
  return sigs.split(" ").some(s => same(s.replace(/^v1,/, ""), mac));
}
async function signedByMeta(req: Request, body: string) {
  const secret = env("WHATSAPP_APP_SECRET"), sig = (req.headers.get("x-hub-signature-256") || "").replace(/^sha256=/, "");
  if (!secret || !sig) return false;
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return same(hex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body))), sig);
}

// ---------- vendor day on WhatsApp: the messages (update 66; pure, no network; tests/e2e/walist.js runs this part) ----------

type Addon = { name: string; price?: number; qty?: number };
type Order = { code: string; qty: number; item_name: string; unit_price: number | null; quote_price: number | null; addons_total: number | null;
  addons: Addon[] | null; note: string | null; special_request: string | null; status: string; paid: boolean; created_at?: string; id?: string | null };
type Pool = { id: string; seq: number; status: string; site: string; drop_point?: string; free?: boolean; orders: Order[] | null };
type Shortage = { order_id: string; kind: string; name: string; status: string; swap_to: string | null; credited: string | null };
type Money = { food: number; fee: number; short: number; receive: number };

const n2 = (x: unknown) => Number(x || 0);
const ghs = (x: unknown) => "GHS " + n2(x).toFixed(2);
// 10 → "10", 12.5 → "12.50": prices inside a line stay short
const amt = (x: unknown) => { const v = n2(x); return Number.isInteger(v) ? String(v) : v.toFixed(2); };
const ampmV = (t: string) => { const [h, m] = String(t).slice(0, 5).split(":").map(Number); return ((h % 12) || 12) + ":" + String(m).padStart(2, "0") + (h < 12 ? " am" : " pm"); };
const dayTitle = (d: string) => new Date(d + "T00:00:00Z").toLocaleDateString("en-GB", { weekday: "short", day: "numeric", month: "short", timeZone: "UTC" });
const plural = (k: number, w: string) => k + " " + w + (k === 1 ? "" : "s");

// What to pack: paid meals only (not custom orders still being priced or paid for)
const packable = (p: Pool) => (p.orders || []).filter((o) => o.paid && !["quote_requested", "quoted"].includes(o.status));
// Buildings in the order their first order came in (the vendor page uses the same order)
function inOrder(pools: Pool[]) {
  const first = (p: Pool) => (p.orders || []).reduce((m, o) => (o.created_at && o.created_at < m ? o.created_at : m), "9999");
  return [...pools].filter((p) => !["waiting", "cancelled"].includes(p.status) && packable(p).length)
    .sort((a, b) => (first(a) < first(b) ? -1 : first(a) > first(b) ? 1 : a.seq - b.seq));
}
const dishPrice = (o: Order) => n2(o.quote_price ?? o.unit_price);
const orderFood = (o: Order) => (dishPrice(o) + n2(o.addons_total)) * o.qty;

function packLine(code: string, g: Order[], sh: Shortage[]) {
  const parts = g.map((o) => {
    const extras = (o.addons || []).map((a) => { const q = Math.max(1, Number(a.qty) || 1); return a.name + (q > 1 ? " × " + q : "") + (n2(a.price) ? " " + amt(n2(a.price) * q) : ""); });
    const meal = [o.item_name + (dishPrice(o) ? " " + amt(dishPrice(o)) : ""), ...extras].join(" + ") + (o.special_request ? " (custom: " + o.special_request + ")" : "");
    return o.qty > 1 ? o.qty + " × (" + meal + ")" : meal;
  });
  const notes = g.filter((o) => o.note).map((o) => "   _Note: " + o.note + "_");
  const total = g.reduce((t, o) => t + orderFood(o), 0);
  const changes = g.flatMap((o) => sh.filter((x) => x.order_id === o.id && x.kind !== "other")).map((x) =>
    x.status === "waiting" ? "   ⏳ Out of " + x.name + ": waiting for the customer"
      : x.status === "swapped" ? "   ↪ Pack " + x.swap_to + " instead of " + x.name
      : x.credited === "cancelled" ? "   ✕ Cancelled: don't pack" : "   ✕ Don't pack " + x.name + " (refunded)");
  return "*" + code + "* · " + parts.join(" · ") + " = *" + ghs(total) + "*" + [...notes, ...changes].map((x) => "\n" + x).join("");
}

type Block = { text: string; short: string; pool?: string; canPack?: boolean; canConfirm?: boolean; canOut?: boolean };

// One message per building, in pickup order
function buildingBlocks(pools: Pool[], sh: Shortage[], ready: string): Block[] {
  return inOrder(pools).map((p) => {
    const os = packable(p), groups: Record<string, Order[]> = {};
    os.forEach((o) => { (groups[o.code] = groups[o.code] || []).push(o); });
    const packs = Object.entries(groups), meals = os.reduce((t, o) => t + o.qty, 0), food = os.reduce((t, o) => t + orderFood(o), 0);
    const done = ["ready", "picked_up", "arriving", "delivered"].includes(p.status);
    const head = "*" + p.site + "* · ready by " + ampmV(ready) + "\n" + plural(packs.length, "pack") + " · " + plural(meals, "meal") + " · label each pack with its code";
    const text = head + "\n\n" + packs.map(([c, g]) => packLine(c, g, sh)).join("\n") + "\n\n" + p.site + ": *" + ghs(food) + "*" + (done ? "\n✓ Packed" : "");
    const short = "*" + p.site + "* · " + plural(packs.length, "pack") + " · " + ghs(food) + (done ? "\n✓ Packed" : "\nTap when the bag is ready.");
    return { text, short, pool: p.id, canPack: ["collecting", "accepted"].includes(p.status) };
  });
}

// The last message: what to cook in total, the day's money, and the next step
function summaryBlock(pools: Pool[], money: Money, date: string, kitchenName = ""): Block {
  const live = inOrder(pools), os = live.flatMap(packable), meals = os.reduce((t, o) => t + o.qty, 0);
  const dishes: Record<string, number> = {}, extras: Record<string, number> = {};
  os.forEach((o) => {
    const k = o.item_name + "|" + dishPrice(o); dishes[k] = (dishes[k] || 0) + o.qty;
    (o.addons || []).forEach((a) => { const q = Math.max(1, Number(a.qty) || 1), k2 = a.name + "|" + n2(a.price); extras[k2] = (extras[k2] || 0) + o.qty * q; });
  });
  const line = ([k, q]: [string, number]) => { const [nm, pr] = k.split("|"); return n2(pr) ? nm + " × " + q + " (" + amt(pr) + " each) = " + amt(q * n2(pr)) : nm + " × " + q; };
  const byQty = (a: [string, number], b: [string, number]) => b[1] - a[1];
  const confirmable = live.some((p) => p.status === "collecting"), packing = live.some((p) => p.status === "accepted");
  const m = [
    "*Today's money*", "Food: " + ghs(money.food),
    ...(n2(money.fee) > 0 ? ["ChopPool fee: −" + ghs(money.fee)] : ["No ChopPool fee today"]),
    ...(n2(money.short) > 0 ? ["Items you didn't have: −" + ghs(money.short)] : []),
    "*You receive: " + ghs(money.receive) + "*"];
  const next = confirmable ? "All set? Confirm to let customers know you're packing."
    : packing ? "Batch confirmed ✓ Tap Packed ✓ on each building when its bag is ready."
    : live.length ? "All packed ✓" : "";
  const text = ["*ChopPool · " + dayTitle(date) + "*" + (kitchenName ? " · " + kitchenName : ""), plural(meals, "meal") + " · " + plural(live.length, "building"), "",
    "*Cook in total*", ...Object.entries(dishes).sort(byQty).map(line),
    ...(Object.keys(extras).length ? ["", "*Extras*", ...Object.entries(extras).sort(byQty).map(line)] : []),
    "", ...m, ...(next ? ["", next] : [])].join("\n");
  const short = [plural(meals, "meal") + " · *You receive " + ghs(money.receive) + "*", next].filter(Boolean).join("\n");
  return { text, short, canConfirm: confirmable, canOut: confirmable || packing };
}

// Items she could be out of: dishes and paid extras in today's paid orders still being prepared
type OutItem = { dish: string; addon: string; title: string; orders: number };
function outItems(pools: Pool[]): OutItem[] {
  const m = new Map<string, OutItem>();
  pools.filter((p) => ["collecting", "accepted", "ready"].includes(p.status)).flatMap(packable).filter((o) => o.status === "paid").forEach((o) => {
    const add = (dish: string, addon: string) => { const k = dish + "|" + addon, x = m.get(k) || { dish, addon, title: addon ? addon + " (" + dish + ")" : dish, orders: 0 }; x.orders++; m.set(k, x); };
    add(o.item_name, "");
    (o.addons || []).filter((a) => n2(a.price) > 0).forEach((a) => add(o.item_name, a.name));
  });
  return [...m.values()].sort((a, b) => b.orders - a.orders);
}

// The one-line summary for the "orders closed" template: per building, dishes and extras
function closedLine(pools: Pool[]) {
  return inOrder(pools).map((p) => {
    const d: Record<string, number> = {}, x: Record<string, number> = {};
    packable(p).forEach((o) => { d[o.item_name] = (d[o.item_name] || 0) + o.qty; (o.addons || []).filter((a) => n2(a.price) > 0).forEach((a) => { x[a.name] = (x[a.name] || 0) + o.qty * Math.max(1, Number(a.qty) || 1); }); });
    const ex = Object.entries(x).sort((a, b) => b[1] - a[1]).map(([nm, q]) => nm + " × " + q);
    return p.site + ": " + Object.entries(d).sort((a, b) => b[1] - a[1]).map(([nm, q]) => nm + " × " + q).join(", ") + (ex.length ? " (+ " + ex.join(", ") + ")" : "");
  }).join(" · ");
}

// WhatsApp limits: text 4096, interactive body 1024 characters
function chunks(text: string, max = 4000) {
  const out: string[] = []; let cur = "";
  for (const ln of text.split("\n")) {
    if ((cur + "\n" + ln).length > max && cur) { out.push(cur); cur = ln; } else cur = cur ? cur + "\n" + ln : ln;
  }
  if (cur) out.push(cur);
  return out;
}
const title = (s: string, max: number) => (s.length > max ? s.slice(0, max - 1) + "…" : s);

// Button and list ids carry what was tapped: base64url JSON so names with any character survive
const enc = (o: unknown) => btoa(unescape(encodeURIComponent(JSON.stringify(o)))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const dec = (s: string) => { try { return JSON.parse(decodeURIComponent(escape(atob(s.replace(/-/g, "+").replace(/_/g, "/"))))); } catch (_) { return null; } };

// Typed replies she might send instead of tapping
function intent(text: string): string {
  const t = String(text || "").toLowerCase().replace(/[^a-z ]/g, " ").replace(/\s+/g, " ").trim();
  if (/^(ok|okay|k|list|full list|get full list|orders|order|my orders|see my orders|see orders|show orders|send|send orders|send list|details|yes please)$/.test(t)) return "list";
  if (/^(confirm|confirm batch|confirmed)$/.test(t)) return "confirm";
  if (/^(done|packed|ready|all packed)$/.test(t)) return "packed";
  if (/^(out|sold out|out of something|finish something|something finish)$/.test(t)) return "out";
  return "help";
}
// One building: the summary's title first, then the packs, then cooking totals, money and the next step
function singleBlock(b: Block, s: Block): Block {
  const i = s.text.indexOf("\n\n"), title = s.text.slice(0, i), rest = s.text.slice(i + 2).replace("Tap Packed ✓ on each building when its bag is ready.", "Tap Packed ✓ when the bag is ready.");
  const body = b.text.replace(/\n\n[^\n]*: \*GHS[^\n]*\*(\n✓ Packed)?$/, (_m, pk) => pk ? "\n✓ Packed" : "");   // the building's own total is the day's food total
  return { ...s, text: title + "\n\n" + body + "\n\n" + rest,
    short: b.short.split("\n")[0] + "\n" + s.short.replace("Tap Packed ✓ on each building when its bag is ready.", "Tap Packed ✓ when the bag is ready."), pool: b.pool, canPack: b.canPack };
}
// ---------- end of vendor day messages ----------

// ---------- vendor day on WhatsApp: her replies (update 66) ----------
// Buttons on ChopPool's messages carry what was tapped: L list, C confirm batch, P packed, U undo, O out of something,
// I which item, Y yes I'm out, N cancel. Every action uses the same database functions as her vendor page.
// Customer and rider alerts after a change: the same call the vendor page makes (with the public key, as the app does)
const notify = (body: Record<string, unknown>) => fetch(env("SUPABASE_URL") + "/functions/v1/notify", {
  method: "POST", headers: { Authorization: "Bearer " + env("SUPABASE_ANON_KEY"), apikey: env("SUPABASE_ANON_KEY"), "Content-Type": "application/json" }, body: JSON.stringify(body) }).catch(() => null);
const todayAccra = () => new Date().toISOString().slice(0, 10);   // Accra is UTC
const waText = (to: string, body: string) => whatsapp({ to, type: "text", text: { body, preview_url: false } });
const waButtons = (to: string, body: string, buttons: [string, string][]) => whatsapp({ to, type: "interactive",
  interactive: { type: "button", body: { text: body }, action: { buttons: buttons.map(([id, t]) => ({ type: "reply", reply: { id, title: title(t, 20) } })) } } });
// Long text goes as plain messages first; the buttons come on a short message after it (interactive bodies stop at 1024)
async function sendBlock(to: string, b: Block, buttons: [string, string][]) {
  if (!buttons.length) { for (const c of chunks(b.text)) await waText(to, c); return; }
  if (b.text.length <= 1000) return void await waButtons(to, b.text, buttons);
  for (const c of chunks(b.text)) await waText(to, c);
  await waButtons(to, b.short, buttons);
}
async function dayData(k: any, d: string) {
  const [v, sh, mo, st] = await Promise.all([db.rpc("kitchen_view", { p_token: k.token, p_date: d }), db.rpc("kitchen_shortages", { p_token: k.token, p_date: d }),
    db.rpc("kitchen_day_money", { p_token: k.token, p_date: d }), db.from("settings").select("delivery_time").eq("id", 1).single()]);
  const t = String(st.data?.delivery_time || "12:30").slice(0, 5), [h, m] = t.split(":").map(Number), ready = new Date(Date.UTC(2000, 0, 1, h, m - 30)).toISOString().slice(11, 16);
  return { pools: (v.data?.pools || []) as Pool[], sh: (sh.data?.shortages || []) as Shortage[], money: (mo.data || { food: 0, fee: 0, short: 0, receive: 0 }) as Money, ready };
}
async function sendList(to: string, k: any, d: string, many: boolean) {
  const { pools, sh, money, ready } = await dayData(k, d);
  if (!inOrder(pools).length) return void await waText(to, "No paid orders for " + (many ? k.public_name + " " : "") + "on " + dayTitle(d) + " yet.");
  const blocks = buildingBlocks(pools, sh, ready), s = summaryBlock(pools, money, d, many ? k.public_name : ""), ctx = enc({ k: k.id, d });
  const confirm: [string, string][] = s.canConfirm ? [["C." + ctx, "Confirm batch"]] : [], out: [string, string][] = s.canOut ? [["O." + ctx, "Out of something?"]] : [];
  // One building: one message (packs, cooking totals, money and the next button together). More: one per building, then the summary.
  if (blocks.length === 1) {
    const b = blocks[0], pack: [string, string][] = !s.canConfirm && b.canPack ? [["P." + b.pool, "Packed ✓"]] : [];
    return void await sendBlock(to, singleBlock(b, s), [...confirm, ...pack, ...out]);
  }
  for (const b of blocks) await sendBlock(to, b, b.canPack ? [["P." + b.pool, "Packed ✓"]] : []);
  await sendBlock(to, s, [...confirm, ...out]);
}
async function confirmBatch(to: string, k: any, d: string) {
  const { data: all } = await db.from("pools").select("id").eq("kitchen_id", k.id).eq("order_date", d).in("status", ["collecting", "accepted"]);
  const { data: ps } = await db.from("pools").select("id,status").eq("kitchen_id", k.id).eq("order_date", d).eq("status", "collecting");
  if (!(ps || []).length) return void await waText(to, "Already confirmed ✓ Tap Packed ✓ on each building when its bag is ready.");
  for (const p of ps || []) {
    const r = await db.rpc("kitchen_update", { p_token: k.token, p_pool: p.id, p_status: "accepted" });
    if (r.error) return void await waText(to, r.error.message);
    await notify({ pool_id: p.id });
  }
  // One building: the Packed ✓ button comes right here, so she needn't scroll back
  if ((all || []).length === 1) return void await waButtons(to, "Batch confirmed ✓ Customers know you're packing. Tap Packed ✓ when the bag is ready.", [["P." + all![0].id, "Packed ✓"]]);
  await waText(to, "Batch confirmed ✓ Customers know you're packing. Tap Packed ✓ on each building when its bag is ready.");
}
async function packed(to: string, ks: any[], poolId: string) {
  const { data: p } = await db.from("pools").select("id,status,kitchen_id,site_id").eq("id", poolId).maybeSingle();
  const k = p && ks.find((x) => x.id === p.kitchen_id); if (!p || !k) return;
  const { data: site } = await db.from("sites").select("name,area").eq("id", p.site_id).single(), at = label(site) || "This building";
  if (!["collecting", "accepted"].includes(p.status)) return void await waText(to, at + " is already marked ready ✓");
  for (const s of p.status === "collecting" ? ["accepted", "ready"] : ["ready"]) {
    const r = await db.rpc("kitchen_update", { p_token: k.token, p_pool: p.id, p_status: s });
    if (r.error) return void await waText(to, r.error.message);
  }
  await notify({ pool_id: p.id });
  const { data: free } = await db.rpc("pool_free", { p: p.id });
  await waButtons(to, "*" + at + "* marked ready ✓ " + (k.delivery_mode === "runner" || free ? "Send your runner off with the bag." : "The rider has been told."), [["U." + p.id, "Undo"]]);
}
async function undo(to: string, ks: any[], poolId: string) {
  const { data: p } = await db.from("pools").select("id,kitchen_id,site_id").eq("id", poolId).maybeSingle();
  const k = p && ks.find((x) => x.id === p.kitchen_id); if (!p || !k) return;
  const { data: site } = await db.from("sites").select("name,area").eq("id", p.site_id).single();
  const { data: ok } = await db.rpc("kitchen_unready", { p_token: k.token, p_pool: p.id });
  await waText(to, ok ? (label(site) || "It") + " is back to packing. Tap Packed ✓ again when the bag is ready." : "Too late to undo: the rider may already be on the way. Call ChopPool if something's wrong.");
}
async function outList(to: string, k: any, d: string) {
  const { pools } = await dayData(k, d), items = outItems(pools).map((x) => ({ ...x, id: "I." + enc({ k: k.id, d, i: x.dish, a: x.addon }) })).filter((x) => x.id.length <= 200);
  if (!items.length) return void await waText(to, "Nothing left to change: no paid orders are being prepared.");
  await whatsapp({ to, type: "interactive", interactive: { type: "list", body: { text: "Which item are you out of?" + (items.length > 10 ? "\nOnly the 10 most ordered are listed. For others, use your page: " + APP + "/?k=" + k.token : "") },
    action: { button: "Choose item", sections: [{ title: "Today's orders", rows: items.slice(0, 10).map((x) => ({ id: x.id, title: title(x.title, 24), description: x.orders + " order" + (x.orders === 1 ? "" : "s") })) }] } } });
}
async function outAsk(to: string, k: any, x: any) {
  const n = outItems((await dayData(k, x.d)).pools).find((i) => i.dish === x.i && i.addon === x.a)?.orders || 0, name = x.a ? x.a + " (" + x.i + ")" : x.i;
  await waButtons(to, n ? "Out of *" + name + "*? " + n + " customer" + (n === 1 ? "" : "s") + " will be asked to swap or get a refund." : "No paid orders have " + name + ". Mark it sold out so nobody else orders it today?",
    [["Y." + enc(x), n ? "Yes, I'm out" : "Yes, sold out"], ["N", "Cancel"]]);
}
async function outYes(to: string, k: any, x: any) {
  const r = await db.rpc("kitchen_out_of", { p_token: k.token, p_item_name: x.i, p_addon: x.a || "", p_date: x.d });
  if (r.error) return void await waText(to, r.error.message);
  const ids: string[] = r.data?.ids || [];
  for (const id of ids) await notify({ order_id: id });
  await waButtons(to, (ids.length ? "Done ✓ " + ids.length + " customer" + (ids.length === 1 ? "" : "s") + " asked to swap or get a refund. You'll get a message as each one answers." : "Done ✓ Marked sold out for today.") + " Anything else?",
    [["O." + enc({ k: k.id, d: x.d }), "Another item"], ["N", "No, that's all"]]);
}
// Kitchens with paid orders today, for typed replies (no button to say which)
async function busyToday(ks: any[], d: string) {
  const { data } = await db.from("pools").select("kitchen_id").in("kitchen_id", ks.map((k) => k.id)).eq("order_date", d).not("status", "in", "(waiting,cancelled)");
  const ids = new Set((data || []).map((p: any) => p.kitchen_id)); return ks.filter((k) => ids.has(k.id));
}
// true when the message came from a vendor (handled here, no general auto-reply)
async function fromVendor(m: any, from: string) {
  const { data: ks, error: ke } = await db.rpc("wa_kitchens", { p_phone: from });
  if (ke) console.error("wa_kitchens", ke.message);
  if (!ks || !ks.length) { console.log("Message from a number that isn't a vendor's", from, m.type); return false; }
  console.log("Vendor message", ks[0].public_name, m.type, m.type === "button" ? m.button?.payload : m.type === "interactive" ? (m.interactive?.button_reply?.id || m.interactive?.list_reply?.id) : "");
  const id = m.type === "button" ? String(m.button?.payload || "") : m.type === "interactive" ? String(m.interactive?.button_reply?.id || m.interactive?.list_reply?.id || "") : "";
  const typed = m.type === "text" ? String(m.text?.body || "") : "";
  const { data: fresh } = await db.from("wa_inbox").upsert({ id: String(m.id), phone: from, kitchen_id: ks[0].id, body: (id || typed || "[" + m.type + "]").slice(0, 500) }, { onConflict: "id", ignoreDuplicates: true }).select("id");
  if (!fresh || !fresh.length) return true;   // Meta sent it twice
  const mine = (kid: string) => ks.find((k: any) => k.id === kid);
  const [tag, rest] = [id.slice(0, 1), id.slice(2)];
  if (id) {
    if (tag === "P") return await packed(from, ks, rest), true;
    if (tag === "U") return await undo(from, ks, rest), true;
    if (tag === "N") return await waText(from, "OK, nothing changed."), true;
    const x = dec(rest), k = x && mine(x.k); if (!k) return true;
    if (tag === "L") await sendList(from, k, x.d, ks.length > 1);
    else if (tag === "C") await confirmBatch(from, k, x.d);
    else if (tag === "O") await outList(from, k, x.d);
    else if (tag === "I") await outAsk(from, k, x);
    else if (tag === "Y") await outYes(from, k, x);
    return true;
  }
  const d = todayAccra(), want = intent(typed), busy = await busyToday(ks, d);
  if (want !== "help" && !busy.length) return await waText(from, "No orders for today yet. We'll message you when orders close."), true;
  if (want === "list") { for (const k of busy) await sendList(from, k, d, busy.length > 1); return true; }
  if (want === "confirm") { for (const k of busy) await confirmBatch(from, k, d); return true; }
  if (want === "out") { await outList(from, busy[0], d); return true; }
  if (want === "packed") {
    const { data: ps } = await db.from("pools").select("id,site_id").in("kitchen_id", busy.map((k) => k.id)).eq("order_date", d).in("status", ["collecting", "accepted"]);
    if (!(ps || []).length) return await waText(from, "Everything is already marked ready ✓"), true;
    if (ps!.length === 1) return await packed(from, ks, ps![0].id), true;
    const { data: sites } = await db.from("sites").select("id,name,area").in("id", ps!.map((p: any) => p.site_id));
    const nm = (p: any) => label((sites || []).find((s: any) => s.id === p.site_id)) || "Building";
    await waButtons(from, "Which building is packed?", ps!.slice(0, 3).map((p: any) => ["P." + p.id, nm(p)] as [string, string]));
    return true;
  }
  // Anything else: a short pointer, at most every 6 hours
  const since = new Date(Date.now() - 6 * 36e5).toISOString();
  const { count } = await db.from("msg_log").select("id", { count: "exact", head: true }).eq("kind", "vendor_help").eq("phone", from).gte("created_at", since);
  if (!count) {
    const r = await waText(from, "Hi " + ks[0].public_name + ". Reply ORDERS to see today's orders, or tap the buttons on ChopPool's messages. Nobody reads other replies here, so for anything else contact the ChopPool team. Your page: " + APP + "/?k=" + ks[0].token);
    await log("vendor_help", from, "whatsapp", r.ok ? "sent" : "failed", r.error || "", r.ref || null, ks[0].id);
  }
  return true;
}

// WhatsApp replies and delivery receipts
async function fromMeta(p: any) {
  for (const entry of p?.entry || []) for (const ch of entry?.changes || []) {
    const v = ch?.value || {};
    for (const st of v.statuses || []) {
      const status = String(st.status || "");
      if (!["delivered", "read", "failed"].includes(status)) continue;
      const { data: row } = await db.from("msg_log").select("id, kind, kitchen_id").eq("ref", st.id).maybeSingle();
      if (!row) continue;
      await db.from("msg_log").update({ status, detail: status === "failed" ? JSON.stringify(st.errors || []).slice(0, 300) : null }).eq("id", row.id);
      // An invite WhatsApp couldn't deliver: try SMS, else it goes to the team
      if (status === "failed" && row.kind === "vendor_invite" && row.kitchen_id) await sendInvite(row.kitchen_id, ["whatsapp"]);
    }
    for (const m of v.messages || []) {
      const from = String(m.from || "");
      await log("inbound", from, "whatsapp", "received", m.type === "text" ? String(m.text?.body || "") : "[" + m.type + "]");
      try { if (await fromVendor(m, from)) continue; } catch (e) { console.error("vendor", (e as Error).message); continue; }   // update 66
      const since = new Date(Date.now() - 12 * 36e5).toISOString();
      const { count } = await db.from("msg_log").select("id", { count: "exact", head: true }).eq("kind", "auto_reply").eq("phone", from).gte("created_at", since);
      if (count) continue;   // one auto-reply per person every 12 hours
      const s = await settings();
      const body = s.msg_reply || "Hi! This number only sends ChopPool codes and alerts, so nobody reads replies here. For help, email support@choppool.com or chat with us in the ChopPool app.";
      const r = await whatsapp({ to: from, type: "text", text: { body } });
      await log("auto_reply", from, "whatsapp", r.ok ? "sent" : "failed", r.error || "", r.ref || null);
    }
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const url = new URL(req.url);
  // Meta checks the webhook once when you save it
  if (req.method === "GET") {
    const vt = env("WHATSAPP_VERIFY_TOKEN");
    if (url.searchParams.get("hub.mode") === "subscribe" && vt && same(url.searchParams.get("hub.verify_token") || "", vt)) return new Response(url.searchParams.get("hub.challenge") || "", { status: 200 });
    return new Response("Forbidden", { status: 403 });
  }
  if (req.method !== "POST") return json({ error: "Use POST" }, 405);
  const body = await req.text();

  // 1. Supabase Auth: a customer's phone sign-in code
  if (req.headers.get("webhook-id")) {
    if (!(await signedBySupabase(req, body))) return hookFail(401, "Not signed by Supabase");
    let p: any; try { p = JSON.parse(body); } catch (_) { return hookFail(400, "Bad request"); }
    const phone = ghPhone(p?.user?.phone), otp = String(p?.sms?.otp || "");
    if (!phone) return hookFail(400, "ChopPool sends codes to Ghana numbers only.");   // also stops foreign numbers running up the bill
    if (!/^\d{4,10}$/.test(otp)) return hookFail(400, "No code to send");
    const r = await codeMsg(phone, otp, "login_code");
    if (!r.ok) return hookFail(r.error === "no channel is switched on" ? 503 : 502, r.error === "no channel is switched on" ? "Codes can't be sent right now. Try email instead." : "We couldn't send your code. Try again in a minute.");
    return new Response("{}", { status: 200, headers: { "content-type": "application/json" } });
  }

  // 2. Meta: replies and delivery receipts
  if (req.headers.get("x-hub-signature-256")) {
    if (!(await signedByMeta(req, body))) return new Response("Bad signature", { status: 401 });
    try { await fromMeta(JSON.parse(body)); } catch (e) { console.error("meta", (e as Error).message); }
    return new Response("ok", { status: 200 });
  }

  // 3. The app
  let p: any; try { p = JSON.parse(body || "{}"); } catch (_) { return json({ error: "Bad request" }, 400); }
  try {
    if (p.action === "invite") {   // the customer who invited her, once
      const user = await caller(req);
      if (!user) return json({ error: "Sign in to invite a vendor." }, 401);
      const { data: k } = await db.from("kitchens").select("id, added_by, invite_status").eq("id", String(p.kitchen || "")).maybeSingle();
      if (!k || k.added_by !== user.id) return json({ error: "Vendor not found." }, 404);
      if (k.invite_status !== "pending") return json({ status: k.invite_status });
      return json(await sendInvite(k.id));
    }
    if (p.action === "vendor_link") {   // team: send a vendor her page link from the ChopPool number (template vendor_page_link; SMS if WhatsApp can't)
      if (!(await isTeam(await caller(req)))) return json({ error: "Only the ChopPool team can do this." }, 403);
      const { data: k } = await db.from("kitchens").select("id, public_name, phone, token, archived").eq("id", String(p.kitchen || "")).maybeSingle();
      if (!k || k.archived) return json({ error: "Vendor not found." }, 404);
      if (!k.phone) return json({ error: "Add the vendor's WhatsApp number first." }, 400);
      const r = await deliver("vendor_link", k.phone, [env("WA_TEMPLATE_VENDOR_LINK", "vendor_page_link"), [k.public_name], k.token],
        `Hello ${k.public_name}, this is your ChopPool page. Confirm the days you cook, see each pool's orders, and mark food ready. Keep this link private: ${APP}/?k=${k.token}`, k.id);
      return r.ok ? json({ ok: true, channel: r.channel }) : json({ error: "It didn't go through (" + (r.error || "no channel") + ")" }, 502);
    }
    if (p.action === "vendor_code") {   // Forgot PIN
      const phone = ghPhone(p.phone);
      if (!phone) return json({ error: "Enter your 10-digit phone number, like 024 123 4567." }, 400);
      const { data: k } = await db.from("kitchens").select("id, invite_status").eq("phone", phone).eq("archived", false).maybeSingle();
      if (!k || ["declined", "merged"].includes(k.invite_status || "")) return json({ ok: true });   // same answer either way
      const { data: a } = await db.from("vendor_auth").select("reset_last_at, reset_day, reset_count").eq("kitchen_id", k.id).maybeSingle();
      const today = new Date().toISOString().slice(0, 10), countToday = a?.reset_day === today ? a.reset_count : 0;
      if (a?.reset_last_at && Date.now() - Date.parse(a.reset_last_at) < 60e3) return json({ error: "We've just sent a code. Wait a minute before asking again." }, 429);
      if (countToday >= 5) return json({ error: "Too many codes today. Call ChopPool and we'll help you sign in." }, 429);
      const code = sixDigits();
      await db.from("vendor_auth").upsert({ kitchen_id: k.id, reset_hash: await sha256(code), reset_expires: new Date(Date.now() + 10 * 60e3).toISOString(), reset_tries: 0,
        reset_last_at: new Date().toISOString(), reset_day: today, reset_count: countToday + 1 }, { onConflict: "kitchen_id" });
      const r = await codeMsg(phone, code, "vendor_code");
      if (!r.ok) return json({ error: "We couldn't send a code right now. Call ChopPool and we'll help you sign in." }, 503);
      return json({ ok: true, channel: r.channel });
    }
    if (p.action === "status" || p.action === "test") {   // team only
      if (!(await isTeam(await caller(req)))) return json({ error: "Only the ChopPool team can do this." }, 403);
      if (p.action === "status") return json({ whatsapp: !!env("WHATSAPP_TOKEN"), sms: !!env("ARKESEL_API_KEY"), webhook: !!env("WHATSAPP_APP_SECRET") && !!env("WHATSAPP_VERIFY_TOKEN"), channels: await channels() });
      const phone = ghPhone(p.phone);
      if (!phone) return json({ error: "Enter a 10-digit Ghana number." }, 400);
      const code = sixDigits();
      if (p.channel === "whatsapp" || p.channel === "sms") {
        if (!(await channels()).includes(p.channel)) return json({ error: (p.channel === "sms" ? "SMS" : "WhatsApp") + " isn't switched on or set up yet." }, 400);
        const r = p.channel === "whatsapp" ? await waTemplate(phone, env("WA_TEMPLATE_CODE", "login_code"), [code], code) : await sms(phone, `ChopPool test: your code is ${code}.`);
        await log("test", phone, p.channel, r.ok ? "sent" : "failed", r.error || "", r.ref || null);
        return json(r.ok ? { ok: true, channel: p.channel } : { error: r.error }, r.ok ? 200 : 502);
      }
      const r = await codeMsg(phone, code, "test");
      return json(r.ok ? { ok: true, channel: r.channel } : { error: r.error }, r.ok ? 200 : 502);
    }
    return json({ error: "Unknown request" }, 400);
  } catch (e) {
    console.error("sms", (e as Error).message);
    return json({ error: "Something went wrong. Try again in a minute." }, 500);
  }
});
