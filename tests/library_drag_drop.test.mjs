import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const library = join(import.meta.dirname, '../src/components/library');
const read = file => readFileSync(join(library, file), 'utf8');
const { outputFiles } = buildSync({
  entryPoints: [join(library, 'libraryDragDrop.ts')], format: 'esm', bundle: true, write: false,
});
const { dragDropPositionToCss, resolveDragDropPlatform, shelfEntryNeedsUpdate } =
  await import('data:text/javascript;base64,' + Buffer.from(outputFiles[0].contents).toString('base64'));

test('logical points on macOS and Linux, physical pixels on Windows', () => {
  const point = { x: 388.5, y: 283 };
  for (const platform of ['macos', 'linux', 'unknown']) {
    for (const dpr of [1, 2, 3]) assert.deepEqual(dragDropPositionToCss(point, platform, dpr), point);
  }
  for (const dpr of [1, 1.25, 1.5, 2]) {
    const physical = { x: point.x * dpr, y: point.y * dpr };
    assert.deepEqual(dragDropPositionToCss(physical, 'windows', dpr), point);
    assert.deepEqual(dragDropPositionToCss(physical, 'win32', dpr), point);
  }
});

test('invalid points never hit a target, invalid scale factors fall back to 1', () => {
  for (const point of [null, undefined, {}, { x: NaN, y: 0 }, { x: 0, y: Infinity }, { x: -Infinity, y: 1 }]) {
    for (const platform of ['macos', 'windows', 'linux']) assert.equal(dragDropPositionToCss(point, platform, 2), null);
  }
  const point = { x: 0, y: -20 };
  for (const dpr of [undefined, null, NaN, Infinity, 0, -1, '2']) {
    assert.deepEqual(dragDropPositionToCss(point, 'windows', dpr), point);
  }
});

test('platform hydration takes precedence over browser hints', () => {
  assert.equal(resolveDragDropPlatform(' Darwin ', 'Windows NT'), 'macos');
  assert.equal(resolveDragDropPlatform('WIN32', '', 'MacIntel'), 'windows');
  assert.equal(resolveDragDropPlatform('linux', '', 'Win32'), 'linux');
  assert.equal(resolveDragDropPlatform('', 'Mozilla/5.0 (Macintosh; Intel Mac OS X)'), 'macos');
  assert.equal(resolveDragDropPlatform('', 'Mozilla/5.0 (Windows NT 10.0)'), 'windows');
  assert.equal(resolveDragDropPlatform(undefined, '', 'Win32'), 'windows');
  assert.equal(resolveDragDropPlatform('', '', 'MacIntel'), 'macos');
  assert.equal(resolveDragDropPlatform('', 'X11; Linux x86_64'), 'linux');
  assert.equal(resolveDragDropPlatform(), '');
});

test('folder moves skip unchanged documents including an implicit root', () => {
  assert.equal(shelfEntryNeedsUpdate({}, { folderID: null }), false);
  assert.equal(shelfEntryNeedsUpdate({ folderID: 'pg' }, { folderID: null }), true);
  assert.equal(shelfEntryNeedsUpdate({ folderID: 'pg' }, { folderID: 'pg' }), false);
  assert.equal(shelfEntryNeedsUpdate({ isPinned: true }, { isPinned: true }), false);
  assert.equal(shelfEntryNeedsUpdate({ isTrashed: false }, { isTrashed: true }), true);
});

test('one native coordinate conversion feeds hover, moves and imports; DOM events already use CSS pixels', () => {
  const src = read('LibraryWorkspace.tsx');
  const listener = src.slice(src.indexOf('.onDragDropEvent('));
  assert.equal(listener.match(/payload\.position/g)?.length, 1);
  assert.match(listener, /resolveDragDropPlatform\(useAexusStore\.getState\(\)\.platform, navigator\.userAgent, navigator\.platform\)/);
  assert.match(listener, /dragDropPositionToCss\(payload\.position, currentPlatform, window\.devicePixelRatio\)/);
  assert.doesNotMatch(src, /\/\s*window\.devicePixelRatio/);
  assert.match(listener, /updateNativeDropHoverAtCss\(cssPos\.x, cssPos\.y\)/);
  assert.match(listener, /applyOwnNativeDropAtCss\(own\.documentIds, cssPos\.x, cssPos\.y\)/);
  assert.match(listener, /elementFromPoint\(cssPos\.x, cssPos\.y\)/);
  assert.match(src, /applyOwnNativeDropAtCss\(own\.documentIds, e\.clientX, e\.clientY\)/);
  const css = read('library.css');
  assert.match(css, /\.al-rows \.al-drop-target \.al-card\s*\{[^}]*inset[^}]*var\(--accent\)/);
  assert.match(css, /\.al-rows \.al-drop-target \.al-folder-cover/);
  assert.match(css, /\.al-sidebar \[data-library-folder\]\.al-drop-target > \.al-folder-row \.al-nav-row/);
});

// Exercise real hit testing and component handlers with only the native IPC boundary stubbed.
const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && 'Set CHROME_PATH to run the headless DOM test',
};
async function libraryPage(t) {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1440, height: 800 }, deviceScaleFactor: 2 });
  const bundle = buildSync({
    bundle: true, write: false, jsx: 'automatic', loader: { '.css': 'empty' }, external: ['node:worker_threads'],
    define: { 'process.env.NODE_ENV': '"production"' },
    stdin: { resolveDir: library, loader: 'tsx', contents: `
      import { createRoot } from 'react-dom/client';
      import { mockWindows, mockIPC } from '@tauri-apps/api/mocks';
      import { emit } from '@tauri-apps/api/event';
      import { LibraryWorkspace } from './LibraryWorkspace';
      import { shelfEntryNeedsUpdate } from './libraryDragDrop';
      import { useAexusStore as store } from '../../store/useAexusStore';
      import { startNativeDocumentDrag } from '../../store/nativeFileDrag';
      Object.assign(window, { isTauri: true, emit, store, startNativeDocumentDrag, calls: [] });
      mockWindows('main');
      const documents = ['a','b','trash'].map(id => ({
        id, title: id, filePath: id+'.md', format: 'md', tags: [], bookmarks: [], pageCount: 1,
        folderID: id === 'b' ? 'pg' : null, isTrashed: id === 'trash', isPinned: false,
      }));
      const folders = [{id:'pg', name:'Programs'}, {id:'sub', name:'SubProgram', parentID:'pg'}, {id:'papers', name:'Papers'}];
      mockIPC((cmd,args) => {
        calls.push([cmd,args]);
        if (cmd === 'list_documents') return documents;
        if (cmd === 'list_folders') return folders;
        if (cmd === 'patch_library_entries') {
          let updated = 0;
          for (const doc of documents) {
            if (args.ids.includes(doc.id) && !doc.isTrashed && shelfEntryNeedsUpdate(doc, args.patch)) {
              Object.assign(doc, args.patch);
              updated++;
            }
          }
          return updated;
        }
        if (cmd === 'start_native_file_drag') return {started:true, stagedPaths:['/test/a.md']};
        return [];
      }, {shouldMockEvents:true});
      store.setState({ platform:'macos', route:{kind:'library',section:'documents'}, documents, folders, libraryView:'grid' });
      createRoot(document.getElementById('root')).render(<LibraryWorkspace/>);
    ` },
  });
  await page.setContent('<style>html,body,#root{margin:0;height:100%}:root{--accent:#06f;--sidebar-selection:#def}</style><div id="root"></div>');
  await page.addStyleTag({ content: read('library.css') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  page.setDefaultTimeout(3000);
  await page.locator('.al-sidebar').waitFor();
  return page;
}

test('Retina Library drag: exact row, batch, no-op, scrolled table, breadcrumbs and trash', browserOptions, async t => {
  const page = await libraryPage(t);
  const tile = '.al-folder-tile[data-library-folder="pg"]';
  const center = selector => page.locator(selector).evaluate(el => {
    const r = el.getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
  });
  const fire = async (type, at, path = '/test/a.md') => page.evaluate(([type, position, path]) =>
    emit('tauri://drag-' + type, { position, paths:[path] }), [type, typeof at === 'string' ? await center(at) : at, path]);
  const hover = async selector => {
    await fire('over', selector);
    assert.equal(await page.locator('.al-drop-target').count(), 1);
    assert.ok(await page.locator(selector).evaluate(el => !!el.closest('.al-drop-target')));
  };

  for (const id of ['a','b']) await page.locator('[data-library-id="'+id+'"]').click({ modifiers:['Meta'] });
  const doc = await center('[data-library-id="a"]');
  await page.mouse.move(doc.x, doc.y);
  await page.mouse.down();
  await page.mouse.move(doc.x + 12, doc.y);
  await page.mouse.up();
  assert.deepEqual(await page.evaluate(() => calls.find(([cmd]) => cmd === 'start_native_file_drag')[1].documentIds), ['a','b']);
  await fire('enter', tile);
  assert.equal(await page.locator(tile + '.al-drop-target').count(), 1);
  const p = await center(tile);
  await fire('over', {x:p.x * 2, y:p.y * 2});
  assert.equal(await page.locator('.al-drop-target').count(), 0);
  await hover('[data-control-id="reader.sidebar.row.documents"]');
  await fire('over', {x:NaN, y:p.y});
  assert.equal(await page.locator('.al-drop-target').count(), 0);
  await hover('[data-control-id="reader.sidebar.row.trash"]');
  for (const id of ['pg','sub']) {
    await hover('.al-sidebar [data-library-folder="'+id+'"] > .al-folder-row .al-nav-row');
    assert.deepEqual(await page.evaluate(() => [...document.querySelectorAll('.al-folder-row .al-nav-row')]
      .filter(el => getComputedStyle(el).outlineStyle === 'solid').map(el => el.innerText)), [id === 'pg' ? 'Programs' : 'SubProgram']);
  }
  await fire('drop', tile);
  assert.deepEqual(await page.evaluate(() => calls.filter(([cmd]) => cmd === 'patch_library_entries')
    .map(([, {kind, ids, patch}]) => [kind, ids, patch.folderID])), [['document', ['a', 'b'], 'pg']]);
  assert.equal(await page.evaluate(() => calls.filter(([cmd]) => cmd === 'list_folders').length), 1);

  await page.evaluate(() => {
    calls.length = 0;
    startNativeDocumentDrag(['b']);
    store.setState({libraryView:'rows'});
  });
  await page.locator('.al-rows').waitFor();
  await page.locator('.al-scroll').evaluate(el => { el.style.height = '140px'; el.style.flex = 'none'; el.scrollTop = 30; });
  assert.ok(await page.locator('.al-scroll').evaluate(el => el.scrollTop > 0));
  await hover(tile);
  assert.match(await page.locator(tile+' .al-card').evaluate(el => getComputedStyle(el).boxShadow), /inset/);
  await fire('drop', tile);
  assert.deepEqual(await page.evaluate(() => calls.map(([cmd]) => cmd)), ['start_native_file_drag','patch_library_entries']);
  await page.evaluate(() => { store.setState({activeFolderId:'sub'}); startNativeDocumentDrag(['b']); });
  await hover('.al-path [data-library-root]');
  await hover('.al-path [data-library-folder="pg"]');
  await fire('leave', null);
  assert.equal(await page.locator('.al-drop-target').count(), 0);
  await page.evaluate(() => emit('aexus://native-drag-end', {operation:'copy'}));
  await fire('drop', '.al-path [data-library-folder="pg"]', '/external/paper.pdf');
  await fire('drop', '.al-path [data-library-root]', '/external/book.epub');
  await fire('drop', {x:Infinity, y:0}, '/external/invalid.pdf');
  assert.deepEqual(await page.evaluate(() => calls.filter(([cmd]) => cmd === 'import_document')
    .map(([,args]) => args.folderId)), ['pg',null]);
});

test('HTML5 sidebar drag highlights only the current row and never drops on Settings', browserOptions, async t => {
  const page = await libraryPage(t);
  const folder = id => `.al-sidebar [data-library-folder="${id}"] > .al-folder-row .al-nav-row`;
  const programs = folder('pg'), sub = folder('sub'), papers = folder('papers');
  const root = '[data-control-id="reader.sidebar.row.documents"]';
  const studies = '[data-control-id="reader.sidebar.row.studysets"]';
  const trash = '[data-control-id="reader.sidebar.row.trash"]';
  const settings = '[data-control-id="reader.sidebar.settings"]';
  const source = '[data-library-id="b"]';
  const fire = (type, selector, related) => page.locator(selector).evaluate((el, [type, related]) => {
    const dataTransfer = new DataTransfer();
    dataTransfer.setData('application/x-aexus-document', 'b');
    return !el.dispatchEvent(new DragEvent(type, {
      bubbles:true, cancelable:true, dataTransfer, relatedTarget:related ? document.querySelector(related) : null,
    }));
  }, [type, related]);
  const check = async selector => {
    assert.equal(await page.locator('.al-sidebar .al-drop-target').count(), selector ? 1 : 0, selector);
    const outlined = await page.evaluate(() => [...document.querySelectorAll('.al-sidebar .al-nav-row')]
      .filter(el => getComputedStyle(el).outlineStyle === 'solid')
      .map(el => [el.innerText, getComputedStyle(el).outlineColor]));
    assert.deepEqual(outlined, selector ? [[await page.locator(selector).innerText(), 'rgb(0, 102, 255)']] : []);
  };
  const over = async selector => {
    assert.ok(await fire('dragover', selector + ' b'));
    await check(selector);
  };

  await over(programs);
  await fire('dragleave', programs + ' b', programs + ' span');
  await check(programs);
  await fire('dragleave', programs, sub);
  await check();
  await over(sub);
  await over(papers);
  await fire('dragend', source);
  await check();
  await over(sub);
  await fire('drop', sub);
  await check();
  assert.ok(await page.locator(root).evaluate(el => el.classList.contains('al-active')));
  for (const row of [studies, root, trash]) {
    await over(row);
    await fire('dragleave', row, settings);
    await check();
    await over(row);
    await fire('dragend', source);
    await check();
  }
  assert.equal(await fire('dragover', settings), false);
  assert.equal(await fire('drop', settings), false);
  await check();
  for (const row of [root, trash]) {
    await over(row);
    await fire('drop', row + ' b');
    await check();
  }
  assert.deepEqual(await page.evaluate(() => calls.filter(([cmd]) => cmd === 'patch_library_entries')
    .map(([, {patch}]) => patch.isTrashed ? 'trash' : patch.folderID)), ['sub', null, 'trash']);
});
