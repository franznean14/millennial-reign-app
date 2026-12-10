const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const { test } = require("node:test");
const { runInNewContext } = require("node:vm");
const ts = require("typescript");

const layout = readFileSync(join(__dirname, "../src/app/layout.tsx"), "utf8");
const manifest = JSON.parse(readFileSync(join(__dirname, "../public/manifest.webmanifest"), "utf8"));
const { outputText } = ts.transpileModule(readFileSync(join(__dirname, "../src/lib/theme/app-theme.ts"), "utf8"), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
});

test("production shell emits one unconditional theme hint; manifest does not pin dark", () => {
  assert.equal((layout.match(/name="theme-color"/g) || []).length, 1);
  assert.doesNotMatch(layout, /themeColor:/);
  assert.match(layout, /name="apple-mobile-web-app-status-bar-style" content="black-translucent"/);
  assert.match(layout, /viewportFit: "cover"/);
  assert.equal(manifest.theme_color, undefined);
});

test("the in-app theme changes the root and browser color together in both directions", () => {
  const exports = {};
  const colors = { studyBibleLightPalette: { page: "#f5f4f7" }, studyBibleDarkPalette: { page: "#24231f" } };
  const classes = new Set();
  const meta = { content: colors.studyBibleLightPalette.page };
  const prefs = new Map();
  runInNewContext(outputText, {
    exports, require: () => colors,
    document: {
      documentElement: { classList: { toggle: (key, on) => on ? classes.add(key) : classes.delete(key) } },
      querySelector: (selector) => { assert.equal(selector, 'meta[name="theme-color"]'); return meta; },
    },
    localStorage: { getItem: (key) => prefs.get(key), setItem: (key, value) => prefs.set(key, value) },
  });
  assert.equal(exports.readSavedTheme(), null);
  for (const isDark of [true, false]) {
    exports.applyAppTheme(isDark);
    exports.saveThemeLocally(isDark);
    assert.equal(classes.has("dark"), isDark);
    assert.equal(meta.content, isDark ? colors.studyBibleDarkPalette.page : colors.studyBibleLightPalette.page);
    assert.equal(exports.readSavedTheme(), isDark);
  }
});

test("only an inert, theme-matched safe-area layer is used for the standalone status bar", () => {
  const css = readFileSync(join(__dirname, "../src/app/globals.css"), "utf8");
  assert.match(layout, /className="pwa-status-underlay" aria-hidden="true"/);
  assert.match(css, /\.pwa-status-underlay\s*\{\s*display: none/);
  assert.match(css, /\.pwa-status-underlay\s*\{[^}]*height: env\(safe-area-inset-top, 0px\);[^}]*background-color: var\(--pwa-page-surface\);[^}]*pointer-events: none;/);
  assert.match(css, /body\.map-view-active \.pwa-status-underlay\s*\{\s*display: none/);
  const mapSection = readFileSync(join(__dirname, "../src/components/sections/BusinessSection.tsx"), "utf8");
  assert.match(mapSection, /businessTab === "map"\s*\? "fixed inset-0 z-10"/);
  assert.match(mapSection, /key="establishment-map" className="h-full w-full"/);
});
