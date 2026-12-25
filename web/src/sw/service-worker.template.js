/* Goftar Studio service worker — generated at build time from src/sw/service-worker.template.js.
 * - Precache: application shell, WASM runtime, core models (VAD, tinypar, tinylid), fonts, icons.
 * - Safe updates: a new worker waits until the page asks it to take over (SKIP_WAITING).
 * - Language packs live in IndexedDB (managed by the app), never in this cache: app updates do not invalidate them.
 * - FFmpeg core (optional, large) and the bundled preview language packs are cached on first use in a separate,
 *   runtime-versioned cache ('goftar-runtime-v*').
 * - Responses get COOP/COEP headers so the app stays cross-origin isolated on static hosts that cannot set headers
 *   (needed for SharedArrayBuffer + WebAssembly threads). */
const VERSION = '__VERSION__';
const RUNTIME_CACHE = 'goftar-runtime-v__RUNTIME_CACHE__';
const SHELL_CACHE = 'goftar-shell-' + VERSION;
const PRECACHE = __PRECACHE__;
const scope = new URL(self.registration.scope);
const base = scope.pathname;

function withIsolation(res) {
  if (!res || res.status === 0 || res.type === 'opaque') return res;
  const headers = new Headers(res.headers);
  headers.set('Cross-Origin-Opener-Policy', 'same-origin');
  headers.set('Cross-Origin-Embedder-Policy', 'require-corp');
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers });
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    (async () => {
      const cache = await caches.open(SHELL_CACHE);
      // Fetch with cache: 'reload' so every version gets fresh bytes, then store the responses.
      await Promise.all(
        PRECACHE.map(async (url) => {
          const res = await fetch(new Request(url, { cache: 'reload' }));
          if (!res.ok) throw new Error(`Precache failed: ${url} (${res.status})`);
          await cache.put(url, res);
        }),
      );
    })(),
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    (async () => {
      const names = await caches.keys();
      await Promise.all(
        names.filter((n) => n.startsWith('goftar-shell-') && n !== SHELL_CACHE).map((n) => caches.delete(n)),
      );
      await self.clients.claim();
    })(),
  );
});

self.addEventListener('message', (event) => {
  const data = event.data || {};
  if (data.type === 'SKIP_WAITING') self.skipWaiting();
  if (data.type === 'GET_VERSION' && event.ports && event.ports[0]) event.ports[0].postMessage({ version: VERSION });
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== scope.origin) return; // model mirrors / Hugging Face: straight to the network
  if (req.headers.has('range')) return;
  if (!url.pathname.startsWith(base)) return;

  if (req.mode === 'navigate') {
    event.respondWith(
      (async () => {
        const cache = await caches.open(SHELL_CACHE);
        const cached = (await cache.match(base + 'index.html')) || (await cache.match('./'));
        if (cached) return withIsolation(cached);
        try {
          return withIsolation(await fetch(req));
        } catch {
          return new Response('<!doctype html><meta charset="utf-8"><title>Offline</title><p>Goftar Studio is offline and its app shell is not cached yet.</p>', {
            status: 503,
            headers: { 'Content-Type': 'text/html; charset=utf-8' },
          });
        }
      })(),
    );
    return;
  }

  const rel = url.pathname.slice(base.length);

  if (rel.startsWith('ffmpeg/') || /^models\/.*\.tzf\.gz$/.test(rel)) {
    // Optional / large files (FFmpeg core ~32 MB, bundled preview language packs): not precached, but cached after
    // first use in a separate runtime cache. Core runtime files (VAD, paragraph model, TinyLID) are precached in the
    // shell cache above and never reach this branch. Installed packs normally live in IndexedDB and do not need this.
    event.respondWith(
      (async () => {
        const cache = await caches.open(RUNTIME_CACHE);
        const hit = await cache.match(req, { ignoreSearch: true, ignoreVary: true });
        if (hit) return hit;
        const res = await fetch(req);
        if (res.ok) await cache.put(req, res.clone());
        return res;
      })(),
    );
    return;
  }

  // Everything else in the shell cache is immutable (content-hashed) or pinned runtime/model files: cache-first.
  event.respondWith(
    (async () => {
      const cache = await caches.open(SHELL_CACHE);
      // ignoreVary: responses are stored by the worker's own URL-only fetch (Vary: Origin), while page module scripts
      // send an Origin header — without this, cache.match would miss them offline.
      const hit = await cache.match(req, { ignoreSearch: true, ignoreVary: true });
      if (hit) return withIsolation(hit);
      return fetch(req);
    })(),
  );
});
