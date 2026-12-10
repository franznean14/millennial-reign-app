"use client";

import { offlineIdentity, scopedOfflineCacheKey } from "./identity";

// Minimal IndexedDB helpers for caching and an outbox.
// Serialized read/write transactions avoid Safari/WebKit flakes and Blink
// UnknownError ("Failed to delete record from object store") under concurrent
// cacheSet/cacheDelete bursts from home summary, profile, theme, etc.

type OutboxItem = {
  id?: number;
  type: "upsert_profile" | "upsert_daily" | "delete_daily" | "add_bible_study_with_visit" | "delete_bible_study_with_visit";
  payload: any;
  createdAt: number;
  ownerId?: string; // absent on legacy entries: retain but never replay
  congregationId?: string | null;
};

type ReplayScope = { userId: string; congregationId?: string | null };

export function isCongregationScopedEdit(type: OutboxItem["type"]): boolean {
  return type === "upsert_profile" || type === "add_bible_study_with_visit" || type === "delete_bible_study_with_visit";
}

function pendingForScope(row: OutboxItem, { userId, congregationId }: ReplayScope): boolean {
  if (row.ownerId !== userId) return false;
  if (!isCongregationScopedEdit(row.type) || congregationId === undefined) return true;
  return row.congregationId === congregationId;
}

const DB_NAME = "mr-app";
const DB_VERSION = 1;
const CACHE_STORE = "cache";
const OUTBOX_STORE = "outbox";

let dbSingleton: Promise<IDBDatabase> | null = null;

function resetDbSingleton() {
  dbSingleton = null;
}

function ensureDb(): Promise<IDBDatabase> {
  if (typeof indexedDB === "undefined") {
    return Promise.reject(new Error("indexedDB is not supported in this environment"));
  }
  if (dbSingleton) return dbSingleton;
  dbSingleton = new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, DB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains(CACHE_STORE)) db.createObjectStore(CACHE_STORE);
      if (!db.objectStoreNames.contains(OUTBOX_STORE))
        db.createObjectStore(OUTBOX_STORE, { keyPath: "id", autoIncrement: true });
    };
    req.onsuccess = () => {
      const db = req.result;
      db.onclose = () => resetDbSingleton();
      db.onversionchange = () => {
        db.close();
        resetDbSingleton();
      };
      resolve(db);
    };
    req.onerror = () => {
      resetDbSingleton();
      reject(req.error);
    };
    req.onblocked = () => {
      console.warn('[mr-app] IndexedDB "mr-app" open blocked; close other tabs using the app.');
    };
  });
  return dbSingleton;
}

/** Serialized chain so only one readwrite transaction runs at a time per DB. */
let writeQueue: Promise<unknown> = Promise.resolve();

function enqueueWrite<T>(run: () => Promise<T>): Promise<T> {
  const next = writeQueue.then(() => run(), () => run());
  writeQueue = next.then(
    () => undefined,
    () => undefined
  );
  return next;
}

export async function cacheGet<T = any>(key: string): Promise<T | null> {
  const storageKey = scopedOfflineCacheKey(key);
  if (!storageKey) return null;
  const db = await ensureDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(CACHE_STORE, "readonly");
    let value: T | undefined;
    tx.onerror = () => reject(tx.error ?? new Error("cacheGet transaction failed"));
    tx.onabort = () => reject(tx.error ?? new Error("cacheGet transaction aborted"));
    tx.oncomplete = () => resolve(scopedOfflineCacheKey(key) === storageKey ? value ?? null : null);
    const store = tx.objectStore(CACHE_STORE);
    const req = store.get(storageKey);
    req.onsuccess = () => {
      value = req.result as T | undefined;
    };
    req.onerror = () => reject(req.error ?? tx.error);
  });
}

export async function cacheSet(key: string, value: unknown): Promise<void> {
  return cacheSetMany([[key, value]]);
}

type CacheEntries = ReadonlyArray<readonly [string, unknown]>;

export async function cacheSetMany(entries: CacheEntries): Promise<void> {
  if (entries.length) await writeCacheEntries(entries);
}

/** A stale server snapshot must not overwrite an optimistic edit or deletion. */
export async function cacheSetManyIfOutboxEmpty(entries: CacheEntries, scope: ReplayScope): Promise<boolean> {
  if (offlineIdentity()?.userId !== scope.userId) return false;
  return writeCacheEntries(entries, scope);
}

function writeCacheEntries(entries: CacheEntries, scope?: ReplayScope): Promise<boolean> {
  // Resolve the key before waiting on the write queue; never relabel an older write.
  const scoped = entries.flatMap(([key, value]) => {
    const storageKey = scopedOfflineCacheKey(key);
    return storageKey ? [{ key, storageKey, value }] : [];
  });
  if (!scoped.length) return Promise.resolve(false);
  return enqueueWrite(async () => {
    const db = await ensureDb();
    return new Promise<boolean>((resolve, reject) => {
      // Check both stores in one transaction, so another tab cannot queue an
      // edit between the outbox check and the snapshot write.
      const tx = db.transaction(scope ? [CACHE_STORE, OUTBOX_STORE] : CACHE_STORE, "readwrite");
      let wroteSnapshot = false;
      tx.onerror = () => reject(tx.error ?? new Error("cache write transaction failed"));
      tx.onabort = () => reject(tx.error ?? new Error("cache write transaction aborted"));
      tx.oncomplete = () => resolve(wroteSnapshot);
      const write = () => {
        const store = tx.objectStore(CACHE_STORE);
        try {
          for (const { key, storageKey, value } of scoped) {
            if (scopedOfflineCacheKey(key) !== storageKey) continue;
            store.put(value, storageKey);
            wroteSnapshot = true;
          }
        } catch (error) {
          tx.abort();
          reject(error);
        }
      };
      if (scope) {
        const pending = tx.objectStore(OUTBOX_STORE).getAll();
        pending.onsuccess = () => {
          if (offlineIdentity()?.userId === scope.userId && !pending.result.some((row: OutboxItem) => pendingForScope(row, scope))) write();
        };
      } else {
        write();
      }
    });
  });
}

export async function cacheDelete(key: string): Promise<void> {
  const storageKey = scopedOfflineCacheKey(key);
  if (!storageKey) return;
  return enqueueWrite(
    () =>
      new Promise((resolve, reject) => {
        void ensureDb().then(
          (db) => {
            const tx = db.transaction(CACHE_STORE, "readwrite");
            tx.onerror = () => reject(tx.error ?? new Error("cacheDelete transaction failed"));
            tx.onabort = () => reject(tx.error ?? new Error("cacheDelete transaction aborted"));
            tx.oncomplete = () => resolve();
            const store = tx.objectStore(CACHE_STORE);
            const req = store.delete(storageKey);
            req.onerror = () => reject(req.error ?? tx.error);
          },
          reject
        );
      })
  );
}

export async function outboxEnqueue(item: Omit<OutboxItem, "id" | "createdAt" | "ownerId" | "congregationId">, ownerId: string) {
  const identity = offlineIdentity();
  if (!identity || identity.userId !== ownerId) throw new Error("Sign in to the same account before saving offline.");
  const needsMembership = isCongregationScopedEdit(item.type);
  if (needsMembership && (identity.congregationId === undefined || (item.type !== "upsert_profile" && identity.congregationId === null))) {
    throw new Error("Reconnect to verify your congregation before saving this change offline.");
  }
  const entry: OutboxItem = {
    ...item, ownerId, createdAt: Date.now(),
    ...(needsMembership ? { congregationId: identity.congregationId } : {}),
  };
  return enqueueWrite(
    () =>
      new Promise<number>((resolve, reject) => {
        void ensureDb().then(
          (db) => {
            const tx = db.transaction(OUTBOX_STORE, "readwrite");
            let newId: number | undefined;
            tx.onerror = () => reject(tx.error ?? new Error("outboxEnqueue transaction failed"));
            tx.onabort = () => reject(tx.error ?? new Error("outboxEnqueue transaction aborted"));
            tx.oncomplete = () => {
              if (newId !== undefined) resolve(newId);
              else reject(new Error("outbox enqueue missing auto-increment key"));
            };
            const store = tx.objectStore(OUTBOX_STORE);
            const req = store.add(entry);
            req.onsuccess = () => {
              newId = req.result as number;
            };
            req.onerror = () => reject(req.error ?? tx.error);
          },
          reject
        );
      })
  );
}

export async function outboxReadOwned(scope: ReplayScope): Promise<OutboxItem[]> {
  const db = await ensureDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(OUTBOX_STORE, "readonly");
    let rows: OutboxItem[] | undefined;
    tx.onerror = () => reject(tx.error ?? new Error("outboxReadOwned transaction failed"));
    tx.onabort = () => reject(tx.error ?? new Error("outboxReadOwned transaction aborted"));
    tx.oncomplete = () => resolve((rows ?? []).filter((row) => pendingForScope(row, scope)));
    const store = tx.objectStore(OUTBOX_STORE);
    const req = store.getAll();
    req.onsuccess = () => {
      rows = (req.result as OutboxItem[]) ?? [];
    };
    req.onerror = () => reject(req.error ?? tx.error);
  });
}

export async function outboxRemove(id: number) {
  return enqueueWrite(
    () =>
      new Promise<void>((resolve, reject) => {
        void ensureDb().then(
          (db) => {
            const tx = db.transaction(OUTBOX_STORE, "readwrite");
            tx.onerror = () => reject(tx.error ?? new Error("outboxRemove transaction failed"));
            tx.onabort = () => reject(tx.error ?? new Error("outboxRemove transaction aborted"));
            tx.oncomplete = () => resolve();
            const store = tx.objectStore(OUTBOX_STORE);
            const req = store.delete(id);
            req.onerror = () => reject(req.error ?? tx.error);
          },
          reject
        );
      })
  );
}
