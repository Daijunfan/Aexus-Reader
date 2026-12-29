import { useEffect, useId, useLayoutEffect, useRef, useState, type FormEvent } from "react";
import { api } from "../../api/tauri";
import { save } from "@tauri-apps/plugin-dialog";
import { CheckCircle2, FileDown, FileText, X } from "lucide-react";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { AxSegmented, AxSelect } from "../common/AxSelect";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import type { AexusDocument, PdfExportOptions, PdfExportSummary, ThemePreset } from "../../types/aexus";
import { THEME_OPTIONS } from "../../types/themePresets";
import { parseRanges, rangeText } from "./DocumentPdfExportRanges";
import { DocumentPdfExportPages } from "./DocumentPdfExportPages";
import "./DocumentPdfExport.css";

interface Props {
  documents:AexusDocument[];
  activeDocumentId?:string|null;
  studySetId?:string|null;
  onClose:()=>void;
}
type OutputMode=NonNullable<PdfExportOptions["mode"]>;
function suggestedName(title:string,mode:OutputMode) {
  let stem=Array.from(title.replace(/\.pdf$/i,"").replace(/[\\/:*?"<>|\u0000-\u001f]/g,"-").trim()).slice(0,45).join("").replace(/[. ]+$/,"");
  if (!stem) stem="Document";
  if (/^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/i.test(stem)) stem="_"+stem;
  return stem+"-"+mode+".pdf";
}
const englishThemeOverrides:Partial<Record<ThemePreset,string>>={lightWhite:"White",darkBlack:"Black"};
function formatByteSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
}

export function DocumentPdfExport({documents,activeDocumentId,studySetId,onClose}:Props) {
  const t=useText();
  const appTheme=useAexusStore(s=>s.theme);
  const toast=useAexusStore(s=>s.showToast);
  const available=documents.filter(d=>!d.isTrashed && d.format==="pdf");
  const [selectedId,setSelectedId]=useState(()=>available.find(d=>d.id===activeDocumentId)?.id ?? available[0]?.id ?? "");
  const doc=available.find(d=>d.id===selectedId);
  const total=doc?.virtualPDF?.pages.length ?? doc?.pageCount ?? 0;
  const [mode,setMode]=useState<OutputMode>("flattened");
  const [theme,setTheme]=useState<ThemePreset>(appTheme);
  const [margin,setMargin]=useState(true), [width,setWidth]=useState("260");
  const [excerpts,setExcerpts]=useState(true),[annotations,setAnnotations]=useState(true),[comments,setComments]=useState(true);
  const [selection,setSelection]=useState<"all"|"annotated"|"range">("all");
  const [range,setRange]=useState(""),[showPages,setShowPages]=useState(false);
  const [phase,setPhase]=useState<"ready"|"choosing"|"writing">("ready");
  const [error,setError]=useState(""),[receipt,setReceipt]=useState<PdfExportSummary|null>(null);
  const dialog=useRef<HTMLDialogElement>(null),locked=useRef(false),alive=useRef(false);
  const titleId=useId();
  const notes=mode!=="source";
  const numericWidth=Number(width);
  const ranges=parseRanges(range,total);
  const badWidth=notes && margin && (!width.trim() || !Number.isFinite(numericWidth) || numericWidth<180);
  const invalid=badWidth || (selection==="range" && !ranges);
  const busy=phase!=="ready";
  useLayoutEffect(()=>{
    alive.current=true;
    const el=dialog.current,previous=document.activeElement;
    if (el && !el.open) el.showModal();
    return ()=>{alive.current=false;el?.close();if(previous instanceof HTMLElement && previous.isConnected)previous.focus();};
  },[]);
  useEffect(()=>{
    if (doc || busy || receipt) return;
    const first=available.find(d=>d.id===activeDocumentId) ?? available[0];
    if(first){setSelectedId(first.id);setSelection("all");setShowPages(false);setRange("");}
  },[doc,available,activeDocumentId,busy,receipt]);
  function selectDocument(id:string) {
    setSelectedId(id);setSelection("all");setRange("");setShowPages(false);setError("");
  }
  async function submit(event:FormEvent) {
    event.preventDefault();
    if (!doc || locked.current || invalid) return;
    locked.current=true;setPhase("choosing");setError("");
    try {
      const chooser={title:t("导出 PDF","Export PDF"),filters:[{name:"PDF",extensions:["pdf"]}]};
      let outputPath=await save({...chooser,defaultPath:suggestedName(doc.title,mode)});
      while (outputPath && alive.current && !/\.pdf$/i.test(outputPath)) {
        // Let the native chooser confirm overwrites for the exact final filename.
        outputPath=await save({...chooser,defaultPath:outputPath+".pdf"});
      }
      if (!outputPath || !alive.current) return;
      setPhase("writing");
      const result=await api.exportDocumentPdf({documentId:doc.id,studySetId:studySetId ?? null,outputPath,
        options:{mode,pages:selection==="range" ? rangeText(ranges!) : selection,marginColumn:notes && margin,
          marginWidth:notes && margin?numericWidth:260,includeExcerpts:notes && excerpts,includeAnnotations:notes && annotations,
          includePopupNotes:notes && comments,theme}});
      if(!result?.outputPath || !Number.isSafeInteger(result.exportedPageCount) || result.exportedPageCount<1 || !(result.byteSize>0))
        throw new Error(t("未收到完整的 PDF 导出回执","The PDF service returned an incomplete export receipt"));
      if (alive.current) setReceipt(result); else toast(t("PDF 已导出至 ","PDF exported to ")+result.outputPath);
    } catch(reason) {if(alive.current)setError(String(reason));else toast(String(reason));}
    finally {locked.current=false;if(alive.current)setPhase("ready");}
  }
  const close=()=>{if(!locked.current)onClose();};
  const ime=useDialogImeGuard(close);
  return <dialog className="doc-pdf-export" ref={dialog} role="dialog" aria-modal="true" aria-labelledby={titleId}
    onCompositionStartCapture={ime.onCompositionStart}
    onCompositionEndCapture={ime.onCompositionEnd}
    onKeyDownCapture={e=>{if(e.key==="Escape"&&ime.isImeActive(e)){e.preventDefault();e.stopPropagation();}}}
    onCancel={ime.onCancel}>
    <header><FileDown size={18}/><h2 id={titleId}>{t("导出 PDF","Export PDF")}</h2><button type="button" aria-label={t("关闭","Close")} onClick={close} disabled={busy}><X size={16}/></button></header>
    {receipt ? <section className="doc-pdf-result" role="status">
      <h3><CheckCircle2 size={18}/>{t("PDF 已导出","PDF exported")}</h3><strong>{receipt.sourceDocumentTitle}</strong>
      <dl><dt>{t("导出页数","Pages exported")}</dt><dd>{receipt.exportedPageCount}</dd>
      <dt>{t("摘录","Excerpts")}</dt><dd>{receipt.bakedExcerptCount}</dd><dt>{t("批注笔画","Annotation strokes")}</dt><dd>{receipt.bakedStrokeCount}</dd>
      <dt>{t("右侧页边","Right margin")}</dt><dd>{receipt.includedMarginColumn?t("已包含","Included"):t("未包含","Omitted")}</dd>
      <dt>{t("文件大小","File size")}</dt><dd>{formatByteSize(receipt.byteSize)}</dd></dl>
      <p className="doc-pdf-path" dir="auto">{receipt.outputPath}</p>
      <footer><button onClick={()=>{setError("");setReceipt(null);}}>{t("更改选项","Change options")}</button><button className="primary" onClick={close}>{t("完成","Done")}</button></footer>
    </section> : <form onSubmit={submit}>
      <div className="doc-pdf-body">
      {!available.length ? <p>{t("当前范围内没有可导出的 PDF。","There are no PDFs in this scope.")}</p> : <fieldset disabled={busy}>
        {available.length>1 ? <div className="doc-pdf-row"><span>{t("源文档","Source document")}</span><AxSelect
          value={selectedId}
          aria-label={t("源文档","Source document")}
          options={available.map(d => ({ value: d.id, label: d.title }))}
          onChange={selectDocument}
        /></div>
          : <div className="doc-pdf-source"><FileText size={14}/><strong>{doc?.title}</strong></div>}
        <div className="doc-pdf-row"><span>{t("PDF 内容","PDF contents")}</span><AxSegmented
          value={mode}
          aria-label={t("PDF 内容","PDF contents")}
          options={[
            { value: "flattened", label: t("压平含笔记","Flattened") },
            { value: "editable", label: t("可编辑批注","Editable") },
            { value: "source", label: t("源 PDF","Source") },
          ]}
          onChange={next => { setMode(next); setError(""); }}
        /></div>
        <p className="doc-pdf-help">{mode==="source" ? t("保留原始页面内容。","Preserve the original PDF page content.") : mode==="editable" ? t("保留可编辑的高亮、墨迹与批注对象。","Keep highlights, ink and PDF annotations editable.") : t("将摘录与手写批注压平到页面，便于阅读和打印。","Flatten excerpts and handwriting onto each page for reading and printing.")}</p>
        {(notes || selection==="annotated") && <p className="doc-pdf-help">{studySetId
          ? t("摘录和页面批注取自当前学习集。","Excerpts and page annotations come from the current study set.")
          : t("摘录和页面批注涵盖此文档的独立阅读记录及关联学习集。","Excerpts and page annotations include this document’s reading notes across its study sets and standalone reader.")}</p>}
        <fieldset className="doc-pdf-options" disabled={!notes}><legend>{t("阅读笔记","Reading notes")}</legend>
          <label><input type="checkbox" checked={notes && margin} onChange={e=>setMargin(e.target.checked)}/>{t("导出右侧页边","Include right margin")}</label>
          {notes && margin && <label className="doc-pdf-width">{t("页边宽度","Margin width")}<input aria-invalid={badWidth} type="number" min={180} step="any" value={width} onChange={e=>setWidth(e.target.value)}/> pt</label>}
          <label><input type="checkbox" checked={notes && excerpts} onChange={e=>setExcerpts(e.target.checked)}/>{t("包含摘录与卡片","Include excerpts and cards")}</label>
          <label><input type="checkbox" checked={notes && annotations} onChange={e=>setAnnotations(e.target.checked)}/>{t("包含页面批注","Include page annotations")}</label>
          <label><input type="checkbox" checked={notes && comments} onChange={e=>setComments(e.target.checked)}/>{t("包含评论","Include comments")}</label>
          <div className="doc-pdf-row"><span>{t("页边主题","Margin theme")}</span><AxSegmented
            value={theme}
            disabled={!margin}
            aria-label={t("页边主题","Margin theme")}
            options={THEME_OPTIONS.map(p => ({ value: p.preset, label: t(p.label, englishThemeOverrides[p.preset] ?? p.englishLabel) }))}
            onChange={setTheme}
          /></div>
        </fieldset>
        <div className="doc-pdf-row"><span>{t("页码范围","Pages")}</span><AxSegmented
          value={selection}
          aria-label={t("页码范围","Pages")}
          options={[
            { value: "all", label: t("全部","All") },
            { value: "annotated", label: t("已批注","Annotated") },
            { value: "range", label: t("指定页码","Range") },
          ]}
          onChange={kind => { setSelection(kind); if (kind !== "range") setShowPages(false); setError(""); }}
        /></div>
        {selection==="range" && <div className="doc-pdf-range"><input aria-label={t("页码表达式","Page range expression")} value={range} aria-invalid={!!range && !ranges} placeholder="1-5, 8, 12-15" onChange={e=>{setRange(e.target.value);setError("");}}/>
          {range && !ranges && <p className="doc-pdf-error">{t("请输入有效的页码或连续范围。","Enter valid page numbers or ascending ranges.")}</p>}
        </div>}
        {doc && total>0 && <button type="button" className="doc-pdf-page-trigger" aria-haspopup="dialog" onClick={()=>setShowPages(true)}>{t("选择页面…","Select pages…")}</button>}
      </fieldset>}
      {badWidth && <p className="doc-pdf-error">{t("页边宽度最小为 180 pt。","Use a margin width of at least 180 pt.")}</p>}
      {error && <p className="doc-pdf-error" role="alert">{error}</p>}
      </div>
      <footer><button type="button" disabled={busy} onClick={close}>{t("取消","Cancel")}</button><button className="primary" type="submit" disabled={busy || !doc || invalid}>
        {phase==="writing" ? t("正在导出…","Exporting…") : phase==="choosing" ? t("选择保存位置…","Choosing location…") : t("导出…","Export…")}</button></footer>
    </form>}
    {showPages && doc && total>0 && <DocumentPdfExportPages key={doc.id} doc={doc} studySetId={studySetId}
      initial={selection==="range"?range:""} annotated={selection==="annotated"} dismiss={()=>setShowPages(false)}
      apply={expression=>{setRange(expression);setSelection("range");setShowPages(false);setError("");}}/>}
  </dialog>;
}
