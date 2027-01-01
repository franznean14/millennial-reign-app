"use client";

import { createSupabaseBrowserClient } from "@/lib/supabase/client";
import type { Profile, Role, Gender } from "./types";
import { cacheGet, cacheSet, outboxEnqueue } from "@/lib/offline/store";
import { toast } from "@/components/ui/sonner";

const TABLE = "profiles";

const PROFILE_SELECT_COLUMNS =
  "id, first_name, last_name, middle_name, date_of_birth, date_of_baptism, privileges, avatar_url, role, time_zone, username, gender, congregation_id, group_name, is_congregation_guest, phone_number, address, address_latitude, address_longitude";

export async function getProfile(userId: string): Promise<Profile | null> {
  const supabase = createSupabaseBrowserClient();
  const cacheKey = `profile:${userId}`;

  // Offline-first: cache is the immediate fallback source.
  const cached = await cacheGet<Profile>(cacheKey);

  // While offline, only cached profile is available.
  if (typeof navigator !== "undefined" && !navigator.onLine) {
    return cached && cached.id === userId ? cached : null;
  }

  // Ensure session is hydrated (avoids RLS errors during initial hydration)
  try {
    await supabase.auth.getSession();
  } catch {}

  try {
    const { data, error } = await supabase
      .from(TABLE)
      .select(PROFILE_SELECT_COLUMNS)
      .eq("id", userId)
      .single();

    if (error) {
      // Do not throw to keep callers simple; fall back to cache if any
      console.error("getProfile: error fetching profile by id", { userId, error });
      return cached && cached.id === userId ? cached : null;
    }

    const prof = (data as Profile) ?? null;
    if (prof) {
      await cacheSet(cacheKey, prof);
    }
    return prof ?? (cached && cached.id === userId ? cached : null);
  } catch (e) {
    console.error("getProfile: unexpected error", e);
    // As a last resort return valid cached profile if it matches, else null
    return cached && cached.id === userId ? cached : null;
  }
}

// Admin function to update another user's profile (only specific fields)
export async function updateUserProfile(targetUserId: string, updates: {
  privileges?: string[];
  group_name?: string | null;
  congregation_id?: string | null;
  is_congregation_guest?: boolean;
}) {
  const supabase = createSupabaseBrowserClient();
  try {
    await supabase.auth.getSession();
  } catch {}

  try {
    const { data, error } = await supabase
      .from(TABLE)
      .update({
        ...updates,
        updated_at: new Date().toISOString()
      })
      .eq('id', targetUserId)
      .select()
      .single();

    if (error) throw error;
    
    const profile = data as Profile;
    await cacheSet(`profile:${targetUserId}`, profile);
    return profile;
  } catch (e: any) {
    const msg = e?.message || "Failed to update user profile";
    console.error("Admin profile update error:", e);
    throw new Error(msg);
  }
}

export async function upsertProfile(input: Omit<Profile, "id" | "role"> & { id: string; role?: Role }) {
  const supabase = createSupabaseBrowserClient();
  try {
    await supabase.auth.getSession();
  } catch {}
  const { first_name, last_name } = input as any;
  // Helper to sanitize privileges consistently across try/catch paths
  const sanitizePrivileges = (raw: any, gender: Gender | null) => {
    let privs: string[] = Array.isArray(raw) ? [...raw] : [];
    privs = Array.from(new Set(privs));
    const allowed = ['Elder','Ministerial Servant','Regular Pioneer','Auxiliary Pioneer','Secretary','Coordinator','Group Overseer','Group Assistant'];
    privs = privs.filter((p) => allowed.includes(p));
    if (privs.includes('Regular Pioneer') && privs.includes('Auxiliary Pioneer')) {
      privs = privs.filter((p) => p !== 'Auxiliary Pioneer');
    }
    if (privs.includes('Ministerial Servant') && privs.includes('Elder')) {
      privs = privs.filter((p) => p !== 'Ministerial Servant');
    }
    const elderOnly = ['Secretary','Coordinator','Group Overseer'];
    if (elderOnly.some((p) => privs.includes(p)) && !privs.includes('Elder')) {
      // Drop elder-only if Elder isn't present
      privs = privs.filter((p) => !elderOnly.includes(p));
    }
    if ((privs.includes('Ministerial Servant') || privs.includes('Elder')) && gender !== 'male') {
      // Drop MS/Elder when gender isn't male
      privs = privs.filter((p) => p !== 'Ministerial Servant' && p !== 'Elder');
    }
    return privs;
  };
  // Normalize optional fields: empty strings -> null; dates as 'YYYY-MM-DD' or null; arrays default
  const norm = {
    middle_name: (input as any).middle_name ? String((input as any).middle_name) : null,
    date_of_birth: (() => {
      const v = (input as any).date_of_birth;
      if (!v) return null;
      const s = String(v);
      return s.length === 10 ? s : null;
    })(),
    date_of_baptism: (() => {
      const v = (input as any).date_of_baptism;
      if (!v) return null;
      const s = String(v);
      return s.length === 10 ? s : null;
    })(),
    privileges: Array.isArray((input as any).privileges) ? (input as any).privileges : [],
    avatar_url: (input as any).avatar_url ? String((input as any).avatar_url) : null,
    time_zone: (input as any).time_zone ? String((input as any).time_zone) : null,
    username: (input as any).username ? String((input as any).username) : null,
    // profile fields
    gender: ((): Gender | null => {
      const g = (input as any).gender;
      if (!g) return null;
      const s = String(g).toLowerCase();
      return s === "male" || s === "female" ? (s as Gender) : null;
    })(),
    congregation_id: (input as any).congregation_id ?? null,
    group_name: (input as any).group_name ? String((input as any).group_name) : null,
  } as const;
  // Ensure we always have a computed list for offline optimistic path
  let computedPrivs: string[] = sanitizePrivileges((input as any).privileges, norm.gender);
  try {
    // Proactively check username availability if provided
    if (norm.username) {
      try {
        const { data: ok } = await supabase.rpc("is_username_available", { u: norm.username });
        if (ok === false) {
          throw new Error("Username already taken. Try a different one.");
        }
      } catch (e) {
        if ((e as any)?.message) throw e;
      }
    }
    // Single codepath: upsert via table with RLS, avoids RPC casting issues
    // Enforce client-side constraints to align with DB checks
    const gender = norm.gender;
    let privs: string[] = sanitizePrivileges((input as any).privileges, gender);
    // Strict errors for invalid requests
    if ((['Secretary','Coordinator','Group Overseer'] as string[]).some((p) => (input as any).privileges?.includes?.(p)) && !privs.includes('Elder')) {
      throw new Error('Secretary/Coordinator/Group Overseer require Elder.');
    }
    if ((['Ministerial Servant','Elder'] as string[]).some((p) => (input as any).privileges?.includes?.(p)) && gender !== 'male') {
      throw new Error('Ministerial Servant or Elder requires gender=male.');
    }
    computedPrivs = privs;

    const record: any = {
      id: input.id,
      first_name,
      last_name,
      middle_name: norm.middle_name,
      date_of_birth: norm.date_of_birth as any,
      date_of_baptism: norm.date_of_baptism as any,
      privileges: privs as any,
      avatar_url: norm.avatar_url,
      time_zone: norm.time_zone,
      username: norm.username,
      gender: norm.gender as any,
      group_name: norm.group_name as any,
      // Contact information fields
      phone_number: (input as any).phone_number ? String((input as any).phone_number) : null,
      address: (input as any).address ? String((input as any).address) : null,
      address_latitude: (input as any).address_latitude ? Number((input as any).address_latitude) : null,
      address_longitude: (input as any).address_longitude ? Number((input as any).address_longitude) : null,
    };
    // Only include congregation_id when explicitly provided by caller.
    if (Object.prototype.hasOwnProperty.call(input as any, 'congregation_id')) {
      (record as any).congregation_id = norm.congregation_id as any;
    }
    const { data, error } = await supabase
      .from(TABLE)
      .upsert(record, { onConflict: "id" })
      .select()
      .single();
    if (error) throw error;
    const prof = data as Profile;
    await cacheSet(`profile:${input.id}`, prof);
    return prof;
  } catch (e: any) {
    // Surface validation/permission errors; queue only network/offline failures.
    const code = e?.code || e?.details || "";
    const msg = e?.message || "Failed to save profile";
    const normalized = String(msg).toLowerCase();
    const refreshCachedProfile = async () => {
      try {
        const { data } = await supabase
          .from(TABLE)
          .select(PROFILE_SELECT_COLUMNS)
          .eq("id", input.id)
          .single();
        if (data) {
          await cacheSet(`profile:${input.id}`, data as Profile);
        }
      } catch {
        // Best-effort cache correction only.
      }
    };
    if (/insufficient_privilege/i.test(msg)) {
      await refreshCachedProfile();
      throw new Error("You don’t have permission to change congregation assignment. Ask an elder or admin.");
    }
    if (
      normalized.includes("only elders may") ||
      normalized.includes("congregation privileges") ||
      normalized.includes("role cannot be changed") ||
      normalized.includes("cannot be changed from profile") ||
      normalized.includes("require elder")
    ) {
      await refreshCachedProfile();
      throw new Error(msg);
    }
    if (String(code).includes("23505") || /unique/i.test(msg)) {
      // Likely username conflict
      const hint = "Username already taken. Try a different one.";
      // eslint-disable-next-line no-console
      console.warn("Profile save unique violation:", e);
      throw new Error(hint);
    }
    const isOfflineRetryable =
      (typeof navigator !== "undefined" && !navigator.onLine) ||
      normalized.includes("failed to fetch") ||
      normalized.includes("network request failed") ||
      normalized.includes("networkerror") ||
      normalized.includes("load failed") ||
      normalized.includes("timeout");
    if (!isOfflineRetryable) {
      await refreshCachedProfile();
      throw new Error(msg);
    }
    await outboxEnqueue({
      type: "upsert_profile",
      owner:input.id,
      payload: { first_name, last_name, ...norm },
    });
    const optimistic: Profile = {
      id: input.id,
      first_name,
      last_name,
      middle_name: norm.middle_name,
      date_of_birth: norm.date_of_birth as any,
      date_of_baptism: norm.date_of_baptism as any,
      privileges: computedPrivs as any,
      avatar_url: norm.avatar_url,
      role: (input as any).role ?? "user",
      time_zone: norm.time_zone,
      username: norm.username,
      gender: norm.gender as any,
      congregation_id: (Object.prototype.hasOwnProperty.call(input as any, 'congregation_id') ? (norm.congregation_id as any) : (undefined as any)),
      group_name: norm.group_name,
      // Contact information fields
      phone_number: (input as any).phone_number ? String((input as any).phone_number) : null,
      address: (input as any).address ? String((input as any).address) : null,
      address_latitude: (input as any).address_latitude ? Number((input as any).address_latitude) : null,
      address_longitude: (input as any).address_longitude ? Number((input as any).address_longitude) : null,
    };
    await cacheSet(`profile:${input.id}`, optimistic);
    toast.error("Working offline. Changes queued.", { description: msg });
    return optimistic;
  }
}
