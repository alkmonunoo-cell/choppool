// ChopPool service worker: opens fast and offline (app shell), always fetches fresh data, shows push alerts.
const CACHE = "choppool-v202612311432";
const SHELL = ["./", "./index.html", "./manifest.webmanifest", "./icons/icon-192-v2.png", "./icons/icon-512-v2.png", "./icons/apple-touch-icon-v2.png",
  "./fonts/plus-jakarta-sans.woff", "./fonts/bricolage-grotesque.woff"];
self.addEventListener("install", e => { e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL.map(u => new Request(u, { cache: "reload" })))).then(() => self.skipWaiting())); });
self.addEventListener("activate", e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE && k !== "cp-inbox").map(k => caches.delete(k)))).then(() => self.clients.claim())); });
// Files that never change once published (fonts, map library, the versioned Supabase library): cache first
const immutable = u => (u.origin === location.origin && /\/(fonts|vendor)\//.test(u.pathname)) || (u.hostname === "cdn.jsdelivr.net" && /@\d+\.\d+\.\d+/.test(u.pathname));
self.addEventListener("fetch", e => {
  const u = new URL(e.request.url);
  if (e.request.method !== "GET") return;
  if (immutable(u)) {
    e.respondWith(caches.match(e.request).then(hit => hit || fetch(e.request).then(r => { if (r.ok || r.type === "opaque") { const copy = r.clone(); caches.open(CACHE).then(c => c.put(e.request, copy)); } return r; })));
    return;
  }
  if (u.origin !== location.origin) return;          // data (Supabase, maps, dish photos) always goes to the network
  // Opening the app: show the saved copy straight away and refresh it in the background.
  // A new release still arrives quickly, because sw.js itself is always checked and a new version reloads the page.
  // A link to a file (an image, a PDF) opens that file, not the app, and never replaces the saved app page.
  if (e.request.mode === "navigate" && !/\.(?!html?$)[a-z0-9]+$/i.test(u.pathname)) {
    const net = fetch(e.request.url, { cache: "no-cache", credentials: "same-origin" })
      .then(r => { if (r.ok) { const copy = r.clone(); caches.open(CACHE).then(c => c.put("./", copy)); } return r; });
    e.waitUntil(net.then(() => {}, () => {}));
    e.respondWith(caches.open(CACHE).then(c => c.match("./")).then(hit => hit || net)
      .catch(() => net).catch(() => caches.match("./index.html")));
    return;
  }
  // Always ask the server for the newest page (skips the browser's 10-minute cache), fall back to the saved copy offline
  const fresh = e.request.mode === "navigate" ? fetch(e.request.url, { cache: "no-cache", credentials: "same-origin" }) : fetch(e.request, { cache: "no-cache" });
  e.respondWith(fresh.then(r => { if (r.ok) { const copy = r.clone(); caches.open(CACHE).then(c => c.put(e.request, copy)); } return r; })
    .catch(() => caches.match(e.request).then(r => r || caches.match("./index.html"))));
});
self.addEventListener("push", e => {
  let d = {}; try { d = e.data ? e.data.json() : {}; } catch (x) { d = { title: "ChopPool", body: e.data && e.data.text() }; }
  // Keep a copy for the bell inside the app (last 40 alerts), and tell any open app window straight away
  const item = { id: "p" + Date.now() + Math.random().toString(36).slice(2, 6), title: d.title || "ChopPool", body: d.body || "", url: d.url || "./", at: new Date().toISOString() };
  const keep = caches.open("cp-inbox").then(c => c.match("/__inbox").then(r => r ? r.json() : []).catch(() => [])
    .then(list => c.put("/__inbox", new Response(JSON.stringify([item, ...list].slice(0, 40)), { headers: { "content-type": "application/json" } }))))
    .then(() => self.clients.matchAll({ type: "window", includeUncontrolled: true })).then(ws => ws.forEach(w => w.postMessage({ type: "cp-inbox", item }))).catch(() => {});
  e.waitUntil(Promise.all([keep, self.registration.showNotification(d.title || "ChopPool", { body: d.body || "", icon: "icons/icon-192-v2.png", badge: "icons/icon-192-v2.png", tag: d.tag, data: { url: d.url || "./" } })]));
});
self.addEventListener("notificationclick", e => {
  e.notification.close();
  const url = (e.notification.data && e.notification.data.url) || "./";
  e.waitUntil(self.clients.matchAll({ type: "window", includeUncontrolled: true }).then(ws => { for (const w of ws) { if ("focus" in w) { w.navigate(url).catch(() => {}); return w.focus(); } } return self.clients.openWindow(url); }));
});
