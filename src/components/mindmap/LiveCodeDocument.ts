export { liveCodeInputSelector } from "./LiveCodeInputSelector";

export interface CodeSelection { anchor: number; focus: number }
export interface CodePoint { node: Node; offset: number }
export interface CodeDocumentIndex {
  text: string;
  offsetOf(node: Node, offset: number): number | null;
  pointAt(offset: number): CodePoint;
}

interface TextSpan {
  node: Text;
  start: number;
  end: number;
  droppedLF: number[];
}

const blocks = new Set(["DIV", "P", "LI", "PRE", "BLOCKQUOTE", "H1", "H2", "H3", "H4", "H5", "H6"]);
const lf = (value: string) => value.replace(/\r\n?/g, "\n");

function limit(value: number, length: number) {
  return Number.isFinite(value) ? Math.max(0, Math.min(length, Math.trunc(value))) : 0;
}

// Number of deleted UTF-16 units before a DOM offset, or at/before the
// corresponding normalized offset. A CRLF pair represents one source LF.
function droppedBefore(drops: number[], offset: number, normalized: boolean) {
  let lo = 0, hi = drops.length;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (normalized ? drops[mid] - mid <= offset : drops[mid] < offset) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

function buildDocument(editor: HTMLElement, positions: boolean): CodeDocumentIndex {
  const textParts: string[] = [];
  const textSpans: TextSpan[] = [];
  const spansByNode = new WeakMap<Node, TextSpan>();
  const childOffsets = new WeakMap<Node, number[]>();
  const boundaryPoints = new Map<number, CodePoint>();
  const significant = new WeakMap<Node, boolean>();
  let length = 0, lastChar = "";

  function append(value: string) {
    if (!value) return;
    textParts.push(value);
    length += value.length;
    lastChar = value[value.length - 1];
  }

  function isBlock(node: Node) {
    return node.nodeType === 1 && (blocks.has((node as Element).tagName) || (node as Element).classList.contains("lc-line"));
  }

  // An empty block is a real empty line, whereas an empty highlighting span,
  // a comment, or explicitly excluded UI decoration occupies no source space.
  function hasSource(node: Node): boolean {
    if (node.nodeType === 3) return (node as Text).length > 0;
    if (node.nodeType !== 1) return false;
    const cached = significant.get(node);
    if (cached !== undefined) return cached;
    const el = node as Element;
    const included = !el.hasAttribute("data-livecode-ignore") && !["SCRIPT", "STYLE"].includes(el.tagName);
    let result = included && (el.tagName === "BR" || isBlock(el));
    if (included && !result) {
      for (let child = node.firstChild; child; child = child.nextSibling) {
        if (hasSource(child)) { result = true; break; }
      }
    }
    significant.set(node, result);
    return result;
  }

  // Browsers put a filler BR at the end of an otherwise empty line, including
  // after a real BR from Shift+Enter. A BR between inline runs is a real LF.
  function endsInlineRun(br: Node) {
    let node: Node = br;
    while (node !== editor) {
      for (let next = node.nextSibling; next; next = next.nextSibling) {
        if (hasSource(next)) return isBlock(next);
      }
      const parent = node.parentNode;
      if (!parent || parent === editor || isBlock(parent)) break;
      node = parent;
    }
    return true;
  }

  function visitText(node: Text) {
    const raw = node.data, start = length;
    append(raw.includes("\r") ? lf(raw) : raw);
    if (!positions) return;
    const droppedLF: number[] = [];
    let at = raw.indexOf("\r\n");
    while (at >= 0) { droppedLF.push(at + 1); at = raw.indexOf("\r\n", at + 2); }
    const span: TextSpan = {node, start, end:length, droppedLF};
    spansByNode.set(node, span);
    if (length > start) textSpans.push(span);
  }

  function visitContainer(container: Element, inheritedStart: number) {
    const children = container.childNodes;
    const offsets = positions ? new Array<number>(children.length + 1) : null;
    let previousBlock: boolean | undefined;
    let lineStart = inheritedStart;
    for (let i = 0; i < children.length; i++) {
      const child = children[i], source = hasSource(child), block = source && isBlock(child);
      if (source && previousBlock !== undefined && (block || previousBlock)) {
        append("\n");
        lineStart = length;
      }
      if (offsets) offsets[i] = length;
      if (child.nodeType === 3) {
        visitText(child as Text);
      } else if (source && child.nodeType === 1) {
        const el = child as Element;
        if (el.tagName === "BR") {
          if (positions) childOffsets.set(el, [length]);
          if (!(endsInlineRun(el) && (length === lineStart || lastChar === "\n"))) append("\n");
        } else {
          visitContainer(el, block ? length : lineStart);
        }
      } else if (positions && child.nodeType === 1 && !(child as Element).hasAttribute("data-livecode-ignore")) {
        // WebKit may keep a caret inside an empty inline element after deletion.
        const el = child as Element;
        if (el.tagName !== "SCRIPT" && el.tagName !== "STYLE") visitContainer(el, lineStart);
      }
      if (source) previousBlock = block;
    }
    if (offsets) {
      offsets[children.length] = length;
      childOffsets.set(container, offsets);
      // Inner row boundaries are better native caret destinations than placing
      // the selection between block elements at the outer editor level.
      for (let i = 0; i < offsets.length; i++) {
        if (!boundaryPoints.has(offsets[i])) boundaryPoints.set(offsets[i], {node:container, offset:i});
      }
    }
  }

  visitContainer(editor, 0);
  return {
    text: textParts.join(""),
    offsetOf(node, offset) {
      const span = spansByNode.get(node);
      if (span) {
        const rawOffset = limit(offset, span.node.length);
        return span.start + rawOffset - droppedBefore(span.droppedLF, rawOffset, false);
      }
      const slots = childOffsets.get(node);
      return slots ? slots[limit(offset, slots.length - 1)] : null;
    },
    pointAt(offset) {
      const target = limit(offset, length);
      let lo = 0, hi = textSpans.length;
      while (lo < hi) {
        const mid = (lo + hi) >>> 1;
        if (textSpans[mid].start <= target) lo = mid + 1; else hi = mid;
      }
      const span = textSpans[lo - 1];
      if (span && target <= span.end) {
        const relative = target - span.start;
        return {node:span.node, offset:relative + droppedBefore(span.droppedLF, relative, true)};
      }
      return boundaryPoints.get(target) ?? {node:editor, offset:0};
    },
  };
}

/** A synchronous snapshot. Rebuild after DOM edits or a composition update. */
export function indexCodeDocument(editor: HTMLElement): CodeDocumentIndex { return buildDocument(editor, true); }

export function readLiveCodeText(editor: HTMLElement): string {
  if (editor.tagName === "TEXTAREA") return (editor as HTMLTextAreaElement).value;
  return buildDocument(editor, false).text;
}

export function readCodeSelection(editor: HTMLElement, index?: CodeDocumentIndex): CodeSelection | null {
  const selection = editor.ownerDocument.getSelection();
  if (!selection?.anchorNode || !selection.focusNode || !editor.contains(selection.anchorNode) || !editor.contains(selection.focusNode)) return null;
  const document = index ?? indexCodeDocument(editor);
  const anchor = document.offsetOf(selection.anchorNode, selection.anchorOffset);
  const focus = document.offsetOf(selection.focusNode, selection.focusOffset);
  return anchor === null || focus === null ? null : {anchor, focus};
}

export function restoreCodeSelection(editor: HTMLElement, value: CodeSelection, index?: CodeDocumentIndex): void {
  const selection = editor.ownerDocument.getSelection();
  if (!selection) return;
  const document = index ?? indexCodeDocument(editor);
  const anchor = document.pointAt(value.anchor), focus = document.pointAt(value.focus);
  selection.setBaseAndExtent(anchor.node, anchor.offset, focus.node, focus.offset);
}

// renderCodeDocument emits one direct .lc-line per LF, with nested text
// runs and a filler BR on empty rows. Only visit the restored endpoints.
// Keep the general index for browser-edited DOM (arbitrary blocks / BRs).
export function restoreRenderedSelection(editor: HTMLElement, source: string, value: CodeSelection): void {
  const doc = editor.ownerDocument, selection = doc.getSelection();
  if (!selection || doc.activeElement !== editor) return;
  function locate(raw: number): CodePoint | null {
    const offset = limit(raw, source.length);
    let row = 0, start = 0;
    for (let end = source.indexOf("\n"); end >= 0 && end < offset; end = source.indexOf("\n", start)) {
      start = end + 1;
      row++;
    }
    const line = editor.children.item(row);
    if (!line?.classList.contains("lc-line")) return null;
    let remaining = offset - start;
    const walker = doc.createTreeWalker(line, NodeFilter.SHOW_TEXT);
    let last: Text | null = null;
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      last = node as Text;
      if (remaining < last.length) return {node, offset: remaining};
      remaining -= last.length;
    }
    if (remaining) return null;
    return last ? {node: last, offset: last.length} : {node: line, offset: 0};
  }
  const a = locate(value.anchor), b = value.focus === value.anchor ? a : locate(value.focus);
  if (a && b) selection.setBaseAndExtent(a.node, a.offset, b.node, b.offset);
  else restoreCodeSelection(editor, value);
}

export function replaceCodeSelection(text: string, selection: CodeSelection, insert: string): {text:string;selection:CodeSelection} {
  const a = limit(selection.anchor, text.length), b = limit(selection.focus, text.length);
  const start = Math.min(a, b), end = Math.max(a, b), replacement = lf(insert);
  const caret = start + replacement.length;
  return {text:text.slice(0, start) + replacement + text.slice(end), selection:{anchor:caret, focus:caret}};
}
