"use client";

// Minimal IndexedDB helpers for caching and an outbox.
// Serialized read/write transactions avoid Safari/WebKit flakes and Blink
// UnknownError ("Failed to delete record from object store") under concurrent
// cacheSet/cacheDelete bursts from home summary, profile, theme, etc.

export type OutboxItem = {
  id?: number;
  type: "upsert_profile" | "upsert_daily" | "delete_daily" | "add_bible_study_with_visit" | "delete_bible_study_with_visit" | "field_service_versioned";
  payload: any;
  /** New entries bind actor outside the RPC payload; historical entries remain unbound. */
  owner?: string;
  /** Absent on pre-upgrade requests: retain for explicit review, never auto-replay. */
  receiptVersion?: 1;
  createdAt: number;
};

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
  const db = await ensureDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(CACHE_STORE, "readonly");
    let value: T | undefined;
    tx.onerror = () => reject(tx.error ?? new Error("cacheGet transaction failed"));
    tx.onabort = () => reject(tx.error ?? new Error("cacheGet transaction aborted"));
    tx.oncomplete = () => resolve(value ?? null);
    const store = tx.objectStore(CACHE_STORE);
    const req = store.get(key);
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
  if (entries.length) await writeCacheEntries(entries, false);
}

/** A stale server snapshot must not overwrite an optimistic edit or deletion. */
export async function cacheSetManyIfOutboxEmpty(entries: CacheEntries): Promise<boolean> {
  return writeCacheEntries(entries, true);
}

function writeCacheEntries(entries: CacheEntries, requireEmptyOutbox: boolean): Promise<boolean> {
  return enqueueWrite(async () => {
    const db = await ensureDb();
    return new Promise<boolean>((resolve, reject) => {
      // Check both stores in one transaction, so another tab cannot queue an
      // edit between the outbox check and the snapshot write.
      const tx = db.transaction(requireEmptyOutbox ? [CACHE_STORE, OUTBOX_STORE] : CACHE_STORE, "readwrite");
      let wroteSnapshot = false;
      tx.onerror = () => reject(tx.error ?? new Error("cache write transaction failed"));
      tx.onabort = () => reject(tx.error ?? new Error("cache write transaction aborted"));
      tx.oncomplete = () => resolve(wroteSnapshot);
      const write = () => {
        const store = tx.objectStore(CACHE_STORE);
        try {
          for (const [key, value] of entries) store.put(value, key);
          wroteSnapshot = true;
        } catch (error) {
          tx.abort();
          reject(error);
        }
      };
      if (requireEmptyOutbox) {
        const count = tx.objectStore(OUTBOX_STORE).count();
        count.onsuccess = () => {
          if (count.result === 0) write();
        };
      } else {
        write();
      }
    });
  });
}

/** Compare and remove one exact cached draft atomically across browser tabs. */
export async function cacheDeleteIfEquals(key:string,expected:unknown):Promise<boolean>{
  return enqueueWrite(async()=>{
    const db=await ensureDb();
    return new Promise<boolean>((resolve,reject)=>{
      const tx=db.transaction(CACHE_STORE,"readwrite"),store=tx.objectStore(CACHE_STORE);
      let removed=false;
      tx.onerror=()=>reject(tx.error??new Error("Draft compare transaction failed"));
      tx.onabort=()=>reject(tx.error??new Error("Draft compare transaction aborted"));
      tx.oncomplete=()=>resolve(removed);
      const read=store.get(key);
      read.onsuccess=()=>{if(JSON.stringify(read.result)===JSON.stringify(expected)){store.delete(key);removed=true;}};
      read.onerror=()=>reject(read.error??new Error("Draft read failed"));
    });
  });
}
export async function cacheDelete(key: string): Promise<void> {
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
            const req = store.delete(key);
            req.onerror = () => reject(req.error ?? tx.error);
          },
          reject
        );
      })
  );
}

export async function outboxEnqueue(item: Omit<OutboxItem, "id" | "createdAt" | "receiptVersion">) {
  return enqueueWrite(
    () =>
      new Promise<number>((resolve, reject) => {
        void ensureDb().then(
          (db) => {
            const entry: OutboxItem = { ...item, createdAt: Date.now(), receiptVersion:1 };
            const tx = db.transaction(OUTBOX_STORE, "readwrite");
            let newId: number | undefined;
            tx.onerror = () => reject(tx.error ?? new Error("outboxEnqueue transaction failed"));
            tx.onabort = () => reject(tx.error ?? new Error("outboxEnqueue transaction aborted"));
            tx.oncomplete = () => {
              if (newId !== undefined) {
                try{window.dispatchEvent(new CustomEvent("field-service-outbox-changed"));}catch{}
                resolve(newId);
              }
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

export async function outboxReadAll(): Promise<OutboxItem[]> {
  const db = await ensureDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(OUTBOX_STORE, "readonly");
    let rows: OutboxItem[] | undefined;
    tx.onerror = () => reject(tx.error ?? new Error("outboxReadAll transaction failed"));
    tx.onabort = () => reject(tx.error ?? new Error("outboxReadAll transaction aborted"));
    tx.oncomplete = () => resolve(rows ?? []);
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
            tx.oncomplete = () => {try{window.dispatchEvent(new CustomEvent("field-service-outbox-changed"));}catch{};resolve();};
            const store = tx.objectStore(OUTBOX_STORE);
            const req = store.delete(id);
            req.onerror = () => reject(req.error ?? tx.error);
          },
          reject
        );
      })
  );
}

/** Acknowledge only the immutable entries that were actually sent. */
export async function outboxAcknowledge(expected: readonly OutboxItem[]):Promise<boolean>{
  if(!expected.length||expected.some(e=>typeof e.id!=="number"))return false;
  return enqueueWrite(async()=>{
    const db=await ensureDb();
    return new Promise<boolean>((resolve,reject)=>{
      const tx=db.transaction(OUTBOX_STORE,"readwrite"),store=tx.objectStore(OUTBOX_STORE);
      let confirmed=false,remaining=expected.length,valid=true;
      tx.onerror=()=>reject(tx.error??new Error("Outbox acknowledgment failed"));
      tx.onabort=()=>reject(tx.error??new Error("Outbox acknowledgment aborted"));
      tx.oncomplete=()=>{
        if(confirmed){try{window.dispatchEvent(new CustomEvent("field-service-outbox-changed"));}catch{}}
        resolve(confirmed);
      };
      for(const item of expected){
        const request=store.get(item.id!);
        request.onsuccess=()=>{
          valid &&= JSON.stringify(request.result)===JSON.stringify(item);
          if(--remaining===0&&valid){
            for(const entry of expected)store.delete(entry.id!);
            confirmed=true;
          }
        };
        request.onerror=()=>reject(request.error??new Error("Outbox acknowledgment read failed"));
      }
    });
  });
}
