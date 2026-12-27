import test from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";
import { resolve, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const bundle = await build({
  entryPoints: [resolve(root, "src/components/reader/markdownTypography.ts")],
  bundle: true,
  format: "esm",
  write: false,
});
const mod = await import(`data:text/javascript;base64,${Buffer.from(bundle.outputFiles[0].text).toString("base64")}`);

test("composeMarkdownFontFamily orders Latin before CJK before fallback and deduplicates", () => {
  const family = mod.composeMarkdownFontFamily("georgia", "noto-serif", "serif");
  const parts = family.split(",").map(s => s.trim());
  const georgiaIdx = parts.findIndex(p => p.replace(/^"|"$/g, "") === "Georgia");
  const notoIdx = parts.findIndex(p => p.replace(/^"|"$/g, "") === "Noto Serif CJK SC");
  const genericIdx = parts.findIndex(p => p === "serif");
  assert.ok(georgiaIdx >= 0 && notoIdx > georgiaIdx && genericIdx > notoIdx, `unexpected order: ${family}`);
  const normalized = parts.map(p => p.replace(/^"|"$/g, "").toLowerCase());
  assert.equal(new Set(normalized).size, normalized.length, `duplicate family in ${family}`);
});

test("composeMarkdownFontFamily sanitizes custom font names and supports fallback-only auto", () => {
  const custom = mod.composeMarkdownFontFamily('Fira Sans; color:red}', "HarmonyOS Sans SC", "sans");
  assert.ok(custom.startsWith('"Fira Sans color:red", "HarmonyOS Sans SC"'), `got: ${custom}`);
  assert.ok(!custom.includes(";"));
  assert.ok(!custom.includes("}"));
  assert.ok(custom.endsWith("sans-serif"));

  const auto = mod.composeMarkdownFontFamily("auto", "auto", "mono");
  assert.ok(auto.endsWith("monospace"));
});

test("markdown width clamps bounds and formats full width at 165", () => {
  assert.equal(mod.resolveMarkdownWidth(undefined), 75);
  assert.equal(mod.resolveMarkdownWidth("20"), 55);
  assert.equal(mod.resolveMarkdownWidth("999"), 165);
  assert.equal(mod.formatMarkdownMaxWidth(75), "min(100%, 75ch)");
  assert.equal(mod.formatMarkdownMaxWidth(120), "min(100%, 120ch)");
  assert.equal(mod.formatMarkdownMaxWidth(165), "100%");
});

test("readMarkdownTypography resolves hyphenated and underscore storage keys", () => {
  const res = mod.readMarkdownTypography({
    "reader.markdown_latin_font": "inter",
    "reader.markdown-cjk-font": "lxgw",
    "reader.markdown_code_font": "jetbrains",
    "reader.markdown_font_fallback": "serif",
    "reader.markdown-width": "110",
  });
  assert.equal(res.latinFont, "inter");
  assert.equal(res.cjkFont, "lxgw");
  assert.equal(res.codeFont, "jetbrains");
  assert.equal(res.fallback, "serif");
  assert.equal(res.width, 110);
  assert.equal(res.maxWidth, "min(100%, 110ch)");
  assert.ok(res.fontFamily.includes('"Inter"'));
  assert.ok(res.fontFamily.includes('"LXGW WenKai"'));
  assert.ok(res.codeFontFamily.startsWith('"JetBrains Mono"'));
  assert.ok(res.codeFontFamily.includes('"LXGW WenKai"'));
  assert.ok(res.codeFontFamily.endsWith("monospace"));
});

test("composeUiFontFamily returns null for auto/auto and composes custom UI stack", () => {
  assert.equal(mod.composeUiFontFamily("auto", "auto"), null);
  const stack = mod.composeUiFontFamily("Inter", "Microsoft YaHei");
  assert.ok(stack.startsWith('"Inter", "Microsoft YaHei"'));
  assert.ok(stack.endsWith("sans-serif"));
});
