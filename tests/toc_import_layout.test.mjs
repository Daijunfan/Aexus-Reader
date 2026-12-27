import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);
const mapDir = join(root, "src/components/mindmap");

function loadMindmap() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `
        export * from './StudyTocImportPlan';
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

const { planStudyTocImport, clearHierarchyPositions, moveTopic, reorderTopic, newSheet, newTopic, entries } = loadMindmap();

function makeWorkbook(freePosition = true) {
  const sheet = newSheet("Study");
  sheet.options.freePosition = freePosition;
  return {
    sheets: [sheet],
    resources: {},
    metadata: { activeSheetId: sheet.id },
  };
}

function detailsRect(topic) {
  const d = topic.extras?.["aexus.margin.nodeDetails"];
  return {
    x: d.x,
    y: d.y,
    width: d.width,
    height: d.height,
    bottom: d.y + d.height,
  };
}

test("R1-01: 3 sequential TOC imports produce disjoint non-overlapping nodeDetails and keep attached children unpinned", () => {
  let book = makeWorkbook(true);
  const sheetId = book.sheets[0].id;
  const createdPerDoc = [];

  for (let docIdx = 1; docIdx <= 3; docIdx++) {
    const plan = planStudyTocImport(
      book,
      { sheetID: sheetId, selectedTopicID: null, focusBranchID: null },
      {
        mode: "all",
        studySetID: "study-1",
        documentID: `doc-${docIdx}`,
        pageCount: 100,
        wrapTitle: `Book ${docIdx}`,
        cleanFramework: true,
        targetRoot: "sheetRoot",
        items: [
          {
            id: `d${docIdx}-c1`,
            title: `Chapter ${docIdx}.1`,
            pageIndex: 1,
            level: 0,
            children: [
              { id: `d${docIdx}-c1-1`, title: `Section ${docIdx}.1.1`, pageIndex: 3, level: 1, children: [] },
            ],
          },
          { id: `d${docIdx}-c2`, title: `Chapter ${docIdx}.2`, pageIndex: 10, level: 0, children: [] },
        ],
      },
    );
    book = plan.workbook;
    const sheet = book.sheets[0];
    const allTopics = entries(sheet).map(row => row.topic);
    const createdSet = new Set(plan.createdIDs);
    const createdTopics = allTopics.filter(t => createdSet.has(t.id));

    for (const topic of createdTopics) {
      assert.equal(topic.position ?? null, null, `attached topic ${topic.title} must remain unpinned`);
    }

    const boxes = createdTopics.map(detailsRect);
    createdPerDoc.push({
      minY: Math.min(...boxes.map(b => b.y)),
      maxY: Math.max(...boxes.map(b => b.bottom)),
    });
  }

  assert.ok(createdPerDoc[1].minY > createdPerDoc[0].maxY, "doc 2 must be strictly below doc 1");
  assert.ok(createdPerDoc[2].minY > createdPerDoc[1].maxY, "doc 3 must be strictly below doc 2");
});

test("R1-01: wrapTitle=null in freePosition mode leaves all attached chapter topics unpinned", () => {
  const book = makeWorkbook(true);
  const sheetId = book.sheets[0].id;
  const plan = planStudyTocImport(
    book,
    { sheetID: sheetId, selectedTopicID: null, focusBranchID: null },
    {
      mode: "all",
      studySetID: "study-1",
      documentID: "doc-nowrap",
      pageCount: 40,
      wrapTitle: null,
      cleanFramework: true,
      targetRoot: "sheetRoot",
      items: [
        { id: "c1", title: "Ch 1", pageIndex: 0, level: 0, children: [
          { id: "c1-1", title: "Sec 1.1", pageIndex: 2, level: 1, children: [] },
        ] },
        { id: "c2", title: "Ch 2", pageIndex: 5, level: 0, children: [] },
      ],
    },
  );
  const createdSet = new Set(plan.createdIDs);
  for (const { topic } of entries(plan.workbook.sheets[0])) {
    if (createdSet.has(topic.id)) {
      assert.equal(topic.position ?? null, null);
    }
  }
});

test("R1-01: mode=single 2nd import (attached & floating) and targetRoot=selected keep attached children unpinned with disjoint nodeDetails", () => {
  let attachedBook = makeWorkbook(true);
  const attachedSheetId = attachedBook.sheets[0].id;
  const rootId = attachedBook.sheets[0].root.id;
  attachedBook = planStudyTocImport(
    attachedBook,
    { sheetID: attachedSheetId, selectedTopicID: rootId, focusBranchID: null },
    { mode: "single", studySetID: "study-1", documentID: "doc-s1", pageCount: 30, colorIndex: 1, item: { id: "s1", title: "Single 1", pageIndex: 2 } },
  ).workbook;
  attachedBook = planStudyTocImport(
    attachedBook,
    { sheetID: attachedSheetId, selectedTopicID: rootId, focusBranchID: null },
    { mode: "single", studySetID: "study-1", documentID: "doc-s2", pageCount: 30, colorIndex: 2, item: { id: "s2", title: "Single 2", pageIndex: 8 } },
  ).workbook;
  const attachedChildren = attachedBook.sheets[0].root.children;
  assert.equal(attachedChildren.length, 2);
  for (const topic of attachedChildren) assert.equal(topic.position ?? null, null);
  const [ar1, ar2] = attachedChildren.map(detailsRect);
  assert.ok(ar2.y >= ar1.bottom, `2nd attached single import (${ar2.y}) must not collide with 1st (${ar1.bottom})`);

  let floatingBook = makeWorkbook(true);
  const floatingSheetId = floatingBook.sheets[0].id;
  floatingBook = planStudyTocImport(
    floatingBook,
    { sheetID: floatingSheetId, selectedTopicID: null, focusBranchID: null },
    { mode: "single", studySetID: "study-1", documentID: "doc-f1", pageCount: 30, colorIndex: 1, item: { id: "f1", title: "Float 1", pageIndex: 2 } },
  ).workbook;
  floatingBook = planStudyTocImport(
    floatingBook,
    { sheetID: floatingSheetId, selectedTopicID: null, focusBranchID: null },
    { mode: "single", studySetID: "study-1", documentID: "doc-f2", pageCount: 30, colorIndex: 2, item: { id: "f2", title: "Float 2", pageIndex: 8 } },
  ).workbook;
  const floatRows = floatingBook.sheets[0].floating;
  assert.equal(floatRows.length, 2);
  assert.ok(floatRows[0].position && floatRows[1].position);
  assert.ok(floatRows[1].position.y > floatRows[0].position.y, "2nd floating single import must sit below 1st");

  const selectedBook = makeWorkbook(true);
  const branch = newTopic("Selected Parent");
  selectedBook.sheets[0].root.children.push(branch);
  const p1 = planStudyTocImport(
    selectedBook,
    { sheetID: selectedBook.sheets[0].id, selectedTopicID: branch.id, focusBranchID: null },
    {
      mode: "all", studySetID: "study-1", documentID: "doc-sel-1", pageCount: 50,
      wrapTitle: null, cleanFramework: true, targetRoot: "selected",
      items: [{ id: "sel-c1", title: "Sel Ch 1", pageIndex: 1, level: 0, children: [] }],
    },
  );
  const p2 = planStudyTocImport(
    p1.workbook,
    { sheetID: p1.sheetID, selectedTopicID: branch.id, focusBranchID: null },
    {
      mode: "all", studySetID: "study-1", documentID: "doc-sel-2", pageCount: 50,
      wrapTitle: null, cleanFramework: true, targetRoot: "selected",
      items: [{ id: "sel-c2", title: "Sel Ch 2", pageIndex: 4, level: 0, children: [] }],
    },
  );
  const parentAfter = p2.workbook.sheets[0].root.children[0];
  assert.equal(parentAfter.children.length, 2);
  for (const ch of parentAfter.children) assert.equal(ch.position ?? null, null);
  const [b1, b2] = parentAfter.children.map(detailsRect);
  assert.ok(b2.y > b1.bottom, "2nd targetRoot=selected import must sit cleanly below 1st");
});

test("R1-01: pinned existing sibling causes wrapperTopic.position to avoid collision while keeping chapters unpinned", () => {
  const book = makeWorkbook(true);
  const sheet = book.sheets[0];
  const pinned = newTopic("Existing Pinned Branch");
  pinned.position = { x: 360, y: 120 };
  pinned.extras["aexus.margin.nodeDetails"] = { x: 360, y: 120, width: 236, height: 76 };
  sheet.root.children.push(pinned);

  const plan = planStudyTocImport(
    book,
    { sheetID: sheet.id, selectedTopicID: null, focusBranchID: null },
    {
      mode: "all",
      studySetID: "study-1",
      documentID: "doc-pinned",
      pageCount: 20,
      wrapTitle: "Wrapped Book",
      cleanFramework: true,
      targetRoot: "sheetRoot",
      items: [
        { id: "c1", title: "Ch 1", pageIndex: 0, level: 0, children: [] },
        { id: "c2", title: "Ch 2", pageIndex: 4, level: 0, children: [] },
      ],
    },
  );

  const nextSheet = plan.workbook.sheets[0];
  const wrapper = nextSheet.root.children.find(c => c.id === plan.rootIDs[0]);
  assert.ok(wrapper?.position, "wrapper should receive a non-colliding position beside pinned sibling");
  assert.ok(wrapper.position.y > 196, `wrapper y (${wrapper.position.y}) must be below pinned sibling`);
  for (const ch of wrapper.children) {
    assert.equal(ch.position ?? null, null, "chapter children under wrapper must never have position");
  }
});

test("R1-01: moveTopic clears positions recursively on descendants and clearHierarchyPositions preserves floating", () => {
  const sheet = newSheet("Map");
  sheet.options.freePosition = true;
  const branchA = newTopic("A");
  const childA1 = newTopic("A1");
  const grandA1 = newTopic("A1.1");
  branchA.position = { x: 200, y: 100 };
  childA1.position = { x: 400, y: 100 };
  grandA1.position = { x: 600, y: 100 };
  childA1.children.push(grandA1);
  branchA.children.push(childA1);

  const branchB = newTopic("B");
  branchB.position = { x: 200, y: 300 };

  const floating = newTopic("Float");
  floating.position = { x: -120, y: 400 };

  sheet.root.children.push(branchA, branchB);
  sheet.floating.push(floating);

  assert.equal(moveTopic(sheet, branchA.id, branchB.id), true);
  assert.equal(branchA.position, null);
  assert.equal(childA1.position, null);
  assert.equal(grandA1.position, null);
  assert.deepEqual(branchB.position, { x: 200, y: 300 });

  clearHierarchyPositions(sheet);
  assert.equal(branchB.position, null);
  assert.deepEqual(floating.position, { x: -120, y: 400 });
});

test("R3: reorderTopic moving a pinned subtree under an attached parent clears position on moving topic and all descendants", () => {
  const sheet = newSheet("Map");
  sheet.options.freePosition = true;

  const pinnedParent = newTopic("Pinned Parent");
  const pinnedChild = newTopic("Pinned Child");
  const pinnedGrand = newTopic("Pinned Grandchild");
  pinnedParent.position = { x: 260, y: 140 };
  pinnedChild.position = { x: 460, y: 140 };
  pinnedGrand.position = { x: 660, y: 140 };
  pinnedChild.children.push(pinnedGrand);
  pinnedParent.children.push(pinnedChild);

  const container = newTopic("Attached Container");
  const anchorSibling = newTopic("Anchor Sibling");
  container.children.push(anchorSibling);

  sheet.floating.push(pinnedParent);
  sheet.root.children.push(container);

  assert.equal(reorderTopic(sheet, pinnedParent.id, anchorSibling.id, "after"), true);
  assert.equal(sheet.floating.length, 0);
  assert.deepEqual(container.children.map(c => c.id), [anchorSibling.id, pinnedParent.id]);
  assert.equal(pinnedParent.position, null, "reordered topic under attached parent must clear position");
  assert.equal(pinnedChild.position, null, "child of reordered topic must clear position");
  assert.equal(pinnedGrand.position, null, "grandchild of reordered topic must clear position");
});

const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());

test("R1-01: MindMapWorkspace setStructure(value, false) clears freePosition and attached hierarchy positions while preserving floating", {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1180, height: 680 } });
  page.on("pageerror", err => { throw err; });

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: "iife",
    jsx: "automatic",
    loader: { ".css": "text" },
    external: ["node:worker_threads"],
    define: { "process.env.NODE_ENV": '"production"' },
    stdin: {
      resolveDir: mapDir,
      loader: "tsx",
      contents: `
        import { useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { mockWindows, mockIPC } from '@tauri-apps/api/mocks';
        import { WorkbookEditor } from './MindMapWorkspace';
        import { newSheet, newTopic } from './workbookEditing';
        import { useAexusStore } from '../../store/useAexusStore';
        import editorCss from './editor.css';
        import inspectorCss from './Inspector.css';

        const style = document.createElement('style');
        style.textContent = editorCss + '\\n' + inspectorCss + '\\nhtml,body,#app{height:100%;margin:0}';
        document.head.appendChild(style);

        mockWindows('main');
        useAexusStore.setState({
          platform: 'macos',
          settings: { language: 'en' },
          skeletons: [
            { key: 'tree', title: '经典脑图', category: 'basic', family: 'tree' },
            { key: 'logic', title: '逻辑图', category: 'basic', family: 'logic' },
          ],
        });

        mockIPC((cmd, args) => {
          if (cmd === 'compute_mindmap_layout') {
            const s = args.sheet;
            return {
              sheetId: s.id,
              skeleton: s.skeleton,
              nodes: [{
                id: s.root.id, parentId: null, depth: 0, branchIndex: 0, side: 0,
                x: 0, y: 0, width: 140, height: 44, resolvedSkeleton: 'right',
                effectiveFill: '#ffffff', effectiveBorder: '#cccccc', effectiveText: '#111111',
                branchColor: '#007aff', collapsed: false, childCount: 1, hasSource: false,
                title: s.root.title, labels: [], markers: [], notesPreview: '',
                shape: 'rounded', fontSize: 14, bold: true, italic: false, underline: false,
                strikethrough: false, textAlignment: 'left', borderWidth: 1, borderDash: 'solid', fillOpacity: 1,
              }],
              edges: [], boundaries: [], summaries: [], relationships: [], callouts: [],
              boundsMinX: 0, boundsMinY: 0, boundsMaxX: 140, boundsMaxY: 44, topicCount: 1, wordCount: 1,
            };
          }
          return null;
        });

        const sheet = newSheet('Map');
        sheet.skeleton = 'tree';
        sheet.options.freePosition = true;
        const ch1 = newTopic('Ch1');
        ch1.position = { x: 240, y: 120 };
        const ch2 = newTopic('Ch1.1');
        ch2.position = { x: 480, y: 120 };
        ch1.children.push(ch2);
        const floating = newTopic('Float');
        floating.position = { x: -160, y: 360 };
        sheet.root.children.push(ch1);
        sheet.floating.push(floating);
        const initialBook = { sheets: [sheet], resources: {}, metadata: { activeSheetId: sheet.id }, manifest: {} };

        function App() {
          const [book, setBook] = useState(initialBook);
          window.__latestBook = book;
          return (
            <div style={{ width: 1120, height: 640 }}>
              <WorkbookEditor workbook={book} onChange={setBook} />
            </div>
          );
        }

        const root = document.createElement('div');
        root.id = 'app';
        document.body.appendChild(root);
        flushSync(() => {
          createRoot(root).render(<App />);
        });
      `,
    },
  }).outputFiles[0].text;

  await page.route("https://app.local/**", route => route.fulfill({
    status: 200,
    contentType: "text/html",
    body: "<!doctype html><html><body></body></html>",
  }));
  await page.goto("https://app.local/");
  await page.addScriptTag({ content: bundle });
  await page.waitForSelector('.mm-bar button[aria-label="Format inspector"]');

  await page.locator('.mm-bar button[aria-label="Format inspector"]').click();
  await page.waitForSelector('[data-control-id="inspector.tab.skeleton"]');
  await page.locator('[data-control-id="inspector.tab.skeleton"]').click();
  await page.waitForSelector('.mi-gallery-card[aria-pressed="false"]');
  await page.locator('.mi-gallery-card[aria-pressed="false"]').first().click();

  const updated = await page.evaluate(() => {
    const s = window.__latestBook.sheets[0];
    return {
      skeleton: s.skeleton,
      freePosition: s.options.freePosition,
      ch1Pos: s.root.children[0].position,
      ch2Pos: s.root.children[0].children[0].position,
      floatingPos: s.floating[0].position,
    };
  });
  assert.equal(updated.skeleton, "logic");
  assert.equal(updated.freePosition, false);
  assert.equal(updated.ch1Pos, null);
  assert.equal(updated.ch2Pos, null);
  assert.deepEqual(updated.floatingPos, { x: -160, y: 360 });
});
