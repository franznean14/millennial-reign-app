const CACHE = "mr-app-assets-v4";
const OFFLINE_URL = "/offline.html";
const SHELL_URL = "/cong-offline-shell";
const APP_CACHE_PREFIX = "mr-app-";
const cacheable = (res) => res.ok && !res.redirected && !/(?:private|no-store|no-cache)/i.test(res.headers.get("cache-control") ?? "");

const publicAssetUrl = (value) => {
  try {
    const url = new URL(value, self.location.origin);
    if (url.origin !== self.location.origin || url.username || url.password) return null;
    if (!/^\/_next\/static\/(chunks|media)\/[\w./~-]+\.(js|css|woff2?)$/.test(url.pathname)) return null;
    if ([...url.searchParams.keys()].some((key) => key !== "dpl")) return null;
    url.hash = "";
    return url.href;
  } catch {
    return null;
  }
};

async function warmAsset(cache, address) {
  const req = new Request(address, { credentials: "omit" });
  const hit = await cache.match(req);
  if (hit) return;
  const res = await fetch(req);
  if (cacheable(res)) await cache.put(req, res);
}

async function warmPublicShell(cache) {
  const req = new Request(new URL(SHELL_URL, self.location.origin), { credentials: "omit", cache: "reload", headers: { "x-cong-offline-request": "shell-v1" } });
  const res = await fetch(req);
  if (!cacheable(res) || res.headers.get("x-cong-public-offline-shell") !== "1" ||
      !res.headers.get("content-type")?.includes("text/html")) return;

  // Prime static resources declared in this public shell. Client startup may
  // later report its additional immutable build chunks to the worker.
  const html = await res.clone().text();
  const assets = [...new Set(Array.from(html.matchAll(/(?:src|href)="([^"]+)"/g), (m) => publicAssetUrl(m[1])).filter(Boolean))].slice(0, 80);
  await Promise.allSettled(assets.map((url) => warmAsset(cache, url)));
  await cache.put(SHELL_URL, res);
}

self.addEventListener("install", (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    // No credentialed or normal / navigation response may enter this cache.
    await cache.add(new Request(new URL(OFFLINE_URL, self.location.origin), { credentials: "omit", cache: "reload" }));
    await warmPublicShell(cache).catch(() => {});
    await self.skipWaiting();
  })());
});

self.addEventListener("activate", (event) => {
  // Clear old CONG caches that may contain user-specific GET responses. Never
  // remove unrelated app caches or touch IndexedDB pending edits.
  event.waitUntil(caches.keys()
    .then((keys) => Promise.all(keys.filter((key) => key.startsWith(APP_CACHE_PREFIX) && key !== CACHE).map((key) => caches.delete(key))))
    .then(() => self.clients.claim()));
});

// Handle push notifications
self.addEventListener('push', (event) => {
  if (!event.data) return;
  
  const data = event.data.json();
  const options = {
    body: data.body,
    icon: '/icons/icon-192.png',
    badge: '/icons/icon-192.png',
    vibrate: [200, 100, 200],
    data: data.data || {},
    actions: data.actions || [],
    tag: data.tag || 'default',
    requireInteraction: data.requireInteraction || false,
  };
  
  event.waitUntil(
    self.registration.showNotification(data.title || 'Millennial Reign', options)
  );
});

// Handle notification clicks — open business + establishment details via query / postMessage
self.addEventListener('notificationclick', (event) => {
  event.notification.close();

  const data = event.notification.data || {};
  const establishmentId = data.establishmentId ? String(data.establishmentId) : '';
  let urlToOpen = data.url || '/business';

  try {
    const target = new URL(urlToOpen, self.location.origin);
    if (establishmentId) {
      target.searchParams.set('establishmentId', establishmentId);
    }
    urlToOpen = target.href;
  } catch {
    urlToOpen = self.location.origin + (urlToOpen.startsWith('/') ? urlToOpen : '/' + urlToOpen);
  }

  event.waitUntil(
    clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clientList) => {
      const sameOrigin = clientList.filter((client) => {
        try {
          return new URL(client.url).origin === self.location.origin;
        } catch {
          return false;
        }
      });

      if (sameOrigin.length > 0) {
        const client = sameOrigin[0];
        return client.focus().then(() => {
          client.postMessage({
            type: 'PUSH_NAVIGATE',
            establishmentId: establishmentId || null,
            url: urlToOpen,
          });
        });
      }

      if (clients.openWindow) {
        return clients.openWindow(urlToOpen);
      }
    })
  );
});

// Handle messages from the main thread
self.addEventListener('message', (event) => {
  if (event.data?.type === "CONG_WARM_PUBLIC_ASSETS" && Array.isArray(event.data.urls)) {
    const urls = [...new Set(event.data.urls.slice(0, 80).map(publicAssetUrl).filter(Boolean))];
    event.waitUntil(caches.open(CACHE).then((cache) => Promise.allSettled(urls.map((url) => warmAsset(cache, url)))));
    return;
  }
  if (event.data && event.data.type === 'CLEAR_PUSH_SUBSCRIPTION') {
    event.waitUntil(
      self.registration.pushManager.getSubscription()
        .then(subscription => {
          if (subscription) {
            return subscription.unsubscribe();
          }
        })
        .then(() => {
          // Send confirmation back to main thread
          event.ports[0].postMessage({ success: true });
        })
        .catch(error => {
          event.ports[0].postMessage({ success: false, error: error.message });
        })
    );
  }
});

self.addEventListener("fetch", (event) => {
  const req = event.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  // Only immutable build assets, never HTML, RSC, API, or credentials.
  if (publicAssetUrl(req.url) && !req.headers.has("authorization")) {
    event.respondWith((async () => {
      const cache = await caches.open(CACHE);
      const warm = await cache.match(req);
      if (warm) return warm;
      const res = await fetch(new Request(req, { credentials: "omit" }));
      if (cacheable(res)) {
        await cache.put(req, res.clone()).catch(() => {});
      }
      return res;
    })());
    return;
  }

  if (req.mode === "navigate") {
    event.respondWith(fetch(req).catch(async () => {
      const cache = await caches.open(CACHE);
      const appRoute = url.pathname === "/" || /^\/(business|congregation|account)(?:\/.*)?$/.test(url.pathname);
      if (appRoute) {
        const shell = await cache.match(SHELL_URL);
        if (shell?.headers.get("x-cong-public-offline-shell") === "1") {
          // Serve the public body on the requested path, not the helper URL.
          return new Response(shell.body, { headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } });
        }
      }
      return await cache.match(OFFLINE_URL) ?? Response.error();
    }));
  }
});
