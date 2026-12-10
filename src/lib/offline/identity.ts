// A document can bind to one authenticated account only. In-flight reads from
// an old React tree must never be re-keyed against the next account.
let owner: string | null = null;
let membership: string | null | undefined;
let locked = false;

export const OFFLINE_IDENTITY_READY = "cong-offline-identity-ready";

export function bindOfflineIdentity(userId: string): boolean {
  if (locked || (owner !== null && owner !== userId)) {
    locked = true;
    return false;
  }
  const firstBinding = owner === null;
  owner = userId;
  if (firstBinding && typeof window !== "undefined") window.dispatchEvent(new Event(OFFLINE_IDENTITY_READY));
  return true;
}

export function lockOfflineIdentity() {
  if (owner !== null) locked = true;
}

export function confirmOfflineMembership(userId: string, congregationId: string | null): boolean {
  if (locked || owner !== userId) return false;
  if (membership !== undefined && membership !== congregationId) {
    locked = true;
    return false;
  }
  membership = congregationId;
  return true;
}

export function offlineIdentity() {
  return locked || owner === null ? null : { userId: owner, congregationId: membership };
}

export function scopedOfflineCacheKey(key: string): string | null {
  // Only a non-private appearance preference remains shared.
  if (key === "theme:dark") return key;
  const identity = offlineIdentity();
  if (!identity) return null;
  const { userId, congregationId } = identity;
  const ownerPart = encodeURIComponent(userId);
  if (key === `profile:${userId}` || key === `monthly:${userId}` || key.startsWith(`daily:${userId}:`)) {
    return `v2:user:${ownerPart}:${key}`;
  }
  // No unscoped fallback, even if a former session populated this browser.
  // Shared records need the membership from a live profile fetch.
  if (congregationId === undefined) return null;
  return `v2:shared:${ownerPart}:${congregationId === null ? "-" : encodeURIComponent(congregationId)}:${key}`;
}

// Older form components use browser storage directly for drafts and lookups.
// Keep them on the same private boundary as IndexedDB, without migrating any
// ownerless legacy entry into whoever happens to sign in first.
function scopedStorage(storage: "localStorage" | "sessionStorage") {
  return {
    getItem(key: string): string | null {
      const scoped = scopedOfflineCacheKey(key);
      if (!scoped) return null;
      try { return window[storage].getItem(scoped); } catch { return null; }
    },
    setItem(key: string, value: string) {
      const scoped = scopedOfflineCacheKey(key);
      if (scoped) window[storage].setItem(scoped, value);
    },
    removeItem(key: string) {
      const scoped = scopedOfflineCacheKey(key);
      if (scoped) window[storage].removeItem(scoped);
    },
  };
}

export const privateLocalStorage = scopedStorage("localStorage");
export const privateSessionStorage = scopedStorage("sessionStorage");
