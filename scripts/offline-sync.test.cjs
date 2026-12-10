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
  userId = "example-user", congregationId = "cong-1", verifiedUserId = userId,
} = {}) {
  const window = new EventTarget();
  const document = new EventTarget();
  document.visibilityState = "visible";
  const navigator = { onLine: online };
  const timers = new Map();
  const reads = [];
  const tokens = [];
  let activeUserId = userId;
  const editsForCongregation = new Set(["upsert_profile", "add_bible_study_with_visit", "delete_bible_study_with_visit"]);
  const pending = (row, scope) => row.ownerId === scope.userId && (!editsForCongregation.has(row.type) || scope.congregationId === undefined || row.congregationId === scope.congregationId);
  const events = [];
  window.addEventListener("offline-sync-flushed", () => events.push("synced"));
  window.addEventListener("daily-record-updated", () => events.push("daily-updated"));
  let nextTimer = 0;
  const supabase = {
    auth: {
      getSession: async () => ({ data: { session: activeUserId ? { user: { id: activeUserId }, access_token: `token-for-${activeUserId}` } : null } }),
      getUser: async () => ({ data: { user: { id: verifiedUserId } } }),
    },
    rpc: async (name, payload) => {
      if (name !== "get_my_profile") return serverWrite(name, payload);
      return { data: { id: userId, congregation_id: congregationId, time_zone: "UTC" } };
    },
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
          return { data: [{ user_id: userId, date: "2026-09-01", hours: 1 }] };
        },
      };
      return query;
    },
  };
  const { initOfflineSync } = loadModule("src/lib/offline/sync.ts", {
    "./store": {
      isCongregationScopedEdit: (type) => editsForCongregation.has(type),
      outboxReadOwned: async (scope) => { reads.push("outbox"); return (await flush()).filter((row) => pending(row, scope)); },
      outboxRemove: async (id) => queue.splice(queue.findIndex((entry) => entry.id === id), 1),
      cacheGet: async (key) => initialCache.get(key) ?? null,
      cacheSet: async (key, value) => initialCache.set(key, value),
      cacheSetMany: async (entries) => reads.push(...entries.map(([key]) => key)),
      cacheSetManyIfOutboxEmpty: async (entries, scope) => {
        if (queue.some((row) => pending(row, scope))) return false;
        for (const [key, value] of entries) {
          reads.push(key);
          initialCache.set(key, value);
        }
        return true;
      },
    },
    "./identity": { OFFLINE_IDENTITY_READY: "cong-offline-identity-ready", offlineIdentity: () => activeUserId ? { userId: activeUserId, congregationId } : null },
    "@supabase/supabase-js": { createClient: (_url, _key, options) => { tokens.push(options.accessToken()); return supabase; } },
    "@/lib/supabase/client": { createSupabaseBrowserClient: () => supabase },
    "@/lib/db/dailyRecords": { normalizeDailyHours: (value) => value },
  }, {
    window, document, navigator, location: { origin: "http://localhost" }, process: { env: {} },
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
  return { window, document, navigator, timers, reads, events, tokens, advance, setActiveUser: (value) => { activeUserId = value; }, cleanup: initOfflineSync() };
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
    const queue = [{ id: 1, type, payload, ownerId: "example-user", congregationId: "cong-1" }];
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
  const queue = [{ id: 4, type: "upsert_daily", ownerId: "example-user", payload: {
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
      queue.push({ id: 5, type: "upsert_daily", ownerId: "example-user", payload: optimistic });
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
  let pendingWrites = [];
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
              getAll() {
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
  const identity = loadModule("src/lib/offline/identity.ts", {});
  const scope = { userId: "alice", congregationId: "cong" };
  identity.bindOfflineIdentity(scope.userId);
  identity.confirmOfflineMembership(scope.userId, scope.congregationId);
  const { cacheSet, cacheSetMany, cacheSetManyIfOutboxEmpty } = loadModule("src/lib/offline/store.ts", { "./identity": identity }, { indexedDB });
  await cacheSetMany([["first", 1], ["second", 2]]);
  assert.equal(transactions, 1);
  await assert.rejects(cacheSetMany([["not saved", 3], ["bad", () => {}]]), /not cloneable/);
  await cacheSet("following write", 4);
  pendingWrites = [{ ownerId: "alice", type: "upsert_daily" }];
  assert.equal(await cacheSetManyIfOutboxEmpty([["blocked snapshot", 5]], scope), false);
  pendingWrites = [{ ownerId: "bob", type: "upsert_daily" }, { type: "upsert_profile" }, { ownerId: "alice", type: "upsert_profile", congregationId: "old-cong" }];
  assert.equal(await cacheSetManyIfOutboxEmpty([["snapshot", 6]], scope), true);
  assert.deepEqual(committed, [["first", 1], ["second", 2], ["following write", 4], ["snapshot", 6]].map(([key, value]) => [`v2:shared:alice:cong:${key}`, value]));
});


test("second account only flushes its own edits; other-account and legacy rows stay stored", async () => {
  const queue = [
    { id: 1, type: "upsert_profile", ownerId: "original", congregationId: "cong-1", payload: { first_name: "original edit" } },
    { id: 2, type: "upsert_profile", payload: { first_name: "legacy edit" } },
    { id: 3, type: "upsert_profile", ownerId: "next", congregationId: "cong-1", payload: { first_name: "next edit", id: "wrong-id" } },
  ];
  const writes = [];
  const next = syncFixture({ userId: "next", queue, serverWrite: async (_kind, value) => { writes.push(value); return {}; } });
  await next.advance();
  assert.equal(writes.length, 1);
  assert.equal(writes[0].id, "next");
  assert.equal(writes[0].first_name, "next edit");
  assert.deepEqual(await Promise.all(next.tokens), ["token-for-next"]);
  assert.deepEqual(queue.map((row) => row.id), [1, 2]);
  assert.ok(next.reads.includes("year"), "legacy and another user's edits cannot block hydration");
  next.cleanup();

  const original = syncFixture({ userId: "original", queue, serverWrite: async (_kind, value) => { writes.push(value); return {}; } });
  await original.advance();
  assert.equal(writes[1].id, "original");
  assert.equal(writes[1].first_name, "original edit");
  assert.deepEqual(queue.map((row) => row.id), [2]);
  original.cleanup();
});

test("same account's parked edits from a different congregation do not replay or block hydration", async () => {
  const queue = [
    { id: 1, type: "add_bible_study_with_visit", ownerId: "example-user", congregationId: "former-congregation", payload: {} },
    { id: 2, type: "delete_bible_study_with_visit", ownerId: "example-user", congregationId: "former-congregation", payload: {} },
  ];
  let sent = 0;
  const f = syncFixture({ queue, serverWrite: async () => { sent += 1; return {}; } });
  await f.advance();
  assert.equal(sent, 0);
  assert.equal(queue.length, 2);
  assert.ok(f.reads.includes("year"));
  f.cleanup();
});

test("verified user must match the session; account change mid-flush cannot relabel a write", async () => {
  const queue = [{ id: 1, type: "upsert_profile", ownerId: "example-user", congregationId: "cong-1", payload: {} }];
  const denied = syncFixture({ queue, verifiedUserId: "other" });
  await denied.advance();
  assert.deepEqual(denied.reads, []);
  assert.deepEqual(denied.tokens, []);
  denied.cleanup();

  let writes = 0;
  const mid = syncFixture({
    queue,
    flush: async () => { mid.setActiveUser("other"); return queue; },
    serverWrite: async () => { writes += 1; return {}; },
  });
  await mid.advance();
  assert.equal(writes, 0);
  assert.equal(queue.length, 1);
  assert.deepEqual(await Promise.all(mid.tokens), ["token-for-example-user"]);
  mid.cleanup();
});

test("private cache namespace binds to one user and live congregation per document", () => {
  const identity = loadModule("src/lib/offline/identity.ts", {});
  assert.equal(identity.scopedOfflineCacheKey("theme:dark"), "theme:dark");
  assert.equal(identity.scopedOfflineCacheKey("contacts:list:v3"), null);
  assert.equal(identity.bindOfflineIdentity("alice"), true);
  assert.equal(identity.scopedOfflineCacheKey("profile:alice"), "v2:user:alice:profile:alice");
  assert.equal(identity.scopedOfflineCacheKey("contacts:list:v3"), null);
  assert.equal(identity.confirmOfflineMembership("alice", "cong-a"), true);
  assert.equal(identity.scopedOfflineCacheKey("contacts:list:v3"), "v2:shared:alice:cong-a:contacts:list:v3");
  assert.equal(identity.bindOfflineIdentity("bob"), false);
  assert.equal(identity.scopedOfflineCacheKey("contacts:list:v3"), null);
  assert.equal(identity.bindOfflineIdentity("alice"), false);

  const bob = loadModule("src/lib/offline/identity.ts", {});
  bob.bindOfflineIdentity("bob");
  bob.confirmOfflineMembership("bob", "cong-a");
  assert.equal(bob.scopedOfflineCacheKey("contacts:list:v3"), "v2:shared:bob:cong-a:contacts:list:v3");
  assert.equal(bob.confirmOfflineMembership("bob", "cong-b"), false);
  assert.equal(bob.scopedOfflineCacheKey("contacts:list:v3"), null);

  const logout = loadModule("src/lib/offline/identity.ts", {});
  logout.bindOfflineIdentity("alice");
  logout.lockOfflineIdentity();
  assert.equal(logout.scopedOfflineCacheKey("profile:alice"), null);
  assert.equal(logout.confirmOfflineMembership("alice", null), false);
});


test("a delayed authentication binding re-arms sync without requiring an offline cycle", async () => {
  const f = syncFixture();
  f.setActiveUser(null);
  await f.advance();
  assert.deepEqual(f.reads, []);
  f.setActiveUser("example-user");
  f.window.dispatchEvent(new Event("cong-offline-identity-ready"));
  await f.advance();
  assert.ok(f.reads.includes("year"));
  f.cleanup();
});

test("private form drafts ignore the legacy key and cannot cross accounts on a shared device", () => {
  const shared = new Map([["business:draft", "unowned old content"]]);
  const window = {
    localStorage: {
      getItem: (key) => shared.get(key) ?? null,
      setItem: (key, value) => shared.set(key, value),
      removeItem: (key) => shared.delete(key),
    },
    dispatchEvent() {},
  };
  const a = loadModule("src/lib/offline/identity.ts", {}, { window, Event });
  a.bindOfflineIdentity("alice");
  a.confirmOfflineMembership("alice", "same-congregation");
  assert.equal(a.privateLocalStorage.getItem("business:draft"), null);
  a.privateLocalStorage.setItem("business:draft", "Alice-only draft");
  a.lockOfflineIdentity();
  assert.equal(a.privateLocalStorage.getItem("business:draft"), null);
  const b = loadModule("src/lib/offline/identity.ts", {}, { window, Event });
  b.bindOfflineIdentity("bob");
  b.confirmOfflineMembership("bob", "same-congregation");
  assert.equal(b.privateLocalStorage.getItem("business:draft"), null);
  assert.equal(shared.get("business:draft"), "unowned old content");
  assert.equal(shared.get("v2:shared:alice:same-congregation:business:draft"), "Alice-only draft");
});

test("the service worker can cache public build assets but never authenticated GETs", async () => {
  const callbacks = new Map();
  const saved = new Map([["/offline.html", new Response("public offline screen")]]);
  const puts = [];
  const deleted = [];
  let network = async () => new Response("asset", { headers: { "cache-control": "public, max-age=31536000, immutable" } });
  const cache = {
    match: async (request) => saved.get(typeof request === "string" ? request : request.url),
    put: async (request, value) => { puts.push(request.url); saved.set(request.url, value); },
  };
  runInNewContext(readFileSync(join(__dirname, "..", "public/sw.js"), "utf8"), {
    self: {
      location: { origin: "https://fixture.invalid" },
      clients: { claim() {} },
      addEventListener: (name, listener) => callbacks.set(name, listener),
    },
    caches: {
      open: async () => cache,
      keys: async () => ["different-app", "mr-app-v3", "mr-app-assets-v4"],
      delete: async (key) => deleted.push(key),
    },
    Request, Response, URL, fetch: (...args) => network(...args),
  });
  const target = (req) => {
    let promise;
    callbacks.get("fetch")({ request: req, respondWith: (response) => { promise = response; } });
    return promise;
  };
  assert.equal(target(new Request("https://fixture.invalid/api/private")), undefined);
  assert.equal(target(new Request("https://fixture.invalid/business?_rsc=abc")), undefined);
  assert.equal(target(new Request("https://fixture.invalid/_next/static/chunks/app.js?privateKey=test")), undefined);
  assert.equal(target(new Request("https://fixture.invalid/_next/static/chunks/%2e%2e/%2e%2e/api/private.js")), undefined);
  assert.equal(target(new Request("https://fixture.invalid/_next/static/chunks/authorized.js", { headers: { authorization: "Bearer test-only" } })), undefined);
  const publicAsset = new Request("https://fixture.invalid/_next/static/chunks/app.js");
  network = async (request) => {
    assert.equal(request.credentials, "omit");
    return new Response("asset", { headers: { "cache-control": "public, immutable" } });
  };
  assert.equal(await (await target(publicAsset)).text(), "asset");
  assert.deepEqual(puts, [publicAsset.url]);

  network = async () => new Response("uncacheable", { headers: { "cache-control": "private, no-store" } });
  await target(new Request("https://fixture.invalid/_next/static/chunks/no-store.js"));
  assert.equal(puts.length, 1);
  network = async () => { throw new Error("offline"); };
  const navigation = { method: "GET", url: "https://fixture.invalid/business", mode: "navigate" };
  assert.equal(await (await target(navigation)).text(), "public offline screen");
  assert.equal(puts.length, 1);
  let activated;
  callbacks.get("activate")({ waitUntil: (p) => { activated = p; } });
  await activated;
  assert.deepEqual(deleted, ["mr-app-v3"]);
});

test("warm signed-in app does not cache its navigation; cold launch takes the credential-free shell", async () => {
  const callbacks = new Map();
  const stored = new Map();
  const requests = [];
  const origin = "https://fixture.invalid";
  const shell = '<!doctype html><script src="/_next/static/chunks/home.js"></script><img src="/api/private">';
  let publicShellAllowed = true;
  let online = true;
  const urlKey = (request) => typeof request === "string" ? new URL(request, origin).href : request.url;
  const network = async (request) => {
    if (!online) throw new Error("offline");
    const url = new URL(request.url);
    requests.push([url.pathname, request.credentials]);
    if (url.pathname === "/cong-offline-shell") {
      assert.equal(request.headers.get("x-cong-offline-request"), "shell-v1");
      const headers = { "x-cong-public-offline-shell": "1", "content-type": "text/html", "cache-control": publicShellAllowed ? "public" : "private" };
      return new Response(shell, { headers });
    }
    if (url.pathname === "/offline.html") return new Response("fallback");
    if (url.pathname === "/_next/static/chunks/home.js") return new Response("public bootstrap");
    return new Response("authenticated response for A");
  };
  const cache = {
    match: async (request) => stored.get(urlKey(request))?.clone(),
    add: async (request) => stored.set(urlKey(request), await network(request)),
    put: async (request, obj) => stored.set(urlKey(request), obj),
  };
  runInNewContext(readFileSync(join(__dirname, "..", "public/sw.js"), "utf8"), {
    self: { location: { origin }, skipWaiting() {}, addEventListener: (name, listener) => callbacks.set(name, listener) },
    caches: { open: async () => cache }, Request, Response, URL, fetch: network,
  });
  const target = (req) => {
    let promise;
    callbacks.get("fetch")({ request: req, respondWith: (response) => { promise = response; } });
    return promise;
  };
  const install = () => {
    let installed;
    callbacks.get("install")({ waitUntil: (p) => { installed = p; } });
    return installed;
  };
  const userNav = { method: "GET", url: origin + "/", mode: "navigate", credentials: "include" };
  assert.equal(await (await target(userNav)).text(), "authenticated response for A");
  assert.equal(stored.has(origin + "/"), false);

  await install();
  assert.deepEqual(requests.slice(1), [
    ["/offline.html", "omit"], ["/cong-offline-shell", "omit"], ["/_next/static/chunks/home.js", "omit"],
  ]);
  online = false;
  assert.equal(await (await target(userNav)).text(), shell);
  assert.equal(await (await target(new Request(origin + "/_next/static/chunks/home.js"))).text(), "public bootstrap");
  assert.equal(await (await target({ ...userNav, url: origin + "/business" })).text(), shell);
  assert.equal(await (await target({ ...userNav, url: origin + "/login" })).text(), "fallback");
  assert.equal(target(new Request(origin + "/api/private")), undefined);

  online = true;
  publicShellAllowed = false;
  stored.clear();
  await install();
  assert.equal(stored.has(origin + "/cong-offline-shell"), false);
});
