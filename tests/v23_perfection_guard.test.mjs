import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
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

test("v23 L2 structural guard: zero OS-native <select>, zero plugin-dialog confirm / window.confirm, zero #ff80ff, zero raw <progress>", () => {
  const codeFiles = walkFiles(path.join(rootDir, "src"), [".ts", ".tsx"]);
  const cssFiles = walkFiles(path.join(rootDir, "src"), [".css"]);

  const selectHits = [];
  const confirmHits = [];
  const progressHits = [];
  const deadExportHits = [];
  const magentaHits = [];
  const bareAxNotHits = [];

  for (const file of codeFiles) {
    const rel = path.relative(rootDir, file);
    const content = fs.readFileSync(file, "utf8");
    if (/<select\b/.test(content)) selectHits.push(rel);
    if (/import\s*\{[^}]*\bconfirm\b[^}]*\}\s*from\s*["']@tauri-apps\/plugin-dialog["']/.test(content)) confirmHits.push(rel);
    if (/\bwindow\.confirm\s*\(/.test(content)) confirmHits.push(rel);
    if (/<progress\b/.test(content)) progressHits.push(rel);
    if (/\b(?:warmNativeContextMenuSupport|disposeNativeDragListener)\b/.test(content)) deadExportHits.push(rel);
  }
  for (const file of cssFiles) {
    const rel = path.relative(rootDir, file);
    const content = fs.readFileSync(file, "utf8");
    if (/#ff80ff/i.test(content)) magentaHits.push(rel);
    for (const line of content.split("\n")) {
      if (/button:not\(\.ax-/.test(line) || /:where\([^)]*button:not\(\.ax-/.test(line)) {
        bareAxNotHits.push(`${rel}: ${line.trim()}`);
      }
    }
  }

  assert.deepEqual(selectHits, [], `Found raw <select> elements in: ${selectHits.join(", ")}`);
  assert.deepEqual(confirmHits, [], `Found OS-native confirm dialogs in: ${confirmHits.join(", ")}`);
  assert.deepEqual(progressHits, [], `Found raw <progress> elements in: ${progressHits.join(", ")}`);
  assert.deepEqual(deadExportHits, [], `Found deleted dead exports in: ${deadExportHits.join(", ")}`);
  assert.deepEqual(magentaHits, [], `Found legacy #ff80ff rings in: ${magentaHits.join(", ")}`);
  assert.deepEqual(bareAxNotHits, [], `Found bare button:not(.ax-...) or zero-specificity :where(... button:not(.ax-...)); use button:where(:not(.ax-...)) in:\n${bareAxNotHits.join("\n")}`);
});

test("v23 L3 headless behavioral: AxSelect portal & Escape isolation, AppConfirmHost, global checkbox & LibraryDialogChrome", {
  skip: !fs.existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async (t) => {
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1024, height: 700 } });
  page.on("pageerror", err => { throw err; });

  const themesCss = fs.readFileSync(path.join(rootDir, "contracts/themes.generated.css"), "utf8");
  const tokensCss = fs.readFileSync(path.join(rootDir, "src/styles/tokens.css"), "utf8").replace(/@import[^;]+;/g, "");
  const axSelectCss = fs.readFileSync(path.join(rootDir, "src/components/common/AxSelect.css"), "utf8");
  const confirmCss = fs.readFileSync(path.join(rootDir, "src/components/common/AppConfirmHost.css"), "utf8");
  const dialogChromeCss = fs.readFileSync(path.join(rootDir, "src/components/library/LibraryDialogChrome.css"), "utf8");
  const mapAnnCss = fs.readFileSync(path.join(rootDir, "src/components/mindmap/MapAnnotations.css"), "utf8");
  const pdfExportCss = fs.readFileSync(path.join(rootDir, "src/components/reader/DocumentPdfExport.css"), "utf8");
  const topicDetailsCss = fs.readFileSync(path.join(rootDir, "src/components/mindmap/TopicDetailsSheet.css"), "utf8");
  const topicPanelCss = fs.readFileSync(path.join(rootDir, "src/components/mindmap/TopicDetailPanel.css"), "utf8");
  const templateGalleryCss = fs.readFileSync(path.join(rootDir, "src/components/mindmap/MapTemplateGallery.css"), "utf8");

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
        import { useState } from 'react';
        import { createRoot } from 'react-dom/client';
        import { AxSelect } from './AxSelect';
        import { AppConfirmHost } from './AppConfirmHost';
        import { CommonDialog } from './CommonDialog';
        import { confirmAction } from '../../api/confirmAction';
        import { localRoots } from './liveElements';
        import { editHistoryOwner, editHistoryTitles } from '../../store/menuContext';
        import { keyCommand, nativeAccelerator } from '../../store/desktopCommands';
        import { useAexusStore } from '../../store/useAexusStore';
        import { NotePaper } from '../reader/NotePaper';

        function Harness() {
          const [val, setVal] = useState('a');
          const [dialogOpen, setDialogOpen] = useState(true);
          const [confirmResult, setConfirmResult] = useState('pending');
          const [checked, setChecked] = useState(true);
          const [noteOpen, setNoteOpen] = useState(false);
          const [noteClosedCount, setNoteClosedCount] = useState(0);
          window.__w7 = {
            localRoots,
            editHistoryOwner,
            editHistoryTitles,
            keyCommand,
            nativeAccelerator,
            setHeadlessHost: (v) => useAexusStore.setState({ headlessHost: v, platform: 'macos', route: { kind: 'study', studySetId: 's1' } }),
            openBodyConfirm: () => {
              setDialogOpen(false);
              setTimeout(() => {
                void confirmAction({ title: 'Discard', message: 'Unsaved', okLabel: '放弃', cancelLabel: '取消', kind: 'warning' })
                  .then(ok => setConfirmResult(ok ? 'accepted' : 'cancelled'));
              }, 0);
            },
            openNote: () => { setDialogOpen(false); setNoteOpen(true); },
          };
          return (
            <div className="aexus-shell">
              <input id="global-cb" type="checkbox" checked={checked} onChange={e => setChecked(e.target.checked)} />
              {dialogOpen && <dialog open className="al-dialog" id="study-export-dialog">
                <header><h2>Export</h2></header>
                <div className="al-dialog-actions">
                  <button type="button" className="al-primary" id="export-primary">导出</button>
                </div>
              </dialog>}
              {noteOpen && (
                <div className="ar-note-inline-overlay" role="dialog" aria-label="Note space">
                  <NotePaper
                    note={{ id: 'n1', documentID: 'd1', studySetID: '', pageIndex: 0, anchorY: 0.25, anchorX: 0, minimumHeight: 112, strokes: [], displayMode: 'margin', sourceExcerptID: 'e1', blocks: [{ id: 'b1', kind: 'markdown', content: 'saved', drawingStrokes: [], createdAt: 1 }], revision: 1, updatedAt: 1 }}
                    editor={{ busy: false, canDelete: true, onUpdate: () => {}, onSave: () => {}, onClose: () => { setNoteOpen(false); setNoteClosedCount(c => c + 1); }, onSaveImage: async () => '' }}
                  />
                </div>
              )}
              <span id="note-closed-out">{noteClosedCount}</span>
              {dialogOpen && (
                <CommonDialog title="Test Modal" variant="theme-right" onDismiss={() => setDialogOpen(false)}>
                  <AxSelect
                    data-control-id="test.select"
                    aria-label="Test Select"
                    value={val}
                    options={[
                      { value: 'a', label: 'Alpha' },
                      { value: 'b', label: 'Beta' },
                      { value: 'c', label: 'Gamma' },
                    ]}
                    onChange={setVal}
                  />
                  <button id="open-confirm" type="button" onClick={() => {
                    void confirmAction({
                      title: 'Confirm Test',
                      message: 'Proceed?',
                      okLabel: 'Yes',
                      cancelLabel: 'No',
                      kind: 'warning',
                    }).then(ok => setConfirmResult(ok ? 'accepted' : 'cancelled'));
                  }}>Confirm</button>
                  <span id="val-out">{val}</span>
                  <span id="confirm-out">{confirmResult}</span>
                </CommonDialog>
              )}
              <AppConfirmHost />
            </div>
          );
        }

        createRoot(document.getElementById('root')).render(<Harness />);
      `,
    },
  });

  await page.setContent(`<!doctype html><html data-theme="darkBlack"><head><style>
    ${themesCss}
    ${tokensCss}
    ${axSelectCss}
    ${confirmCss}
    ${dialogChromeCss}
    ${mapAnnCss}
    ${pdfExportCss}
    ${topicDetailsCss}
    ${topicPanelCss}
    ${templateGalleryCss}
  </style></head><body><div id="root"></div></body></html>`);
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.waitForSelector('[data-control-id="test.select"]');

  // 1. Global checked checkbox keeps filled rounded box with SVG checkmark (BB-V23-2)
  const cbStyle = await page.evaluate(() => {
    const s = getComputedStyle(document.getElementById("global-cb"));
    return { bg: s.backgroundColor, img: s.backgroundImage, width: s.width, height: s.height };
  });
  assert.notEqual(cbStyle.bg, "rgba(0, 0, 0, 0)", "Checked checkbox must have visible solid fill");
  assert.ok(cbStyle.img.includes("data:image/svg+xml"), "Checked checkbox must paint crisp SVG checkmark");
  assert.equal(cbStyle.width, "15px");

  // 2. .al-dialog renders dark themed surface even outside .al-library (STD-V23-1)
  const exportStyle = await page.evaluate(() => {
    const d = getComputedStyle(document.getElementById("study-export-dialog"));
    const b = getComputedStyle(document.getElementById("export-primary"));
    return { dialogBg: d.backgroundColor, dialogBorderWidth: d.borderTopWidth, primaryBg: b.backgroundColor };
  });
  assert.notEqual(exportStyle.dialogBg, "rgb(255, 255, 255)", "Dark mode .al-dialog outside .al-library must not fall back to white UA dialog");
  assert.equal(exportStyle.dialogBorderWidth, "1px", ".al-dialog must use 1px themed border, not 3px UA border");
  assert.notEqual(exportStyle.primaryBg, "rgba(0, 0, 0, 0)", ".al-primary must retain solid primary fill outside .al-library");

  // 3. AxSelect opens portaled listbox inside open <dialog>, Escape closes ONLY listbox (not CommonDialog!)
  await page.click('[data-control-id="test.select"]');
  await page.waitForSelector('[role="listbox"]');
  await page.keyboard.press("Escape");
  await page.waitForTimeout(50);
  const afterEscSelect = await page.evaluate(() => ({
    listboxOpen: Boolean(document.querySelector('[role="listbox"]')),
    dialogStillOpen: Boolean(document.querySelector("dialog.ax-dialog[open]")),
  }));
  assert.equal(afterEscSelect.listboxOpen, false, "Escape must close AxSelect listbox");
  assert.equal(afterEscSelect.dialogStillOpen, true, "Escape on AxSelect must NOT dismiss parent CommonDialog");

  // 4. AxSelect keyboard navigation selects Beta
  await page.click('[data-control-id="test.select"]');
  await page.waitForSelector('[role="listbox"]');
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("Enter");
  await page.waitForTimeout(50);
  assert.equal(await page.textContent("#val-out"), "b");

  // 5. AppConfirmHost resolves false on Escape and true on OK without touching CommonDialog
  await page.click("#open-confirm");
  await page.waitForSelector('[role="alertdialog"]');
  await page.keyboard.press("Escape");
  await page.waitForTimeout(50);
  assert.equal(await page.textContent("#confirm-out"), "cancelled");
  assert.equal(await page.evaluate(() => Boolean(document.querySelector("dialog.ax-dialog[open]"))), true);

  await page.click("#open-confirm");
  await page.waitForSelector('[role="alertdialog"]');
  await page.click(".ax-confirm-ok");
  await page.waitForTimeout(50);
  assert.equal(await page.textContent("#confirm-out"), "accepted");

  // 6. Wave 5/6.5 visual guards in Light mode: MapAnnotations height, primary CTAs, and (0,1,1) button padding over global reset
  const w5Visual = await page.evaluate(() => {
    document.documentElement.dataset.theme = "lightWhite";
    const wrap = document.createElement("div");
    wrap.innerHTML = `
      <dialog open class="ma-dialog" id="w5-ma"><header><h2>外框</h2></header><nav><button aria-pressed="true">外框</button></nav><div class="ma-layout" id="w5-ma-layout"><aside>Empty</aside><div class="ma-form">Form</div></div></dialog>
      <div class="doc-pdf-export"><button type="button" class="primary" id="w5-pdf-primary">导出…</button></div>
      <div class="tds-sheet"><div class="tds-tabs"><button type="button" aria-selected="true" id="w5-tds-tab">任务</button></div><button type="button" class="tds-primary" id="w5-tds-primary">添加任务</button></div>
      <div class="td-panel"><div class="td-body"><section class="td-marker-group"><div><button type="button" id="w6-td-marker">1</button></div></section></div><footer><button type="button" id="w6-td-cancel">取消</button><button type="button" class="td-apply" id="w6-td-apply">应用</button></footer></div>
      <div class="mtg-gallery"><footer><button type="button" id="w6-mtg-blank">空白脑图</button><button type="button" class="mtg-create" id="w6-mtg-create">创建思维导图</button></footer></div>
    `;
    document.body.appendChild(wrap);
    const px = (el, prop) => parseFloat(getComputedStyle(el)[prop]);
    const maLayoutH = document.getElementById("w5-ma-layout").getBoundingClientRect().height;
    const pdfBg = getComputedStyle(document.getElementById("w5-pdf-primary")).backgroundColor;
    const tdsTabBg = getComputedStyle(document.getElementById("w5-tds-tab")).backgroundColor;
    const tdsPrimaryBg = getComputedStyle(document.getElementById("w5-tds-primary")).backgroundColor;
    const tdCancel = document.getElementById("w6-td-cancel");
    const tdApply = document.getElementById("w6-td-apply");
    const tdMarker = document.getElementById("w6-td-marker");
    const mtgBlank = document.getElementById("w6-mtg-blank");
    const mtgCreate = document.getElementById("w6-mtg-create");
    const res = {
      maLayoutH, pdfBg, tdsTabBg, tdsPrimaryBg,
      tdCancelPad: px(tdCancel, "paddingLeft"), tdCancelBorder: px(tdCancel, "borderTopWidth"),
      tdApplyPad: px(tdApply, "paddingLeft"), tdApplyBg: getComputedStyle(tdApply).backgroundColor,
      tdMarkerBg: getComputedStyle(tdMarker).backgroundColor, tdMarkerRadius: px(tdMarker, "borderTopLeftRadius"),
      mtgBlankPad: px(mtgBlank, "paddingLeft"), mtgCreatePad: px(mtgCreate, "paddingLeft"),
      mtgCreateBg: getComputedStyle(mtgCreate).backgroundColor,
    };
    wrap.remove();
    return res;
  });
  assert.ok(w5Visual.maLayoutH >= 300, `MapAnnotations .ma-layout must not collapse (got ${w5Visual.maLayoutH}px)`);
  for (const [label, bg] of [
    ["DocumentPdfExport .primary", w5Visual.pdfBg],
    ["TopicDetailsSheet active tab", w5Visual.tdsTabBg],
    ["TopicDetailsSheet .tds-primary", w5Visual.tdsPrimaryBg],
    ["TopicDetailPanel .td-apply", w5Visual.tdApplyBg],
    ["MapTemplateGallery .mtg-create", w5Visual.mtgCreateBg],
  ]) {
    assert.ok(bg !== "rgb(255, 255, 255)" && bg !== "rgba(0, 0, 0, 0)", `${label} must retain solid accent fill in Light mode (got ${bg})`);
  }
  assert.ok(w5Visual.tdCancelPad >= 6 && w5Visual.tdCancelBorder >= 1, `TopicDetailPanel secondary button must retain padding & border (got pad=${w5Visual.tdCancelPad}, border=${w5Visual.tdCancelBorder})`);
  assert.ok(w5Visual.tdApplyPad >= 6, `TopicDetailPanel .td-apply must retain padding (got ${w5Visual.tdApplyPad}px)`);
  assert.ok(w5Visual.tdMarkerBg !== "rgba(0, 0, 0, 0)" && w5Visual.tdMarkerRadius >= 4, `TopicDetailPanel marker tile must keep rounded container fill (got bg=${w5Visual.tdMarkerBg}, r=${w5Visual.tdMarkerRadius})`);
  assert.ok(w5Visual.mtgBlankPad >= 8 && w5Visual.mtgCreatePad >= 8, `MapTemplateGallery footer buttons must retain padding (got ${w5Visual.mtgBlankPad}/${w5Visual.mtgCreatePad})`);

  // 7. Wave 7 L3 behavioral guards: docOnly Study Cmd+Z with HUD open, unfocused NotePaper Escape, body-portaled AppConfirmHost hit-testing
  const w7Undo = await page.evaluate(() => {
    window.__w7.setHeadlessHost(true);
    const wrap = document.createElement("div");
    wrap.className = "study-shell";
    wrap.style.cssText = "width:600px;height:400px;";
    wrap.innerHTML = `
      <div class="study-map" style="display:none"><div class="mm-workspace" data-undo-title="撤销修改摘录颜色"></div></div>
      <div class="ar-reader" data-history-owner="map"><section class="ar-excerpt-hud" role="dialog"><button type="button" id="w7-swatch">Blue</button></section></div>
    `;
    document.body.appendChild(wrap);
    document.getElementById("study-export-dialog")?.removeAttribute("open");
    document.querySelector("dialog.ax-dialog")?.removeAttribute("open");
    document.body.focus();
    const titles = window.__w7.editHistoryTitles();
    const ownerIsMap = window.__w7.editHistoryOwner("undo")?.classList.contains("mm-workspace") ?? false;
    const cmd = window.__w7.keyCommand(new KeyboardEvent("keydown", { key: "z", metaKey: true, bubbles: true, cancelable: true }));
    const nativeBypass = window.__w7.nativeAccelerator("edit.undo");
    wrap.remove();
    return { titles, ownerIsMap, cmd, nativeBypass };
  });
  assert.equal(w7Undo.ownerIsMap, true, "docOnly Study mode must resolve hidden .mm-workspace as undo owner");
  assert.equal(w7Undo.titles.undoTitle, "撤销修改摘录颜色");
  assert.equal(w7Undo.cmd, "edit.undo", "Cmd+Z must resolve edit.undo even while .ar-excerpt-hud is open");
  assert.equal(w7Undo.nativeBypass, false, "headlessHost must let DOM keydown dispatch edit.undo");

  await page.evaluate(() => {
    window.__w7.openNote();
  });
  await page.waitForSelector(".ar-note-inline-overlay");
  await page.evaluate(() => {
    if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
  });
  await page.keyboard.press("Escape");
  await page.waitForTimeout(50);
  assert.equal(await page.evaluate(() => Boolean(document.querySelector(".ar-note-inline-overlay"))), false, "Escape must dismiss NotePaper even when textarea is unfocused");
  assert.equal(await page.textContent("#note-closed-out"), "1");

  await page.evaluate(() => window.__w7.openBodyConfirm());
  await page.waitForSelector("body > dialog.ax-confirm-scrim[role='alertdialog']");
  const confirmHit = await page.evaluate(() => {
    const ok = document.querySelector("body > .ax-confirm-scrim .ax-confirm-ok");
    const r = ok.getBoundingClientRect();
    const hit = document.elementFromPoint((r.left + r.right) / 2, (r.top + r.bottom) / 2);
    return { inLocalRoots: Boolean(ok.closest(window.__w7.localRoots)), hitMatchesOk: Boolean(hit?.closest("button") === ok) };
  });
  assert.equal(confirmHit.inLocalRoots, true, "Body-portaled .ax-confirm-scrim must be included in localRoots for live ui click");
  assert.equal(confirmHit.hitMatchesOk, true, "elementFromPoint must hit AppConfirmHost OK button");
});
