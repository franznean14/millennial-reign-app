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
  assert.doesNotMatch(layout, /themeColor:|name="apple-mobile-web-app-status-bar-style"/);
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

test("the standalone theme switches between distinct status-bar sample surfaces", () => {
  const css = readFileSync(join(__dirname, "../src/app/globals.css"), "utf8");
  for (const theme of ["light", "dark"]) {
    assert.match(layout, new RegExp(`className="pwa-top-surface pwa-top-surface-${theme}" aria-hidden="true"`));
  }
  assert.match(css, /\.pwa-top-surface\s*\{\s*display: none/);
  assert.match(css, /:root:not\(\.dark\) \.pwa-top-surface-light\s*\{\s*display: block;\s*background-color: var\(--app-page-light\)/);
  assert.match(css, /:root\.dark \.pwa-top-surface-dark\s*\{\s*display: block;\s*background-color: var\(--app-page-dark\)/);
});
