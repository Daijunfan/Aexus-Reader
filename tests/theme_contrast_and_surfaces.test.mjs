import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import test from "node:test";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);

function parseRgba(color) {
  const rgbMatch = color.match(/rgba?\((\d+(?:\.\d+)?),\s*(\d+(?:\.\d+)?),\s*(\d+(?:\.\d+)?)(?:,\s*(\d+(?:\.\d+)?))?\)/);
  if (rgbMatch) {
    return [Number(rgbMatch[1]), Number(rgbMatch[2]), Number(rgbMatch[3]), rgbMatch[4] === undefined ? 1 : Number(rgbMatch[4])];
  }
  const srgbMatch = color.match(/color\(srgb\s+(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)(?:\s*\/\s*(\d+(?:\.\d+)?))?\)/);
  assert.ok(srgbMatch, `expected rgb/rgba/color(srgb) color, got ${color}`);
  return [
    Number(srgbMatch[1]) * 255,
    Number(srgbMatch[2]) * 255,
    Number(srgbMatch[3]) * 255,
    srgbMatch[4] === undefined ? 1 : Number(srgbMatch[4]),
  ];
}

function compositeOver(fgColor, bgColor) {
  const [fr, fg, fb, fa] = parseRgba(fgColor);
  const [br, bg, bb] = parseRgba(bgColor);
  const r = fr * fa + br * (1 - fa);
  const g = fg * fa + bg * (1 - fa);
  const b = fb * fa + bb * (1 - fa);
  return `rgb(${r}, ${g}, ${b})`;
}

function parseRgb(color) {
  const [r, g, b] = parseRgba(color);
  return [r, g, b];
}

function relativeLuminance([r, g, b]) {
  const channel = v => {
    const s = v / 255;
    return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b);
}

function contrastRatio(fg, bg) {
  const l1 = relativeLuminance(parseRgb(fg));
  const l2 = relativeLuminance(parseRgb(bg));
  const lighter = Math.max(l1, l2);
  const darker = Math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());

test("R1-17, R1-18, R1-13, R1-28: opaque floating FormatInspector, padding-box rounded surfaces, toast top placement, word-break, and >=4.5:1 CTA contrast", {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium test",
}, async t => {
  const themesCss = readFileSync(join(root, "contracts/themes.generated.css"), "utf8");
  const tokensCss = readFileSync(join(root, "src/styles/tokens.css"), "utf8");
  const commonCss = readFileSync(join(root, "src/components/common/common.css"), "utf8");
  const actionMenuCss = readFileSync(join(root, "src/components/common/ActionMenu.css"), "utf8");
  const libraryCss = readFileSync(join(root, "src/components/library/library.css"), "utf8");
  const libraryDialogCss = readFileSync(join(root, "src/components/library/LibraryDialogChrome.css"), "utf8");
  const readerPaneCss = readFileSync(join(root, "src/components/reader/ReaderPane.css"), "utf8");
  const reviewCss = readFileSync(join(root, "src/components/review/review.css"), "utf8");
  const inspectorCss = readFileSync(join(root, "src/components/mindmap/Inspector.css"), "utf8");
  const surfaceCss = readFileSync(join(root, "src/components/mindmap/GraphSurface.css"), "utf8");
  const studyWorkspaceCss = readFileSync(join(root, "src/components/study/StudyWorkspace.css"), "utf8");
  const studyCardRichCss = readFileSync(join(root, "src/components/study/StudyCardRich.css"), "utf8");
  const popupCss = readFileSync(join(root, "src/components/study/StudyPopup.css"), "utf8");
  const panelsCss = readFileSync(join(root, "src/components/study/StudyPopoverPanels.css"), "utf8");
  const tocCss = readFileSync(join(root, "src/components/study/tocToMindMap.css"), "utf8");

  assert.doesNotMatch(inspectorCss, /\.mi-panel\[data-placement=floating\]\s*\{[^}]*backdrop-filter/s);
  assert.doesNotMatch(surfaceCss, /\.gs-marker-legend\s*\{[^}]*backdrop-filter/s);

  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1200, height: 760 } });

  await page.setContent(`<!doctype html>
    <html data-theme="lightWhite">
      <head>
        <style>
          ${themesCss}
          ${tokensCss}
          ${commonCss}
          ${actionMenuCss}
          ${libraryCss}
          ${libraryDialogCss}
          ${readerPaneCss}
          ${reviewCss}
          ${inspectorCss}
          ${surfaceCss}
          ${studyWorkspaceCss}
          ${studyCardRichCss}
          ${popupCss}
          ${panelsCss}
          ${tocCss}
        </style>
      </head>
      <body>
        <aside class="mi-panel" data-placement="floating"></aside>
        <div class="study-popup sp-popover"></div>
        <div class="study-popup sp-popover sp-split-popup"></div>
        <div class="sp-link-options"></div>
        <dialog class="ax-dialog" open></dialog>
        <div class="al-library">
          <div class="al-card"></div>
          <div class="al-batch"><span>1 selected</span></div>
          <dialog class="al-native-dialog al-dialog" open>
            <footer><button type="button" class="al-danger-btn">Delete</button></footer>
          </dialog>
        </div>
        <div class="ar-reader-sheet"></div>
        <div class="ar-reader-pop"></div>
        <div class="ax-action-menu" role="menu"></div>
        <span class="ax-menu-arrow"></span>
        <div class="rv-panel"></div>
        <div class="rv-browser-paper">
          <code>cloze</code>
          <div>
            <div class="ax-rich-md"><p>Inline <code>code</code></p></div>
          </div>
        </div>
        <div class="gs-marker-legend"></div>
        <div class="gs-menu"></div>
        <div class="gs-minimap"></div>
        <div class="gs-detail"></div>
        <div class="gs-filter"></div>
        <div class="mi-color-pop"></div>
        <div class="study-rich-card" style="width:280px">
          <div class="study-card-paper">
            <div class="ax-rich-md">
              <ul>
                <li class="ax-md-task"><input type="checkbox" /><span class="ax-md-task-body">Task item</span></li>
              </ul>
            </div>
          </div>
        </div>
        <div class="study-card-popover"></div>
        <span class="study-card-popover-arrow" data-edge="top"></span>
        <textarea class="gs-editor"></textarea>
        <div class="aexus-toast">Saved</div>
        <div class="study-shell">
          <div class="study-immersive-pill"></div>
          <div class="toc-map-dialog">
            <div class="toc-map-state toc-map-state-error">Load failed</div>
            <div class="toc-map-target-toggle">
              <button type="button" class="active" aria-pressed="true">Active</button>
              <button type="button" aria-pressed="false">Inactive</button>
            </div>
            <div class="toc-map-error" role="alert">Import failed</div>
            <button type="button" class="toc-map-primary-btn">Generate</button>
          </div>
        </div>
      </body>
    </html>`);

  const readAll = () => page.evaluate(() => {
    const inspect = sel => {
      const el = document.querySelector(sel);
      const cs = getComputedStyle(el);
      const rect = el.getBoundingClientRect();
      return {
        bg: cs.backgroundColor,
        color: cs.color,
        clip: cs.backgroundClip,
        borderWidth: cs.borderTopWidth,
        borderLeftWidth: cs.borderLeftWidth,
        wordBreak: cs.wordBreak,
        overflowWrap: cs.overflowWrap,
        top: rect.top,
        bottom: rect.bottom,
        width: rect.width,
        paddingTop: cs.paddingTop,
        whiteSpace: cs.whiteSpace,
        backdrop: cs.backdropFilter || cs.webkitBackdropFilter || "none",
      };
    };
    return {
      inspector: inspect(".mi-panel"),
      popup: inspect(".study-popup.sp-popover"),
      split: inspect(".study-popup.sp-split-popup"),
      linkOpts: inspect(".sp-link-options"),
      axDialog: inspect(".ax-dialog"),
      alCard: inspect(".al-card"),
      alBatch: inspect(".al-batch"),
      alDialog: inspect(".al-native-dialog.al-dialog"),
      alDangerBtn: inspect(".al-dialog footer button.al-danger-btn"),
      readerSheet: inspect(".ar-reader-sheet"),
      readerPop: inspect(".ar-reader-pop"),
      actionMenu: inspect(".ax-action-menu"),
      actionMenuArrow: inspect(".ax-menu-arrow"),
      rvPanel: inspect(".rv-panel"),
      rvBrowserPaper: inspect(".rv-browser-paper"),
      rvBrowserMd: inspect(".rv-browser-paper .ax-rich-md"),
      rvBrowserMdCode: inspect(".rv-browser-paper .ax-rich-md code"),
      rvBrowserClozeCode: inspect(".rv-browser-paper > code"),
      markerLegend: inspect(".gs-marker-legend"),
      gsMenu: inspect(".gs-menu"),
      gsMinimap: inspect(".gs-minimap"),
      gsDetail: inspect(".gs-detail"),
      gsFilter: inspect(".gs-filter"),
      miColorPop: inspect(".mi-color-pop"),
      studyRichCard: inspect(".study-rich-card"),
      studyCardPopover: inspect(".study-card-popover"),
      studyCardPopoverArrow: inspect(".study-card-popover-arrow"),
      studyImmersivePill: inspect(".study-immersive-pill"),
      taskCheckbox: inspect('.study-card-paper .ax-rich-md li.ax-md-task > input[type="checkbox"]'),
      editor: inspect(".gs-editor"),
      toast: inspect(".aexus-toast"),
      tocDialog: inspect(".study-shell .toc-map-dialog"),
      tocError: inspect(".study-shell .toc-map-dialog .toc-map-error"),
      tocStateError: inspect(".study-shell .toc-map-dialog .toc-map-state-error"),
      tocPrimary: inspect(".study-shell .toc-map-dialog .toc-map-primary-btn"),
      tocToggleActive: inspect(".toc-map-target-toggle button.active"),
      tocToggleInactive: inspect('.toc-map-target-toggle button[aria-pressed="false"]'),
    };
  });

  const light = await readAll();
  assert.match(light.inspector.bg, /^rgb\(/, `floating inspector must be opaque, got ${light.inspector.bg}`);
  assert.equal(light.inspector.backdrop, "none");
  assert.equal(light.inspector.clip, "padding-box");

  for (const [name, surface] of [["popup", light.popup], ["split", light.split], ["linkOpts", light.linkOpts]]) {
    assert.equal(surface.clip, "padding-box", `${name} must use background-clip: padding-box`);
    assert.equal(surface.borderWidth, "1px", `${name} must use 1px border instead of 0.5px`);
  }
  for (const [name, surface] of [["axDialog", light.axDialog], ["alCard", light.alCard], ["alDialog", light.alDialog], ["readerSheet", light.readerSheet]]) {
    assert.equal(surface.clip, "padding-box", `${name} must use background-clip: padding-box`);
  }

  for (const [name, surface] of [
    ["actionMenu", light.actionMenu],
    ["rvPanel", light.rvPanel],
    ["rvBrowserPaper", light.rvBrowserPaper],
    ["markerLegend", light.markerLegend],
    ["readerPop", light.readerPop],
    ["studyRichCard", light.studyRichCard],
    ["studyCardPopover", light.studyCardPopover],
    ["gsMenu", light.gsMenu],
    ["gsMinimap", light.gsMinimap],
    ["gsDetail", light.gsDetail],
    ["gsFilter", light.gsFilter],
    ["miColorPop", light.miColorPop],
    ["studyImmersivePill", light.studyImmersivePill],
    ["alBatch", light.alBatch],
  ]) {
    assert.match(surface.bg, /^rgb\(/, `${name} must have opaque rgb(...) background, got ${surface.bg}`);
    assert.equal(surface.clip, "padding-box", `${name} must use background-clip: padding-box`);
    assert.equal(surface.borderWidth, "1px", `${name} must use 1px border`);
    assert.equal(surface.backdrop, "none", `${name} must not use backdrop-filter`);
  }
  assert.equal(light.actionMenuArrow.borderWidth, "1px", ".ax-menu-arrow must use 1px top border");
  assert.equal(light.actionMenuArrow.borderLeftWidth, "1px", ".ax-menu-arrow must use 1px left border");
  assert.equal(light.studyCardPopoverArrow.borderWidth, "1px", ".study-card-popover-arrow must use 1px border");
  assert.ok(light.taskCheckbox.width > 0 && light.taskCheckbox.width < 32, `GFM task checkbox must not stretch to 100% width, got ${light.taskCheckbox.width}px`);
  assert.equal(light.rvBrowserMd.whiteSpace, "normal", ".rv-browser-paper .ax-rich-md must keep white-space: normal");
  assert.equal(light.rvBrowserMdCode.paddingTop, "1px", ".rv-browser-paper .ax-rich-md code must not inherit 8px padding");
  assert.equal(light.rvBrowserClozeCode.paddingTop, "8px", ".rv-browser-paper > code must retain 8px padding");

  assert.equal(light.editor.wordBreak, "normal");
  assert.equal(light.editor.overflowWrap, "break-word");
  assert.ok(light.toast.top <= 64 && light.toast.bottom < 200, "toast must sit at top below toolbar, not overlapping bottom HUD");
  assert.notEqual(light.tocToggleActive.bg, light.tocToggleInactive.bg, "active toggle must be visually distinct");

  for (const theme of ["lightWhite", "warmParchment", "eyeCareGreen", "softGray", "darkBlack"]) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t; }, theme);
    const snap = await readAll();
    const ratio = contrastRatio(snap.tocPrimary.color, snap.tocPrimary.bg);
    assert.ok(
      ratio >= 4.5,
      `${theme} .study-shell .toc-map-primary-btn contrast must be >= 4.5:1 (got ${ratio.toFixed(2)}:1, fg=${snap.tocPrimary.color}, bg=${snap.tocPrimary.bg})`,
    );
    const dangerRatio = contrastRatio(snap.alDangerBtn.color, snap.alDangerBtn.bg);
    assert.ok(
      dangerRatio >= 4.5,
      `${theme} .al-dialog footer button.al-danger-btn contrast must be >= 4.5:1 (got ${dangerRatio.toFixed(2)}:1, fg=${snap.alDangerBtn.color}, bg=${snap.alDangerBtn.bg})`,
    );
    const tocErrorSurface = compositeOver(snap.tocError.bg, snap.tocDialog.bg);
    const tocErrorRatio = contrastRatio(snap.tocError.color, tocErrorSurface);
    assert.ok(
      tocErrorRatio >= 4.5,
      `${theme} .toc-map-error contrast must be >= 4.5:1 (got ${tocErrorRatio.toFixed(2)}:1, fg=${snap.tocError.color}, bg=${tocErrorSurface})`,
    );
    const tocStateErrorSurface = compositeOver(snap.tocStateError.bg, snap.tocDialog.bg);
    const tocStateErrorRatio = contrastRatio(snap.tocStateError.color, tocStateErrorSurface);
    assert.ok(
      tocStateErrorRatio >= 4.5,
      `${theme} .toc-map-state-error contrast must be >= 4.5:1 (got ${tocStateErrorRatio.toFixed(2)}:1, fg=${snap.tocStateError.color}, bg=${tocStateErrorSurface})`,
    );
  }
});
