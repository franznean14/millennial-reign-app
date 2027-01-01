"use client";

import { cacheSetManyIfOutboxEmpty, outboxReadAll, outboxAcknowledge, type OutboxItem } from "./store";
import { createSupabaseBrowserClient,createOutboxWriteClient } from "@/lib/supabase/client";
import {verifiedDailyReceipt,verifiedLinkedReceipt} from "./write-receipts";
import { fieldServicePilotEnabled } from "@/lib/db/field-service-contract";
import { normalizeDailyHours } from "@/lib/db/dailyRecords";

export function initOfflineSync() {
  const supabase = createSupabaseBrowserClient();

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

  const flushOutbox = async (): Promise<boolean> => {
    try {
      const items = await outboxReadAll();
      if (!items.length) return true;
      const sessionResult=await supabase.auth.getSession();
      const session=sessionResult.data?.session;
      if(sessionResult.error||!session?.access_token||!session.user?.id)return false;
      const owner=session.user.id;
      const verified=await supabase.auth.getUser(session.access_token);
      if(verified.error||verified.data.user?.id!==owner)return false;
      const writer=createOutboxWriteClient(session.access_token);
      // Unknown or protected owner: no direct legacy day/visit replay.
      const pilot=await fieldServicePilotEnabled(owner,supabase);
      const stillOwner=async()=>{
        const next=await supabase.auth.getSession();
        return !next.error&&next.data.session?.user.id===owner&&next.data.session?.access_token===session.access_token;
      };
      const day=(item:OutboxItem):string|undefined=>item.type==="upsert_daily"||item.type==="delete_daily"?item.payload?.date:item.type==="add_bible_study_with_visit"||item.type==="delete_bible_study_with_visit"?item.payload?.p_visit_date:undefined;
      const belongsToOwner=(item:OutboxItem)=>
        item.type==="upsert_daily"||item.type==="delete_daily"?item.payload?.user_id===owner&&(item.owner===undefined||item.owner===owner):item.owner===owner;
      const owned=(item:OutboxItem)=>item.receiptVersion===1&&belongsToOwner(item);
      const paused=()=>{try{return localStorage.getItem(`field-service-recovery-pause:${owner}`)==="1";}catch{return false;}};
      let anyFlushed=false,profileBlocked=false;
      // Preserve original enqueue order for dependent operations. Only batch
      // consecutive, distinct own dates; a failed/unbound item blocks later
      // commands on that same day. Never infer an unknown linked actor.
      const blocked=new Set<string>();
      for(const item of items){
        if((item.receiptVersion!==1&&belongsToOwner(item))||(!item.owner&&(item.type==="add_bible_study_with_visit"||item.type==="delete_bible_study_with_visit"))){
          const d=day(item);if(d)blocked.add(d);
          if(item.type==="upsert_profile")profileBlocked=true;
        }
      }
      for(let i=0;i<items.length;){
        const item=items[i++],d=day(item);
        if(!owned(item)||!(await stillOwner()))continue;
        if(item.type==="field_service_versioned")continue; // explicit exact retry only, never automatic scope-sensitive replay
        if(item.type!=="upsert_profile"&&(pilot!==false||paused()||!d||blocked.has(d)))continue;
        if(item.type==="upsert_profile"&&profileBlocked)continue;
        let batch=[item],proved=false;
        try{
          if(item.type==="upsert_daily"||item.type==="delete_daily"){
            const dates=new Set([d!]);
            while(i<items.length&&batch.length<200){
              const next=items[i],nd=day(next);
              if(next.type!==item.type||!owned(next)||!nd||dates.has(nd)||blocked.has(nd))break;
              batch.push(next);dates.add(nd);i++;
            }
            const payloads=batch.map(x=>item.type==="upsert_daily"?{...x.payload,hours:normalizeDailyHours(x.payload.hours)}:x.payload);
            const response=item.type==="upsert_daily"?
              await writer.from("daily_records").upsert(payloads,{onConflict:"user_id,date"}).select():
              await writer.from("daily_records").delete().eq("user_id",owner).in("date",[...dates]).select("user_id,date");
            proved=verifiedDailyReceipt(payloads,response.data,response.error,owner,item.type==="upsert_daily");
          }else if(item.type==="upsert_profile"){
            if(item.payload?.id&&item.payload.id!==owner){profileBlocked=true;continue;}
            const {data,error}=await writer.from("profiles").upsert({...item.payload,id:owner},{onConflict:"id"}).select("id").single();
            proved=!error&&data?.id===owner;
          }else{
            const {data,error}=await writer.rpc(item.type,item.payload);
            proved=verifiedLinkedReceipt(item.payload,data,error,owner,item.type==="delete_bible_study_with_visit");
          }
          // Do not publish/cache a different user's receipt, or remove a
          // changed queue. Optimistic cache remains intact until the entire
          // outbox is empty and main's existing guarded hydration runs.
          if(proved&&await stillOwner()&&await outboxAcknowledge(batch))anyFlushed=true;
          else{
            if(item.type==="upsert_profile")profileBlocked=true;
            for(const row of batch){const date=day(row);if(date)blocked.add(date);}
          }
        }catch{
          if(item.type==="upsert_profile")profileBlocked=true;
          for(const row of batch){const date=day(row);if(date)blocked.add(date);}
        }
      }
      const outboxEmpty=(await outboxReadAll()).length===0;
      if(anyFlushed&&outboxEmpty){
        try{window.dispatchEvent(new CustomEvent("daily-record-updated"));window.dispatchEvent(new CustomEvent("offline-sync-flushed"));}catch{}
      }
      return outboxEmpty;
    }catch{return false;}
  };

  const hydrateCache = async () => {
    try {
      await supabase.auth.getSession();
      const { data: userRes } = await supabase.auth.getUser();
      const userId = userRes.user?.id;
      if (!userId) return;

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
      const entries: Array<readonly [string, unknown]> = profile ? [[`profile:${userId}`, profile]] : [];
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
      if (!(await cacheSetManyIfOutboxEmpty(entries))) return;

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
        // Refresh the snapshot after any queued writes, not in parallel.
        const outboxEmpty = await flushOutbox();
        if (outboxEmpty && !disposed && navigator.onLine) await hydrateCache();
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
  const onVisible = () => {
    if (document.visibilityState === "visible") runOnlineTasks();
  };

  window.addEventListener("online", onOnline);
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
    window.removeEventListener("offline", onOffline);
    document.removeEventListener("visibilitychange", onVisible);
  };
}
