import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import test from "node:test";
import { buildSync } from "esbuild";

const root = dirname(import.meta.dirname);
const mapDir = join(root, "src/components/mindmap");

function loadTextWrap() {
  const { outputFiles } = buildSync({
    entryPoints: [join(mapDir, "GraphSurfaceTextWrap.ts")],
    platform: "node",
    format: "cjs",
    packages: "external",
    bundle: true,
    write: false,
  });
  const mod = { exports: {} };
  new Function("require", "module", outputFiles[0].text)(createRequire(import.meta.url), mod);
  return mod.exports;
}

const { wrapCanvasText } = loadTextWrap();
const monoMeasure = text => Array.from(text).reduce((sum, ch) => sum + (/[\u4e00-\u9fff]/.test(ch) ? 14 : 8), 0);

test("R1-13: wraps English titles at word boundaries without mid-word splitting", () => {
  const lines = wrapCanvasText(monoMeasure, "Distributed Storage Load Readiness", 160, 6);
  assert.deepEqual(lines, ["Distributed Storage", "Load Readiness"]);
  const narrower = wrapCanvasText(monoMeasure, "Distributed Storage Load Readiness", 120, 6);
  assert.deepEqual(narrower, ["Distributed", "Storage Load", "Readiness"]);
  for (const line of [...lines, ...narrower]) {
    assert.equal(line.endsWith(" "), false, "trailing spaces must be trimmed");
  }
});

test("R1-13: breaks single oversized token mid-word only when token exceeds maxWidth, and wraps CJK per character", () => {
  const oversized = wrapCanvasText(monoMeasure, "Hi Supercalifragilistic", 80, 6);
  assert.equal(oversized[0], "Hi");
  assert.equal(oversized[1], "Supercalif");
  assert.equal(oversized[2], "ragilistic");

  const mixed = wrapCanvasText(monoMeasure, "深度学习 Distributed 系统", 96, 6);
  assert.deepEqual(mixed, ["深度学习", "Distributed", "系统"]);
});

test("R1-13: inline textarea editor CSS enforces word-boundary wrapping", () => {
  const css = readFileSync(join(mapDir, "GraphSurface.css"), "utf8");
  assert.match(css, /\.gs-editor\s*\{[^}]*overflow-wrap:\s*break-word;[^}]*word-break:\s*normal;/);
});
