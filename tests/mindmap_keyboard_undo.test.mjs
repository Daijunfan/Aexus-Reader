import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { dirname, join } from "node:path";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);
const mapDir = join(root, "src/components/mindmap");

const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());

test("R1-12 & R1-09: Zoom + restores canvas focus for ArrowRight, Cmd/Ctrl+Z undoes Backspace deletion, and IME Escape never closes dialogs", {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async t => {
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
        import { MapAnnotations } from './MapAnnotations';
        import { MapFilter } from './MapFilter';
        import { newSheet, newTopic, entries } from './workbookEditing';
        import { useAexusStore } from '../../store/useAexusStore';
        import editorCss from './editor.css';
        import surfaceCss from './GraphSurface.css';
        import controlsCss from './GraphCanvasControls.css';

        const style = document.createElement('style');
        style.textContent = editorCss + '\\n' + surfaceCss + '\\n' + controlsCss + '\\nhtml,body,#app{height:100%;margin:0}';
        document.head.appendChild(style);

        mockWindows('main');
        useAexusStore.setState({ platform: 'macos', skeletons: [], settings: { language: 'en' } });

        function buildLayout(sheet) {
          const rows = [];
          const walk = (topic, parent, depth) => {
            rows.push({ topic, parent, depth });
            for (const child of topic.children ?? []) walk(child, topic, depth + 1);
          };
          walk(sheet.root, null, 0);
          for (const f of sheet.floating ?? []) walk(f, null, 0);
          const nodes = rows.map((row, index) => ({
            id: row.topic.id,
            parentId: row.parent?.id ?? null,
            depth: row.depth,
            branchIndex: index,
            side: row.depth === 0 ? 0 : 1,
            x: row.depth * 220,
            y: index * 70,
            width: 140,
            height: 44,
            resolvedSkeleton: 'right',
            effectiveFill: '#ffffff',
            effectiveBorder: '#cccccc',
            effectiveText: '#111111',
            branchColor: '#007aff',
            collapsed: false,
            childCount: (row.topic.children ?? []).length,
            hasSource: false,
            title: row.topic.title,
            labels: [],
            markers: [],
            notesPreview: '',
            shape: 'rounded',
            fontSize: 14,
            bold: row.depth === 0,
            italic: false,
            underline: false,
            strikethrough: false,
            textAlignment: 'left',
            borderWidth: 1,
            borderDash: 'solid',
            fillOpacity: 1,
          }));
          return {
            sheetId: sheet.id,
            skeleton: sheet.skeleton,
            nodes,
            edges: [],
            boundaries: [],
            summaries: [],
            relationships: [],
            callouts: [],
            boundsMinX: 0,
            boundsMinY: 0,
            boundsMaxX: 500,
            boundsMaxY: 300,
            topicCount: nodes.length,
            wordCount: nodes.length,
          };
        }

        mockIPC((cmd, args) => {
          if (cmd === 'compute_mindmap_layout') {
            return buildLayout(args.sheet);
          }
          return null;
        });

        const initialSheet = newSheet('Root');
        const child = newTopic('Child Node');
        child.id = 'child-1';
        initialSheet.root.id = 'root-1';
        initialSheet.root.children.push(child);
        const initialBook = {
          sheets: [initialSheet],
          resources: {},
          metadata: { activeSheetId: initialSheet.id },
          manifest: {},
        };

        function App() {
          const [book, setBook] = useState(initialBook);
          const [sel, setSel] = useState(null);
          const [annOpen, setAnnOpen] = useState(false);
          const [filterOpen, setFilterOpen] = useState(false);
          const [annCloses, setAnnCloses] = useState(0);
          const [filterCloses, setFilterCloses] = useState(0);
          return (
            <div style={{ width: 1080, height: 680, display: 'flex', flexDirection: 'column' }}>
              <div style={{ padding: 4 }}>
                <span data-test="sel-id">{sel ?? ''}</span>
                <span data-test="topic-count">{book.sheets[0].root.children.length}</span>
                <span data-test="ann-closes">{annCloses}</span>
                <span data-test="filter-closes">{filterCloses}</span>
                <button type="button" data-test="open-ann" onClick={() => setAnnOpen(true)}>Ann</button>
                <button type="button" data-test="open-filter" onClick={() => setFilterOpen(true)}>Filter</button>
              </div>
              <div style={{ flex: 1, minHeight: 0, height: 620, position: 'relative' }}>
                <WorkbookEditor
                  workbook={book}
                  onChange={setBook}
                  onSelectionChange={id => setSel(id)}
                />
                {annOpen && (
                  <MapAnnotations
                    sheet={book.sheets[0]}
                    selectedIds={['root-1']}
                    onEdit={() => {}}
                    onClose={() => { setAnnCloses(c => c + 1); setAnnOpen(false); }}
                  />
                )}
                {filterOpen && (
                  <MapFilter
                    filter={{
                      tags: [],
                      mounted: [],
                      loading: false,
                      error: '',
                      hasCriteria: false,
                      enabled: false,
                      setEnabled: () => {},
                      criteria: { tags: [], documents: [], colors: [], withComments: false, withCloze: false },
                      setCriteria: () => {},
                      reset: () => {},
                      retry: () => {},
                      count: 1,
                    }}
                    onClose={() => { setFilterCloses(c => c + 1); setFilterOpen(false); }}
                  />
                )}
              </div>
            </div>
          );
        }

        const container = document.createElement('div');
        container.id = 'app';
        document.body.appendChild(container);
        flushSync(() => {
          createRoot(container).render(<App />);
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
  await page.waitForSelector("canvas.gs-canvas", { timeout: 3000 }).catch(async err => {
    const html = await page.evaluate(() => document.body.innerHTML);
    throw new Error(`${err.message}\nHTML:\n${html}`);
  });
  await page.waitForSelector('.gs-hud button[aria-label="Zoom In"]', { timeout: 3000 });

  // 1. Click Zoom + and verify canvas regains focus so ArrowRight navigates from root-1 to child-1.
  await page.locator('.gs-hud button[aria-label="Zoom In"]').click();
  const canvasFocused = await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas"));
  assert.equal(canvasFocused, true, "Zoom + must return focus to canvas");

  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  // 2. Delete child-1 with Backspace, then undo synchronously with Meta+z.
  await page.keyboard.press("Backspace");
  await page.waitForFunction(() => document.querySelector('[data-test="topic-count"]')?.textContent === "0", null, { timeout: 3000 });

  // Even if focus moved onto a toolbar button, Meta+z must undo the node deletion!
  await page.evaluate(() => {
    window.__kd = [];
    document.querySelector(".mm-workspace")?.addEventListener("keydown", e => {
      window.__kd.push({ key: e.key, code: e.code, meta: e.metaKey, ctrl: e.ctrlKey, defaultPrevented: e.defaultPrevented, target: e.target?.tagName });
    }, true);
  });
  await page.locator('.mm-bar button[aria-label="Find topics"]').focus();
  await page.keyboard.press("Meta+z");
  await page.waitForFunction(() => document.querySelector('[data-test="topic-count"]')?.textContent === "1", null, { timeout: 3000 }).catch(async err => {
    const kd = await page.evaluate(() => ({ kd: window.__kd, active: document.activeElement?.tagName, undoDisabled: document.querySelector('.mm-bar button[aria-label="Undo"]')?.hasAttribute("disabled") }));
    throw new Error(`${err.message}\nDebug: ${JSON.stringify(kd)}`);
  });

  // 3. R1-09: MapAnnotations IME Escape + cancel within grace window must NOT close dialog.
  await page.locator('[data-test="open-ann"]').click();
  await page.waitForSelector("dialog.ma-dialog[open]");
  await page.evaluate(() => {
    const dlg = document.querySelector("dialog.ma-dialog");
    const input = dlg.querySelector("input");
    input.focus();
    input.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true, data: "zhong" }));
    input.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", keyCode: 229, bubbles: true, cancelable: true }));
    input.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true, data: "中" }));
    dlg.dispatchEvent(new Event("cancel", { cancelable: true }));
  });
  assert.equal(await page.locator("dialog.ma-dialog[open]").count(), 1);
  assert.equal(await page.locator('[data-test="ann-closes"]').textContent(), "0");

  // After grace window passes (>120ms), normal Escape closes MapAnnotations.
  await page.waitForTimeout(150);
  await page.keyboard.press("Escape");
  assert.equal(await page.locator("dialog.ma-dialog[open]").count(), 0);
  assert.equal(await page.locator('[data-test="ann-closes"]').textContent(), "1");

  // 4. R1-09: MapFilter IME Escape (keyCode 229) must NOT close MapFilter, normal Escape closes it.
  await page.locator('[data-test="open-filter"]').click();
  await page.waitForSelector("#map-filter-panel");
  await page.evaluate(() => {
    const panel = document.getElementById("map-filter-panel");
    panel.focus();
    panel.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", keyCode: 229, bubbles: true, cancelable: true }));
  });
  assert.equal(await page.locator("#map-filter-panel").count(), 1);
  await page.keyboard.press("Escape");
  assert.equal(await page.locator("#map-filter-panel").count(), 0);

  // 5. FE-10: Clicking toolbar Sibling / Child placement toggles restores focus to MindMap canvas.
  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });

  await page.locator('[data-control-id="mindmap.toolbar.placementChild"]').click();
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Clicking placementChild must restore focus to canvas",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });

  await page.locator('[data-control-id="mindmap.toolbar.placementSibling"]').click();
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Clicking placementSibling must restore focus to canvas",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  // 6. R4-FE-2: Suspend requestAnimationFrame (matching headless/background WKWebView) and verify toolbar clicks return canvas focus synchronously.
  await page.evaluate(() => {
    window.__origRaf = window.requestAnimationFrame;
    window.requestAnimationFrame = () => 999999;
  });

  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });
  await page.locator('.mm-bar .mm-toolbar-annotations button[aria-label="Summary"]').click();
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Clicking Summary must synchronously restore focus to canvas even when rAF is suspended",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });
  await page.locator('.mm-bar .mm-toolbar-annotations button[aria-label="Boundary"]').click();
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Clicking Boundary must synchronously restore focus to canvas even when rAF is suspended",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  // 7. R4-FE-2: Undo, Redo, and Format inspector toolbar buttons restore canvas focus synchronously with rAF suspended.
  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });
  await page.locator('.mm-bar .mm-toolbar-history button[aria-label="Undo"]').click();
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Clicking Undo must synchronously restore focus to canvas even when rAF is suspended",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });
  await page.locator('.mm-bar .mm-toolbar-history button[aria-label="Redo"]').click();
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Clicking Redo must synchronously restore focus to canvas even when rAF is suspended",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });
  await page.locator('.mm-bar button[aria-label="Format inspector"]').click();
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Clicking Format inspector must synchronously restore focus to canvas even when rAF is suspended",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  // 8. R4-FE-2: Unmounting toolbar button (Exit focus) returns focus to canvas on both mouse click and keyboard Enter with rAF suspended.
  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });
  await page.keyboard.press("Meta+;");
  const exitFocusBtn = page.locator('.mm-bar button', { hasText: "Exit focus" });
  await exitFocusBtn.waitFor({ timeout: 3000 });
  await exitFocusBtn.click();
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Mouse-clicking Exit focus must synchronously restore focus to canvas",
  );
  await page.waitForTimeout(20);
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Focus must remain on canvas after Exit focus unmounts",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  await page.keyboard.press("ArrowLeft");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "root-1", null, { timeout: 3000 });
  await page.keyboard.press("Meta+;");
  await exitFocusBtn.waitFor({ timeout: 3000 });
  await exitFocusBtn.focus();
  await page.keyboard.press("Enter");
  await exitFocusBtn.waitFor({ state: "detached", timeout: 3000 });
  assert.equal(
    await page.evaluate(() => document.activeElement?.classList.contains("gs-canvas")),
    true,
    "Keyboard-activating unmounting Exit focus must synchronously restore focus to canvas without rAF or macrotask race",
  );
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => document.querySelector('[data-test="sel-id"]')?.textContent === "child-1", null, { timeout: 3000 });

  await page.evaluate(() => {
    if (window.__origRaf) window.requestAnimationFrame = window.__origRaf;
  });
});

test("FE-15 & FE-11: Outline graphic excerpt fallback and ReaderExcerptMenu lower-page flip without footer overlap", {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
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
        import { useRef, useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { mockWindows, mockIPC } from '@tauri-apps/api/mocks';
        import { OutlineView } from './OutlineAndTasks';
        import { ReaderExcerptMenu } from '../reader/ReaderExcerptMenu';
        import { TocToMindMapDialog } from '../study/TocToMindMapDialog';
        import { api } from '../../api/tauri';
        import { newSheet, newTopic } from './workbookEditing';
        import { detailKey } from '../study/StudyCardModel';
        import { useAexusStore } from '../../store/useAexusStore';
        import editorCss from './editor.css';
        import outlineCss from './OutlineStudyPanels.css';
        import menuCss from '../reader/ReaderExcerptMenu.css';

        const style = document.createElement('style');
        style.textContent = editorCss + '\\n' + outlineCss + '\\n' + menuCss + '\\nhtml,body,#app{height:100%;margin:0}';
        document.head.appendChild(style);

        mockWindows('main');
        mockIPC(() => null);
        api.getEffectiveToc = async () => [{ id: 'ch1', title: '第一章', pageIndex: 0, level: 0, children: [] }];
        const docLa = { id: 'doc-la', title: '线性代数讲义', filePath: '/tmp/la.pdf', path: '/tmp/la.pdf', format: 'pdf', pageCount: 20, currentPage: 0, readingProgress: 0, fileSize: 100, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, createdAt: 0, updatedAt: 0, isTrashed: false };
        useAexusStore.setState({
          platform: 'macos',
          settings: { language: 'zh' },
          documents: [docLa],
        });

        const sheet = newSheet('Study Root');
        sheet.root.id = 'root-outline';

        const graphicWithSource = newTopic('');
        graphicWithSource.id = 'graphic-src';
        graphicWithSource.extras[detailKey] = { imagePath: 'img/lasso-1.png', documentID: 'doc-la', pageIndex: 2 };

        const graphicDocNoPage = newTopic('');
        graphicDocNoPage.id = 'graphic-doc-nopage';
        graphicDocNoPage.extras[detailKey] = { imagePath: 'img/lasso-2.png', documentID: 'doc-la' };

        const graphicNoSource = newTopic('');
        graphicNoSource.id = 'graphic-bare';
        graphicNoSource.image = { src: 'xap:resources/clip.png' };

        const emptyText = newTopic('');
        emptyText.id = 'empty-plain';

        sheet.root.children.push(graphicWithSource, graphicDocNoPage, graphicNoSource, emptyText);

        function Harness() {
          const [open, setOpen] = useState(false);
          const [tocOpen, setTocOpen] = useState(false);
          const [lang, setLang] = useState('zh');
          const triggerRef = useRef<HTMLButtonElement | null>(null);
          const beforeMargin = Array.from({ length: 5 }, (_, i) => ({ id: 'before-' + i, title: '操作 ' + (i + 1), run: () => {} }));
          const afterMargin = Array.from({ length: 5 }, (_, i) => ({ id: 'after-' + i, title: '扩展 ' + (i + 1), run: () => {} }));
          const finalActions = [
            { id: 'copy', title: '复制摘录', run: () => {} },
            { id: 'clear', title: '清除选区', run: () => {} },
            { id: 'delete', title: '删除摘录', destructive: true, run: () => {} },
          ];
          return (
            <div style={{ display: 'flex', height: '100vh', width: '100vw' }}>
              <div style={{ width: 460, height: '100%', overflow: 'auto' }}>
                <button
                  type="button"
                  data-test="open-toc-dialog"
                  onClick={() => setTocOpen(true)}
                >TOC</button>
                <button
                  type="button"
                  data-test="switch-en"
                  onClick={() => {
                    useAexusStore.setState({ settings: { language: 'en' } });
                    setLang('en');
                  }}
                >EN ({lang})</button>
                <OutlineView
                  sheet={sheet}
                  selectedTopicId="root-outline"
                  clipboardOwner={{ id: 'test', active: () => true }}
                  onSelect={() => {}}
                  onRename={() => {}}
                  onAddChild={() => {}}
                  onToggleCollapse={() => {}}
                />
              </div>
              <div className="ar-reader" style={{ flex: 1, display: 'flex', flexDirection: 'column', height: '100%' }}>
                <div className="ar-reader-scroll" style={{ flex: '1 1 0', position: 'relative', overflow: 'auto' }}>
                  <div
                    className="ar-excerpt-hud"
                    style={{ position: 'absolute', left: 320, top: 560, width: 220, height: 36, display: 'flex', alignItems: 'center', justifyContent: 'flex-end' }}
                  >
                    <button
                      ref={triggerRef}
                      type="button"
                      data-test="hud-more"
                      style={{ width: 28, height: 28 }}
                      onClick={() => setOpen(v => !v)}
                    >...</button>
                  </div>
                </div>
                <div className="ar-reader-footer" style={{ flex: 'none', height: 52 }}>1 / 6</div>
                {open && (
                  <ReaderExcerptMenu
                    id="test-excerpt-menu"
                    anchor={triggerRef}
                    existing={true}
                    beforeMargin={beforeMargin}
                    afterMargin={afterMargin}
                    finalActions={finalActions}
                    margin="none"
                    onMargin={() => {}}
                    busy={false}
                    onClose={() => setOpen(false)}
                  />
                )}
              </div>
              {tocOpen && (
                <TocToMindMapDialog
                  studySetID="study-1"
                  studyTitle="Study"
                  documents={[docLa]}
                  initialDocumentId="doc-la"
                  activeSheet={sheet}
                  selectedTopic={{ id: graphicWithSource.id, title: graphicWithSource.title, isRoot: false }}
                  onImport={async () => 0}
                  onClose={() => setTocOpen(false)}
                />
              )}
            </div>
          );
        }

        const container = document.createElement('div');
        container.id = 'app';
        document.body.appendChild(container);
        flushSync(() => {
          createRoot(container).render(<Harness />);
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
  await page.waitForSelector('[data-topic-id="graphic-src"]', { timeout: 3000 });

  // FE-15 (zh): Graphic excerpt with source shows doc title + 1-based page & image icon, never bare 未命名.
  const zhSrcLabel = await page.locator('[data-topic-id="graphic-src"] .mm-tree-line strong').textContent();
  assert.equal(zhSrcLabel, "区域摘录 · 线性代数讲义 · p.3");
  assert.equal(await page.locator('[data-topic-id="graphic-src"] .mm-tree-line svg').count(), 1);

  // R3: Graphic excerpt with documentID set but NO pageIndex renders no fabricated p.1.
  const zhNoPageLabel = await page.locator('[data-topic-id="graphic-doc-nopage"] .mm-tree-line strong').textContent();
  assert.equal(zhNoPageLabel, "区域摘录 · 线性代数讲义");
  assert.doesNotMatch(zhNoPageLabel, /p\.1\b/);

  const zhBareLabel = await page.locator('[data-topic-id="graphic-bare"] .mm-tree-line strong').textContent();
  assert.equal(zhBareLabel, "图片摘录");
  assert.equal(await page.locator('[data-topic-id="graphic-bare"] .mm-tree-line svg').count(), 1);

  const zhPlainLabel = await page.locator('[data-topic-id="empty-plain"] .mm-tree-line strong').textContent();
  assert.equal(zhPlainLabel, "未命名");

  // R3: TocToMindMapDialog with untitled graphic-excerpt selectedTopic renders 挂到「区域摘录 (never empty 「」).
  await page.locator('[data-test="open-toc-dialog"]').click();
  await page.waitForSelector('.toc-map-target-toggle button.active', { timeout: 3000 });
  const tocTargetText = await page.locator('.toc-map-target-toggle button.active').textContent();
  assert.ok(tocTargetText?.includes("挂到「区域摘录"), `expected 挂到「区域摘录..., got ${tocTargetText}`);
  assert.ok(!tocTargetText?.includes("「」"), `must never render empty 「」, got ${tocTargetText}`);
  await page.locator('.toc-map-cancel-btn').click();
  await page.waitForSelector('.toc-map-dialog', { state: 'detached', timeout: 3000 });

  // FE-15 (en): Switching language updates fallback labels to English.
  await page.locator('[data-test="switch-en"]').click();
  await page.waitForFunction(
    () => document.querySelector('[data-topic-id="graphic-src"] .mm-tree-line strong')?.textContent === "Graphic excerpt · 线性代数讲义 · p.3",
    null,
    { timeout: 3000 },
  );
  assert.equal(
    await page.locator('[data-topic-id="graphic-doc-nopage"] .mm-tree-line strong').textContent(),
    "Graphic excerpt · 线性代数讲义",
  );
  assert.equal(
    await page.locator('[data-topic-id="graphic-bare"] .mm-tree-line strong').textContent(),
    "Image excerpt",
  );

  // FE-11: Opening ... menu on lower-page HUD flips above, stays clear of .ar-reader-footer, and keeps 删除摘录 unclipped.
  await page.locator('[data-test="hud-more"]').click();
  await page.waitForSelector('#test-excerpt-menu[data-below="false"]', { timeout: 3000 });

  const metrics = await page.evaluate(() => {
    const menu = document.getElementById("test-excerpt-menu");
    const scroller = menu?.querySelector(".ar-excerpt-menu-scroll");
    const hud = document.querySelector(".ar-excerpt-hud");
    const footer = document.querySelector(".ar-reader-footer");
    const scroll = document.querySelector(".ar-reader-scroll");
    const delBtn = menu?.querySelector('[data-excerpt-menu-action="delete"]');
    return {
      menu: menu?.getBoundingClientRect().toJSON(),
      hud: hud?.getBoundingClientRect().toJSON(),
      footer: footer?.getBoundingClientRect().toJSON(),
      scroll: scroll?.getBoundingClientRect().toJSON(),
      del: delBtn?.getBoundingClientRect().toJSON(),
      scrollHeight: scroller?.scrollHeight ?? 0,
      clientHeight: scroller?.clientHeight ?? 0,
    };
  });

  assert.ok(metrics.menu && metrics.hud && metrics.footer && metrics.scroll && metrics.del, "All menu geometry rects must exist");
  assert.ok(metrics.menu.bottom <= metrics.hud.top, `Menu must sit above HUD (menu.bottom=${metrics.menu.bottom}, hud.top=${metrics.hud.top})`);
  assert.ok(metrics.menu.bottom <= metrics.footer.top, `Menu must not overlap footer (menu.bottom=${metrics.menu.bottom}, footer.top=${metrics.footer.top})`);
  assert.ok(metrics.menu.top >= metrics.scroll.top, `Menu top must stay inside scroll viewport (menu.top=${metrics.menu.top}, scroll.top=${metrics.scroll.top})`);
  assert.ok(metrics.del.bottom <= metrics.menu.bottom + 1, `删除摘录 must be unclipped (del.bottom=${metrics.del.bottom}, menu.bottom=${metrics.menu.bottom})`);
  assert.ok(metrics.scrollHeight <= metrics.clientHeight + 2, `All 13 actions must fit without vertical clipping (scrollHeight=${metrics.scrollHeight}, clientHeight=${metrics.clientHeight})`);
});
