"use client";

import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { cacheGet, cacheSet, cacheSetManyIfOutboxEmpty, isCongregationScopedEdit, outboxReadOwned, outboxRemove } from "./store";
import { OFFLINE_IDENTITY_READY, offlineIdentity } from "./identity";
import { createSupabaseBrowserClient } from "@/lib/supabase/client";
import { normalizeDailyHours } from "@/lib/db/dailyRecords";

export function initOfflineSync() {
  const browserAuth = createSupabaseBrowserClient().auth;
  const isActive = (userId: string) => !disposed && offlineIdentity()?.userId === userId;

  const dispatchReachability = (reachable: boolean, backendReachable?: boolean, originReachable?: boolean) => {
    try {
      const detail = {
        reachable,
        backendReachable: backendReachable ?? reachable,
        originReachable: originReachable ?? reachable,
      };
      window.dispatchEvent(new CustomEvent("app-net-reachable", { detail }));
    } catch {}
  };

  const pingBackend = async () => {
    try {
      // Prefer a lightweight HEAD request to Supabase Auth health endpoint
      const base = process.env.NEXT_PUBLIC_SUPABASE_URL;
      if (base) {
        const ctrl = new AbortController();
        const to = setTimeout(() => ctrl.abort(), 3000);
        try {
          await fetch(`${base.replace(/\/$/, "")}/auth/v1/health`, { method: "HEAD", mode: "no-cors", cache: "no-store", signal: ctrl.signal });
          dispatchReachability(true, true, undefined);
          return true;
        } finally {
          clearTimeout(to);
        }
      }
      // If no base URL, assume reachable when browser reports online
      if (navigator.onLine) {
        dispatchReachability(true, true, undefined);
        return true;
      }
      dispatchReachability(false, false, undefined);
      return false;
    } catch {
      dispatchReachability(false, false, undefined);
      return false;
    }
  };

  const pingOrigin = async () => {
    try {
      const ctrl = new AbortController();
      const to = setTimeout(() => ctrl.abort(), 3000);
      try {
        const url = `${location.origin}/ping?ts=${Date.now()}`;
        await fetch(url, { method: "HEAD", mode: "no-cors", cache: "no-store", signal: ctrl.signal });
        dispatchReachability(true, undefined, true);
        return true;
      } finally {
        clearTimeout(to);
      }
    } catch {
      dispatchReachability(false, undefined, false);
      return false;
    }
  };

  type Scope = { userId: string; congregationId?: string | null };
  const flushOutbox = async (supabase: SupabaseClient, scope: Scope): Promise<boolean> => {
    const { userId } = scope;
    try {
      const items = await outboxReadOwned({ userId });
      if (!isActive(userId)) return false;
      if (!items.length) return true;

      // Separate operations
      const daily = items.filter((i) => i.type === "upsert_daily" && i.payload?.user_id === userId);
      const deletes = items.filter((i) => i.type === "delete_daily" && i.payload?.user_id === userId);
      if (items.some((i) => isCongregationScopedEdit(i.type))) {
        const { data } = await supabase.rpc("get_my_profile");
        if (data?.id === userId && (typeof data.congregation_id === "string" || data.congregation_id === null)) {
          scope.congregationId = data.congregation_id;
        }
      }
      const inCongregation = (i: { congregationId?: string | null }) =>
        scope.congregationId !== undefined && i.congregationId === scope.congregationId;
      const profiles = items.filter((i) => i.type === "upsert_profile" && inCongregation(i));
      const bibleStudyVisits = items.filter((i) => i.type === "add_bible_study_with_visit" && scope.congregationId !== null && inCongregation(i));
      const bibleStudyDeletes = items.filter((i) => i.type === "delete_bible_study_with_visit" && scope.congregationId !== null && inCongregation(i));

      let anyFlushed = false;

      // Batch daily upserts in chunks to speed up sync
      const chunkSize = 200;
      for (let i = 0; i < daily.length; i += chunkSize) {
        if (!isActive(userId)) return false;
        const chunk = daily.slice(i, i + chunkSize);
        const payloads = chunk.map((c: any) => ({
          ...c.payload,
          hours: normalizeDailyHours(c.payload?.hours),
        }));
        try {
          const { data, error } = await supabase
            .from("daily_records")
            .upsert(payloads, { onConflict: "user_id,date" })
            .select();
          if (error) throw error;
          const returned = data ?? [];
          // Only acknowledge the exact records returned by the write.
          const keys = new Set(returned.map((r) => `${r.user_id}:${r.date}`));
          for (const rec of returned) {
            const keyDay = `daily:${rec.user_id}:${rec.date}`;
            await cacheSet(keyDay, rec);
            const month = String(rec.date).slice(0, 7);
            const keyMonth = `daily:${rec.user_id}:month:${month}`;
            const monthCache = (await cacheGet<any[]>(keyMonth)) || [];
            const idx = monthCache.findIndex((r) => r.date === rec.date);
            if (idx >= 0) monthCache[idx] = rec; else monthCache.push(rec);
            monthCache.sort((a, b) => a.date.localeCompare(b.date));
            await cacheSet(keyMonth, monthCache);
          }
          for (const item of chunk) {
            if (!keys.has(`${item.payload.user_id}:${item.payload.date}`)) continue;
            await outboxRemove(item.id!);
            anyFlushed = true;
          }
        } catch {}
      }

      // Process profile updates (few, do sequentially)
      for (const item of profiles) {
        if (!isActive(userId)) return false;
        try {
          const payload = { ...item.payload, id: userId };
          const { error } = await supabase.from("profiles").upsert(payload, { onConflict: "id" });
          if (error) throw error;
          await outboxRemove(item.id!);
          anyFlushed = true;
        } catch {}
      }

      // Process bible study visit RPC calls (sequential to preserve order)
      for (const item of bibleStudyVisits) {
        if (!isActive(userId)) return false;
        try {
          const { data, error } = await supabase.rpc("add_bible_study_with_visit", item.payload);
          if (error) throw error;
          const rec = data?.[0]?.daily_record as any;
          if (rec?.user_id && rec?.date) {
            const keyDay = `daily:${rec.user_id}:${rec.date}`;
            await cacheSet(keyDay, rec);
            const month = String(rec.date).slice(0, 7);
            const keyMonth = `daily:${rec.user_id}:month:${month}`;
            const monthCache = (await cacheGet<any[]>(keyMonth)) || [];
            const idx = monthCache.findIndex((r) => r.date === rec.date);
            if (idx >= 0) monthCache[idx] = rec; else monthCache.push(rec);
            monthCache.sort((a, b) => a.date.localeCompare(b.date));
            await cacheSet(keyMonth, monthCache);
          }
          await outboxRemove(item.id!);
          anyFlushed = true;
        } catch {}
      }

      // Process bible study deletes (sequential to preserve order)
      for (const item of bibleStudyDeletes) {
        if (!isActive(userId)) return false;
        try {
          const { data, error } = await supabase.rpc("delete_bible_study_with_visit", item.payload);
          if (error) throw error;
          const rec = data?.[0]?.daily_record as any;
          if (rec?.user_id && rec?.date) {
            const keyDay = `daily:${rec.user_id}:${rec.date}`;
            await cacheSet(keyDay, rec);
            const month = String(rec.date).slice(0, 7);
            const keyMonth = `daily:${rec.user_id}:month:${month}`;
            const monthCache = (await cacheGet<any[]>(keyMonth)) || [];
            const idx = monthCache.findIndex((r) => r.date === rec.date);
            if (idx >= 0) monthCache[idx] = rec; else monthCache.push(rec);
            monthCache.sort((a, b) => a.date.localeCompare(b.date));
            await cacheSet(keyMonth, monthCache);
          }
          await outboxRemove(item.id!);
          anyFlushed = true;
        } catch {}
      }

      // Batch delete dailies (group by user_id)
      if (deletes.length) {
        const byUser = new Map<string, any[]>();
        for (const d of deletes) {
          const u = d.payload.user_id;
          if (!byUser.has(u)) byUser.set(u, []);
          byUser.get(u)!.push(d);
        }
        for (const [recordOwner, list] of byUser.entries()) {
          if (!isActive(userId)) return false;
          try {
            const dates = list.map((x) => x.payload.date);
            const { error } = await supabase.from("daily_records").delete().eq("user_id", recordOwner).in("date", dates);
            if (error) throw error;
            // Update caches
            for (const dt of dates) {
              const keyDay = `daily:${recordOwner}:${dt}`;
              await cacheSet(keyDay, null);
              const mk = String(dt).slice(0, 7);
              const keyMonth = `daily:${recordOwner}:month:${mk}`;
              const monthCache = (await cacheGet<any[]>(keyMonth)) || [];
              const next = monthCache.filter((r) => r.date !== dt);
              await cacheSet(keyMonth, next);
            }
            for (const it of list) await outboxRemove(it.id!);
            anyFlushed = true;
          } catch {}
        }
      }

      const outboxEmpty = (await outboxReadOwned(scope)).length === 0;
      if (!isActive(userId)) return false;
      if (anyFlushed && outboxEmpty) {
        try {
          window.dispatchEvent(new CustomEvent("daily-record-updated"));
          window.dispatchEvent(new CustomEvent("offline-sync-flushed"));
        } catch {}
      }
      return outboxEmpty;
    } catch {
      return false;
    }
  };

  const hydrateCache = async (supabase: SupabaseClient, scope: Scope) => {
    const { userId } = scope;
    try {
      if (!isActive(userId)) return;

      // Get profile for timezone and cache it
      const { data: profile } = await supabase.rpc("get_my_profile");
      const timeZone: string | undefined = (profile?.time_zone as string) || undefined;

      // Compute current month/service year boundaries in user's TZ
      const now = new Date();
      const parts = new Intl.DateTimeFormat("en-CA", { timeZone: timeZone || undefined, year: "numeric", month: "numeric", day: "numeric" }).formatToParts(now);
      const y = Number(parts.find((p) => p.type === "year")?.value || now.getFullYear());
      const m = Number(parts.find((p) => p.type === "month")?.value || now.getMonth() + 1) - 1; // 0-based
      const ymd = (yy: number, mmIndex: number, dd: number) => {
        const mm = String(mmIndex + 1).padStart(2, "0");
        const ddStr = String(dd).padStart(2, "0");
        return `${yy}-${mm}-${ddStr}`;
      };
      const serviceYearStart = m >= 8 ? ymd(y, 8, 1) : ymd(y - 1, 8, 1);
      const serviceYearEnd = m >= 8 ? ymd(y + 1, 8, 1) : ymd(y, 8, 1);

      // Pull down records for current service year in one request
      const { data, error } = await supabase
        .from("daily_records")
        .select("id, user_id, date, hours, bible_studies, note")
        .eq("user_id", userId)
        .gte("date", serviceYearStart)
        .lt("date", serviceYearEnd)
        .order("date", { ascending: true });
      if (error) throw error;
      const list = (data ?? []) as any[];

      // Populate day cache and month caches
      const entries: Array<readonly [string, unknown]> = profile?.id === userId ? [[`profile:${userId}`, profile]] : [];
      const monthMap = new Map<string, any[]>();
      for (const rec of list) {
        entries.push([`daily:${rec.user_id}:${rec.date}`, rec]);
        const mk = String(rec.date).slice(0, 7);
        const arr = monthMap.get(mk) ?? [];
        arr.push(rec);
        monthMap.set(mk, arr);
      }
      for (const [mk, arr] of monthMap.entries()) {
        arr.sort((a, b) => a.date.localeCompare(b.date));
        entries.push([`daily:${userId}:month:${mk}`, arr]);
      }
      if (!isActive(userId) || !(await cacheSetManyIfOutboxEmpty(entries, scope))) return;

      // Notify UI to refresh from cache; no network fetch in listeners
      try {
        window.dispatchEvent(new CustomEvent("daily-record-updated"));
      } catch {}
    } catch {}
  };

  let disposed = false;
  let pending: ReturnType<typeof setTimeout> | undefined;
  let running = false;
  let reconnectQueued = false;

  const runOnlineTasks = (reconnected = false) => {
    if (disposed || !navigator.onLine) return;
    if (running) {
      // A real reconnect may recover a failed write; focus events alone need
      // not start another full refresh while the current one is running.
      reconnectQueued ||= reconnected;
      return;
    }
    if (pending !== undefined) return;
    // Leave initial rendering and foreground input a chance to paint first.
    pending = setTimeout(async () => {
      pending = undefined;
      if (disposed || !navigator.onLine) return;
      running = true;
      void pingOrigin();
      try {
        const { data, error } = await browserAuth.getSession();
        const session = data?.session;
        if (error || !session?.user.id || !session.access_token || !isActive(session.user.id)) return;
        const userId = session.user.id;
        const token = session.access_token;
        // Authenticate this exact JWT; all downstream operations use the same
        // token, not a mutable client session that may switch users mid-flush.
        const verified = await browserAuth.getUser(token);
        if (verified.error || verified.data.user?.id !== userId || !isActive(userId)) return;
        const supabase = createClient(
          process.env.NEXT_PUBLIC_SUPABASE_URL!,
          process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
          { accessToken: async () => token },
        );
        const scope: Scope = { userId };
        const outboxEmpty = await flushOutbox(supabase, scope);
        if (outboxEmpty && isActive(userId) && navigator.onLine) await hydrateCache(supabase, scope);
      } catch {
        // A stale or unavailable login leaves the queue intact.
      } finally {
        running = false;
        if (reconnectQueued) {
          reconnectQueued = false;
          runOnlineTasks();
        }
      }
    }, 150);
  };

  const onOnline = () => {
    dispatchReachability(true, true, true);
    runOnlineTasks(true);
  };
  const onOffline = () => dispatchReachability(false, false, false);
  const onIdentityReady = () => runOnlineTasks();
  const onVisible = () => {
    if (document.visibilityState === "visible") runOnlineTasks();
  };

  window.addEventListener("online", onOnline);
  window.addEventListener(OFFLINE_IDENTITY_READY, onIdentityReady);
  window.addEventListener("offline", onOffline);
  document.addEventListener("visibilitychange", onVisible);
  // Kick once on load
  if (navigator.onLine) {
    // Assume both reachable at first; subsequent pings correct this quickly.
    dispatchReachability(true, true, true);
    runOnlineTasks();
  } else {
    dispatchReachability(false, false, false);
  }

  return () => {
    disposed = true;
    if (pending !== undefined) clearTimeout(pending);
    window.removeEventListener("online", onOnline);
    window.removeEventListener(OFFLINE_IDENTITY_READY, onIdentityReady);
    window.removeEventListener("offline", onOffline);
    document.removeEventListener("visibilitychange", onVisible);
  };
}
