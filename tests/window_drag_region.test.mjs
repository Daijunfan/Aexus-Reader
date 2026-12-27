import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const root = join(import.meta.dirname, '..');
const { outputFiles } = buildSync({
  entryPoints: [join(root, 'src/utils/windowDragRegion.ts')],
  format: 'esm',
  bundle: true,
  write: false,
});
const { classifyWindowDragTarget, WINDOW_DRAG_INTERACTIVE_SELECTOR } =
  await import('data:text/javascript;base64,' + Buffer.from(outputFiles[0].contents).toString('base64'));

function mockElement({ attrs = {}, matches = {} } = {}) {
  return {
    hasAttribute: (name) => Object.prototype.hasOwnProperty.call(attrs, name),
    closest: (selector) => {
      if (selector === '[data-tauri-drag-region]') return matches.dragRegion ? {} : null;
      if (selector === WINDOW_DRAG_INTERACTIVE_SELECTOR) return matches.interactive ? {} : null;
      return null;
    },
  };
}

test('classifyWindowDragTarget delegates non-interactive descendants inside drag regions without double-firing', () => {
  assert.equal(classifyWindowDragTarget(null), 'none');
  assert.equal(classifyWindowDragTarget(mockElement({ attrs: { 'data-tauri-drag-region': '' }, matches: { dragRegion: true } })), 'native');
  assert.equal(classifyWindowDragTarget(mockElement({ matches: { dragRegion: true } })), 'delegate');
  assert.equal(classifyWindowDragTarget(mockElement({ matches: { dragRegion: true, interactive: true } })), 'none');
  assert.equal(classifyWindowDragTarget(mockElement({ matches: { dragRegion: false, interactive: false } })), 'none');
});

test('App wires global window drag delegator and workspaces annotate header containers', () => {
  const app = readFileSync(join(root, 'src/App.tsx'), 'utf8');
  assert.match(app, /installWindowDragRegion\(\)/);

  const docWs = readFileSync(join(root, 'src/components/reader/DocumentWorkspace.tsx'), 'utf8');
  assert.match(docWs, /<header className=\{"doc-ws-title"[^>]*data-tauri-drag-region>\s*<div data-tauri-drag-region>/);
  assert.match(docWs, /<span className="doc-mode" data-tauri-drag-region>/);

  const reviewWs = readFileSync(join(root, 'src/components/review/ReviewWorkspace.tsx'), 'utf8');
  assert.match(reviewWs, /<div className="rv-tools" data-tauri-drag-region><div data-tauri-drag-region>/);
  assert.match(reviewWs, /<div className="rv-actions" data-tauri-drag-region>/);

  const studyWs = readFileSync(join(root, 'src/components/study/StudyWorkspace.tsx'), 'utf8');
  assert.match(studyWs, /<div className="study-toolbar" data-tauri-drag-region/);
});

test('DocumentWorkspace top bar is draggable across left, center, and right empty zones while buttons stay clickable', async (t) => {
  const chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
  const executablePath = existsSync(chrome) ? chrome : undefined;
  let browser;
  try {
    browser = await chromium.launch({ headless: true, executablePath });
  } catch {
    t.skip('No local Chromium available for DOM hit-test');
    return;
  }
  try {
    const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
    const css = readFileSync(join(root, 'src/components/reader/DocumentWorkspace.css'), 'utf8');
    await page.setContent(`<!doctype html><html><head><style>
      html,body{margin:0;padding:0;width:100%;height:100%;}
      ${css}
    </style></head><body>
      <section class="doc-ws">
        <header class="doc-ws-title mac" data-tauri-drag-region>
          <div data-tauri-drag-region>
            <button id="btn-sidebar" class="doc-icon"><svg width="18" height="18"><rect width="18" height="18"/></svg></button>
            <button id="btn-home" class="doc-icon"><svg width="18" height="18"><rect width="18" height="18"/></svg></button>
            <span id="badge-mode" class="doc-mode" data-tauri-drag-region>文档</span>
          </div>
          <strong id="doc-title" data-tauri-drag-region>矩阵论复习题61题</strong>
          <button id="btn-attach" class="doc-text-btn"><svg width="14" height="14"><rect width="14" height="14"/></svg>加入学习集</button>
        </header>
      </section>
    </body></html>`);

    const probe = await page.evaluate((interactiveSelector) => {
      const classify = (el) => {
        if (!el) return 'none';
        if (el.hasAttribute('data-tauri-drag-region')) return 'native';
        if (el.closest(interactiveSelector)) return 'none';
        if (el.closest('[data-tauri-drag-region]')) return 'delegate';
        return 'none';
      };
      const rect = (id) => document.getElementById(id).getBoundingClientRect();
      const badge = rect('badge-mode');
      const title = rect('doc-title');
      const attach = rect('btn-attach');
      const sidebar = rect('btn-sidebar');
      const home = rect('btn-home');

      const sampleAt = (x, y) => {
        const el = document.elementFromPoint(x, y);
        return { tag: el?.tagName, id: el?.id || '', kind: classify(el) };
      };
      // Sweep 5 points across the left empty zone between badge and title
      const leftEmpty = [];
      for (let i = 1; i <= 5; i++) {
        const x = badge.right + ((title.left - badge.right) * i) / 6;
        leftEmpty.push(sampleAt(x, 16));
      }
      // Sweep 5 points across the right empty zone between title and attach button
      const rightEmpty = [];
      for (let i = 1; i <= 5; i++) {
        const x = title.right + ((attach.left - title.right) * i) / 6;
        rightEmpty.push(sampleAt(x, 16));
      }
      return {
        leftGapWidth: title.left - badge.right,
        rightGapWidth: attach.left - title.right,
        leftEmpty,
        rightEmpty,
        badge: sampleAt((badge.left + badge.right) / 2, 16),
        title: sampleAt((title.left + title.right) / 2, 16),
        trafficLightZone: sampleAt(40, 16),
        sidebarBtn: sampleAt((sidebar.left + sidebar.right) / 2, 16),
        homeBtn: sampleAt((home.left + home.right) / 2, 16),
        attachBtn: sampleAt((attach.left + attach.right) / 2, 16),
      };
    }, WINDOW_DRAG_INTERACTIVE_SELECTOR);

    assert.ok(probe.leftGapWidth > 200, `Expected wide left gap, got ${probe.leftGapWidth}`);
    assert.ok(probe.rightGapWidth > 200, `Expected wide right gap, got ${probe.rightGapWidth}`);
    for (const pt of probe.leftEmpty) {
      assert.equal(pt.kind, 'native', `Left empty topbar hit must be natively draggable, got ${JSON.stringify(pt)}`);
    }
    for (const pt of probe.rightEmpty) {
      assert.equal(pt.kind, 'native', `Right empty topbar hit must be natively draggable, got ${JSON.stringify(pt)}`);
    }
    assert.equal(probe.badge.kind, 'native');
    assert.equal(probe.title.kind, 'native');
    assert.equal(probe.trafficLightZone.kind, 'native');
    assert.equal(probe.sidebarBtn.kind, 'none');
    assert.equal(probe.homeBtn.kind, 'none');
    assert.equal(probe.attachBtn.kind, 'none');
  } finally {
    await browser.close();
  }
});
