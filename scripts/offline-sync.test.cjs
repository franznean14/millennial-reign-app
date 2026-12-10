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

function syncFixture({ flush = async () => [], online = true } = {}) {
  const window = new EventTarget();
  const document = new EventTarget();
  document.visibilityState = "visible";
  const navigator = { onLine: online };
  const timers = new Map();
  const reads = [];
  let nextTimer = 0;
  const supabase = {
    auth: {
      getSession: async () => ({}),
      getUser: async () => ({ data: { user: { id: "example-user" } } }),
    },
    rpc: async () => ({ data: { time_zone: "UTC" } }),
    from() {
      const query = {
        select: () => query, eq: () => query, gte: () => query, lt: () => query,
        order: async () => {
          reads.push("year");
          return { data: [{ user_id: "example-user", date: "2026-09-01", hours: 1 }] };
        },
      };
      return query;
    },
  };
  const { initOfflineSync } = loadModule("src/lib/offline/sync.ts", {
    "./store": {
      outboxReadAll: async () => { reads.push("outbox"); return flush(); },
      cacheSet: async () => {},
      cacheSetMany: async (entries) => reads.push(...entries.map(([key]) => key)),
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
  return { window, document, navigator, timers, reads, advance, cleanup: initOfflineSync() };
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
  assert.deepEqual(f.reads, ["outbox", "year", "daily:example-user:2026-09-01", "daily:example-user:month:2026-09"]);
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

test("a batch uses one readwrite transaction and a failed batch does not poison the queue", async () => {
  const committed = [];
  let transactions = 0;
  const indexedDB = {
    open() {
      const open = { result: {
        transaction(storeName, mode) {
          assert.equal(storeName, "cache");
          assert.equal(mode, "readwrite");
          transactions++;
          const staged = [];
          let aborted = false;
          const tx = {
            objectStore: () => ({ put(value, key) {
              if (typeof value === "function") throw new Error("not cloneable");
              staged.push([key, value]);
            } }),
            abort() { aborted = true; },
          };
          queueMicrotask(() => {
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
  const { cacheSet, cacheSetMany } = loadModule("src/lib/offline/store.ts", {}, { indexedDB });
  await cacheSetMany([["first", 1], ["second", 2]]);
  assert.equal(transactions, 1);
  await assert.rejects(cacheSetMany([["not saved", 3], ["bad", () => {}]]), /not cloneable/);
  await cacheSet("following write", 4);
  assert.deepEqual(committed, [["first", 1], ["second", 2], ["following write", 4]]);
});
