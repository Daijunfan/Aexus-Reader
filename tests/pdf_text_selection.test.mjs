import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const readerDir = join(import.meta.dirname, '../src/components/reader');
const { outputFiles: selBundle } = buildSync({
  entryPoints: [join(readerDir, 'pdfTextSelection.ts')],
  format: 'esm',
  bundle: true,
  write: false,
});
const {
  buildPdfPageTextModel,
  comparePdfCursor,
  computePdfTextSelection,
  hitTestPdfText,
  movePdfTextGesture,
  nextPdfClickCount,
  selectPdfLineAt,
  selectPdfWordAt,
  startPdfTextGesture,
} = await import('data:text/javascript;base64,' + Buffer.from(selBundle[0].contents).toString('base64'));

const { outputFiles: bridgeBundle } = buildSync({
  stdin: {
    resolveDir: readerDir,
    loader: 'ts',
    contents: "export { getActiveReaderTextSelection, setActiveReaderTextSelection } from './readerSelection';",
  },
  format: 'esm',
  bundle: true,
  treeShaking: true,
  write: false,
});
const {
  getActiveReaderTextSelection,
  setActiveReaderTextSelection,
} = await import('data:text/javascript;base64,' + Buffer.from(bridgeBundle[0].contents).toString('base64'));

const { outputFiles: geoBundle } = buildSync({
  entryPoints: [join(readerDir, 'pageGeometry.ts')],
  format: 'esm',
  bundle: true,
  write: false,
});
const { pdfHighlightRuns } = await import(
  'data:text/javascript;base64,' + Buffer.from(geoBundle[0].contents).toString('base64')
);

function cjkLineSpans(chars, y, startX = 0.1, charW = 0.02, lineH = 0.018, withLineBounds = false) {
  const spans = [];
  let x = startX;
  for (const ch of chars) {
    const isPunct = '，。、；：'.includes(ch);
    const h = isPunct ? 0.005 : lineH;
    const top = isPunct ? y + lineH - h : y;
    const w = isPunct ? 0.009 : charW;
    spans.push({
      text: ch,
      x,
      y: top,
      width: w,
      height: h,
      lineBounds: withLineBounds ? { x, y, width: w, height: lineH } : null,
    });
    // Realistic Chinese PDF trailing whitespace after fullwidth punctuation (6-10pt ~ 0.012-0.016).
    x += w + (isPunct ? 0.014 : 0.002);
  }
  return spans;
}

function buildChinesePaperSpans() {
  return [
    ...cjkLineSpans('第一行页首标题内容', 0.08, 0.1, 0.022, 0.02, true),
    ...cjkLineSpans('第二行摘要，深度学习模型。', 0.13, 0.1, 0.02, 0.018, false),
    ...cjkLineSpans('第三行短行结束。', 0.16, 0.1, 0.02, 0.018, false),
    // Large paragraph gap between 0.178 and 0.240
    ...cjkLineSpans('第四行新段落开始，研究方法、实验结果。', 0.24, 0.1, 0.02, 0.018, false),
    ...cjkLineSpans('第五行继续阐述核心结论。', 0.27, 0.1, 0.02, 0.018, false),
  ];
}

test('downward cross-paragraph drag is strictly monotonic across gaps, short lines, and margins', () => {
  const spans = buildChinesePaperSpans();
  const model = buildPdfPageTextModel(spans);
  assert.equal(model.lines.length, 5);
  assert.equal(model.columns.length, 1);

  const anchor = hitTestPdfText(model, { x: 0.15, y: 0.139 }); // Line 1 (第二行)
  assert.ok(anchor);
  assert.equal(anchor.line, 1);

  // Sweep pointer downward through line 1, inter-line gap, short line 2 trailing whitespace,
  // large paragraph gap, left margin, right margin, and down to line 4.
  const path = [
    { x: 0.25, y: 0.139 }, // inside line 1
    { x: 0.45, y: 0.152 }, // inter-line gap between line 1 and 2
    { x: 0.85, y: 0.169 }, // far right whitespace after short line 2
    { x: 0.95, y: 0.205 }, // right margin in large paragraph gap
    { x: 0.02, y: 0.215 }, // left margin in large paragraph gap
    { x: 0.30, y: 0.249 }, // inside line 3 (第四行)
    { x: 0.50, y: 0.279 }, // inside line 4 (第五行)
    { x: 0.50, y: 0.95 },  // far below last line
  ];

  let prev = anchor;
  for (const pt of path) {
    const cur = hitTestPdfText(model, pt);
    assert.ok(cur);
    assert.ok(
      comparePdfCursor(cur, prev) >= 0,
      `monotone violated at (${pt.x}, ${pt.y}): got (${cur.line},${cur.offset}) < prev (${prev.line},${prev.offset})`,
    );
    assert.ok(cur.line >= anchor.line, `never jump above anchor line 1, got line ${cur.line}`);
    const sel = computePdfTextSelection(model, anchor, cur);
    assert.ok(sel);
    assert.ok(!sel.text.includes('第一行'), `downward drag must never select line 0 above anchor: ${sel.text}`);
    prev = cur;
  }

  // Strict invariant: for any two points in the same column, moving down by >= maxLineHeight (or down at x2 >= x1)
  // NEVER decreases cursor position, and line index is monotonically non-decreasing for ALL y2 >= y1 regardless of X.
  const maxLineH = 0.02;
  for (let y1 = 0.02; y1 <= 0.32; y1 += 0.013) {
    for (const x1 of [0.02, 0.15, 0.4, 0.9]) {
      const c1 = hitTestPdfText(model, { x: x1, y: y1 });
      for (const x2 of [0.02, 0.15, 0.4, 0.9]) {
        const cSameOrBelow = hitTestPdfText(model, { x: x2, y: y1 + 0.005 });
        assert.ok(cSameOrBelow.line >= c1.line, `line monotonicity failed (${x1},${y1}) -> (${x2},${y1 + 0.005})`);
        const c2 = hitTestPdfText(model, { x: x2, y: y1 + maxLineH + 0.002 });
        assert.ok(comparePdfCursor(c2, c1) >= 0, `cursor monotonicity failed (${x1},${y1}) -> (${x2},${y1 + maxLineH + 0.002})`);
      }
    }
  }
});

test('upward drag and single-line character-level drag work accurately', () => {
  const model = buildPdfPageTextModel(buildChinesePaperSpans());
  const start = hitTestPdfText(model, { x: 0.4, y: 0.279 });
  const end = hitTestPdfText(model, { x: 0.12, y: 0.139 });
  const up = computePdfTextSelection(model, start, end);
  assert.ok(up);
  assert.equal(up.rects.length, 4);
  assert.ok(up.text.includes('第四行新段落开始，研究方法、实验结果。'));
  assert.ok(!up.text.includes('第一行'));

  // Single-line partial drag on line 1 ("第二行摘要，深度学习模型。")
  const line1 = model.lines[1];
  const single = computePdfTextSelection(model, { line: 1, offset: 3 }, { line: 1, offset: 10 });
  assert.ok(single);
  assert.equal(single.text, '摘要，深度学习');
  assert.equal(single.rects.length, 1);
  assert.equal(single.rects[0].y, line1.near);
  assert.equal(single.rects[0].height, line1.far - line1.near);
});

test('Chinese punctuation tight-ink spans produce exactly 1 continuous uniform-height rect per line with zero gaps', () => {
  const spans = cjkLineSpans('研究表明，深度学习、神经网络，效果显著。', 0.2, 0.08, 0.02, 0.018, false);
  const model = buildPdfPageTextModel(spans);
  assert.equal(model.lines.length, 1);
  const line = model.lines[0];
  assert.equal(line.text, '研究表明，深度学习、神经网络，效果显著。');
  assert.ok(Math.abs(line.lineHeight - 0.018) < 1e-6, `uniform line height must ignore tiny punctuation height: ${line.lineHeight}`);

  // Verify consecutive char cells are bridged continuously with 0 gap
  for (let i = 0; i < line.chars.length - 1; i++) {
    assert.ok(Math.abs(line.chars[i + 1].start - line.chars[i].end) < 1e-9, `zero gap between char ${i} and ${i + 1}`);
  }

  const sel = computePdfTextSelection(model, { line: 0, offset: 0 }, { line: 0, offset: line.chars.length });
  assert.ok(sel);
  assert.equal(sel.rects.length, 1, 'must emit exactly 1 seamless rectangle for the entire line');
  assert.equal(sel.text, '研究表明，深度学习、神经网络，效果显著。');
  assert.ok(Math.abs(sel.rects[0].height - 0.018) < 1e-6);
});

test('English words insert geometric space while Chinese inserts zero spurious spaces', () => {
  const spans = [
    { text: 'Aexus', x: 0.1, y: 0.2, width: 0.08, height: 0.018 },
    { text: 'Reader', x: 0.19, y: 0.2, width: 0.09, height: 0.018 }, // gap = 0.01 > 0.018 * 0.16
    { text: '深', x: 0.1, y: 0.24, width: 0.02, height: 0.018 },
    { text: '度', x: 0.128, y: 0.24, width: 0.02, height: 0.018 }, // gap = 0.008 between CJK -> no space!
  ];
  const model = buildPdfPageTextModel(spans);
  assert.equal(model.lines[0].text, 'Aexus Reader');
  assert.equal(model.lines[1].text, '深度');
});

test('two-column PDF splits true columns in reading order while keeping full-width header intact', () => {
  const spans = [
    // Full-width title
    { text: '学术论文总标题', x: 0.2, y: 0.06, width: 0.6, height: 0.022 },
    // Left column (x: 0.08..0.44)
    { text: '左栏第一行内容', x: 0.08, y: 0.14, width: 0.36, height: 0.016 },
    { text: '左栏第二行内容', x: 0.08, y: 0.17, width: 0.36, height: 0.016 },
    { text: '左栏第三行内容', x: 0.08, y: 0.20, width: 0.36, height: 0.016 },
    // Right column (x: 0.54..0.90), gap = 0.10 > 2.5 * 0.016 = 0.04
    { text: '右栏第一行内容', x: 0.54, y: 0.14, width: 0.36, height: 0.016 },
    { text: '右栏第二行内容', x: 0.54, y: 0.17, width: 0.36, height: 0.016 },
    { text: '右栏第三行内容', x: 0.54, y: 0.20, width: 0.36, height: 0.016 },
  ];
  const model = buildPdfPageTextModel(spans);
  assert.deepEqual(
    model.lines.map(l => l.text),
    ['学术论文总标题', '左栏第一行内容', '左栏第二行内容', '左栏第三行内容', '右栏第一行内容', '右栏第二行内容', '右栏第三行内容'],
  );

  // Dragging down inside left column selects ONLY left column lines 1..3
  const leftStart = hitTestPdfText(model, { x: 0.1, y: 0.148 });
  const leftEnd = hitTestPdfText(model, { x: 0.42, y: 0.208 });
  const leftSel = computePdfTextSelection(model, leftStart, leftEnd);
  assert.ok(leftSel);
  assert.equal(leftSel.rects.length, 3);
  assert.ok(!leftSel.text.includes('右栏'));

  // Dragging from left column into right column flows cleanly from bottom of left column into top of right column
  const rightEnd = hitTestPdfText(model, { x: 0.85, y: 0.148 });
  const crossSel = computePdfTextSelection(model, leftStart, rightEnd);
  assert.ok(crossSel);
  assert.ok(crossSel.text.includes('左栏第三行内容') && crossSel.text.includes('右栏第一行'));
});

test('vertical and rotated PDF pages support RTL CJK column order and 180/270-degree reversed glyph mapping', () => {
  // Traditional vertical CJK columns read right-to-left (x=0.80 before x=0.72)
  const spans = [
    { text: '竖排第二列', x: 0.72, y: 0.1, width: 0.02, height: 0.3, writingDirection: 'vertical' },
    { text: '竖排第一列', x: 0.80, y: 0.1, width: 0.02, height: 0.3, writingDirection: 'vertical' },
  ];
  const model = buildPdfPageTextModel(spans);
  assert.equal(model.lines.length, 2);
  assert.equal(model.lines[0].vertical, true);
  assert.deepEqual(model.lines.map(l => l.text), ['竖排第一列', '竖排第二列']);
  const a = hitTestPdfText(model, { x: 0.81, y: 0.11 });
  const b = hitTestPdfText(model, { x: 0.73, y: 0.39 });
  const sel = computePdfTextSelection(model, a, b);
  assert.ok(sel);
  assert.equal(sel.rects.length, 2);
  assert.ok(sel.rects[0].height > sel.rects[0].width);
  assert.ok(sel.text.startsWith('竖排第一列'), `expected RTL column order, got: ${sel.text}`);
  assert.ok(sel.text.endsWith('竖排第二列'), `expected RTL column order, got: ${sel.text}`);

  // 180-degree rotated horizontal PDF: displayToPage[0] < 0, displayToPage[3] > 0
  const rot180 = [-595, 0, 0, 842, 595, 0];
  const model180 = buildPdfPageTextModel([
    { text: 'ABCD', x: 0.2, y: 0.8, width: 0.4, height: 0.02 },
    { text: 'Hello', x: 0.5, y: 0.7, width: 0.2, height: 0.02 },
    { text: 'World', x: 0.25, y: 0.7, width: 0.2, height: 0.02 },
  ], rot180);
  assert.deepEqual(model180.lines.map(l => l.text), ['ABCD', 'Hello World']);
  // On 180° line 'ABCD' (x=0.2..0.6), 'A' is at right (0.5..0.6) and 'D' is at left (0.2..0.3)
  const rightHalf = computePdfTextSelection(
    model180,
    hitTestPdfText(model180, { x: 0.59, y: 0.81 }),
    hitTestPdfText(model180, { x: 0.41, y: 0.81 }),
  );
  assert.equal(rightHalf?.text, 'AB');
  const leftHalf = computePdfTextSelection(
    model180,
    hitTestPdfText(model180, { x: 0.39, y: 0.81 }),
    hitTestPdfText(model180, { x: 0.21, y: 0.81 }),
  );
  assert.equal(leftHalf?.text, 'CD');

  // 270-degree CW rotated PDF: displayToPage[1] < 0 -> vertical bottom-to-top, columns left-to-right
  const rot270 = [0, -842, -595, 0, 595, 842];
  const model270 = buildPdfPageTextModel([
    { text: 'EFGH', x: 0.28, y: 0.2, width: 0.02, height: 0.4 },
    { text: 'ABCD', x: 0.20, y: 0.2, width: 0.02, height: 0.4 },
  ], rot270);
  assert.equal(model270.lines[0].vertical, true);
  assert.equal(model270.lines[0].reversed, true);
  assert.deepEqual(model270.lines.map(l => l.text), ['ABCD', 'EFGH']);
  // On 270° vertical line 'ABCD' (y=0.2..0.6), 'A' is at bottom (0.5..0.6) and 'D' is at top (0.2..0.3)
  const bottomHalf = computePdfTextSelection(
    model270,
    hitTestPdfText(model270, { x: 0.21, y: 0.59 }),
    hitTestPdfText(model270, { x: 0.21, y: 0.41 }),
  );
  assert.equal(bottomHalf?.text, 'AB');
  const topHalf = computePdfTextSelection(
    model270,
    hitTestPdfText(model270, { x: 0.21, y: 0.39 }),
    hitTestPdfText(model270, { x: 0.21, y: 0.21 }),
  );
  assert.equal(topHalf?.text, 'CD');

  // 90-degree CW rotated displayToPage infers vertical top-to-bottom, columns right-to-left
  const rot90 = [0, 792, 612, 0, 0, 0];
  const rotModel = buildPdfPageTextModel([{ text: 'Rotated', x: 0.3, y: 0.2, width: 0.02, height: 0.2 }], rot90);
  assert.equal(rotModel.lines[0].vertical, true);
  assert.equal(rotModel.lines[0].reversed, false);
});

test('blank page margin double-click and triple-click return null instead of clamping to distant lines', () => {
  const model = buildPdfPageTextModel(buildChinesePaperSpans());
  for (const blank of [
    { x: 0.5, y: 0.01 },  // far above first line
    { x: 0.5, y: 0.85 },  // far below last line
    { x: 0.01, y: 0.14 }, // far left margin
    { x: 0.95, y: 0.17 }, // far trailing whitespace of short line
    { x: 0.25, y: 0.21 }, // large paragraph gap (> 1.5 * lineHeight from lines above/below)
  ]) {
    assert.equal(selectPdfWordAt(model, blank), null, `double-click at (${blank.x},${blank.y}) must return null`);
    assert.equal(selectPdfLineAt(model, blank), null, `triple-click at (${blank.x},${blank.y}) must return null`);
    const g2 = startPdfTextGesture(model, blank, 2, null);
    assert.equal(g2?.selection, null, `double-click gesture at (${blank.x},${blank.y}) must not preselect`);
    assert.equal(g2?.mode, 'char');
    const g3 = startPdfTextGesture(model, blank, 3, null);
    assert.equal(g3?.selection, null, `triple-click gesture at (${blank.x},${blank.y}) must not preselect`);
    assert.equal(g3?.mode, 'char');
  }
});

test('right-aligned short line above two-column body stays in reading order instead of merging into right column', () => {
  const spans = [
    { text: '学术论文总标题', x: 0.2, y: 0.05, width: 0.6, height: 0.022 },
    // Short right-aligned line above the two-column body with > 2.5 * lineHeight vertical gap
    { text: '2026年5月 · 作者甲', x: 0.62, y: 0.10, width: 0.28, height: 0.016 },
    // Two-column body starting at y = 0.17 (gap = 0.17 - 0.116 = 0.054 > 2.5 * 0.016 = 0.04)
    { text: '左栏第一行内容', x: 0.08, y: 0.17, width: 0.36, height: 0.016 },
    { text: '左栏第二行内容', x: 0.08, y: 0.20, width: 0.36, height: 0.016 },
    { text: '左栏第三行内容', x: 0.08, y: 0.23, width: 0.36, height: 0.016 },
    { text: '右栏第一行内容', x: 0.54, y: 0.17, width: 0.36, height: 0.016 },
    { text: '右栏第二行内容', x: 0.54, y: 0.20, width: 0.36, height: 0.016 },
    { text: '右栏第三行内容', x: 0.54, y: 0.23, width: 0.36, height: 0.016 },
    // Synchronized paragraph break inside both columns (> 2.5 * 0.016) must NOT break column reading order
    { text: '左栏第四行内容', x: 0.08, y: 0.30, width: 0.36, height: 0.016 },
    { text: '左栏第五行内容', x: 0.08, y: 0.33, width: 0.36, height: 0.016 },
    { text: '右栏第四行内容', x: 0.54, y: 0.30, width: 0.36, height: 0.016 },
    { text: '右栏第五行内容', x: 0.54, y: 0.33, width: 0.36, height: 0.016 },
  ];
  const model = buildPdfPageTextModel(spans);
  assert.deepEqual(
    model.lines.map(l => l.text),
    [
      '学术论文总标题',
      '2026年5月 · 作者甲',
      '左栏第一行内容',
      '左栏第二行内容',
      '左栏第三行内容',
      '左栏第四行内容',
      '左栏第五行内容',
      '右栏第一行内容',
      '右栏第二行内容',
      '右栏第三行内容',
      '右栏第四行内容',
      '右栏第五行内容',
    ],
  );
});

test('readerSelection active text selection bridge tracks snapshots and respects pane ownership', () => {
  const ownerA = {};
  const ownerB = {};
  setActiveReaderTextSelection(null);
  assert.equal(getActiveReaderTextSelection(), null);
  setActiveReaderTextSelection({ documentId: 'doc-a', pageIndex: 2, text: '  深度学习模型  ' }, ownerA);
  assert.deepEqual(getActiveReaderTextSelection(), { documentId: 'doc-a', pageIndex: 2, text: '深度学习模型' });
  // Unrelated pane clearing must not clobber ownerA's active selection
  setActiveReaderTextSelection(null, ownerB);
  assert.deepEqual(getActiveReaderTextSelection(), { documentId: 'doc-a', pageIndex: 2, text: '深度学习模型' });
  // Owner clearing resets to null
  setActiveReaderTextSelection(null, ownerA);
  assert.equal(getActiveReaderTextSelection(), null);
});

test('double-click selects word/Chinese phrase and triple-click selects full line', () => {
  const spans = [
    { text: '深度学习模型在论文中的应用', x: 0.1, y: 0.2, width: 0.4, height: 0.02 },
    { text: 'Hello', x: 0.1, y: 0.26, width: 0.08, height: 0.02 },
    { text: 'World', x: 0.2, y: 0.26, width: 0.08, height: 0.02 },
  ];
  const model = buildPdfPageTextModel(spans);
  const zhWord = selectPdfWordAt(model, { x: 0.12, y: 0.21 });
  assert.ok(zhWord);
  assert.ok(zhWord.text.length >= 1 && zhWord.text.length <= 4, `expected Chinese word/phrase, got ${zhWord.text}`);
  assert.equal(zhWord.rects.length, 1);

  const enWord = selectPdfWordAt(model, { x: 0.23, y: 0.27 });
  assert.ok(enWord);
  assert.equal(enWord.text, 'World');

  const fullLine = selectPdfLineAt(model, { x: 0.2, y: 0.21 });
  assert.ok(fullLine);
  assert.equal(fullLine.text, '深度学习模型在论文中的应用');
  assert.equal(fullLine.rects.length, 1);

  // Multi-click counter works even when PointerEvent.detail is 0
  const t1 = nextPdfClickCount(null, 100, 50, 50, 0);
  const t2 = nextPdfClickCount(t1, 250, 52, 51, 0);
  const t3 = nextPdfClickCount(t2, 390, 51, 50, 0);
  assert.deepEqual([t1.count, t2.count, t3.count], [1, 2, 3]);
});

test('pdfHighlightRuns merges Chinese punctuation gaps into 1 seamless highlight rect while preserving true column gutters', () => {
  const lineSpans = cjkLineSpans('研究表明，深度学习、神经网络，效果显著。', 0.2, 0.08, 0.02, 0.018, false);
  const lineEnd = Math.max(...lineSpans.map(s => s.x + s.width));
  const selectionRect = { x: 0.08, y: 0.198, width: lineEnd - 0.08, height: 0.022, isNormalized: true };
  const runs = pdfHighlightRuns([selectionRect], lineSpans, 595, 842);
  assert.equal(runs.length, 1, `expected 1 seamless highlight run across Chinese punctuation, got ${runs.length}`);
  assert.ok(runs[0].height >= 0.017, `highlight height must not collapse to punctuation height: ${runs[0].height}`);

  // Two-column gutter (> 0.06 normalized) must still stay split
  const twoColSpans = [
    { text: '左栏正文', x: 0.08, y: 0.3, width: 0.36, height: 0.016 },
    { text: '右栏正文', x: 0.54, y: 0.3, width: 0.36, height: 0.016 },
  ];
  const splitRuns = pdfHighlightRuns(
    [{ x: 0.08, y: 0.298, width: 0.82, height: 0.02, isNormalized: true }],
    twoColSpans,
    595,
    842,
  );
  assert.equal(splitRuns.length, 2, 'true two-column gutter must remain split');

  // P2-03: small-font Chinese line (lineHeight=0.010, gap=0.021) must stay 1 seamless rect in BOTH selection model and pdfHighlightRuns
  const smallFontSpans = [
    { text: '第一段', x: 0.10, y: 0.40, width: 0.06, height: 0.010 },
    { text: '第二段', x: 0.181, y: 0.40, width: 0.06, height: 0.010 }, // gap = 0.021 <= max(0.025, 2.5 * 0.010)
  ];
  const smallModel = buildPdfPageTextModel(smallFontSpans);
  assert.equal(smallModel.lines.length, 1, 'selection model must merge lineHeight=0.010 gap=0.021 into 1 line');
  const smallSel = computePdfTextSelection(
    smallModel,
    { line: 0, offset: 0 },
    { line: 0, offset: smallModel.lines[0].chars.length },
  );
  assert.equal(smallSel?.rects.length, 1);
  const smallRuns = pdfHighlightRuns(
    [{ x: 0.10, y: 0.399, width: 0.141, height: 0.012, isNormalized: true }],
    smallFontSpans,
    595,
    842,
  );
  assert.equal(smallRuns.length, 1, 'pdfHighlightRuns must align with splitGap and emit 1 continuous rect for lineHeight=0.010, gap=0.021');

  // P2-R02: larger heading/body font (lineHeight=0.030, gap=0.065 <= 2.5 * 0.030 = 0.075) must stay 1 seamless rect in BOTH selection model and pdfHighlightRuns
  const largeFontSpans = [
    { text: '第一章', x: 0.10, y: 0.50, width: 0.12, height: 0.030 },
    { text: '引言总论', x: 0.285, y: 0.50, width: 0.16, height: 0.030 }, // gap = 0.065 <= 0.075
  ];
  const largeModel = buildPdfPageTextModel(largeFontSpans);
  assert.equal(largeModel.lines.length, 1, 'selection model must merge lineHeight=0.030 gap=0.065 into 1 line');
  const largeSel = computePdfTextSelection(
    largeModel,
    { line: 0, offset: 0 },
    { line: 0, offset: largeModel.lines[0].chars.length },
  );
  assert.equal(largeSel?.rects.length, 1);
  const largeRuns = pdfHighlightRuns(
    [{ x: 0.10, y: 0.498, width: 0.345, height: 0.034, isNormalized: true }],
    largeFontSpans,
    595,
    842,
  );
  assert.equal(largeRuns.length, 1, 'pdfHighlightRuns must not cap intra-line gap at 0.06 when 2.5 * lineHeight = 0.075');

  // Offset-baseline spans must use anchorHeight (not inflated row envelope height) to stay 1:1 with pdfTextSelection
  for (const [spanH, offset, gapVal] of [
    [0.025, 0.005, 0.065],
    [0.030, 0.005, 0.080],
  ]) {
    const offsetSpans = [
      { text: '左栏词', x: 0.10, y: 0.60, width: 0.12, height: spanH },
      { text: '右栏词', x: 0.22 + gapVal, y: 0.60 + offset, width: 0.12, height: spanH },
    ];
    const offsetModel = buildPdfPageTextModel(offsetSpans);
    assert.equal(offsetModel.lines.length, 2, `selection must split offset-baseline (${spanH}, ${offset}, ${gapVal}) into 2`);
    const offsetRuns = pdfHighlightRuns(
      [{ x: 0.10, y: 0.598, width: 0.24 + gapVal, height: spanH + offset + 0.004, isNormalized: true }],
      offsetSpans,
      595,
      842,
    );
    assert.equal(offsetRuns.length, 2, `pdfHighlightRuns must match selection split (2) for (${spanH}, ${offset}, ${gapVal})`);
  }
});

test('P1-03 mixed-orientation page (horizontal Chinese body + vertical side note): downward drag locks anchor orientation and never reverses focus', () => {
  const spans = [
    { text: '第一行横向正文内容展示', x: 0.10, y: 0.11, width: 0.60, height: 0.018, writingDirection: 'horizontal' },
    { text: '第二行横向正文继续描述', x: 0.10, y: 0.15, width: 0.60, height: 0.018, writingDirection: 'horizontal' },
    { text: '第三行横向正文收尾总结', x: 0.10, y: 0.19, width: 0.60, height: 0.018, writingDirection: 'horizontal' },
    // Vertical side note spanning y = 0.13..0.20 at x = 0.78..0.80
    { text: '侧边竖排旁注内容', x: 0.78, y: 0.13, width: 0.02, height: 0.07, writingDirection: 'vertical' },
  ];
  const model = buildPdfPageTextModel(spans);
  assert.equal(model.lines.length, 4);
  assert.equal(model.lines[0].vertical, false);
  assert.equal(model.lines[1].vertical, false);
  assert.equal(model.lines[2].vertical, false);
  assert.equal(model.lines[3].vertical, true);

  // Start drag on horizontal line 0, then sweep downward at fixed x = 0.79 (right through the vertical side note!)
  const gesture = startPdfTextGesture(model, { x: 0.15, y: 0.119 }, 1, null);
  assert.ok(gesture);
  assert.equal(gesture.anchor.line, 0);
  assert.equal(gesture.anchorVertical, false);

  const probeYs = [0.12, 0.14, 0.18, 0.21];
  let prevLine = gesture.focus.line;
  for (const y of probeYs) {
    movePdfTextGesture(model, gesture, { x: 0.79, y });
    assert.equal(
      model.lines[gesture.focus.line].vertical,
      false,
      `horizontal drag at (0.79, ${y}) must stay in horizontal zone, got line ${gesture.focus.line}`,
    );
    assert.ok(
      gesture.focus.line >= prevLine,
      `focus line must be strictly non-decreasing at y=${y}: got ${gesture.focus.line} < prev ${prevLine}`,
    );
    prevLine = gesture.focus.line;
  }
  assert.equal(gesture.focus.line, 2, 'downward drag past line 2 must end on horizontal line 2');
  assert.ok(!gesture.selection?.text.includes('侧边竖排旁注'), 'horizontal drag must not bleed into vertical side note');

  // Deliberately starting inside the vertical side note locks to vertical orientation
  const vGesture = startPdfTextGesture(model, { x: 0.79, y: 0.131 }, 1, null);
  assert.ok(vGesture);
  assert.equal(vGesture.anchor.line, 3);
  assert.equal(vGesture.anchorVertical, true);
  movePdfTextGesture(model, vGesture, { x: 0.40, y: 0.195 });
  assert.equal(vGesture.focus.line, 3);
  assert.ok(vGesture.selection?.text.includes('侧边竖排旁注'));
});

test('P2-02 upward reverse drag preserves original start anchor for subsequent Shift+Click extension', () => {
  const model = buildPdfPageTextModel(buildChinesePaperSpans());
  // Drag upward from line 3 (第四行) to line 2 (第三行)
  const g = startPdfTextGesture(model, { x: 0.40, y: 0.249 }, 1, null);
  assert.ok(g);
  assert.equal(g.anchor.line, 3);
  const upSel = movePdfTextGesture(model, g, { x: 0.10, y: 0.169 });
  assert.ok(upSel);
  assert.equal(upSel.start.line, 2);
  assert.equal(upSel.end.line, 3);
  // Preserved anchor must be g.anchor (line 3), NOT sorted upSel.start (line 2)
  assert.equal(g.anchor.line, 3);
  const shifted = startPdfTextGesture(model, { x: 0.10, y: 0.139 }, 1, g.anchor);
  assert.ok(shifted?.selection);
  assert.equal(shifted.selection.start.line, 1);
  assert.equal(shifted.selection.end.line, 3);
  assert.ok(shifted.selection.text.includes('第二行摘要'));
  assert.ok(shifted.selection.text.includes('第三行短行'));
  assert.ok(shifted.selection.text.includes('第四行新段落'));
});

const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());

test(
  'real Chromium interactive PDF selection: downward drag never reverses, zero white gaps, double/triple/shift click, Cmd+C copy, and right-click guard',
  { skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless browser test' },
  async t => {
    const browser = await chromium.launch({
      executablePath,
      headless: true,
      args: ['--mute-audio', '--disable-background-networking'],
    });
    t.after(() => browser.close());
    const page = await browser.newPage({ viewport: { width: 1200, height: 900 } });
    const pageErrors = [];
    page.on('pageerror', err => pageErrors.push(String(err)));

    const bundle = buildSync({
      bundle: true,
      write: false,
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
          import { DocumentReaderPane } from './DocumentReaderPane';
          import { getActiveReaderTextSelection } from './readerSelection';
          import { StudyResearchDrawer } from '../study/StudyResearchDrawer';
          import { AiWorkspaceContextObserver } from '../ai/useAiWorkspaceContext';
          import { api } from '../../api/tauri';
          import { useAexusStore } from '../../store/useAexusStore';
          import { useAiAgentStore } from '../../store/useAiAgentStore';

          const png1x1 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a6x0AAAAASUVORK5CYII=';
          const makeLine = (chars, y, startX = 0.1, charW = 0.022, lineH = 0.02) => {
            const out = [];
            let x = startX;
            for (const ch of chars) {
              const punct = '，。、'.includes(ch);
              const h = punct ? 0.006 : lineH;
              const top = punct ? y + lineH - h : y;
              const w = punct ? 0.01 : charW;
              out.push({ text: ch, x, y: top, width: w, height: h });
              x += w + (punct ? 0.015 : 0.002);
            }
            return out;
          };
          const spans = [
            ...makeLine('页首第一行标题', 0.08),
            ...makeLine('第二行研究背景，深度学习模型。', 0.14),
            ...makeLine('第三行短行。', 0.18),
            ...makeLine('第四行新段落开始，实验结果、分析。', 0.27),
            ...makeLine('第五行总结陈词。', 0.31),
          ];
          const doc = {
            id: 'pdf-sel-test', title: '中文学术论文测试.pdf', filePath: '/tmp/test.pdf', format: 'pdf',
            tags: [], bookmarks: [], pageCount: 1, isTrashed: false, isPinned: false, fileSize: 1024,
          };

          api.renderPdfPage = async () => ({
            widthPx: 600, heightPx: 840, pageWidthPt: 595, pageHeightPt: 842, pngBase64: png1x1,
          });
          api.getPdfTextSpans = async () => spans;
          api.getPdfPageLinks = async () => [];
          api.getPdfSelectionLines = async (_id, _p, rects) => rects.map(r => [r]);
          api.listExcerpts = async () => [];
          api.listAnnotations = async () => [];
          api.listExtendedNotes = async () => [];
          api.getDocumentToc = async () => [];
          api.getReadingProgress = async () => null;
          api.saveReadingProgress = async () => {};
          api.searchLibrary = async () => [];
          api.listFlashcards = async () => [];

          useAexusStore.setState({
            platform: 'macos',
            route: { kind: 'document', documentId: doc.id },
            documents: [doc],
            studySets: [],
            settings: { 'reader.display-mode': 'single' },
          });

          const w = window as unknown as Record<string, unknown>;
          w.__getReaderSel = getActiveReaderTextSelection;
          w.__getAiLiveContext = () => useAiAgentStore.getState().liveContext;
          let capturedClipboard = '';
          Object.defineProperty(navigator, 'clipboard', {
            configurable: true,
            value: { writeText: async (text: string) => { capturedClipboard = text; } },
          });
          w.__getClipboard = () => capturedClipboard;

          function Host() {
            const [tool, setTool] = useState<'selectText' | 'hand'>('selectText');
            return <div style={{ width: 1180, height: 820, display: 'flex' }}>
              <AiWorkspaceContextObserver enabled />
              <div style={{ flex: 1, display: 'flex', minWidth: 0 }}>
                <DocumentReaderPane document={doc} studySetId="" toolMode={tool} activeColorIndex={0} onToolChange={t => setTool(t as 'selectText' | 'hand')} />
              </div>
              <StudyResearchDrawer study={null} documents={[doc]} excerpts={[]} activeDocumentId={doc.id} onJump={() => {}} onClose={() => {}} />
            </div>;
          }
          createRoot(document.getElementById('root')!).render(<Host />);
        `,
      },
    });

    await page.setContent(
      '<style>html,body,#root{margin:0;height:100%}:root{--accent:#0066ff;--highlight-blend:multiply;--reader-paper-bg:#fff;--reader-backdrop:#eee;--primary-text:#111;--secondary-text:#555;--divider:#ccc;--card-bg:#fff;--card-elevated:#fff;--card-border:#ccc;--hover-fill:#eef;--subtle-surface:#f5f5f5;--selection-fill:rgba(0,102,255,.2)}</style><script>if(!crypto.randomUUID){let n=0;Object.defineProperty(crypto,"randomUUID",{value:()=>"00000000-0000-4000-8000-"+String(++n).padStart(12,"0")});}</script><div id="root"></div>',
    );
    await page.addStyleTag({ content: readFileSync(join(readerDir, 'ReaderPane.css'), 'utf8') });
    await page.addScriptTag({ content: bundle.outputFiles[0].text });
    try {
      await page.waitForSelector('.ar-reader-page[data-text-status="ready"]', { timeout: 8000 });
    } catch (err) {
      throw new Error(`${err.message}\npageErrors: ${JSON.stringify(pageErrors)}`);
    }

    const box = await page.locator('.ar-reader-page').boundingBox();
    assert.ok(box && box.width > 100 && box.height > 100);
    const pt = (nx, ny) => [box.x + box.width * nx, box.y + box.height * ny];

    // 1. Downward drag from line 1 through inter-line gap, short line whitespace, paragraph gap, and left margin to line 4
    await page.mouse.move(...pt(0.14, 0.15));
    await page.mouse.down();
    await page.mouse.move(...pt(0.85, 0.19), { steps: 3 }); // far right after short line 2
    await page.mouse.move(...pt(0.03, 0.23), { steps: 3 }); // left margin in paragraph gap
    await page.mouse.move(...pt(0.45, 0.32), { steps: 4 }); // line 4

    // During drag: live selection fills exist, native DOM selection is empty, breathing margin matches draft CSS, and line 0 is NEVER highlighted
    const liveInfo = await page.evaluate(() => {
      const fills = Array.from(document.querySelectorAll('[data-live-pdf-selection="true"]'));
      const cs = fills[0] ? getComputedStyle(fills[0]) : null;
      return {
        nativeSel: window.getSelection()?.toString() ?? '',
        count: fills.length,
        tops: fills.map(el => parseFloat(el.style.top)),
        paddingTop: cs?.paddingTop ?? '',
        paddingLeft: cs?.paddingLeft ?? '',
        marginTop: cs?.marginTop ?? '',
        marginLeft: cs?.marginLeft ?? '',
      };
    });
    assert.equal(liveInfo.nativeSel, '', 'native DOM selection must remain empty on PDF pages');
    assert.equal(liveInfo.count, 4, 'must render exactly 1 seamless rect per selected line (lines 1..4)');
    assert.ok(liveInfo.tops.every(top => top >= 13), `line 0 (top=8%) must NEVER be selected: ${JSON.stringify(liveInfo.tops)}`);
    assert.equal(liveInfo.paddingTop, '1px', 'live PDF selection fill must share 1px vertical breathing padding');
    assert.equal(liveInfo.paddingLeft, '1.5px', 'live PDF selection fill must share 1.5px horizontal breathing padding');
    assert.equal(liveInfo.marginTop, '-1px');
    assert.equal(liveInfo.marginLeft, '-1.5px');

    await page.mouse.up();

    // After mouseup: draft fills seamlessly take over (4 continuous rects), excerpt HUD appears, and cross-module consumers receive the selection
    await page.waitForSelector('[data-draft-text-fill="true"]');
    await page.waitForFunction(() => {
      const w = window;
      const ai = w.__getAiLiveContext?.();
      const input = document.querySelector('.study-research-query');
      return Boolean(ai?.selectionText && input?.value);
    });
    const draftInfo = await page.evaluate(() => {
      const fills = Array.from(document.querySelectorAll('[data-draft-text-fill="true"]'));
      const cs = fills[0] ? getComputedStyle(fills[0]) : null;
      return {
        count: fills.length,
        heights: fills.map(el => parseFloat(el.style.height)),
        hudVisible: Boolean(document.querySelector('.ar-excerpt-hud')),
        paddingTop: cs?.paddingTop ?? '',
        paddingLeft: cs?.paddingLeft ?? '',
        bridge: window.__getReaderSel?.(),
        aiContext: window.__getAiLiveContext?.(),
        researchQuery: document.querySelector('.study-research-query')?.value ?? '',
      };
    });
    assert.equal(draftInfo.count, 4, 'draft must have exactly 1 continuous rect per selected line');
    assert.ok(draftInfo.hudVisible, 'excerpt action HUD must appear after PDF text selection');
    assert.ok(draftInfo.heights.every(h => Math.abs(h - 2) < 0.2), `uniform line height expected: ${JSON.stringify(draftInfo.heights)}`);
    assert.equal(draftInfo.paddingTop, liveInfo.paddingTop);
    assert.equal(draftInfo.paddingLeft, liveInfo.paddingLeft);
    assert.equal(draftInfo.bridge?.documentId, 'pdf-sel-test');
    assert.equal(draftInfo.bridge?.pageIndex, 0);
    assert.ok(draftInfo.bridge?.text?.includes('第四行新段落开始，实验结果、分析。'));
    assert.equal(draftInfo.aiContext?.selectionDocumentId, 'pdf-sel-test');
    assert.equal(draftInfo.aiContext?.selectionPageIndex, 0);
    assert.ok(draftInfo.aiContext?.selectionText?.includes('第四行新段落开始，实验结果、分析。'));
    assert.ok(draftInfo.researchQuery.includes('第四行新段落开始'), `research drawer should auto-populate from PDF selection: ${draftInfo.researchQuery}`);

    // 2a. macOS Cmd+C keydown (without DOM copy event) writes draft.text to navigator.clipboard
    const cmdCResult = await page.evaluate(() => {
      const ev = new KeyboardEvent('keydown', { key: 'c', metaKey: true, bubbles: true, cancelable: true });
      document.querySelector('.ar-reader-scroll').dispatchEvent(ev);
      return { prevented: ev.defaultPrevented, clipboard: window.__getClipboard?.() ?? '' };
    });
    assert.equal(cmdCResult.prevented, true, 'Cmd+C keydown must preventDefault for active PDF text draft');
    assert.ok(cmdCResult.clipboard.includes('第四行新段落开始，实验结果、分析。'), `Cmd+C must copy PDF draft text: ${cmdCResult.clipboard}`);
    assert.ok(!cmdCResult.clipboard.includes('页首第一行'));

    // 2b. Dispatch copy event (WebView2/browser fallback) -> writes draft.text to clipboardData
    const copiedText = await page.evaluate(() => {
      let written = '';
      const dt = new DataTransfer();
      const origSet = dt.setData.bind(dt);
      dt.setData = (type, data) => { if (type === 'text/plain') written = data; origSet(type, data); };
      const ev = new ClipboardEvent('copy', { bubbles: true, cancelable: true, clipboardData: dt });
      document.querySelector('.ar-reader-scroll').dispatchEvent(ev);
      return { written, prevented: ev.defaultPrevented };
    });
    assert.equal(copiedText.prevented, true);
    assert.ok(copiedText.written.includes('第二行研究背景') || copiedText.written.includes('研究背景'));
    assert.ok(copiedText.written.includes('第四行新段落开始，实验结果、分析。'));
    assert.ok(!copiedText.written.includes('页首第一行'), `copied text must NEVER include line 0: ${copiedText.written}`);

    // 3. Right-click while draft is active must NOT clear draft or open note menu
    const [rx, ry] = pt(0.5, 0.5);
    await page.mouse.click(rx, ry, { button: 'right' });
    assert.equal(await page.locator('[data-draft-text-fill="true"]').count(), 4);

    // 4. Double-click selects a word/phrase (1 rect)
    const [dx, dy] = pt(0.28, 0.15);
    await page.mouse.click(dx, dy, { clickCount: 2 });
    await page.waitForSelector('[data-draft-text-fill="true"]');
    assert.equal(await page.locator('[data-draft-text-fill="true"]').count(), 1);

    // 5. Triple-click selects the entire visual line (1 rect spanning full line)
    await page.mouse.click(dx, dy, { clickCount: 3 });
    const readCopyText = () => page.evaluate(() => {
      let written = '';
      const dt = new DataTransfer();
      dt.setData = (type, data) => { if (type === 'text/plain') written = data; };
      document.querySelector('.ar-reader-scroll').dispatchEvent(
        new ClipboardEvent('copy', { bubbles: true, cancelable: true, clipboardData: dt }),
      );
      return written;
    });
    assert.equal(await readCopyText(), '第二行研究背景，深度学习模型。');

    // 6. Shift+Click extends the active PDF draft selection downward to line 4
    await page.keyboard.down('Shift');
    await page.mouse.click(...pt(0.45, 0.32));
    await page.keyboard.up('Shift');
    assert.equal(await page.locator('[data-draft-text-fill="true"]').count(), 4);
    const shiftedText = await readCopyText();
    assert.ok(shiftedText.includes('第二行研究背景，深度学习模型。'));
    assert.ok(shiftedText.includes('第四行新段落开始，实验结果、分析。'));
    assert.ok(!shiftedText.includes('页首第一行'));

    // 6b. P2-02: Upward drag from line 4 to line 3, then Shift+Click line 1 must preserve line 4 anchor and select lines 1..4
    await page.mouse.move(...pt(0.45, 0.32)); // line 4 (第五行)
    await page.mouse.down();
    await page.mouse.move(...pt(0.10, 0.28), { steps: 3 }); // line 3 (第四行)
    await page.mouse.up();
    await page.waitForSelector('[data-draft-text-fill="true"]');
    assert.equal(await page.locator('[data-draft-text-fill="true"]').count(), 2);
    await page.keyboard.down('Shift');
    await page.mouse.click(...pt(0.03, 0.15)); // line 1 (第二行), clear of excerpt HUD
    await page.keyboard.up('Shift');
    const upShiftText = await readCopyText();
    assert.equal(await page.locator('[data-draft-text-fill="true"]').count(), 4, `Shift+Click after upward drag must keep original line 4 anchor and select lines 1..4 (text=${JSON.stringify(upShiftText)})`);
    assert.ok(upShiftText.includes('第二行研究背景，深度学习模型。'));
    assert.ok(upShiftText.includes('第三行短行。'));
    assert.ok(upShiftText.includes('第四行新段落开始，实验结果、分析。'));
    assert.ok(upShiftText.includes('第五行总结陈词'), `expected line 4 anchor preserved in upward Shift+Click: ${upShiftText}`);

    // 7. Double-click and triple-click in blank page margin clears previous draft and does NOT select distant lines or open HUD
    await page.mouse.click(...pt(0.95, 0.85), { clickCount: 2 });
    assert.equal(await page.locator('[data-draft-text-fill="true"]').count(), 0);
    assert.equal(await page.locator('.ar-excerpt-hud').count(), 0);
    assert.equal(await page.evaluate(() => window.__getReaderSel?.()), null);
    await page.mouse.click(...pt(0.95, 0.85), { clickCount: 3 });
    assert.equal(await page.locator('[data-draft-text-fill="true"]').count(), 0);
    assert.equal(await page.locator('.ar-excerpt-hud').count(), 0);
  },
);
