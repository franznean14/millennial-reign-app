// Synthetic updated service worker can claim a legacy loaded document,
// without changing its executable JS. No caching or network mutation here.
self.addEventListener("install",()=>self.skipWaiting());
self.addEventListener("activate",event=>event.waitUntil(self.clients.claim()));
self.addEventListener("message",event=>event.source?.postMessage("updated-worker"));
