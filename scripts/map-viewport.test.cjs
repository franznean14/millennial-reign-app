const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const { test } = require("node:test");
const { runInNewContext } = require("node:vm");
const ts = require("typescript");

const exportsForTest = {};
const source = readFileSync(join(__dirname, "../src/lib/map/establishment-viewport.ts"), "utf8");
const { outputText } = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
});
runInNewContext(outputText, { exports: exportsForTest });
const { hasMapPosition, isMapViewport, boundsForPositions, cartoTileUrl } = exportsForTest;

test("an invalid stored position is skipped without losing valid pins", () => {
  const valid = { lat: 10.705, lng: 122.568 };
  const points = [
    valid, { lat: 300, lng: 789 }, { lat: Infinity, lng: 1 }, { lat: 12, lng: null },
    { lat: 86, lng: 120 }, { lat: 10, lng: -181 }, { lat: NaN, lng: 20 },
  ];
  assert.deepEqual(points.filter(hasMapPosition), [valid]);
  assert.equal(hasMapPosition({ lat: 0, lng: 0 }), true);
  const [[west, south], [east, north]] = boundsForPositions(points.filter(hasMapPosition));
  assert.ok(west < valid.lng && east > valid.lng && south < valid.lat && north > valid.lat);
  assert.equal(boundsForPositions([]), null);
});

test("restored camera must have usable coordinates and zoom", () => {
  assert.equal(isMapViewport(undefined), false);
  assert.equal(isMapViewport({ center: [300, 789], zoom: 15 }), false);
  assert.equal(isMapViewport({ center: [10, 120], zoom: Infinity }), false);
  assert.equal(isMapViewport({ center: [0, 0], zoom: 0 }), true);
});

test("both tile styles use one origin and only standard tile placeholders", () => {
  assert.equal(cartoTileUrl(true), "https://basemaps.cartocdn.com/dark_all/{z}/{x}/{y}.png");
  assert.equal(cartoTileUrl(false), "https://basemaps.cartocdn.com/light_all/{z}/{x}/{y}.png");
});
