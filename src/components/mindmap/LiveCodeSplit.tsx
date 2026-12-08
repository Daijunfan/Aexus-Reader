import { forwardRef, useContext, useEffect, useImperativeHandle, useLayoutEffect, useMemo, useRef, useState, type CSSProperties } from "react";
import { entries } from "./workbookEditing";
import { api } from "../../api/tauri";
import { useText, type TextPair } from "../../store/i18n";
import { StandaloneOwnerContext, type StandaloneDocumentOwner } from "../../store/standaloneOwner";
import type { Sheet, Workbook } from "../../types/aexus";
import { pdfMap, pngMap, saveOutput } from "./LiveCodeExport";
import { LiveCodeEditor, type CodeLanguage } from "./LiveCodeEditor";
import { liveCodeInputSelector, readLiveCodeText } from "./LiveCodeDocument";
import "./LiveCode.css";

export interface LiveCodeHandle {
  flush(): Promise<boolean>;
  prepareHistory(redo: boolean): Promise<boolean>;
  canReload(): boolean;
  setLanguageForScene(language: CodeLanguage): Promise<void>;
}
type MapFormat = "xmind" | "svg" | "png" | "pdf";
interface Props {
  sheet: Sheet;
  workbook?: Workbook;
  onHistory?(redo: boolean): void | Promise<void>;
  onSheetFromCode(next: Sheet, base: Sheet, typingGroup: symbol | null): void | Promise<void>;
  onCopyPng(): void | Promise<void>;
  onExportCode?(language: CodeLanguage): void | Promise<void>;
  onToggleInspector?(): void;
  onExportMap?(format: MapFormat): void | Promise<void>;
  onCopySvg?(): void | Promise<void>;
  onCopyTransparentPng?(): void | Promise<void>;
}
interface Draft { text: string; language: CodeLanguage; base: Sheet }
type Template = Awaited<ReturnType<typeof api.getLiveCodeTemplates>>["templates"][number];
type Menu = "examples" | "diagnostics" | "copy" | "export";
const studyDrafts = new Map<string, Draft>();
const standaloneDrafts = new WeakMap<StandaloneDocumentOwner, Map<string, Draft>>();

function documentDrafts(owner: StandaloneDocumentOwner | null): Map<string, Draft> {
  if (!owner) return studyDrafts;
  let saved = standaloneDrafts.get(owner);
  if (!saved) { saved = new Map(); standaloneDrafts.set(owner, saved); }
  return saved;
}

export function hasLiveCodeDraft(book: Workbook, owner: StandaloneDocumentOwner | null = null): boolean {
  const saved = owner ? standaloneDrafts.get(owner) : studyDrafts;
  return !!saved && book.sheets.some(sheet => saved.has(sheet.id));
}

function sameAppliedSheet(a: Sheet, b: Sheet): boolean {
  if (a === b) return true;
  const keys = Object.keys(a) as (keyof Sheet)[];
  return (keys.length === Object.keys(b).length && keys.every(key => a[key] === b[key])) ||
    JSON.stringify(a) === JSON.stringify(b);
}
const reason = (error: unknown) => error instanceof Error ? error.message : String(error);

type ToolbarIcon = "open" | "copy" | "image" | "export" | "down" | "check";

function CodeIcon({name}: {name: ToolbarIcon}) {
  const shape = {
    open: <path d="M2.4 15.9V4.1h5.5L10 6.2h6.8v2.4 M2.4 15.9l2.9-7.3h12.8l-2.7 7.3z"/>,
    copy: <><rect x="5.3" y="2.5" width="11.8" height="12.8" rx="1.6"/><path d="M2.9 5.5v12.1H14"/></>,
    image: <><rect x="5.2" y="2.8" width="12.2" height="11.6" rx="1.8"/><circle cx="9" cy="6.4" r="1.15"/><path d="m6 12.8 3.6-3.4 2.4 2 2.6-2.6 2.2 2.2 M2.8 6.2v11h11"/></>,
    export: <path d="M5.8 8.6h-2v8.6h12.4V8.6h-2 M10 12.2V2.3L6.4 5.9 M10 2.3l3.6 3.6"/>,
    down: <path d="m5.3 7.4 4.7 4.7 4.7-4.7"/>,
    check: <path d="m5.6 10.1 3 3 6.2-6.2"/>
  }[name];
  const size = name === "down" ? 9 : 13;
  return <svg className="lc-code-icon" aria-hidden="true" width={size} height={size} viewBox="0 0 20 20"
    fill="none" stroke="currentColor" strokeWidth="1.45" strokeLinecap="round" strokeLinejoin="round">{shape}</svg>;
}

type CodeIssue = { message: string; show?: boolean };

function checkSyntax(source: string, format: CodeLanguage, t: TextPair): CodeIssue | undefined {
  if (!source.trim()) return {message:t("请输入中心主题后同步。", "Enter a central topic to sync.")};
  const lines = source.replace(/^\uFEFF/,"").split(/\r\n?|\n/).map(line => line.trim());
  if (format === "mermaid") {
    const statements = lines.filter(line => line && !line.startsWith("%%") && !line.startsWith("```"));
    if (statements[0] !== "mindmap" || statements.length < 2) {
      return {message:t("Mermaid 代码需要 mindmap 声明和中心主题。", "Mermaid needs a mindmap declaration and a central topic.")};
    }
    return;
  }
  const first = lines.findIndex(Boolean);
  let bodyStart = first;
  if (lines[first] === "---") {
    const close = lines.indexOf("---", first + 1);
    if (close < 0) return {message:t("请补全前置配置与中心主题。", "Complete the front matter and central topic.")};
    bodyStart = close + 1;
  }
  let fence = "", inMath = false, sections = 0, sectionStarted = false, hasTopic = false;
  // The native Markdown reader treats separators inside fenced code and display math as content.
  for (const line of lines.slice(bodyStart)) {
    if (!line) continue;
    if (!inMath) {
      if (fence && line.startsWith(fence)) fence = "";
      else if (!fence && (line.startsWith("```") || line.startsWith("~~~"))) fence = line.slice(0,3);
    }
    if (!fence && line === "$$") inMath = !inMath;
    if (!fence && !inMath && (line === "---" || line === "***")) {
      sectionStarted = false;
      continue;
    }
    if (!sectionStarted) {
      sectionStarted = true;
      if (++sections > 1) {
        return {show:true, message:t(
          "这段 Markdown 包含多个工作表。当前编辑器只编辑一张，草稿已保留。请保留要应用的单个工作表，或将完整源码另存为 .md。",
          "This Markdown contains multiple sheets. Your draft is intact. Keep one sheet to apply it here, or save the complete source as .md."
        )};
      }
    }
    const title = line.replace(/^#{1,6}(?:\s+|$)|^[-*+](?:\s+|$)/,"").replace(/^\[[ xX]\]\s*/,"").trim();
    if (title && !title.startsWith(">")) hasTopic = true;
  }
  if (!hasTopic) return {message:t("请输入中心主题后同步。", "Enter a central topic to sync.")};
}

const EditorSession = forwardRef<LiveCodeHandle, Props>(function EditorSession(props, ref) {
  const { sheet } = props;
  const owner = useContext(StandaloneOwnerContext);
  const ownsInput = () => owner?.active() !== false;
  const drafts = documentDrafts(owner);
  const initial = useRef(drafts.get(sheet.id));
  const [text, setText] = useState(initial.current?.text ?? "");
  const [language, setLanguage] = useState<CodeLanguage>(initial.current?.language ?? "markdown");
  const [status, setStatus] = useState<"loading" | "dirty" | "ok" | "error">(initial.current ? "dirty" : "loading");
  const [issues, setIssues] = useState<string[]>([]);
  const [conflict, setConflict] = useState(false);
  const [templates, setTemplates] = useState<Template[] | null>(null);
  const [templateError, setTemplateError] = useState("");
  const [menu, setMenu] = useState<Menu | null>(null);
  const [copied, setCopied] = useState(false);
  const [fraction, setFraction] = useState(42);
  const panel = useRef<HTMLElement>(null);
  const [width, setWidth] = useState(326);
  const topicCount = useMemo(() => entries(sheet).length, [sheet]);
  useLayoutEffect(() => {
    const el = panel.current;
    if (!el) return;
    const measure = () => setWidth(el.getBoundingClientRect().width);
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, []);
  const file = useRef<HTMLInputElement>(null);
  const drag = useRef<{x: number; width: number; parent: number} | null>(null);
  const mounted = useRef(false);
  const displayedSheet = useRef<Sheet | null>(null);
  const pendingOperations = useRef(0);
  const choosingFile = useRef(false);
  const active = useRef(sheet);
  const receiver = useRef(props.onSheetFromCode);
  const workbook = useRef(props.workbook);
  useLayoutEffect(() => { workbook.current = props.workbook; }, [props.workbook]);
  const draft = useRef(initial.current);
  const format = useRef(language);
  const code = useRef(text);
  const composing = useRef(false);
  const version = useRef(0);
  const debounce = useRef<number | undefined>(undefined);
  const copyTimer = useRef<number | undefined>(undefined);
  const parsing = useRef<{ revision: number; promise: Promise<boolean> } | null>(null);
  const lastApplied = useRef<Sheet | null>(null);
  const noOpDraft = useRef(false);
  const synced = useRef<{sheet:Sheet;language:CodeLanguage;text:string} | null>(null);
  const burst = useRef<{token:symbol;lastEdit:number} | null>(null);
  const pendingGroup = useRef<symbol | null>(null);
  const t = useText();

  useLayoutEffect(() => {
    active.current = sheet;
  }, [sheet]);
  useLayoutEffect(() => { receiver.current = props.onSheetFromCode; }, [props.onSheetFromCode]);
  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      version.current++;
      window.clearTimeout(debounce.current);
      window.clearTimeout(copyTimer.current);
    };
  }, []);

  async function tracked<T>(operation: () => T | Promise<T>): Promise<T> {
    pendingOperations.current++;
    try { return await operation(); }
    finally { pendingOperations.current--; }
  }

  function remember(next: Draft) {
    draft.current = next;
    drafts.set(sheet.id, next);
  }

  function flush(force = false, automatic = false): Promise<boolean> {
    if (composing.current) return Promise.resolve(false);
    if (!automatic) burst.current = null;
    window.clearTimeout(debounce.current);
    const edit = draft.current;
    const group = force ? null : pendingGroup.current;
    if (!edit) return Promise.resolve(true);
    const revision = version.current;
    if (parsing.current?.revision === revision) return parsing.current.promise;
    const isCurrent = () => mounted.current && revision === version.current && draft.current === edit;
    const promise = tracked(async () => {
      try {
        const syntaxIssue = checkSyntax(edit.text, edit.language, t);
        if (syntaxIssue) {
          if (syntaxIssue.show) setMenu("diagnostics");
          throw new Error(syntaxIssue.message);
        }
        const base = active.current;
        if (base !== edit.base && !force) {
          const [before, after] = await Promise.all([edit.base, base].map(s => api.serializeMindmapCode(s, edit.language)));
          if (!isCurrent()) return false;
          if (before !== after) {
            setConflict(true);
            setMenu("diagnostics");
            throw new Error(t("画布在编辑期间发生变化。请选择保留的版本。", "The canvas changed while editing. Choose which version to keep."));
          }
        }
        const result = await api.parseMindmapCode(edit.text, edit.language, base);
        if (!isCurrent()) return false;
        if (base !== active.current) {
          parsing.current = null;
          return flush(force, automatic);
        }
        const next = {...base,...result.sheet};
        const unchanged = sameAppliedSheet(base,next);
        if (!unchanged) {
          lastApplied.current = next;
          await receiver.current(next,base,group);
          if (!isCurrent()) return false;
          if (active.current === base) active.current = next;
          synced.current = {sheet:next,language:edit.language,text:edit.text};
        }
        const applied = unchanged ? base : next;
        displayedSheet.current = sameAppliedSheet(active.current, applied) ? active.current : null;
        noOpDraft.current = unchanged && edit.text !== synced.current?.text;
        draft.current = undefined;
        drafts.delete(sheet.id);
        setIssues(result.warnings ?? []);
        setStatus("ok");
        setConflict(false);
        return true;
      } catch (error) {
        if (isCurrent()) {
          setIssues([reason(error)]);
          setStatus("error");
        }
        return false;
      }
    });
    const request = { revision, promise };
    parsing.current = request;
    void promise.finally(() => { if (parsing.current === request) parsing.current = null; });
    return promise;
  }

  async function discardTextDraft() {
    version.current++;
    window.clearTimeout(debounce.current);
    draft.current=undefined;drafts.delete(sheet.id);
    burst.current=null;pendingGroup.current=null;noOpDraft.current=false;
    setConflict(false);setIssues([]);setMenu(null);
    const source=synced.current;
    if(source && source.sheet===active.current && source.language===format.current){
      code.current=source.text;setText(source.text);setStatus("ok");
      displayedSheet.current=active.current;
    }else await serialize(active.current,format.current);
  }

  async function prepareHistory(redo:boolean):Promise<boolean> {
    if(!ownsInput()||composing.current)return false;
    const pending=draft.current;
    if(!pending){
      burst.current=null;
      if(!redo&&noOpDraft.current){await discardTextDraft();return false;}
      return true;
    }
    const revision=version.current;
    if(!redo&&checkSyntax(pending.text,pending.language,t)){
      await discardTextDraft();return false;
    }
    const applied=await flush();
    if(!ownsInput()||!mounted.current||revision!==version.current)return false;
    if(!applied){
      if(!redo&&pending===draft.current&&pending?.base===active.current)await discardTextDraft();
      return false;
    }
    if(!redo&&noOpDraft.current){await discardTextDraft();return false;}
    return true;
  }

  useImperativeHandle(ref, () => ({
    flush: () => flush(),
    prepareHistory,
    setLanguageForScene: async (next: CodeLanguage) => {
      if (!ownsInput()) throw new Error("The requested code editor is inactive");
      const target = active.current;
      if (composing.current || draft.current || parsing.current || choosingFile.current)
        throw new Error("Finish the current code edit before changing the snapshot language");
      if (next !== format.current) {
        format.current = next;
        setLanguage(next);
        await serialize(target, next);
      }
      const deadline = performance.now() + 4000;
      while (mounted.current && ownsInput() && target === active.current && performance.now() < deadline) {
        if (draft.current || composing.current || format.current !== next) break;
        const el = panel.current;
        if (el?.dataset.mapCodeState === "error") break;
        if (displayedSheet.current === target && el?.dataset.mapLanguage === next && el.dataset.mapCodeState === "ready") {
          const input = el.querySelector<HTMLElement>(liveCodeInputSelector);
          if (input && input.dataset.composing !== "true" && readLiveCodeText(input) === code.current) return;
        }
        await new Promise(resolve => setTimeout(resolve,16));
      }
      throw new Error("Live code did not render the requested sheet and language");
    },
    canReload: () => mounted.current && status === "ok" && !conflict &&
      !composing.current && !draft.current && !parsing.current && !choosingFile.current &&
      pendingOperations.current === 0 && displayedSheet.current === sheet && active.current === sheet &&
      code.current === text && format.current === language &&
      !(workbook.current ? hasLiveCodeDraft(workbook.current,owner) : drafts.has(sheet.id))
  }));
  useLayoutEffect(() => {
    const onFlush = (event: Event) => {
      if (!ownsInput()) return;
      const {pending} = (event as CustomEvent<{pending: Promise<void>[]}>).detail;
      pending.push(flush().then(ok => {
        if (ownsInput() && !ok) throw new Error(t("请先完成当前代码编辑。", "Finish the current code edit first."));
      }));
    };
    window.addEventListener("aexus-flush-code", onFlush);
    return () => window.removeEventListener("aexus-flush-code", onFlush);
  });
  async function serialize(s: Sheet, lang: CodeLanguage) {
    burst.current = null;pendingGroup.current = null;
    const revision = ++version.current;
    noOpDraft.current = false;
    displayedSheet.current = null;
    setStatus("loading");
    try {
      const next = await api.serializeMindmapCode(s, lang);
      if (!mounted.current || version.current !== revision || active.current !== s || format.current !== lang) return;
      displayedSheet.current = s;
      synced.current = {sheet:s,language:lang,text:next};
      code.current = next;
      setText(next);
      setStatus("ok");
      setIssues([]);
    } catch (error) {
      if (mounted.current && version.current === revision && active.current === s && format.current === lang) {
        setIssues([reason(error)]);
        setStatus("error");
      }
    }
  }
  useEffect(() => {
    const applied = lastApplied.current;
    lastApplied.current = null;
    if (applied === sheet) {
      displayedSheet.current = sheet;
      return;
    }
    burst.current = null;pendingGroup.current = null;
    if (draft.current) {
      if (!composing.current) void flush();
      return;
    }
    void serialize(sheet, format.current);
  }, [sheet]);

  function loadTemplates() {
    setTemplates(null);
    setTemplateError("");
    tracked(() => api.getLiveCodeTemplates()).then(result => {
      if (mounted.current) setTemplates(result.templates);
    }).catch(error => { if (mounted.current) setTemplateError(reason(error)); });
  }
  useEffect(() => { loadTemplates(); }, []);
  useEffect(() => {
    if (!menu) return;
    const dismiss = (event: PointerEvent) => {
      if (!ownsInput()) return;
      if (!(event.target instanceof Element) || !panel.current?.contains(event.target) || !event.target.closest(".lc-menu-anchor")) setMenu(null);
    };
    const escape = (event: globalThis.KeyboardEvent) => {
      if (!ownsInput()) return;
      if (event.key === "Escape") { event.stopPropagation(); setMenu(null); }
    };
    document.addEventListener("pointerdown", dismiss);
    document.addEventListener("keydown", escape, true);
    return () => {
      document.removeEventListener("pointerdown", dismiss);
      document.removeEventListener("keydown", escape, true);
    };
  }, [menu,owner]);

  function markTyping() {
    const now=performance.now(),previous=burst.current;
    const token=previous&&now-previous.lastEdit<=1200 ? previous.token : Symbol("Live Code typing");
    burst.current={token,lastEdit:now};
    pendingGroup.current=token;
  }
  function edit(next: string, lang = format.current, typing = true) {
    if(typing&&next===code.current&&lang===format.current)return;
    if(!typing){burst.current=null;pendingGroup.current=null;}
    else if(!composing.current)markTyping();
    noOpDraft.current = false;
    version.current++;
    code.current = next;
    setText(next);
    format.current = lang;
    setLanguage(lang);
    remember({text: next, language: lang, base: draft.current?.base ?? active.current});
    setStatus("dirty");
    setIssues([]);
    setConflict(false);
    window.clearTimeout(debounce.current);
    if (!composing.current) debounce.current = window.setTimeout(() => { void flush(false,true); }, 150);
  }
  async function changeLanguage(next: CodeLanguage) {
    if (!ownsInput() || next === format.current || !await flush() || !ownsInput() || !mounted.current) return;
    format.current = next;
    setLanguage(next);
    await serialize(active.current, next);
  }
  function action(fn: () => void | Promise<unknown>) {
    if (!ownsInput()) return;
    setMenu(null);
    void tracked(fn).catch(error => {
      if (mounted.current && ownsInput()) { setIssues([reason(error)]); setMenu("diagnostics"); }
    });
  }
  async function snapshot() {
    if (!ownsInput() || !await flush() || !ownsInput() || !mounted.current || !panel.current) throw new Error(t("请先完成当前代码编辑。","Finish editing the code first."));
    const current = active.current, book = workbook.current;
    return {
      sheet:current, host:panel.current,
      workbook:book ? {...book, sheets:book.sheets.map(s => s.id === current.id ? current : s)} : undefined
    };
  }
  async function encode(format: "svg" | "xmind", state: Awaited<ReturnType<typeof snapshot>>) {
    const nativeBook = state.workbook ?? {sheets:[state.sheet],metadata:{},manifest:{}};
    return api.encodeMindmapFile(nativeBook, state.sheet.id, format, false);
  }
  function requireImageClipboard() {
    if (typeof ClipboardItem === "undefined" || !navigator.clipboard?.write) {
      throw new Error(t("当前窗口无法写入图像剪贴板。请使用导出菜单保存文件。","Image clipboard access is unavailable. Save a file from the Export menu."));
    }
  }
  function copyImage(transparent: boolean) {
    if (!props.workbook && !transparent) return props.onCopyPng();
    if (props.onCopyTransparentPng && transparent) return props.onCopyTransparentPng();
    // WebKit requires that write() itself begins in the click gesture. The image may resolve later.
    requireImageClipboard();
    const blob = snapshot().then(s => pngMap(s.sheet, s.host, transparent, s.workbook?.resources));
    return navigator.clipboard.write([new ClipboardItem({"image/png":blob})]);
  }
  function copySvg() {
    if (props.onCopySvg) return props.onCopySvg();
    requireImageClipboard();
    const svg = snapshot().then(s => encode("svg",s));
    const content: Record<string,Promise<Blob>> = {"text/plain":svg.then(text => new Blob([text],{type:"text/plain"}))};
    if (typeof ClipboardItem.supports === "function" && ClipboardItem.supports("image/svg+xml")) {
      content["image/svg+xml"] = svg.then(text => new Blob([text],{type:"image/svg+xml"}));
    }
    return navigator.clipboard.write([new ClipboardItem(content)]);
  }
  async function exportMap(kind: MapFormat) {
    if (props.onExportMap) {
      if (await flush() && ownsInput()) await props.onExportMap(kind);
      return;
    }
    const state = await snapshot();
    await saveOutput(state.sheet.title,kind,async () => {
      switch(kind) {
        case "pdf": return pdfMap(state.sheet,state.host,state.workbook?.resources);
        case "png": return pngMap(state.sheet,state.host,false,state.workbook?.resources);
        case "svg": return encode("svg",state);
        case "xmind": {
          const binary = atob(await encode("xmind",state));
          const bytes = Uint8Array.from(binary, ch => ch.charCodeAt(0));
          return new Blob([bytes],{type:"application/vnd.xmind.workbook"});
        }
      }
    });
  }
  async function copy(lang: CodeLanguage = format.current) {
    if (lang === format.current) await navigator.clipboard.writeText(code.current);
    else {
      const converted = snapshot().then(s => api.serializeMindmapCode(s.sheet, lang));
      if (typeof ClipboardItem === "undefined" || !navigator.clipboard?.write) {
        const value = await converted;
        if (ownsInput()) await navigator.clipboard.writeText(value);
      }
      else await navigator.clipboard.write([new ClipboardItem({"text/plain": converted.then(value => new Blob([value],{type:"text/plain"}))})]);
    }
    if (!mounted.current || !ownsInput()) return;
    setCopied(true);
    window.clearTimeout(copyTimer.current);
    copyTimer.current = window.setTimeout(() => setCopied(false), 1600);
  }
  useLayoutEffect(() => {
    const el = file.current;
    if (!el) return;
    const cancel = () => { choosingFile.current = false; };
    el.addEventListener("cancel", cancel);
    return () => el.removeEventListener("cancel", cancel);
  }, []);

  function chooseFile() {
    const el = file.current;
    if (!el || !ownsInput()) return;
    choosingFile.current = true;
    try { el.click(); } catch (error) { choosingFile.current = false; throw error; }
  }
  async function loadFile(selected: File) {
    const revision = version.current;
    const content = (await selected.text()).replace(/^\uFEFF/, "").replace(/\r\n?/g, "\n");
    if (!mounted.current || !ownsInput() || revision !== version.current) return;
    const firstStatement = content.split("\n").map(line => line.trim()).find(line =>
      line && !line.startsWith("%%") && !line.startsWith("```"));
    const lang = /\.(mmd|mermaid)$/i.test(selected.name) || firstStatement === "mindmap" ? "mermaid" : "markdown";
    await applyExplicitSource(content,lang);
  }
  async function applyExplicitSource(content:string,lang:CodeLanguage){
    if(composing.current||!ownsInput())return;
    const revision=version.current,pending=draft.current;
    if(pending&&!checkSyntax(pending.text,pending.language,t)&&!await flush())return;
    if(!mounted.current||!ownsInput()||version.current!==revision)return;
    edit(content,lang,false);
    await flush();
  }
  const toggle = (target: Menu) => setMenu(old => old === target ? null : target);
  const compactHeader = width < 470, narrowHeader = width < 370, ultraNarrowHeader = width < 315;
  const compactFooter = width < 420, narrowFooter = width < 330, ultraNarrowFooter = width < 295;
  const syncWord = {ok:t("已同步","Synced"), loading:t("读取中…","Loading…"),
    dirty:t("同步中…","Syncing…"), error:t("未同步","Unsynced")}[status];
  const topicsLabel = topicCount + t(" 个主题", topicCount === 1 ? " topic" : " topics");
  const fullStatus = issues.length ? String(issues.length) + t(" 项提示",issues.length === 1 ? " issue" : " issues") : topicsLabel + " · " + syncWord;
  const displayedStatus = issues.length ? (narrowHeader ? String(issues.length) : fullStatus)
    : ultraNarrowHeader ? "" : t(syncWord, narrowHeader ? String(topicCount) : compactHeader ? topicsLabel : fullStatus);
  const resize = (width: number, parent: number) => {
    if (parent > 0) setFraction(Math.max(Math.min(48, 28000 / parent), Math.min(65, width * 100 / parent)));
  };
  return <section className="lc-pane" ref={panel} data-map-language={language} data-map-code-state={status === "ok" ? "ready" : status} style={{"--lc-pane-width": fraction + "%"} as CSSProperties} aria-label={t("脑图实时代码", "Live mind map code")}
    onKeyDownCapture={event=>{
      // A just-undone sheet may still be serializing. Its focusable, read-only
      // editor continues to own history shortcuts while ordinary input is locked.
      if(status!=="loading"||!props.onHistory||composing.current||event.nativeEvent.isComposing||
         event.nativeEvent.keyCode===229||event.altKey||!(event.ctrlKey||event.metaKey)||
         !(event.target instanceof Element)||!event.target.closest(".lc-source-editor"))return;
      const key=event.key.toLowerCase();
      if(key!=="z"&&!(key==="y"&&event.ctrlKey))return;
      event.preventDefault();event.stopPropagation();
      action(async()=>{await props.onHistory?.(key==="y"||event.shiftKey);});
    }}>
    <header className="lc-toolbar">
      <div className="lc-segment" role="group" aria-label={t("代码语言", "Code language")}>
        {(["markdown","mermaid"] as const).map(lang => <button key={lang} type="button" aria-pressed={lang === language}
          title={lang === "markdown" ? "Markdown" : "Mermaid"} onClick={() => action(() => changeLanguage(lang))}>
          {lang === "markdown" ? (compactHeader ? "MD" : "Markdown") : (narrowHeader ? "MMD" : "Mermaid")}</button>)}
      </div>
      <div className="lc-menu-anchor"><button type="button" aria-expanded={menu === "examples"} onClick={() => toggle("examples")}>{t("示例", "Examples")}<CodeIcon name="down"/></button>
        {menu === "examples" && <div className="lc-menu">
          {templateError ? <><span>{templateError}</span><button onClick={loadTemplates}>{t("重试", "Retry")}</button></> : templates === null ?
            <span>{t("正在读取示例…", "Loading examples…")}</span> : templates.length === 0 ?
            <span>{t("暂无可用示例", "No examples available")}</span> : templates.map(t => <button key={t.id} onClick={() => action(async () => {
              await applyExplicitSource(t.code,t.format);
            })}>{t.name}</button>)}
        </div>}
      </div>
      <button type="button" title={t("打开 Markdown 或 Mermaid 文件", "Open a Markdown or Mermaid file")} aria-label={t("打开代码文件", "Open code file")} onClick={chooseFile}><CodeIcon name="open"/>{!narrowHeader && <span>{compactHeader ? t("打开","Open") : t("打开…","Open…")}</span>}</button>
      <input ref={file} hidden type="file" accept=".md,.markdown,.mmd,.mermaid,.txt" onChange={e => {
        choosingFile.current = false;
        const entry = e.currentTarget.files?.[0]; e.currentTarget.value = ""; if (entry) action(() => loadFile(entry));
      }}/>
      <div className="lc-spacer"/>
      <div className="lc-menu-anchor">
        <button className={"lc-status " + (issues.length || status === "error" ? "lc-alert" : status === "ok" ? "lc-ok" : "")}
          type="button" disabled={!issues.length} title={fullStatus} aria-label={fullStatus} aria-live="polite"
          onClick={() => { if (issues.length) toggle("diagnostics"); }}>
          <i/>{displayedStatus && <span>{displayedStatus}</span>}</button>
        {menu === "diagnostics" && <div className="lc-menu lc-right lc-diagnostics" role="status">
          <strong>{t("实时代码诊断", "Live code diagnostics")}</strong>{issues.map((message, i) => <p key={i}>{message}</p>)}
          {conflict && <><button onClick={() => action(() => flush(true))}>{t("使用代码草稿", "Keep code draft")}</button><button onClick={() => action(async () => {
            draft.current = undefined; drafts.delete(sheet.id); setConflict(false); await serialize(active.current, format.current);
          })}>{t("使用当前画布", "Use current canvas")}</button></>}
          {!conflict && status === "error" && draft.current && <>
            <button onClick={() => action(() => { const source = code.current; return saveOutput(sheet.title, language === "markdown" ? "md" : "mmd", async () => source); })}>{t("另存完整草稿…","Save entire draft…")}</button>
            <button onClick={() => action(async () => {
              draft.current = undefined; drafts.delete(sheet.id); setConflict(false); await serialize(active.current, format.current);
            })}>{t("放弃草稿并还原画布代码","Discard draft and restore canvas code")}</button>
          </>}
          {!conflict && <button onClick={() => action(async () => {
            if (draft.current) await flush(); else await serialize(active.current, format.current);
          })}>{t("重新同步", "Retry sync")}</button>}
        </div>}
      </div>
    </header>
    <LiveCodeEditor value={text} language={language} disabled={status === "loading"} onEdit={edit}
      onHistory={props.onHistory ? redo => action(async () => { await props.onHistory?.(redo); }) : undefined}
      onComposition={activeComposition => {
        composing.current = activeComposition;
        window.clearTimeout(debounce.current);
        if (activeComposition) version.current++;
        else if (mounted.current && draft.current) {
          markTyping();
          debounce.current=window.setTimeout(()=>{void flush(false,true);},150);
        }
      }} onCommit={() => { void flush(); }}/>
    <footer className="lc-toolbar lc-footer">
      <button type="button" title={t("复制当前代码", "Copy code")} onClick={() => action(() => copy())}><CodeIcon name={copied ? "check" : "copy"}/>{!ultraNarrowFooter && <span>{copied ? t("已复制", "Copied") : compactFooter ? t("复制", "Copy") : t("复制代码","Copy Code")}</span>}</button>
      <button type="button" className="lc-png" title={t("复制 PNG 图片", "Copy PNG image")} onClick={() => action(() => copyImage(false))}><CodeIcon name="image"/>{narrowFooter ? "PNG" : compactFooter ? t("图片","Image") : t("复制图片","Copy Image")}</button>
      <div className="lc-menu-anchor"><button type="button" aria-expanded={menu === "copy"} onClick={() => toggle("copy")}>{narrowFooter ? t("格式","As") : compactFooter ? t("更多","More") : t("复制为","Copy As")}<CodeIcon name="down"/></button>
        {menu === "copy" && <div className="lc-menu lc-up">
          <button onClick={() => action(() => copy("markdown"))}>{t("复制 Markdown", "Copy Markdown")}</button>
          <button onClick={() => action(() => copy("mermaid"))}>{t("复制 Mermaid", "Copy Mermaid")}</button>
          <button onClick={() => action(() => copyImage(false))}>{t("复制 PNG 图片", "Copy PNG image")}</button>
          <button onClick={() => action(() => copyImage(true))}>{t("复制透明 PNG", "Copy transparent PNG")}</button>
          <button onClick={() => action(copySvg)}>{t("复制 SVG", "Copy SVG")}</button>
          {props.onToggleInspector && <button onClick={() => action(() => props.onToggleInspector?.())}>{t("打开格式检查器", "Open inspector")}</button>}
        </div>}
      </div>
      <div className="lc-spacer"/>
      <div className="lc-menu-anchor"><button title={t("保存代码或导出脑图", "Save code or export map")} type="button" aria-expanded={menu === "export"} onClick={() => toggle("export")}><CodeIcon name="export"/>{!ultraNarrowFooter && <span>{t("导出", "Export")}</span>}<CodeIcon name="down"/></button>
        {menu === "export" && <div className="lc-menu lc-right lc-up">
          <button onClick={() => action(() => {const source = code.current; return saveOutput(sheet.title, language === "markdown" ? "md" : "mmd", async () => source);})}>{t("保存当前代码", "Save code")} (.{language === "markdown" ? "md" : "mmd"})…</button>
          {(["xmind","svg","png","pdf"] as const).filter(fmt => fmt !== "xmind" || props.workbook || props.onExportMap).map(fmt =>
            <button key={fmt} onClick={() => action(() => exportMap(fmt))}>{t("导出", "Export")} {fmt.toUpperCase()}…</button>)}
          {props.onExportCode && <button onClick={() => action(async () => {
            if (await flush() && ownsInput()) await props.onExportCode?.(language);
          })}>{t("导出学习集代码…", "Export study set code…")}</button>}
        </div>}
      </div>
    </footer>
    <div role="separator" aria-orientation="vertical" tabIndex={0} aria-label={t("调整代码栏宽度", "Resize code panel")}
      aria-valuenow={Math.round(fraction)} className="lc-divider" onDoubleClick={() => setFraction(42)}
      onPointerDown={e => {
        const self = panel.current; if (!self?.parentElement) return;
        e.preventDefault(); e.currentTarget.setPointerCapture(e.pointerId);
        drag.current = {x:e.clientX, width:self.getBoundingClientRect().width, parent:self.parentElement.getBoundingClientRect().width};
      }} onPointerMove={e => {if (drag.current) resize(drag.current.width + e.clientX - drag.current.x, drag.current.parent);}}
      onLostPointerCapture={() => {drag.current = null;}} onKeyDown={e => {
        if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return;
        const self = panel.current; if (!self?.parentElement) return;
        e.preventDefault(); e.stopPropagation();
        resize(self.getBoundingClientRect().width + (e.key === "ArrowRight" ? 12 : -12), self.parentElement.getBoundingClientRect().width);
      }}/>
  </section>;
});

export const LiveCodeSplit = forwardRef<LiveCodeHandle, Props>(function LiveCodeSplit(props, ref) {
  return <EditorSession key={props.sheet.id} {...props} ref={ref}/>;
});
