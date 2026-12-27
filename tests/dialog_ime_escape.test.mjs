import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const commonDir = join(import.meta.dirname, '../src/components/common');
const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless Chromium tests',
};

test('IME Escape does not dismiss dialogs; post-composition Escape and 2nd-click theme toggle work cleanly', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1200, height: 800 } });

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: 'iife',
    jsx: 'automatic',
    loader: { '.css': 'empty' },
    external: ['node:worker_threads'],
    define: { 'process.env.NODE_ENV': '"production"' },
    stdin: {
      resolveDir: commonDir,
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
        import { ShortcutsModal } from './ShortcutsModal';
        import { LibraryDialog } from '../library/LibraryControls';
        import { TocToMindMapDialog } from '../study/TocToMindMapDialog';
        import { DocumentWorkspace } from '../reader/DocumentWorkspace';
        import { DocumentBrowser } from '../reader/DocumentBrowser';
        import { DocumentAttachSheet } from '../reader/DocumentAttachSheet';
        import { ReaderPDFFoldEditor } from '../reader/ReaderPDFFoldEditor';
        import { VirtualPages } from '../reader/VirtualPages';
        import { DocumentPdfExport } from '../reader/DocumentPdfExport';
        import { DocumentPdfExportPages } from '../reader/DocumentPdfExportPages';
        import { TopicDetailsSheet } from '../mindmap/TopicDetailsSheet';
        import { PresentationView } from '../mindmap/PresentationView';
        import { MapTemplateGallery } from '../mindmap/MapTemplateGallery';
        import { StudyCardRich } from '../study/StudyCardRich';
        import { studySession } from '../mindmap/WorkbookSession';
        import { ThemePopover } from './ThemePopover';
        import { api } from '../../api/tauri';
        import { useAexusStore } from '../../store/useAexusStore';

        api.getMarkdownContent = async () => '# Doc\\n\\nContent';
        api.getEffectiveToc = async () => [
          { id: 'c1', title: 'Ch1', pageIndex: 0, level: 0, children: [] },
          { id: 'c2', title: 'Ch2', pageIndex: 0, level: 0, children: [] },
        ];
        api.listExcerpts = api.listAnnotations = api.listExtendedNotes = api.listStudySets = async () => [];
        api.patchDocumentProgress = async doc => doc;
        api.setSetting = async (_k, v) => v;
        api.listMindmapTemplates = async () => [
          { id: 'tpl-1', name: 'Basic Map', category: 'Structures', subtitle: 'Starter', skeleton: 'tree', theme: 'default', topicCount: 2, sheetCount: 1, searchIndex: '' },
        ];
        api.makeMindmapTemplate = async () => ({
          sheets: [{
            id: 'tpl-s1', title: 'Sheet 1',
            root: { id: 'tpl-r1', title: 'Root', notes: '', labels: [], markers: [], children: [], extras: {}, image: null, task: null },
            floating: [], boundaries: [], summaries: [], relationships: [],
          }],
          resources: {}, metadata: {}, manifest: {},
        });
        api.encodeMindmapFile = async () => '<svg xmlns="http://www.w3.org/2000/svg"/>';

        const root = createRoot(document.getElementById('root'));
        window.store = useAexusStore;

        window.mountShortcuts = () => {
          useAexusStore.setState({ platform: 'macos', showShortcuts: true });
          flushSync(() => root.render(<ShortcutsModal />));
        };

        window.mountLibraryDialog = () => {
          window.libClosed = false;
          flushSync(() => root.render(
            <LibraryDialog title="Test" close={() => { window.libClosed = true; }}>
              <input data-test-input="lib" autoFocus />
            </LibraryDialog>
          ));
        };

        window.mountTocDialog = () => {
          window.tocClosed = false;
          const doc = { id: 'd1', title: 'Book', filePath: 'b.md', format: 'markdown', pageCount: 1, currentPage: 0, readingProgress: 0, fileSize: 10, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
          flushSync(() => root.render(
            <TocToMindMapDialog studySetID="s1" studyTitle="Study" documents={[doc]} initialDocumentId="d1" activeSheet={null} selectedTopic={null} onImport={async () => 0} onClose={() => { window.tocClosed = true; }} />
          ));
        };

        window.mountDocWorkspace = () => {
          const doc = { id: 'doc1', title: 'Book', filePath: 'b.md', format: 'markdown', pageCount: 1, currentPage: 0, readingProgress: 0, fileSize: 10, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
          useAexusStore.setState({ platform: 'macos', route: { kind: 'document', documentId: 'doc1' }, documents: [doc], folders: [], studySets: [], settings: {} });
          flushSync(() => root.render(<DocumentWorkspace documentId="doc1" />));
        };

        window.mountStudyThemePopover = () => {
          window.studyThemeClosed = false;
          flushSync(() => root.render(
            <div>
              <button data-test-outside="true">Outside</button>
              <ThemePopover anchor="right" onClose={() => { window.studyThemeClosed = true; }} />
            </div>
          ));
        };

        window.mountDocumentBrowser = () => {
          window.browserClosed = false;
          const doc = { id: 'd1', title: 'Alpha', filePath: 'a.pdf', format: 'pdf', pageCount: 2, currentPage: 0, readingProgress: 0, fileSize: 10, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
          flushSync(() => root.render(
            <DocumentBrowser kind="picker" docs={[doc]} folders={[]} current="d1" openIds={['d1']} importing={false}
              onOpen={() => {}} onImport={() => {}} onClose={() => { window.browserClosed = true; }} translate={(_zh, en) => en} />
          ));
        };

        const mockPdf = { id: 'pdf1', title: 'Paper.pdf', filePath: '/tmp/paper.pdf', format: 'pdf', pageCount: 5, currentPage: 0, readingProgress: 0, fileSize: 100, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };

        window.mountTopicDetailsSheet = () => {
          window.topicDetailsClosed = false;
          const workbook = {
            id: 'wb1', title: 'Workbook',
            sheets: [{
              id: 's1', title: 'Sheet 1',
              root: { id: 't1', title: 'Root', notes: '', labels: [], markers: [], children: [], extras: {}, image: null, task: null },
              floating: [], boundaries: [], summaries: [], relationships: [],
            }],
            resources: {},
          };
          flushSync(() => root.render(
            <TopicDetailsSheet source={{ sheetID: 's1', topicID: 't1' }} initialTab="notes" workbook={workbook}
              onApply={async () => true} onClose={() => { window.topicDetailsClosed = true; }} />
          ));
        };

        window.mountDocumentAttachSheet = () => {
          window.docAttachClosed = false;
          useAexusStore.setState({ studySets: [], documents: [mockPdf] });
          flushSync(() => root.render(
            <DocumentAttachSheet doc={mockPdf} translate={(_zh, en) => en} onDismiss={() => { window.docAttachClosed = true; }} />
          ));
        };

        window.mountReaderPDFFoldEditor = () => {
          window.pdfFoldClosed = false;
          flushSync(() => root.render(
            <ReaderPDFFoldEditor scopeKey="fold-1" pageCount={5} page={0} busy={false}
              onSave={async () => true} onClose={() => { window.pdfFoldClosed = true; }} />
          ));
        };

        window.mountVirtualPages = () => {
          window.virtualPagesClosed = false;
          useAexusStore.setState({ platform: 'macos', route: { kind: 'document', documentId: mockPdf.id }, documents: [mockPdf], settings: {} });
          flushSync(() => root.render(
            <VirtualPages doc={mockPdf} page={0} mode="create" study=""
              close={() => { window.virtualPagesClosed = true; }} onPending={() => {}}
              beforeSave={async () => true} onSaved={async () => {}} />
          ));
        };

        window.mountDocumentPdfExport = () => {
          window.pdfExportClosed = false;
          useAexusStore.setState({ theme: 'lightWhite', documents: [mockPdf] });
          flushSync(() => root.render(
            <DocumentPdfExport documents={[mockPdf]} activeDocumentId={mockPdf.id} studySetId={null}
              onClose={() => { window.pdfExportClosed = true; }} />
          ));
        };

        window.mountDocumentPdfExportPages = () => {
          window.pdfExportPagesClosed = false;
          flushSync(() => root.render(
            <DocumentPdfExportPages doc={mockPdf} studySetId={null} initial="" annotated={false}
              apply={() => {}} dismiss={() => { window.pdfExportPagesClosed = true; }} />
          ));
        };

        window.mountPresentationView = () => {
          window.presentationClosed = false;
          const sheet = {
            id: 's1', title: 'Sheet 1',
            root: { id: 't1', title: 'Root', notes: '', labels: [], markers: [], children: [], extras: {}, image: null, task: null },
            floating: [], boundaries: [], summaries: [], relationships: [],
          };
          useAexusStore.setState({ platform: 'macos' });
          flushSync(() => root.render(
            <PresentationView sheet={sheet} onExit={() => { window.presentationClosed = true; }} />
          ));
        };

        window.mountStudyCardRich = () => {
          window.studyCardClosed = false;
          const topic = { id: 'card-t1', title: 'Floating Card', labels: ['tag1'], notes: 'Body content', extras: {}, children: [] };
          const sheet = { id: 's1', title: 'Sheet 1', root: { id: 'root', title: 'Root', labels: [], notes: '', extras: {}, children: [topic] }, floating: [], relationships: [], boundaries: [], summaries: [], extras: {} };
          const book = { sheets: [sheet], resources: [], metadata: { activeSheetId: 's1' } };
          api.listFlashcards = async () => [];
          useAexusStore.setState({ dbPath: '/tmp/card-esc.db', route: { kind: 'study', studySetId: 'study-esc' }, documents: [], settings: {} });
          const session = studySession('study-esc');
          const snap = { book, revision: 1, dirty: false, saving: false, conflict: false, error: '' };
          Object.defineProperty(session, 'snapshot', { configurable: true, value: () => snap });
          Object.defineProperty(session, 'captureOwner', { configurable: true, value: () => () => true });
          flushSync(() => root.render(
            <div className="study-shell" style={{ width: 960, height: 760, position: 'relative' }}>
              <div className="study-stage" style={{ position: 'absolute', inset: 0, pointerEvents: 'none' }} />
              <StudyCardRich study="study-esc" node="card-t1" orphaned={[]} flush={async () => true}
                close={() => { window.studyCardClosed = true; }} goTo={() => {}} select={() => {}} />
            </div>
          ));
        };

        window.mountThemeRightWithShortcuts = () => {
          window.themeRightClosed = false;
          useAexusStore.setState({ platform: 'macos', showShortcuts: true, route: { kind: 'study', studySetId: 'study-esc' }, settings: {} });
          flushSync(() => root.render(
            <div>
              <ThemePopover anchor="right" onClose={() => { window.themeRightClosed = true; }} />
              <ShortcutsModal />
            </div>
          ));
        };

        window.mountTemplateGallery = () => {
          window.galleryClosed = false;
          useAexusStore.setState({ platform: 'macos', skeletons: [], settings: {} });
          flushSync(() => root.render(
            <MapTemplateGallery variant="gallery" onClose={() => { window.galleryClosed = true; }} onChoose={async () => {}} />
          ));
        };

        window.mountDocumentBrowserSidebar = () => {
          window.sidebarOpened = [];
          const doc = { id: 'd1', title: 'Alpha', filePath: 'a.pdf', format: 'pdf', pageCount: 2, currentPage: 0, readingProgress: 0, fileSize: 10, tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 };
          flushSync(() => root.render(
            <DocumentBrowser kind="sidebar" docs={[doc]} folders={[]} current="d1" openIds={['d1']} importing={false}
              onOpen={id => { window.sidebarOpened.push(id); }} onImport={() => {}} onClose={() => {}} translate={(_zh, en) => en} />
          ));
        };
      `,
    },
  });

  await page.addInitScript(() => {
    if (!crypto.randomUUID) crypto.randomUUID = () => '00000000-0000-4000-8000-' + Math.random().toString(16).slice(2, 14).padEnd(12, '0');
  });
  await page.setContent('<!doctype html><style>html,body,#root{margin:0;height:100%}</style><div id="root" style="height:800px"></div>');
  await page.addStyleTag({ content: readFileSync(join(commonDir, 'common.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  // 1. ShortcutsModal: IME Escape keeps open, normal Escape closes even when <input type="search"> is focused
  await page.evaluate(() => window.mountShortcuts());
  const searchInput = page.locator('dialog.ax-shortcuts input[type="search"]');
  await searchInput.waitFor();
  await searchInput.focus();
  await page.evaluate(() => {
    const el = document.querySelector('dialog.ax-shortcuts input[type="search"]');
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true, keyCode: 229, bubbles: true, cancelable: true }));
    document.querySelector('dialog.ax-shortcuts').dispatchEvent(new Event('cancel', { cancelable: true }));
  });
  assert.equal(await page.evaluate(() => window.store.getState().showShortcuts), true);
  await page.evaluate(() => {
    const el = document.querySelector('dialog.ax-shortcuts input[type="search"]');
    el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
  });
  await page.waitForTimeout(150);
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.store.getState().showShortcuts), false);

  // 2. LibraryDialog: IME Escape & post-compositionend grace
  await page.evaluate(() => window.mountLibraryDialog());
  await page.locator('dialog.al-dialog[open]').waitFor();
  await page.evaluate(() => {
    const el = document.querySelector('[data-test-input="lib"]');
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
    document.querySelector('dialog.al-dialog').dispatchEvent(new Event('cancel', { cancelable: true }));
  });
  assert.equal(await page.evaluate(() => window.libClosed), false);
  await page.waitForTimeout(150);
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.libClosed), true);

  // 3. TocToMindMapDialog: IME Escape guard + Tab focus trap
  await page.evaluate(() => window.mountTocDialog());
  await page.locator('.toc-map-dialog input[type="search"]').waitFor();
  await page.evaluate(() => {
    const el = document.querySelector('.toc-map-dialog input[type="search"]');
    el.focus();
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true, keyCode: 229, bubbles: true, cancelable: true }));
  });
  assert.equal(await page.evaluate(() => window.tocClosed), false);
  for (let i = 0; i < 15; i++) await page.keyboard.press('Tab');
  assert.equal(await page.evaluate(() => Boolean(document.querySelector('.toc-map-dialog')?.contains(document.activeElement))), true);
  await page.evaluate(() => {
    document.querySelector('.toc-map-dialog input[type="search"]').dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
  });
  await page.waitForTimeout(150);
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.tocClosed), true);

  // 4. DocumentWorkspace reading appearance: non-modal show(), 2nd-click toggle closes cleanly
  await page.evaluate(() => window.mountDocWorkspace());
  const toggleBtn = page.locator('[data-doc-popover-toggle]');
  await toggleBtn.waitFor();
  await toggleBtn.click();
  await page.locator('dialog.ax-theme-right[open]').waitFor();
  assert.equal(await page.locator('dialog.ax-theme-right').getAttribute('aria-modal'), 'false');
  await toggleBtn.click();
  await page.waitForFunction(() => !document.querySelector('dialog.ax-theme-right[open]'));

  // 5. CommonDialog theme-right owns outside-click and Escape directly (e.g. StudyWorkspace)
  await page.evaluate(() => window.mountStudyThemePopover());
  await page.locator('dialog.ax-theme-right[open]').waitFor();
  await page.locator('[data-test-outside="true"]').click();
  assert.equal(await page.evaluate(() => window.studyThemeClosed), true);
  await page.evaluate(() => window.mountStudyThemePopover());
  await page.locator('dialog.ax-theme-right[open]').waitFor();
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.studyThemeClosed), true);

  // 6. DocumentBrowser picker: IME Escape stays open, post-composition Escape dismisses
  await page.evaluate(() => window.mountDocumentBrowser());
  const browserSearch = page.locator('dialog.doc-picker input[type="search"]');
  await browserSearch.waitFor();
  await browserSearch.focus();
  await page.evaluate(() => {
    const el = document.querySelector('dialog.doc-picker input[type="search"]');
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true, keyCode: 229, bubbles: true, cancelable: true }));
    document.querySelector('dialog.doc-picker').dispatchEvent(new Event('cancel', { cancelable: true }));
  });
  assert.equal(await page.evaluate(() => window.browserClosed), false);
  await page.evaluate(() => {
    document.querySelector('dialog.doc-picker input[type="search"]').dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
  });
  await page.waitForTimeout(150);
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.browserClosed), true);

  // 7-12. Post-compositionend immediate cancel/Escape grace on all 6 migrated dialogs
  const migratedCases = [
    { name: 'TopicDetailsSheet', mount: 'mountTopicDetailsSheet', dialog: 'dialog.tds-sheet', input: 'dialog.tds-sheet input.tds-title', flag: 'topicDetailsClosed' },
    { name: 'DocumentAttachSheet', mount: 'mountDocumentAttachSheet', dialog: 'dialog.doc-attach', input: 'dialog.doc-attach input[type="search"]', flag: 'docAttachClosed' },
    { name: 'ReaderPDFFoldEditor', mount: 'mountReaderPDFFoldEditor', dialog: 'dialog.ar-pdf-fold-editor', input: 'dialog.ar-pdf-fold-editor input.ar-pdf-fold-name', flag: 'pdfFoldClosed' },
    { name: 'VirtualPages', mount: 'mountVirtualPages', dialog: 'dialog.ar-virtual-pages', input: 'dialog.ar-virtual-pages input[data-control-id="virtualPDF.title"]', flag: 'virtualPagesClosed' },
    { name: 'DocumentPdfExport', mount: 'mountDocumentPdfExport', dialog: 'dialog.doc-pdf-export', input: 'dialog.doc-pdf-export input[type="number"]', flag: 'pdfExportClosed' },
  ];
  for (const c of migratedCases) {
    await page.evaluate(fn => window[fn](), c.mount);
    const input = page.locator(c.input);
    await input.waitFor();
    await input.focus();
    await page.evaluate(({ dialogSel, inputSel }) => {
      const el = document.querySelector(inputSel);
      const dlg = document.querySelector(dialogSel);
      el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
      el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
      el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
      dlg.dispatchEvent(new Event('cancel', { cancelable: true }));
    }, { dialogSel: c.dialog, inputSel: c.input });
    assert.equal(await page.evaluate(flag => window[flag], c.flag), false, `${c.name} must ignore immediate post-compositionend Escape/cancel`);
    await page.waitForTimeout(150);
    await page.keyboard.press('Escape');
    assert.equal(await page.evaluate(flag => window[flag], c.flag), true, `${c.name} must close on Escape after grace window`);
  }

  // 12. DocumentPdfExportPages: post-compositionend grace inside Page range popover and on dialog
  await page.evaluate(() => window.mountDocumentPdfExportPages());
  await page.locator('dialog.doc-page-dialog[open]').waitFor();
  await page.locator('dialog.doc-page-dialog nav button', { hasText: /Page range|页码范围/ }).click();
  const rangeInput = page.locator('dialog.doc-page-dialog .doc-page-pop input');
  await rangeInput.waitFor();
  await rangeInput.focus();
  await page.evaluate(() => {
    const el = document.querySelector('dialog.doc-page-dialog .doc-page-pop input');
    const dlg = document.querySelector('dialog.doc-page-dialog');
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    dlg.dispatchEvent(new Event('cancel', { cancelable: true }));
  });
  assert.equal(await page.locator('dialog.doc-page-dialog .doc-page-pop').count(), 1, 'DocumentPdfExportPages must ignore immediate post-compositionend cancel');
  assert.equal(await page.evaluate(() => window.pdfExportPagesClosed), false);
  await page.waitForTimeout(150);
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('dialog.doc-page-dialog .doc-page-pop').count(), 0, 'First post-grace Escape closes range popover');
  assert.equal(await page.evaluate(() => window.pdfExportPagesClosed), false);
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.pdfExportPagesClosed), true, 'Second post-grace Escape dismisses DocumentPdfExportPages');

  // 13. PresentationView: post-compositionend grace inside overview search input
  await page.evaluate(() => window.mountPresentationView());
  await page.locator('dialog.mp-stage[open]').waitFor();
  await page.keyboard.press('g');
  const mpSearch = page.locator('dialog.mp-stage .mp-overview input[type="search"]');
  await mpSearch.waitFor();
  await mpSearch.focus();
  await page.evaluate(() => {
    const el = document.querySelector('dialog.mp-stage .mp-overview input[type="search"]');
    const dlg = document.querySelector('dialog.mp-stage');
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    dlg.dispatchEvent(new Event('cancel', { cancelable: true }));
  });
  assert.equal(await page.locator('dialog.mp-stage .mp-overview').count(), 1, 'PresentationView must ignore immediate post-compositionend Escape/cancel');
  assert.equal(await page.evaluate(() => window.presentationClosed), false);
  await page.waitForTimeout(150);
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('dialog.mp-stage .mp-overview').count(), 0, 'First post-grace Escape closes overview');
  assert.equal(await page.evaluate(() => window.presentationClosed), false);
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.presentationClosed), true, 'Second post-grace Escape exits PresentationView');

  // 14. StudyCardRich floating card editor: IME Escape stays open, 1st Escape exits inline tag input, 2nd Escape dismisses card
  await page.evaluate(() => window.mountStudyCardRich());
  await page.locator('.study-rich-card').waitFor();
  const cardComposer = page.locator('.study-rich-card .study-card-composer textarea');
  await cardComposer.focus();
  await page.evaluate(() => {
    const el = document.querySelector('.study-rich-card .study-card-composer textarea');
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  });
  assert.equal(await page.evaluate(() => window.studyCardClosed), false, 'StudyCardRich must ignore immediate post-compositionend Escape');
  await page.waitForTimeout(150);
  await page.locator('.study-rich-card footer button[aria-label="标签"], .study-rich-card footer button[aria-label="Tags"]').click();
  await page.locator('.study-card-tags input').waitFor();
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('.study-card-tags input').count(), 0, 'First Escape closes inline tag editor without closing card');
  assert.equal(await page.evaluate(() => window.studyCardClosed), false);
  await page.keyboard.press('Escape');
  await page.waitForFunction(() => window.studyCardClosed === true, { timeout: 2000 });
  assert.equal(await page.evaluate(() => window.studyCardClosed), true, 'Second Escape dismisses floating StudyCardRich');

  // 15. ReadingAppearancePanel (CommonDialog theme-right) + ShortcutsModal: Escape closes ONLY ShortcutsModal, leaving theme-right open
  await page.evaluate(() => window.mountThemeRightWithShortcuts());
  await page.locator('dialog.ax-theme-right[open]').waitFor();
  await page.locator('dialog.ax-shortcuts[open]').waitFor();
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.store.getState().showShortcuts), false, 'Escape must close foreground ShortcutsModal');
  assert.equal(await page.locator('dialog.ax-shortcuts[open]').count(), 0);
  assert.equal(await page.evaluate(() => window.themeRightClosed), false, 'Escape with ShortcutsModal open must NOT close theme-right');
  assert.equal(await page.locator('dialog.ax-theme-right[open]').count(), 1);
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.themeRightClosed), true, 'Second Escape closes theme-right once modal is gone');

  // 16. MapTemplateGallery: post-compositionend immediate Escape keeps gallery open; after 150ms Escape closes it
  await page.evaluate(() => window.mountTemplateGallery());
  const gallerySearch = page.locator('.mtg-gallery input[type="search"]');
  await gallerySearch.waitFor();
  await gallerySearch.focus();
  await page.evaluate(() => {
    const el = document.querySelector('.mtg-gallery input[type="search"]');
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  });
  assert.equal(await page.evaluate(() => window.galleryClosed), false, 'MapTemplateGallery must ignore immediate post-compositionend Escape');
  assert.equal(await page.locator('.mtg-gallery').count(), 1);
  await page.waitForTimeout(150);
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(() => window.galleryClosed), true, 'MapTemplateGallery must close on Escape after grace window');

  // 17. DocumentBrowser in sidebar mode: Enter within 120ms grace after compositionend does NOT call onOpen
  await page.evaluate(() => window.mountDocumentBrowserSidebar());
  const sidebarSearch = page.locator('aside.doc-sidebar input[type="search"]');
  await sidebarSearch.waitFor();
  await sidebarSearch.focus();
  await page.evaluate(() => {
    const el = document.querySelector('aside.doc-sidebar input[type="search"]');
    el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
  });
  assert.deepEqual(await page.evaluate(() => window.sidebarOpened), [], 'DocumentBrowser sidebar must ignore Enter within 120ms post-compositionend grace');
  await page.waitForTimeout(150);
  await page.keyboard.press('Enter');
  assert.deepEqual(await page.evaluate(() => window.sidebarOpened), ['d1'], 'DocumentBrowser sidebar opens first match on Enter after grace window');
});
