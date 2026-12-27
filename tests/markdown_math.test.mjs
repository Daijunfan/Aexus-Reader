import test from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";
import { resolve, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { marked } from "marked";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const bundle = await build({
  entryPoints: [resolve(root, "src/components/reader/markdownMath.ts")],
  bundle: true,
  format: "esm",
  write: false,
});
const { protectMarkdownMath, splitProtectedMathText } = await import(
  `data:text/javascript;base64,${Buffer.from(bundle.outputFiles[0].text).toString("base64")}`
);

test("protects inline and display math with underscores from marked emphasis", () => {
  const md = [
    "非对齐组去除 $\\mathcal{L}_A$。$\\mathcal{L}_B$ 为以 $\\mathrm{pw}=N_{\\mathrm{neg}}/N_{\\mathrm{pos}}$ 加权的二元交叉熵。",
    "记 L2 归一化投影为 $\\hat{z}_i,\\hat{e}_j$，$S_{ij}=\\min(e^\\tau,100),\\hat{z}_i^\\top\\hat{e}_j$。",
    "",
    "$$ \\mathcal{L}_A = -\\frac{1}{2|I|}\\sum\\nolimits_{i\\in I}\\left(\\log\\frac{e^{S_{ii}}}{\\sum_{j\\in D_i}e^{S_{ij}}}\\right).\\tag{2} $$",
  ].join("\n");
  const { text, tokens } = protectMarkdownMath(md);
  assert.equal(tokens.length, 6);
  assert.equal(tokens[0].body, "\\mathcal{L}_A");
  assert.equal(tokens[1].body, "\\mathcal{L}_B");
  assert.equal(tokens[2].body, "\\mathrm{pw}=N_{\\mathrm{neg}}/N_{\\mathrm{pos}}");
  assert.equal(tokens[5].display, true);
  assert.ok(tokens[5].body.includes("\\sum\\nolimits_{i\\in I}"));

  const html = marked.parse(text, { async: false });
  assert.ok(!html.includes("<em>"), `marked must not turn LaTeX underscores into <em>: ${html}`);

  const restored = splitProtectedMathText(html, tokens);
  const mathTokens = restored.filter(p => typeof p !== "string");
  assert.equal(mathTokens.length, 6);
});

test("ignores dollars inside fenced code blocks, inline code, and currency amounts", () => {
  const md = [
    "Price is $10 and $20, escaped \\$x\\$, inline `$a_b$`.",
    "```python",
    "x = '$a_b$ and $$c_d$$'",
    "```",
    "Real formula: $x_1 + x_2$.",
  ].join("\n");
  const { tokens } = protectMarkdownMath(md);
  assert.equal(tokens.length, 1);
  assert.equal(tokens[0].body, "x_1 + x_2");
});
