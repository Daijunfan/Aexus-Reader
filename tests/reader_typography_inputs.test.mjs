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

test('Type size & line height inputs allow clearing/free editing without NaN, and Markdown/TXT show typography controls', browserOptions, async t => {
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
      resolveDir: readerDir,
      loader: 'tsx',
      contents: `
        if (typeof Crypto !== 'undefined' && !Crypto.prototype.randomUUID) {
          Object.defineProperty(Crypto.prototype, 'randomUUID', {
            configurable: true,
            value: () => '00000000-0000-4000-8000-' + Math.random().toString(16).slice(2, 14).padEnd(12, '0'),
          });
        }
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { useState } from 'react';
        import { DocumentReaderPane } from './DocumentReaderPane';
        import { ReadingAppearancePanel } from '../common/ReadingAppearancePanel';
        import { api } from '../../api/tauri';
        import { useAexusStore } from '../../store/useAexusStore';

        window.writes = [];
        api.getMarkdownContent = async () => '# Sample\\n\\nParagraph';
        api.listExcerpts = api.listAnnotations = api.listExtendedNotes = api.getEffectiveToc = async () => [];
        api.patchDocumentProgress = async doc => doc;
        api.setSetting = async (k, v) => v;
        useAexusStore.setState({
          setSetting: async (key, value) => {
            window.writes.push([key, value]);
            useAexusStore.setState(s => ({ settings: { ...s.settings, [key]: value } }));
            return true;
          },
        });

        let closePanel = null;
        function App({ doc }) {
          const [open, setOpen] = useState(true);
          closePanel = () => setOpen(false);
          return <>
            <DocumentReaderPane key={doc.id} document={doc} studySetId="" toolMode="selectText" activeColorIndex={1} />
            {open && <ReadingAppearancePanel key={doc.id} reading={{ documentId: doc.id, markdownPaging: true }} onClose={() => setOpen(false)} />}
          </>;
        }
        const root = createRoot(document.getElementById('root'));
        window.closePanel = () => flushSync(() => closePanel?.());
        window.mountDoc = (filePath) => {
          const doc = { id: 'doc-' + filePath, title: filePath, filePath, format: 'markdown', pageCount: 1, currentPage: 0, readingProgress: 0, fileSize: 50, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
          useAexusStore.setState({ route: { kind: 'document', documentId: doc.id }, documents: [doc], settings: {} });
          flushSync(() => root.render(<App key={doc.id} doc={doc} />));
        };
      `,
    },
  });

  await page.addInitScript(() => {
    if (!crypto.randomUUID) crypto.randomUUID = () => '00000000-0000-4000-8000-' + Math.random().toString(16).slice(2, 14).padEnd(12, '0');
  });
  await page.setContent('<!doctype html><style>html,body,#root{margin:0;height:100%}</style><div id="root" style="height:750px"></div>');
  await page.addStyleTag({ content: readFileSync(join(readerDir, '../common/common.css'), 'utf8') + '\n' + readFileSync(join(readerDir, 'ReaderPane.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  for (const file of ['notes.md', 'readme.txt']) {
    await page.evaluate(f => window.mountDoc(f), file);
    await page.locator('.ax-reading-panel').waitFor();
    await page.locator('[data-ax-control="appearance-more"]').click();
    const hasTypography = await page.evaluate(() => ({
      font: Boolean(document.querySelector('.ax-type-settings [role="combobox"]')),
      margin: Boolean(document.querySelector('#ax-reading-more.is-epub')),
      sliders: document.querySelectorAll('#ax-reading-more input[type="range"]').length,
    }));
    assert.equal(hasTypography.font, true, `${file} should show font selector in ReadingAppearancePanel`);
    assert.equal(hasTypography.margin, true, `${file} should show page margin / typography controls in More settings`);
    assert.equal(hasTypography.sliders, 2);
  }

  await page.evaluate(() => { window.closePanel(); window.writes = []; });
  await page.locator('button[title="Reader display"], button[title="阅读显示"]').click();
  const numInputs = page.locator('.ar-reader-settings input[type="number"]');
  assert.equal(await numInputs.count(), 2);

  const sizeInput = numInputs.nth(0);
  await sizeInput.focus();
  await sizeInput.fill('');
  assert.equal(await sizeInput.inputValue(), '', 'clearing input should stay empty while editing');
  await sizeInput.fill('24');
  assert.equal(await sizeInput.inputValue(), '24');
  await sizeInput.press('Enter');
  await page.waitForTimeout(30);

  const lineInput = numInputs.nth(1);
  await lineInput.focus();
  await lineInput.fill('1.8');
  await lineInput.blur();
  await page.waitForTimeout(30);

  const writes = await page.evaluate(() => window.writes);
  assert.deepEqual(writes, [
    ['reader.epub-font-size', '24'],
    ['reader.epub-line-spacing', '1.8'],
  ]);
  assert.equal(writes.some(([, v]) => v === 'NaN'), false);

  // Outside-click unmount commits valid typed edit without requiring prior blur
  await page.evaluate(() => { window.writes = []; });
  await sizeInput.focus();
  await sizeInput.fill('28');
  await page.mouse.click(20, 400);
  await page.waitForFunction(() => !document.querySelector('.ar-reader-settings'));
  assert.deepEqual(await page.evaluate(() => window.writes), [
    ['reader.epub-font-size', '28'],
  ]);

  // Pressing Escape cancels edit and unmounting does not persist it
  await page.evaluate(() => { window.writes = []; });
  await page.locator('button[title="Reader display"], button[title="阅读显示"]').click();
  const reopenLineInput = page.locator('.ar-reader-settings input[type="number"]').nth(1);
  await reopenLineInput.waitFor();
  await reopenLineInput.focus();
  await reopenLineInput.fill('2.2');
  await reopenLineInput.press('Escape');
  await page.waitForFunction(() => !document.querySelector('.ar-reader-settings'));
  assert.deepEqual(await page.evaluate(() => window.writes), []);
  await page.locator('button[title="Reader display"], button[title="阅读显示"]').click();
  const verifyLineInput = page.locator('.ar-reader-settings input[type="number"]').nth(1);
  await verifyLineInput.waitFor();
  assert.equal(await verifyLineInput.inputValue(), '1.8');
});
