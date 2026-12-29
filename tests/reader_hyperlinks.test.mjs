import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);
const readerDir = join(root, "src/components/reader");

function loadHelpers() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `
        export * from '../../utils/externalUrl';
        export * from './pdfLinks';
      `,
      resolveDir: readerDir,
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

const {
  parseSafeDocumentExternalUrl,
  openSafeExternalUrl,
  hitTestPdfLink,
  resolvePdfLinkTargetPage,
  pdfLinkLabel,
} = loadHelpers();

test("reader hyperlinks: validates external document URLs and rejects unsafe schemes", async () => {
  assert.equal(
    parseSafeDocumentExternalUrl(" https://www.huntress.com/blog/edr "),
    "https://www.huntress.com/blog/edr",
  );
  assert.equal(parseSafeDocumentExternalUrl("http://example.com/a?b=1#c"), "http://example.com/a?b=1#c");
  assert.equal(parseSafeDocumentExternalUrl("mailto:sec@example.com"), "mailto:sec@example.com");
  assert.equal(parseSafeDocumentExternalUrl("javascript:alert(1)"), null);
  assert.equal(parseSafeDocumentExternalUrl("data:text/html,hi"), null);
  assert.equal(parseSafeDocumentExternalUrl("file:///etc/passwd"), null);
  assert.equal(parseSafeDocumentExternalUrl("https://"), null);

  const opened = [];
  const ok = await openSafeExternalUrl("https://www.huntress.com/blog/edr", {
    openExternal: async (url) => {
      opened.push(url);
    },
  });
  assert.equal(ok, true);
  assert.deepEqual(opened, ["https://www.huntress.com/blog/edr"]);
  assert.equal(
    await openSafeExternalUrl("javascript:alert(1)", {
      openExternal: async (url) => {
        opened.push(url);
      },
    }),
    false,
  );
  assert.equal(opened.length, 1);
});

test("reader hyperlinks: PDF link hit-testing, virtual page resolution, and labels", () => {
  const links = [
    { x: 0.1, y: 0.1, width: 0.5, height: 0.08, uri: "https://outer.example/" },
    { x: 0.12, y: 0.11, width: 0.18, height: 0.04, uri: "https://inner.example/" },
    { x: 0.1, y: 0.3, width: 0.3, height: 0.05, targetPage: 4 },
  ];
  assert.equal(hitTestPdfLink(links, { x: 0.2, y: 0.13 })?.uri, "https://inner.example/");
  assert.equal(hitTestPdfLink(links, { x: 0.45, y: 0.14 })?.uri, "https://outer.example/");
  assert.equal(hitTestPdfLink(links, { x: 0.2, y: 0.32 })?.targetPage, 4);
  assert.equal(hitTestPdfLink(links, { x: 0.9, y: 0.9 }), null);

  const normalDoc = { id: "d1", pageCount: 10 };
  assert.equal(resolvePdfLinkTargetPage(normalDoc, "d1", 4), 4);
  assert.equal(resolvePdfLinkTargetPage(normalDoc, "d1", 10), null);

  const virtualDoc = {
    id: "v1",
    filePath: "",
    pageCount: 2,
    virtualPDF: {
      pages: [
        { id: "p0", documentID: "src-a", pageIndex: 0, sourceExcerptIds: [] },
        { id: "p1", documentID: "src-a", pageIndex: 4, sourceExcerptIds: [] },
      ],
    },
  };
  assert.equal(resolvePdfLinkTargetPage(virtualDoc, "src-a", 4), 1);
  assert.equal(resolvePdfLinkTargetPage(virtualDoc, "src-a", 2), null);

  assert.equal(pdfLinkLabel(links[0], (n) => `p.${n}`), "https://outer.example/");
  assert.equal(pdfLinkLabel(links[2], (n) => `跳转到第 ${n} 页`), "跳转到第 5 页");
});

const executablePath =
  process.env.CHROME_PATH ||
  (process.platform === "darwin"
    ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    : chromium.executablePath());

test(
  "reader hyperlinks: real Chromium click opens Markdown, EPUB, and PDF links while preserving text selection",
  { skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test" },
  async (t) => {
    const browser = await chromium.launch({
      executablePath,
      headless: true,
      args: ["--mute-audio"],
    });
    t.after(() => browser.close());
    const page = await browser.newPage({ viewport: { width: 1100, height: 860 } });
    page.on("pageerror", (err) => {
      throw err;
    });

    const bundle = buildSync({
      bundle: true,
      write: false,
      format: "iife",
      jsx: "automatic",
      loader: { ".css": "text" },
      external: ["node:worker_threads"],
      define: { "process.env.NODE_ENV": '"production"' },
      stdin: {
        resolveDir: readerDir,
        loader: "tsx",
        contents: `
          import React, { useState } from "react";
          import { createRoot } from "react-dom/client";
          import { ReaderArticle } from "./ReaderArticle";
          import { ReaderPage } from "./ReaderPage";
          import paneCss from "./ReaderPane.css";

          const style = document.createElement("style");
          style.textContent = paneCss + " body{margin:0;padding:16px;font-family:sans-serif;--accent:#0066cc;--reader-paper-ink:#111;}";
          document.head.appendChild(style);

          const mdSource = [
            "- **001 端点记录了进程启动之后**",
            "  Huntress · [What Endpoint Detection and Response (EDR) Looks Like](https://www.huntress.com/blog/edr)",
            "- [Unsafe Link](javascript:alert(1))",
          ].join("\\n");

          const epubHtml = '<p>See <a href="https://redcanary.com/blog/process-creation/">Better know a data source</a> and <a href="mailto:sec@example.com">mail</a>.</p>';

          const pdfDoc = {
            id: "pdf-1",
            title: "Links Spec",
            filePath: "/tmp/links.pdf",
            format: "pdf",
            pageCount: 3,
            fileSize: 1024,
            importedAt: 0,
            lastOpenedAt: 0,
            smartCropEnabled: false,
          };

          const selectionOwner = {
            begin: () => ({ id: 1 }),
            isCurrent: () => true,
            cancel: () => {},
          };

          function App() {
            const [linksInteractive, setLinksInteractive] = useState(true);
            const [pdfTool, setPdfTool] = useState<"selectText" | "hand" | "pen">("selectText");
            const [jumpedPage, setJumpedPage] = useState<number>(-1);
            return (
              <div>
                <button id="toggle-interactive" onClick={() => setLinksInteractive(v => !v)}>toggle</button>
                <button id="pdf-hand" onClick={() => setPdfTool("hand")}>hand</button>
                <button id="pdf-select" onClick={() => setPdfTool("selectText")}>select</button>
                <button id="pdf-pen" onClick={() => setPdfTool("pen")}>pen</button>
                <div id="jumped-page">{jumpedPage}</div>
                <div id="md-host">
                  <ReaderArticle
                    source={mdSource}
                    markdown={true}
                    fontSize={16}
                    lineHeight={1.6}
                    index={0}
                    linksInteractive={linksInteractive}
                    onNavigate={() => {}}
                  />
                </div>
                <div id="epub-host">
                  <ReaderArticle
                    source={epubHtml}
                    markdown={false}
                    fontSize={16}
                    lineHeight={1.6}
                    index={0}
                    linksInteractive={true}
                    onNavigate={() => {}}
                  />
                </div>
                <div id="pdf-host" style={{ width: 600, height: 800, position: "relative" }}>
                  <ReaderPage
                    doc={pdfDoc as any}
                    index={0}
                    study=""
                    tool={pdfTool}
                    color={0}
                    penWidth={2}
                    annotations={[]}
                    excerpts={[]}
                    notes={[]}
                    selectionOwner={selectionOwner as any}
                    selectionLines={{ status: "ready" }}
                    activePdfPage={true}
                    onEditNote={() => {}}
                    onPick={() => {}}
                    onDraft={() => {}}
                    onTextbox={() => {}}
                    onInk={() => {}}
                    onErase={() => {}}
                    onNote={() => {}}
                    onNavigatePage={p => setJumpedPage(p)}
                    onError={() => {}}
                  />
                </div>
              </div>
            );
          }

          createRoot(document.getElementById("root")!).render(<App />);
        `,
      },
    });

    await page.setContent('<div id="root"></div>');
    await page.addInitScript(() => {});
    await page.evaluate(() => {
      const opened = [];
      window.__OPENED_URLS__ = opened;
      const tinyPng =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO7Z0ioAAAAASUVORK5CYII=";
      const rawBytes = Uint8Array.from(atob(tinyPng), (c) => c.charCodeAt(0));
      const packet = new Uint8Array(84 + rawBytes.length);
      const view = new DataView(packet.buffer);
      view.setUint32(0, 0x41525031, false);
      view.setUint32(4, 0, true);
      view.setInt32(8, 0, true);
      view.setUint32(12, 1, true);
      view.setUint32(16, 1, true);
      view.setFloat64(20, 600, true);
      view.setFloat64(28, 800, true);
      packet.set(rawBytes, 84);

      window.__TAURI_INTERNALS__ = {
        invoke: async (cmd, args) => {
          if (cmd === "plugin:shell|open") {
            opened.push(String(args.path ?? ""));
            return null;
          }
          if (cmd === "render_pdf_page_bytes") return packet.buffer;
          if (cmd === "get_pdf_text_spans") {
            return [
              {
                text: "What Endpoint Detection and Response (EDR) Looks Like",
                x: 0.1,
                y: 0.1,
                width: 0.5,
                height: 0.05,
              },
            ];
          }
          if (cmd === "get_pdf_page_links") {
            return [
              {
                x: 0.1,
                y: 0.1,
                width: 0.5,
                height: 0.05,
                uri: "https://www.huntress.com/blog/edr",
              },
              {
                x: 0.1,
                y: 0.25,
                width: 0.4,
                height: 0.05,
                targetPage: 2,
              },
            ];
          }
          return null;
        },
        convertFileSrc: (p) => p,
      };
    });
    await page.addScriptTag({ content: bundle.outputFiles[0].text });

    // 1. Markdown external link renders with href/title/cursor:pointer and opens via Tauri shell.
    const mdLink = page.locator("#md-host a[data-external-href]");
    assert.equal(await mdLink.count(), 1);
    assert.equal(await mdLink.getAttribute("href"), "https://www.huntress.com/blog/edr");
    assert.equal(await mdLink.getAttribute("title"), "https://www.huntress.com/blog/edr");
    assert.equal(
      await mdLink.evaluate((el) => getComputedStyle(el).cursor),
      "pointer",
    );
    // Unsafe javascript: link must have no href and not open anything.
    const unsafeMd = page.locator("#md-host a", { hasText: "Unsafe Link" });
    assert.equal(await unsafeMd.getAttribute("href"), null);
    await unsafeMd.click();
    await mdLink.click();

    // 2. EPUB external links (https + mailto) open cleanly.
    await page.locator("#epub-host a", { hasText: "Better know a data source" }).click();
    await page.locator("#epub-host a", { hasText: "mail" }).click();

    let opened = await page.evaluate(() => window.__OPENED_URLS__);
    assert.deepEqual(opened, [
      "https://www.huntress.com/blog/edr",
      "https://redcanary.com/blog/process-creation/",
      "mailto:sec@example.com",
    ]);

    // 3. Drag-selecting text across a Markdown link must NOT open the URL.
    const box = await mdLink.boundingBox();
    assert.ok(box);
    await page.mouse.move(box.x + 8, box.y + box.height / 2);
    await page.mouse.down();
    await page.mouse.move(box.x + 120, box.y + box.height / 2, { steps: 6 });
    await page.mouse.up();
    opened = await page.evaluate(() => window.__OPENED_URLS__);
    assert.equal(opened.length, 3, "dragging to select text over a link must not launch the browser");
    await page.evaluate(() => window.getSelection()?.removeAllRanges());

    // 4. When linksInteractive=false (e.g. pen/lasso tool), clicking a Markdown link does NOT open it.
    await page.click("#toggle-interactive");
    await mdLink.click();
    opened = await page.evaluate(() => window.__OPENED_URLS__);
    assert.equal(opened.length, 3);

    // 5. PDF links: wait for links overlay, test clean click in selectText mode (external + internal jump) and hand mode.
    await page.waitForSelector("#pdf-host .ar-pdf-link");
    await page.locator("#pdf-host .ar-reader-page").scrollIntoViewIfNeeded();
    const pdfPageBox = await page.locator("#pdf-host .ar-reader-page").boundingBox();
    assert.ok(pdfPageBox);
    // Hover over external PDF link in selectText mode -> cursor becomes pointer & tooltip shows URI.
    const extX = pdfPageBox.x + pdfPageBox.width * 0.25;
    const extY = pdfPageBox.y + pdfPageBox.height * 0.125;
    await page.mouse.move(extX, extY);
    assert.equal(
      await page.locator("#pdf-host .ar-pdf-text").getAttribute("title"),
      "https://www.huntress.com/blog/edr",
    );
    // Clean click on PDF external link in selectText mode opens it!
    await page.mouse.click(extX, extY);
    opened = await page.evaluate(() => window.__OPENED_URLS__);
    assert.equal(opened.length, 4);
    assert.equal(opened[3], "https://www.huntress.com/blog/edr");

    // Clean click on PDF internal page-jump link in selectText mode navigates to page 2!
    const jumpX = pdfPageBox.x + pdfPageBox.width * 0.25;
    const jumpY = pdfPageBox.y + pdfPageBox.height * 0.275;
    await page.mouse.click(jumpX, jumpY);
    assert.equal(await page.locator("#jumped-page").textContent(), "2");

    // Drag across PDF external link in selectText mode does NOT open URL!
    await page.mouse.move(pdfPageBox.x + pdfPageBox.width * 0.12, extY);
    await page.mouse.down();
    await page.mouse.move(pdfPageBox.x + pdfPageBox.width * 0.42, extY, { steps: 6 });
    await page.mouse.up();
    opened = await page.evaluate(() => window.__OPENED_URLS__);
    assert.equal(opened.length, 4, "dragging across PDF link must select text instead of opening URL");

    // In hand mode, clicking the direct <a> link opens external URL too!
    await page.click("#pdf-hand");
    await page.locator('#pdf-host .ar-pdf-link[data-pdf-link-uri]').click();
    opened = await page.evaluate(() => window.__OPENED_URLS__);
    assert.equal(opened.length, 5);
  },
);
