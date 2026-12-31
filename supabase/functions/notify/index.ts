// ChopPool push alerts. The app calls this after something happens (an order, a seller confirming,
// a status change). It reads the real state from the database, decides who should hear about it,
// sends each alert once (push_log), and removes phones that have switched alerts off.
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";
// update 72: "InvestCorp · Dzorwulu", the building's name with its area (just the name when there's none, or the name already says it)
const label = (x: any): string => { if (!x || !x.name) return ""; const a = String(x.area || "").trim(); return a && !String(x.name).toLowerCase().includes(a.toLowerCase()) ? x.name + " · " + a : String(x.name); };

const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
webpush.setVapidDetails(Deno.env.get("VAPID_SUBJECT") || "mailto:hello@choppool.app", Deno.env.get("VAPID_PUBLIC_KEY")!, Deno.env.get("VAPID_PRIVATE_KEY")!);
const APP = (Deno.env.get("APP_URL") || "https://choppool.com").replace(/\/$/, "");
const money = (n: number) => "GHS " + Number(n).toFixed(2);

async function once(key: string) {   // true the first time a key is seen
  const { data } = await db.from("push_log").upsert({ key }, { onConflict: "key", ignoreDuplicates: true }).select("key");
  return !!(data && data.length);
}
// Every alert is also saved for the bell (7 days), so it shows on every phone even if the push never arrived (update 35).
// subs.to says who it's for: { orders } (customers: by account, or by order when they have no account), { users }, { kitchen }, { rider }.
async function record(to: any, title: string, body: string, url: string, tag: string, type: string) {
  if (!to) return;
  const rows: any[] = [], base = { title, body, url, tag, type: type || null };
  if (to.orders) {
    const users = [...new Set((to.orders as any[]).map((o) => o.user_id).filter(Boolean))];
    users.forEach((u) => rows.push({ ...base, user_id: u }));
    (to.orders as any[]).filter((o) => !o.user_id).forEach((o) => rows.push({ ...base, order_id: o.id }));
  }
  (to.users || []).forEach((u: string) => rows.push({ ...base, user_id: u }));
  if (to.kitchen) rows.push({ ...base, kitchen_id: to.kitchen });
  if (to.rider) rows.push({ ...base, rider_id: to.rider });
  if (rows.length) { try { await db.from("notifications").insert(rows); } catch (_) { /* before update 35 the table doesn't exist: pushes still go out */ } }
}
const forWho = (subs: any[], to: any) => Object.assign(subs, { to });
// type: the alert kind a customer can switch off in Account > Notifications (vendor, rider and team alerts have none)
async function send(subs: any[], title: string, body: string, url: string, tag: string, type = "") {
  await record((subs as any).to, title, body, url, tag, type);
  const seen = new Set<string>();
  for (const s of subs || []) {
    if (seen.has(s.endpoint)) continue; seen.add(s.endpoint);
    if (type && Array.isArray(s.mute) && s.mute.includes(type)) continue;
    try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ title, body, url, tag })); }
    catch (e: any) { if (e && (e.statusCode === 404 || e.statusCode === 410)) await db.from("push_subs").delete().eq("endpoint", s.endpoint); }
  }
}
async function customerSubs(orders: any[]) {
  const users = [...new Set(orders.map((o) => o.user_id).filter(Boolean))], ids = orders.map((o) => o.id);
  const out: any[] = [];
  if (users.length) { const { data } = await db.from("push_subs").select("*").in("user_id", users); out.push(...(data || [])); }
  if (ids.length) { const { data } = await db.from("push_subs").select("*").overlaps("order_ids", ids); out.push(...(data || [])); }
  return forWho(out, { orders });
}
// ---------- Vendors on WhatsApp (update 56): new pool, reminder, orders closed ----------
// Sent to the vendor's number and, for a branch, also the branch phone. WhatsApp first (or SMS, per Admin › Settings › Messages);
// each alert once (push_log key "wa:..."). Needs the WHATSAPP_TOKEN secret and approved templates; the team can switch a vendor off.
const env = (k: string, d = "") => Deno.env.get(k) || d;
const ghPhone = (p: unknown) => { const d = String(p || "").replace(/\D/g, ""); return /^0\d{9}$/.test(d) ? "233" + d.slice(1) : /^233\d{9}$/.test(d) ? d : null; };
async function seen(key: string) { const { data } = await db.from("push_log").select("key").eq("key", key).maybeSingle(); return !!data; }
// buttons: the template's dynamic buttons in order: { url } (a link ending) or { payload } (a quick reply). Default: one URL button.
async function waSend(to: string, name: string, body: string[], button: string, buttons: any[] | null = null) {
  try {
    const btns = (buttons || [{ url: button }]).map((b, i) => b.payload != null
      ? { type: "button", sub_type: "quick_reply", index: String(i), parameters: [{ type: "payload", payload: b.payload }] }
      : { type: "button", sub_type: "url", index: String(i), parameters: [{ type: "text", text: b.url }] });
    const r = await fetch(`https://graph.facebook.com/${env("WHATSAPP_API_VERSION", "v24.0")}/${env("WHATSAPP_PHONE_ID", "1452676334597552")}/messages`, {
      method: "POST", headers: { Authorization: "Bearer " + env("WHATSAPP_TOKEN"), "Content-Type": "application/json" },
      body: JSON.stringify({ messaging_product: "whatsapp", to, type: "template", template: { name, language: { code: env("WHATSAPP_LANG", "en") }, components: [
        { type: "body", parameters: body.map((text) => ({ type: "text", text })) }, ...btns] } }) });
    const out = await r.json().catch(() => ({}));
    return r.ok ? { ok: true, ref: out?.messages?.[0]?.id } : { ok: false, error: "whatsapp " + r.status + ": " + (out?.error?.error_data?.details || out?.error?.message || "error") };
  } catch (e) { return { ok: false, error: "whatsapp: " + (e as Error).message }; }
}
async function waText(to: string, body: string) {
  try {
    const r = await fetch(`https://graph.facebook.com/${env("WHATSAPP_API_VERSION", "v24.0")}/${env("WHATSAPP_PHONE_ID", "1452676334597552")}/messages`, {
      method: "POST", headers: { Authorization: "Bearer " + env("WHATSAPP_TOKEN"), "Content-Type": "application/json" },
      body: JSON.stringify({ messaging_product: "whatsapp", to, type: "text", text: { body, preview_url: false } }) });
    return r.ok;
  } catch (_) { return false; }
}
async function smsSend(to: string, message: string) {
  try {
    const r = await fetch("https://sms.arkesel.com/api/v2/sms/send", { method: "POST", headers: { "api-key": env("ARKESEL_API_KEY"), "Content-Type": "application/json" },
      body: JSON.stringify({ sender: env("SMS_SENDER", "ChopPool"), recipients: [to], message }) });
    const out = await r.json().catch(() => ({}));
    return r.ok && String(out.status || "success").toLowerCase() === "success" ? { ok: true } : { ok: false, error: "sms " + r.status };
  } catch (e) { return { ok: false, error: "sms: " + (e as Error).message }; }
}
async function vendorPhones(k: any) {
  const out = new Set<string>(), own = ghPhone(k.whatsapp);
  if (k.parent_id) { const { data: m } = await db.from("kitchens").select("phone,whatsapp").eq("id", k.parent_id).single(); const p = m && (m.phone || ghPhone(m.whatsapp)); if (p) out.add(p); }
  else if (k.phone) out.add(k.phone);
  if (own) out.add(own);
  return [...out];
}
// body: the template's values; text: the same message for SMS.
// opt.buttons: the template's buttons; opt.max: longest value (WhatsApp allows ~1000); opt.fallback: [template, body, buttons]
// tried when the first template isn't approved yet. She can switch WhatsApp off on her page (update 66): app alerts only then.
async function vendorWA(k: any, key: string, template: string, body: string[], text: string, opt: any = {}) {
  if (!k || k.wa_alerts === false || k.wa_orders === false || !(await once("wa:" + key))) return;
  const { data: s } = await db.from("settings").select("msg_first, wa_ready, sms_ready").eq("id", 1).single();
  const order = (s && s.msg_first === "sms" ? ["sms", "whatsapp"] : ["whatsapp", "sms"])
    .filter((c) => c === "whatsapp" ? (!s || s.wa_ready !== false) && !!env("WHATSAPP_TOKEN") : !!(s && s.sms_ready) && !!env("ARKESEL_API_KEY"));
  const link = APP + "/?k=" + k.token, clean = (b: string[]) => b.map((x) => String(x).replace(/\s+/g, " ").slice(0, opt.max || 120));
  for (const to of await vendorPhones(k)) {
    for (const c of order) {
      let r: any, used = template;
      if (c === "whatsapp") {
        r = await waSend(to, template, clean(body), k.token, opt.buttons || null);
        if (!r.ok && opt.fallback) { used = opt.fallback[0]; r = await waSend(to, used, clean(opt.fallback[1]), k.token, opt.fallback[2] || null); }
      } else r = await smsSend(to, text + " " + link);
      try { await db.from("msg_log").insert({ kind: "vendor_alert", phone: to, channel: c, status: r.ok ? "sent" : "failed", detail: (r.error || used).slice(0, 300), ref: r.ref || null, kitchen_id: k.id }); } catch (_) { /* log is optional */ }
      if (r.ok) break;
    }
  }
}
// Button ids carry what was tapped (the sms function reads them): base64url JSON
const enc = (o: unknown) => btoa(unescape(encodeURIComponent(JSON.stringify(o)))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
// "Heritage Tower: Waakye × 3, Jollof × 2 (+ Fish × 3) · Ridge Hostel: Jollof × 2", buildings in the order their first order came in
function closedLine(pools: any[], orders: any[], sites: Record<string, string>) {
  const first = (p: any) => orders.filter((o) => o.pool_id === p.id).reduce((m, o) => (o.created_at < m ? o.created_at : m), "9999");
  return [...pools].sort((a, b) => (first(a) < first(b) ? -1 : 1)).map((p) => {
    const d: Record<string, number> = {}, x: Record<string, number> = {};
    orders.filter((o) => o.pool_id === p.id).forEach((o) => { d[o.item_name] = (d[o.item_name] || 0) + o.qty;
      (o.addons || []).filter((a: any) => Number(a.price) > 0).forEach((a: any) => { x[a.name] = (x[a.name] || 0) + o.qty * Math.max(1, Number(a.qty) || 1); }); });
    const ex = Object.entries(x).sort((a, b) => b[1] - a[1]).map(([nm, q]) => nm + " × " + q);
    return Object.keys(d).length ? (sites[p.site_id] || "Building") + ": " + Object.entries(d).sort((a, b) => b[1] - a[1]).map(([nm, q]) => nm + " × " + q).join(", ") + (ex.length ? " (+ " + ex.join(", ") + ")" : "") : "";
  }).filter(Boolean).join(" · ");
}
const mealsTxt = (n: number) => n + " meal" + (n === 1 ? "" : "s");

const kitchenSubs = async (kid: string) => forWho((await db.from("push_subs").select("*").eq("kitchen_id", kid)).data || [], { kitchen: kid });
const riderSubs = async (rid: string) => forWho((await db.from("push_subs").select("*").eq("rider_id", rid)).data || [], { rider: rid });

// actor: the order whose change triggered this (its customer isn't alerted about their own action)
async function poolEvents(poolId: string, opened = false, actor: any = null) {
  const { data: p } = await db.from("pools").select("*").eq("id", poolId).single(); if (!p) return;
  // update 53: a pool only counts once someone has paid into it (no "New pool" for the vendor, no alerts before then)
  if ("live_at" in p && !p.live_at) return;
  const [{ data: k }, { data: site }, { data: s }, { data: orders }] = await Promise.all([
    db.from("kitchens").select("*").eq("id", p.kitchen_id).single(), db.from("sites").select("*").eq("id", p.site_id).single(),
    db.from("settings").select("*").eq("id", 1).single(), db.from("orders").select("*").eq("pool_id", p.id).neq("status", "cancelled")]);
  const live = (orders || []).filter((o: any) => !["quote_requested", "quoted"].includes(o.status)), meals = live.reduce((t: number, o: any) => t + o.qty, 0);
  const notMe = (o: any) => !actor || (actor.user_id ? o.user_id !== actor.user_id : o.id !== actor.id && o.phone !== actor.phone);
  const cust = (skipActor = false) => customerSubs(skipActor ? live.filter(notMe) : live), url = APP + "/#order";
  if (p.status === "waiting" && await once("new_pool:" + p.id))
    await send(await kitchenSubs(k.id), "New pool at " + label(site), laterDay(p) ? "Customers want lunch from you on " + dayName(p.order_date) + ". Confirm you're cooking by " + ampm(s.next_day_confirm_by || "08:30") + " that morning."
      : "Customers want lunch from you today. Confirm you're cooking by " + hhmm(waitUntil(p, s)) + ".", APP + "/#kitchen-" + k.token, "pool-" + p.id);
  if (p.status === "waiting" && meals) {
    const by = laterDay(p) ? ampm(s.next_day_confirm_by || "08:30") + " on " + dayName(p.order_date) : hhmm(waitUntil(p, s));
    await vendorWA(k, "newpool:" + p.id, "vendor_new_pool", [k.public_name, label(site), mealsTxt(meals), by],
      "ChopPool: new lunch pool at " + label(site) + ", " + mealsTxt(meals) + " so far. Confirm you're cooking by " + by + ".");
  }
  // The vendor is already cooking (always cooking, or confirmed for the day): the pool opened by itself, so tell them it started
  if (p.status === "collecting" && meals && !(await seen("new_pool:" + p.id)) && await once("auto_start:" + p.id))
    await send(await kitchenSubs(k.id), "New pool at " + label(site), meals + " meal" + (meals > 1 ? "s" : "") + " so far. Orders close at " + ampm(s.cutoff) + "; you'll get the final count then.", APP + "/#kitchen-" + k.token, "pool-" + p.id);
  // Already cooking that day: just so she knows (nothing to confirm). Its own template: vendor_pool_open.
  if (p.status === "collecting" && meals)
    await vendorWA(k, "newpool:" + p.id, "vendor_pool_open", [k.public_name, label(site), mealsTxt(meals), ampm(s.cutoff)],
      "ChopPool: a new lunch pool opened at " + label(site) + ", " + mealsTxt(meals) + " so far. Nothing to confirm. Orders close at " + ampm(s.cutoff) + ", then we send the final count.");
  if (opened && p.status === "collecting" && meals && await once("pool_open:" + p.id))
    await send(await cust(), k.public_name + " is cooking", "Your pool at " + label(site) + " is open. Share it so delivery gets cheaper.", url, "pool-" + p.id, "confirm");
  const poolSize = Math.max(5, Math.min(Number(k.pool_size || s.max_meals), Number(s.pool_ceiling || 15)));   // the vendor's pool size (update 28)
  if (p.status === "collecting" && meals === poolSize - 1 && await once("seat1:" + p.id))
    await send(await cust(true), "1 seat left", "Your pool at " + label(site) + " is almost full. Delivery is at its lowest.", url, "pool-" + p.id, "almost");
  // ChopFam (update 61): as the pool grows (3, 5, 8, 12, 16, 20 people), tell those already in it that new ChopPoolers joined.
  // Skipped when the pool is nearly full ("1 seat left" says it then). Newcomers aren't told about themselves.
  if (p.status === "collecting" && actor && meals < poolSize - 1) {
    const firstAt = new Map<string, string>();
    for (const o of live) { const id = String(o.user_id || o.phone); if (!firstAt.has(id) || o.created_at < firstAt.get(id)!) firstAt.set(id, o.created_at); }
    const people = [...firstAt.entries()].sort((a, b) => a[1] < b[1] ? -1 : 1).map((x) => x[0]), MS = [3, 5, 8, 12, 16, 20], i = MS.indexOf(people.length);
    if (i >= 0 && await once("joined:" + p.id + ":" + people.length)) {
      const n = people.length - (i ? MS[i - 1] : 1), newbies = new Set(people.slice(-n));
      await send(await customerSubs(live.filter((o: any) => !newbies.has(String(o.user_id || o.phone)))),
        n + " ChopPooler" + (n === 1 ? "" : "s") + " just joined your " + k.public_name + " pool",
        people.length + " ChopPoolers in it now, so delivery is getting cheaper. Share it to bring it down more.", url, "pool-" + p.id, "joined");
    }
  }
  if (p.status === "arriving" && await once("arriving:" + p.id))
    await send(await cust(), "Lunch is about 5 minutes away", site.handoff === "host" ? "It's coming to " + site.drop_point + "." : "Meet the rider at " + site.drop_point + " with your code.", url, "pool-" + p.id, "arriving");
  if (p.status === "delivered" && await once("delivered:" + p.id))
    await send(await cust(), "Your lunch is here", site.handoff === "host" ? "Collect it from " + (site.host_label || site.drop_point) + " with your code, like K-27."
      : "The rider is at " + site.drop_point + " and waits " + (s.arrival_window_min || 10) + " minutes. Bring your code.", url, "pool-" + p.id, "arriving");
  // update 67: test pools never alert riders
  if (p.rider_id && !p.is_test && !["delivered", "cancelled"].includes(p.status) && await once("rider:" + p.id + ":" + p.rider_id)) {
    const { data: r } = await db.from("riders").select("*").eq("id", p.rider_id).single();
    if (r) await send(await riderSubs(r.id), "New pickup", k.public_name + " → " + label(site) + ", " + meals + " meals.", APP + "/#rider-" + r.token, "rider-" + p.id);
  }
}
const quoteMins = (o: any) => o.quote_pay_by ? Math.max(1, Math.round((Date.parse(o.quote_pay_by) - Date.now()) / 6e4)) : 15;
const distKm = (a: any, b: any) => { const r = Math.PI / 180, x = (b.lng - a.lng) * r * Math.cos((a.lat + b.lat) * r / 2), y = (b.lat - a.lat) * r; return Math.sqrt(x * x + y * y) * 6371; };
// Pools for a later day give the vendor until the "confirm by" time that morning
const laterDay = (p: any) => p.order_date > String(p.created_at).slice(0, 10);
const dayName = (d: string) => new Date(d + "T00:00:00Z").toLocaleDateString("en-GB", { weekday: "long", timeZone: "UTC" });
// Same rule as the database: later day -> confirm-by time that morning; same day -> until the confirm-by time if earlier,
// otherwise the usual minutes; never past the cut-off
function waitUntil(p: any, s: any) {
  const by = String(s.next_day_confirm_by || "08:30").slice(0, 5), cut = String(s.cutoff).slice(0, 5);
  const confirmAt = new Date(p.order_date + "T" + (by < cut ? by : cut) + ":00Z");
  if (laterDay(p)) return confirmAt;
  const cutAt = new Date(p.order_date + "T" + cut + ":00Z");
  return new Date(Math.min(cutAt.getTime(), Math.max(Date.parse(p.created_at) + s.accept_timeout_min * 6e4, confirmAt.getTime())));
}
// Times in messages read 10:30 am / 12:30 pm
const ampm = (t: string) => { const [h, m] = String(t).slice(0, 5).split(":").map(Number); return ((h % 12) || 12) + ":" + String(m).padStart(2, "0") + (h < 12 ? " am" : " pm"); };
const hhmm = (d: Date) => ampm(d.toISOString().slice(11, 16));
async function orderEvents(orderId: string) {
  const { data: o } = await db.from("orders").select("*").eq("id", orderId).single(); if (!o) return;
  const { data: k } = await db.from("kitchens").select("*").eq("id", o.kitchen_id).single();
  // Update 57: the vendor ran out of something on this order: ask the customer to choose
  const { data: sh } = await db.from("order_shortages").select("id,name").eq("order_id", o.id).eq("status", "waiting");
  for (const x of sh || []) if (await once("short:" + x.id))
    await send(await customerSubs([o]), (k ? k.public_name : "Your vendor") + " ran out of " + x.name, "Choose a swap or get your money back (code " + o.code + "). No answer in 15 minutes = money back.", APP + "/#orders", "order-" + o.id, "shortage");
  if (o.status === "quote_requested" && await once("special:" + o.id))
    await send(await kitchenSubs(o.kitchen_id), "Custom order to price", o.qty + " × " + o.item_name + ": " + o.special_request, APP + "/#kitchen-" + k.token, "special-" + o.id);
  if (o.status === "quoted" && await once("quoted:" + o.id + ":" + o.quote_price))
    await send(await customerSubs([o]), "Your request is priced", k.public_name + " priced it at " + money(o.quote_price) + " a meal. Pay within " + quoteMins(o) + " minutes to keep it.", APP + "/#order", "order-" + o.id, "priced");
  // The team confirmed the mobile money payment (orders paid only from the wallet are confirmed at once and need no alert)
  // (not for Paystack: the customer has just paid in the app and sees it there)
  if (o.status === "paid" && o.momo_ref && o.momo_ref !== "BASKET" && !String(o.momo_ref).startsWith("PSK:") && await once("paidok:" + o.id)) {
    const { data: pl } = await db.from("pools").select("status,order_date").eq("id", o.pool_id).single();
    const day = pl && pl.order_date > new Date().toISOString().slice(0, 10) ? "tomorrow" : "today";
    await send(await customerSubs([o]), "Payment confirmed · code " + o.code,
      pl && pl.status === "waiting" ? "You're in. We'll tell you as soon as " + k.public_name + " confirms they're cooking." : "You're in for lunch " + day + " from " + k.public_name + ".",
      APP + "/#order", "order-" + o.id, "confirm");
  }
  // Payment we couldn't find, or short: the customer can fix it from Orders before cut-off (always sent; not a type you can switch off)
  if (o.status === "pending" && o.pay_issue && await once("payissue:" + o.id + ":" + o.pay_issue + ":" + (o.momo_ref || "")))
    await send(await customerSubs([o]), o.pay_issue === "short" ? "Your payment was short" : "We couldn't find your payment",
      (o.pay_issue === "short" ? "We received " + money(o.amount_received || 0) + ". Pay the rest" : "Check the mobile money transaction ID or pay again") + " before orders close so your lunch counts.", APP + "/#order", "order-" + o.id);
  if (o.status === "cancelled" && o.cancel_reason === "Payment not received" && await once("unpaid:" + o.id))
    await send(await customerSubs([o]), "Order cancelled", "We didn't receive your payment before orders closed, so code " + o.code + " was cancelled.", APP + "/#order", "order-" + o.id);
  if (o.status === "cancelled" && ["Special request not paid in time", "Custom order not paid in time", "The seller didn't price your request in time"].includes(o.cancel_reason || "") && await once("quoteclosed:" + o.id))
    await send(await customerSubs([o]), "Custom order closed", (o.cancel_reason || "").replace("Special request", "Custom order") + ", so code " + o.code + " was released. Nothing was charged.", APP + "/#order", "order-" + o.id);
  if (o.status === "cancelled" && ["Special request not paid before cut-off", "Custom order not paid before cut-off"].includes(o.cancel_reason) && await once("unpaidquote:" + o.id))
    await send(await customerSubs([o]), "Custom order closed", "Orders closed before your custom order was paid, so code " + o.code + " was released. Nothing was charged.", APP + "/#order", "order-" + o.id);
  if (o.status === "cancelled" && /^The seller can't/.test(o.cancel_reason || "") && await once("declined:" + o.id))
    await send(await customerSubs([o]), k.public_name + " can't do your request", (o.cancel_reason || "") + ". Nothing was charged.", APP + "/#order", "order-" + o.id, "confirm");
  await poolEvents(o.pool_id, false, o);
}

// Runs every minute (Supabase schedule) and whenever a vendor or team page is open:
// reminds vendors who haven't confirmed, tells customers when a pool is cancelled, and sends each vendor a cut-off summary.
// update 66: as each customer answers "out of something" (or the 15 minutes run out), the vendor hears on WhatsApp what to pack,
// with her new total. Only while WhatsApp lets ChopPool write freely (she messaged in the last 23 hours); her page always shows it.
async function vendorShortUpdates() {
  const { data: xs } = await db.from("order_shortages").select("id,order_id,kitchen_id,order_date,kind,name,status,swap_to,credited")
    .neq("status", "waiting").gte("resolved_at", new Date(Date.now() - 2 * 36e5).toISOString()).eq("by_team", false).limit(200);
  const byK: Record<string, any[]> = {};
  for (const x of xs || []) if (!(await seen("washort:" + x.id))) (byK[x.kitchen_id] = byK[x.kitchen_id] || []).push(x);
  for (const kid of Object.keys(byK)) {
    const { data: k } = await db.from("kitchens").select("*").eq("id", kid).single();
    if (!k || k.wa_alerts === false || k.wa_orders === false || !env("WHATSAPP_TOKEN")) { for (const x of byK[kid]) await once("washort:" + x.id); continue; }
    const { data: os } = await db.from("orders").select("id,code,pool_id").in("id", byK[kid].map((x) => x.order_id));
    const { data: ps } = await db.from("pools").select("id,site_id").in("id", (os || []).map((o: any) => o.pool_id));
    const { data: sts } = await db.from("sites").select("id,name,area").in("id", (ps || []).map((p: any) => p.site_id));
    const site = (o: any) => { const p = (ps || []).find((y: any) => y.id === o?.pool_id); return label((sts || []).find((y: any) => y.id === p?.site_id)); };
    const lines = byK[kid].map((x) => { const o = (os || []).find((y: any) => y.id === x.order_id);
      return "*" + (o?.code || "") + "* " + site(o) + ": " + (x.status === "swapped" ? "pack " + x.swap_to + " instead of " + x.name : x.credited === "cancelled" ? "cancelled, don't pack it" : "don't pack " + x.name + " (refunded)"); });
    const { data: mo } = await db.rpc("kitchen_day_money", { p_token: k.token, p_date: byK[kid][0].order_date });
    const body = "Customer answers:\n" + lines.join("\n") + (mo ? "\n\nYou now receive *GHS " + Number(mo.receive).toFixed(2) + "*" : "");
    for (const to of await vendorPhones(k)) {
      const { count } = await db.from("wa_inbox").select("id", { count: "exact", head: true }).eq("phone", to).gte("created_at", new Date(Date.now() - 23 * 36e5).toISOString());
      if (count) await waText(to, body);
    }
    for (const x of byK[kid]) await once("washort:" + x.id);
  }
}

async function tick() {
  try { await db.rpc("shortage_expire"); } catch (_) { /* update 57: no answer in 15 minutes -> money back */ }
  try { await vendorShortUpdates(); } catch (_) { /* before update 66 */ }
  await db.rpc("housekeeping");
  const { data: s } = await db.from("settings").select("*").eq("id", 1).single(); if (!s) return;
  const now = new Date(), today = now.toISOString().slice(0, 10), since = new Date(now.getTime() - 2 * 864e5).toISOString().slice(0, 10);
  // Orders the database cancelled on its own at cut-off (payment never arrived, custom order never paid): tell the customer
  const { data: autoCancelled } = await db.from("orders").select("id").eq("status", "cancelled")
    .in("cancel_reason", ["Payment not received", "Special request not paid before cut-off", "Custom order not paid before cut-off"]).gte("order_date", since);
  for (const o of autoCancelled || []) await orderEvents(o.id);
  const { data: qClosed } = await db.from("orders").select("id").eq("status", "cancelled")
    .in("cancel_reason", ["Special request not paid in time", "Custom order not paid in time", "The seller didn't price your request in time"]).gte("order_date", since);
  for (const o of qClosed || []) await orderEvents(o.id);

  // Cashback posted to a wallet in the last 15 minutes: tell the customer
  const { data: cb } = await db.from("wallet_entries").select("order_id,amount,user_id").like("reason", "Delivery cashback%").gte("created_at", new Date(now.getTime() - 15 * 6e4).toISOString());
  for (const e of cb || []) if (await once("cashback:" + e.order_id))
    await send(forWho((await db.from("push_subs").select("*").eq("user_id", e.user_id)).data || [], { users: [e.user_id] }), money(e.amount) + " cashback added", "Your share of the delivery is back in your ChopPool wallet.", APP + "/#order", "cashback-" + e.order_id, "cashback");

  const cutToday = new Date(today + "T" + String(s.cutoff).slice(0, 5) + ":00Z"), payMin = Number(s.quote_pay_min || 15);
  // Sellers: reminder 15 minutes before pricing for custom orders closes
  const priceBy = new Date(cutToday.getTime() - payMin * 6e4);
  if (now >= new Date(priceBy.getTime() - 15 * 6e4) && now < priceBy) {
    const { data: qs } = await db.from("orders").select("*").eq("status", "quote_requested").eq("order_date", today);
    for (const o of qs || []) if (await once("quoteremind:" + o.id)) {
      const { data: k } = await db.from("kitchens").select("*").eq("id", o.kitchen_id).single();
      if (k) await send(await kitchenSubs(k.id), "Price a custom order", "Price code " + o.code + " before " + priceBy.toISOString().slice(11, 16) + " or it closes.", APP + "/#kitchen-" + k.token, "special-" + o.id);
    }
  }
  // Solo pools: 30 and again 10 minutes before cut-off, tell the only customer (share it, or switch / cancel)
  const soloAt = [30, 10].find(m => now >= new Date(cutToday.getTime() - m * 6e4) && now < new Date(cutToday.getTime() - (m === 30 ? 10 : 0) * 6e4));
  if (soloAt) {
    const { data: tp } = await db.from("pools").select("id,kitchen_id").eq("order_date", today).in("status", ["collecting", "waiting"]);
    for (const p of tp || []) {
      const { data: os } = await db.from("orders").select("*").eq("pool_id", p.id).is("parent_id", null).in("status", ["pending", "paid"]);
      if (!os || new Set(os.map((o: any) => o.phone)).size !== 1 || os.some((o: any) => o.solo_choice)) continue;
      if (await once((soloAt === 30 ? "solo30:" : "solo:") + os[0].id))
        await send(await customerSubs(os), "You're the only one in this pool",
          soloAt === 30 ? "Share it now: everyone who joins makes delivery cheaper. Orders close at " + ampm(s.cutoff) + "."
            : "Delivery is the full trip unless someone joins. Keep it, switch to another pool, or cancel before " + ampm(s.cutoff) + ".",
          APP + "/#order", "solo-" + os[0].id, "solo");
    }
  }
  // On the way: if the rider's phone hasn't said they're close, estimate it from pickup time and road distance (20 km/h)
  const { data: moving } = await db.from("pools").select("*").eq("status", "picked_up").gte("order_date", since);
  for (const p of moving || []) {
    if (!p.picked_up_at) continue;
    const [{ data: k }, { data: si }] = await Promise.all([db.from("kitchens").select("lat,lng").eq("id", p.kitchen_id).single(), db.from("sites").select("lat,lng").eq("id", p.site_id).single()]);
    const km = k && si && k.lat != null && si.lat != null ? distKm(k, si) * 1.3 : 3, mins = km / 20 * 60;
    if (now.getTime() >= Date.parse(p.picked_up_at) + Math.max(0, mins - 5) * 6e4) {
      await db.from("pools").update({ status: "arriving", arriving_at: now.toISOString() }).eq("id", p.id).eq("status", "picked_up");
      await poolEvents(p.id);
    }
  }
  // Pools that just got their first payment (e.g. Paystack confirmed after the customer closed the app): vendor and pool alerts
  const { data: wentLive } = await db.from("pools").select("id").gte("live_at", new Date(now.getTime() - 30 * 6e4).toISOString()).in("status", ["waiting", "collecting"]);
  for (const p of wentLive || []) await poolEvents(p.id);
  // Once a day: forget alert order IDs older than two days
  if (await once("prune:" + today)) { await db.rpc("prune_push_subs"); await db.rpc("prune_notifications").then(() => {}, () => {}); }   // bell keeps 7 days
  const { data: pools } = await db.from("pools").select("*").gte("order_date", since);
  for (const p of pools || []) {
    if (p.status === "waiting" && laterDay(p)) {
      // Next-day pools: one reminder the evening before (18:00) and one an hour before the deadline
      const until = waitUntil(p, s), eve = new Date(Date.parse(p.order_date + "T18:00:00Z") - 864e5);
      const slot = now >= new Date(until.getTime() - 3600e3) ? "morning" : now >= eve ? "evening" : "";
      if (slot && now < until && await once(slot + ":" + p.id)) {
        const [{ data: k }, { data: site }, { data: os }] = await Promise.all([db.from("kitchens").select("*").eq("id", p.kitchen_id).single(), db.from("sites").select("*").eq("id", p.site_id).single(),
          db.from("orders").select("qty").eq("pool_id", p.id).neq("status", "cancelled")]);
        const n = (os || []).reduce((a: number, o: any) => a + o.qty, 0);
        if (k && n) await send(await kitchenSubs(k.id), "Customers are waiting", n + " meal" + (n > 1 ? "s" : "") + " for " + label(site) + " on " + dayName(p.order_date) + ". Confirm you're cooking by " + until.toISOString().slice(11, 16) + ".", APP + "/#kitchen-" + k.token, "pool-" + p.id);
        if (k && n && slot === "morning") await vendorWA(k, "remind:" + p.id, "vendor_reminder", [k.public_name, label(site), mealsTxt(n), hhmm(until)],
          "ChopPool: customers at " + label(site) + " are waiting for " + mealsTxt(n) + ". Confirm you're cooking by " + hhmm(until) + " or the pool closes.");
      }
    }
    if (p.status === "waiting" && !laterDay(p)) {
      // Reminders counted back from the deadline: 15, 10 and 5 minutes left
      const until = waitUntil(p, s), left = Math.max(0, Math.round((until.getTime() - now.getTime()) / 6e4));
      const bucket = left <= 0 ? 0 : left <= 5 ? 5 : left <= 10 ? 10 : left <= 15 ? 15 : 0;
      for (const t of bucket ? [bucket] : []) if (await once("remind" + t + ":" + p.id)) {
        const [{ data: k }, { data: site }, { data: os }] = await Promise.all([db.from("kitchens").select("*").eq("id", p.kitchen_id).single(), db.from("sites").select("*").eq("id", p.site_id).single(),
          db.from("orders").select("qty").eq("pool_id", p.id).neq("status", "cancelled")]);
        const n = (os || []).reduce((a: number, o: any) => a + o.qty, 0);
        if (k && n) await send(await kitchenSubs(k.id), "Customers are waiting", n + " meal" + (n > 1 ? "s" : "") + " for " + label(site) + ". Confirm you're cooking: " + left + " minutes left.", APP + "/#kitchen-" + k.token, "pool-" + p.id);
        if (k && n) await vendorWA(k, "remind:" + p.id, "vendor_reminder", [k.public_name, label(site), mealsTxt(n), hhmm(until)],
          "ChopPool: customers at " + label(site) + " are waiting for " + mealsTxt(n) + ". Confirm you're cooking by " + hhmm(until) + " or the pool closes.");
        break;
      }
    }
    if (p.status === "cancelled" && await once("expired_check:" + p.id)) {
      const { data: os } = await db.from("orders").select("*").eq("pool_id", p.id).in("cancel_reason", ["The seller did not confirm in time", "The vendor isn't cooking today"]);
      if (os && os.length) {
        const { data: k } = await db.from("kitchens").select("public_name").eq("id", p.kitchen_id).single();
        const skip = os.some((o: any) => o.cancel_reason === "The vendor isn't cooking today");
        await send(await customerSubs(os), (k ? k.public_name : "The vendor") + (skip ? " isn't cooking today" : " didn't confirm"), skip ? "You get your money back. Choose another vendor for lunch." : "Your money is back. Tap Order again if they start cooking later.", APP + "/#order", "pool-" + p.id, "confirm");
      }
    }
  }
  // Buildings you approved: tell everyone on the waitlist
  const { data: waits } = await db.from("site_waiters").select("*").is("notified_at", null).limit(500);
  if (waits && waits.length) {
    const ids = [...new Set(waits.map((w: any) => w.site_id))];
    const { data: live } = await db.from("sites").select("id,name,area,status").in("id", ids).eq("status", "active");
    for (const si of live || []) {
      const ws = waits.filter((w: any) => w.site_id === si.id), eps = ws.map((w: any) => w.endpoint).filter(Boolean), us = ws.map((w: any) => w.user_id).filter(Boolean);
      const subs: any[] = [];
      if (eps.length) subs.push(...((await db.from("push_subs").select("*").in("endpoint", eps)).data || []));
      if (us.length) subs.push(...((await db.from("push_subs").select("*").in("user_id", us)).data || []));
      if (await once("site_live:" + si.id)) await send(forWho(subs, { users: us }), label(si) + " is on ChopPool", "Your building is live. Start a pool and others there can join it.", APP + "/#order", "site-" + si.id);
      await db.from("site_waiters").update({ notified_at: new Date().toISOString() }).eq("site_id", si.id).is("notified_at", null);
    }
  }
  // 9:00 am lunch reminder (time in Settings) to everyone with alerts on who hasn't ordered yet, on days a vendor is cooking (update 41)
  const remindAt = new Date(today + "T" + String(s.reminder_time || "09:00").slice(0, 5) + ":00Z"), cutAt = new Date(today + "T" + String(s.cutoff).slice(0, 5) + ":00Z");
  if (now >= remindAt && now < cutAt && now.getTime() - remindAt.getTime() < 2 * 3600e3) {
    const { data: ks } = await db.from("kitchens").select("id").eq("active", true).eq("archived", false);
    let cooking = false; for (const k of ks || []) { const { data: open } = await db.rpc("kitchen_is_open", { p_kitchen: k.id, p_date: today }); if (open) { cooking = true; break; } }
    if (cooking && await once("remind:" + today)) {
      const [{ data: subs }, { data: ordered }] = await Promise.all([
        db.from("push_subs").select("*").is("kitchen_id", null).is("rider_id", null),
        db.from("orders").select("id,user_id,site_id,created_at").eq("order_date", today).neq("status", "cancelled")]);
      const doneUsers = new Set((ordered || []).map((o: any) => o.user_id).filter(Boolean)), doneIds = new Set((ordered || []).map((o: any) => o.id));
      const left = (subs || []).filter((x: any) => !x.is_team && !(x.mute || []).includes("reminder") && !(x.user_id && doneUsers.has(x.user_id)) && !(x.order_ids || []).some((id: string) => doneIds.has(id)));
      // Each person's building: from their latest order (the app keeps the choice on the phone)
      const users = [...new Set(left.map((x: any) => x.user_id).filter(Boolean))];
      const siteOf: Record<string, string> = {};
      if (users.length) { const { data: last } = await db.from("orders").select("user_id,site_id,created_at").in("user_id", users).order("created_at", { ascending: false }).limit(2000);
        (last || []).forEach((o: any) => { if (!siteOf[o.user_id]) siteOf[o.user_id] = o.site_id; }); }
      const { data: sites } = await db.from("sites").select("id,name,area"); const sName: Record<string, string> = {}; (sites || []).forEach((x: any) => { sName[x.id] = label(x); });
      const groups: Record<string, any[]> = {};
      left.forEach((x: any) => { const nm = (x.user_id && sName[siteOf[x.user_id]]) || ""; (groups[nm] = groups[nm] || []).push(x); });
      for (const nm of Object.keys(groups)) {
        const g = groups[nm], us = [...new Set(g.map((x: any) => x.user_id).filter(Boolean))];
        await send(forWho(g, { users: us }), nm ? "Lunch at " + nm + "?" : "Lunchtime is coming",
          nm ? "Order by " + ampm(s.cutoff) + " and share delivery with your building." : "Order by " + ampm(s.cutoff) + " and share delivery with people in your building.",
          APP + "/#order", "remind-" + today, "reminder");
      }
    }
  }
  // Orders closed: tell everyone in each pool (and anyone alone in one) once the cut-off passes
  if (now >= cutAt && now.getTime() - cutAt.getTime() < 3 * 3600e3) {
    const todays = (pools || []).filter((p: any) => p.order_date === today && !["cancelled", "waiting"].includes(p.status));
    for (const p of todays) {
      if (!await once("closed:" + p.id)) continue;
      const [{ data: os }, { data: site }] = await Promise.all([db.from("orders").select("*").eq("pool_id", p.id).in("status", ["paid", "collected"]),
        db.from("sites").select("name,area").eq("id", p.site_id).single()]);
      const live = os || []; if (!live.length) continue;
      const meals = live.reduce((t: number, o: any) => t + o.qty, 0), codes = new Set(live.map((o: any) => o.code)).size, at = site ? label(site) : "your building";
      if (codes === 1) await send(await customerSubs(live), "Orders are closed", "You're the only one in your pool at " + at + ". Your lunch still comes; the full delivery applies.", APP + "/#order", "closed-" + p.id, "solo");
      else await send(await customerSubs(live), "Orders are closed", "Your pool at " + at + " has " + meals + " meals. Delivery is shared, and your cashback comes after lunch.", APP + "/#order", "closed-" + p.id, "confirm");
    }
  }
  // Cut-off summary for each vendor with orders today
  const cut = new Date(today + "T" + String(s.cutoff).slice(0, 5) + ":00Z");
  if (now >= cut && now.getTime() - cut.getTime() < 3 * 3600e3) {
    const live = (pools || []).filter((p: any) => p.order_date === today && !["cancelled", "waiting"].includes(p.status));
    const byK: Record<string, any[]> = {}; live.forEach((p: any) => { (byK[p.kitchen_id] = byK[p.kitchen_id] || []).push(p); });
    for (const kid of Object.keys(byK)) {
      if (!await once("summary:" + kid + ":" + today)) continue;
      const [{ data: k }, { data: os }] = await Promise.all([db.from("kitchens").select("*").eq("id", kid).single(),
        db.from("orders").select("qty,special_request,status,item_name,addons,pool_id,created_at").in("pool_id", byK[kid].map((p: any) => p.id)).in("status", ["pending", "paid", "collected"])]);
      const n = (os || []).reduce((a: number, o: any) => a + o.qty, 0), sp = (os || []).filter((o: any) => o.special_request).length;
      const [h, m] = String(s.delivery_time).slice(0, 5).split(":").map(Number), ready = new Date(Date.UTC(2000, 0, 1, h, m - 30)).toISOString().slice(11, 16);
      if (k && n) {   // WhatsApp: the count by dish
        const by: Record<string, number> = {}; (os || []).forEach((o: any) => { by[o.item_name] = (by[o.item_name] || 0) + o.qty; });
        const list = Object.entries(by).sort((a, b) => b[1] - a[1]), dishes = list.slice(0, 4).map(([d, q]) => d + " × " + q).join(", ") + (list.length > 4 ? " and more" : "");
        // update 66: per building, with [See my orders] (she replies, so the full list can follow as plain messages) and [Open my page]
        const paidOs = (os || []).filter((o: any) => ["paid", "collected"].includes(o.status) && !["quote_requested", "quoted"].includes(o.status));
        const { data: sts } = await db.from("sites").select("id,name,area").in("id", byK[kid].map((p: any) => p.site_id)); const sNames: Record<string, string> = {}; (sts || []).forEach((x: any) => { sNames[x.id] = label(x); });
        const nb = new Set(paidOs.map((o: any) => o.pool_id)).size, line = closedLine(byK[kid], paidOs, sNames) || dishes;
        await vendorWA(k, "closed:" + kid + ":" + today, "vendor_orders_list", [k.public_name, mealsTxt(n) + " for " + nb + " building" + (nb === 1 ? "" : "s"), line, ampm(ready)],
          "ChopPool: orders closed. " + mealsTxt(n) + " today (" + dishes + "). Ready by " + ampm(ready) + ".",
          { max: 900, buttons: [{ payload: "L." + enc({ k: kid, d: today }) }, { url: k.token }], fallback: ["vendor_orders_closed", [k.public_name, mealsTxt(n), dishes, ampm(ready)]] });
      }
      if (k && n) await send(await kitchenSubs(k.id), "Orders closed: " + n + " meals", byK[kid].length + " pool" + (byK[kid].length > 1 ? "s" : "") + (sp ? ", " + sp + " custom order" + (sp > 1 ? "s" : "") : "") + ". Ready by " + ampm(ready) + ". Confirm the final batch on your page.", APP + "/#kitchen-" + k.token, "summary-" + kid);
    }
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const b = await req.json().catch(() => ({}));
    if (b.tick) await tick();
    if (b.order_id) await orderEvents(String(b.order_id));
    if (b.pool_id) await poolEvents(String(b.pool_id));
    if (b.kitchen_token && b.date) {   // a seller just confirmed: tell every pool that opened
      const { data: k } = await db.from("kitchens").select("id").eq("token", String(b.kitchen_token)).single();
      if (k) { const { data: ps } = await db.from("pools").select("id").eq("kitchen_id", k.id).eq("order_date", String(b.date)); for (const p of ps || []) await poolEvents(p.id, true); }
    }
    return new Response(JSON.stringify({ ok: true }), { headers: { ...cors, "Content-Type": "application/json" } });
  } catch (e) {
    return new Response(JSON.stringify({ ok: false, error: String(e) }), { status: 500, headers: { ...cors, "Content-Type": "application/json" } });
  }
});
