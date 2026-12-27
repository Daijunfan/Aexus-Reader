import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const reviewDir = join(import.meta.dirname, '../src/components/review');
const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  : chromium.executablePath());
const browserOptions = {
  skip: !existsSync(executablePath) && 'Set CHROME_PATH to run headless Chromium tests',
};

test('ReviewPanelHost clamps tall leading popovers below .rv-chrome with internal scroll', browserOptions, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ['--mute-audio', '--disable-background-networking'] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 } });

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: 'iife',
    jsx: 'automatic',
    loader: { '.css': 'empty' },
    external: ['node:worker_threads'],
    define: { 'process.env.NODE_ENV': '"production"' },
    stdin: {
      resolveDir: reviewDir,
      loader: 'tsx',
      contents: `
        import { createRoot } from 'react-dom/client';
        import { Panel } from './ReviewPanelHost';

        function App() {
          const anchor = {
            resolve: () => document.querySelector('#edit-btn'),
            edge: 'leading' as const,
          };
          return (
            <main className="rv-workspace" style={{ height: '600px' }}>
              <header className="rv-chrome" style={{ height: '92px' }}>
                <div className="rv-titlebar">Review</div>
                <div className="rv-tools">Toolbar</div>
                <div className="rv-view-switcher">Tabs</div>
              </header>
              <div className="rv-body" style={{ flex: 1, position: 'relative' }}>
                <button id="edit-btn" style={{ position: 'absolute', right: '24px', top: '40px' }}>Edit Card</button>
              </div>
              <Panel surface="edit" title="Edit Card" anchor={anchor} close={() => {}} t={(_zh, en) => en}>
                <div style={{ height: '900px', flex: 'none' }}>Tall editor form</div>
              </Panel>
            </main>
          );
        }
        createRoot(document.getElementById('root')).render(<App />);
      `,
    },
  });

  await page.setContent('<style>html,body,#root{margin:0;height:100%}</style><div id="root"></div>');
  await page.addStyleTag({ content: readFileSync(join(reviewDir, 'review.css'), 'utf8') });
  await page.addStyleTag({ content: readFileSync(join(reviewDir, 'ReviewPanelHost.css'), 'utf8') });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  await page.locator('.rv-panel[data-review-placement="ready"]').waitFor();
  const rect = await page.evaluate(() => {
    const chrome = document.querySelector('.rv-chrome').getBoundingClientRect();
    const panel = document.querySelector('.rv-panel');
    const pr = panel.getBoundingClientRect();
    return {
      chromeBottom: chrome.bottom,
      panelTop: pr.top,
      panelBottom: pr.bottom,
      innerHeight: window.innerHeight,
      scrollHeight: panel.scrollHeight,
      clientHeight: panel.clientHeight,
    };
  });

  assert.ok(rect.panelTop >= rect.chromeBottom + 4, `panelTop (${rect.panelTop}) must be >= chromeBottom + 4 (${rect.chromeBottom + 4})`);
  assert.ok(rect.panelBottom <= rect.innerHeight, 'panelBottom must stay within viewport');
  assert.ok(rect.scrollHeight > rect.clientHeight, 'tall panel must scroll internally');
});
