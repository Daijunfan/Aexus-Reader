import { useEffect, useRef, useState, type ReactNode } from "react";
import { save } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { exportFilename } from "../../api/studyExport";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { dispatchLiveCommand } from "../../store/liveCommands";
import type { AexusDocument, StudySet } from "../../types/aexus";
import { isDarkTheme } from "../../types/themePresets";
import type { DirectReaderActions } from "../reader/DocumentReaderPane";
import { DocumentCover } from "../library/ShelfItem";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { Popup } from "./StudyControls";

type Pair = NonNullable<StudySet["attachedNotebooks"]>[number];

export function DocumentTabPreview({ document }: { document: AexusDocument }) {
  const theme = useAexusStore(state => state.theme);
  const dark = isDarkTheme(theme);
  return <span className="study-tab-preview" aria-hidden="true">
    {dark ? <span className="study-tab-preview-lines"><i/><i/><i/></span> : <DocumentCover doc={document}/>}
  </span>;
}

function AttachedNotebookControl({ document, study, referenceID, onShow, onClose }: {
  document: AexusDocument; study: StudySet; referenceID: string | null;
  onShow: (source: string, notebook: string) => void; onClose: () => void;
}) {
  const t = useText(), trigger = useRef<HTMLButtonElement>(null), alive = useRef(true);
  const [anchor, setAnchor] = useState<DOMRect | null>(null);
  const [unlink, setUnlink] = useState(false), [busy, setBusy] = useState(false), [error, setError] = useState("");
  const pair = study.attachedNotebooks?.find(pair => pair.sourceDocumentID === document.id || pair.notebookDocumentID === document.id);
  const otherID = pair && (pair.sourceDocumentID === document.id ? pair.notebookDocumentID : pair.sourceDocumentID);
  const label = t("附属笔记本", "Attached notebook");
  useEffect(() => {alive.current = true; return () => {alive.current = false;};}, []);
  async function perform(work: () => Promise<void>) {
    if (busy) return;
    setBusy(true); setError("");
    try { await work(); if (alive.current) {setAnchor(null); setUnlink(false);} }
    catch (reason) { if (alive.current) setError(String(reason)); }
    finally { if (alive.current) setBusy(false); }
  }
  async function refresh(next: StudySet, open: boolean) {
    await useAexusStore.getState().refreshLibrary();
    if (open && alive.current) {
      const attached = next.attachedNotebooks?.find(item => item.sourceDocumentID === document.id || item.notebookDocumentID === document.id);
      if (attached) onShow(attached.sourceDocumentID, attached.notebookDocumentID);
    }
  }
  async function bind() {
    if (!referenceID) return;
    const position = async (documentID: string) => {
      const result = await dispatchLiveCommand({id: crypto.randomUUID(), command: "reader.viewport",
        args: {}, studySetID: study.id, documentID});
      const value = result.viewport as {documentID?: string; pageIndex?: number} | undefined;
      if (value?.documentID !== documentID || !Number.isSafeInteger(value.pageIndex)) throw new Error(t("无法读取对应书页", "Page position unavailable"));
      return value.pageIndex!;
    };
    const sourcePage = await position(document.id), notebookPage = await position(referenceID);
    const bound: Pair = {sourceDocumentID: document.id, notebookDocumentID: referenceID, pageOffset: sourcePage - notebookPage};
    await refresh(await api.bindAttachedNotebook(study.id, bound), true);
  }
  async function exportPdf(attached: Pair) {
    const notebook = useAexusStore.getState().documents.find(doc => doc.id === attached.notebookDocumentID);
    if (!notebook) throw new Error(t("笔记本已不可用", "Notebook is unavailable"));
    const outputPath = await save({defaultPath: exportFilename(notebook.title, "pdf"), filters: [{name:"PDF",extensions:["pdf"]}]});
    if (outputPath) {
      await api.exportDocumentPdf({studySetId: study.id, documentId: notebook.id, outputPath,
        options:{mode:"flattened",pages:"all",marginColumn:false,includeExcerpts:true,includeAnnotations:true,includePopupNotes:true}});
      useAexusStore.getState().showToast(t("笔记本 PDF 已导出", "Notebook PDF exported"));
    }
  }
  const reference = useAexusStore(state => state.documents.find(doc => doc.id === referenceID));
  const item = (text: string, action: () => void, danger = false) =>
    <button type="button" className="study-option" disabled={busy} style={danger ? {color:"var(--status-danger)"} : undefined} onClick={action}>{text}</button>;
  return <>
    <button type="button" ref={trigger} title={label} aria-label={label} data-control-id="study.docStrip.attachedNotebook"
      className="study-control study-menu-trigger" aria-haspopup="dialog" aria-expanded={!!anchor} disabled={busy}
      onClick={() => {setError(""); setUnlink(false); setAnchor(anchor ? null : trigger.current!.getBoundingClientRect());}}>
      <ReaderGlyph kind="notebook" size={17}/>
    </button>
    {anchor && <Popup anchor={anchor} trigger={trigger.current} close={() => {if (!busy) setAnchor(null);}} label={unlink ? t("解除附属关系", "Unlink notebook") : label}>
      {unlink && pair ? <>
        <strong className="study-notebook-heading">{t("解除附属关系", "Unlink notebook")}</strong>
        {item(t("解除并保留笔记本", "Unlink and keep notebook"), () => void perform(async () => {
          await refresh(await api.unbindAttachedNotebook(study.id, pair, false), false); if (referenceID === otherID) onClose();
        }))}
        {item(t("解除并移入回收站", "Unlink and move to Trash"), () => void perform(async () => {
          await refresh(await api.unbindAttachedNotebook(study.id, pair, true), false); if (referenceID === otherID) onClose();
        }), true)}
        {item(t("取消", "Cancel"), () => setUnlink(false))}
      </> : pair ? <>
        {item(referenceID === otherID ? t("关闭附属笔记本", "Close attached notebook") : t("打开附属笔记本", "Open attached notebook"),
          () => {if (referenceID === otherID) onClose(); else onShow(pair.sourceDocumentID, pair.notebookDocumentID); setAnchor(null);})}
        {item(t("导出笔记本 PDF…", "Export notebook PDF…"), () => void perform(() => exportPdf(pair)))}
        <hr/>{item(t("解除附属关系…", "Unlink notebook…"), () => setUnlink(true))}
      </> : <>
        {item(t("新建附属笔记本", "New attached notebook"), () => void perform(async () => refresh(await api.createAttachedNotebook(study.id, document.id), true)))}
        {reference?.format === "pdf" && item(t("保存当前对照为附属笔记本", "Save comparison as attached notebook"), () => void perform(bind))}
      </>}
      {busy && <p role="status">{t("正在处理…", "Working…")}</p>}
      {error && <p role="alert">{error}</p>}
    </Popup>}
  </>;
}

export function StudyDocumentStrip({ document, study, tabs, extra, actions, referenceID, toggleComparison, onShowNotebook, closeComparison }: {
  document: AexusDocument; study: StudySet; tabs: ReactNode; extra: ReactNode; actions: DirectReaderActions;
  referenceID: string | null; toggleComparison: () => void;
  onShowNotebook: (source: string, notebook: string) => void; closeComparison: () => void;
}) {
  const t = useText(), finder = useRef<HTMLButtonElement>(null);
  const [anchor, setAnchor] = useState<DOMRect | null>(null);
  const tabNames = [["大纲","Contents"],["书签","Bookmarks"],["摘录","Excerpts"],["批注","Annotations"],["折叠","Folds"],["缩略图","Thumbnails"]] as const;
  const compareLabel = referenceID ? t("关闭双文对照","Close comparison") : t("开启双文对照","Compare documents");
  return <>
    <button type="button" className="study-control" title={compareLabel} aria-label={compareLabel} data-control-id="study.docStrip.readingMode"
      aria-pressed={!!referenceID} onClick={toggleComparison} onContextMenu={event => {event.preventDefault(); actions.toggleDisplay();}}>
      <ReaderGlyph kind="compare" size={18}/>
    </button>
    {document.format === "pdf" && <AttachedNotebookControl key={document.id} document={document} study={study} referenceID={referenceID}
      onShow={onShowNotebook} onClose={closeComparison}/>}
    <div className="ar-reader-tabs">{tabs}</div>
    {extra}
    {document.format !== "media" && <>
      <button type="button" className="study-control" title={t("文档导航","Document navigator")} aria-label={t("文档导航","Document navigator")}
        data-control-id="study.docStrip.tocToggle" aria-expanded={actions.navigatorOpen} aria-pressed={actions.navigatorOpen} onClick={actions.toggleNavigator}>
        <ReaderGlyph kind="sidebar" size={18}/>
      </button>
      <button type="button" ref={finder} className="study-control study-finder-menu study-menu-trigger"
        title={t("选择页面查找器内容","Choose navigator content")} aria-label={t("选择页面查找器内容","Choose navigator content")}
        data-control-id="study.docStrip.finderMenu" aria-haspopup="dialog" aria-expanded={!!anchor}
        onClick={() => setAnchor(anchor ? null : finder.current!.getBoundingClientRect())}>
        <svg width="8" height="8" viewBox="0 0 8 8" fill="none" stroke="currentColor" strokeWidth="1.15" strokeLinecap="round" strokeLinejoin="round"><path d="M1.6 2.736L4 5.168L6.4 2.736"/></svg>
      </button>
      {anchor && <Popup anchor={anchor} trigger={finder.current} close={() => setAnchor(null)} label={t("页面查找器","Page finder")}>
        {tabNames.map(([zh,en], index) => <button type="button" className="study-option" key={zh}
          aria-pressed={actions.navigatorOpen && actions.navigatorTab === index}
          onClick={() => {actions.selectNavigatorTab(index);setAnchor(null);}}>{t(zh,en)}
          {actions.navigatorOpen && actions.navigatorTab === index && <span aria-hidden="true">✓</span>}
        </button>)}
        <hr/>
        <button type="button" className="study-option" onClick={() => {actions.toggleNavigator();setAnchor(null);}}>
          {actions.navigatorOpen ? t("隐藏页面查找器","Hide page finder") : t("显示页面查找器","Show page finder")}</button>
        <hr/>
        <button type="button" className="study-option" onClick={() => {actions.toggleDisplay();setAnchor(null);}}>{t("阅读显示","Reader display")}</button>
        <button type="button" className="study-option" onClick={() => {actions.openPageJump();setAnchor(null);}}>{t("跳转到页码","Go to page number")}</button>
      </Popup>}
    </>}
  </>;
}
