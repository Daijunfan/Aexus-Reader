import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const rootDir = path.resolve(import.meta.dirname, "..");
const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());

function walkFiles(dir, exts, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walkFiles(full, exts, out);
    else if (exts.some(ext => entry.name.endsWith(ext))) out.push(full);
  }
  return out;
}

test("Track A L2 structural guard: zero native date/color inputs in mindmap, zero opacity:0 tab switcher, zero brittle AppContextMenu danger regex", () => {
  const mindmapFiles = walkFiles(path.join(rootDir, "src/components/mindmap"), [".ts", ".tsx"]);
  const nativeDateHits = [];
  const nativeColorHits = [];
  for (const file of mindmapFiles) {
    const rel = path.relative(rootDir, file);
    const content = fs.readFileSync(file, "utf8");
    if (/type\s*=\s*["']date["']/.test(content)) nativeDateHits.push(rel);
    if (/type\s*=\s*["']color["']/.test(content)) nativeColorHits.push(rel);
  }
  assert.deepEqual(nativeDateHits, [], `Found native <input type="date"> in: ${nativeDateHits.join(", ")}`);
  assert.deepEqual(nativeColorHits, [], `Found native <input type="color"> in: ${nativeColorHits.join(", ")}`);

  const docWsCss = fs.readFileSync(path.join(rootDir, "src/components/reader/DocumentWorkspace.css"), "utf8");
  assert.doesNotMatch(docWsCss, /\.doc-ws-open-tabs-select\s*>\s*button\.ax-select-trigger[^}]*opacity:\s*0\b/);

  const ctxMenu = fs.readFileSync(path.join(rootDir, "src/components/common/AppContextMenu.tsx"), "utf8");
  assert.doesNotMatch(ctxMenu, /\/删除\|移除\|清空\|delete\|remove\|trash\/i/);

  const ocrPanel = fs.readFileSync(path.join(rootDir, "src/components/reader/ReaderOcrPanel.tsx"), "utf8");
  assert.doesNotMatch(ocrPanel, /role="switch"/);

  assert.equal(fs.existsSync(path.join(rootDir, "src/components/reader/ReaderOcrBanner.tsx")), false, "Dead ReaderOcrBanner.tsx must stay deleted");

  const tokensCss = fs.readFileSync(path.join(rootDir, "src/styles/tokens.css"), "utf8");
  assert.match(tokensCss, /\.aexus-toast\s*\{[^}]*inset:\s*auto\s+auto\s+74px\s+50%/);

  const notePaperCss = fs.readFileSync(path.join(rootDir, "src/components/reader/NotePaper.css"), "utf8");
  assert.match(notePaperCss, /\[data-mode="margin"\]\s+\.ar-note-inline-bar\s*\{[^}]*flex-wrap:\s*wrap/);

  for (const rel of ["src/components/ai/AiPermissionPopover.tsx", "src/components/ai/AiSessionPopover.tsx"]) {
    const src = fs.readFileSync(path.join(rootDir, rel), "utf8");
    assert.doesNotMatch(src, /const OUTSIDE_EXCLUDE\s*=/, `${rel} must reuse shared AxSelect overlay helpers`);
  }

  for (const rel of [
    "src/components/reader/DocumentBrowser.tsx",
    "src/components/reader/ReaderNavigator.tsx",
    "src/components/study/StudyCardRich.tsx",
    "src/components/study/StudyWorkspace.tsx",
  ]) {
    const src = fs.readFileSync(path.join(rootDir, rel), "utf8");
    assert.match(src, /destructive:\s*true/, `${rel} must explicitly mark destructive menu items`);
  }

  for (const rel of [
    "src/components/library/LibrarySheet.tsx",
    "src/components/ai/AiCustomEngineDialog.tsx",
  ]) {
    const src = fs.readFileSync(path.join(rootDir, rel), "utf8");
    assert.doesNotMatch(src, /[\u4e00-\u9fff]\?/, `${rel} must use full-width Chinese ？ (U+FF1F), never ASCII ?`);
  }

  const docBrowser = fs.readFileSync(path.join(rootDir, "src/components/reader/DocumentBrowser.tsx"), "utf8");
  assert.match(docBrowser, /documentFormatBadge\(/, "DocumentBrowser must reuse shared documentFormatBadge so .txt displays TXT");
  assert.doesNotMatch(docBrowser, /doc\.format\.toUpperCase\(\)/, "DocumentBrowser must not bypass documentFormatBadge with raw doc.format.toUpperCase()");

  const epubCss = fs.readFileSync(path.join(rootDir, "src/components/reader/EpubPagination.css"), "utf8");
  assert.match(epubCss, /\.ar-mode-single::before\{[^}]*--epub-single-top-mask/, "EPUB single-page mode must guard page 2+ top breathing margin");
});

test("Track A L3 headless behavioral: silent PDF OCR, AxSelect inside floating popovers, AxDateInput, AppConfirmHost Tab trap, AppContextMenu destructive flag, toast clear on setRoute, focusout auto-hide", {
  skip: !fs.existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async (t) => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1120, height: 740 } });
  page.on("pageerror", err => { throw err; });

  const themesCss = fs.readFileSync(path.join(rootDir, "contracts/themes.generated.css"), "utf8");
  const tokensCss = fs.readFileSync(path.join(rootDir, "src/styles/tokens.css"), "utf8").replace(/@import[^;]+;/g, "");
  const axSelectCss = fs.readFileSync(path.join(rootDir, "src/components/common/AxSelect.css"), "utf8");
  const axDateCss = fs.readFileSync(path.join(rootDir, "src/components/common/AxDateInput.css"), "utf8");
  const confirmCss = fs.readFileSync(path.join(rootDir, "src/components/common/AppConfirmHost.css"), "utf8");
  const ctxCss = fs.readFileSync(path.join(rootDir, "src/components/common/AppContextMenu.css"), "utf8");
  const commonCss = fs.readFileSync(path.join(rootDir, "src/components/common/common.css"), "utf8");
  const docWsCss = fs.readFileSync(path.join(rootDir, "src/components/reader/DocumentWorkspace.css"), "utf8");
  const rvHostCss = fs.readFileSync(path.join(rootDir, "src/components/review/ReviewPanelHost.css"), "utf8");
  const rvFormsCss = fs.readFileSync(path.join(rootDir, "src/components/review/reviewPanelForms.css"), "utf8");
  const tdsCss = fs.readFileSync(path.join(rootDir, "src/components/mindmap/TopicDetailsSheet.css"), "utf8");

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: "iife",
    jsx: "automatic",
    loader: { ".css": "empty" },
    logLevel: "error",
    define: { "process.env.NODE_ENV": '"production"' },
    stdin: {
      resolveDir: path.join(rootDir, "src/components/common"),
      loader: "tsx",
      contents: `
        import { useEffect, useRef, useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { AxSelect, isInsideFloatingOverlay } from './AxSelect';
        import { AxDateInput } from './AxDateInput';
        import { CommonDialog } from './CommonDialog';
        import { AppConfirmHost } from './AppConfirmHost';
        import { AppContextMenuHost, openAppContextMenu } from './AppContextMenu';
        import { confirmAction } from '../../api/confirmAction';
        import { useAexusStore } from '../../store/useAexusStore';
        import { useTopEdgeAutoHide } from '../reader/useFullscreenAutoHide';

        function PopoverHarness() {
          const [popOpen, setPopOpen] = useState(true);
          const [dlgOpen, setDlgOpen] = useState(false);
          const [sel, setSel] = useState('s1');
          const [dlgSel, setDlgSel] = useState('d1');
          const [date, setDate] = useState('2026-05-10');
          const [confirmState, setConfirmState] = useState('idle');
          const popRef = useRef(null);
          const autoHostRef = useRef(null);
          const topVisible = useTopEdgeAutoHide({ active: true, host: autoHostRef, pinned: false, revealZonePx: 8, holdZonePx: 64, hideDelayMs: 40 });

          useEffect(() => {
            if (!popOpen) return;
            const onDown = (e) => {
              if (popRef.current?.contains(e.target) || isInsideFloatingOverlay(e.target)) return;
              setPopOpen(false);
            };
            document.addEventListener('pointerdown', onDown, true);
            return () => document.removeEventListener('pointerdown', onDown, true);
          }, [popOpen]);

          window.__ta = {
            openConfirm: () => {
              void confirmAction({ title: 'Delete?', message: 'Proceed?', okLabel: 'Delete', cancelLabel: 'Cancel', kind: 'warning' })
                .then(ok => setConfirmState(ok ? 'ok' : 'cancel'));
            },
            openDialog: () => setDlgOpen(true),
            openNestedContextMenu: () => {
              void openAppContextMenu([
                {
                  kind: 'submenu',
                  label: 'Level 1',
                  items: [
                    {
                      kind: 'submenu',
                      label: 'Level 2',
                      items: [{ kind: 'item', id: 'leaf', label: 'Leaf Action' }],
                    },
                  ],
                },
              ], { x: 120, y: 120 });
            },
            openContextMenu: () => {
              void openAppContextMenu([
                { kind: 'item', id: 'unstar', label: 'Remove Star' },
                { kind: 'item', id: 'del', label: 'Delete Card', destructive: true },
              ], { x: 120, y: 120 });
            },
            testToastRouteClear: () => {
              const s = useAexusStore.getState();
              s.setRoute({ kind: 'document', documentId: 'd1' });
              s.showToast('Transient reader toast');
              const before = useAexusStore.getState().toastMessage;
              s.setRoute({ kind: 'library', section: 'documents' });
              const after = useAexusStore.getState().toastMessage;
              return { before, after };
            },
          };

          return (
            <div className="aexus-shell" style={{ display: 'block', padding: 20 }}>
              <div ref={autoHostRef} data-top-visible={String(topVisible)}>
                <div className="doc-ws-title"><button id="top-chrome-btn" type="button">Top</button></div>
                <button id="body-focus-btn" type="button" style={{ marginTop: 120 }}>Body</button>
              </div>
              <span className="doc-ws-open-tabs">
                <AxSelect
                  size="sm"
                  className="doc-ws-open-tabs-select"
                  data-control-id="test.openTabs"
                  aria-label="打开的标签列表"
                  value="t1"
                  options={[{ value: 't1', label: 'Tab 1' }, { value: 't2', label: 'Tab 2' }]}
                  onChange={() => {}}
                />
              </span>
              {popOpen && (
                <div ref={popRef} id="floating-pop" className="tds-sheet" role="dialog" style={{ display: 'block', position: 'relative', padding: 12, border: '1px solid #ccc' }}>
                  <AxSelect
                    data-control-id="test.popSelect"
                    aria-label="Deck"
                    value={sel}
                    options={[{ value: 's1', label: 'One' }, { value: 's2', label: 'Two' }]}
                    onChange={setSel}
                  />
                  <AxDateInput aria-label="Due date" value={date} onChange={setDate} />
                </div>
              )}
              {dlgOpen && (
                <CommonDialog title="Modal with Select" variant="theme-left" onDismiss={() => setDlgOpen(false)}>
                  <div id="dlg-body" style={{ padding: 12 }}>
                    <AxSelect
                      data-control-id="test.dlgSelect"
                      aria-label="Modal Choice"
                      value={dlgSel}
                      options={[{ value: 'd1', label: 'Alpha' }, { value: 'd2', label: 'Beta' }]}
                      onChange={setDlgSel}
                    />
                  </div>
                </CommonDialog>
              )}
              <div className="rv-shade" style={{ position: 'fixed', right: 16, top: 16, width: 320, height: 260 }}>
                <div className="rv-panel" data-review-surface="edit" id="rv-cloze-probe" style={{ width: '100%', maxHeight: 260 }}>
                  <header><strong>编辑卡片</strong></header>
                  <form className="rv-form-fields">
                    <div className="rv-form-scroll">
                      <fieldset><div style={{ height: 340 }}>Tall cloze fields</div></fieldset>
                    </div>
                    <div className="rv-form-footer" id="rv-cloze-footer">
                      <button type="button" className="rv-danger">删除</button>
                      <button type="button">取消</button>
                      <button type="button" className="rv-primary">保存</button>
                    </div>
                  </form>
                </div>
              </div>
              <div id="pop-open">{String(popOpen)}</div>
              <div id="dlg-open">{String(dlgOpen)}</div>
              <div id="sel-val">{sel}</div>
              <div id="date-val">{date}</div>
              <div id="confirm-state">{confirmState}</div>
              <div className="aexus-toast" id="toast-probe">Bottom toast</div>
              <AppConfirmHost />
              <AppContextMenuHost />
            </div>
          );
        }

        createRoot(document.getElementById('root')).render(<PopoverHarness />);
      `,
    },
  });

  await page.setContent(`<!doctype html><html data-theme="lightWhite"><head><style>
    ${themesCss}\n${tokensCss}\n${commonCss}\n${tdsCss}\n${axSelectCss}\n${axDateCss}\n${confirmCss}\n${ctxCss}\n${docWsCss}\n${rvHostCss}\n${rvFormsCss}
  </style></head><body><div id="root"></div></body></html>`);
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.waitForSelector('[data-control-id="test.popSelect"]');

  // 1. AxSelect inside capture-pointerdown popover commits click without closing parent popover
  await page.click('[data-control-id="test.popSelect"]');
  await page.waitForSelector('[role="listbox"]');
  await page.click('[role="option"]:has-text("Two")');
  await page.waitForTimeout(40);
  assert.equal(await page.textContent("#pop-open"), "true", "Selecting AxSelect option must not close parent popover");
  assert.equal(await page.textContent("#sel-val"), "s2", "AxSelect click must commit new value");

  // 2. AxDateInput opens calendar popover inside floating popover, focuses selected day, traps Tab inside calendar, and closes cleanly on Escape
  await page.click("#floating-pop .ax-date-trigger");
  await page.waitForSelector(".ax-date-menu");
  await page.waitForTimeout(30);
  const dateFocusInfo = await page.evaluate(() => {
    const menu = document.querySelector(".ax-date-menu");
    const menuRect = menu.getBoundingClientRect();
    const days = Array.from(menu.querySelectorAll(".ax-date-day"));
    const maxDayRight = Math.max(...days.map(d => d.getBoundingClientRect().right));
    const minDayLeft = Math.min(...days.map(d => d.getBoundingClientRect().left));
    return {
      inMenu: Boolean(document.activeElement?.closest(".ax-date-menu")),
      isSelected: document.activeElement?.getAttribute("data-selected"),
      text: document.activeElement?.textContent?.trim(),
      overflowX: menu.scrollWidth - menu.clientWidth,
      menuLeft: menuRect.left,
      menuRight: menuRect.right,
      minDayLeft,
      maxDayRight,
      zIndex: Number(getComputedStyle(menu).zIndex) || 0,
    };
  });
  assert.equal(dateFocusInfo.inMenu, true, "Opening AxDateInput calendar must focus a day inside the calendar");
  assert.equal(dateFocusInfo.isSelected, "true", "Initial focus must land on data-selected day (2026-05-10)");
  assert.equal(dateFocusInfo.text, "10", "Initial focus must land on day 10");
  assert.ok(dateFocusInfo.overflowX <= 1, `AxDateInput calendar must not overflow horizontally inside .tds-sheet (overflow=${dateFocusInfo.overflowX})`);
  assert.ok(dateFocusInfo.minDayLeft >= dateFocusInfo.menuLeft - 0.5 && dateFocusInfo.maxDayRight <= dateFocusInfo.menuRight + 0.5, `All 7 day columns must sit inside calendar card (${dateFocusInfo.minDayLeft}..${dateFocusInfo.maxDayRight} vs ${dateFocusInfo.menuLeft}..${dateFocusInfo.menuRight})`);
  assert.ok(dateFocusInfo.zIndex >= 9500, `AxDateInput calendar z-index must sit above modal footers (got ${dateFocusInfo.zIndex})`);
  await page.keyboard.press("Tab");
  await page.waitForTimeout(30);
  const afterTabInMenu = await page.evaluate(() => Boolean(document.activeElement?.closest(".ax-date-menu")));
  assert.equal(await page.locator(".ax-date-menu").count(), 1, "Tab inside AxDateInput calendar must keep calendar open");
  assert.equal(afterTabInMenu, true, "Tab inside AxDateInput calendar must trap focus within the calendar");
  await page.keyboard.press("Escape");
  await page.waitForTimeout(40);
  assert.equal(await page.locator(".ax-date-menu").count(), 0, "Escape must close AxDateInput calendar");
  assert.equal(await page.textContent("#pop-open"), "true", "Escape on AxDateInput must not close parent popover");

  // 3. Multi-tab open-tabs switcher trigger has opacity 1 and is hit-testable
  const tabSwitcher = await page.evaluate(() => {
    const btn = document.querySelector('[data-control-id="test.openTabs"]');
    const cs = getComputedStyle(btn);
    const r = btn.getBoundingClientRect();
    const hit = document.elementFromPoint((r.left + r.right) / 2, (r.top + r.bottom) / 2);
    return { opacity: Number(cs.opacity), hitSelf: hit === btn || btn.contains(hit) };
  });
  assert.equal(tabSwitcher.opacity, 1, "Tab switcher trigger must have opacity: 1");
  assert.equal(tabSwitcher.hitSelf, true, "Tab switcher trigger must be hit-testable");

  // 4. Toast is positioned at bottom and cleared on setRoute
  const toastCheck = await page.evaluate(() => {
    const rect = document.getElementById("toast-probe").getBoundingClientRect();
    const routeClear = window.__ta.testToastRouteClear();
    return { bottomGap: window.innerHeight - rect.bottom, top: rect.top, routeClear };
  });
  assert.ok(toastCheck.top > 400 && toastCheck.bottomGap >= 64 && toastCheck.bottomGap <= 84, `Toast must sit cleanly above bottom rating bar (top=${toastCheck.top}, bottomGap=${toastCheck.bottomGap})`);
  assert.equal(toastCheck.routeClear.before, "Transient reader toast");
  assert.equal(toastCheck.routeClear.after, null, "setRoute must clear stale toastMessage");

  // 5. AppContextMenu explicit destructive flag (Remove Star is NOT red; Delete Card IS red)
  await page.evaluate(() => window.__ta.openContextMenu());
  await page.waitForSelector(".ax-ctx-menu");
  const dangerFlags = await page.evaluate(() => {
    const items = Array.from(document.querySelectorAll(".ax-ctx-menu [role='menuitem']"));
    return items.map(el => ({ label: el.textContent.trim(), isDanger: el.classList.contains("is-danger") }));
  });
  assert.deepEqual(dangerFlags, [
    { label: "Remove Star", isDanger: false },
    { label: "Delete Card", isDanger: true },
  ]);
  await page.keyboard.press("Escape");

  // 6. AppConfirmHost auto-focuses safe Cancel button and traps Tab inside dialog
  await page.evaluate(() => window.__ta.openConfirm());
  await page.waitForSelector('[role="alertdialog"]');
  const initialFocus = await page.evaluate(() => document.activeElement?.className ?? "");
  assert.match(initialFocus, /ax-confirm-cancel/, "Destructive confirm must auto-focus Cancel");
  await page.keyboard.press("Tab");
  const afterTab1 = await page.evaluate(() => document.activeElement?.className ?? "");
  assert.match(afterTab1, /ax-confirm-ok/);
  await page.keyboard.press("Tab");
  const afterTab2 = await page.evaluate(() => document.activeElement?.className ?? "");
  assert.match(afterTab2, /ax-confirm-cancel/, "Tab must wrap cleanly inside AppConfirmHost");
  await page.keyboard.press("Escape");

  // 7. useTopEdgeAutoHide hides cleanly after focusout leaves top chrome
  await page.mouse.move(300, 300);
  await page.click("#top-chrome-btn");
  assert.equal(await page.getAttribute("[data-top-visible]", "data-top-visible"), "true");
  await page.click("#body-focus-btn");
  await page.waitForFunction(() => document.querySelector("[data-top-visible]")?.getAttribute("data-top-visible") === "false", null, { timeout: 1500 });

  // 8. CommonDialog Escape while AxSelect is open closes ONLY the listbox; second Escape is handled & stopped by CommonDialog itself
  await page.evaluate(() => {
    window.__taWindowEscCount = 0;
    window.__taWindowEscListener = (e) => { if (e.key === "Escape") window.__taWindowEscCount += 1; };
    window.addEventListener("keydown", window.__taWindowEscListener, false);
    window.__ta.openDialog();
  });
  await page.waitForSelector('[data-control-id="test.dlgSelect"]');
  await page.click('[data-control-id="test.dlgSelect"]');
  await page.waitForSelector('[role="listbox"]');
  await page.keyboard.press("Escape");
  await page.waitForTimeout(40);
  assert.equal(await page.locator('[role="listbox"]').count(), 0, "Escape must close AxSelect listbox");
  assert.equal(await page.textContent("#dlg-open"), "true", "Escape on open AxSelect must NOT dismiss parent CommonDialog");
  await page.keyboard.press("Escape");
  await page.waitForTimeout(40);
  assert.equal(await page.textContent("#dlg-open"), "false", "Second Escape must dismiss CommonDialog");
  const leakedEsc = await page.evaluate(() => {
    window.removeEventListener("keydown", window.__taWindowEscListener, false);
    return window.__taWindowEscCount;
  });
  assert.equal(leakedEsc, 0, "CommonDialog capture Escape must stopPropagation instead of leaking to window");

  // 9. AppContextMenu nested submenu ArrowRight/ArrowLeft steps one level at a time
  await page.evaluate(() => window.__ta.openNestedContextMenu());
  await page.waitForSelector('.ax-ctx-menu button:has-text("Level 1")');
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("ArrowRight");
  await page.waitForSelector('.ax-ctx-submenu button:has-text("Level 2")');
  await page.waitForTimeout(40);
  await page.keyboard.press("ArrowRight");
  await page.waitForSelector('.ax-ctx-submenu button:has-text("Leaf Action")');
  await page.waitForTimeout(40);
  await page.keyboard.press("ArrowLeft");
  await page.waitForTimeout(40);
  assert.equal(await page.locator('.ax-ctx-submenu button:has-text("Leaf Action")').count(), 0, "First ArrowLeft must close level-2 submenu");
  assert.equal(await page.locator('.ax-ctx-submenu button:has-text("Level 2")').count(), 1, "First ArrowLeft must keep level-1 submenu open");
  await page.keyboard.press("ArrowLeft");
  await page.waitForTimeout(40);
  assert.equal(await page.locator('.ax-ctx-submenu button:has-text("Level 2")').count(), 0, "Second ArrowLeft must close level-1 submenu");
  assert.equal(await page.locator('.ax-ctx-menu button:has-text("Level 1")').count(), 1, "Root menu must stay open");
  await page.keyboard.press("Escape");

  // 10. Review card editor sticky footer stays 100% visible inside constrained cloze popover height
  const footerBounds = await page.evaluate(() => {
    const panel = document.getElementById("rv-cloze-probe").getBoundingClientRect();
    const footer = document.getElementById("rv-cloze-footer").getBoundingClientRect();
    return { panelBottom: panel.bottom, footerTop: footer.top, footerBottom: footer.bottom, footerHeight: footer.height };
  });
  assert.ok(footerBounds.footerHeight >= 24 && footerBounds.footerBottom <= footerBounds.panelBottom + 1, "Sticky review form footer must stay completely visible inside constrained panel");
});
