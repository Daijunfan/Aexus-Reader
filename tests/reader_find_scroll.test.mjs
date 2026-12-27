import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const readerDir = join(import.meta.dirname, '../src/components/reader');
const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless Chromium tests',
};

function makeHarness() {
  return buildSync({
    bundle: true,
    write: false,
    format: 'iife',
    jsx: 'automatic',
    loader: { '.css': 'empty' },
    external: ['node:worker_threads'],
    define: { 'process.env.NODE_ENV': '"production"' },
    stdin: {
      resolveDir: readerDir,
      loader: 'tsx',
      contents: `
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { DocumentReaderPane } from './DocumentReaderPane';
        import { api } from '../../api/tauri';
        import { useAexusStore } from '../../store/useAexusStore';

        const root = createRoot(document.getElementById('root'));
        const canvas = document.createElement('canvas');
        canvas.width = 400; canvas.height = 560;
        const ctx = canvas.getContext('2d');
        ctx.fillStyle = '#ffffff'; ctx.fillRect(0, 0, 400, 560);
        const pngPromise = new Promise(resolve => canvas.toBlob(resolve));

        api.listExcerpts = api.listAnnotations = api.listExtendedNotes = api.getEffectiveToc = api.getDocumentSearchIndex = async () => [];
        api.patchDocumentProgress = async doc => doc;
        api.setSetting = async (_k, v) => v;

        window.mountEpubFind = (mode) => {
          const filler = '<p>Ordinary introductory sentence for layout spacing.</p>'.repeat(42);
          const chapters = [
            { index: 0, title: 'Ch1', href: 'c1.xhtml', html: filler + '<p>First chapter BENCHMARK_ALPHA tail.</p>', plainText: 'Ordinary '.repeat(42) + 'First chapter BENCHMARK_ALPHA tail.' },
            { index: 1, title: 'Ch2', href: 'c2.xhtml', html: filler + '<p>Second chapter BENCHMARK_BETA target.</p>', plainText: 'Ordinary '.repeat(42) + 'Second chapter BENCHMARK_BETA target.' },
          ];
          api.getEpubContent = async () => ({ chapters });
          const doc = { id: 'epub-' + mode, title: 'EPUB', filePath: 'book.epub', format: 'epub', pageCount: 2, currentPage: 0, readingProgress: 0, fileSize: 100, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
          useAexusStore.setState({
            platform: 'macos',
            route: { kind: 'document', documentId: doc.id },
            settings: { 'reader.display-mode': mode },
            documents: [doc],
          });
          flushSync(() => root.render(<DocumentReaderPane key={doc.id + '-' + mode} document={doc} studySetId="" toolMode="selectText" activeColorIndex={1} />));
        };

        window.mountPdfContinuousFind = (options = {}) => {
          const lowerY = options.lowerY ?? 0.45;
          const totalPages = options.totalPages ?? 3;
          const targetPage = options.targetPage ?? 1;
          api.renderPdfPage = async (_id, pageIndex) => ({
            pageIndex, widthPx: 400, heightPx: 560, pageWidthPt: 400, pageHeightPt: 560, pngBlob: await pngPromise,
          });
          api.getPdfPagesTextBatch = async (_id, pages) => pages.map(p => [p, p === targetPage ? 'Top HYPERION_QUORUM one\\nBottom HYPERION_QUORUM two' : 'Cover page text']);
          api.getPdfPageText = async (_id, p) => p === targetPage ? 'Top HYPERION_QUORUM one\\nBottom HYPERION_QUORUM two' : 'Cover page text';
          api.getPdfTextSpans = async (_id, p) => {
            await new Promise(r => setTimeout(r, 80));
            return p === targetPage
              ? [
                  { text: 'Top HYPERION_QUORUM one', x: 0.1, y: lowerY, width: 0.7, height: 0.04 },
                  { text: 'Bottom HYPERION_QUORUM two', x: 0.1, y: Math.min(0.92, lowerY + 0.06), width: 0.7, height: 0.04 },
                ]
              : [{ text: 'Cover page text', x: 0.1, y: 0.1, width: 0.5, height: 0.04 }];
          };
          const doc = { id: 'pdf-cont-' + targetPage + '-' + lowerY, title: 'PDF', filePath: 'book.pdf', format: 'pdf', pageCount: totalPages, currentPage: 0, readingProgress: 0, fileSize: 100, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
          useAexusStore.setState({
            platform: 'macos',
            route: { kind: 'document', documentId: doc.id },
            settings: { 'reader.display-mode': 'continuous' },
            documents: [doc],
          });
          flushSync(() => root.render(<DocumentReaderPane key={doc.id} document={doc} studySetId="" toolMode="selectText" activeColorIndex={1} />));
        };
      `,
    },
  }).outputFiles[0].text;
}

test('EPUB Cmd+F scrolls below-the-fold matches in singlePage and continuous modes and auto-selects reopened query', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 900, height: 500 } });
  await page.setContent('<style>html,body,#root{margin:0;height:100%}</style><div id="root" style="height:500px"></div>');
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderPane.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderFindBar.css'), 'utf8') });
  await page.addScriptTag({ content: makeHarness() });

  for (const mode of ['singlePage', 'continuous']) {
    await page.evaluate(m => window.mountEpubFind(m), mode);
    await page.locator('.ar-reader-article').first().waitFor();
    await page.locator('.ar-reader').focus();
    await page.keyboard.press('Meta+f');
    const findInput = page.locator('.ar-find-bar input');
    await findInput.waitFor();
    await findInput.fill('BENCHMARK_BETA');
    await page.waitForFunction(() => document.querySelectorAll('.ar-find-highlights i[data-current="true"]').length > 0);
    await page.waitForTimeout(120);

    const check = await page.evaluate(() => {
      const port = document.querySelector('.ar-reader-scroll');
      const mark = document.querySelector('.ar-find-highlights i[data-current="true"]');
      const pr = port.getBoundingClientRect();
      const mr = mark.getBoundingClientRect();
      return {
        scrollTop: port.scrollTop,
        visible: mr.bottom > pr.top && mr.top < pr.bottom,
      };
    });
    assert.ok(check.scrollTop > 0, `${mode} EPUB find should scroll below the fold`);
    assert.equal(check.visible, true, `${mode} EPUB active highlight should remain inside viewport`);

    if (mode === 'singlePage') {
      await page.keyboard.press('Escape');
      await page.waitForFunction(() => !document.querySelector('.ar-find-bar'));
      await page.keyboard.press('Meta+f');
      await page.locator('.ar-find-bar input').waitFor();
      const sel = await page.evaluate(() => {
        const el = document.querySelector('.ar-find-bar input');
        return { active: document.activeElement === el, start: el.selectionStart, end: el.selectionEnd, len: el.value.length };
      });
      assert.equal(sel.active, true);
      assert.equal(sel.start, 0);
      assert.equal(sel.end, sel.len);
      await page.keyboard.type('BENCHMARK_ALPHA');
      assert.equal(await page.locator('.ar-find-bar input').inputValue(), 'BENCHMARK_ALPHA');
    }
  }
});

test('Continuous PDF cross-page Cmd+F jump paints highlight once async text spans become ready', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 900, height: 500 } });
  await page.setContent('<style>html,body,#root{margin:0;height:100%}</style><div id="root" style="height:500px"></div>');
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderPane.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderFindBar.css'), 'utf8') });
  await page.addScriptTag({ content: makeHarness() });

  await page.evaluate(() => window.mountPdfContinuousFind());
  await page.locator('.ar-reader-page[data-page-index="0"] img').waitFor();
  await page.locator('.ar-reader').focus();
  await page.keyboard.press('Meta+f');
  await page.locator('.ar-find-bar input').fill('HYPERION_QUORUM');
  await page.waitForFunction(() => {
    const p = document.querySelector('.ar-reader-page[data-page-index="1"]');
    return p?.dataset.textStatus === 'ready' && p.querySelectorAll('.ar-find-highlights i[data-current="true"]').length > 0;
  }, { timeout: 4000 });

  const rect = await page.evaluate(() => {
    const mark = document.querySelector('.ar-reader-page[data-page-index="1"] .ar-find-highlights i[data-current="true"]');
    const r = mark.getBoundingClientRect();
    return { width: r.width, height: r.height };
  });
  assert.ok(rect.width > 0 && rect.height > 0);
});

test('Continuous PDF lower-page Cmd+F match paints under suspended rAF and stays visible on 1st and 2nd Enter', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 900, height: 420 } });
  await page.setContent('<style>html,body,#root{margin:0;height:100%}</style><div id="root" style="height:420px"></div>');
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderPane.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderFindBar.css'), 'utf8') });
  await page.addScriptTag({ content: makeHarness() });

  await page.evaluate(() => window.mountPdfContinuousFind({ lowerY: 0.85, totalPages: 6, targetPage: 4 }));
  await page.locator('.ar-reader-page[data-page-index="0"] img').waitFor();
  await page.locator('.ar-reader').focus();
  await page.keyboard.press('Meta+f');
  const findInput = page.locator('.ar-find-bar input');
  await findInput.waitFor();

  // Simulate background/headless WKWebView where requestAnimationFrame is suspended.
  await page.evaluate(() => {
    window.__origRaf = window.requestAnimationFrame;
    window.requestAnimationFrame = () => 999999;
  });

  await findInput.fill('HYPERION_QUORUM');
  await page.waitForFunction(() => {
    const p = document.querySelector('.ar-reader-page[data-page-index="4"]');
    return p?.dataset.textStatus === 'ready' && p.querySelectorAll('.ar-find-highlights i[data-current="true"]').length > 0;
  }, { timeout: 4000 });
  await page.waitForTimeout(100);

  const checkVisible = () => page.evaluate(() => {
    const port = document.querySelector('.ar-reader-scroll');
    const mark = document.querySelector('.ar-reader-page[data-page-index="4"] .ar-find-highlights i[data-current="true"]');
    const pr = port.getBoundingClientRect();
    const mr = mark.getBoundingClientRect();
    return {
      width: mr.width,
      height: mr.height,
      visible: mr.bottom > pr.top && mr.top < pr.bottom,
      scrollTop: port.scrollTop,
    };
  });

  const first = await checkVisible();
  assert.ok(first.width > 0 && first.height > 0, '1st cross-page jump must paint highlight even when rAF is suspended');
  assert.equal(first.visible, true, `1st jump lower-page match must be visible in viewport: ${JSON.stringify(first)}`);

  await findInput.press('Enter');
  await page.waitForTimeout(100);
  const second = await checkVisible();
  assert.equal(second.visible, true, `2nd Enter same-page lower match must stay visible in viewport: ${JSON.stringify(second)}`);
});
