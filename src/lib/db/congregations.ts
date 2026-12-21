"use client";

import { createSupabaseBrowserClient } from "@/lib/supabase/client";
import { cacheDelete, cacheGet, cacheSet } from "@/lib/offline/store";
import { toast } from "@/components/ui/sonner";

export interface Congregation {
  id?: string;
  name: string;
  address?: string | null;
  lat?: number | null;
  lng?: number | null;
  midweek_day: number; // 1=Mon..5=Fri
  midweek_start: string; // HH:MM
  weekend_day: number; // 0=Sun or 6=Sat
  weekend_start: string; // HH:MM
  meeting_duration_minutes: number;
  business_witnessing_enabled?: boolean;
}

export async function getMyCongregation(): Promise<Congregation | null> {
  const supabase = createSupabaseBrowserClient();
  const { data: { session } } = await supabase.auth.getSession();
  const id = session?.user.id;
  if (!id) return null;
  const key = `cong:mine:v2:${id}`;
  if (typeof navigator !== "undefined" && !navigator.onLine) {
    return await cacheGet<Congregation>(key).catch(() => null);
  }
  try {
    const { data, error } = await supabase.rpc("get_my_congregation");
    const { data: { session: current } } = await supabase.auth.getSession();
    if (current?.user.id !== id) return null;
    if (error || !data) {
      await cacheDelete(key).catch(() => {});
      return null;
    }
    const cong = data as Congregation;
    await cacheSet(key, cong).catch(() => {});
    return cong;
  } catch { return null; }
}

export async function isAdmin(uid: string | null): Promise<boolean> {
  if (!uid) return false;
  const supabase = createSupabaseBrowserClient();
  try {
    await supabase.auth.getSession();
  } catch {}
  try {
    const { data } = await supabase.rpc("is_admin", { uid });
    return !!data;
  } catch {
    return false;
  }
}

export async function saveCongregation(input: Congregation): Promise<Congregation | null> {
  const supabase = createSupabaseBrowserClient();
  try {
    await supabase.auth.getSession();
  } catch {}
  try {
    // Normalize payload and guarantee non-null meeting duration
    const payload = {
      name: input.name,
      address: input.address ?? null,
      lat: input.lat ?? null,
      lng: input.lng ?? null,
      midweek_day: input.midweek_day,
      midweek_start: (input.midweek_start ?? "").slice(0, 5),
      weekend_day: input.weekend_day,
      weekend_start: (input.weekend_start ?? "").slice(0, 5),
      meeting_duration_minutes: input.meeting_duration_minutes ?? 105,
      business_witnessing_enabled: !!(input as any).business_witnessing_enabled,
    } as const;
    if (!input.id) {
      toast.error("Use a verified congregation setup permission to create a congregation.");
      return null;
    }
    const { error } = await supabase.from("congregations").update(payload).eq("id", input.id);
    if (error) throw error;
    const updated = await getMyCongregation();
    toast.success("Congregation updated");
    return updated;
  } catch (e: any) {
    const msg = e?.message || "Failed to save congregation";
    toast.error(msg);
    return null;
  }
}
