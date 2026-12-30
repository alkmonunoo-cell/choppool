// ChopPool menu scan (update 59): a vendor (or the team) snaps a photo of a menu board or price list,
// and this reads the dishes, prices and extras so the app can fill in the menu editor. Nothing is saved here:
// the vendor checks the list, and the menu is saved by the app's normal Save menu (same price rules as typing it).
//
// Who calls it (POST JSON { image: "<base64 JPEG>", token?: "<kitchen token>" }):
//   - a vendor, with her kitchen token (her page, or her setup link)
//   - the team, signed in (Authorization: Bearer <user JWT>), without a token
//   - the team's "Check the key" button: { check: true } (signed in). Costs nothing: it only lists models.
// Each try is saved in menu_scans; an expired/wrong key or no credit is saved as err 'key'/'credit',
// so the team's dashboard can say so (update 60).
//
// Secrets (Supabase › Edge Functions › Secrets), never in the app or in chat:
//   ANTHROPIC_API_KEY   from console.anthropic.com › API keys
//   Optional: MENU_MODEL (default claude-haiku-5-5), MENU_SCANS_PER_DAY (vendor limit, default 12)
// Deploy with "Verify JWT" OFF: vendors aren't signed-in users; this function checks every caller itself.
import { createClient } from "npm:@supabase/supabase-js@2";

const env = (k: string, d = "") => Deno.env.get(k) || d;
const db = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, "content-type": "application/json" } });
const fail = (msg: string, status = 400) => json({ error: msg }, status);

const PROMPT = `This is a photo of a food vendor's menu in Ghana (a printed menu, a price list, a chalkboard or a handwritten sheet).
List every dish a customer can order, with its price in Ghana cedis, and the extras listed for it.
Rules:
- A dish is a main meal (e.g. Waakye, Jollof rice with chicken, Banku and tilapia, Fried rice).
- Extras are things added to a dish for a price (e.g. "+ egg 5", "Extra fish 10", "Add wele 8"). Put each extra under the dish it belongs to.
  If extras are listed once for the whole menu, put them under every dish they apply to.
- If one dish has several sizes or prices (e.g. "Jollof 30/40", "small 25, big 35"), list each as its own dish: "Jollof (small)", "Jollof (big)".
- Prices are numbers only (no GHS, no ¢). If a price is a range or unreadable, use the lowest readable number and add the dish name to "unsure".
- Keep the vendor's own names, with normal spelling and capitals. Don't invent dishes or prices that aren't on the menu.
- If the menu groups dishes under headings (e.g. "Starters", "Rice meals", "Soups", "Local dishes"), give each dish its heading in "section", as written (short, normal capitals). Leave "section" out when there are no headings. List dishes in the order they appear.
- Skip drinks only if there is no price. Skip phone numbers, opening hours and slogans.
If the photo isn't a menu, return no dishes and say why in "note".`;

const TOOL = {
  name: "menu",
  description: "The dishes read from the menu photo.",
  input_schema: {
    type: "object",
    properties: {
      dishes: { type: "array", items: { type: "object", properties: {
        name: { type: "string" }, price: { type: "number" }, section: { type: "string", description: "The menu heading this dish is under, if any" },
        extras: { type: "array", items: { type: "object", properties: { name: { type: "string" }, price: { type: "number" } }, required: ["name", "price"] } },
      }, required: ["name", "price"] } },
      unsure: { type: "array", items: { type: "string" }, description: "Dish or extra names whose price was hard to read" },
      note: { type: "string", description: "Only if something stopped you reading the menu (blurry, not a menu)" },
    },
    required: ["dishes"],
  },
};

const clean = (s: unknown, n: number) => String(s ?? "").replace(/\s+/g, " ").trim().slice(0, n);
const price = (v: unknown) => { const x = Math.round(Number(v) * 100) / 100; return Number.isFinite(x) && x >= 0 && x < 10000 ? x : 0; };

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return fail("POST only", 405);
  let body: { image?: string; token?: string; check?: boolean };
  try { body = await req.json(); } catch (_) { return fail("Send JSON."); }
  const image = String(body.image || "").replace(/^data:image\/\w+;base64,/, "");
  if (!body.check && image.length < 2000) return fail("Add a photo of the menu.");
  if (image.length > 7_000_000) return fail("That photo is too big. Try again, a bit further away.");
  if (!env("ANTHROPIC_API_KEY")) return fail(body.check ? "No key yet: add ANTHROPIC_API_KEY in Supabase › Edge Functions › Secrets." : "Menu photos aren't switched on yet. Type the dishes for now.", 503);

  // Who is asking
  let who = "", kitchenId: string | null = null, limit = Number(env("MENU_SCANS_PER_DAY", "12"));
  if (body.token) {
    const { data: k } = await db.from("kitchens").select("id,archived").eq("token", String(body.token)).maybeSingle();
    if (!k || k.archived) return fail("This link is not valid. Ask ChopPool for a new one.", 403);
    who = "k:" + k.id; kitchenId = k.id;
  } else {
    const jwt = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
    const user = jwt ? (await db.auth.getUser(jwt)).data.user : null;
    if (!user) return fail("Sign in first.", 401);
    const asUser = createClient(env("SUPABASE_URL"), env("SUPABASE_ANON_KEY"), { global: { headers: { Authorization: "Bearer " + jwt } } });
    const { data: ok } = await asUser.rpc("is_admin");
    if (!ok) return fail("Only the ChopPool team can do this here.", 403);
    who = "a:" + (user.email || user.id); limit = 60;
  }
  const errKind = (status: number, j: { error?: { type?: string; message?: string } }) => {
    const m = String(j?.error?.message || "").toLowerCase(), t = String(j?.error?.type || "");
    if (status === 401 || status === 403 || t === "authentication_error" || t === "permission_error") return "key";
    if (/credit balance|billing|purchase credits/.test(m)) return "credit";
    return "other";
  };
  const tell = (err: string) => err === "key" ? "The menu photo key has expired or is wrong. Make a new key in the Claude Console and paste it into Supabase."
    : err === "credit" ? "The Claude API account is out of credit. Add credit in the Claude Console." : "Couldn't reach the menu reader just now. Try again in a minute.";
  if (body.check) {
    if (!who.startsWith("a:")) return fail("Only the ChopPool team can do this.", 403);
    try {
      const r = await fetch("https://api.anthropic.com/v1/models?limit=1", { headers: { "x-api-key": env("ANTHROPIC_API_KEY"), "anthropic-version": "2023-06-01" } });
      const j = r.ok ? {} : await r.json().catch(() => ({}));
      const err = r.ok ? null : errKind(r.status, j);
      await db.from("menu_scans").insert({ who, ok: r.ok, err, kind: "check" });
      return r.ok ? json({ ok: true }) : json({ ok: false, err, error: tell(err!) });
    } catch (_) { return json({ ok: false, err: "other", error: tell("other") }); }
  }
  const since = new Date(Date.now() - 24 * 3600e3).toISOString();
  const { count } = await db.from("menu_scans").select("id", { count: "exact", head: true }).eq("who", who).eq("kind", "scan").gte("created_at", since);
  if ((count || 0) >= limit) return fail("That's a lot of menu photos today. Type the rest, or try again tomorrow.", 429);

  // Read the menu
  let out: { dishes?: { name: string; price: number; section?: string; extras?: { name: string; price: number }[] }[]; unsure?: string[]; note?: string } = {};
  try {
    const r = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: { "x-api-key": env("ANTHROPIC_API_KEY"), "anthropic-version": "2023-06-01", "content-type": "application/json" },
      body: JSON.stringify({
        model: env("MENU_MODEL", "claude-haiku-5-5"), max_tokens: 4000,
        tools: [TOOL], tool_choice: { type: "tool", name: "menu" },
        messages: [{ role: "user", content: [
          { type: "image", source: { type: "base64", media_type: "image/jpeg", data: image } },
          { type: "text", text: PROMPT },
        ] }],
      }),
    });
    const j = await r.json();
    if (!r.ok) { console.error("menuscan", r.status, JSON.stringify(j).slice(0, 400)); const err = errKind(r.status, j);
      await db.from("menu_scans").insert({ who, kitchen_id: kitchenId, ok: false, err });
      return fail(who.startsWith("a:") ? tell(err) : "Couldn't read the menu just now. Type the dishes for now, or try again later.", 502); }
    out = (j.content || []).find((c: { type: string }) => c.type === "tool_use")?.input || {};
  } catch (e) { console.error("menuscan", e); return fail("Couldn't read the menu just now. Try again in a minute.", 502); }

  // Tidy and cap what comes back
  const seen = new Set<string>();
  const dishes = (out.dishes || []).map(d => ({
    name: clean(d.name, 60), price: price(d.price), section: clean(d.section, 30),
    extras: (d.extras || []).map(x => ({ name: clean(x.name, 40), price: price(x.price) })).filter(x => x.name.length >= 2).slice(0, 20),
  })).filter(d => d.name.length >= 2 && !seen.has(d.name.toLowerCase()) && seen.add(d.name.toLowerCase())).slice(0, 40);
  await db.from("menu_scans").insert({ who, kitchen_id: kitchenId, dishes: dishes.length, ok: true });
  return json({ dishes, unsure: (out.unsure || []).map(s => clean(s, 60)).slice(0, 40), note: clean(out.note, 200) });
});
