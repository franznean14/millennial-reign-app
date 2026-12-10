const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const { test } = require("node:test");
const { runInNewContext } = require("node:vm");
const ts = require("typescript");

function loadModule(file, deps, globals = {}) {
  const { outputText } = ts.transpileModule(
    readFileSync(join(__dirname, "..", file), "utf8"),
    { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } },
  );
  const exports = {};
  runInNewContext(outputText, {
    exports,
    require(id) {
      assert.ok(Object.hasOwn(deps, id), `Unexpected import: ${id}`);
      return deps[id];
    },
    ...globals,
  });
  return exports;
}

function syncFixture({
  online = true, queue = [], initialCache = new Map(), serverWrite = async () => ({}),
  flush = async () => [...queue], beforeHydrationResponse = () => {},
} = {}) {
  const window = new EventTarget();
  const document = new EventTarget();
  document.visibilityState = "visible";
  const navigator = { onLine: online };
  const timers = new Map();
  const reads = [];
  const events = [];
  window.addEventListener("offline-sync-flushed", () => events.push("synced"));
  window.addEventListener("daily-record-updated", () => events.push("daily-updated"));
  let nextTimer = 0;
  const supabase = {
    auth: {
      getSession: async () => ({}),
      getUser: async () => ({ data: { user: { id: "example-user" } } }),
    },
    rpc: async () => ({ data: { time_zone: "UTC" } }),
    from(table) {
      const query = {
        select: () => query, eq: () => query, gte: () => query, lt: () => query,
        upsert: (payload) => table === "profiles" ? serverWrite("profile", payload) : {
          select: () => serverWrite("daily", payload),
        },
        delete: () => query,
        in: (_column, dates) => serverWrite("delete", dates),
        order: async () => {
          reads.push("year");
          beforeHydrationResponse();
          return { data: [{ user_id: "example-user", date: "2026-09-01", hours: 1 }] };
        },
      };
      return query;
    },
  };
  const { initOfflineSync } = loadModule("src/lib/offline/sync.ts", {
    "./store": {
      outboxReadAll: async () => { reads.push("outbox"); return flush(); },
      outboxRemove: async (id) => queue.splice(queue.findIndex((entry) => entry.id === id), 1),
      cacheGet: async (key) => initialCache.get(key) ?? null,
      cacheSet: async (key, value) => initialCache.set(key, value),
      cacheSetMany: async (entries) => reads.push(...entries.map(([key]) => key)),
      cacheSetManyIfOutboxEmpty: async (entries) => {
        if (queue.length) return false;
        for (const [key, value] of entries) {
          reads.push(key);
          initialCache.set(key, value);
        }
        return true;
      },
    },
    "@/lib/supabase/client": { createSupabaseBrowserClient: () => supabase },
    "@/lib/db/dailyRecords": { normalizeDailyHours: (value) => value },
  }, {
    window, document, navigator, location: { origin: "http://localhost" },
    fetch: async () => ({}), AbortController, CustomEvent,
    setTimeout(callback) { timers.set(++nextTimer, callback); return nextTimer; },
    clearTimeout(timer) { timers.delete(timer); },
  });
  const advance = () => {
    const next = timers.entries().next().value;
    assert.ok(next, "expected a pending cycle");
    timers.delete(next[0]);
    return next[1]();
  };
  return { window, document, navigator, timers, reads, events, advance, cleanup: initOfflineSync() };
}

test("startup and repeated foreground events use one flush, then one batched hydration", async () => {
  let release;
  const suspended = new Promise((resolve) => { release = () => resolve([]); });
  const f = syncFixture({ flush: () => suspended });
  f.document.dispatchEvent(new Event("visibilitychange"));
  f.window.dispatchEvent(new Event("online"));
  assert.equal(f.timers.size, 1);
  const cycle = f.advance();
  await new Promise(setImmediate);
  f.document.dispatchEvent(new Event("visibilitychange"));
  assert.deepEqual(f.reads, ["outbox"]);
  release();
  await cycle;
  assert.deepEqual(f.reads, ["outbox", "year", "profile:example-user", "daily:example-user:2026-09-01", "daily:example-user:month:2026-09"]);
  assert.equal(f.timers.size, 0);
  f.cleanup();
});

test("a reconnect while busy keeps exactly one follow-up; cleanup cancels it", async () => {
  let release;
  const f = syncFixture({ flush: () => new Promise((resolve) => { release = () => resolve([]); }) });
  const cycle = f.advance();
  await new Promise(setImmediate);
  f.window.dispatchEvent(new Event("online"));
  f.window.dispatchEvent(new Event("online"));
  release();
  await cycle;
  assert.equal(f.timers.size, 1);
  f.cleanup();
  f.document.dispatchEvent(new Event("visibilitychange"));
  f.window.dispatchEvent(new Event("online"));
  assert.equal(f.timers.size, 0);
});

test("offline startup waits for a reconnect", async () => {
  const f = syncFixture({ online: false });
  f.document.dispatchEvent(new Event("visibilitychange"));
  assert.equal(f.timers.size, 0);
  f.navigator.onLine = true;
  f.window.dispatchEvent(new Event("online"));
  await f.advance();
  assert.equal(f.reads.filter((read) => read === "year").length, 1);
  f.cleanup();
});

const dailyKey = "daily:example-user:2026-09-01";
for (const [op, type, key, optimistic, payload] of [
  ["daily", "upsert_daily", dailyKey, { hours: 4 }, { date: "2026-09-01", user_id: "example-user", hours: 4 }],
  ["profile", "upsert_profile", "profile:example-user", { first_name: "Local" }, { first_name: "Local" }],
  ["delete", "delete_daily", dailyKey, null, { date: "2026-09-01", user_id: "example-user" }],
]) {
  test(`resolved ${op} rejection keeps the outbox and local cache until acknowledgment`, async () => {
    const queue = [{ id: 1, type, payload }];
    const cache = new Map([[key, optimistic]]);
    let fails = true;
    const f = syncFixture({
      queue, initialCache: cache,
      serverWrite: async (kind, value) => {
        assert.equal(kind, op);
        return fails
          ? { data: null, error: { message: "write rejected" } }
          : { data: kind === "daily" ? value : null, error: null };
      },
    });
    await f.advance();
    assert.equal(queue.length, 1, "must not dequeue a rejected write");
    assert.deepEqual(cache.get(key), optimistic, "must not replace the local edit/tombstone");
    assert.ok(!f.reads.includes("year"), "skip hydration while writes remain queued");
    assert.deepEqual(f.events, []);

    fails = false;
    f.window.dispatchEvent(new Event("online"));
    await f.advance();
    assert.equal(queue.length, 0);
    assert.equal(f.events.filter((name) => name === "synced").length, 1);
    f.cleanup();
  });
}

test("daily writes with no acknowledged row stay queued", async () => {
  const queue = [{ id: 4, type: "upsert_daily", payload: {
    date: "2026-09-01", user_id: "example-user", hours: 2,
  } }];
  const f = syncFixture({ queue, serverWrite: async () => ({ data: [], error: null }) });
  await f.advance();
  assert.equal(queue.length, 1);
  assert.deepEqual(f.events, []);
  f.cleanup();
});

test("an edit queued while the server snapshot is in flight wins over hydration", async () => {
  const queue = [];
  const optimistic = { user_id: "example-user", date: "2026-09-01", hours: 8 };
  const cache = new Map();
  const f = syncFixture({
    queue, initialCache: cache,
    beforeHydrationResponse() {
      queue.push({ id: 5, type: "upsert_daily", payload: optimistic });
      cache.set(dailyKey, optimistic);
    },
  });
  await f.advance();
  assert.equal(queue.length, 1);
  assert.equal(cache.get(dailyKey), optimistic);
  assert.deepEqual(f.events, []);
  f.cleanup();
});

test("a batch uses one readwrite transaction and a failed batch does not poison the queue", async () => {
  const committed = [];
  let transactions = 0;
  let pendingWrites = 0;
  const indexedDB = {
    open() {
      const open = { result: {
        transaction(storeName, mode) {
          const conditional = Array.isArray(storeName);
          assert.equal(String(storeName), conditional ? "cache,outbox" : "cache");
          assert.equal(mode, "readwrite");
          transactions++;
          const staged = [];
          let aborted = false;
          const tx = {
            objectStore: (name) => name === "outbox" ? {
              count() {
                const request = { result: pendingWrites };
                queueMicrotask(() => request.onsuccess());
                return request;
              },
            } : { put(value, key) {
              if (typeof value === "function") throw new Error("not cloneable");
              staged.push([key, value]);
            } },
            abort() { aborted = true; },
          };
          setImmediate(() => {
            if (aborted) tx.onabort();
            else { committed.push(...staged); tx.oncomplete(); }
          });
          return tx;
        },
      } };
      queueMicrotask(() => open.onsuccess());
      return open;
    },
  };
  const { cacheSet, cacheSetMany, cacheSetManyIfOutboxEmpty } = loadModule("src/lib/offline/store.ts", {}, { indexedDB });
  await cacheSetMany([["first", 1], ["second", 2]]);
  assert.equal(transactions, 1);
  await assert.rejects(cacheSetMany([["not saved", 3], ["bad", () => {}]]), /not cloneable/);
  await cacheSet("following write", 4);
  pendingWrites = 1;
  assert.equal(await cacheSetManyIfOutboxEmpty([["blocked snapshot", 5]]), false);
  pendingWrites = 0;
  assert.equal(await cacheSetManyIfOutboxEmpty([["snapshot", 6]]), true);
  assert.deepEqual(committed, [["first", 1], ["second", 2], ["following write", 4], ["snapshot", 6]]);
});
