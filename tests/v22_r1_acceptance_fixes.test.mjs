import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const rootDir = path.resolve(import.meta.dirname, "..");
const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());

function readCss(rel) {
  return fs.readFileSync(path.join(rootDir, rel), "utf8");
}

function loadPureModules() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `
        export { removeExcerptFromWorkbook } from './study/studyExcerptDeletion';
        export { detailBadges } from './mindmap/GraphSurfacePaint';
      `,
      resolveDir: path.join(rootDir, "src/components"),
      loader: "tsx",
    },
    platform: "node",
    format: "cjs",
    packages: "external",
    loader: { ".css": "empty" },
    jsx: "automatic",
    bundle: true,
    write: false,
  });
  const mod = { exports: {} };
  const baseReq = createRequire(import.meta.url);
  new Function("require", "module", outputFiles[0].text)((id) => (id.endsWith(".css") ? {} : baseReq(id)), mod);
  return mod.exports;
}

const { removeExcerptFromWorkbook, detailBadges } = loadPureModules();

function makeWorkbook() {
  return {
    id: "wb-1",
    title: "Study",
    sheets: [{
      id: "sheet-1",
      title: "Main",
      theme: "default",
      root: {
        id: "root",
        title: "Root",
        notes: "",
        labels: [],
        markers: [],
        style: { shape: "rounded", lineWidth: 2, lineStyle: "curve", tapered: false, handDrawn: false },
        children: [
          {
            id: "leaf-single",
            title: "Leaf Excerpt",
            notes: "",
            labels: [],
            markers: [],
            style: { shape: "rounded", lineWidth: 2, lineStyle: "curve", tapered: false, handDrawn: false },
            children: [],
            collapsed: false,
            extras: {
              aexusExcerptID: "ex-leaf",
              "aexus.margin.nodeDetails": { id: "leaf-single", excerptID: "ex-leaf", mergedExcerptIDs: [] },
            },
          },
          {
            id: "parent-with-child",
            title: "Parent Excerpt",
            notes: "",
            labels: [],
            markers: [],
            style: { shape: "rounded", lineWidth: 2, lineStyle: "curve", tapered: false, handDrawn: false },
            children: [{
              id: "grandchild",
              title: "Child Note",
              notes: "",
              labels: [],
              markers: [],
              style: { shape: "rounded", lineWidth: 2, lineStyle: "curve", tapered: false, handDrawn: false },
              children: [],
              collapsed: false,
              extras: {},
            }],
            collapsed: false,
            extras: {
              aexusExcerptID: "ex-parent",
              "aexus.margin.nodeDetails": { id: "parent-with-child", excerptID: "ex-parent", mergedExcerptIDs: [] },
            },
          },
          {
            id: "merged-card",
            title: "Merged",
            notes: "",
            labels: [],
            markers: [],
            style: { shape: "rounded", lineWidth: 2, lineStyle: "curve", tapered: false, handDrawn: false },
            children: [],
            collapsed: false,
            extras: {
              aexusExcerptID: "ex-m1",
              aexusMergedExcerptIDs: ["ex-m2"],
              aexusSources: [{ excerptID: "ex-m1" }, { excerptID: "ex-m2" }],
              "aexus.margin.nodeDetails": { id: "merged-card", excerptID: "ex-m1", mergedExcerptIDs: ["ex-m2"] },
            },
          },
        ],
        collapsed: false,
        extras: {},
      },
      floating: [],
      relationships: [],
      boundaries: [],
      summaries: [],
      extras: {},
    }],
    metadata: { activeSheetId: "sheet-1" },
    resources: [],
  };
}

test("v22 R1: removeExcerptFromWorkbook deletes leaf card, detaches merged/parent cards, and ignores unlinked", () => {
  const wb = makeWorkbook();

  const afterLeaf = removeExcerptFromWorkbook(wb, "ex-leaf");
  assert.ok(afterLeaf);
  assert.equal(afterLeaf.sheets[0].root.children.some(c => c.id === "leaf-single"), false);

  const afterParent = removeExcerptFromWorkbook(wb, "ex-parent");
  assert.ok(afterParent);
  const survivingParent = afterParent.sheets[0].root.children.find(c => c.id === "parent-with-child");
  assert.ok(survivingParent, "parent with children must survive excerpt deletion");
  assert.equal(survivingParent.children.length, 1);
  assert.equal(survivingParent.extras.aexusExcerptID, undefined);
  assert.equal(survivingParent.extras["aexus.margin.nodeDetails"].excerptID, null);

  const afterMerged = removeExcerptFromWorkbook(wb, "ex-m1");
  assert.ok(afterMerged);
  const survivingMerged = afterMerged.sheets[0].root.children.find(c => c.id === "merged-card");
  assert.ok(survivingMerged, "merged multi-source card must survive removing one excerpt");
  assert.equal(survivingMerged.extras.aexusExcerptID, "ex-m2");
  assert.deepEqual(survivingMerged.extras.aexusSources, [{ excerptID: "ex-m2" }]);

  assert.equal(removeExcerptFromWorkbook(wb, "ex-nonexistent"), null);
});

test("v22 R1: detailBadges anchors review badge on top-right corner without crowding interior title badges", () => {
  const node = {
    id: "n-1",
    x: 100,
    y: 40,
    width: 120,
    height: 36,
    depth: 1,
    bold: false,
    title: "Recall",
    labels: [],
    markers: [],
    shape: "rounded",
    effectiveFill: "#D6B024",
    effectiveBorder: "#997B12",
    effectiveText: "#17171B",
    branchColor: "#997B12",
    borderWidth: 1,
  };
  const topic = { id: "n-1", title: "Recall", notes: "Note body", labels: [], markers: [], style: {}, children: [], collapsed: false, extras: {} };
  const withoutReview = detailBadges(node, topic, new Set());
  const withReview = detailBadges(node, topic, new Set(["n-1"]));

  assert.equal(withoutReview.length, 1);
  assert.equal(withReview.length, 2);
  const notesWithout = withoutReview.find(b => b.kind === "notes");
  const notesWith = withReview.find(b => b.kind === "notes");
  const review = withReview.find(b => b.kind === "review");
  assert.ok(notesWithout && notesWith && review);
  assert.equal(notesWith.x, notesWithout.x, "review corner badge must not shift interior badges");
  assert.equal(review.x, node.x + node.width - 2);
  assert.equal(review.y, node.y + 2);
});

test("v22 R1 headless CSS/DOM: OCR panel/pill geometry, Excerpt HUD narrow fit, 360px SelectionBar wrap, and overflow:clip", {
  skip: !fs.existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async (t) => {
  const themesCss = readCss("contracts/themes.generated.css");
  const tokensCss = readCss("src/styles/tokens.css").replace(/@import[^;]+;/g, "");
  const readerPaneCss = readCss("src/components/reader/ReaderPane.css");
  const excerptCss = readCss("src/components/reader/ReaderExcerptActions.css");
  const ocrCss = readCss("src/components/reader/ReaderOcrPanel.css");
  const selBarCss = readCss("src/components/mindmap/MindMapSelectionBar.css");

  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
  await page.setContent(`<!doctype html><html data-theme="lightWhite"><head><style>
    ${themesCss}
    ${tokensCss}
    ${readerPaneCss}
    ${excerptCss}
    ${ocrCss}
    ${selBarCss}
    body { margin: 0; font-family: -apple-system, sans-serif; }
    .stage-narrow { position: relative; width: 360px; height: 520px; border: 1px solid #ccc; overflow: hidden; }
    .reader-host { width: 540px; height: 520px; position: relative; }
    .reader-host-narrow { width: 360px; height: 520px; position: relative; }
    .gs-hud { position: absolute; right: 12px; bottom: 12px; width: 120px; height: 32px; }
  </style></head><body>
    <div class="reader-host">
      <section class="ar-reader">
        <header class="ar-reader-header"><span>Doc</span></header>
        <div class="ar-ocr-banner">
          <span class="ar-ocr-banner-copy">Scanned PDF</span>
          <div class="ar-ocr-banner-actions">
            <button class="ar-ocr-banner-btn ar-ocr-banner-primary">识别当前页</button>
            <button class="ar-ocr-banner-btn">OCR 设置</button>
          </div>
        </div>
        <div class="ar-reader-body">
          <div class="ar-reader-viewport-column">
            <div class="ar-reader-surface">
              <div class="ar-reader-scroll">
                <div class="ar-page-slice" id="slice0" style="height:100px"><div style="height:300px">Line 1</div></div>
              </div>
            </div>
            <footer class="ar-reader-footer" style="height:36px">Footer</footer>
          </div>
          <section class="ar-reader-pop ar-ocr-panel" id="ocr-panel">
            <div class="ar-ocr-actions">
              <button class="ar-ocr-action ar-ocr-action-primary" id="ocr-primary">识别当前页</button>
              <button class="ar-ocr-action" id="ocr-secondary">识别整份文档</button>
            </div>
          </section>
          <div class="ar-ocr-progress-pill" id="ocr-pill">
            <div class="ar-ocr-progress-top"><span>OCR 1/4</span><button class="ar-ocr-progress-stop" id="ocr-stop">停止</button></div>
          </div>
        </div>
        <section class="ar-reader-pop ar-excerpt-hud" id="hud-wide" style="--excerpt-width:446px">
          <div class="ar-excerpt-content"><div class="ar-hud-primary">
            <button class="ar-hud-text-action"><span>复制</span><i>C</i></button>
            <button class="ar-hud-text-action"><span>摘录</span><i>E</i></button>
            <button class="ar-hud-text-action"><span>留白</span><i>N</i></button>
            <button class="ar-hud-text-action"><span>评论</span><i>M</i></button>
            <button class="ar-hud-quick-icon">H</button>
            <button class="ar-hud-quick-icon">R</button>
            <button>P</button>
            <button class="ar-hud-color"><span></span></button>
            <button class="ar-hud-color"><span></span></button>
            <button class="ar-hud-color"><span></span></button>
            <button class="ar-hud-color"><span></span></button>
            <button class="ar-hud-delete" id="hud-wide-del">D</button>
            <button id="hud-wide-more">...</button>
          </div></div>
        </section>
      </section>
    </div>

    <div class="reader-host-narrow">
      <section class="ar-reader">
        <div class="ar-reader-body"></div>
        <section class="ar-reader-pop ar-excerpt-hud" id="hud-narrow" style="--excerpt-width:446px">
          <div class="ar-excerpt-content"><div class="ar-hud-primary">
            <button class="ar-hud-text-action"><span>复制</span><i>C</i></button>
            <button class="ar-hud-text-action"><span>摘录</span><i>E</i></button>
            <button class="ar-hud-text-action"><span>留白</span><i>N</i></button>
            <button class="ar-hud-text-action"><span>评论</span><i>M</i></button>
            <button class="ar-hud-quick-icon">H</button>
            <button class="ar-hud-quick-icon">R</button>
            <button>P</button>
            <button class="ar-hud-color"><span></span></button>
            <button class="ar-hud-color"><span></span></button>
            <button class="ar-hud-color"><span></span></button>
            <button class="ar-hud-color"><span></span></button>
            <button class="ar-hud-delete" id="hud-narrow-del">D</button>
            <button id="hud-narrow-more">...</button>
          </div></div>
        </section>
      </section>
    </div>

    <div class="stage-narrow" id="narrow-map">
      <div class="mm-sel-bar" id="sel-bar">
        <span class="mm-sel-count">已选 3 项</span>
        <span class="mm-sel-sep"></span>
        <div class="mm-sel-colors">
          <button class="mm-sel-dot"><span></span></button>
          <button class="mm-sel-dot"><span></span></button>
          <button class="mm-sel-dot"><span></span></button>
          <button class="mm-sel-dot"><span></span></button>
          <button class="mm-sel-dot"><span></span></button>
          <button class="mm-sel-icon-btn">v</button>
        </div>
        <span class="mm-sel-sep"></span>
        <button class="mm-sel-btn">合并卡片</button>
        <button class="mm-sel-btn" id="sel-tags">批量标签</button>
        <button class="mm-sel-btn" id="sel-review">加入复习</button>
        <span class="mm-sel-sep"></span>
        <button class="mm-sel-icon-btn">B</button>
        <button class="mm-sel-icon-btn">S</button>
        <div class="mm-sel-popover mm-sel-tag-dialog" id="sel-tag-pop">
          <input class="mm-sel-tag-input" id="sel-tag-input" value="重点" />
          <button class="mm-sel-tag-submit" id="sel-tag-submit">添加</button>
          <button class="mm-sel-icon-btn" id="sel-tag-close">X</button>
        </div>
      </div>
      <div class="gs-hud" id="zoom-hud"></div>
    </div>
  </body></html>`);

  const metrics = await page.evaluate(() => {
    const rect = (sel) => document.querySelector(sel).getBoundingClientRect();
    const style = (sel) => getComputedStyle(document.querySelector(sel));
    const hudWidePrimary = document.querySelector("#hud-wide .ar-hud-primary");
    const hudNarrowPrimary = document.querySelector("#hud-narrow .ar-hud-primary");
    const mapBox = rect("#narrow-map");
    const selBar = rect("#sel-bar");
    const zoomHud = rect("#zoom-hud");
    const selButtons = Array.from(document.querySelectorAll("#sel-bar button")).map(b => {
      const r = b.getBoundingClientRect();
      return { text: b.textContent?.trim(), left: r.left, right: r.right, top: r.top, bottom: r.bottom };
    });
    const selTagSubmit = rect("#sel-tag-submit");
    const selTagStyle = style("#sel-tag-submit");
    const selTagPop = rect("#sel-tag-pop");
    return {
      sliceOverflow: style("#slice0").overflow,
      selTagSubmitHeight: selTagSubmit.height,
      selTagSubmitWhiteSpace: selTagStyle.whiteSpace,
      selTagPopLeft: selTagPop.left,
      selTagPopRight: selTagPop.right,
      bannerBottom: rect(".ar-ocr-banner").bottom,
      panelTop: rect("#ocr-panel").top,
      primaryBg: style("#ocr-primary").backgroundColor,
      primaryBorder: style("#ocr-primary").borderTopWidth,
      secondaryBg: style("#ocr-secondary").backgroundColor,
      secondaryBorder: style("#ocr-secondary").borderTopWidth,
      stopBorder: style("#ocr-stop").borderTopWidth,
      pillBottom: rect("#ocr-pill").bottom,
      footerTop: rect(".ar-reader-footer").top,
      hudWideOverflow: hudWidePrimary.scrollWidth - hudWidePrimary.clientWidth,
      hudWideMoreRight: rect("#hud-wide-more").right,
      hudWideRight: rect("#hud-wide").right,
      hudNarrowOverflow: hudNarrowPrimary.scrollWidth - hudNarrowPrimary.clientWidth,
      hudNarrowDelRight: rect("#hud-narrow-del").right,
      hudNarrowMoreRight: rect("#hud-narrow-more").right,
      hudNarrowRight: rect("#hud-narrow").right,
      mapLeft: mapBox.left,
      mapRight: mapBox.right,
      selBarLeft: selBar.left,
      selBarRight: selBar.right,
      selBarBottom: selBar.bottom,
      zoomHudTop: zoomHud.top,
      selButtons,
    };
  });

  assert.equal(metrics.sliceOverflow, "clip", ".ar-page-slice must use overflow: clip");
  assert.ok(metrics.panelTop >= metrics.bannerBottom, "OCR panel must sit strictly below banner/header");
  assert.notEqual(metrics.primaryBg, "rgba(0, 0, 0, 0)", "OCR primary CTA must have visible fill");
  assert.equal(metrics.primaryBorder, "1px", "OCR primary CTA must retain 1px border");
  assert.notEqual(metrics.secondaryBg, "rgba(0, 0, 0, 0)", "OCR secondary action must have visible surface");
  assert.equal(metrics.secondaryBorder, "1px", "OCR secondary action must retain 1px border");
  assert.equal(metrics.stopBorder, "1px", "OCR stop button must retain 1px border");
  assert.ok(metrics.pillBottom <= metrics.footerTop + 1, "OCR progress pill must sit above bottom footer rail");

  assert.ok(metrics.hudWideOverflow <= 1, `Wide HUD must not clip buttons (overflow=${metrics.hudWideOverflow})`);
  assert.ok(metrics.hudWideMoreRight <= metrics.hudWideRight + 1, "Wide HUD More button must be inside HUD");
  assert.ok(metrics.hudNarrowOverflow <= 1, `360px HUD must not clip buttons (overflow=${metrics.hudNarrowOverflow})`);
  assert.ok(metrics.hudNarrowDelRight <= metrics.hudNarrowRight + 1, "360px HUD Delete button must be inside HUD");
  assert.ok(metrics.hudNarrowMoreRight <= metrics.hudNarrowRight + 1, "360px HUD More button must be inside HUD");

  assert.ok(metrics.selBarLeft >= metrics.mapLeft, "Selection bar must not overflow left at 360px");
  assert.ok(metrics.selBarRight <= metrics.mapRight + 1, "Selection bar must not overflow right at 360px");
  assert.ok(metrics.selBarBottom <= metrics.zoomHudTop + 1, "Selection bar must stay clear above bottom zoom HUD");
  assert.equal(metrics.selTagSubmitWhiteSpace, "nowrap", "Batch tag submit button must never wrap vertically");
  assert.ok(metrics.selTagSubmitHeight <= 30, `Batch tag submit must stay single-line (height=${metrics.selTagSubmitHeight})`);
  assert.ok(metrics.selTagPopLeft >= metrics.mapLeft && metrics.selTagPopRight <= metrics.mapRight + 1, "Batch tag popover must stay inside 360px split");
  for (const btn of metrics.selButtons) {
    assert.ok(btn.left >= metrics.selBarLeft - 1 && btn.right <= metrics.selBarRight + 1,
      `Selection bar button "${btn.text}" must remain strictly inside bar at 360px`);
  }
});

test("v22 R2 headless behavioral: Review modal blocks Backspace/ArrowDown leaks and live theme switch preserves MindMap zoom", {
  skip: !fs.existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async (t) => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1120, height: 700 } });
  page.on("pageerror", err => { throw err; });

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: "iife",
    jsx: "automatic",
    loader: { ".css": "text" },
    logLevel: "error",
    external: ["node:worker_threads"],
    define: { "process.env.NODE_ENV": '"production"' },
    stdin: {
      resolveDir: path.join(rootDir, "src/components/mindmap"),
      loader: "tsx",
      contents: `
        import { useRef, useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { mockWindows, mockIPC } from '@tauri-apps/api/mocks';
        import { WorkbookEditor } from './MindMapWorkspace';
        import { useAexusStore } from '../../store/useAexusStore';
        import editorCss from './editor.css';
        import surfaceCss from './GraphSurface.css';
        import reviewPopCss from './MindMapReviewPopover.css';

        mockWindows('main');
        const makeLayout = (sheet) => ({
          sheetId: sheet.id,
          nodes: [
            { id: sheet.root.id, parentId: null, depth: 0, title: sheet.root.title, x: 40, y: 120, width: 140, height: 42, bold: true, italic: false, underline: false, strikethrough: false, fontSize: 16, shape: 'rounded', effectiveFill: '#458FF4', effectiveBorder: '#2B6FD6', effectiveText: '#FFFFFF', branchColor: '#458FF4', borderWidth: 1, labels: [], markers: [], collapsed: false, hiddenChildrenCount: 0 },
            ...sheet.root.children.map((c, i) => ({
              id: c.id, parentId: sheet.root.id, depth: 1, title: c.title, x: 260, y: 60 + i * 80, width: 140, height: 36, bold: false, italic: false, underline: false, strikethrough: false, fontSize: 14, shape: 'rounded', effectiveFill: '#FFFFFF', effectiveBorder: '#CCCCCC', effectiveText: '#17171B', branchColor: '#458FF4', borderWidth: 1, labels: [], markers: [], collapsed: false, hiddenChildrenCount: 0,
            })),
          ],
          edges: [],
          relationships: [],
          boundaries: [],
          summaries: [],
          callouts: [],
          boundsMinX: 0,
          boundsMinY: 0,
          boundsMaxX: 460,
          boundsMaxY: 320,
          canvas: { background: '#FFFFFF', text: '#17171B', accent: '#458FF4' },
          canvasBackground: '#FFFFFF',
          canvasInk: '#17171B',
        });

        mockIPC(async (cmd, args) => {
          if (cmd === 'compute_mindmap_layout') return makeLayout(args.sheet);
          if (cmd === 'get_study_review_membership') return { decks: ['Default'], nodes: [] };
          if (cmd === 'get_live_code_templates') return { themes: [], templates: [] };
          if (cmd === 'get_skeleton_previews') return [];
          return null;
        });

        useAexusStore.setState({ theme: 'lightWhite', platform: 'macos', headlessHost: true, route: { kind: 'study', studySetId: 'study-1' }, studySets: [{ id: 'study-1', title: 'Test Study', documentIDs: [], isTrashed: false }] });

        if (!globalThis.crypto?.randomUUID) {
          let seq = 1;
          Object.defineProperty(globalThis.crypto, 'randomUUID', { value: () => '00000000-0000-4000-8000-' + String(seq++).padStart(12, '0') });
        }
        const style = { shape: 'rounded', lineWidth: 2, lineStyle: 'curve', tapered: false, handDrawn: false };
        const mkTopic = (id, title, children = []) => ({ id, title, notes: '', labels: [], markers: [], style: { ...style }, children, collapsed: false, extras: {} });
        const sheet = {
          id: 'sheet-r2', title: 'Main', theme: 'default', skeleton: 'mindMapRight',
          options: { background: null, multiBranchColors: false, rainbowColors: [] },
          root: mkTopic('root-r2', 'Root', [mkTopic('alpha-r2', 'Alpha'), mkTopic('beta-r2', 'Beta')]),
          floating: [], relationships: [], boundaries: [], summaries: [], extras: {},
        };
        const initialBook = { id: 'wb-r2', title: 'R2', sheets: [sheet], metadata: { activeSheetId: sheet.id }, resources: [] };

        function Harness() {
          const [book, setBook] = useState(initialBook);
          const ref = useRef(null);
          window.__r2 = {
            ref,
            getBook: () => book,
            setTheme: (next) => useAexusStore.setState({ theme: next }),
            selectAlpha: () => ref.current?.selectTopic(sheet.root.children[0].id),
          };
          return <div style={{ width: '900px', height: '600px', display: 'flex' }}>
            <WorkbookEditor ref={ref} studySetId="study-1" workbook={book} onChange={setBook} flushStorage={async () => true} />
          </div>;
        }

        const styleEl = document.createElement('style');
        styleEl.textContent = editorCss + '\\n' + surfaceCss + '\\n' + reviewPopCss;
        document.head.appendChild(styleEl);
        createRoot(document.getElementById('root')).render(<Harness />);
      `,
    },
  });

  await page.setContent('<!doctype html><html><body style="margin:0"><div id="root"></div></body></html>');
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.waitForSelector(".gs-canvas");
  await page.waitForTimeout(150);

  // 1. Test live theme switch preserves user zoom & does not unmount canvas
  await page.evaluate(() => {
    const canvas = document.querySelector(".gs-canvas");
    window.__initialCanvas = canvas;
    canvas.focus();
  });
  await page.keyboard.press("Meta+=");
  await page.keyboard.press("Meta+=");
  await page.waitForFunction(() => {
    const z = window.__r2?.ref?.current?.inspect?.().zoom ?? 0;
    const prev = window.__r2LastZoom ?? -1;
    window.__r2LastZoom = z;
    return z > 1.2 && Math.abs(z - prev) < 0.002;
  }, { polling: 60, timeout: 4000 });
  const zoomBefore = await page.evaluate(() => window.__r2.ref.current.inspect().zoom);
  assert.ok(zoomBefore > 1.2, `Expected zoomed-in level > 1.2, got ${zoomBefore}`);

  await page.evaluate(() => window.__r2.setTheme("darkBlack"));
  await page.waitForTimeout(200);
  const afterDark = await page.evaluate(() => ({
    sameCanvas: document.querySelector(".gs-canvas") === window.__initialCanvas,
    zoom: window.__r2.ref.current.inspect().zoom,
  }));
  assert.equal(afterDark.sameCanvas, true, "Live theme switch must not unmount GraphSurface canvas");
  assert.ok(Math.abs(afterDark.zoom - zoomBefore) < 0.05,
    `Live theme switch must preserve zoom (before=${zoomBefore}, after=${afterDark.zoom})`);

  // 2. Test MindMapReviewPopover isolates ArrowDown, Backspace, Delete, and Escape
  await page.evaluate(() => window.__r2.selectAlpha());
  await page.waitForTimeout(60);
  await page.keyboard.press("Meta+Shift+r");
  await page.waitForSelector('[aria-modal="true"].mm-rev-popover');

  const focusInsideModal = await page.evaluate(() =>
    Boolean(document.activeElement?.closest('[aria-modal="true"].mm-rev-popover')));
  assert.equal(focusInsideModal, true, "MindMapReviewPopover must capture focus on mount");

  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("Backspace");
  await page.keyboard.press("Delete");
  await page.waitForTimeout(80);

  const duringModal = await page.evaluate(() => ({
    modalOpen: Boolean(document.querySelector('[aria-modal="true"].mm-rev-popover')),
    childCount: window.__r2.getBook().sheets[0].root.children.length,
    selected: window.__r2.ref.current.inspect().selectedNodeIDs,
  }));
  assert.equal(duringModal.modalOpen, true, "Review modal must remain open after ArrowDown/Backspace/Delete");
  assert.equal(duringModal.childCount, 2, "Backspace/Delete while review modal is open must NEVER delete MindMap nodes");
  assert.equal(duringModal.selected.length, 1, "ArrowDown while review modal is open must NEVER leak to MindMap selection");

  await page.keyboard.press("Escape");
  await page.waitForTimeout(80);
  const afterEsc = await page.evaluate(() => ({
    modalOpen: Boolean(document.querySelector('[aria-modal="true"].mm-rev-popover')),
    childCount: window.__r2.getBook().sheets[0].root.children.length,
  }));
  assert.equal(afterEsc.modalOpen, false, "Escape must close MindMapReviewPopover");
  assert.equal(afterEsc.childCount, 2, "Node count must remain intact after Escape closes modal");
});
