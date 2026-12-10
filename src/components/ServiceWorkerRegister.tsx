"use client";

import { useEffect } from "react";

export default function ServiceWorkerRegister() {
  useEffect(() => {
    if (!("serviceWorker" in navigator)) return;

    const isDev = process.env.NODE_ENV !== "production";
    let timer: ReturnType<typeof setTimeout> | undefined;
    let cancelled = false;

    const warmPublicAssets = () => {
      void navigator.serviceWorker.ready.then(({ active }) => {
        if (cancelled || !active) return;
        const urls = performance.getEntriesByType("resource")
          .map((entry) => entry.name)
          .filter((address) => address.startsWith(`${location.origin}/_next/static/`))
          .slice(0, 80);
        active.postMessage({ type: "CONG_WARM_PUBLIC_ASSETS", urls });
      }).catch(() => {});
    };

    const register = async () => {
      try {
        // In local/dev runs, service worker caching causes stale UI mismatches
        // across devices (especially iPad standalone/PWA). Keep dev uncached.
        if (isDev) {
          const regs = await navigator.serviceWorker.getRegistrations();
          await Promise.all(regs.map((reg) => reg.unregister()));
          if ("caches" in window) {
            const keys = await caches.keys();
            await Promise.all(keys.map((key) => caches.delete(key)));
          }
          return;
        }

        await navigator.serviceWorker.register("/sw.js", { scope: "/" });
        if (cancelled) return;
        // The first worker installs after the document started loading. Send
        // only public chunk URLs it may have missed before taking control.
        timer = setTimeout(warmPublicAssets, 2000);
      } catch (e) {
        console.warn("SW registration failed", e);
      }
    };

    void register();
    return () => {
      cancelled = true;
      if (timer !== undefined) clearTimeout(timer);
    };
  }, []);
  return null;
}

