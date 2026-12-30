import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { dirname, join } from "node:path";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);
const readerDir = join(root, "src/components/reader");

const executablePath =
  process.env.CHROME_PATH ||
  (process.platform === "darwin"
    ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    : chromium.executablePath());

test(
  "fullscreen PDF auto-hides all top menus by default, reveals cleanly on top-edge hover with zero PDF jump, and auto-hides immersive top capsule",
  { skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test" },
  async (t) => {
    const browser = await chromium.launch({
      executablePath,
      headless: true,
      args: ["--mute-audio"],
    });
    t.after(() => browser.close());
    const page = await browser.newPage({ viewport: { width: 1280, height: 820 } });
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
          import React, { useRef, useState } from "react";
          import { createRoot } from "react-dom/client";
          import { useWindowFullscreen, useTopEdgeAutoHide } from "./useFullscreenAutoHide";
          import { ReaderImmersiveChrome } from "./ReaderImmersiveChrome";
          import wsCss from "./DocumentWorkspace.css";
          import immCss from "./ReaderImmersiveChrome.css";

          const style = document.createElement("style");
          style.textContent = wsCss + "\\n" + immCss + \`
            html, body, #root { margin: 0; width: 100%; height: 100%; overflow: hidden; }
            :root { --window-bg: #fff; --toolbar-bg: #f6f6f6; --divider: #ddd; --primary-text: #111; --secondary-text: #555; --card-elevated: #fff; --card-border: #ddd; --shadow-hud: 0 6px 18px rgba(0,0,0,.12); --hover-fill: rgba(0,0,0,.06); --selection-fill: rgba(0,102,204,.12); --accent: #0066cc; }
            .ar-reader { display: flex; flex-direction: column; width: 100%; height: 100%; position: relative; }
            .ar-reader-header { height: 32px; display: flex; align-items: center; flex: none; }
            .ar-reader-body { flex: 1; min-height: 0; background: #eee; }
          \`;
          document.head.appendChild(style);

          const pdfDoc = {
            id: "pdf-1", title: "Distributed Systems.pdf", filePath: "/tmp/ds.pdf", format: "pdf",
            pageCount: 12, fileSize: 1024, importedAt: 0, lastOpenedAt: 0, smartCropEnabled: false, bookmarks: [],
          };

          function Harness() {
            const root = useRef(null);
            const [immersive, setImmersive] = useState(false);
            const [menuOpen, setMenuOpen] = useState(false);
            const [immTopVisible, setImmTopVisible] = useState(false);
            const [immDockVisible, setImmDockVisible] = useState(true);
            const isFs = useWindowFullscreen();
            const fsAutoHide = isFs && !immersive;
            const fsVisible = useTopEdgeAutoHide({
              active: fsAutoHide,
              host: root,
              pinned: menuOpen,
              revealZonePx: 24,
              holdZonePx: 116,
              hideDelayMs: 120,
            });
            const actions = {
              penOpen: false, navigatorOpen: false, findOpen: false,
              canUndoInk: false, canRedoInk: false,
              setPenOpen: () => {}, selectNavigatorTab: () => {}, openFind: () => {},
              undoInk: () => {}, redoInk: () => {}, resetRecall: () => {},
            };
            return (
              <section
                ref={root}
                className="doc-ws"
                data-immersive={immersive}
                data-immersive-top={immTopVisible}
                data-immersive-dock={immDockVisible}
                data-fullscreen-autohide={fsAutoHide ? "true" : undefined}
                data-fullscreen-chrome-visible={fsAutoHide ? String(fsVisible) : undefined}
              >
                {!immersive && (
                  <header className="doc-ws-title mac" data-tauri-drag-region>
                    <div data-tauri-drag-region><span>文档</span></div>
                    <strong>Distributed Systems.pdf</strong>
                    <button id="toggle-menu" onClick={() => setMenuOpen(v => !v)}>Menu</button>
                  </header>
                )}
                <div className="doc-ws-body">
                  <main className="doc-ws-stage">
                    <div className="ar-reader">
                      {!immersive && <header className="ar-reader-header"><span>Tab 1</span></header>}
                      {!immersive && <div className="doc-ws-tools"><button id="enter-imm" onClick={() => setImmersive(true)}>Immersive</button></div>}
                      {immersive && (
                        <ReaderImmersiveChrome
                          documents={[pdfDoc]}
                          document={pdfDoc}
                          actions={actions}
                          tool="selectText"
                          supportedTools={["selectText", "hand", "lassoExcerpt", "rectExcerpt", "pen"]}
                          appearanceOpen={false}
                          onTool={() => {}}
                          onHome={() => {}}
                          onExit={() => setImmersive(false)}
                          onOpen={() => {}}
                          onAttach={() => {}}
                          onAppearance={() => {}}
                          onDockVisible={setImmDockVisible}
                          onTopVisible={setImmTopVisible}
                        />
                      )}
                      {menuOpen && <div className="doc-ws-pop" role="dialog"><button id="close-menu" onClick={() => setMenuOpen(false)}>Close</button></div>}
                      <div className="ar-reader-body" id="pdf-canvas">PDF BODY</div>
                    </div>
                  </main>
                </div>
              </section>
            );
          }

          createRoot(document.getElementById("root")).render(<Harness />);
        `,
      },
    });

    await page.setContent('<div id="root"></div>');
    await page.addScriptTag({ content: bundle.outputFiles[0].text });

    // 1. Windowed mode: all 3 top bars visible, body pushed down by 32 + 32 + 38 = 102px.
    const windowedBodyTop = await page.locator("#pdf-canvas").evaluate((el) => el.getBoundingClientRect().top);
    assert.ok(windowedBodyTop >= 100, `expected windowed top chrome >= 100px, got ${windowedBodyTop}`);

    // 2. Enter OS fullscreen on PDF: ALL 3 top bars default hidden AND PDF body starts at y=0 (zero wasted space).
    await page.evaluate(() => {
      document.documentElement.dataset.windowFullscreen = "true";
    });
    await page.waitForFunction(() => document.querySelector(".doc-ws")?.dataset.fullscreenAutohide === "true");
    assert.equal(await page.locator(".doc-ws").getAttribute("data-fullscreen-chrome-visible"), "false");
    assert.equal(await page.locator(".doc-ws-title").evaluate((el) => getComputedStyle(el).pointerEvents), "none");
    await page.waitForFunction(() =>
      getComputedStyle(document.querySelector(".doc-ws-title")).opacity === "0" &&
      getComputedStyle(document.querySelector(".ar-reader-header")).opacity === "0" &&
      getComputedStyle(document.querySelector(".doc-ws-tools")).opacity === "0"
    );
    const fsHiddenBodyTop = await page.locator("#pdf-canvas").evaluate((el) => el.getBoundingClientRect().top);
    assert.equal(fsHiddenBodyTop, 0, "PDF body must span full screen from y=0 in fullscreen");

    // 3. Hover pointer to top edge -> all 3 top bars smoothly reveal with ZERO PDF layout jump!
    await page.mouse.move(600, 10);
    await page.waitForFunction(() => document.querySelector(".doc-ws")?.dataset.fullscreenChromeVisible === "true");
    assert.equal(await page.locator(".doc-ws-title").evaluate((el) => getComputedStyle(el).pointerEvents), "auto");
    const fsRevealedBodyTop = await page.locator("#pdf-canvas").evaluate((el) => el.getBoundingClientRect().top);
    assert.equal(fsRevealedBodyTop, 0, "revealing floating top chrome must not shift PDF body");

    // 4. Open a menu while top chrome is visible -> moving pointer down into PDF keeps top chrome pinned!
    await page.click("#toggle-menu");
    await page.mouse.move(600, 450);
    await page.waitForTimeout(220);
    assert.equal(await page.locator(".doc-ws").getAttribute("data-fullscreen-chrome-visible"), "true");

    // 5. Close menu while pointer is in PDF -> top chrome auto-hides cleanly!
    await page.click("#close-menu");
    await page.mouse.move(600, 460);
    await page.waitForFunction(() => document.querySelector(".doc-ws")?.dataset.fullscreenChromeVisible === "false");

    // 6. Wheel scroll immediately hides revealed top chrome when pointer is outside top hold zone.
    await page.mouse.move(600, 8);
    await page.waitForFunction(() => document.querySelector(".doc-ws")?.dataset.fullscreenChromeVisible === "true");
    await page.mouse.move(600, 300);
    await page.mouse.wheel(0, 120);
    await page.waitForFunction(() => document.querySelector(".doc-ws")?.dataset.fullscreenChromeVisible === "false");

    // 7. In-app Immersive Mode on PDF: top capsule defaults hidden with padding-top: 0, reveals on top hover!
    await page.mouse.move(600, 8);
    await page.waitForFunction(() => document.querySelector(".doc-ws")?.dataset.fullscreenChromeVisible === "true");
    await page.click("#enter-imm");
    await page.mouse.move(600, 400);
    await page.waitForSelector(".reader-immersive-top");
    await page.waitForFunction(() => document.querySelector(".reader-immersive-top")?.dataset.visible === "false");
    assert.equal(await page.locator(".doc-ws").getAttribute("data-immersive-top"), "false");
    const immPaddingTop = await page.locator("#pdf-canvas").evaluate((el) => getComputedStyle(el).paddingTop);
    assert.equal(immPaddingTop, "0px", "immersive PDF must not waste 90px top padding when top capsule is hidden");

    // Glide mouse to top edge in immersive mode -> top capsule reveals cleanly!
    await page.mouse.move(600, 20);
    await page.waitForFunction(() => document.querySelector(".reader-immersive-top")?.dataset.visible === "true");
    await page.mouse.move(600, 400);
    await page.mouse.wheel(0, 80);
    await page.waitForFunction(() => document.querySelector(".reader-immersive-top")?.dataset.visible === "false");

    // 8. Exit OS fullscreen -> normal windowed chrome immediately restores.
    await page.evaluate(() => {
      document.documentElement.dataset.windowFullscreen = "false";
    });
    await page.mouse.move(600, 20);
    await page.waitForFunction(() => document.querySelector(".reader-immersive-top")?.dataset.visible === "true");
    await page.click(".doc-immersive-exit");
    await page.waitForFunction(() => document.querySelector(".doc-ws")?.dataset.fullscreenAutohide === undefined);
    assert.equal(await page.locator("#pdf-canvas").evaluate((el) => el.getBoundingClientRect().top), windowedBodyTop);
  },
);
