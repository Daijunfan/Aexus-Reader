import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);
const mapDir = join(root, "src/components/mindmap");

function loadPureModules() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `
        export * from './mindmapMergeCards';
        export * from './titleLinkIndex';
        export * from './workbookEditing';
        export { detailKey } from '../study/StudyCardModel';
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

const {
  canMergeTopics,
  mergeSelectedTopicsInSheet,
  buildTitleLinkIndex,
  findTitleBacklinks,
  extractTitleAliases,
  newSheet,
  newTopic,
  entries,
  detailKey,
} = loadPureModules();

test("v22 merge: canMergeTopics validates distinct topics and non-root absorption", () => {
  const sheet = newSheet("Root");
  const a = newTopic("A");
  const b = newTopic("B");
  sheet.root.children.push(a, b);

  assert.equal(canMergeTopics(sheet, []), false);
  assert.equal(canMergeTopics(sheet, [a.id]), false);
  assert.equal(canMergeTopics(sheet, [a.id, a.id]), false);
  assert.equal(canMergeTopics(sheet, [sheet.root.id, "missing"]), false);
  assert.equal(canMergeTopics(sheet, [a.id, b.id]), true);
  assert.equal(canMergeTopics(sheet, [a.id, sheet.root.id]), true);
});

test("v22 merge: merges notes, labels, study comments/sources/imagePath, reparents children, and stays pure", () => {
  const sheet = newSheet("Study Root");
  const primary = newTopic("Primary Card");
  primary.notes = "Shared paragraph\n\nPrimary detail";
  primary.labels = ["fsrs", "core"];
  primary.extras = {
    "aexus.margin.excerptIDs": ["ex-1"],
    [detailKey]: {
      bodyText: "Shared paragraph\n\nPrimary detail",
      comments: [{ id: "c-1", kind: "plainText", content: "First comment", drawingStrokes: [], createdAt: 1 }],
      tags: ["fsrs", "core"],
    },
  };

  const secondary = newTopic("Secondary Card");
  secondary.notes = "Shared paragraph\n\nSecondary detail";
  secondary.labels = ["core", "memory"];
  secondary.extras = {
    "aexus.margin.excerptIDs": ["ex-2"],
    [detailKey]: {
      bodyText: "Shared paragraph\n\nSecondary detail",
      comments: [
        { id: "c-1", kind: "plainText", content: "First comment", drawingStrokes: [], createdAt: 1 },
        { id: "c-2", kind: "markdown", content: "Second comment", drawingStrokes: [], createdAt: 2 },
      ],
      imagePath: "/assets/diagram.png",
      tags: ["core", "memory"],
    },
  };
  const grandchild = newTopic("Surviving Child");
  secondary.children.push(grandchild);
  sheet.root.children.push(primary, secondary);

  const result = mergeSelectedTopicsInSheet(sheet, [primary.id, secondary.id]);
  assert.ok(result);
  assert.equal(result.primaryId, primary.id);
  assert.equal(result.mergedCount, 1);

  // Original sheet must not be mutated.
  assert.equal(sheet.root.children.length, 2);
  assert.equal(primary.children.length, 0);

  const merged = entries(result.sheet).find(r => r.topic.id === primary.id)?.topic;
  assert.ok(merged);
  assert.equal(entries(result.sheet).some(r => r.topic.id === secondary.id), false);
  assert.equal(merged.notes, "Shared paragraph\n\nPrimary detail\n\nSecondary detail");
  assert.deepEqual(merged.labels, ["fsrs", "core", "memory"]);
  assert.deepEqual(merged.children.map(c => c.id), [grandchild.id]);

  const detail = merged.extras[detailKey];
  assert.equal(detail.bodyText, "Shared paragraph\n\nPrimary detail\n\nSecondary detail");
  assert.deepEqual(detail.comments.map(c => c.id), ["c-1", "c-2"]);
  assert.equal(detail.imagePath, "/assets/diagram.png");
  assert.deepEqual(merged.extras["aexus.margin.excerptIDs"], ["ex-1", "ex-2"]);
  assert.equal(merged.extras.aexusMergedTopics.length, 1);
  assert.equal(merged.extras.aexusMergedTopics[0].id, secondary.id);
});

test("v22 merge: root is never deleted and ancestor-in-selection avoids cycles", () => {
  const sheet = newSheet("Root");
  const parent = newTopic("Parent");
  const child = newTopic("Child");
  const sibling = newTopic("Sibling");
  parent.children.push(child, sibling);
  sheet.root.children.push(parent);

  // Root selected second -> root becomes primaryId
  const rootMerge = mergeSelectedTopicsInSheet(sheet, [parent.id, sheet.root.id]);
  assert.ok(rootMerge);
  assert.equal(rootMerge.primaryId, sheet.root.id);
  assert.equal(rootMerge.sheet.root.id, sheet.root.id);
  assert.deepEqual(rootMerge.sheet.root.children.map(c => c.id), [child.id, sibling.id]);

  // Child selected first, parent selected second -> child promoted cleanly, sibling reparented
  const nestedMerge = mergeSelectedTopicsInSheet(sheet, [child.id, parent.id]);
  assert.ok(nestedMerge);
  assert.equal(nestedMerge.primaryId, child.id);
  assert.deepEqual(nestedMerge.sheet.root.children.map(c => c.id), [child.id]);
  const keptChild = nestedMerge.sheet.root.children[0];
  assert.deepEqual(keptChild.children.map(c => c.id), [sibling.id]);
});

test("v22 titleLinkIndex: splits aliases, filters short terms, and finds cross-sheet longest-match backlinks", () => {
  assert.deepEqual(extractTitleAliases("FSRS; 自由间隔重复；AI；的；v5; 记忆曲线"), ["FSRS", "自由间隔重复", "记忆曲线"]);

  const sheet1 = newSheet("FSRS Root");
  const concept = newTopic("FSRS; 自由间隔重复");
  const shortTopic = newTopic("AI; 的");
  const mentionInNote = newTopic("调度器设计");
  mentionInNote.notes = "我们采用自由间隔重复与 fsrs 算法来优化长期记忆保留率。";
  const falsePositive = newTopic("无关卡片");
  falsePositive.notes = "这里包含 AFSRSX 而不应命中独立词。";
  sheet1.root.children.push(concept, shortTopic, mentionInNote, falsePositive);

  const sheet2 = newSheet("第二张导图");
  const mentionInComment = newTopic("复习系统");
  mentionInComment.extras = {
    [detailKey]: {
      bodyText: "正文未提及",
      comments: [{ id: "c9", kind: "plainText", content: "在评论里使用FSRS参数进行衰减预测。", drawingStrokes: [], createdAt: 10 }],
    },
  };
  sheet2.root.children.push(mentionInComment);

  const index = buildTitleLinkIndex([sheet1, sheet2]);
  assert.equal(index.byTopicId.has(sheet1.root.id), false);
  assert.equal(index.byTopicId.has(shortTopic.id), false);
  assert.ok(index.byTopicId.has(concept.id));

  const backlinks = findTitleBacklinks(index, concept.id);
  assert.equal(backlinks.length, 2);

  const noteHit = backlinks.find(b => b.sourceTopicId === mentionInNote.id);
  assert.ok(noteHit);
  assert.equal(noteHit.matchedTerm, "自由间隔重复"); // longest-match over "FSRS"
  assert.match(noteHit.snippet, /自由间隔重复/);

  const commentHit = backlinks.find(b => b.sourceTopicId === mentionInComment.id);
  assert.ok(commentHit);
  assert.equal(commentHit.sourceSheetId, sheet2.id);
  assert.equal(commentHit.matchedTerm, "FSRS");
  assert.match(commentHit.snippet, /FSRS/);
});

const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium tests",
};

test("v22 headless DOM: MindMapSelectionBar & TitleBacklinksPanel interactions, IME guard, and opaque HUD positioning", browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio", "--disable-background-networking"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1200, height: 800 } });

  const selectionBarCss = readFileSync(join(root, "src/components/mindmap/MindMapSelectionBar.css"), "utf8");
  const backlinksCss = readFileSync(join(root, "src/components/study/TitleBacklinksPanel.css"), "utf8");
  const hudCss = readFileSync(join(root, "src/components/mindmap/GraphCanvasControls.css"), "utf8");

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: "iife",
    jsx: "automatic",
    loader: { ".css": "empty" },
    external: ["node:worker_threads"],
    define: { "process.env.NODE_ENV": '"production"' },
    stdin: {
      resolveDir: mapDir,
      loader: "tsx",
      contents: `
        import { useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { MindMapSelectionBar } from './MindMapSelectionBar';
        import { TitleBacklinksPanel } from '../study/TitleBacklinksPanel';

        const log = [];
        window.__TEST_LOG__ = log;

        function Harness() {
          const [selectedCount, setSelectedCount] = useState(3);
          const [canMerge, setCanMerge] = useState(true);
          const [studyMode, setStudyMode] = useState(true);

          window.__SET_STATE__ = next => {
            if (next.selectedCount !== undefined) setSelectedCount(next.selectedCount);
            if (next.canMerge !== undefined) setCanMerge(next.canMerge);
            if (next.studyMode !== undefined) setStudyMode(next.studyMode);
          };

          return (
            <div style={{ position: 'relative', width: 1000, height: 600, background: '#f5f5f7' }}>
              <div className="gs-hud" style={{ left: '50%', transform: 'translateX(-50%)' }} data-testid="zoom-hud">HUD</div>
              <MindMapSelectionBar
                selectedCount={selectedCount}
                visible={true}
                studyMode={studyMode}
                canMerge={canMerge}
                onRecolor={idx => log.push(['recolor', idx])}
                onMerge={() => log.push(['merge'])}
                onBatchAddTag={tag => log.push(['tag', tag])}
                onAddToReview={() => log.push(['review'])}
                onBoundary={() => log.push(['boundary'])}
                onSummary={() => log.push(['summary'])}
                onRestoreCanvasFocus={() => log.push(['restoreFocus'])}
              />
              <div style={{ width: 320, padding: 12, background: '#fff' }}>
                <TitleBacklinksPanel
                  title="FSRS; 自由间隔重复"
                  currentSheetId="sheet-2"
                  backlinks={[
                    {
                      sourceTopicId: 'topic-src-1',
                      sourceSheetId: 'sheet-2',
                      sourceTitle: '调度器设计',
                      matchedTerm: '自由间隔重复',
                      snippet: '采用自由间隔重复算法进行调度',
                    },
                    {
                      sourceTopicId: 'topic-cross-sheet',
                      sourceSheetId: 'sheet-other',
                      sourceTitle: '跨画布引用',
                      matchedTerm: 'FSRS',
                      snippet: '在另一个子脑图中提到 FSRS',
                    },
                  ]}
                  onJumpTopic={(topicId, sheetId) => log.push(['jump', topicId, sheetId])}
                  onPromoteRelationship={sourceId => log.push(['promote', sourceId])}
                  onFindInDocument={term => log.push(['findInDoc', term])}
                />
              </div>
            </div>
          );
        }

        createRoot(document.getElementById('app')).render(<Harness />);
      `,
    },
  });

  await page.setContent(`
    <!doctype html>
    <html>
      <head>
        <style>
          :root {
            --card-elevated: #ffffff;
            --card-bg: #ffffff;
            --subtle-surface: #f2f3f5;
            --hover-fill: #e8eaed;
            --selection-fill: #e0edff;
            --divider: #d4d7dc;
            --primary-text: #1c1e21;
            --secondary-text: #5a6069;
            --accent: #2563eb;
          }
          body { margin: 0; font-family: -apple-system, sans-serif; }
          ${hudCss}
          ${selectionBarCss}
          ${backlinksCss}
        </style>
      </head>
      <body><div id="app"></div></body>
    </html>
  `);
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  const bar = page.locator('[data-control-id="mindmap.selectionBar"]');
  await bar.waitFor({ state: "visible" });

  // Verify opaque surface, zero backdrop-filter, and zero overlap with bottom zoom HUD.
  const layoutInfo = await page.evaluate(() => {
    const barEl = document.querySelector('[data-control-id="mindmap.selectionBar"]');
    const hudEl = document.querySelector('[data-testid="zoom-hud"]');
    const cs = getComputedStyle(barEl);
    const barRect = barEl.getBoundingClientRect();
    const hudRect = hudEl.getBoundingClientRect();
    return {
      backdropFilter: cs.backdropFilter,
      backgroundColor: cs.backgroundColor,
      barBottom: barRect.bottom,
      hudTop: hudRect.top,
    };
  });
  assert.equal(layoutInfo.backdropFilter, "none");
  assert.equal(layoutInfo.backgroundColor, "rgb(255, 255, 255)");
  assert.ok(layoutInfo.barBottom < layoutInfo.hudTop, `Selection bar (${layoutInfo.barBottom}) should sit above zoom HUD (${layoutInfo.hudTop})`);

  // Quick recolor calls onRecolor + synchronous onRestoreCanvasFocus
  await page.click('[data-control-id="mindmap.selection.color.15"]');
  await page.click('[data-control-id="mindmap.selection.merge"]');
  await page.click('[data-control-id="mindmap.selection.addToReview"]');
  await page.click('[data-control-id="mindmap.selection.boundary"]');
  await page.click('[data-control-id="mindmap.selection.summary"]');

  // Open batch tag popover, verify IME Escape does NOT dismiss, then post-IME Escape dismisses
  await page.click('[data-control-id="mindmap.selection.tags"]');
  const tagDialog = page.locator('[data-control-id="mindmap.selection.tagPopover"]');
  await tagDialog.waitFor({ state: "visible" });
  await page.evaluate(() => {
    const input = document.querySelector(".mm-sel-tag-input");
    input.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }));
    input.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }));
  });
  assert.equal(await tagDialog.isVisible(), true);

  await page.evaluate(() => {
    const input = document.querySelector(".mm-sel-tag-input");
    input.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true }));
  });
  await page.waitForTimeout(150);
  await page.keyboard.press("Escape");
  assert.equal(await tagDialog.isVisible(), false);

  // Reopen tag popover and submit tag
  await page.click('[data-control-id="mindmap.selection.tags"]');
  await page.fill(".mm-sel-tag-input", "核心概念");
  await page.keyboard.press("Enter");
  assert.equal(await tagDialog.isVisible(), false);

  // TitleBacklinksPanel interactions: same-sheet item has promote button; cross-sheet item hides promote button but still jumps with sheetId
  assert.equal(await page.locator('[data-control-id="study.card.promoteBacklink"]').count(), 1);
  assert.equal(await page.locator('[data-control-id="study.card.promoteBacklink"][data-source-topic-id="topic-cross-sheet"]').count(), 0);
  await page.click('[data-control-id="study.card.backlink.topic-src-1"]');
  await page.click('[data-control-id="study.card.backlink.topic-cross-sheet"]');
  await page.click('[data-control-id="study.card.promoteBacklink"]');
  await page.click('[data-control-id="study.card.findInDoc"]');

  // Collapse backlinks panel
  await page.click('[data-control-id="study.card.backlinksToggle"]');
  assert.equal(await page.locator('[data-control-id="study.card.backlink.topic-src-1"]').isVisible(), false);

  // Hide selection bar when selectedCount < 2
  await page.evaluate(() => window.__SET_STATE__({ selectedCount: 1 }));
  await bar.waitFor({ state: "hidden" });
  assert.equal(await bar.isVisible(), false);

  const log = await page.evaluate(() => window.__TEST_LOG__);
  assert.deepEqual(log, [
    ["recolor", 15], ["restoreFocus"],
    ["merge"], ["restoreFocus"],
    ["review"], ["restoreFocus"],
    ["boundary"], ["restoreFocus"],
    ["summary"], ["restoreFocus"],
    ["restoreFocus"], // Escape closing tag popover
    ["tag", "核心概念"], ["restoreFocus"],
    ["jump", "topic-src-1", "sheet-2"],
    ["jump", "topic-cross-sheet", "sheet-other"],
    ["promote", "topic-src-1"],
    ["findInDoc", "FSRS"],
  ]);
});
