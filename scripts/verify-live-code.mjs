import assert from "node:assert/strict";
import { setTimeout as delay } from "node:timers/promises";
import { pathToFileURL } from "node:url";
import { chromium } from "playwright-core";

async function eventually(check, message) {
  const deadline = Date.now() + 15000;
  do {
    if (await check()) return;
    await delay(100);
  } while (Date.now() < deadline);
  throw new Error(message);
}

// Select a literal in one rendered source paragraph. This uses actual DOM text
// offsets independently of the editor's own source-offset conversion.
async function selectLiteral(editor, literal, caretAtEnd = false) {
  return editor.evaluate((element, {literal, caretAtEnd}) => {
    const line = [...element.querySelectorAll(".lc-line")]
      .find(node => node.textContent.trimStart().startsWith("# ") && node.textContent.includes(literal));
    if (!line) throw new Error("Markdown root heading is missing");
    const start = line.textContent.indexOf(literal), end = start + literal.length;
    const walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT);
    const nodes = [];
    while (walker.nextNode()) nodes.push(walker.currentNode);
    function point(offset) {
      for (const node of nodes) {
        if (offset <= node.length) return [node, offset];
        offset -= node.length;
      }
      throw new Error("Selection lies outside the visible source");
    }
    const [first, from] = point(start), [last, to] = point(end);
    const selection = element.ownerDocument.getSelection();
    selection.setBaseAndExtent(last, to, caretAtEnd ? last : first, caretAtEnd ? to : from);
    return selection.toString();
  }, {literal, caretAtEnd});
}

export async function verifyLiveCode(page, readWorkbook) {
  const editor = page.locator('.lc-pane [data-livecode-editor="true"][role="textbox"][contenteditable="true"]');
  const mode = page.getByRole("combobox", {name: /^(脑图模式|Map mode)$/});
  await page.locator('.mm-mode .ax-select-trigger:visible,.mm-mode-segments [data-map-mode-select="code"]:visible').waitFor({state:"visible"});
  if (await mode.isVisible()) {
    await mode.click();
    await page.getByRole("option", {name: /^(代码|Code)$/}).click();
  } else {
    await page.locator('.mm-mode-segments [data-map-mode-select="code"]').click();
  }
  await editor.waitFor({state: "visible"});
  assert.equal(await editor.count(), 1);
  const before = await readWorkbook();
  const root = before.workbook.sheets[0].root;
  const title = root.title + "（汉字𠮷）";
  const heading = editor.locator(".lc-line").filter({hasText: root.title});
  await heading.first().waitFor();
  const readSource = () => editor.evaluate(el => {
    const paragraphs = Array.from(el.children);
    if (!paragraphs.length || !paragraphs.every(node => node.classList.contains("lc-line"))) {
      throw new Error("Editor did not contain rendered source paragraphs");
    }
    return paragraphs.map(node => node.textContent).join("\n");
  });
  const original = await readSource();
  const headingOffset = original.indexOf("# " + root.title);
  assert.ok(headingOffset >= 0, "Rendered Markdown did not contain its database root heading");
  const revised = original.slice(0, headingOffset + 2) + title + original.slice(headingOffset + 2 + root.title.length);
  const currentRoot = async () => (await readWorkbook()).workbook.sheets[0].root;
  await editor.focus();
  assert.equal(await selectLiteral(editor, root.title), root.title);
  await editor.evaluate(element => {
    window.editorCompositionEvidence = [];
    for (const name of ["compositionstart", "compositionupdate", "compositionend", "beforeinput", "input"]) {
      element.ownerDocument.addEventListener(name, event => {
        if (event.composedPath().includes(element)) window.editorCompositionEvidence.push([name, event.isTrusted, event.data, event.inputType]);
      }, true);
    }
  });
  const session = await page.context().newCDPSession(page);
  try {
    for (const preedit of ["han", "汉字"]) {
      await session.send("Input.imeSetComposition", {text: preedit, selectionStart: preedit.length, selectionEnd: preedit.length});
    }
    await eventually(async () => (await editor.getAttribute("data-composing")) === "true", "Preedit was not active");
    await delay(350);
    const pending = await readWorkbook();
    assert.equal(pending.revision, before.revision, "Uncommitted IME composition changed SQLite");
    assert.equal(pending.workbook.sheets[0].root.title, root.title);
    await session.send("Input.insertText", {text: title});
    await eventually(async () => {
      const state = await readWorkbook(), changed = state.workbook.sheets[0].root;
      return state.revision > before.revision && changed.id === root.id && changed.title === title;
    }, "IME commit failed to persist the original root identity and new title");
    assert.equal(await readSource(), revised, "Committing a title changed the surrounding source");
    const events = await page.evaluate(() => window.editorCompositionEvidence);
    for (const name of ["compositionstart", "compositionupdate", "input"]) {
      assert.ok(events.some(([type, trusted]) => type === name && trusted), JSON.stringify(events));
    }
    // Blink's CDP insertText can report compositionend as untrusted even on a
    // plain contenteditable. The actual input must still be a trusted event.
    assert.ok(events.some(([type, , data]) => type === "compositionend" && data === title), JSON.stringify(events));
    assert.ok(events.some(([type, trusted, data]) => type === "input" && trusted && data === title), JSON.stringify(events));
    assert.equal(await editor.getAttribute("data-composing"), "false");
    const sheet = (await readWorkbook()).workbook.sheets[0];
    const serialize = format => page.evaluate(({sheet, format}) =>
      window.__TAURI_INTERNALS__.invoke("serialize_mindmap_code", {sheet, format}), {sheet, format});
    const canonical = await serialize("markdown");
    const mermaid = await serialize("mermaid");
    await selectLiteral(editor, "𠮷", true);
    await editor.press("Shift+ArrowLeft");
    assert.equal(await page.evaluate(() => getSelection().toString()), "𠮷");
    const mod = await page.evaluate(() => /Mac/i.test(navigator.platform) ? "Meta" : "Control");
    await editor.press(mod + "+z");
    await eventually(async () => (await currentRoot()).title === root.title && (await readSource()) === original, "Source undo failed");
    await editor.press(mod + "+Shift+z");
    await eventually(async () => (await currentRoot()).title === title && (await readSource()) === canonical, "Source redo failed");
    await page.getByRole("group", {name: /^(代码语言|Code language)$/}).getByTitle("Mermaid",{exact:true}).click();
    await eventually(async () => (await readSource()) === mermaid && mermaid.includes(title), "Mermaid lost the edited root");
    await page.getByRole("group", {name: /^(代码语言|Code language)$/}).getByTitle("Markdown",{exact:true}).click();
    await eventually(async () => (await readSource()) === canonical, "Markdown did not round-trip");
    const spanBox = await editor.evaluate(el => {
      const heading = [...el.querySelectorAll(".lc-line")].find(line => line.textContent.trimStart().startsWith("# "));
      const walker = document.createTreeWalker(heading, NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const node = walker.currentNode;
        const i = node.data.indexOf("汉字");
        if (i < 0) continue;
        const range = document.createRange();
        range.setStart(node,i);range.setEnd(node,i+2);
        const box = range.getBoundingClientRect();
        return {x:box.x,y:box.y,width:box.width,height:box.height};
      }
      throw new Error("Cannot locate visible Chinese root text for pointer selection");
    });
    const y = spanBox.y + spanBox.height / 2;
    await page.mouse.move(spanBox.x + spanBox.width - 1,y);
    await page.mouse.down();
    await page.mouse.move(spanBox.x + 1,y,{steps:10});
    await page.mouse.up();
    assert.equal(await page.evaluate(() => getSelection().toString()), "汉字", "Pointer did not hit the visible editable glyphs");
    const paste = (format, text) => editor.evaluate((el, {format, text}) => {
      const transfer = new DataTransfer();
      if (format === "image/png") transfer.items.add(new File([new Uint8Array([137,80,78,71])],"clipboard.png",{type:format}));
      else transfer.setData(format,text);
      el.dispatchEvent(new ClipboardEvent("paste",{bubbles:true,cancelable:true,clipboardData:transfer}));
    },{format, text});
    await paste("image/png","");
    assert.equal(await readSource(),canonical,"An image-only paste deleted selected code");
    assert.equal(await page.evaluate(() => getSelection().toString()),"汉字","A nontext paste lost the range");
    await paste("text/plain","中文");
    const pastedTitle = title.replace("汉字","中文");
    await eventually(async () => (await currentRoot()).title === pastedTitle, "Plain-text paste did not reach SQLite");
    await editor.press(mod + "+z");
    await eventually(async () => (await currentRoot()).title === title && (await readSource()) === canonical,"Paste undo did not restore the original source");
    const canvas = page.locator("canvas.gs-canvas");
    await canvas.focus();
    await canvas.press("F2");
    const inline = page.getByRole("textbox", {name: /^(主题名称|Topic title)$/});
    assert.equal(await inline.inputValue(), title);
    const canvasTitle = title + "·画布";
    await inline.fill(canvasTitle);
    await inline.press("Enter");
    await eventually(async () => {
      const node = await currentRoot();
      return node.id === root.id && node.title === canvasTitle && (await readSource()).includes(canvasTitle);
    }, "Canvas edit did not reach both the source editor and the persisted root");
    console.log("PASS real editor IME, pointer and Unicode selection, clipboard, undo, redo, MD/Mermaid and canvas writeback", root.id);
    return {rootID: root.id, title: canvasTitle};
  } finally {
    await session.detach();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [endpoint, database, studyID] = process.argv.slice(2);
  assert.ok(endpoint && database && studyID, "Expected WebView2 endpoint, SQLite file and study ID");
  const { DatabaseSync } = await import("node:sqlite");
  const db = new DatabaseSync(database, {readOnly: true});
  const query = db.prepare("SELECT revision, payload_json FROM study_mind_maps WHERE study_set_id = ?");
  const browser = await chromium.connectOverCDP(endpoint, {timeout: 15000});
  try {
    const pages = browser.contexts().flatMap(context => context.pages());
    const page = pages.find(candidate => /^https?:\/\/tauri\.localhost(?:[:/]|$)/.test(candidate.url()));
    assert.ok(page, "Installed Tauri WebView2 page missing");
    await verifyLiveCode(page, () => {
      const row = query.get(studyID);
      assert.ok(row, "Selected study workbook was not materialized");
      return {revision: row.revision, workbook: JSON.parse(row.payload_json)};
    });
  } finally {
    await browser.close();
    db.close();
  }
}
