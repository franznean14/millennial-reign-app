import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { runInNewContext } from "node:vm";
import ts from "typescript";

const source = readFileSync(new URL("../src/lib/app/elder-permission-refresh.ts", import.meta.url), "utf8");
const { outputText } = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
});
const exports = {};
runInNewContext(outputText, { exports });
const { refreshElderPermission } = exports;

const userId = "fixture-user";
const privileges = ["Elder"];

test("a successful boot RPC, including a server denial, is not repeated", async () => {
  for (const data of [true, false]) {
    let calls = 0;
    const read = async () => {
      calls++;
      return { data, error: null };
    };
    const boot = await read();
    assert.equal(await refreshElderPermission(userId, privileges, { userId, privileges, error: boot.error }, read), undefined);
    assert.equal(calls, 1);
  }
});

test("a failed boot RPC retries once and uses the fresh server result", async () => {
  let calls = 0;
  const read = async () => ++calls === 1
    ? { data: null, error: new Error("simulated first-request failure") }
    : { data: true, error: null };
  const boot = await read();
  assert.equal(await refreshElderPermission(userId, privileges, { userId, privileges, error: boot.error }, read), true);
  assert.equal(calls, 2);
});

test("a different account or changed privileges cannot reuse the successful boot result", async () => {
  const boot = { userId, privileges, error: null };
  let calls = 0;
  const read = async () => {
    calls++;
    return { data: false };
  };
  assert.equal(await refreshElderPermission(userId, [], boot, read), false);
  assert.equal(await refreshElderPermission("other-user", privileges, boot, read), false);
  assert.equal(await refreshElderPermission(userId, privileges, null, read), false);
  assert.equal(calls, 3);
});

test("losing the hydrated user clears both flags without requesting permissions", () => {
  // Run the actual AppClient effect with fixture state. The normal sign-out flow
  // reloads the app, so it doesn't reliably exercise this defensive state change.
  const appSource = readFileSync(new URL("../src/components/AppClient.tsx", import.meta.url), "utf8");
  const app = ts.createSourceFile("AppClient.tsx", appSource, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  let effect;
  function findEffect(node) {
    if (ts.isCallExpression(node) && node.expression.getText(app) === "useEffect"
      && node.arguments[0]?.getText(app).includes("refreshElderPermission(")) {
      effect = node.arguments[0];
    }
    ts.forEachChild(node, findEffect);
  }
  findEffect(app);
  assert.ok(effect, "AppClient elder refresh effect exists");
  const { outputText: runEffect } = ts.transpileModule(`(${effect.getText(app)})();`, {
    compilerOptions: { target: ts.ScriptTarget.ES2020 },
  });

  const fixture = { id: userId, __isElderServer: true };
  let active = true;
  let profile = fixture;
  let requests = 0;
  const scope = {
    sessionHydrated: false,
    userId: null,
    bootElderCheck: { current: { userId, privileges, error: null } },
    setIsElderByServer: (value) => { active = value; },
    setProfile: (update) => { profile = update(profile); },
    refreshElderPermission: () => { requests++; },
  };
  runInNewContext(runEffect, scope);
  assert.equal(active, true, "boot still owns capability while hydrating");
  assert.equal(profile, fixture);
  assert.equal(scope.bootElderCheck.current.userId, userId);

  runInNewContext(runEffect, { ...scope, sessionHydrated: true });
  assert.equal(active, false);
  assert.equal(profile.__isElderServer, false);
  assert.equal(profile.id, userId);
  assert.equal(scope.bootElderCheck.current, null);
  assert.equal(requests, 0);
});
