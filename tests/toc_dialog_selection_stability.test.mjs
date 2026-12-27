import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const studyDir = join(import.meta.dirname, '../src/components/study');
const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless Chromium tests',
};

test('TocToMindMapDialog does not refetch TOC or reset user selections when activeSheet updates in background', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: 'iife',
    jsx: 'automatic',
    loader: { '.css': 'empty' },
    external: ['node:worker_threads'],
    define: { 'process.env.NODE_ENV': '"production"' },
    stdin: {
      resolveDir: studyDir,
      loader: 'tsx',
      contents: `
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { useState } from 'react';
        import { TocToMindMapDialog } from './TocToMindMapDialog';
        import { api } from '../../api/tauri';

        window.tocCalls = 0;
        api.getEffectiveToc = async () => {
          window.tocCalls++;
          return [
            { id: 'c1', title: 'Chapter 1', pageIndex: 0, level: 0, children: [] },
            { id: 'c2', title: 'Chapter 2', pageIndex: 1, level: 0, children: [
              { id: 'c2-1', title: 'Section 2.1', pageIndex: 1, level: 1, children: [] },
            ] },
          ];
        };

        const doc = { id: 'doc1', title: 'Book', filePath: 'b.epub', format: 'epub', pageCount: 2, currentPage: 0, readingProgress: 0, fileSize: 10, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
        const makeSheet = (n) => ({
          id: 's1',
          title: 'Sheet',
          root: { id: 'root', title: 'Root', labels: [], notes: '', extras: {}, children: n > 0 ? [{ id: 'x' + n, title: 'Node ' + n, labels: [], notes: '', extras: {}, children: [] }] : [] },
          floating: [],
          relationships: [],
        });

        function Harness() {
          const [sheetVersion, setSheetVersion] = useState(0);
          return <>
            <button id="bump-sheet" onClick={() => setSheetVersion(v => v + 1)}>Bump</button>
            <TocToMindMapDialog
              studySetID="study1"
              studyTitle="Study"
              documents={[doc]}
              initialDocumentId="doc1"
              activeSheet={makeSheet(sheetVersion)}
              selectedTopic={{ id: 'sub1', title: 'Target Topic', isRoot: false }}
              onImport={async () => 0}
              onClose={() => {}}
            />
          </>;
        }
        createRoot(document.getElementById('root')).render(<Harness />);
      `,
    },
  });

  await page.setContent('<div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(studyDir, 'tocToMindMap.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  await page.locator('.toc-map-row').first().waitFor();
  assert.equal(await page.evaluate(() => window.tocCalls), 1);

  const depthBtn = page.locator('.toc-map-depth-btn').first();
  await depthBtn.click();
  const c1Box = page.locator('.toc-map-row input[type="checkbox"]').first();
  await c1Box.uncheck();
  assert.equal(await c1Box.isChecked(), false);

  await page.evaluate(() => document.getElementById('bump-sheet').click());
  await page.waitForTimeout(80);
  await page.evaluate(() => document.getElementById('bump-sheet').click());
  await page.waitForTimeout(80);

  assert.equal(await page.evaluate(() => window.tocCalls), 1, 'activeSheet updates must not refetch TOC');
  assert.equal(await c1Box.isChecked(), false, 'user checkbox state must remain intact');
  assert.equal(await depthBtn.getAttribute('aria-pressed'), 'true', 'user depth selection must remain intact');

  const css = readFileSync(join(studyDir, 'tocToMindMap.css'), 'utf8');
  assert.match(css, /\.toc-map-primary-btn\s*\{[^}]*background:\s*var\(--primary-btn-bg\);[^}]*color:\s*var\(--primary-btn-fg\)/s);
  assert.match(css, /\.toc-map-target-toggle button\.active\s*\{[^}]*background:\s*var\(--segmented-thumb\)/s);
});
