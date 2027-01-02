import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const readerDir = join(import.meta.dirname, '../src/components/reader');
const stylesDir = join(import.meta.dirname, '../src/styles');
const contractsDir = join(import.meta.dirname, '../contracts');
const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless Chromium tests',
};

const { outputFiles: cleanupFiles } = buildSync({
  entryPoints: [join(readerDir, 'ocrTextCleanup.ts')],
  format: 'esm',
  bundle: true,
  write: false,
});
const { cleanOcrText, parseOcrLanguageSetting, presetToOcrLanguageSetting, resolveOcrLanguagePreset } =
  await import('data:text/javascript;base64,' + Buffer.from(cleanupFiles[0].contents).toString('base64'));

test('cleanOcrText repairs English hyphenation, merges CJK/Latin wraps, and preserves paragraphs/lists/headings', () => {
  assert.equal(cleanOcrText('word-\nwrap test'), 'wordwrap test');
  assert.equal(cleanOcrText('inter-\nnational-\nization\nworks'), 'internationalization works');
  assert.equal(cleanOcrText('中文第一行\n第二行继续'), '中文第一行第二行继续');
  assert.equal(cleanOcrText('中文标点，\n继续写。'), '中文标点，继续写。');
  assert.equal(cleanOcrText('Hello\nworld\n2026'), 'Hello world 2026');

  const structured = [
    '# Chapter One',
    'First line of',
    'paragraph one.',
    '',
    'Second para-',
    'graph here.',
    '',
    '- bullet one',
    '• bullet two',
    '1. ordered item',
    'continued line',
  ].join('\n');

  assert.equal(
    cleanOcrText(structured),
    [
      '# Chapter One',
      'First line of paragraph one.',
      '',
      'Second paragraph here.',
      '',
      '- bullet one',
      '• bullet two',
      '1. ordered item continued line',
    ].join('\n'),
  );
});

test('parseOcrLanguageSetting handles auto, comma-separated, plus-separated, and duplicates', () => {
  assert.deepEqual(parseOcrLanguageSetting(undefined), []);
  assert.deepEqual(parseOcrLanguageSetting(''), []);
  assert.deepEqual(parseOcrLanguageSetting('auto'), []);
  assert.deepEqual(parseOcrLanguageSetting('  AUTO  '), []);
  assert.deepEqual(parseOcrLanguageSetting('zh-Hans,en'), ['zh-Hans', 'en']);
  assert.deepEqual(parseOcrLanguageSetting('zh-Hans+en'), ['zh-Hans', 'en']);
  assert.deepEqual(parseOcrLanguageSetting('zh-Hant, en, en'), ['zh-Hant', 'en']);
  assert.equal(presetToOcrLanguageSetting('zh-Hans+en'), 'zh-Hans,en');
  assert.equal(presetToOcrLanguageSetting('auto'), 'auto');
  assert.equal(resolveOcrLanguagePreset('zh-Hans,en'), 'zh-Hans+en');
  assert.equal(resolveOcrLanguagePreset('ja'), 'ja');
  assert.equal(resolveOcrLanguagePreset('auto'), 'auto');
});

test('ReaderOcrBanner, ReaderOcrPanel, and ReaderOcrProgressPill work end-to-end in headless Chromium', browserOptions, async (t) => {
  const browser = await chromium.launch({
    executablePath,
    headless: true,
    args: ['--mute-audio', '--disable-background-networking'],
  });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1000, height: 720 } });

  const bundle = buildSync({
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
        import { useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { api } from '../../api/tauri';
        import { useAexusStore } from '../../store/useAexusStore';
        import { useReaderOcr, OCR_UPDATED_EVENT } from './useReaderOcr';
        import { ReaderOcrBanner } from './ReaderOcrBanner';
        import { ReaderOcrPanel, ReaderOcrProgressPill } from './ReaderOcrPanel';

        const calls = { listLangs: 0, status: 0, pageText: 0, index: [], batch: [], cancel: [], updatedEvents: [], updatedCallbacks: 0 };
        window.__ocrCalls = calls;
        let resolveBatch = null;
        window.__finishBatch = (summary) => { resolveBatch?.(summary); resolveBatch = null; };

        window.addEventListener(OCR_UPDATED_EVENT, (ev) => {
          calls.updatedEvents.push(ev.detail);
        });

        api.setSetting = async (k, v) => {
          useAexusStore.setState((s) => ({ settings: { ...s.settings, [k]: v } }));
          return v;
        };
        api.listOcrLanguages = async () => {
          calls.listLangs += 1;
          return [
            { tag: 'zh-Hans+en', nameZh: '中英混合', nameEn: 'Chinese + English' },
            { tag: 'en', nameZh: '英语', nameEn: 'English' },
          ];
        };
        api.getDocumentOcrStatus = async () => {
          calls.status += 1;
          return {
            totalPages: 12,
            indexedOcrPages: 0,
            textPages: 0,
            scannedCandidatePages: 12,
          };
        };
        api.getPdfPageText = async () => {
          calls.pageText += 1;
          return '';
        };
        api.indexOcrPage = async (docId, pageIndex, opts) => {
          calls.index.push({ docId, pageIndex, opts });
        };
        api.startDocumentOcr = async (docId, opts) => {
          calls.batch.push({ docId, opts });
          return await new Promise((resolve) => { resolveBatch = resolve; });
        };
        api.cancelDocumentOcr = async (docId) => {
          calls.cancel.push(docId);
          return true;
        };

        useAexusStore.setState({ dbPath: '/tmp/test.db', settings: { language: 'zh-CN' } });

        const doc = {
          id: 'doc-scanned-1',
          title: 'Scanned Book',
          format: 'pdf',
          filePath: '/tmp/scanned.pdf',
          fileSize: 1024,
          pageCount: 12,
          virtualPDF: false,
        };

        function Harness() {
          const [panelOpen, setPanelOpen] = useState(false);
          const ocr = useReaderOcr(doc, 2, {
            onOcrUpdated: () => { calls.updatedCallbacks += 1; },
          });
          return (
            <div style={{ position: 'relative', width: '900px', height: '600px' }}>
              <button type="button" data-test-open-panel onClick={() => setPanelOpen(true)}>Open</button>
              {ocr.scannedBannerVisible && (
                <ReaderOcrBanner
                  busy={ocr.busy}
                  onScanCurrentPage={() => void ocr.start(false)}
                  onScanDocument={() => void ocr.start(true)}
                  onOpenPanel={() => setPanelOpen(true)}
                  onDismiss={ocr.dismissScannedBanner}
                />
              )}
              {panelOpen && (
                <ReaderOcrPanel ocr={ocr} page={2} onClose={() => setPanelOpen(false)} />
              )}
              <ReaderOcrProgressPill ocr={ocr} />
            </div>
          );
        }

        const host = document.createElement('div');
        document.body.appendChild(host);
        createRoot(host).render(<Harness />);
      `,
    },
  });

  const themesCss = readFileSync(join(contractsDir, 'themes.generated.css'), 'utf8');
  const tokensCss = readFileSync(join(stylesDir, 'tokens.css'), 'utf8')
    .replace('@import "../../contracts/themes.generated.css";', '');
  const panelCss = readFileSync(join(readerDir, 'ReaderOcrPanel.css'), 'utf8');

  await page.setContent(`<!doctype html><html data-theme="lightWhite"><head><style>${themesCss}\n${tokensCss}\n${panelCss}</style></head><body></body></html>`);
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  // 1. PDF open is 100% silent: zero automatic OCR banner and zero eager OCR IPCs
  await page.waitForTimeout(80);
  const beforeOpen = await page.evaluate(() => ({
    bannerCount: document.querySelectorAll('[data-control-id="reader.ocr.banner"]').length,
    listLangs: window.__ocrCalls.listLangs,
    status: window.__ocrCalls.status,
    pageText: window.__ocrCalls.pageText,
  }));
  assert.equal(beforeOpen.bannerCount, 0, 'PDF open must never show automatic OCR banner');
  assert.equal(beforeOpen.listLangs, 0, 'PDF open must not eagerly call listOcrLanguages');
  assert.equal(beforeOpen.status, 0, 'PDF open must not eagerly call getDocumentOcrStatus');
  assert.equal(beforeOpen.pageText, 0, 'PDF open must not eagerly call getPdfPageText');

  // 2. Open OCR panel explicitly -> lazily loads languages & status
  await page.locator('[data-test-open-panel]').click();
  const panel = page.locator('[data-control-id="reader.ocr.panel"]');
  await panel.waitFor({ state: 'visible', timeout: 3000 });
  await page.waitForFunction(() => window.__ocrCalls.listLangs >= 1 && window.__ocrCalls.status >= 1);

  // 3. Verify opaque floating popover, composite zh-Hans+en NOT marked missing, custom checkbox (no role="switch")
  const panelStyle = await panel.evaluate((el) => {
    const cs = getComputedStyle(el);
    const zhChip = el.querySelector('[data-ocr-lang="zh-Hans+en"]');
    const mergeBox = el.querySelector('[data-control-id="reader.ocr.mergeLines"]');
    return {
      hasReaderPop: el.classList.contains('ar-reader-pop'),
      position: cs.position,
      backdropFilter: cs.backdropFilter,
      backgroundColor: cs.backgroundColor,
      selectCount: el.querySelectorAll('select').length,
      panelScanCount: document.querySelectorAll('[data-control-id="reader.ocr.scanCurrentPage"]').length,
      zhMissing: zhChip?.getAttribute('data-missing-lang') ?? null,
      mergeRole: mergeBox?.getAttribute('role') ?? null,
    };
  });
  assert.equal(panelStyle.hasReaderPop, true);
  assert.equal(panelStyle.position, 'absolute');
  assert.equal(panelStyle.backdropFilter, 'none');
  assert.equal(panelStyle.selectCount, 0);
  assert.notEqual(panelStyle.backgroundColor, 'rgba(0, 0, 0, 0)');
  assert.equal(panelStyle.panelScanCount, 1);
  assert.equal(panelStyle.zhMissing, null, 'Composite zh-Hans+en catalog tag must satisfy zh-Hans+en preset');
  assert.equal(panelStyle.mergeRole, null, 'Merge-lines checkbox must not opt out via role="switch"');

  // 4. Configure language, mode, mergeLines and run single-page re-scan
  await page.locator('[data-ocr-lang="zh-Hans+en"]').click();
  await page.locator('[data-ocr-mode="fast"]').click();
  await page.locator('[data-control-id="reader.ocr.mergeLines"]').click();
  await page.locator('[data-control-id="reader.ocr.rescanCurrentPage"]').click();

  await page.waitForFunction(() => window.__ocrCalls.index.length === 1);
  const indexCall = await page.evaluate(() => window.__ocrCalls);
  assert.deepEqual(indexCall.index[0], {
    docId: 'doc-scanned-1',
    pageIndex: 2,
    opts: {
      languages: ['zh-Hans', 'en'],
      mode: 'fast',
      joinParagraphs: false,
      forceReocr: true,
    },
  });
  assert.equal(indexCall.updatedEvents.length, 1);
  assert.equal(indexCall.updatedEvents[0].documentId, 'doc-scanned-1');
  assert.equal(indexCall.updatedCallbacks, 1);

  // 5. Batch OCR shows progress pill and cancel triggers cancelDocumentOcr
  await page.locator('[data-control-id="reader.ocr.scanDocument"]').click();
  const pill = page.locator('[data-control-id="reader.ocr.progressPill"]');
  await pill.waitFor({ state: 'visible', timeout: 3000 });
  await page.locator('[data-control-id="reader.ocr.stopBatch"]').click();
  await page.waitForFunction(() => window.__ocrCalls.cancel.length === 1);
  await page.evaluate(() => {
    window.__finishBatch({
      documentId: 'doc-scanned-1',
      totalPages: 12,
      completed: 1,
      indexed: 1,
      skipped: 0,
      failed: 0,
      status: 'cancelled',
      lastError: null,
    });
  });
  await pill.waitFor({ state: 'hidden', timeout: 3000 });

  // 6. Foreground modal dialog & IME Escape must NOT close OCR panel; normal Escape MUST close panel
  await page.evaluate(() => {
    const dlg = document.createElement('dialog');
    dlg.setAttribute('open', '');
    dlg.id = 'test-foreground-modal';
    document.body.appendChild(dlg);
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  });
  assert.equal(await panel.isVisible(), true, 'Escape must yield when a foreground modal dialog is open');
  await page.evaluate(() => {
    document.getElementById('test-foreground-modal')?.remove();
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true, bubbles: true, cancelable: true }));
  });
  assert.equal(await panel.isVisible(), true);

  await page.keyboard.press('Escape');
  await panel.waitFor({ state: 'hidden', timeout: 3000 });

  // 7. Outside pointerdown closes panel
  await page.locator('[data-test-open-panel]').click();
  await panel.waitFor({ state: 'visible', timeout: 3000 });
  await page.mouse.click(850, 500);
  await panel.waitFor({ state: 'hidden', timeout: 3000 });
});
