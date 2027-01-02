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

test('CardExcerpt and RichMarkdown render Markdown blocks, tables, math and interactive clozes; tag input has placeholder', browserOptions, async t => {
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
        if (typeof Crypto !== 'undefined' && !Crypto.prototype.randomUUID) {
          Object.defineProperty(Crypto.prototype, 'randomUUID', {
            configurable: true,
            value: () => '00000000-0000-4000-8000-' + Math.random().toString(16).slice(2, 14).padEnd(12, '0'),
          });
        }
        import { createRoot } from 'react-dom/client';
        import { CardExcerpt } from './StudyCardSources';
        import { StudyCardRich } from './StudyCardRich';
        import { RichMarkdown } from '../review/ReviewContent';
        import { studySession } from '../mindmap/WorkbookSession';
        import { useAexusStore } from '../../store/useAexusStore';
        import { api } from '../../api/tauri';

        const mdWithClozes = [
          '# {{c1::Core Theorem::hint1}}',
          '',
          '---',
          '',
          '| Col A | Col B |',
          '| --- | --- |',
          '| {{c2::alpha}} | $x_1 + y_2$ |',
          '',
          '- Item with **bold** and \`inline_code\` and \`{{c3::foo}}\`',
          '- [x] Task done',
          '',
          '> Quoted insight with [link](https://example.com)',
          '',
          '\`\`\`ts',
          'const x = 1;',
          'const y = {{c4::bar}};',
          '\`\`\`',
          '',
          '$$',
          '\\\\sum_{i=1}^n a_i',
          '$$',
          '',
          '$$x + {{c5::y}} = z$$',
        ].join('\\n');

        const topic = {
          id: 't1',
          title: 'Card Title',
          labels: [],
          notes: mdWithClozes,
          extras: {},
          children: [],
        };
        const sheet = { id: 's1', title: 'Sheet', root: { id: 'root', title: 'Root', labels: [], notes: '', extras: {}, children: [topic] }, floating: [], relationships: [], boundaries: [], summaries: [], extras: {} };
        const book = { sheets: [sheet], resources: [], metadata: { activeSheetId: 's1' } };
        api.listExcerpts = async () => [];
        api.listFlashcards = async () => [];
        useAexusStore.setState({ dbPath: '/tmp/test.db', documents: [], settings: {} });
        const session = studySession('study1');
        const snap = { book, revision: 1, dirty: false, saving: false, conflict: false, error: '' };
        Object.defineProperty(session, 'snapshot', {
          value: () => snap,
        });

        createRoot(document.getElementById('root')).render(
          <div className="study-shell" style={{ width: 960, height: 760, position: 'relative' }}>
            <div className="study-stage" style={{ position: 'absolute', inset: 0, pointerEvents: 'none' }} />
            <div style={{ maxWidth: 500 }}>
              <div id="excerpt-static"><CardExcerpt text={mdWithClozes} recall={false} /></div>
              <div id="excerpt-recall"><CardExcerpt text={mdWithClozes} recall={true} /></div>
              <div id="review-answer"><RichMarkdown text={mdWithClozes} /></div>
            </div>
            <StudyCardRich study="study1" node="t1" orphaned={[]} flush={async () => true} close={() => {}} goTo={() => {}} select={() => {}} />
          </div>
        );
      `,
    },
  });

  await page.setContent('<!doctype html><div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(studyDir, 'StudyCardRich.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.locator('#excerpt-static .ax-rich-md').waitFor();

  const snapshot = await page.evaluate(() => {
    const box = document.querySelector('#excerpt-static');
    return {
      h1Text: box.querySelector('h1')?.textContent ?? '',
      hrCount: box.querySelectorAll('hr').length,
      tableRows: box.querySelectorAll('table tbody tr').length,
      thCount: box.querySelectorAll('table th').length,
      listItems: box.querySelectorAll('ul li').length,
      blockquoteText: box.querySelector('blockquote')?.textContent ?? '',
      linkHref: box.querySelector('blockquote a')?.getAttribute('href') ?? '',
      codeText: box.querySelector('pre code')?.textContent ?? '',
      katexCount: box.querySelectorAll('.katex').length,
      katexDisplayCount: box.querySelectorAll('.katex-display').length,
      clozeMarks: box.querySelectorAll('mark.study-card-cloze').length,
      rawText: box.textContent ?? '',
      recallRawText: document.querySelector('#excerpt-recall')?.textContent ?? '',
    };
  });

  assert.match(snapshot.h1Text, /Core Theorem/);
  assert.equal(snapshot.hrCount, 1);
  assert.equal(snapshot.thCount, 2);
  assert.equal(snapshot.tableRows, 1);
  assert.equal(snapshot.listItems, 2);
  assert.match(snapshot.blockquoteText, /Quoted insight/);
  assert.equal(snapshot.linkHref, 'https://example.com');
  assert.match(snapshot.codeText, /const x = 1;/);
  assert.match(snapshot.codeText, /bar/);
  assert.equal(snapshot.katexCount, 3);
  assert.equal(snapshot.katexDisplayCount, 2);
  assert.equal(snapshot.clozeMarks, 4);
  assert.ok(!snapshot.rawText.includes('AEXUSCLOZE'));
  assert.ok(!snapshot.rawText.includes('AEXUSMATH'));
  assert.ok(!snapshot.recallRawText.includes('AEXUSCLOZE'));
  assert.ok(!snapshot.recallRawText.includes('AEXUSMATH'));

  const recallBtn = page.locator('#excerpt-recall button.study-card-cloze').first();
  assert.equal(await recallBtn.getAttribute('aria-pressed'), 'false');
  assert.equal(await recallBtn.textContent(), '[hint1]');
  await recallBtn.click();
  assert.equal(await recallBtn.getAttribute('aria-pressed'), 'true');
  assert.match(await recallBtn.textContent(), /Core Theorem/);

  await page.locator('.study-rich-card footer button[aria-label="标签"], .study-rich-card footer button[aria-label="Tags"]').click();
  const tagInput = page.locator('.study-card-tags input');
  await tagInput.waitFor();
  assert.ok((await tagInput.getAttribute('placeholder') ?? '').length > 0, 'tag input should have placeholder');
});

test('ReviewClozeFlow, answerText, ReviewWorkbench back, StudyCardRich composer, block html cloze, task checkbox bounds, and ReviewMapNeighborhood', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1200, height: 900 } });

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
        if (typeof Crypto !== 'undefined' && !Crypto.prototype.randomUUID) {
          Object.defineProperty(Crypto.prototype, 'randomUUID', {
            configurable: true,
            value: () => '00000000-0000-4000-8000-' + Math.random().toString(16).slice(2, 14).padEnd(12, '0'),
          });
        }
        import { useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { StudyCardRich } from './StudyCardRich';
        import { RichMarkdown, splitClozes } from '../review/ReviewContent';
        import { ReviewClozeFlow } from '../review/ReviewClozeFlow';
        import { answerText } from '../review/ReviewPrompt';
        import { ReviewWorkbench } from '../review/ReviewWorkbench';
        import { ReviewMapNeighborhood } from '../review/ReviewMapNeighborhood';
        import { studySession } from '../mindmap/WorkbookSession';
        import { useAexusStore } from '../../store/useAexusStore';
        import { api } from '../../api/tauri';

        const clozeMd = [
          '# Section Title',
          '',
          '---',
          '',
          '| Grade | Meaning |',
          '| --- | --- |',
          '| **{{c1::Good::hintA}}** | Remembered |',
          '',
          '- [x] Task item with **bold**',
          '',
          '\`\`\`ts',
          'function add(a: number) {',
          '  return a + 1;',
          '}',
          '\`\`\`',
          '',
          '$$R(t) = {{c2::e^{-t/S}}}$$',
        ].join('\\n');

        const nonMathTableAndCode = [
          'Rating Comparison Table',
          '| Rating | Action |',
          '| --- | --- |',
          '| Again | Reset |',
          '| Good | Advance |',
          '',
          '\`\`\`python',
          'def step(x):',
          '  return x + 1',
          '\`\`\`',
        ].join('\\n');
        const computedAnswer = answerText(nonMathTableAndCode, 'Rating Comparison Table', '', []);
        window.__computedAnswer = computedAnswer;

        const blockHtmlMath = '<div>$$a + AEXUSCLOZEC0E = b$$</div>';

        const browserCard = {
          id: 'card-1', studySetID: 'study1', documentID: 'doc1', pageIndex: 0,
          deckName: 'Deck', questionMode: 'frontBack',
          frontTitle: 'Rating Comparison Table', frontPrompt: 'Rating Comparison Table',
          backContent: nonMathTableAndCode, clozeMarkup: '', tags: [], colorIndex: 0,
          isStarred: false, state: 0, dueAt: Date.now(), stability: 1, difficulty: 5,
          elapsedDays: 0, scheduledDays: 1, reps: 0, lapses: 0, createdAt: 1, updatedAt: 1,
        };

        const neighborTopic = {
          id: 'n1', title: '## Heading Title', labels: [],
          notes: '---\\n\\n## Formula Detail\\n\\n$$\\n\\\\frac{a + b}{c + d}\\n$$',
          extras: {}, children: [],
        };
        const siblingTopic = {
          id: 'n2', title: '### Sibling Heading\\n---', labels: [], notes: '', extras: {}, children: [],
        };
        const topic = {
          id: 't1', title: 'Task Card', labels: [],
          notes: '- [x] Verify checkbox width stays compact and readable inside card',
          extras: {}, children: [],
        };
        const sheet = { id: 's1', title: 'Sheet', root: { id: 'root', title: 'Root', labels: [], notes: '', extras: {}, children: [topic] }, floating: [], relationships: [], boundaries: [], summaries: [], extras: {} };
        const book = { sheets: [sheet], resources: [], metadata: { activeSheetId: 's1' } };
        api.listExcerpts = async () => [];
        api.listFlashcards = async () => [];
        useAexusStore.setState({ dbPath: '/tmp/test2.db', documents: [], settings: {} });
        const session = studySession('study1');
        const snap = { book, revision: 1, dirty: false, saving: false, conflict: false, error: '' };
        Object.defineProperty(session, 'snapshot', { value: () => snap });

        function Demo() {
          const [shownIds, setShownIds] = useState<number[]>([]);
          const tokens = splitClozes(clozeMd);
          return <div className="study-shell" style={{ width: 1100, height: 860, position: 'relative' }}>
            <div className="study-stage" style={{ position: 'absolute', inset: 0, pointerEvents: 'none' }} />
            <div id="cloze-flow">
              <ReviewClozeFlow tokens={tokens} activeGroup={undefined} groupOnly={false}
                shown={part => shownIds.includes(part.index)} nextIndex={0} working={false}
                t={(zh) => zh} toggle={idx => setShownIds(prev => prev.includes(idx) ? prev.filter(x => x !== idx) : [...prev, idx])}/>
            </div>
            <div id="answer-render"><RichMarkdown text={computedAnswer}/></div>
            <div id="block-html-math">
              <RichMarkdown text={blockHtmlMath} clozePattern={/(AEXUSCLOZEC\\d+E)/g}
                resolveClozeText={(_tok, inMath) => inMath ? '\\\\text{[•••]}' : '[•••]'}/>
            </div>
            <div id="workbench-wrap" style={{ width: 620, height: 260 }}>
              <ReviewWorkbench
                opt={{ tab: 'cardBrowser', search: '', sort: 'due', dueOnly: false, starredOnly: false, compact: false, multiSelect: false, selectedCardIDs: [], deckName: '', tag: '', documentID: '', colorIndex: -1, rating: 0 }}
                patch={() => {}} cards={[browserCard]} all={[browserCard]} card={browserCard}
                studyId="study1" scopedStats={false} select={() => {}} back={true} t={zh => zh}
                revision={1} logs={[]} deckControls={{ busy: false, onOpenDeck: () => {}, onRenameDeck: () => {}, onNewCard: () => {}, onGenerate: () => {}, onExport: () => {} }}
                onEdit={() => {}}/>
            </div>
            <div id="neighborhood-wrap" style={{ width: 280, height: 260 }}>
              <ReviewMapNeighborhood card={browserCard}
                context={{ topic: neighborTopic, ancestors: [], children: [], siblings: [siblingTopic], links: [] }}
                compact={false} flipped={true} opening={false} openMap={() => {}} t={zh => zh}/>
            </div>
            <StudyCardRich study="study1" node="t1" orphaned={[]} flush={async () => true} close={() => {}} goTo={() => {}} select={() => {}} />
          </div>;
        }

        createRoot(document.getElementById('root')).render(<Demo />);
      `,
    },
  });

  await page.setContent('<!doctype html><div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(studyDir, 'StudyWorkspace.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(studyDir, 'StudyCardRich.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(studyDir, '../review/review.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(studyDir, '../review/ReviewMapNeighborhood.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.locator('#cloze-flow .ax-rich-md').waitFor();

  const checks = await page.evaluate(() => {
    const flow = document.querySelector('#cloze-flow');
    const ans = document.querySelector('#answer-render');
    const htmlMath = document.querySelector('#block-html-math');
    const wb = document.querySelector('#workbench-wrap .rv-browser-paper');
    const nb = document.querySelector('#neighborhood-wrap');
    const card = document.querySelector('.study-rich-card');
    const taskCb = card?.querySelector('li.ax-md-task > input[type="checkbox"]');
    const taskBody = card?.querySelector('li.ax-md-task > .ax-md-task-body');
    const cardRect = card?.getBoundingClientRect();
    const cbRect = taskCb?.getBoundingClientRect();
    const bodyRect = taskBody?.getBoundingClientRect();
    const nbBody = nb?.querySelector('.rv-neighbor-body');
    const nbBodyStyle = nbBody ? getComputedStyle(nbBody) : null;
    return {
      computedAnswer: window.__computedAnswer,
      flowH1: flow?.querySelector('h1')?.textContent ?? '',
      flowHr: flow?.querySelectorAll('hr').length ?? 0,
      flowTableRows: flow?.querySelectorAll('table tbody tr').length ?? 0,
      flowTaskItems: flow?.querySelectorAll('li.ax-md-task').length ?? 0,
      flowCodeText: flow?.querySelector('pre code')?.textContent ?? '',
      flowStrongBtn: Boolean(flow?.querySelector('strong button.rv-cloze')),
      flowHasRawStars: (flow?.textContent ?? '').includes('**'),
      flowKatex: flow?.querySelectorAll('.katex').length ?? 0,
      ansTables: ans?.querySelectorAll('table tbody tr').length ?? 0,
      ansCodeText: ans?.querySelector('pre code')?.textContent ?? '',
      htmlMathText: htmlMath?.textContent ?? '',
      htmlMathKatex: htmlMath?.querySelectorAll('.katex').length ?? 0,
      wbTables: wb?.querySelectorAll('table tbody tr').length ?? 0,
      wbCodeText: wb?.querySelector('pre code')?.textContent ?? '',
      cbWidth: cbRect?.width ?? 999,
      taskInsideCard: Boolean(cardRect && bodyRect && bodyRect.right <= cardRect.right + 1 && bodyRect.width > 40),
      nbTitleText: nb?.querySelector('.rv-neighbor-node .rv-neighbor-line .rv-neighbor-text')?.textContent ?? '',
      nbSiblingText: nb?.querySelector('.rv-neighbor-group .rv-neighbor-text')?.textContent ?? '',
      nbBodyKatexDisplay: nbBody?.querySelectorAll('.katex-display').length ?? 0,
      nbBodyClamp: nbBodyStyle?.webkitLineClamp ?? '',
    };
  });

  assert.match(checks.flowH1, /Section Title/);
  assert.equal(checks.flowHr, 1);
  assert.equal(checks.flowTableRows, 1);
  assert.equal(checks.flowTaskItems, 1);
  assert.match(checks.flowCodeText, /  return a \+ 1;/);
  assert.equal(checks.flowStrongBtn, true, 'bold cloze should render button inside <strong>');
  assert.equal(checks.flowHasRawStars, false, 'cloze flow should not leak raw **');
  assert.ok(checks.flowKatex >= 1, 'cloze flow should render KaTeX');
  assert.equal(checks.ansTables, 2, 'non-math GFM table must render intact via answerText');
  assert.match(checks.ansCodeText, /  return x \+ 1/, 'answerText must preserve code fence indentation');
  assert.ok(!checks.htmlMathText.includes('AEXUSCLOZE'), 'block html math must resolve cloze sentinel');
  assert.ok(checks.htmlMathKatex >= 1, 'block html math should render KaTeX');
  assert.equal(checks.wbTables, 2, 'ReviewWorkbench back must render GFM table');
  assert.match(checks.wbCodeText, /  return x \+ 1/);
  assert.ok(checks.cbWidth <= 24, `task checkbox width should be <= 24px, got ${checks.cbWidth}`);
  assert.equal(checks.taskInsideCard, true, 'task list text must remain inside card bounds');
  assert.equal(checks.nbTitleText, 'Heading Title');
  assert.equal(checks.nbSiblingText, 'Sibling Heading');
  assert.equal(checks.nbBodyKatexDisplay, 1, 'ReviewMapNeighborhood body should render display KaTeX');
  assert.notEqual(checks.nbBodyClamp, '2', 'ReviewMapNeighborhood body must not line-clamp display KaTeX');

  const composer = page.locator('.study-card-composer textarea');
  await composer.fill('*italic* and <u>underlined</u>');
  await page.locator('.study-card-preview .ax-rich-md').waitFor();
  const preview = await page.evaluate(() => ({
    em: document.querySelector('.study-card-preview em')?.textContent ?? '',
    u: document.querySelector('.study-card-preview u')?.textContent ?? '',
  }));
  assert.equal(preview.em, 'italic');
  assert.equal(preview.u, 'underlined');
});

test('R3 Wave B: ReviewMapNeighborhood cloze anti-spoiler + inline Markdown strip, Card Browser front Cloze/Markdown + minmax(0,1fr), and Cloze flip non-duplication', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1200, height: 900 } });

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
        import { answerText, clozeHeading } from '../review/ReviewPrompt';
        import { splitClozes } from '../review/ReviewContent';
        import { ReviewWorkbench } from '../review/ReviewWorkbench';
        import { ReviewMapNeighborhood } from '../review/ReviewMapNeighborhood';

        const richCloze = [
          '# {{c1::记忆稳定性方程::core}}',
          '',
          '---',
          '',
          '- [x] **{{c2::主动回忆}}** 与间隔重复',
          '',
          '| 参数 | 含义 |',
          '| --- | --- |',
          '| S | 稳定度 |',
          '',
          '\`\`\`python',
          'def fsrs_step(s: float, d: float) -> float:',
          '  return s * (1.0 + d)',
          '\`\`\`',
          '',
          '$$R(t, S) = \\\\left(1 + \\\\frac{t}{9S}\\\\right)^{-1}$$',
        ].join('\\n');
        const resolvedCloze = splitClozes(richCloze).map(p => p.text).join('');

        window.__dupAnswerSame = answerText(resolvedCloze, '记忆稳定性方程', resolvedCloze, []);
        window.__dupAnswerExtra = answerText(resolvedCloze + '\\n\\nExtra insight note', '记忆稳定性方程', resolvedCloze, []);
        const clozeCard = {
          id: 'cloze-r3', studySetID: 'study1', documentID: 'doc1', pageIndex: 0,
          deckName: 'Deck', questionMode: 'cloze',
          frontTitle: '# 记忆稳定性方程 --- - [x] **主动回忆** | 参数 | 含义 | \`\`\`pyth',
          frontPrompt: resolvedCloze,
          backContent: resolvedCloze,
          clozeMarkup: richCloze,
          tags: [], colorIndex: 0, isStarred: false, state: 0, dueAt: Date.now(),
          stability: 1, difficulty: 5, elapsedDays: 0, scheduledDays: 1, reps: 0, lapses: 0, createdAt: 1, updatedAt: 1,
        };
        window.__clozeHeadingSuppressed = clozeHeading(clozeCard, splitClozes(richCloze), false);
        const boldCloze = '中国的首都是{{c1::**北京**}}';
        window.__clozeHeadingBold = clozeHeading(
          { ...clozeCard, frontTitle: '中国的首都是北京', frontPrompt: '中国的首都是[…]', clozeMarkup: boldCloze },
          splitClozes(boldCloze),
          false,
        );
        const latexCloze = '核心公式是 {{c1::\\\\(E=mc^2\\\\)}}';
        window.__clozeHeadingLatex = clozeHeading(
          { ...clozeCard, frontTitle: '核心公式是 E=mc^2', frontPrompt: '核心公式是 […]', clozeMarkup: latexCloze },
          splitClozes(latexCloze),
          false,
        );
        const backCloze = '中国的首都是{{c1::北京}}';
        window.__clozeHeadingBackSource = clozeHeading(
          { ...clozeCard, frontTitle: '地理：北京', frontPrompt: '中国的首都是[…]', clozeMarkup: '', backContent: backCloze },
          splitClozes(backCloze),
          false,
        );
        window.__clozeHeadingSafe = clozeHeading(
          { ...clozeCard, frontTitle: '地理常识', frontPrompt: '中国的首都是[…]', clozeMarkup: boldCloze },
          splitClozes(boldCloze),
          false,
        );

        const spoilerTopic = {
          id: 'curr', title: '主动回忆核心概念', labels: [],
          notes: resolvedCloze, extras: {}, children: [],
        };
        const flattenedSibling = {
          id: 'sib', title: '# 标题 --- **粗体** ### 子项 - [x] 任务', labels: [],
          notes: '', extras: {}, children: [],
        };

        createRoot(document.getElementById('root')!).render(
          <div style={{ display: 'flex', gap: 16 }}>
            <div id="nb-unflipped" style={{ width: 280, height: 400 }}>
              <ReviewMapNeighborhood card={clozeCard}
                context={{ topic: spoilerTopic, ancestors: [], children: [], siblings: [flattenedSibling], links: [] }}
                compact={false} flipped={false} opening={false} openMap={() => {}} t={zh => zh}/>
            </div>
            <div id="nb-flipped" style={{ width: 280, height: 400 }}>
              <ReviewMapNeighborhood card={clozeCard}
                context={{ topic: spoilerTopic, ancestors: [], children: [], siblings: [flattenedSibling], links: [] }}
                compact={false} flipped={true} opening={false} openMap={() => {}} t={zh => zh}/>
            </div>
            <div id="browser-cloze" style={{ width: 760, height: 600 }}>
              <ReviewWorkbench
                opt={{ tab: 'cardBrowser', search: '', sort: 'due', dueOnly: false, starredOnly: false, compact: false, multiSelect: false, selectedCardIDs: [], deckName: '', tag: '', documentID: '', colorIndex: -1, rating: 0 }}
                patch={() => {}} cards={[clozeCard]} all={[clozeCard]} card={clozeCard}
                studyId="study1" scopedStats={false} select={() => {}} back={true} t={zh => zh}
                revision={1} logs={[]} deckControls={{ busy: false, onOpenDeck: () => {}, onRenameDeck: () => {}, onNewCard: () => {}, onGenerate: () => {}, onExport: () => {} }}
                onEdit={() => {}}/>
            </div>
          </div>
        );
      `,
    },
  });

  await page.setContent('<!doctype html><div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(studyDir, 'StudyCardRich.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(studyDir, '../review/review.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(studyDir, '../review/ReviewMapNeighborhood.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.locator('#browser-cloze .rv-browser-paper .ax-rich-md').first().waitFor();

  const res = await page.evaluate(() => {
    const unflipped = document.querySelector('#nb-unflipped .rv-neighbor-node[data-current="true"]');
    const flipped = document.querySelector('#nb-flipped .rv-neighbor-node[data-current="true"]');
    const sibText = document.querySelector('#nb-unflipped .rv-neighbor-group .rv-neighbor-text')?.textContent ?? '';
    const paper = document.querySelector('#browser-cloze .rv-browser-paper');
    const paperRect = paper.getBoundingClientRect();
    const directCodes = paper.querySelectorAll(':scope > code').length;
    const clozeMarks = paper.querySelectorAll('mark.study-card-cloze').length;
    const katexCount = paper.querySelectorAll('.katex').length;
    const rawClozeLeaked = (paper.textContent ?? '').includes('{{c1::');
    const childOverflows = Array.from(paper.children).some(ch => ch.getBoundingClientRect().right > paperRect.right + 1.5);
    return {
      dupAnswerSame: window.__dupAnswerSame,
      dupAnswerExtra: window.__dupAnswerExtra,
      clozeHeadingSuppressed: window.__clozeHeadingSuppressed,
      clozeHeadingBold: window.__clozeHeadingBold,
      clozeHeadingLatex: window.__clozeHeadingLatex,
      clozeHeadingBackSource: window.__clozeHeadingBackSource,
      clozeHeadingSafe: window.__clozeHeadingSafe,
      unflippedText: unflipped?.textContent ?? '',
      unflippedHasBody: Boolean(unflipped?.querySelector('.rv-neighbor-body')),
      flippedHasBody: Boolean(flipped?.querySelector('.rv-neighbor-body')),
      sibText,
      directCodes,
      clozeMarks,
      katexCount,
      rawClozeLeaked,
      childOverflows,
    };
  });

  assert.equal(res.dupAnswerSame, '', 'answerText must return empty string when backContent duplicates resolved math+code clozeMarkup');
  assert.equal(res.dupAnswerExtra, 'Extra insight note', 'answerText must preserve distinct extra notes appended after clozeMarkup');
  assert.equal(res.clozeHeadingSuppressed, '', 'clozeHeading must suppress flattened truncated prefix title');
  assert.equal(res.clozeHeadingBold, '', 'clozeHeading must suppress unflipped plain title leaking **bold** cloze answer');
  assert.equal(res.clozeHeadingLatex, '', 'clozeHeading must suppress unflipped plain title leaking \\(LaTeX\\) cloze answer');
  assert.equal(res.clozeHeadingBackSource, '', 'clozeHeading must suppress unflipped title leaking backContent-sourced cloze answer');
  assert.equal(res.clozeHeadingSafe, '地理常识', 'clozeHeading must preserve safe non-leaking custom heading');
  assert.equal(res.unflippedHasBody, false, 'unflipped Cloze card must hide current card body in ReviewMapNeighborhood');
  assert.ok(!res.unflippedText.includes('主动回忆') && !res.unflippedText.includes('记忆稳定性方程'), `unflipped ReviewMapNeighborhood must not leak cloze answers: ${res.unflippedText}`);
  assert.equal(res.flippedHasBody, true, 'flipped Cloze card should show current card body in ReviewMapNeighborhood');
  assert.equal(res.sibText, '标题 粗体 子项 任务', 'flattened single-line sibling title must strip inline Markdown markers');
  assert.equal(res.directCodes, 0, 'Card Browser front must not render raw <code> clozeMarkup wall');
  assert.ok(res.clozeMarks >= 2, 'Card Browser front must render formatted cloze pills');
  assert.ok(res.katexCount >= 2, 'Card Browser front & back must render KaTeX');
  assert.equal(res.rawClozeLeaked, false, 'Card Browser must not leak raw {{c1:: markup');
  assert.equal(res.childOverflows, false, 'Card Browser paper children must stay within paper right edge (minmax(0,1fr))');
});
