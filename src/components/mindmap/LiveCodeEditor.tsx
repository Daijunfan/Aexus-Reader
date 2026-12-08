import { useLayoutEffect, useRef } from "react";
import type { ClipboardEvent, DragEvent, KeyboardEvent } from "react";
import { useText } from "../../store/i18n";
import {
  indexCodeDocument, readCodeSelection, readCodeText, replaceCodeSelection, restoreCodeSelection,
} from "./LiveCodeDocument";
import type { CodeSelection } from "./LiveCodeDocument";
import { measureOpticalAdvances, renderCodeDocument } from "./LiveCodeTypography";
import type { CodeLanguage } from "./LiveCodeTypography";

export type { CodeLanguage } from "./LiveCodeTypography";
interface Props {
  value: string;
  language: CodeLanguage;
  disabled: boolean;
  onEdit(value: string): void;
  onComposition(active: boolean): void;
  onCommit(): void;
  onHistory?(redo: boolean): void;
}
const normalized = (value: string) => value.replace(/\r\n?/g,"\n");
interface Edit {
  from: number; removed: string; inserted: string;
  before: CodeSelection; after: CodeSelection;
}
function difference(before: string, after: string, selection: CodeSelection, next: CodeSelection): Edit {
  let from = 0;
  while (from < before.length && from < after.length && before[from] === after[from]) from++;
  let a = before.length, b = after.length;
  while (a > from && b > from && before[a-1] === after[b-1]) { a--;b--; }
  return {from,removed:before.slice(from,a),inserted:after.slice(from,b),before:selection,after:next};
}
function rangeAtPoint(doc: Document, x: number, y: number): {node:Node;offset:number}|null {
  const hit = doc as Document & {
    caretPositionFromPoint?(x:number,y:number):{offsetNode:Node;offset:number}|null;
    caretRangeFromPoint?(x:number,y:number):Range|null;
  };
  const point = hit.caretPositionFromPoint?.(x,y);
  if (point) return {node:point.offsetNode,offset:point.offset};
  const range = hit.caretRangeFromPoint?.(x,y);
  return range ? {node:range.startContainer,offset:range.startOffset} : null;
}
const activeLines = new WeakMap<HTMLElement,HTMLElement>();
function activeLine(editor: HTMLElement) {
  const focus = editor.ownerDocument.getSelection()?.focusNode;
  const element = focus?.nodeType === Node.ELEMENT_NODE ? focus as Element : focus?.parentElement;
  const line = element?.closest<HTMLElement>(".lc-line");
  const current = activeLines.get(editor);
  const next = line?.parentElement === editor ? line : current?.parentElement === editor ? current : editor.firstElementChild as HTMLElement|null;
  if (!next || next === current) return;
  current?.classList.remove("lc-current");
  next.classList.add("lc-current");
  activeLines.set(editor,next);
}
function revealCaret(editor: HTMLElement, viewport: HTMLElement) {
  if (editor.ownerDocument.activeElement !== editor) return;
  const selection = editor.ownerDocument.getSelection();
  if (!selection?.focusNode || !editor.contains(selection.focusNode)) return;
  const range = editor.ownerDocument.createRange();
  range.setStart(selection.focusNode,selection.focusOffset);
  range.collapse(true);
  const box = range.getBoundingClientRect(), visible = viewport.getBoundingClientRect();
  if (!box.height) return;
  if (box.top < visible.top) viewport.scrollTop += box.top-visible.top;
  else if (box.bottom > visible.bottom) viewport.scrollTop += box.bottom-visible.bottom;
}

export function LiveCodeEditor(props: Props) {
  const t = useText();
  const editor = useRef<HTMLDivElement>(null);
  const viewport = useRef<HTMLDivElement>(null);
  const metricProbe = useRef<HTMLDivElement|null>(null);
  const current = useRef(props);
  current.current = props;
  const composed = useRef(false);
  const finishing = useRef(false);
  const settleTimer = useRef<number|undefined>(undefined);
  const latest = useRef(normalized(props.value));
  const previousSelection = useRef<CodeSelection>({anchor:0,focus:0});
  const compositionBase = useRef<{text:string;selection:CodeSelection}|null>(null);
  const history = useRef<{undo:Edit[];redo:Edit[]}>({undo:[],redo:[]});
  const internalDrag = useRef<{text:string;selection:CodeSelection}|null>(null);
  const painted = useRef<{text:string;language:CodeLanguage}|null>(null);

  function paint(text: string, selection: CodeSelection|null, reveal = false) {
    const el = editor.current, view = viewport.current;
    if (!el || !view || composed.current) return;
    const count = renderCodeDocument(el,text,current.current.language);
    if (metricProbe.current) measureOpticalAdvances(el,metricProbe.current);
    view.style.setProperty("--lc-gutter",count >= 1000 ? "48px" : count >= 100 ? "42px" : "36px");
    painted.current = {text,language:current.current.language};
    if (selection) {
      restoreCodeSelection(el,selection);
      previousSelection.current = selection;
      if (reveal) revealCaret(el,view);
    }
    activeLine(el);
  }
  function remember(before: string, after: string, start: CodeSelection, end: CodeSelection) {
    if (current.current.onHistory || before === after) return;
    const undo = history.current.undo;
    undo.push(difference(before,after,start,end));
    if (undo.length > 128) undo.shift();
    history.current.redo.length = 0;
  }
  function publish(text: string) {
    if (text === latest.current) return;
    latest.current = text;
    current.current.onEdit(text);
  }
  function apply(text: string, selection: CodeSelection, keepHistory = true) {
    if (current.current.disabled || composed.current) return;
    if (keepHistory) remember(latest.current,text,previousSelection.current,selection);
    publish(text);
    paint(text,selection,true);
  }
  function fromDOM(isMarked: boolean) {
    const el = editor.current;
    if (!el || current.current.disabled) return;
    if (finishing.current && !isMarked) { finishComposition(); return; }
    if (composed.current) {
      // The platform owns its marked text nodes, which may span multiple runs.
      publish(readCodeText(el));
      return;
    }
    const index = indexCodeDocument(el);
    const selection = readCodeSelection(el,index);
    remember(latest.current,index.text,previousSelection.current,selection ?? previousSelection.current);
    publish(index.text);
    paint(index.text,selection);
  }
  function finishComposition() {
    const el = editor.current;
    if (!el || !finishing.current) return;
    finishing.current = false;
    window.clearTimeout(settleTimer.current);
    const index = indexCodeDocument(el), selection = readCodeSelection(el,index);
    const base = compositionBase.current;
    compositionBase.current = null;
    if (base) remember(base.text,index.text,base.selection,selection ?? base.selection);
    // Release the parent's parse lock only once the final native text is in hand.
    composed.current = false;
    current.current.onComposition(false);
    if (latest.current !== index.text) publish(index.text);
    else if (base && base.text !== index.text) current.current.onEdit(index.text);
    el.dataset.composing = "false";
    paint(index.text,selection);
  }
  function compositionStart() {
    const el = editor.current;
    if (!el || current.current.disabled) return;
    if (finishing.current) finishComposition();
    compositionBase.current = {text:latest.current,selection:readCodeSelection(el) ?? previousSelection.current};
    composed.current = true;
    el.dataset.composing = "true";
    current.current.onComposition(true);
  }
  function compositionEnd() {
    if (!composed.current) return;
    finishing.current = true;
    // WebKit and Chromium can send the final non-marked input on opposite
    // sides of compositionend. Keep the live node until that input, or the
    // end of the native editing turn if the final input already arrived.
    settleTimer.current = window.setTimeout(finishComposition,24);
  }
  function performHistory(redo: boolean) {
    if (composed.current || current.current.disabled) return;
    if (current.current.onHistory) { current.current.onHistory(redo); return; }
    const h = history.current, source = redo ? h.redo : h.undo, target = redo ? h.undo : h.redo;
    const last = source.pop();
    if (!last) return;
    const removed = redo ? last.removed : last.inserted;
    if (latest.current.slice(last.from,last.from+removed.length) !== removed) {
      h.undo.length = 0;h.redo.length = 0;
      return;
    }
    target.push(last);
    apply(latest.current.slice(0,last.from)+(redo ? last.inserted : last.removed)+latest.current.slice(last.from+removed.length),
      redo ? last.after : last.before,false);
  }
  function selected() {
    const el = editor.current;
    if (!el) return null;
    const index = indexCodeDocument(el), selection = readCodeSelection(el,index);
    if (!selection) return null;
    previousSelection.current = selection;
    return {text:index.text,selection};
  }
  function replaceSelection(insert: string) {
    const value = selected();
    if (!value) return;
    const next = replaceCodeSelection(value.text,value.selection,insert);
    apply(next.text,next.selection);
  }
  function indentOrBreak(tab: boolean, reverse = false) {
    const value = selected();
    if (!value) return;
    const {text,selection} = value;
    const start = Math.min(selection.anchor,selection.focus), end = Math.max(selection.anchor,selection.focus);
    const first = start === 0 ? 0 : text.lastIndexOf("\n",start-1)+1;
    const lineEnd = text.indexOf("\n",Math.max(start,end-1)), last = lineEnd < 0 ? text.length : lineEnd;
    if (tab) {
      const lines = text.slice(first,last).split("\n");
      const changed = lines.map(line => reverse ? line.replace(/^( {1,2}|\t)/,"") : "  "+line);
      const inserted = changed.join("\n"), oldLength = last-first;
      if (inserted === text.slice(first,last)) return;
      const a = Math.max(first,start+changed[0].length-lines[0].length);
      const b = end === start ? a : Math.max(a,end+inserted.length-oldLength);
      apply(text.slice(0,first)+inserted+text.slice(last),selection.anchor <= selection.focus ? {anchor:a,focus:b} : {anchor:b,focus:a});
      return;
    }
    const prefix = text.slice(first,start), indent = /^[\t ]*/.exec(prefix)![0];
    const bullet = current.current.language === "markdown" && /^([-*+] )(\[[ xX]\] )?/.exec(prefix.slice(indent.length));
    const empty = bullet && prefix === indent+bullet[0] && !text.slice(end,last).trim();
    const insert = empty ? indent : "\n"+indent+(bullet ? bullet[1]+(bullet[2] ? "[ ] " : "") : "");
    const from = empty ? first : start, caret = from + insert.length;
    apply(text.slice(0,from)+insert+text.slice(end),{anchor:caret,focus:caret});
  }
  function keydown(event: KeyboardEvent<HTMLDivElement>) {
    if (composed.current || event.nativeEvent.isComposing || event.keyCode === 229) return;
    if (event.key === "Escape") { event.stopPropagation();event.currentTarget.blur();return; }
    if (current.current.disabled) return;
    const key = event.key.toLowerCase();
    if ((event.metaKey || event.ctrlKey) && !event.altKey && (key === "z" || (event.ctrlKey && key === "y"))) {
      event.preventDefault();event.stopPropagation();performHistory(key === "y" || event.shiftKey);return;
    }
    if (event.ctrlKey || event.metaKey || event.altKey || (event.key !== "Enter" && event.key !== "Tab")) return;
    event.preventDefault();event.stopPropagation();
    indentOrBreak(event.key === "Tab",event.shiftKey);
  }
  function copy(event: ClipboardEvent<HTMLDivElement>, cut: boolean) {
    const value = selected();
    if (!value || value.selection.anchor === value.selection.focus || composed.current) return;
    const {anchor,focus} = value.selection;
    event.preventDefault();
    const source = value.text.slice(Math.min(anchor,focus),Math.max(anchor,focus));
    try {
      event.clipboardData.setData("text/plain",source);
      if (cut && !current.current.disabled && event.clipboardData.getData("text/plain") === source) replaceSelection("");
    } catch {
      // Sandboxed or read-only clipboards must never turn Cut into Delete.
    }
  }
  function drop(event: DragEvent<HTMLDivElement>) {
    event.preventDefault();
    if (current.current.disabled || composed.current || !event.dataTransfer.types.includes("text/plain")) return;
    const dropped = event.dataTransfer.getData("text/plain");
    if (!dropped.length) return;
    const el = event.currentTarget, position = rangeAtPoint(el.ownerDocument,event.clientX,event.clientY);
    const index = indexCodeDocument(el);
    const insertion = position && index.offsetOf(position.node,position.offset);
    if (insertion == null) return;
    let text = index.text, start = insertion;
    const drag = internalDrag.current;
    if (drag && drag.text === text && !event.altKey && !event.ctrlKey) {
      const from = Math.min(drag.selection.anchor,drag.selection.focus), to = Math.max(drag.selection.anchor,drag.selection.focus);
      if (start >= from && start <= to) return;
      text = text.slice(0,from)+text.slice(to);
      if (start > to) start -= to-from;
    }
    el.focus({preventScroll:true});
    const next = replaceCodeSelection(text,{anchor:start,focus:start},dropped);
    internalDrag.current = null;
    apply(next.text,next.selection);
  }

  const actions = useRef({indentOrBreak,performHistory,finishComposition});
  actions.current = {indentOrBreak,performHistory,finishComposition};
  useLayoutEffect(() => {
    const el = editor.current, view = viewport.current;
    if (!el || !view) return;
    const doc = el.ownerDocument, probe = doc.createElement("div");
    probe.className = "lc-metrics-probe";
    probe.setAttribute("aria-hidden","true");
    view.append(probe);
    metricProbe.current = probe;
    function metrics() {
      if (!el || !view || !probe.isConnected) return;
      probe.style.lineHeight = "21.75px";
      const top = doc.createElement("span"), bottom = doc.createElement("span");
      top.textContent="M";bottom.textContent="M";
      probe.replaceChildren(top,"\n",bottom);
      const pitch = () => bottom.getBoundingClientRect().top-top.getBoundingClientRect().top;
      const needsScale = Math.abs(pitch()-21.75) > .15;
      if (needsScale) {
        probe.style.lineHeight="22px";
        const step=pitch();
        if (step>0) { view.dataset.integralPitch="true";view.style.setProperty("--lc-pitch-scale",String(21.75/step)); }
      } else { delete view.dataset.integralPitch;view.style.removeProperty("--lc-pitch-scale"); }
      probe.replaceChildren();
    }
    const measureHeight = () => {
      const track = (view.offsetWidth-view.clientWidth)+"px";
      if (view.style.getPropertyValue("--lc-track-width") !== track) view.style.setProperty("--lc-track-width",track);
      const last = el.lastElementChild;
      if (!view.dataset.integralPitch || !last) return;
      // Use the actual last line, independent of the editable root's flex
      // minimum. Measuring the root's minimum here would feed the scroll
      // spacer's height back into its own ResizeObserver.
      const scale = Number(view.style.getPropertyValue("--lc-pitch-scale")) || 1;
      const bottomInset = parseFloat(getComputedStyle(el).paddingBottom) || 0;
      const used = Math.ceil((last.getBoundingClientRect().bottom-el.getBoundingClientRect().top+bottomInset*scale)*100)/100 + "px";
      if (view.style.getPropertyValue("--lc-paper-height") !== used) view.style.setProperty("--lc-paper-height",used);
    };
    const fontReady = (event: FontFaceSetLoadEvent) => {
      if (!Array.from(event.fontfaces ?? []).some(font => font.family.includes("Live Code"))) return;
      metrics();measureOpticalAdvances(el,probe,true);measureHeight();
    };
    const changeSelection = () => activeLine(el);
    const before = (event: InputEvent) => {
      if (!event.cancelable || composed.current || event.isComposing || current.current.disabled) return;
      if (event.inputType === "historyUndo" || event.inputType === "historyRedo") {
        event.preventDefault(); actions.current.performHistory(event.inputType === "historyRedo");
      } else if (event.inputType === "insertParagraph" || event.inputType === "insertLineBreak") {
        event.preventDefault();actions.current.indentOrBreak(false);
      } else if (event.inputType.startsWith("format") || event.inputType === "insertOrderedList" || event.inputType === "insertUnorderedList") {
        event.preventDefault();
      } else if (!current.current.onHistory) {
        const selection = readCodeSelection(el);
        if (selection) previousSelection.current = selection;
      }
    };
    metrics();measureHeight();doc.fonts.addEventListener("loadingdone",fontReady);
    const observer = new ResizeObserver(measureHeight);
    observer.observe(el);observer.observe(view);
    doc.addEventListener("selectionchange",changeSelection);
    el.addEventListener("beforeinput",before);
    return () => {
      window.clearTimeout(settleTimer.current);
      observer.disconnect();probe.remove();el.removeEventListener("beforeinput",before);
      metricProbe.current=null;
      doc.fonts.removeEventListener("loadingdone",fontReady);doc.removeEventListener("selectionchange",changeSelection);
      if (composed.current) { composed.current=false;finishing.current=false;current.current.onComposition(false); }
    };
  }, []);
  useLayoutEffect(() => {
    const el = editor.current;
    if (!el || composed.current || finishing.current) return;
    const next = normalized(props.value);
    if (next !== latest.current) {
      latest.current = next;
      history.current.undo.length = 0;history.current.redo.length = 0;
    }
    if (painted.current?.text === next && painted.current.language === props.language) return;
    const selection = readCodeSelection(el);
    paint(next,selection);
  }, [props.value,props.language]);

  return <div ref={viewport} className="lc-scroll">
    <div className="lc-sheet-height"><div className="lc-paper">
      <div ref={editor} className="lc-source-editor" data-livecode-editor="true" data-live-code-input="true"
        data-composing="false" role="textbox" aria-multiline="true" aria-readonly={props.disabled}
        aria-label={(props.language === "markdown" ? "Markdown" : "Mermaid")+t(" 实时代码"," live code")}
        contentEditable={!props.disabled} suppressContentEditableWarning spellCheck={false}
        autoCapitalize="off" autoCorrect="off" tabIndex={0}
        onCompositionStart={compositionStart} onCompositionEnd={compositionEnd} onInput={e=>fromDOM((e.nativeEvent as InputEvent).isComposing)}
        onKeyDown={keydown} onBlur={() => { if (!composed.current) current.current.onCommit(); }}
        onCopy={e=>copy(e,false)} onCut={e=>copy(e,true)}
        onPaste={e=>{
          e.preventDefault();
          if (composed.current || props.disabled || !e.clipboardData.types.includes("text/plain")) return;
          const pasted = e.clipboardData.getData("text/plain");
          if (pasted.length) replaceSelection(pasted);
        }}
        onDragStart={e=>{
          const value=selected();
          if (!value || value.selection.anchor===value.selection.focus || composed.current) return;
          internalDrag.current=value;
          e.dataTransfer.clearData();
          e.dataTransfer.setData("text/plain",value.text.slice(Math.min(value.selection.anchor,value.selection.focus),Math.max(value.selection.anchor,value.selection.focus)));
          e.dataTransfer.effectAllowed=props.disabled ? "copy" : "copyMove";
        }}
        onDragOver={e=>{ if (!props.disabled && e.dataTransfer.types.includes("text/plain")) e.preventDefault(); }}
        onDragEnd={()=>{internalDrag.current=null;}} onDrop={drop}/>
    </div></div>
  </div>;
}
