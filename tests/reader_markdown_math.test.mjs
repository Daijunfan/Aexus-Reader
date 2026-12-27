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

const { outputFiles: pureFiles } = buildSync({
  entryPoints: [join(readerDir, 'markdownMath.ts')],
  format: 'esm',
  bundle: true,
  loader: { '.css': 'empty' },
  write: false,
});
const { protectMarkdownMath, splitInlineDollarMath } =
  await import('data:text/javascript;base64,' + Buffer.from(pureFiles[0].contents).toString('base64'));

test('protectMarkdownMath isolates display and inline math before marked while preserving code and escaped dollars', () => {
  const md = [
    '# Heading',
    '',
    '$$',
    '\\sum_{i=1}^n x_i^2 = \\alpha_0 + \\beta_1',
    '$$',
    '',
    'Inline $a_1 + b_2$ and \\(c_3 + d_4\\) and \\[e_5\\].',
    '',
    'Price \\$10 and $20 should stay text.',
    '',
    '```latex',
    '$$not_math_in_fence$$',
    '```',
    '',
    'Inline code `$also_not_math$` stays literal.',
    '',
    '    const indented = $a + b$;',
    '    const second = $$c + d$$;',
  ].join('\n');

  const protectedResult = protectMarkdownMath(md);
  assert.equal(protectedResult.tokens.size, 4);
  assert.ok(!protectedResult.text.includes('x_i^2'));
  assert.ok(!protectedResult.text.includes('a_1 + b_2'));
  assert.ok(protectedResult.text.includes('$$not_math_in_fence$$'));
  assert.ok(protectedResult.text.includes('`$also_not_math$`'));
  assert.ok(protectedResult.text.includes('const indented = $a + b$;'));
  assert.ok(protectedResult.text.includes('const second = $$c + d$$;'));
  assert.ok(protectedResult.text.includes('\\$10 and $20'));

  const currency = splitInlineDollarMath('Costs $10 and $20 total.');
  assert.equal(currency.every(s => s.kind === 'text'), true);

  const escapedTick = protectMarkdownMath('Literal \\`$p_1 + q_2$\\` should still render math.');
  assert.equal(escapedTick.tokens.size, 1);
  assert.equal([...escapedTick.tokens.values()][0].tex, 'p_1 + q_2');
});

test('ReaderArticle renders multiline display KaTeX without <em> subscript corruption', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 900, height: 700 } });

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
        import { ReaderArticle } from './ReaderArticle';
        const md = [
          '$$',
          '\\\\sum_{i=1}^n x_i^2 + y_j^2',
          '$$',
          '',
          'Inline $u_1 + v_2$ and \\\\(p_0\\\\) and \\\\[q_1 + q_2\\\\].',
          '',
          '\`\`\`',
          '$$code_fence_a_1$$',
          '\`\`\`',
          '',
          'Inline code \`$inline_code_b_2$\`.',
          '',
          '    const x = $a + b$;',
          '',
          '![alt $x + y$](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==)',
        ].join('\\n');
        createRoot(document.getElementById('root')).render(
          <ReaderArticle source={md} markdown={true} fontSize={16} lineHeight={1.5} index={0} onNavigate={() => {}} />
        );
      `,
    },
  });

  await page.setContent('<!doctype html><div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(import.meta.dirname, '../node_modules/katex/dist/katex.min.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.locator('.ar-reader-article').waitFor();

  const metrics = await page.evaluate(() => {
    const article = document.querySelector('.ar-reader-article');
    return {
      displayCount: article.querySelectorAll('.katex-display').length,
      katexCount: article.querySelectorAll('.katex').length,
      emCount: article.querySelectorAll('em').length,
      preText: Array.from(article.querySelectorAll('pre')).map(p => p.textContent ?? '').join('\n'),
      codeText: article.querySelector('p code')?.textContent ?? '',
      imgAlt: article.querySelector('img')?.getAttribute('alt') ?? '',
      rawText: article.textContent ?? '',
      rawHtml: article.innerHTML,
    };
  });

  assert.equal(metrics.displayCount, 2, 'should render both $$...$$ and \\[...\\] as display math');
  assert.equal(metrics.katexCount, 4, 'should render all 4 math expressions');
  assert.equal(metrics.emCount, 0, 'subscripts inside math must not become <em>');
  assert.match(metrics.preText, /\$\$code_fence_a_1\$\$/);
  assert.match(metrics.preText, /const x = \$a \+ b\$;/);
  assert.equal(metrics.codeText, '$inline_code_b_2$');
  assert.equal(metrics.imgAlt, 'alt $x + y$');
  assert.ok(!metrics.rawText.includes('AEXUSMATH'));
  assert.ok(!metrics.rawHtml.includes('AEXUSMATH'));
});
