import assert from 'node:assert/strict';
import { join } from 'node:path';
import test from 'node:test';
import { build, buildSync } from 'esbuild';

const clozeBundle = buildSync({
  entryPoints: [join(import.meta.dirname, '../src/components/common/clozeText.ts')],
  format: 'esm',
  bundle: true,
  write: false,
});
const { splitClozes } = await import(
  'data:text/javascript;base64,' + Buffer.from(clozeBundle.outputFiles[0].contents).toString('base64')
);

const queueBundle = await build({
  entryPoints: [join(import.meta.dirname, '../src/components/review/ReviewQueueState.ts')],
  format: 'esm',
  bundle: true,
  write: false,
  plugins: [{
    name: 'stub-browser-deps',
    setup(b) {
      b.onResolve({ filter: /\.css$/ }, () => ({ path: 'stub.css', namespace: 'stub' }));
      b.onLoad({ filter: /.*/, namespace: 'stub' }, () => ({ contents: '', loader: 'js' }));
      b.onResolve({ filter: /^(?:katex|@tauri-apps\/.*)$/ }, args => ({ path: args.path, namespace: 'stub-mod' }));
      b.onLoad({ filter: /.*/, namespace: 'stub-mod' }, () => ({
        contents: 'export default { renderToString: s => s, render: () => {} }; export const isTauri = () => false; export const open = async () => {};',
        loader: 'js',
      }));
    },
  }],
});
const { filterReviewCards, initialOptions } = await import(
  'data:text/javascript;base64,' + Buffer.from(queueBundle.outputFiles[0].contents).toString('base64')
);

test('splitClozes supports nested LaTeX braces and hints identically to Rust', () => {
  const parts = splitClozes(String.raw`公式 {{c1::$\frac{a}{b}$::分数}} 和 {{c2::$x^{2}$}} 以及 {{c3::\text{ok}}}`);
  const clozes = parts.filter(p => p.group !== undefined);
  assert.equal(clozes.length, 3);
  assert.deepEqual(clozes[0], { text: String.raw`$\frac{a}{b}$`, group: 1, hint: '分数', index: 0 });
  assert.deepEqual(clozes[1], { text: String.raw`$x^{2}$`, group: 2, hint: undefined, index: 1 });
  assert.deepEqual(clozes[2], { text: String.raw`\text{ok}`, group: 3, hint: undefined, index: 2 });
});

test('splitClozes ignores code highlights, equality operators, template vars, and C++/Rust scope ::', () => {
  for (const plain of [
    'if (a == b && c == d) return;',
    'if (a==b && c==d) return;',
    'template {{var}} and {{x + y}}',
    '```\nif (a == b && c == d)\n==hi==\n{{var}}\n```',
    'inline `==hi==` and `{{var}}`',
  ]) {
    const clozes = splitClozes(plain).filter(p => p.group !== undefined);
    assert.equal(clozes.length, 0, `expected no clozes in: ${plain}`);
  }

  const codeCloze = splitClozes('`{{c1::foo}}` and\n```ts\nconst y = {{c2::bar}};\n```').filter(p => p.group !== undefined);
  assert.deepEqual(codeCloze.map(p => [p.group, p.text]), [[1, 'foo'], [2, 'bar']]);

  const scope = splitClozes('Use {{c1::std::vector}} and {{c2::std::vector<int>}}').filter(p => p.group !== undefined);
  assert.equal(scope.length, 2);
  assert.equal(scope[0].text, 'std::vector');
  assert.equal(scope[0].hint, undefined);
  assert.equal(scope[1].text, 'std::vector<int>');
  assert.equal(scope[1].hint, undefined);

  const hints = splitClozes('Use {{c1::std::vector::动态数组}} and {{c2::Good::hintA}}').filter(p => p.group !== undefined);
  assert.equal(hints.length, 2);
  assert.equal(hints[0].text, 'std::vector');
  assert.equal(hints[0].hint, '动态数组');
  assert.equal(hints[1].text, 'Good');
  assert.equal(hints[1].hint, 'hintA');

  const hl = splitClozes('这是==重点==内容 and ==key term== and <span class="cloze">span term</span>').filter(p => p.group !== undefined);
  assert.deepEqual(hl.map(p => [p.group, p.text]), [[1, '重点'], [2, 'key term'], [3, 'span term']]);
});

test('filterReviewCards due sort prioritizes Relearning < Learning < Review < New before dueAt', () => {
  const base = {
    studySetID: 's1', deckName: 'D', questionMode: 'frontBack',
    frontTitle: 'T', frontPrompt: 'P', backContent: 'B', clozeMarkup: '',
    tags: [], colorIndex: 0, isStarred: false, createdAt: 1,
    stability: 1, difficulty: 5, elapsedDays: 0, scheduledDays: 1,
    reps: 1, lapses: 0, sm2EaseFactor: 2.5, sm2Interval: 1,
  };
  const cards = [
    { ...base, id: 'new-old', state: 0, dueAt: 100 },
    { ...base, id: 'review-old', state: 2, dueAt: 200 },
    { ...base, id: 'learn-later', state: 1, dueAt: 900 },
    { ...base, id: 'relearn-latest', state: 3, dueAt: 1000 },
    { ...base, id: 'relearn-earlier', state: 3, dueAt: 500 },
  ];
  const sorted = filterReviewCards(cards, { ...initialOptions, sort: 'due' }, '', 2000, 0.5, new Map(), new Map());
  assert.deepEqual(
    sorted.map(c => c.id),
    ['relearn-earlier', 'relearn-latest', 'learn-later', 'review-old', 'new-old'],
  );
});
