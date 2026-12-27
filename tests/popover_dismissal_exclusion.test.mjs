import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);
const studyDir = join(root, "src/components/study");

function loadPopupHelpers() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `export { computeStudyPopupPosition } from './StudyControls';`,
      resolveDir: studyDir,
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
  new Function("require", "module", outputFiles[0].text)(createRequire(import.meta.url), mod);
  return mod.exports;
}

const { computeStudyPopupPosition } = loadPopupHelpers();

test("R1-24: Study Popup flips above bottom-edge triggers and bounds maxHeight to chosen half", () => {
  const pos = computeStudyPopupPosition({
    anchor: { left: 200, right: 240, top: 650, bottom: 682 },
    boxWidth: 240,
    boxHeight: 260,
    viewportWidth: 1280,
    viewportHeight: 700,
  });
  assert.equal(pos.placement, "above");
  assert.equal(pos.top, 650 - 260 - 4);
  assert.ok(pos.top + 260 <= 650 - 4);

  const below = computeStudyPopupPosition({
    anchor: { left: 200, right: 240, top: 8, bottom: 38 },
    boxWidth: 240,
    boxHeight: 680,
    viewportWidth: 1280,
    viewportHeight: 700,
  });
  assert.equal(below.placement, "below");
  assert.equal(below.top, 42);
  assert.equal(below.maxHeight, 700 - 38 - 4 - 6);
});

const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());

test("R1-08 & R1-24: real MindMapWorkspace + Study Popup + StudyGraphOptions + GraphSurface zoom + ThemePopover mutual dismissal, outside-click, 2nd-click toggle, Escape, and .sp-menu scrolling", {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1240, height: 960 } });
  page.setDefaultTimeout(4000);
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
      resolveDir: studyDir,
      loader: "tsx",
      contents: `
        import { useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { mockWindows, mockIPC } from '@tauri-apps/api/mocks';
        import { Popup } from './StudyControls';
        import { ReaderPopoverMenu } from './StudyPopoverPanels';
        import { ThemePopover } from '../common/ThemePopover';
        import { WorkbookEditor } from '../mindmap/MindMapWorkspace';
        import { StudyGraphOptions } from '../mindmap/StudyGraphOptions';
        import { newSheet } from '../mindmap/workbookEditing';
        import { useAexusStore } from '../../store/useAexusStore';
        import themesCss from '../../../contracts/themes.generated.css';
        import tokensCss from '../../styles/tokens.css';
        import commonCss from '../common/common.css';
        import popupCss from './StudyPopup.css';
        import panelCss from './StudyPopoverPanels.css';
        import editorCss from '../mindmap/editor.css';
        import surfaceCss from '../mindmap/GraphSurface.css';
        import controlsCss from '../mindmap/GraphCanvasControls.css';
        import inspectorCss from '../mindmap/Inspector.css';

        const style = document.createElement('style');
        style.textContent = [
          themesCss, tokensCss, commonCss, popupCss, panelCss,
          editorCss, surfaceCss, controlsCss, inspectorCss,
          'html,body,#app{height:100%;margin:0}'
        ].join('\\n');
        document.head.appendChild(style);
        document.documentElement.dataset.theme = 'lightWhite';

        mockWindows('main');
        useAexusStore.setState({
          platform: 'macos',
          route: { kind: 'study', studySetId: 'study-1' },
          settings: { language: 'en' },
          skeletons: [],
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
                branchColor: '#007aff', collapsed: false, childCount: 0, hasSource: false,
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

        const initialSheet = newSheet('Main');
        const initialBook = {
          sheets: [initialSheet],
          resources: {},
          metadata: { activeSheetId: initialSheet.id },
          manifest: {},
        };

        function Harness() {
          const [book, setBook] = useState(initialBook);
          const [studyMenu, setStudyMenu] = useState(null);
          const [studyAnchor, setStudyAnchor] = useState(null);
          const [studyTrigger, setStudyTrigger] = useState(null);
          const [studyPanel, setStudyPanel] = useState(null);
          const [themeOpen, setThemeOpen] = useState(false);

          const longItems = Array.from({ length: 36 }, (_, i) => ({
            id: 'row-' + i,
            title: i === 35 ? '跳转到指定页码…' : 'Menu Row ' + (i + 1),
            shortcut: i === 35 ? '⌘G' : undefined,
            onClick: () => {},
          }));

          return (
            <div className="study-shell" data-study-set-id="study-1" style={{ width: 1240, height: 960, display: 'flex', flexDirection: 'column' }}>
              <div className="study-toolbar" style={{ display: 'flex', gap: 8, padding: 6 }}>
                <button
                  type="button"
                  data-test="study-more-btn"
                  onClick={e => {
                    const el = e.currentTarget;
                    setStudyTrigger(el);
                    setStudyAnchor(el.getBoundingClientRect());
                    setStudyMenu(prev => prev === 'more' ? null : 'more');
                  }}
                >
                  Study More
                </button>
                <button
                  type="button"
                  data-test="graph-opts-btn"
                  onClick={() => setStudyPanel('mindmap-options-panel')}
                >
                  Graph Options
                </button>
                <button
                  type="button"
                  data-test="theme-btn"
                  data-doc-popover-toggle="true"
                  onClick={() => setThemeOpen(v => !v)}
                >
                  Appearance
                </button>
              </div>
              <div style={{ flex: 1, minHeight: 0, display: 'flex' }}>
                <div style={{ flex: '1 1 65%', minWidth: 0, height: '100%' }}>
                  <WorkbookEditor
                    studySetId="study-1"
                    workbook={book}
                    onChange={setBook}
                    placementOpen={studyMenu === 'placement'}
                    onPickPlacement={(trigger, anchor) => {
                      setStudyTrigger(trigger);
                      setStudyAnchor(anchor ?? trigger.getBoundingClientRect());
                      setStudyMenu(prev => prev === 'placement' ? null : 'placement');
                    }}
                  />
                </div>
                <div className="study-doc" data-test="outside-doc-pane" style={{ flex: '1 1 35%', height: '100%' }}>
                  Document Pane
                </div>
              </div>
              {studyPanel && (
                <StudyGraphOptions
                  panel={studyPanel}
                  workbook={book}
                  sheet={book.sheets[0]}
                  selectedIds={[book.sheets[0].root.id]}
                  grid={false}
                  mode="map"
                  cardOpen={false}
                  onClose={() => setStudyPanel(null)}
                  onPanel={setStudyPanel}
                  onApply={() => true}
                  onNavigate={() => {}}
                  onEditCard={() => {}}
                  onCloseCard={() => {}}
                  onOutline={() => {}}
                  onStyle={() => {}}
                  onLayout={() => {}}
                  onOrganize={() => {}}
                  onGrid={() => {}}
                />
              )}
              {themeOpen && (
                <ThemePopover
                  anchor="right"
                  onClose={() => setThemeOpen(false)}
                  reading={{ colorIndex: 1, continuousPdfSpread: true, markdownPaging: true }}
                />
              )}
              {studyMenu && (
                <Popup
                  key={studyMenu}
                  anchor={studyAnchor}
                  trigger={studyTrigger}
                  label={studyMenu}
                  className="sp-popover"
                  close={() => setStudyMenu(null)}
                >
                  <ReaderPopoverMenu
                    onClose={() => setStudyMenu(null)}
                    sections={[{ id: 's', items: longItems }]}
                  />
                </Popup>
              )}
            </div>
          );
        }

        const root = document.createElement('div');
        root.id = 'app';
        document.body.appendChild(root);
        flushSync(() => {
          createRoot(root).render(<Harness />);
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
  await page.waitForSelector("canvas.gs-canvas", { timeout: 4000 });

  const mmMoreBtn = page.locator('[data-control-id="mindmap.toolbar.more"]');

  // 1. Real MindMap 更多 opens .mm-more-menu; clicking outside .mm-workspace (.study-doc) closes it.
  await mmMoreBtn.click();
  await page.waitForSelector(".mm-more-menu", { timeout: 4000 });
  await page.locator('[data-test="outside-doc-pane"]').click();
  assert.equal(await page.locator(".mm-more-menu").count(), 0, "clicking outside .mm-workspace must dismiss .mm-more-menu");

  // 2. 2nd-click toggle on MindMap 更多 closes .mm-more-menu cleanly (no .mm-dismiss interception).
  await mmMoreBtn.click();
  await page.waitForSelector(".mm-more-menu", { timeout: 4000 });
  await mmMoreBtn.click();
  assert.equal(await page.locator(".mm-more-menu").count(), 0, "2nd-click on MindMap More must toggle .mm-more-menu closed");

  // 3. Open Study More -> verify .sp-menu fits within .study-popup and last row scrolls into view without clipping.
  await page.locator('[data-test="study-more-btn"]').click();
  await page.waitForSelector(".study-popup .sp-menu", { timeout: 4000 });
  const menuCheck = await page.evaluate(() => {
    const popup = document.querySelector(".study-popup");
    const menu = document.querySelector(".sp-menu");
    const last = Array.from(menu.querySelectorAll(".sp-menu-row")).at(-1);
    last.scrollIntoView();
    const pRect = popup.getBoundingClientRect();
    const lRect = last.getBoundingClientRect();
    return {
      popupBottom: pRect.bottom,
      viewportHeight: window.innerHeight,
      lastText: last.textContent,
      lastBottom: lRect.bottom,
    };
  });
  assert.ok(menuCheck.popupBottom <= menuCheck.viewportHeight - 5);
  assert.ok(menuCheck.lastBottom <= menuCheck.popupBottom + 1);
  assert.match(menuCheck.lastText, /跳转到指定页码/);

  // 4. Mutual exclusion across Study Popup -> MindMap 更多 -> Graph Zoom -> FormatInspector -> StudyGraphOptions.
  await mmMoreBtn.click();
  await page.waitForSelector(".mm-more-menu", { timeout: 4000 });
  assert.equal(await page.locator(".study-popup").count(), 0);

  await page.locator(".gs-level").click();
  await page.waitForSelector(".gs-zoom", { timeout: 4000 });
  assert.equal(await page.locator(".mm-more-menu").count(), 0);

  await page.locator('.mm-bar button[aria-label="Format inspector"]').click();
  await page.waitForSelector(".mi-panel", { timeout: 4000 });
  assert.equal(await page.locator(".gs-zoom").count(), 0);

  await page.locator('[data-test="graph-opts-btn"]').click();
  await page.waitForSelector("[data-study-graph-panel]", { timeout: 4000 });
  assert.equal(await page.locator(".mi-panel").count(), 0);

  // Escape from .study-toolbar closes StudyGraphOptions.
  await page.locator('[data-test="study-more-btn"]').focus();
  await page.keyboard.press("Escape");
  assert.equal(await page.locator("[data-study-graph-panel]").count(), 0);

  // 5. 2nd-click on excerptPlacementMenu toggles Popup closed; Escape closes Popup.
  const placementBtn = page.locator('[data-control-id="mindmap.toolbar.excerptPlacementMenu"]');
  await placementBtn.click();
  await page.waitForSelector(".study-popup", { timeout: 4000 });
  await placementBtn.click();
  assert.equal(await page.locator(".study-popup").count(), 0);

  await placementBtn.click();
  await page.waitForSelector(".study-popup", { timeout: 4000 });
  await page.keyboard.press("Escape");
  assert.equal(await page.locator(".study-popup").count(), 0);

  // 6. ThemePopover outside-click & Escape dismissal.
  await page.locator('[data-test="theme-btn"]').click();
  await page.waitForSelector("dialog.ax-theme-right[open]", { timeout: 4000 });
  await page.locator('[data-test="outside-doc-pane"]').click();
  assert.equal(await page.locator("dialog.ax-theme-right[open]").count(), 0);

  await page.locator('[data-test="theme-btn"]').click();
  await page.waitForSelector("dialog.ax-theme-right[open]", { timeout: 4000 });
  await page.keyboard.press("Escape");
  assert.equal(await page.locator("dialog.ax-theme-right[open]").count(), 0);
});
