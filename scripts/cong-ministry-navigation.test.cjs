const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const read = file => fs.readFileSync(file, "utf8");

test("Ministry is the dock entry, not a separate BWI destination", () => {
  const chrome = read("src/components/AppChrome.tsx");
  assert.match(chrome, /id: "ministry", label: "Ministry"/);
  assert.match(chrome, /id === "ministry" && \(currentSection === "business"/);
  assert.doesNotMatch(chrome, /label: "BWI"/);
});

test("Ministry reuses current routes and doesn't widen the existing BWI menu permission", () => {
  const app = read("src/components/AppClient.tsx");
  const page = app.slice(app.indexOf("case 'ministry':"), app.indexOf("case 'business':"));
  assert.match(page, /canOpenBusiness=\{userPermissions\.showBusiness\}/);
  assert.match(page, /setCongregationInitialTab\("ministry"\)/);
  assert.match(page, /onSectionChange\("congregation"\)/);
  assert.match(page, /onSectionChange\("business"\)/);
  assert.match(read("src/components/SPAProvider.tsx"), /'congregation','ministry','business','account'/);
});

test("setup screen never uses the old direct congregation insert", () => {
  assert.doesNotMatch(read("src/lib/db/congregations.ts"), /\.insert\(/);
  assert.match(read("src/components/congregation/CongregationSetup.tsx"), /accept_congregation_setup_grant/);
  assert.doesNotMatch(read("src/components/AppClient.tsx"), /setMode\("create"\)/);
});
