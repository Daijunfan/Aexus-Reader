import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';

const root = join(import.meta.dirname, '..');
const read = (rel) => readFileSync(join(root, rel), 'utf8');

test('all context menus route through unified in-app AppContextMenu with zero OS native popup calls', () => {
  const nativeCtx = read('src/api/nativeContextMenu.ts');
  assert.doesNotMatch(nativeCtx, /popup_native_context_menu/);
  assert.match(nativeCtx, /openAppContextMenu/);

  const actionMenu = read('src/components/common/ActionMenu.tsx');
  assert.doesNotMatch(actionMenu, /showNativeContextMenu|canUseNativeContextMenu/);

  const app = read('src/App.tsx');
  assert.match(app, /<AppContextMenuHost\s*\/>/);

  const tokens = read('src/styles/tokens.css');
  assert.match(tokens, /select\s*\{[\s\S]*appearance:\s*none/);
  assert.match(tokens, /-webkit-inner-spin-button/);
});

test('NotePaper edits directly inline on the PDF page with image paste/drop/upload and zero native select/number controls', () => {
  const notePaper = read('src/components/reader/NotePaper.tsx');
  assert.doesNotMatch(notePaper, /<select\b/);
  assert.doesNotMatch(notePaper, /type="number"/);
  assert.match(notePaper, /onPaste=\{handlePaste\}/);
  assert.match(notePaper, /onDrop=\{handleDrop\}/);
  assert.match(notePaper, /accept="image\/png,image\/jpeg,image\/webp,image\/gif"/);
  assert.match(notePaper, /ar-note-resize-grip/);
  assert.match(notePaper, /ar-note-segment/);

  const pane = read('src/components/reader/DocumentReaderPane.tsx');
  assert.doesNotMatch(pane, /<aside className="ar-note-editor"/);
  assert.match(pane, /activeNote=\{note && note\.pageIndex===p \? note : null\}/);
  assert.match(pane, /api\.saveNoteImage\(dataUrl\)/);

  const sheet = read('src/components/reader/ReaderSheet.tsx');
  assert.match(sheet, /activeNote\?:PdfExtendedNote\|null/);
  assert.match(sheet, /editor=\{activeNote\?\.id===note\.id\?noteEditor:undefined\}/);
});
