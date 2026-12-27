import assert from "node:assert/strict";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import test from "node:test";
import { buildSync } from "esbuild";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";

const root = dirname(import.meta.dirname);
const mapDir = join(root, "src/components/mindmap");

function loadProjection() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `
        export * from './mindMapWordCount';
        export * from './useMapWorkspaceProjection';
        export * from './workbookEditing';
      `,
      resolveDir: mapDir,
      loader: "tsx",
    },
    platform: "node",
    format: "cjs",
    packages: "external",
    jsx: "automatic",
    bundle: true,
    write: false,
  });
  const mod = { exports: {} };
  new Function("require", "module", outputFiles[0].text)(createRequire(import.meta.url), mod);
  return mod.exports;
}

const { countMindMapWords, useMapWorkspaceProjection, newSheet, newTopic } = loadProjection();

test("R1-30: counts CJK characters individually and Latin/numeric tokens by whitespace", () => {
  assert.equal(countMindMapWords(""), 0);
  assert.equal(countMindMapWords("   "), 0);
  assert.equal(countMindMapWords("深度学习架构设计"), 8);
  assert.equal(countMindMapWords("Distributed Storage Load Readiness"), 4);
  assert.equal(countMindMapWords("Deep 深度学习 2026"), 6);
  assert.equal(countMindMapWords("你好，世界！"), 4);
  assert.equal(countMindMapWords("Hello, world!"), 2);
});

test("R1-30: useMapWorkspaceProjection aggregates title and note wordCount accurately", () => {
  const sheet = newSheet("深度学习");
  sheet.root.notes = "Core 架构";
  const child = newTopic("Readiness 准备");
  sheet.root.children.push(child);

  let result;
  function Harness() {
    result = useMapWorkspaceProjection({
      sheet,
      springExpanded: null,
      selectedIds: [sheet.root.id],
      search: false,
      query: "",
      focusBranch: null,
      filterIds: null,
    });
    return null;
  }
  renderToStaticMarkup(React.createElement(Harness));
  // root title: 4 ("深度学习"), root notes: 3 ("Core" + "架" + "构"), child title: 3 ("Readiness" + "准" + "备")
  assert.equal(result.wordCount, 10);
});
