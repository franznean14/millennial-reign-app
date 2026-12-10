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
