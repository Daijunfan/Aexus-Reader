import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const mindmapDir = join(import.meta.dirname, '../src/components/mindmap');
const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless Chromium tests',
};

function makeBundle(contents) {
  const polyfill = `
    if (typeof Crypto !== 'undefined' && !Crypto.prototype.randomUUID) {
      Object.defineProperty(Crypto.prototype, 'randomUUID', {
        configurable: true,
        value: () => '00000000-0000-4000-8000-' + Math.random().toString(16).slice(2, 14).padEnd(12, '0'),
      });
    }
  `;
  return buildSync({
    bundle: true,
    write: false,
    format: 'iife',
    jsx: 'automatic',
    loader: { '.css': 'empty' },
    external: ['node:worker_threads'],
    define: { 'process.env.NODE_ENV': '"production"' },
    stdin: {
      resolveDir: mindmapDir,
      loader: 'tsx',
      contents: polyfill + '\n' + contents,
    },
  }).outputFiles[0].text;
}

test('MindMap 30-palette theme gallery renders all 30 non-legacy themes, filters by category & search, and shows dark badge + 6-dot strip', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1100, height: 800 } });
  page.setDefaultTimeout(6000);
  const pageErrors = [];
  page.on('pageerror', err => pageErrors.push(String(err)));

  const code = makeBundle(`
    import { createRoot } from 'react-dom/client';
    import { useState } from 'react';
    import { MapSettings, useNativeThemeCatalog, identifiedThemeFor, themeCategoryOf, isDarkPalette } from './InspectorMap';
    import { newSheet } from './workbookEditing';
    import { api } from '../../api/tauri';
    import { useAexusStore } from '../../store/useAexusStore';

    const cats = ['classic', 'academic', 'nature', 'vibrant', 'dark'];
    const mockThemes = Array.from({ length: 30 }, (_, i) => {
      const cat = cats[i % cats.length];
      const dark = cat === 'dark';
      return {
        id: 'palette-' + String(i + 1).padStart(2, '0'),
        nameZh: '配色' + (i + 1) + (dark ? '暗夜' : ''),
        nameEn: 'Palette ' + (i + 1) + ' ' + cat,
        rootFill: dark ? '#38BDF8' : '#2563EB',
        rainbow: ['#2563EB', '#10B981', '#F59E0B', '#EC4899', '#8B5CF6', '#06B6D4'],
        category: cat,
        isDark: dark,
        isLegacy: false,
        defaultTapered: i % 2 === 0,
        defaultShadow: i % 3 === 0,
        usesSolidMainTopics: i % 4 === 0,
        rootShape: i % 2 === 0 ? 'rounded' : 'pill',
        mainShape: 'rounded',
        subtopicShape: i % 2 === 0 ? 'underline' : 'rounded',
        lightCanvasBg: dark ? '#0F172A' : '#FFFFFF',
      };
    });
    mockThemes.push(
      { id: 'legacy-old-1', nameZh: '旧主题1', nameEn: 'Legacy 1', rootFill: '#111111', rainbow: ['#111111'], isLegacy: true, lightCanvasBg: '#FFFFFF' },
      { id: 'legacy-old-2', nameZh: '旧主题2', nameEn: 'Legacy 2', rootFill: '#222222', rainbow: ['#222222'], isLegacy: true, lightCanvasBg: '#FFFFFF' },
    );

    api.getLiveCodeTemplates = async () => ({ templates: [], themes: mockThemes });
    window.__helpers = { identifiedThemeFor, themeCategoryOf, isDarkPalette };
    window.__appliedThemes = [];

    function Harness() {
      const catalog = useNativeThemeCatalog();
      const [sheet, setSheet] = useState(() => ({ ...newSheet('Demo'), theme: 'palette-01' }));
      return (
        <div className="mm-workspace">
          <aside className="mi-panel" data-placement="inline">
            <div className="mi-scroll">
              <MapSettings
                sheet={sheet}
                catalog={catalog}
                themesOnly
                update={patch => {
                  if (patch.theme) window.__appliedThemes.push(patch.theme);
                  setSheet(prev => ({ ...prev, ...patch }));
                }}
              />
            </div>
          </aside>
        </div>
      );
    }

    useAexusStore.setState({ language: 'zh' });
    createRoot(document.getElementById('root')).render(<Harness />);
  `);

  await page.setContent('<div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(mindmapDir, 'Inspector.css'), 'utf8') });
  await page.addScriptTag({ content: code });

  await page.locator('[data-theme-id="palette-30"]').waitFor();

  const initial = await page.evaluate(() => {
    const cards = [...document.querySelectorAll('.mi-palettes [data-theme-id]')];
    const ids = cards.map(el => el.getAttribute('data-theme-id'));
    const darkBadges = cards.filter(el => el.querySelector('.mi-card-dark-badge')).length;
    const dots = document.querySelectorAll('.mi-theme-dots .mi-theme-dot').length;
    const meta = document.querySelector('.mi-section-meta')?.textContent ?? '';
    const selects = document.querySelectorAll('select').length;
    const fallbackDark = window.__helpers.isDarkPalette({ id: 'x', nameZh: 'X', nameEn: 'X', rootFill: '#fff', rainbow: [], lightCanvasBg: '#10141C' });
    const fallbackCat = window.__helpers.themeCategoryOf({ id: 'x', nameZh: 'X', nameEn: 'X', rootFill: '#fff', rainbow: [], lightCanvasBg: '#10141C' });
    return { count: ids.length, hasLegacy: ids.some(id => id.startsWith('legacy')), darkBadges, dots, meta, selects, fallbackDark, fallbackCat };
  });

  assert.equal(initial.count, 30, 'all 30 non-legacy palettes must render');
  assert.equal(initial.hasLegacy, false, 'legacy palettes must be filtered out');
  assert.equal(initial.darkBadges, 6, 'all 6 dark palettes must render moon badge');
  assert.equal(initial.dots, 6, 'active theme 6-dot rainbow strip must render');
  assert.match(initial.meta, /30 套配色/, 'section header meta must show palette count');
  assert.equal(initial.selects, 0, 'zero <select> elements in theme gallery');
  assert.equal(initial.fallbackDark, true);
  assert.equal(initial.fallbackCat, 'dark');

  // Filter by dark category pill
  await page.locator('[data-control-id="mindmap.inspector.themeCategory.dark"]').click();
  assert.equal(await page.locator('.mi-palettes [data-theme-id]').count(), 6);

  // Back to all, then search by English name / ID
  await page.locator('[data-control-id="mindmap.inspector.themeCategory.all"]').click();
  assert.equal(await page.locator('.mi-palettes [data-theme-id]').count(), 30);

  await page.locator('[data-control-id="mindmap.inspector.themeSearch"]').fill('palette-17');
  assert.equal(await page.locator('.mi-palettes [data-theme-id]').count(), 1);
  await page.locator('[data-theme-id="palette-17"]').click();
  const applied = await page.evaluate(() => window.__appliedThemes);
  assert.deepEqual(applied, ['palette-17']);
});

test('MindMapReviewPopover + useStudyReviewMembership handle scope, deck creation, IME Escape guard, add/study/remove flows', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1100, height: 800 } });
  page.setDefaultTimeout(6000);
  const pageErrors = [];
  page.on('pageerror', err => pageErrors.push(String(err)));

  const code = makeBundle(`
    import { createRoot } from 'react-dom/client';
    import { useState } from 'react';
    import {
      MindMapReviewPopover,
      useStudyReviewMembership,
      notifyReviewMembershipChanged,
      collectTargetNodeIds,
    } from './MindMapReviewPopover';
    import { newSheet, newTopic } from './workbookEditing';
    import { api } from '../../api/tauri';
    import { useAexusStore } from '../../store/useAexusStore';

    const sheet = newSheet('Biology');
    const branch = newTopic('Cell Cycle');
    branch.id = 'n-branch';
    const childA = newTopic('Mitosis');
    childA.id = 'n-child-a';
    const childB = newTopic('Meiosis');
    childB.id = 'n-child-b';
    branch.children.push(childA, childB);
    sheet.root.children.push(branch);

    window.__unitIdsSingle = collectTargetNodeIds(sheet, ['n-branch'], false);
    window.__unitIdsBranch = collectTargetNodeIds(sheet, ['n-branch'], true);
    window.__calls = { membership: 0, flush: 0, add: [], remove: [], done: [], closed: 0 };

    api.getStudyReviewMembership = async () => {
      window.__calls.membership += 1;
      return {
        decks: ['Biology Core', 'Exam Prep'],
        nodes: [
          { nodeId: 'n-child-a', cardCount: 1, dueCount: 1, deckNames: ['Biology Core'], cardIds: ['c1'] },
        ],
      };
    };
    api.addMindmapNodesToReview = async req => {
      window.__calls.add.push(req);
      return { deckName: req.deckName || 'Biology', createdCount: 2, updatedCount: 1, skippedCount: 0, cards: [] };
    };
    api.removeMindmapNodesFromReview = async req => {
      window.__calls.remove.push(req);
      return { removedCount: 1, removedCardIds: ['c1'] };
    };

    function Harness() {
      const [mode, setMode] = useState('single');
      const [open, setOpen] = useState(true);
      const membership = useStudyReviewMembership('study-1');
      window.__setMode = m => { setMode(m); setOpen(true); };
      window.__notify = () => notifyReviewMembershipChanged('study-1');
      return (
        <div>
          <div data-membership-decks={membership.decks.join(',')} />
          {open && (
            <MindMapReviewPopover
              studySetId="study-1"
              studyTitle="Biology"
              sheet={sheet}
              nodeIds={mode === 'multi' ? ['n-child-a', 'n-child-b'] : ['n-branch']}
              membership={membership}
              flushWorkbook={async () => { window.__calls.flush += 1; return true; }}
              onDone={res => { window.__calls.done.push(res); }}
              onClose={() => { window.__calls.closed += 1; setOpen(false); }}
            />
          )}
        </div>
      );
    }

    useAexusStore.setState({ language: 'zh' });
    createRoot(document.getElementById('root')).render(<Harness />);
  `);

  await page.setContent('<div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(mindmapDir, 'MindMapReviewPopover.css'), 'utf8') });
  await page.addScriptTag({ content: code });

  await page.locator('[role="dialog"][aria-modal="true"]').waitFor();
  await page.locator('[data-membership-decks="Biology Core,Exam Prep"]').waitFor({ state: 'attached' });

  // Unit assertions + opaque dialog surface + zero <select>
  const init = await page.evaluate(() => {
    const dlg = document.querySelector('[role="dialog"][aria-modal="true"]');
    const style = getComputedStyle(dlg);
    return {
      unitSingle: window.__unitIdsSingle,
      unitBranch: window.__unitIdsBranch,
      backdropFilter: style.backdropFilter,
      selects: dlg.querySelectorAll('select').length,
      preview: document.querySelector('[data-control-id="mindmap.review.preview"]')?.textContent ?? '',
      hasRemoveInitially: Boolean(document.querySelector('[data-control-id="mindmap.review.remove"]')),
    };
  });
  assert.deepEqual(init.unitSingle, ['n-branch']);
  assert.deepEqual(init.unitBranch, ['n-branch', 'n-child-a', 'n-child-b']);
  assert.equal(init.backdropFilter, 'none');
  assert.equal(init.selects, 0);
  assert.match(init.preview, /将新增 1 张 · 同步更新 0 张/);
  assert.equal(init.hasRemoveInitially, false, 'remove button hidden when enrolledCount === 0');

  // Toggle to entire branch -> 3 nodes (2 new, 1 existing) and remove button appears
  await page.locator('[data-control-id="mindmap.review.scopeBranch"]').click();
  const branchPreview = await page.locator('[data-control-id="mindmap.review.preview"]').textContent();
  assert.match(branchPreview, /将新增 2 张 · 同步更新 1 张/);
  assert.equal(await page.locator('[data-control-id="mindmap.review.remove"]').count(), 1);

  // Create a new deck inline via Enter
  const deckInput = page.locator('[data-control-id="mindmap.review.newDeckInput"]');
  await deckInput.fill('Chapter 3');
  await deckInput.press('Enter');
  const selectedDeck = await page.locator('[role="radio"][aria-checked="true"]').textContent();
  assert.equal(selectedDeck?.trim(), 'Chapter 3');

  // Test primary Add & Study flow
  await page.locator('[data-control-id="mindmap.review.confirmAndStudy"]').click();
  const afterAdd = await page.evaluate(() => window.__calls);
  assert.equal(afterAdd.flush, 1);
  assert.equal(afterAdd.add.length, 1);
  assert.equal(afterAdd.add[0].deckName, 'Chapter 3');
  assert.equal(afterAdd.add[0].includeDescendants, true);
  assert.equal(afterAdd.add[0].preferredMode, 'auto');
  assert.equal(afterAdd.add[0].splitCloze, true);
  assert.equal(afterAdd.done[0].kind, 'added');
  assert.equal(afterAdd.done[0].openReview, true);

  // Test Remove flow (must flush workbook before calling remove_mindmap_nodes_from_review)
  await page.locator('[data-control-id="mindmap.review.remove"]').click();
  const afterRemove = await page.evaluate(() => window.__calls);
  assert.equal(afterRemove.flush, 2, 'handleRemove must flush workbook before invoking remove_mindmap_nodes_from_review');
  assert.equal(afterRemove.remove.length, 1);
  assert.equal(afterRemove.done[1].kind, 'removed');

  // Test IME Escape guard: compositionstart -> Escape must NOT close; after compositionend + grace -> Escape closes
  await page.evaluate(() => {
    const input = document.querySelector('[data-control-id="mindmap.review.newDeckInput"]');
    input.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true, data: 'zhong' }));
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  });
  assert.equal(await page.locator('[role="dialog"]').count(), 1, 'Escape during IME composition must not close dialog');

  await page.evaluate(() => {
    const input = document.querySelector('[data-control-id="mindmap.review.newDeckInput"]');
    input.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: '中' }));
  });
  await page.waitForTimeout(160);
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('[role="dialog"]').count(), 0, 'Escape after IME grace must close dialog');

  // Multi-select mode check
  await page.evaluate(() => window.__setMode('multi'));
  await page.locator('[role="dialog"]').waitFor();
  assert.equal(await page.locator('[data-control-id="mindmap.review.scopeBranch"]').count(), 0);
  const pillText = await page.locator('.mm-rev-selection-pill').textContent();
  assert.match(pillText, /已选 2 个节点/);

  // Verify notifyReviewMembershipChanged triggers refresh
  const beforeNotify = await page.evaluate(() => window.__calls.membership);
  await page.evaluate(() => window.__notify());
  await page.waitForFunction(prev => window.__calls.membership > prev, beforeNotify);
  assert.deepEqual(pageErrors, []);
});
