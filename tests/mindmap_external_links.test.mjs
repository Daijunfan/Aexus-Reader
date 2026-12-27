import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);
const mapDir = join(root, "src/components/mindmap");

function loadExternalLink() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `export * from './topicExternalLink';`,
      resolveDir: mapDir,
      loader: "tsx",
    },
    platform: "node",
    format: "cjs",
    packages: "external",
    bundle: true,
    write: false,
  });
  const mod = { exports: {} };
  new Function("require", "module", outputFiles[0].text)(createRequire(import.meta.url), mod);
  return mod.exports;
}

const { externalTopicUrl, openTopicExternalLink } = loadExternalLink();

test("R1-15: routes file:, https:, mailto: safely and rejects unsafe or internal schemes", async () => {
  assert.equal(externalTopicUrl("https://example.com/paper"), "https://example.com/paper");
  assert.equal(externalTopicUrl("file:///tmp/docs/doc.pdf"), "file:///tmp/docs/doc.pdf");
  assert.equal(externalTopicUrl("mailto:test@example.com"), "mailto:test@example.com");
  assert.equal(externalTopicUrl("javascript:alert(1)"), null);
  assert.equal(externalTopicUrl("data:text/html,<h1>x</h1>"), null);
  assert.equal(externalTopicUrl("xmind:#node-1"), null);

  const openedFiles = [];
  const openedExternal = [];
  const deps = {
    openFile: async url => { openedFiles.push(url); },
    openExternal: async url => { openedExternal.push(url); },
  };

  assert.equal(await openTopicExternalLink("file:///tmp/sample.pdf", deps), true);
  assert.equal(await openTopicExternalLink("https://aexus.dev/docs", deps), true);
  assert.equal(await openTopicExternalLink("mailto:hi@aexus.dev", deps), true);
  assert.equal(await openTopicExternalLink("javascript:alert(1)", deps), false);

  assert.deepEqual(openedFiles, ["file:///tmp/sample.pdf"]);
  assert.deepEqual(openedExternal, ["https://aexus.dev/docs", "mailto:hi@aexus.dev"]);
});

const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());

test("R1-15: TopicDetailPanel & GraphTopicDetails click invokes Tauri link openers without target=_blank", {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async t => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage();
  page.on("pageerror", err => { throw err; });

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: "iife",
    jsx: "automatic",
    loader: { ".css": "empty" },
    external: ["node:worker_threads"],
    define: { "process.env.NODE_ENV": '"production"' },
    stdin: {
      resolveDir: mapDir,
      loader: "tsx",
      contents: `
        import { createRoot } from 'react-dom/client';
        import { flushSync } from 'react-dom';
        import { mockWindows, mockIPC } from '@tauri-apps/api/mocks';
        import { TopicDetailPanel } from './TopicDetailPanel';
        import { GraphTopicDetails } from './GraphTopicDetails';
        import { newTopic } from './workbookEditing';

        window.__linkCalls = [];
        mockWindows('main');
        mockIPC((cmd, args) => {
          window.__linkCalls.push({ cmd, args });
          return null;
        });

        const topicHttps = { ...newTopic('Web Topic'), link: 'https://example.org/ref' };
        const topicFile = { ...newTopic('File Topic'), link: 'file:///tmp/aexus.pdf' };
        const host = document.createElement('div');
        document.body.appendChild(host);
        flushSync(() => {
          createRoot(host).render(
            <div>
              <TopicDetailPanel
                detail="links"
                sheetId="s1"
                topic={topicFile}
                update={() => {}}
                onClose={() => {}}
              />
              <GraphTopicDetails
                topic={topicHttps}
                right={12}
                text={(_zh, en) => en}
                onClose={() => {}}
              />
            </div>
          );
        });
      `,
    },
  }).outputFiles[0].text;

  await page.route("https://app.local/**", route => route.fulfill({
    status: 200,
    contentType: "text/html",
    body: "<!doctype html><html><body></body></html>",
  }));
  await page.goto("https://app.local/");
  await page.addScriptTag({ content: bundle });
  await page.waitForSelector("a");

  const anchors = await page.locator("a").evaluateAll(els =>
    els.map(el => ({ href: el.getAttribute("href"), target: el.getAttribute("target") })),
  );
  assert.equal(anchors.length, 2);
  for (const a of anchors) {
    assert.equal(a.target, null, "external links must not rely on dead target=_blank");
  }

  await page.locator('a[href="file:///tmp/aexus.pdf"]').click();
  await page.locator('a[href="https://example.org/ref"]').click();
  await page.waitForFunction(() => window.__linkCalls.length >= 2);
  const calls = await page.evaluate(() => window.__linkCalls);
  assert.ok(calls.some(c => c.cmd === "open_topic_file_link" && c.args?.url === "file:///tmp/aexus.pdf"));
  assert.ok(calls.some(c => c.cmd === "plugin:shell|open" && c.args?.path === "https://example.org/ref"));
});
