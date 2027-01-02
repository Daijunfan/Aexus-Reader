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

test('EPUB TOC fragment anchors navigate to exact sub-heading positions in continuous, singlePage and spread modes', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1000, height: 500 } });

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
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { DocumentReaderPane } from './DocumentReaderPane';
        import { api } from '../../api/tauri';
        import { useAexusStore } from '../../store/useAexusStore';

        const root = createRoot(document.getElementById('root'));
        const pad = '<p>Paragraph filler for distinct scroll offsets across sections.</p>'.repeat(28);
        const chapters = [
          { index: 0, title: 'Ch1', href: 'c1.xhtml', html: '<h1 id="ch1">Ch1</h1>' + pad + '<h2 id="ch1-deep">Section 1.2</h2>' + pad, plainText: 'Ch1 Section 1.2' },
          {
            index: 1,
            title: 'Ch2',
            href: 'c2.xhtml',
            html: '<h1 id="ch2">Ch2</h1>' + pad + '<h2 id="ch2-s2">Section 2.2</h2>' + pad + '<h3 id="ch2-s2-1">Section 2.2.1</h3>' + pad + '<h3 id="sec two">Section Encoded</h3>' + pad,
            plainText: 'Ch2 Section 2.2 Section 2.2.1 Section Encoded',
          },
        ];
        const toc = [
          {
            id: 'c1',
            title: 'Ch1',
            pageIndex: 0,
            level: 0,
            children: [
              { id: 'c1deep', title: '1.2', pageIndex: 0, anchor: 'ch1-deep', level: 1, children: [] },
            ],
          },
          {
            id: 'c2',
            title: 'Ch2',
            pageIndex: 1,
            anchor: 'ch2',
            level: 0,
            children: [
              { id: 'c2s2', title: '2.2', pageIndex: 1, anchor: 'ch2-s2', level: 1, children: [] },
              { id: 'c2s21', title: '2.2.1', pageIndex: 1, anchor: 'ch2-s2-1', level: 2, children: [] },
              { id: 'c2enc', title: 'Encoded', pageIndex: 1, anchor: 'sec%20two', level: 2, children: [] },
            ],
          },
        ];
        api.getEpubContent = async () => ({ chapters });
        api.getEffectiveToc = async () => toc;
        api.listExcerpts = api.listAnnotations = api.listExtendedNotes = async () => [];
        api.patchDocumentProgress = async doc => doc;
        api.setSetting = async (_k, v) => v;

        window.mountEpub = (mode) => {
          const doc = { id: 'epub-toc-' + mode, title: 'EPUB', filePath: 'book.epub', format: 'epub', pageCount: 2, currentPage: 0, readingProgress: 0, fileSize: 100, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
          useAexusStore.setState({
            platform: 'macos',
            route: { kind: 'document', documentId: doc.id },
            settings: { 'reader.display-mode': mode },
            documents: [doc],
          });
          flushSync(() => root.render(<DocumentReaderPane key={doc.id + '-' + mode} document={doc} studySetId="" toolMode="selectText" activeColorIndex={1} />));
        };
      `,
    },
  });

  await page.setContent('<style>html,body,#root{margin:0;height:100%}</style><div id="root" style="height:500px"></div>');
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderPane.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'EpubPagination.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  for (const mode of ['singlePage', 'continuous', 'twoPage']) {
    await page.evaluate(m => window.mountEpub(m), mode);
    await page.locator('.ar-reader-article').first().waitFor();
    await page.locator('button[title="Document navigator"], button[title="文档导航"]').click();
    await page.locator('[data-control-id="reader.drawer.toc.item.c2s2"]').waitFor();

    await page.locator('[data-control-id="reader.drawer.toc.item.c2s2"]').click();
    await page.waitForTimeout(80);
    const pos1 = await page.evaluate(() => {
      const port = document.querySelector('.ar-reader-scroll');
      return { top: port.scrollTop, left: port.scrollLeft };
    });

    await page.locator('[data-control-id="reader.drawer.toc.item.c2s21"]').click();
    await page.waitForTimeout(80);
    const pos2 = await page.evaluate(() => {
      const port = document.querySelector('.ar-reader-scroll');
      return { top: port.scrollTop, left: port.scrollLeft };
    });

    await page.locator('[data-control-id="reader.drawer.toc.item.c2enc"]').click();
    await page.waitForTimeout(80);
    const pos3 = await page.evaluate(() => {
      const port = document.querySelector('.ar-reader-scroll');
      return { top: port.scrollTop, left: port.scrollLeft };
    });

    if (mode === 'twoPage') {
      assert.ok(pos1.left > 0 && pos2.left >= pos1.left && pos3.left >= pos2.left && pos3.left > 0, `spread mode should scroll horizontally to first cross-chapter fragment: ${JSON.stringify([pos1, pos2, pos3])}`);
    } else {
      assert.ok(pos1.top > 0 && pos2.top > pos1.top && pos3.top > pos2.top, `${mode} mode should land at strictly increasing scrollTop per sub-heading: ${JSON.stringify([pos1, pos2, pos3])}`);
    }

    if (mode === 'singlePage' || mode === 'twoPage') {
      await page.locator('[data-control-id="reader.drawer.toc.item.c1deep"]').click();
      await page.waitForTimeout(80);
      const deepPos = await page.evaluate(() => {
        const port = document.querySelector('.ar-reader-scroll');
        return { top: port.scrollTop, left: port.scrollLeft };
      });
      if (mode === 'twoPage') assert.ok(deepPos.left > 0, `twoPage should jump to Ch1 sub-heading: ${JSON.stringify(deepPos)}`);
      else assert.ok(deepPos.top > 0, `singlePage should jump to Ch1 sub-heading: ${JSON.stringify(deepPos)}`);

      await page.locator('[data-control-id="reader.drawer.toc.item.c1"]').click();
      await page.waitForTimeout(80);
      const rootPos = await page.evaluate(() => {
        const port = document.querySelector('.ar-reader-scroll');
        const c1Disclosure = document.querySelector('[data-control-id="reader.drawer.toc.item.c1"]')?.closest('.ar-toc-row')?.querySelector('.ar-toc-disclosure');
        return { top: port.scrollTop, left: port.scrollLeft, expanded: c1Disclosure?.getAttribute('aria-expanded') };
      });
      if (mode === 'twoPage') assert.equal(rootPos.left, 0, `clicking active Ch1 root in twoPage should return to spread 0: ${JSON.stringify(rootPos)}`);
      else assert.equal(rootPos.top, 0, `clicking active Ch1 root in singlePage should return to top 0: ${JSON.stringify(rootPos)}`);
      assert.equal(rootPos.expanded, 'true', `clicking active Ch1 root after sub-heading jump must not collapse it in ${mode}`);

      await page.locator('[data-control-id="reader.drawer.toc.item.c1"]').click();
      await page.waitForTimeout(40);
      const collapsedAfterRootClick = await page.evaluate(() => {
        const c1Disclosure = document.querySelector('[data-control-id="reader.drawer.toc.item.c1"]')?.closest('.ar-toc-row')?.querySelector('.ar-toc-disclosure');
        return c1Disclosure?.getAttribute('aria-expanded');
      });
      assert.equal(collapsedAfterRootClick, 'false', `clicking Ch1 root while already at chapter top must still collapse (DEV-14) in ${mode}`);

      // Re-expand Ch1, jump to #ch1-deep, then manually scroll back to top (0,0): active TOC must unfreeze to c1 and collapse on 1st click.
      await page.locator('[data-control-id="reader.drawer.toc.item.c1"]').click();
      await page.waitForTimeout(40);
      await page.locator('[data-control-id="reader.drawer.toc.item.c1deep"]').click();
      await page.waitForTimeout(80);
      await page.evaluate(() => {
        const port = document.querySelector('.ar-reader-scroll');
        port.scrollTo({ top: 0, left: 0, behavior: 'instant' });
      });
      await page.waitForFunction(
        () => document.querySelector('[data-control-id="reader.drawer.toc.item.c1"]')?.closest('.ar-toc-row')?.getAttribute('data-active') === 'true',
        null,
        { timeout: 2500 },
      );
      const unfrozen = await page.evaluate(() => ({
        c1Active: document.querySelector('[data-control-id="reader.drawer.toc.item.c1"]')?.closest('.ar-toc-row')?.getAttribute('data-active'),
        c1DeepActive: document.querySelector('[data-control-id="reader.drawer.toc.item.c1deep"]')?.closest('.ar-toc-row')?.getAttribute('data-active'),
      }));
      assert.equal(unfrozen.c1Active, 'true', `manual scroll back to chapter top must unfreeze active TOC to Ch1 root in ${mode}`);
      assert.equal(unfrozen.c1DeepActive, 'false', `manual scroll back to chapter top must clear active sub-heading in ${mode}`);
      await page.locator('[data-control-id="reader.drawer.toc.item.c1"]').click();
      await page.waitForTimeout(40);
      const collapsedOnFirstClickAtTop = await page.evaluate(() =>
        document.querySelector('[data-control-id="reader.drawer.toc.item.c1"]')?.closest('.ar-toc-row')?.querySelector('.ar-toc-disclosure')?.getAttribute('aria-expanded')
      );
      assert.equal(collapsedOnFirstClickAtTop, 'false', `after manual scroll back to top, 1st click on Ch1 root must collapse in ${mode}`);
    }
  }
});

test('Tall 3-chapter continuous EPUB aligns 1st-click cold/eviction/reflow TOC fragment jumps at viewport top', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });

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
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { DocumentReaderPane } from './DocumentReaderPane';
        import { observeContinuousStack, scrollToReaderSheet } from './readerContinuousViewport';
        import { api } from '../../api/tauri';
        import { useAexusStore } from '../../store/useAexusStore';

        const para = (label: string, n: number) => Array.from({ length: n }, (_, i) =>
          '<p>' + label + ' paragraph ' + (i + 1) + ': Distributed storage engines balance write amplification, read latency, and crash recovery guarantees through structured write-ahead logs and compaction strategies.</p>'
        ).join('');
        const chapters = [
          { index: 0, title: 'Ch1', href: 'ch1.xhtml', html: '<h1 id="ch1">Chapter 1</h1>' + para('Ch1', 110), plainText: 'Ch1' },
          {
            index: 1, title: 'Ch2', href: 'ch2.xhtml',
            html: '<h1 id="ch2">Chapter 2</h1>' + para('Sec 2.0', 28)
              + '<h2 id="sec two">Section Two: Percent-Encoded Target</h2>' + para('Sec Two', 28)
              + '<h2 id="sub-2-2">Section 2.2 Replication Logs</h2>' + para('Sec 2.2', 28),
            plainText: 'Ch2 Section Two Section 2.2',
          },
          {
            index: 2, title: 'Ch3', href: 'ch3.xhtml',
            html: '<h1 id="ch3">Chapter 3</h1>' + para('Sec 3.0', 32)
              + '<h2 id="sec-3-1">Section 3.1 LSM Compaction</h2>' + para('Sec 3.1', 32),
            plainText: 'Ch3 Section 3.1',
          },
        ];
        const toc = [
          { id: 'c1', title: 'Ch1', pageIndex: 0, level: 0, children: [] },
          {
            id: 'c2', title: 'Ch2', pageIndex: 1, level: 0,
            children: [
              { id: 'c2s2', title: 'Section Two', pageIndex: 1, anchor: 'sec%20two', level: 1, children: [] },
              { id: 'c2sub', title: 'Section 2.2', pageIndex: 1, anchor: 'sub-2-2', level: 1, children: [] },
            ],
          },
          {
            id: 'c3', title: 'Ch3', pageIndex: 2, level: 0,
            children: [
              { id: 'c3s1', title: 'Section 3.1', pageIndex: 2, anchor: 'sec-3-1', level: 1, children: [] },
            ],
          },
        ];
        api.getEpubContent = async () => ({ chapters });
        api.getEffectiveToc = async () => toc;
        api.listExcerpts = api.listAnnotations = api.listExtendedNotes = async () => [];
        api.patchDocumentProgress = async doc => doc;
        api.setSetting = async (_k, v) => v;

        const doc = { id: 'epub-tall-cont', title: 'Tall EPUB', filePath: 'tall.epub', format: 'epub', pageCount: 3, currentPage: 0, readingProgress: 0, fileSize: 100, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
        useAexusStore.setState({
          platform: 'macos',
          route: { kind: 'document', documentId: doc.id },
          settings: { 'reader.display-mode': 'continuous', 'reader.epub-font-size': '18' },
          documents: [doc],
        });
        window.setEpubFontSize = (size: number) => {
          useAexusStore.setState(s => ({
            settings: { ...s.settings, 'reader.epub-font-size': String(size) },
          }));
        };
        window.observeContinuousStack = observeContinuousStack;
        window.scrollToReaderSheet = scrollToReaderSheet;
        flushSync(() => createRoot(document.getElementById('root')!).render(
          <DocumentReaderPane document={doc} studySetId="" toolMode="selectText" activeColorIndex={1} />
        ));
      `,
    },
  });

  await page.setContent('<style>html,body,#root{margin:0;height:100%}</style><div id="root" style="height:800px"></div>');
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderPane.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(readerDir, 'EpubPagination.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.locator('.ar-reader-article').first().waitFor();
  await page.locator('button[title="Document navigator"], button[title="文档导航"]').click();
  await page.locator('[data-control-id="reader.drawer.toc.item.c2s2"]').waitFor();
  await page.waitForTimeout(80);

  // Ch1 must be tall enough that Ch2 and Ch3 start genuinely unmounted.
  const initialMount = await page.evaluate(() => ({
    ch1Mounted: !!document.querySelector('[data-reader-sheet="0"] .ar-reader-article'),
    ch2Mounted: !!document.querySelector('[data-reader-sheet="1"] .ar-reader-article'),
    ch3Mounted: !!document.querySelector('[data-reader-sheet="2"] .ar-reader-article'),
  }));
  assert.deepEqual(initialMount, { ch1Mounted: true, ch2Mounted: false, ch3Mounted: false }, `Ch2 and Ch3 must start unmounted: ${JSON.stringify(initialMount)}`);

  // Track minHeight pinning on .ar-page-stack across continuous unmount/remount commits.
  await page.evaluate(() => {
    const stack = document.querySelector('.ar-page-stack');
    window.__minHeightPins = [];
    const mo = new MutationObserver(() => {
      if (stack?.style.minHeight) window.__minHeightPins.push(stack.style.minHeight);
    });
    if (stack) mo.observe(stack, { attributes: true, attributeFilter: ['style'] });
  });

  const measure = (anchorId, tocId) => page.evaluate(([id, control]) => {
    const port = document.querySelector('.ar-reader-scroll');
    const stack = document.querySelector('.ar-page-stack');
    const target = document.getElementById('reader-anchor-' + id);
    const tocActive = document.querySelector('[data-control-id="reader.drawer.toc.item.' + control + '"]')?.closest('.ar-toc-row')?.getAttribute('data-active');
    const pageLabel = document.querySelector('.ar-reader-footer-page, [data-control-id="reader.footer.page"]')?.textContent?.trim()
      ?? document.querySelector('.ar-reader-footer')?.textContent?.trim() ?? '';
    if (!port || !target) return { missing: true, tocActive, pageLabel, minHeight: stack?.style.minHeight ?? '' };
    const pr = port.getBoundingClientRect();
    const tr = target.getBoundingClientRect();
    return { delta: tr.top - pr.top, scrollTop: port.scrollTop, tocActive, pageLabel, minHeight: stack?.style.minHeight ?? '' };
  }, [anchorId, tocId]);

  const assertAligned = (label, res, expectedPage) => {
    assert.ok(res && !res.missing, `${label}: target anchor missing (${JSON.stringify(res)})`);
    assert.ok(res.delta >= -4 && res.delta <= 40, `${label}: 1st-click must align in [-4, 40], got ${JSON.stringify(res)}`);
    assert.equal(res.tocActive, 'true', `${label}: expected active TOC row, got ${JSON.stringify(res)}`);
    assert.equal(res.minHeight, '', `${label}: stack minHeight must be released after commit, got ${JSON.stringify(res)}`);
    if (expectedPage) assert.ok(res.pageLabel.includes(expectedPage), `${label}: expected page ${expectedPage} in ${JSON.stringify(res.pageLabel)}`);
  };

  // 1. Cold jump Ch1 -> Ch3 #sec-3-1 before Ch2 ever mounts.
  await page.locator('[data-control-id="reader.drawer.toc.item.c3s1"]').click();
  await page.waitForTimeout(200);
  assertAligned('Cold Ch1 -> Ch3 #sec-3-1', await measure('sec-3-1', 'c3s1'), '3 / 3');

  // 2. Ch3 -> Ch3 #sec-3-1 (from Ch3 top).
  await page.locator('[data-control-id="reader.drawer.toc.item.c3"]').click();
  await page.waitForTimeout(160);
  await page.locator('[data-control-id="reader.drawer.toc.item.c3s1"]').click();
  await page.waitForTimeout(180);
  assertAligned('Same-chapter Ch3 -> Ch3 #sec-3-1', await measure('sec-3-1', 'c3s1'), '3 / 3');

  // 3. Return to Ch1 top, then Ch1 -> Ch2 #sec%20two.
  await page.locator('[data-control-id="reader.drawer.toc.item.c1"]').click();
  await page.waitForTimeout(200);
  await page.locator('[data-control-id="reader.drawer.toc.item.c2s2"]').click();
  await page.waitForTimeout(200);
  assertAligned('Cross-chapter Ch1 -> Ch2 #sec%20two', await measure('sec two', 'c2s2'), '2 / 3');

  // 4. Same-chapter Ch2 -> Ch2 #sub-2-2.
  await page.locator('[data-control-id="reader.drawer.toc.item.c2sub"]').click();
  await page.waitForTimeout(180);
  assertAligned('Same-chapter Ch2 -> Ch2 #sub-2-2', await measure('sub-2-2', 'c2sub'), '2 / 3');

  // 5. Return to Ch1 top, then Ch1 -> Ch2 #sub-2-2.
  await page.locator('[data-control-id="reader.drawer.toc.item.c1"]').click();
  await page.waitForTimeout(200);
  await page.locator('[data-control-id="reader.drawer.toc.item.c2sub"]').click();
  await page.waitForTimeout(200);
  assertAligned('Cross-chapter Ch1 -> Ch2 #sub-2-2', await measure('sub-2-2', 'c2sub'), '2 / 3');

  // 6. Eviction jump Ch2 -> Ch3 #sec-3-1 (evicts Ch1/Ch2 height transitions).
  await page.locator('[data-control-id="reader.drawer.toc.item.c3s1"]').click();
  await page.waitForTimeout(200);
  assertAligned('Eviction Ch2 -> Ch3 #sec-3-1', await measure('sec-3-1', 'c3s1'), '3 / 3');

  // 7. Return to Ch1, change EPUB font size 18 -> 24, then jump Ch1 -> Ch3 #sec-3-1.
  await page.locator('[data-control-id="reader.drawer.toc.item.c1"]').click();
  await page.waitForTimeout(180);
  await page.evaluate(() => window.setEpubFontSize(24));
  await page.waitForTimeout(180);
  await page.locator('[data-control-id="reader.drawer.toc.item.c3s1"]').click();
  await page.waitForTimeout(220);
  assertAligned('Post-font-resize Ch1 -> Ch3 #sec-3-1', await measure('sec-3-1', 'c3s1'), '3 / 3');

  const pinCount = await page.evaluate(() => window.__minHeightPins.length);
  assert.ok(pinCount > 0, `Expected .ar-page-stack minHeight to pin during continuous eviction commits, got ${pinCount}`);

  // 8. Deterministic viewport check: settledFragment survives its own scroll event & re-aligns after preceding-sheet expansion,
  //    but yields immediately once the user manually scrolls away.
  const settledCheck = await page.evaluate(async () => {
    const port = document.createElement('div');
    port.dataset.readerFormat = 'epub';
    port.style.cssText = 'position:fixed;top:0;left:0;width:600px;height:400px;overflow:auto;';
    const stack = document.createElement('div');
    const s0 = document.createElement('div');
    s0.style.height = '1200px';
    s0.innerHTML = '<article class="ar-reader-article"></article>';
    const s1 = document.createElement('div');
    s1.style.cssText = 'height:2000px;position:relative;';
    const a1 = document.createElement('article');
    a1.className = 'ar-reader-article';
    const anchor = document.createElement('h2');
    anchor.id = 'reader-anchor-det-frag';
    anchor.style.cssText = 'position:absolute;top:600px;height:30px;margin:0;';
    a1.appendChild(anchor);
    s1.appendChild(a1);
    stack.append(s0, s1);
    port.appendChild(stack);
    document.body.appendChild(port);

    const dispose = window.observeContinuousStack(port, stack, {
      range: () => {},
      focus: () => {},
      prepare: () => {},
      record: () => {},
    });
    const measureAnchor = () => anchor.getBoundingClientRect().top - port.getBoundingClientRect().top;

    window.scrollToReaderSheet(port, 1, 'sheet', 'det-frag');
    // Settle & flush own scroll event.
    await new Promise(r => setTimeout(r, 40));
    port.dispatchEvent(new Event('scroll'));
    await new Promise(r => setTimeout(r, 40));
    const afterSettle = measureAnchor();

    // Preceding sheet expands asynchronously (+400px): settledFragment must re-align to 0px.
    s0.style.height = '1600px';
    await new Promise(r => setTimeout(r, 60));
    const afterExpansion = measureAnchor();

    // User manually scrolls away (+150px): settledFragment must yield and NOT snap back on subsequent expansion.
    port.scrollTop += 150;
    port.dispatchEvent(new Event('scroll'));
    await new Promise(r => setTimeout(r, 40));
    const afterUserScroll = port.scrollTop;
    s0.style.height = '1900px';
    await new Promise(r => setTimeout(r, 60));
    const afterLateExpansionDelta = measureAnchor();

    dispose();
    port.remove();
    return { afterSettle, afterExpansion, afterUserScroll, afterLateExpansionDelta };
  });
  assert.ok(Math.abs(settledCheck.afterSettle) <= 1, `settledFragment initial align must be ~0, got ${JSON.stringify(settledCheck)}`);
  assert.ok(Math.abs(settledCheck.afterExpansion) <= 1, `settledFragment must survive own scroll and re-align after preceding sheet expansion, got ${JSON.stringify(settledCheck)}`);
  assert.ok(Math.abs(settledCheck.afterLateExpansionDelta) > 100, `settledFragment must yield after manual scroll away, got ${JSON.stringify(settledCheck)}`);
});
