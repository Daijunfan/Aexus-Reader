import { useEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { DocumentReaderPane, supportedReaderTools } from "../reader/DocumentReaderPane";
import { BookOpen, ChevronLeft, ChevronRight, ExternalLink, Files, Minus, Plus, X } from "lucide-react";
import { convertFileSrc } from "@tauri-apps/api/core";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, CodableRect, Excerpt, Flashcard, ReaderToolMode, Topic } from "../../types/aexus";
import { ReaderArticle } from "../reader/ReaderArticle";
import { pageRect } from "../reader/pageGeometry";
import { RichText, useResource, type Translate } from "./ReviewContent";

export type Perspective = "card" | "map" | "document" | "dual";

function PdfSource({ docId, page, zoom, rects, t }: { docId: string; page: number; zoom: number; rects: CodableRect[]; t: Translate }) {
  const theme = useAexusStore(s => s.theme);
  const tile = useResource(useMemo(() => () => api.renderPdfPage(docId, page, Math.min(2.5, 1.4 * zoom), theme), [docId, page, zoom, theme]));
  if (!tile?.data) return <p className="rv-message">{tile?.error ?? t("正在载入原文…", "Loading source…")}</p>;
  const data = tile.data;
  return <div className="rv-pdf" style={{ width: zoom * 100 + "%" }}>
    <img alt={t("原文第 ", "Source page ") + (page + 1)} src={"data:image/png;base64," + data.pngBase64} />
    {rects.map((r, i) => { const c = pageRect(r, data.pageWidthPt, data.pageHeightPt); return <i key={i} aria-hidden="true" style={{ left: c.x * 100 + "%", top: c.y * 100 + "%", width: c.width * 100 + "%", height: c.height * 100 + "%" }} />; })}
  </div>;
}

function BookSource({ doc, page, zoom, excerpt, card, navigate, t, revision }: { revision:number; doc: AexusDocument; page: number; zoom: number; excerpt?: Excerpt; card: Flashcard; navigate: (page: number) => void; t: Translate }) {
  const text = useResource(useMemo(() => doc.format === "markdown" ? () => api.getMarkdownContent(doc.id) : null, [doc.id,doc.format,revision]));
  const epub = useResource(useMemo(() => doc.format === "epub" ? () => api.getEpubContent(doc.id) : null, [doc.id,doc.format,revision]));
  const anchor = useRef<string | undefined>(undefined);
  const article = useRef<HTMLDivElement>(null);
  const jump = (id: string) => article.current?.querySelector("#"+CSS.escape("reader-anchor-"+id))?.scrollIntoView({block:"nearest"});
  useEffect(() => { if(anchor.current){jump(anchor.current);anchor.current=undefined;} },[page]);
  if (doc.format === "pdf") {
    const rects = page === (excerpt?.pageIndex ?? card.pageIndex ?? 0) ? excerpt?.rects.length ? excerpt.rects : card.highlightRect ? [card.highlightRect] : [] : [];
    return <PdfSource key={revision} docId={doc.id} page={page} zoom={zoom} rects={rects} t={t} />;
  }
  if (doc.format === "image") return <img className="rv-image" src={convertFileSrc(doc.filePath)} alt={doc.title} style={{ width: zoom * 100 + "%" }} />;
  if (doc.format === "media") {
    const anchor = excerpt?.mediaRange;
    const Player = doc.mediaInfo?.hasVideo === false ? "audio" : "video";
    return <Player controls preload="metadata" style={{ width: "100%" }} src={convertFileSrc(doc.filePath)}
      onLoadedMetadata={e => { if (anchor) e.currentTarget.currentTime = anchor.startMs / 1000; }}
      onPlay={e => { if (anchor && (e.currentTarget.currentTime < anchor.startMs / 1000 || e.currentTarget.currentTime >= anchor.endMs / 1000)) e.currentTarget.currentTime = anchor.startMs / 1000; }}
      onTimeUpdate={e => { if (anchor && !e.currentTarget.paused && e.currentTarget.currentTime >= anchor.endMs / 1000) e.currentTarget.pause(); }} />;
  }
  const error = text?.error || epub?.error;
  const chapter = epub?.data?.chapters[page];
  const source = chapter?.html || chapter?.plainText || text?.data;
  if (error || source === undefined) return <p>{error ?? (epub?.data ? t("章节不存在","Chapter unavailable") : t("正在载入原文…","Loading source…"))}</p>;
  return <div className="rv-source-text" ref={article}><ReaderArticle source={source} markdown={doc.format === "markdown"} fontSize={12 * zoom} lineHeight={1.55} chapters={epub?.data?.chapters} index={page}
    onNavigate={(index,id) => { if(index === page){if(id)jump(id);return;} anchor.current = id; navigate(index); }} /></div>;
}

function hasTopic(roots: Topic[], id?: string | null) {
  const todo = [...roots];
  while (todo.length) { const n = todo.pop()!; if (n.id === id || (id && n.foreignID === id)) return true; todo.push(...n.children); }
  return false;
}

function MapSource({ card, t, revision }: { revision:number; card: Flashcard; t: Translate }) {
  const theme = useAexusStore(s => s.theme);
  const setRoute = useAexusStore(s => s.setRoute);
  const result = useResource(useMemo(() => async () => {
    const { workbook } = await api.getStudyWorkbook(card.studySetID);
    const sheet = workbook.sheets.find(s => hasTopic([s.root, ...s.floating], card.sourceNodeID)) ?? workbook.sheets[0];
    if (!sheet) throw new Error(t("该学习集没有工作表", "This study has no sheets"));
    return { sheet, layout: await api.computeMindmapLayout(sheet, theme === "darkBlack" || theme === "softGray") };
  }, [card.studySetID, card.sourceNodeID, theme, t, revision]));
  const [selection, setSelection] = useState(card.sourceNodeID);
  if (!result?.data) return <p className="rv-message">{result?.error ?? t("正在载入脑图…", "Loading map…")}</p>;
  const { sheet, layout: l } = result.data;
  const viewBox = [l.boundsMinX - 14, l.boundsMinY - 14, Math.max(1, l.boundsMaxX - l.boundsMinX + 28), Math.max(1, l.boundsMaxY - l.boundsMinY + 28)].join(" ");
  const selected = l.nodes.find(n => n.id === selection);
  return <section className="rv-map"><strong>{sheet.title}</strong><svg viewBox={viewBox} aria-label={sheet.title}>
    {l.boundaries.map(b => <rect key={b.id} x={b.x} y={b.y} width={b.width} height={b.height} rx={8} fill={b.fillColor} stroke={b.borderColor} strokeWidth={b.borderWidth} />)}
    {l.edges.map(e => <polyline key={e.fromId + ":" + e.toId} points={e.points.map(p => [p.x,p.y].join(",")).join(" ")} fill="none" stroke={e.color} strokeWidth={e.width} />)}
    {l.relationships.map(r => <path key={r.id} d={["M",r.p0.x,r.p0.y,"C",r.c1.x,r.c1.y,r.c2.x,r.c2.y,r.p3.x,r.p3.y].join(" ")} stroke={r.lineColor} fill="none" />)}
    {l.nodes.map(n => <g key={n.id} role="button" aria-label={n.title} tabIndex={0} onClick={() => setSelection(n.id)} onKeyDown={e => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); e.stopPropagation(); setSelection(n.id); } }}>
      <rect x={n.x} y={n.y} width={n.width} height={n.height} rx={5} fill={n.effectiveFill} stroke={selection === n.id ? "var(--accent)" : n.effectiveBorder} strokeWidth={selection === n.id ? 3 : 1} />
      <text x={n.x + n.width / 2} y={n.y + n.height / 2} dominantBaseline="middle" textAnchor="middle" fill={n.effectiveText} fontSize={Math.min(n.fontSize, n.width / Math.max(1,n.title.length))}>{n.title}</text>
    </g>)}</svg>{selected && <p>{selected.title}<br />{selected.notesPreview}</p>}
    <button onClick={() => setRoute({ kind: "study", studySetId: card.studySetID, initialDocId: card.documentID ?? undefined, initialPage: card.pageIndex ?? undefined })}>{t("打开学习集", "Open study")} <ExternalLink size={12}/></button>
  </section>;
}

function OriginalBook({ doc, card, excerpt, close, t }: { doc: AexusDocument; card: Flashcard; excerpt?: Excerpt; close: () => void; t: Translate }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [tool, setTool] = useState<ReaderToolMode>("hand");
  const [color, setColor] = useState(card.colorIndex);
  const [target] = useState(() => ({
    pageIndex: excerpt?.pageIndex ?? card.pageIndex ?? 0,
    excerptId: excerpt?.id ?? card.sourceExcerptID ?? undefined,
    rects: excerpt?.rects.length ? excerpt.rects : card.highlightRect ? [card.highlightRect] : [],
    mediaRange: excerpt?.mediaRange ?? undefined,
    nonce: Date.now()
  }));
  useEffect(() => {
    const el = dialog.current, prior = document.activeElement;
    el?.showModal();
    return () => { el?.close(); if(prior instanceof HTMLElement && prior.isConnected) prior.focus({preventScroll:true}); };
  }, []);
  const labels: Partial<Record<ReaderToolMode,string>> = { hand:t("浏览","Browse"), selectText:t("划词摘录","Text excerpt"), rectExcerpt:t("矩形摘录","Area excerpt"), lassoExcerpt:t("套索摘录","Lasso excerpt"), extendNote:t("扩展笔记","Extended note"), pen:t("画笔","Pen"), highlighter:t("荧光笔","Highlighter"), eraser:t("橡皮","Eraser"), ocrBox:"OCR" };
  const options = supportedReaderTools(doc.format);
  return createPortal(<dialog ref={dialog} className="rv-original" aria-modal="true" aria-label={doc.title}
    onCancel={e => { e.preventDefault(); if (!dialog.current?.querySelector('[role="dialog"],[role="menu"]')) close(); }}>
    <header data-tauri-drag-region><button autoFocus onClick={close}><ChevronLeft size={14}/>{t("返回当前复习卡","Back to review card")}</button>
      <strong data-tauri-drag-region>{doc.title}</strong>
      {options.length > 0 && <select aria-label={t("阅读工具","Reading tool")} value={tool} onChange={e=>setTool(e.target.value as ReaderToolMode)}>{options.map(id=><option key={id} value={id}>{labels[id] ?? id}</option>)}</select>}
    </header>
    <DocumentReaderPane document={doc} studySetId={card.studySetID} initialPage={target.pageIndex} jumpRequest={target}
      toolMode={tool} activeColorIndex={color} onSelectColor={setColor}
      onDocumentUpdated={() => { const state=useAexusStore.getState(); void state.refreshLibrary().catch(e=>state.showToast(String(e))); }}/>
  </dialog>,document.body);
}

export function ReviewSource({ card, perspective, close, t, revision }: { revision:number; card: Flashcard; perspective: Perspective; close: () => void; t: Translate }) {
  const documents = useAexusStore(s => s.documents);
  const [originalOpen, setOriginalOpen] = useState(false);
  const sourcePanel = useRef<HTMLElement>(null);
  const excerptResult = useResource(useMemo(() => card.sourceExcerptID ? async () => (await api.listExcerpts(card.studySetID, card.documentID)).find(e => e.id === card.sourceExcerptID) ?? null : null, [card.studySetID, card.documentID, card.sourceExcerptID,revision]));
  const excerpt = excerptResult?.data ?? undefined;
  const doc = documents.find(d => d.id === (excerpt?.documentID ?? card.documentID));
  const anchor = excerpt?.pageIndex ?? card.pageIndex ?? 0;
  const [offset, setOffset] = useState(0);
  const [zoom, setZoom] = useState(1);
  const page = Math.min(Math.max(0, (doc?.pageCount ?? 1) - 1), Math.max(0, anchor + offset));
  const go = () => { sourcePanel.current?.querySelectorAll("audio,video").forEach(el => (el as HTMLMediaElement).pause()); setOriginalOpen(true); };
  const book = perspective === "document" || perspective === "dual";
  return <aside ref={sourcePanel} className="rv-source" data-source-card={card.id} data-source-perspective={perspective}>
    <header><Files size={14} /><strong>{({ card: t("来源卡片","Source card"), map: t("关联脑图","Linked map"), document: t("原文对照","Original source"), dual: t("双栏对照","Side by side") })[perspective]}</strong>{doc && <button disabled={!!card.sourceExcerptID && !excerptResult} title={t("打开原书","Open original book")} onClick={go}><ExternalLink size={14}/></button>}<button aria-label={t("关闭对照","Close context")} onClick={close}><X size={15}/></button></header>
    {book && doc && <nav><BookOpen size={13}/><span title={doc.title}>{doc.title}</span><button disabled={page <= 0} onClick={() => setOffset(page - 1 - anchor)}><ChevronLeft size={13}/></button><b>p.{page + 1}/{Math.max(1,doc.pageCount)}</b><button disabled={page + 1 >= doc.pageCount} onClick={() => setOffset(page + 1 - anchor)}><ChevronRight size={13}/></button>
      {doc.format !== "media" && <><button title={t("缩小","Zoom out")} disabled={zoom <= .5} onClick={() => setZoom(Math.max(.5,zoom - .25))}><Minus size={12}/></button><button onClick={() => setZoom(1)}>{zoom === 1 ? t("适宽","Fit") : Math.round(zoom * 100) + "%"}</button><button title={t("放大","Zoom in")} disabled={zoom >= 3} onClick={() => setZoom(Math.min(3,zoom + .25))}><Plus size={12}/></button></>}</nav>}
    {excerptResult?.error && <p role="alert">{excerptResult.error}</p>}
    {(perspective === "map" || perspective === "dual") && <MapSource revision={revision} card={card} t={t} />}
    {book && <div className="rv-source-scroll"><div className="rv-source-page">{doc ? <BookSource revision={revision} card={card} doc={doc} page={page} zoom={zoom} excerpt={excerpt} navigate={p=>setOffset(p-anchor)} t={t} /> : <p>{t("此卡片没有可打开的原文文档","No source document is linked to this card")}</p>}</div></div>}
    {perspective === "card" && <article className="rv-source-card"><strong>{card.frontTitle}</strong><p><RichText text={excerpt?.text || excerpt?.ocrText || card.frontPrompt} /></p>{excerpt?.commentText && <p>{excerpt.commentText}</p>}<small>{(excerpt?.tags ?? card.tags).map(tag => "#" + tag).join("  ")}</small></article>}
    {doc && <footer><span>{t("卡片来自","Card source")} p.{anchor + 1}</span><button disabled={!!card.sourceExcerptID && !excerptResult} onClick={go}>{t("查看原书","Open source")} <ExternalLink size={12}/></button></footer>}
    {originalOpen && doc && <OriginalBook card={card} doc={doc} excerpt={excerpt} close={() => setOriginalOpen(false)} t={t}/>}
  </aside>;
}
