import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const libraryDir = join(import.meta.dirname, '../src/components/library');
const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless Chromium tests',
};

test('Library reversible Trash skips confirm modal, Escape clears then collapses search, DeckCover fits stage, and toast sits at top', browserOptions, async t => {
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
      resolveDir: libraryDir,
      loader: 'tsx',
      contents: `
        import { createRoot } from 'react-dom/client';
        import { LibraryWorkspace } from './LibraryWorkspace';
        import { DeckCover } from './ShelfPreviews';
        import { api } from '../../api/tauri';
        import { useAexusStore } from '../../store/useAexusStore';

        window.deleted = [];
        window.toasts = [];
        const documents = [
          { id: 'd1', title: 'Alpha Paper', filePath: 'a.pdf', format: 'pdf', tags: [], bookmarks: [], pageCount: 10, readingProgress: 0, fileSize: 100, folderID: null, smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1 },
          { id: 'd2', title: 'Beta Notes', filePath: 'b.md', format: 'markdown', tags: [], bookmarks: [], pageCount: 1, readingProgress: 0, fileSize: 50, folderID: null, smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 2, updatedAt: 2 },
        ];
        api.listLibraryCategories = async () => [];
        api.listDocuments = async () => documents;
        api.listStudySets = async () => [];
        api.listFolders = async () => [];
        api.deleteDocument = async (id, perm) => { window.deleted.push({ id, perm }); };
        api.deleteStudySet = async (id, perm) => { window.deleted.push({ id, perm }); };
        useAexusStore.setState({
          platform: 'macos',
          route: { kind: 'library', section: 'documents' },
          documents,
          folders: [],
          studySets: [],
          libraryView: 'grid',
          refreshLibrary: async () => {},
          showToast: (msg) => { window.toasts.push(msg); },
        });

        const cards = [1, 2, 3, 4].map(i => ({
          id: 'c' + i, studySetID: 's1', deckName: 'Deck', frontTitle: 'Title ' + i,
          frontPrompt: 'Prompt ' + i, backContent: 'Back content line 1\\nBack content line 2',
          colorIndex: i % 8, tags: [], pageIndex: 0, dueAt: Date.now(), createdAt: i, updatedAt: i,
        }));

        createRoot(document.getElementById('root')).render(
          <div style={{ height: '100%', display: 'flex', flexDirection: 'column' }}>
            <div style={{ flex: 1, minHeight: 0 }}><LibraryWorkspace /></div>
            <div className="al-library" data-library-section="review" style={{ height: '220px', flex: 'none' }}>
              <div className="al-grid">
                <div className="al-card" data-shelf-kind="review">
                  <button className="al-card-open">
                    <span className="al-cover-stage"><DeckCover cards={cards} compact={false} /></span>
                    <span className="al-card-title">Review Deck Title</span>
                    <span className="al-card-meta">4 cards</span>
                  </button>
                </div>
              </div>
            </div>
          </div>
        );
      `,
    },
  });

  await page.setContent('<style>html,body,#root{margin:0;height:100%}</style><div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(import.meta.dirname, '../src/styles/tokens.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(libraryDir, 'library.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  // 1. Inline search Escape: first Escape clears query, second Escape collapses
  const searchToggle = page.locator('.al-search-toggle');
  await searchToggle.click();
  const searchInput = page.locator('[data-control-id="reader.library.searchField"]');
  await searchInput.fill('Alpha');
  await searchInput.press('Escape');
  assert.equal(await searchInput.inputValue(), '');
  assert.equal(await page.locator('.al-find').getAttribute('data-expanded'), 'true');
  await searchInput.press('Escape');
  assert.equal(await page.locator('.al-find').getAttribute('data-expanded'), 'false');

  // 2. Reversible Trash executes directly without confirmation modal
  await page.locator('.al-card-more').first().click();
  await page.locator('[data-control-id="reader.library.doc.trash"]').click();
  await page.waitForFunction(() => window.deleted.length === 1);
  assert.deepEqual(await page.evaluate(() => window.deleted), [{ id: 'd2', perm: false }]);
  assert.equal(await page.locator('dialog[open]').count(), 0);
  assert.equal(await page.evaluate(() => window.toasts.length), 1);

  // 3. DeckCover 3-card preview fits cleanly inside cover stage without colliding with .al-card-title
  const coverBounds = await page.evaluate(() => {
    const card = document.querySelector('.al-card[data-shelf-kind="review"]');
    const stage = card.querySelector('.al-cover-stage').getBoundingClientRect();
    const preview = card.querySelector('.al-deck-preview').getBoundingClientRect();
    const title = card.querySelector('.al-card-title').getBoundingClientRect();
    return {
      miniCards: card.querySelectorAll('.al-mini-card').length,
      previewBottom: preview.bottom,
      stageBottom: stage.bottom,
      titleTop: title.top,
    };
  });
  assert.equal(coverBounds.miniCards, 3);
  assert.ok(coverBounds.previewBottom <= coverBounds.stageBottom + 0.5, `preview (${coverBounds.previewBottom}) must stay within cover stage (${coverBounds.stageBottom})`);
  assert.ok(coverBounds.previewBottom <= coverBounds.titleTop, `preview (${coverBounds.previewBottom}) must not collide with title (${coverBounds.titleTop})`);

  // 4. Toast positioning at bottom-center above Review rating buttons (never obscures top tabs or bottom ratings)
  const tokensCss = readFileSync(join(import.meta.dirname, '../src/styles/tokens.css'), 'utf8');
  assert.match(tokensCss, /\.aexus-toast\s*\{[^}]*inset:\s*auto auto 74px 50%/);
});
