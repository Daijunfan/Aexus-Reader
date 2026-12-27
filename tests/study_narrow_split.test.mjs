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

test("R1-14, R1-28, R1-29: narrow 360px MindMap toolbar fits without clipping, 320px Doc tabs truncate cleanly, no .gs-zoom-flash, Save buttons have primary styling", {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 900, height: 700 } });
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
        import { TaskBoardView } from './OutlineAndTasks';
        import { newSheet, newTopic } from './workbookEditing';
        import { useAexusStore } from '../../store/useAexusStore';
        import themesCss from '../../../contracts/themes.generated.css';
        import tokensCss from '../../styles/tokens.css';
        import editorCss from './editor.css';
        import surfaceCss from './GraphSurface.css';
        import controlsCss from './GraphCanvasControls.css';
        import outlineCss from './OutlineDetail.css';
        import studyCss from '../study/StudyWorkspace.css';

        const style = document.createElement('style');
        style.textContent = themesCss + '\\n' + tokensCss + '\\n' + editorCss + '\\n' + surfaceCss + '\\n' + controlsCss + '\\n' + outlineCss + '\\n' + studyCss + '\\nbody{margin:0}';
        document.head.appendChild(style);
        document.documentElement.dataset.theme = 'lightWhite';
        document.documentElement.lang = 'en';

        mockWindows('main');
        useAexusStore.setState({ settings: { language: 'en' } });
        mockIPC((cmd, args) => {
          if (cmd === 'compute_mindmap_layout') {
            return {
              sheetId: args.sheet.id,
              skeleton: args.sheet.skeleton,
              nodes: [{
                id: args.sheet.root.id, parentId: null, depth: 0, branchIndex: 0, side: 0,
                x: 0, y: 0, width: 120, height: 40, resolvedSkeleton: 'right',
                effectiveFill: '#fff', effectiveBorder: '#ccc', effectiveText: '#111',
                branchColor: '#007aff', collapsed: false, childCount: 0, hasSource: false,
                title: args.sheet.root.title, labels: [], markers: [], notesPreview: '',
                shape: 'rounded', fontSize: 14, bold: true, italic: false, underline: false,
                strikethrough: false, textAlignment: 'left', borderWidth: 1, borderDash: 'solid', fillOpacity: 1,
              }],
              edges: [], boundaries: [], summaries: [], relationships: [], callouts: [],
              boundsMinX: 0, boundsMinY: 0, boundsMaxX: 120, boundsMaxY: 40, topicCount: 1, wordCount: 1,
            };
          }
          return null;
        });

        const sheet = newSheet('Main');
        sheet.root.task = { progress: 50, assignee: 'Alice' };
        const extra = newTopic('Task');
        extra.task = { progress: 0, assignee: 'Bob' };
        sheet.root.children.push(extra);
        const book = { sheets: [sheet], resources: {}, metadata: { activeSheetId: sheet.id }, manifest: {} };

        function App() {
          const [wb, setWb] = useState(book);
          return (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
              <div className="study-shell" style={{ width: 360, height: 320 }}>
                <WorkbookEditor
                  studySetId="study-narrow"
                  workbook={wb}
                  onChange={setWb}
                  onPickExcerpt={() => {}}
                  onPickPlacement={() => {}}
                  onOpenTocImport={() => {}}
                  onSwapPanes={() => {}}
                />
              </div>
              <div className="ar-reader study-doc" style={{ width: 320 }}>
                <div className="study-docbar">
                  <div className="study-doc-tabs" role="tablist">
                    {['Distributed Systems Architecture', 'Attention Is All You Need', 'Database Internals', 'Operating Systems Three Easy Pieces'].map((title, idx) => (
                      <div key={title} className={'study-tab' + (idx === 0 ? ' selected' : '')}>
                        <button role="tab" aria-selected={idx === 0}>
                          <span className="study-tab-preview" aria-hidden="true">
                            <span className="study-tab-preview-lines"><i/><i/><i/></span>
                          </span>
                          <span>{title}</span>
                        </button>
                        <button className="study-tab-close" type="button">×</button>
                      </div>
                    ))}
                  </div>
                </div>
              </div>
              <div style={{ width: 700, height: 320 }}>
                <TaskBoardView sheet={sheet} onToggleTask={() => {}} onEdit={() => {}} />
              </div>
            </div>
          );
        }

        const host = document.createElement('div');
        document.body.appendChild(host);
        flushSync(() => {
          createRoot(host).render(<App />);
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
  await page.waitForSelector(".mm-bar");
  await page.waitForSelector(".gs-hud");

  // 1. R1-14: Narrow 360px MindMap toolbar buttons fit without horizontal clipping.
  const barMetrics = await page.evaluate(() => {
    const bar = document.querySelector(".mm-bar");
    const barRect = bar.getBoundingClientRect();
    const inspectorBtn = bar.querySelector('button[aria-label="Format inspector"]');
    const searchBtn = bar.querySelector('button[aria-label="Find topics"]');
    const moreBtn = bar.querySelector('button[aria-label="More"]');
    return {
      barRight: barRect.right,
      scrollWidth: bar.scrollWidth,
      clientWidth: bar.clientWidth,
      inspectorRight: inspectorBtn.getBoundingClientRect().right,
      searchRight: searchBtn.getBoundingClientRect().right,
      moreRight: moreBtn.getBoundingClientRect().right,
    };
  });
  assert.ok(barMetrics.inspectorRight <= barMetrics.barRight + 1, "Format inspector button must fit inside 360px .mm-bar");
  assert.ok(barMetrics.searchRight <= barMetrics.barRight + 1, "Find topics button must fit inside 360px .mm-bar");
  assert.ok(barMetrics.moreRight <= barMetrics.barRight + 1, "More button must fit inside 360px .mm-bar");
  assert.ok(barMetrics.scrollWidth <= barMetrics.clientWidth + 1, "360px .mm-bar must not overflow horizontally");

  // 2. R1-28: No redundant .gs-zoom-flash pill exists; only .gs-hud .gs-level shows zoom %.
  assert.equal(await page.locator(".gs-zoom-flash").count(), 0);
  assert.equal(await page.locator(".gs-hud .gs-level").count(), 1);

  // 3. R1-14 / FE-5: Narrow 320px Doc tabs (4 tabs with .study-tab-preview) scroll cleanly and keep active tab title >= 96px & close button visible.
  const tabMetrics = await page.evaluate(() => {
    const strip = document.querySelector(".study-doc-tabs");
    const activeSpan = strip.querySelector('.study-tab.selected button[role="tab"] > span:not(.study-tab-preview):not(.study-tab-ref-badge)');
    const activeClose = strip.querySelector('.study-tab.selected .study-tab-close');
    const sRect = strip.getBoundingClientRect();
    const spanRect = activeSpan.getBoundingClientRect();
    const closeRect = activeClose.getBoundingClientRect();
    const stripCs = getComputedStyle(strip);
    const cs = getComputedStyle(activeSpan);
    return {
      scrollWidth: strip.scrollWidth,
      clientWidth: strip.clientWidth,
      stripOverflowX: stripCs.overflowX,
      stripLeft: sRect.left,
      stripRight: sRect.right,
      spanLeft: spanRect.left,
      spanRight: spanRect.right,
      spanWidth: spanRect.width,
      closeLeft: closeRect.left,
      closeRight: closeRect.right,
      closeWidth: closeRect.width,
      textOverflow: cs.textOverflow,
      overflowX: cs.overflowX,
    };
  });
  assert.equal(tabMetrics.stripOverflowX, "auto", ".study-doc-tabs must allow horizontal scrolling");
  assert.ok(tabMetrics.scrollWidth > tabMetrics.clientWidth, "4 tabs in 320px strip should scroll rather than crushing titles");
  assert.ok(tabMetrics.spanWidth >= 96, `active tab title span width must be >= 96px, got ${tabMetrics.spanWidth}`);
  assert.ok(tabMetrics.spanLeft >= tabMetrics.stripLeft - 1 && tabMetrics.spanRight <= tabMetrics.stripRight + 1, "active tab title span must be visible inside .study-doc-tabs");
  assert.ok(tabMetrics.closeWidth > 0, "selected .study-tab-close must have non-zero width");
  assert.ok(
    tabMetrics.closeRight <= tabMetrics.stripRight + 1 && tabMetrics.closeLeft >= tabMetrics.stripLeft - 1,
    `selected .study-tab-close (${tabMetrics.closeLeft}..${tabMetrics.closeRight}) must sit inside .study-doc-tabs (${tabMetrics.stripLeft}..${tabMetrics.stripRight})`,
  );
  assert.equal(tabMetrics.textOverflow, "ellipsis");
  assert.equal(tabMetrics.overflowX, "hidden");

  // 4. R1-29: Task popover Save button has .mm-primary and uses primary-btn-bg/fg.
  await page.locator(".mm-task-detail .mm-tools button").last().click();
  await page.waitForSelector(".mm-task-pop");
  const saveStyle = await page.evaluate(() => {
    const btn = document.querySelector('.mm-task-pop button[type="submit"]');
    const cs = getComputedStyle(btn);
    return { hasClass: btn.classList.contains("mm-primary"), bg: cs.backgroundColor, color: cs.color };
  });
  assert.equal(saveStyle.hasClass, true);
  assert.notEqual(saveStyle.bg, "rgba(0, 0, 0, 0)");
});
