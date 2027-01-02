import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { createRequire } from 'node:module';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const readerDir = join(import.meta.dirname, '../src/components/reader');
const bundle = (contents, options = {}) => buildSync({
  bundle: true,
  write: false,
  jsx: 'automatic',
  loader: { '.css': 'empty' },
  external: ['node:worker_threads'],
  define: { 'process.env.NODE_ENV': '"production"' },
  stdin: { resolveDir: readerDir, loader: 'tsx', contents },
  ...options,
}).outputFiles[0].text;

const pureExports = { exports: {} };
new Function('require', 'module', bundle(`
  export { defaultReaderZoomTarget, resolveDocumentSessionZoom } from "./readerZoom";
  export { resolveMarkdownHeadingDestination } from "./readerToc";
`, { platform: 'node', packages: 'external', format: 'cjs' }))(createRequire(import.meta.url), pureExports);
const { defaultReaderZoomTarget, resolveDocumentSessionZoom, resolveMarkdownHeadingDestination } = pureExports.exports;

test('R4NH-RDR-2 pure session zoom isolation defaults PDF to auto-fit and EPUB/Markdown to 1.0', () => {
  const session = new Map([['db|pdf-1', 2.26]]);
  assert.equal(defaultReaderZoomTarget('pdf'), null);
  assert.equal(defaultReaderZoomTarget('epub'), 1);
  assert.equal(defaultReaderZoomTarget('markdown'), 1);

  assert.deepEqual(resolveDocumentSessionZoom(session, 'db|pdf-1', 'pdf'), { multiplier: 1, target: 2.26 });
  assert.deepEqual(resolveDocumentSessionZoom(session, 'db|epub-1', 'epub'), { multiplier: 1, target: 1 });
  assert.deepEqual(resolveDocumentSessionZoom(session, 'db|md-1', 'markdown'), { multiplier: 1, target: 1 });

  session.set('db|epub-1', 1.35);
  assert.deepEqual(resolveDocumentSessionZoom(session, 'db|epub-1', 'epub'), { multiplier: 1.35, target: 1.35 });
  assert.deepEqual(resolveDocumentSessionZoom(session, 'db|md-1', 'markdown'), { multiplier: 1, target: 1 });
  assert.deepEqual(resolveDocumentSessionZoom(session, 'db|pdf-1', 'pdf'), { multiplier: 1, target: 2.26 });
});

test('UX-TOC-R4-P1-1 resolveMarkdownHeadingDestination prefers exact TOC id and preserves anchor/title semantics', () => {
  const toc = [
    { id: 'h-1', title: 'Overview', pageIndex: 0, level: 0, children: [] },
    { id: 'h-2', title: 'Overview', pageIndex: 0, level: 1, children: [] },
  ];
  assert.equal(resolveMarkdownHeadingDestination(toc, { headingId: 'h-2', title: 'Overview' })?.id, 'h-2');
  assert.equal(resolveMarkdownHeadingDestination(toc, { anchor: '#custom-sec' }), 'custom-sec');
  assert.equal(resolveMarkdownHeadingDestination(toc, { headingId: 'missing-id', title: 'Overview' }), null);
  assert.equal(resolveMarkdownHeadingDestination(toc, { title: 'Overview' })?.id, 'h-1');
});

const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());
const browserOptions = { skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless DOM tests' };

const domHarness = bundle(`
  import { useRef, useState } from 'react';
  import { createRoot } from 'react-dom/client';
  import { flushSync } from 'react-dom';
  import { ReaderProgressRail } from './ReaderProgressRail';
  import { ReaderArticle } from './ReaderArticle';
  import { useReaderZoom } from './readerZoom';
  import { useMarkdownHeadingJumpBridge } from './readerPaneBridges';
  import { jumpToMarkdownHeading } from './readerToc';
  import { scrollReaderHeadingAnchor } from '../study/StudyDocumentTabs';
  import { api } from '../../api/tauri';
  import { useAexusStore } from '../../store/useAexusStore';

  const root = createRoot(document.querySelector('main'));
  window.writes = [];
  api.setSetting = async (key, value) => {
    window.writes.push([key, value]);
    return value;
  };

  function makePdfThumbTile(pageIndex) {
    const canvas = document.createElement('canvas');
    canvas.width = 240;
    canvas.height = 320;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = '#ffffff';
    ctx.fillRect(0, 0, 240, 320);
    ctx.strokeStyle = '#999999';
    ctx.lineWidth = 4;
    ctx.strokeRect(12, 12, 216, 296);
    ctx.fillStyle = '#222222';
    ctx.font = 'bold 48px sans-serif';
    ctx.fillText('P' + (pageIndex + 1), 70, 170);
    const dataUrl = canvas.toDataURL('image/png');
    const pngBase64 = dataUrl.split(',')[1];
    const binary = atob(pngBase64);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return {
      pageIndex,
      widthPx: 240,
      heightPx: 320,
      pageWidthPt: 600,
      pageHeightPt: 800,
      pngBlob: new Blob([bytes], { type: 'image/png' }),
      pngBase64,
    };
  }

  window.mountImmersiveJump = ({ immersive = true, page = 6, pageCount = 12 } = {}) => {
    const doc = {
      id: 'pdf-immersive-test',
      title: 'Attention Paper.pdf',
      format: 'pdf',
      filePath: '/tmp/paper.pdf',
      fileSize: 1024,
      pageCount,
      currentPage: page,
      updatedAt: 1,
      bookmarks: [0, 6],
    };
    api.renderPdfPage = async (_sourceId, sourcePage) => makePdfThumbTile(sourcePage);
    useAexusStore.setState({
      ready: true,
      dbPath: 'immersive-jump.db',
      route: { kind: 'document', documentId: doc.id },
      documents: [doc],
      settings: {},
    });

    function Harness() {
      const port = useRef(null);
      const [open, setOpen] = useState(true);
      const toc = {
        status: 'ready',
        items: [
          { id: 'c1', title: '1 Introduction', pageIndex: 0, level: 0, children: [] },
          { id: 'c2', title: '2 Architecture', pageIndex: 6, level: 0, children: [] },
        ],
        error: null,
        retry: () => {},
        accept: () => {},
      };
      const progress = { index: page, pages: pageCount, local: page / Math.max(1, pageCount - 1), canPrev: page > 0, canNext: page < pageCount - 1, reflow: false, next: true };
      const controls = { run: async () => ({}) };
      return (
        <section className="doc-ws" data-immersive={immersive} data-immersive-top={true} data-immersive-dock={true} style={{ width: 1200, height: 800 }}>
          <div className="doc-ws-body">
            <div className="doc-ws-stage">
              <section className="ar-reader" data-reader-format="pdf" data-immersive={immersive} style={{ width: '100%', height: '100%' }}>
                {immersive && (
                  <div className="reader-immersive-capsule reader-immersive-top" data-visible="true">
                    <button type="button" className="reader-immersive-page-pill" aria-expanded={open}>{page + 1} / {pageCount}</button>
                  </div>
                )}
                <div className="ar-reader-body">
                  <div className="ar-reader-viewport-column" data-pdf-viewport="true">
                    <div className="ar-reader-surface">
                      <div className="ar-reader-scroll" ref={port} />
                    </div>
                    <ReaderProgressRail
                      immersive={immersive}
                      doc={doc}
                      epub={null}
                      toc={toc}
                      page={page}
                      count={pageCount}
                      display="single"
                      port={port}
                      controls={controls}
                      progress={progress}
                      turn={() => {}}
                      reference={false}
                      open={open}
                      setOpen={setOpen}
                      onError={() => {}}
                    />
                  </div>
                </div>
              </section>
            </div>
          </div>
        </section>
      );
    }

    flushSync(() => root.render(<Harness />));
  };

  window.mountZoomIsolation = () => {
    const docs = {
      pdf: { id: 'paper-pdf', title: 'paper.pdf', format: 'pdf', filePath: 'paper.pdf', fileSize: 100, pageCount: 3, currentPage: 0, updatedAt: 1, bookmarks: [] },
      epub: { id: 'design-epub', title: 'design_systems.epub', format: 'epub', filePath: 'design_systems.epub', fileSize: 100, pageCount: 1, currentPage: 0, updatedAt: 1, bookmarks: [] },
      md: { id: 'arch-md', title: 'architecture_spec.md', format: 'markdown', filePath: 'architecture_spec.md', fileSize: 100, pageCount: 1, currentPage: 0, updatedAt: 1, bookmarks: [] },
    };
    useAexusStore.setState({
      ready: true,
      dbPath: 'zoom-isolation.db',
      route: { kind: 'study', studySetId: 'study-zoom' },
      documents: Object.values(docs),
      settings: {},
    });

    function DocView({ doc }) {
      const port = useRef(null);
      const { zoom, preference, setZoom } = useReaderZoom({
        document: doc,
        studySetID: 'study-zoom',
        scopeKey: 'zoom-isolation.db|' + doc.id,
        primary: true,
        port,
        page: 0,
        paperWidth: 600,
        allowWheel: () => true,
      });
      window.activeZoomApi = { setZoom, docId: doc.id, format: doc.format };
      return (
        <section className="ar-reader" data-reader-format={doc.format} data-doc-id={doc.id} data-zoom={zoom} data-preference={preference} style={{ width: 900, height: 600 }}>
          <div className="ar-reader-body">
            <div className="ar-reader-scroll" ref={port}>
              {doc.format === 'pdf' ? (
                <div className="ar-reader-sheet" data-reader-sheet="0" data-reader-source-width-pt="600">
                  <div className="ar-reader-page" data-paper-width="600" style={{ width: 600 * zoom, height: 800 * zoom }}>PDF</div>
                </div>
              ) : (
                <ReaderArticle
                  source={doc.format === 'markdown' ? '# Architecture Spec\\n\\nBody paragraph.' : '<h1>Design Systems</h1><p>Body paragraph.</p>'}
                  index={0}
                  markdown={doc.format === 'markdown'}
                  zoom={zoom}
                  fontSize={16 * zoom}
                  lineHeight={1.5}
                  onNavigate={() => {}}
                />
              )}
            </div>
          </div>
        </section>
      );
    }

    window.switchDoc = key => {
      const doc = docs[key];
      flushSync(() => root.render(<DocView key={doc.id} doc={doc} />));
    };
    window.switchDoc('pdf');
  };

  window.mountMarkdownBridge = ({ withToc = true, duplicateTitle = false } = {}) => {
    const docId = 'md-bridge-doc';
    const mdSource = duplicateTitle
      ? '# Intro\\n\\n' + 'Paragraph\\n\\n'.repeat(25) + '## Summary\\n\\nFirst summary.\\n\\n' + 'Paragraph\\n\\n'.repeat(25) + '## Summary\\n\\nSecond summary.\\n\\n' + 'Paragraph\\n\\n'.repeat(25)
      : '# Intro\\n\\n' + 'Paragraph\\n\\n'.repeat(25) + '## Architecture Overview\\n\\nTarget section.\\n\\n' + 'Paragraph\\n\\n'.repeat(25);
    const tocItems = withToc
      ? (duplicateTitle
          ? [
              { id: 'h-intro', title: 'Intro', pageIndex: 0, level: 0, children: [] },
              { id: 'h-sum-1', title: 'Summary', pageIndex: 0, level: 1, children: [] },
              { id: 'h-sum-2', title: 'Summary', pageIndex: 0, level: 1, children: [] },
            ]
          : [
              { id: 'h-intro', title: 'Intro', pageIndex: 0, level: 0, children: [] },
              { id: 'h-arch', title: 'Architecture Overview', pageIndex: 0, level: 1, children: [] },
            ])
      : [];

    window.jumpCalls = 0;
    window.historyRecords = 0;
    window.toastErrors = 0;

    function BridgeHarness({ items }) {
      const port = useRef(null);
      const jumpToHeading = destination => {
        window.jumpCalls += 1;
        const id = jumpToMarkdownHeading(port.current, items, destination, () => {
          window.historyRecords += 1;
        });
        if (id === null) {
          window.toastErrors += 1;
          return false;
        }
        return true;
      };
      useMarkdownHeadingJumpBridge({
        docId,
        format: 'markdown',
        items,
        port,
        jumpToHeading,
      });
      return (
        <div className="study-stage" style={{ width: 900, height: 420 }}>
          <div className="study-doc" style={{ width: '100%', height: '100%' }}>
            <section className="ar-reader" data-reader-role="primary" data-reader-document-id={docId} data-reader-format="markdown" style={{ width: '100%', height: '100%' }}>
              <div className="ar-reader-body">
                <div className="ar-reader-scroll" ref={port} style={{ height: 420, overflow: 'auto' }}>
                  <ReaderArticle
                    source={mdSource}
                    index={0}
                    markdown={true}
                    zoom={1}
                    fontSize={16}
                    lineHeight={1.5}
                    onNavigate={() => {}}
                  />
                </div>
              </div>
            </section>
          </div>
        </div>
      );
    }

    flushSync(() => root.render(<BridgeHarness items={tocItems} />));
    window.triggerMindMapClick = ({ anchor, title, headingId }) => {
      const stage = document.querySelector('.study-stage');
      return scrollReaderHeadingAnchor(stage, docId, anchor, title, headingId);
    };
  };
`);

async function openPage(t) {
  const browser = await chromium.launch({
    executablePath,
    headless: true,
    args: ['--mute-audio', '--disable-background-networking'],
  });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1280, height: 860 }, reducedMotion: 'reduce' });
  page.setDefaultTimeout(5000);
  const errors = [];
  page.on('pageerror', error => errors.push(error.stack || String(error)));
  t.after(() => assert.deepEqual(errors, []));

  await page.route('https://reader-r4.test/**', route => route.fulfill({
    contentType: 'text/html',
    body: '<!doctype html><style>*{box-sizing:border-box}body{margin:0;--reader-paper-bg:#fff;--reader-paper-ink:#222;--card-elevated:#fff;--card-bg:#fff;--card-border:#d0d4dc;--divider:#d9dde5;--subtle-surface:#f3f4f6;--primary-text:#111;--secondary-text:#555;--muted-text:#777;--accent:#2466db;--accent-text:#2466db;--primary-btn-bg:#2466db;--primary-btn-fg:#fff;--hover-fill:#eef1f6;--shadow-popover:0 8px 24px rgb(0 0 0 / 16%);--shadow-hud:0 4px 16px rgb(0 0 0 / 14%);--font-sans:system-ui;--font-serif:Georgia,serif}</style><main></main>',
  }));
  await page.goto('https://reader-r4.test/');
  for (const cssFile of ['DocumentWorkspace.css', 'ReaderPane.css', 'ReaderImmersiveChrome.css', 'ReaderImmersiveLocator.css']) {
    await page.addStyleTag({ content: readFileSync(join(readerDir, cssFile), 'utf8') });
  }
  await page.addScriptTag({ content: domHarness });
  return page;
}

const settleFrames = page => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))));

test('R4NH-RDR-1 immersive page jump thumbnails render identically to normal mode with zero collapse, overlap, or horizontal overflow', browserOptions, async t => {
  const page = await openPage(t);
  await page.evaluate(() => mountImmersiveJump({ immersive: true, page: 6, pageCount: 12 }));
  await page.waitForFunction(() => {
    const imgs = [...document.querySelectorAll('.ar-jump-thumbs img')];
    return imgs.length === 5 && imgs.every(img => img.complete && img.naturalWidth === 240);
  });
  await settleFrames(page);

  const metrics = await page.evaluate(() => {
    const dialog = document.querySelector('.ar-jump');
    const capsule = document.querySelector('.reader-immersive-top');
    const dialogRect = dialog.getBoundingClientRect();
    const capsuleRect = capsule.getBoundingClientRect();
    const buttons = [...dialog.querySelectorAll('.ar-jump-thumbs button')];
    const items = buttons.map(btn => {
      const slot = btn.querySelector('.ar-thumb-image');
      const img = btn.querySelector('img');
      const label = btn.querySelector('small');
      const br = btn.getBoundingClientRect();
      const sr = slot.getBoundingClientRect();
      const ir = img.getBoundingClientRect();
      return {
        pageLabel: label.textContent,
        current: btn.getAttribute('aria-current'),
        btn: { left: br.left, right: br.right, width: br.width, height: br.height },
        slot: { left: sr.left, right: sr.right, top: sr.top, bottom: sr.bottom, width: sr.width, height: sr.height },
        img: { left: ir.left, right: ir.right, top: ir.top, bottom: ir.bottom, width: ir.width, height: ir.height },
      };
    });
    return {
      dialog: {
        top: dialogRect.top,
        bottom: dialogRect.bottom,
        width: dialogRect.width,
        scrollWidth: dialog.scrollWidth,
        clientWidth: dialog.clientWidth,
      },
      capsuleBottom: capsuleRect.bottom,
      items,
    };
  });

  // Zero horizontal overflow / scrollbar inside .ar-jump
  assert.ok(metrics.dialog.scrollWidth <= metrics.dialog.clientWidth, JSON.stringify(metrics.dialog));
  // Positioned cleanly below the top capsule without overlap or excessive gap
  assert.ok(metrics.dialog.top >= metrics.capsuleBottom + 4 && metrics.dialog.top <= metrics.capsuleBottom + 24, JSON.stringify(metrics));
  assert.deepEqual(metrics.items.map(item => item.pageLabel), ['5', '6', '7', '8', '9']);
  assert.equal(metrics.items[2].current, 'page');

  for (let i = 0; i < metrics.items.length; i++) {
    const item = metrics.items[i];
    assert.ok(item.slot.width >= 44 && item.slot.width <= 52, `slot ${i} width ${item.slot.width}`);
    assert.ok(Math.abs(item.slot.height - 68) <= 1, `slot ${i} height ${item.slot.height}`);
    // Rendered image must stay strictly inside its thumbnail slot
    assert.ok(item.img.left >= item.slot.left - 0.5 && item.img.right <= item.slot.right + 0.5, JSON.stringify(item));
    assert.ok(item.img.top >= item.slot.top - 0.5 && item.img.bottom <= item.slot.bottom + 0.5, JSON.stringify(item));
    assert.ok(item.img.width > 30 && item.img.height > 40, JSON.stringify(item));
    if (i > 0) {
      const prev = metrics.items[i - 1];
      assert.ok(item.btn.left >= prev.btn.right + 4, `overlap between ${prev.pageLabel} and ${item.pageLabel}: ${prev.btn.right} vs ${item.btn.left}`);
    }
  }
});

test('R4NH-RDR-2 PDF zoom (175% / 226%) never leaks to EPUB or Markdown tabs and preserves per-document zoom', browserOptions, async t => {
  const page = await openPage(t);
  await page.evaluate(() => mountZoomIsolation());
  await settleFrames(page);

  const readState = () => page.evaluate(() => {
    const reader = document.querySelector('.ar-reader');
    const article = reader.querySelector('.ar-reader-article');
    return {
      docId: reader.dataset.docId,
      format: reader.dataset.readerFormat,
      zoom: Number(reader.dataset.zoom),
      preference: Number(reader.dataset.preference),
      fontSize: article ? parseFloat(getComputedStyle(article).fontSize) : null,
    };
  });

  // Zoom PDF to 175% then 226%
  await page.evaluate(async () => {
    await window.activeZoomApi.setZoom(1.75);
    await window.activeZoomApi.setZoom(2.26);
  });
  await settleFrames(page);
  const pdfZoomed = await readState();
  assert.equal(pdfZoomed.preference, 2.26);
  assert.ok(Math.abs(pdfZoomed.zoom - 2.26) < 0.01, JSON.stringify(pdfZoomed));

  // Switch to EPUB -> must start at 100%, NOT 226%
  await page.evaluate(() => switchDoc('epub'));
  await settleFrames(page);
  const epubInitial = await readState();
  assert.deepEqual(epubInitial, { docId: 'design-epub', format: 'epub', zoom: 1, preference: 1, fontSize: 16 });

  // Switch to Markdown -> must start at 100%, NOT 226%
  await page.evaluate(() => switchDoc('md'));
  await settleFrames(page);
  const mdInitial = await readState();
  assert.deepEqual(mdInitial, { docId: 'arch-md', format: 'markdown', zoom: 1, preference: 1, fontSize: 16 });

  // Zoom EPUB to 135% -> Markdown stays 100%, PDF stays 226%
  await page.evaluate(() => switchDoc('epub'));
  await settleFrames(page);
  await page.evaluate(async () => { await window.activeZoomApi.setZoom(1.35); });
  await settleFrames(page);
  assert.equal((await readState()).zoom, 1.35);

  await page.evaluate(() => switchDoc('md'));
  await settleFrames(page);
  assert.equal((await readState()).zoom, 1);

  await page.evaluate(() => switchDoc('pdf'));
  await settleFrames(page);
  const pdfRestored = await readState();
  assert.equal(pdfRestored.preference, 2.26);
  assert.ok(Math.abs(pdfRestored.zoom - 2.26) < 0.01, JSON.stringify(pdfRestored));
});

test('UX-TOC-R4-P1-1 markdown heading jump bridge calls preventDefault() to stop retries and falls back to unique DOM heading when TOC is unloaded', browserOptions, async t => {
  const page = await openPage(t);

  // Case 1: TOC loaded -> single dispatch, single history record, zero retries
  await page.evaluate(() => mountMarkdownBridge({ withToc: true, duplicateTitle: false }));
  await settleFrames(page);
  await page.evaluate(() => {
    window.triggerMindMapClick({ headingId: 'h-arch', anchor: 'h-arch', title: 'Architecture Overview' });
  });
  await page.waitForTimeout(300);
  const loadedMetrics = await page.evaluate(() => ({
    jumpCalls: window.jumpCalls,
    historyRecords: window.historyRecords,
    toastErrors: window.toastErrors,
    scrollTop: document.querySelector('.ar-reader-scroll').scrollTop,
  }));
  assert.equal(loadedMetrics.jumpCalls, 1);
  assert.equal(loadedMetrics.historyRecords, 1);
  assert.equal(loadedMetrics.toastErrors, 0);
  assert.ok(loadedMetrics.scrollTop > 100, JSON.stringify(loadedMetrics));

  // Case 2: TOC not yet loaded ([]) -> unique DOM heading fallback jumps once cleanly without error toast
  await page.evaluate(() => mountMarkdownBridge({ withToc: false, duplicateTitle: false }));
  await settleFrames(page);
  await page.evaluate(() => {
    window.triggerMindMapClick({ headingId: 'h-arch', anchor: 'h-arch', title: 'Architecture Overview' });
  });
  await page.waitForTimeout(300);
  const fallbackMetrics = await page.evaluate(() => ({
    jumpCalls: window.jumpCalls,
    historyRecords: window.historyRecords,
    toastErrors: window.toastErrors,
    scrollTop: document.querySelector('.ar-reader-scroll').scrollTop,
  }));
  assert.equal(fallbackMetrics.jumpCalls, 1);
  assert.equal(fallbackMetrics.historyRecords, 1);
  assert.equal(fallbackMetrics.toastErrors, 0);
  assert.ok(fallbackMetrics.scrollTop > 100, JSON.stringify(fallbackMetrics));

  // Case 3: TOC not loaded + duplicate heading titles + explicit headingId -> does NOT jump to wrong duplicate or toast error
  await page.evaluate(() => mountMarkdownBridge({ withToc: false, duplicateTitle: true }));
  await settleFrames(page);
  await page.evaluate(() => {
    window.triggerMindMapClick({ headingId: 'h-sum-2', anchor: 'h-sum-2', title: 'Summary' });
  });
  await page.waitForTimeout(150);
  const ambiguousMetrics = await page.evaluate(() => ({
    jumpCalls: window.jumpCalls,
    historyRecords: window.historyRecords,
    toastErrors: window.toastErrors,
    scrollTop: document.querySelector('.ar-reader-scroll').scrollTop,
  }));
  assert.equal(ambiguousMetrics.jumpCalls, 0);
  assert.equal(ambiguousMetrics.historyRecords, 0);
  assert.equal(ambiguousMetrics.toastErrors, 0);
  assert.equal(ambiguousMetrics.scrollTop, 0);
});
