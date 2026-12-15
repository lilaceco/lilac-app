/* Lilac&Co · service worker
   Rede primeiro: quando há internet, sempre pega a versão nova do site
   (as atualizações chegam sozinhas). Sem internet, abre a última cópia salva.
   As chamadas ao Supabase nunca passam pelo cache. */
const CACHE = "lilac-v10";
const BASE = ["./", "index.html", "manifest.webmanifest", "icons/icon-192.png", "icons/icon-180.png",
  "img/logo.png", "img/logo-branco.png", "img/flor-branca.png"];

self.addEventListener("install", e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(BASE)).then(() => self.skipWaiting()));
});

self.addEventListener("activate", e => {
  e.waitUntil(caches.keys()
    .then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

self.addEventListener("fetch", e => {
  const req = e.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (url.origin !== location.origin) return;   // Supabase, fontes e bibliotecas: direto na rede
  e.respondWith(
    fetch(req).then(r => {
      if (r.ok) { const copia = r.clone(); caches.open(CACHE).then(c => c.put(req, copia)); }
      return r;
    }).catch(() => caches.match(req).then(r => r || caches.match("index.html")))
  );
});
