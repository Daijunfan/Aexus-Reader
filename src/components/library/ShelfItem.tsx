import { useText } from "../../store/i18n";
import { memo, useCallback, useEffect, useId, useRef, useState, type ReactNode, type MouseEvent } from "react";
import { isTauri } from "@tauri-apps/api/core";
import { Check, FileText, Pin, Play } from "lucide-react";
import { api } from "../../api/tauri";
import { handleNativeDocumentPointerDown, wasNativeDragClickSuppressed } from "../../store/nativeFileDrag";
import { usePdfTileUrl } from "../../api/pdfRaster";
import { LibraryGlyph } from "./LibraryGlyph";
import { readerIconLineWidth } from "../common/readerIconMetrics";
import type { LibraryKind } from "./librarySnapshots";
import type { AexusDocument, PdfRenderedTile } from "../../types/aexus";
import { invalidateDocumentCovers, watchDocumentCover, type CoverPreview } from "./libraryCoverCache";
import { isTxtDocument } from "./libraryFiltering";

export { invalidateDocumentCovers };

export const formatName: Record<AexusDocument["format"], string> = {
  pdf: "PDF", epub: "EPUB", markdown: "MD", image: "图像", media: "媒体"
};

export function documentFormatBadge(doc: AexusDocument, mediaLabel: string): string {
  if (doc.format === "image") return "IMG";
  if (doc.format === "media") return mediaLabel;
  if (isTxtDocument(doc)) return "TXT";
  return formatName[doc.format];
}

export function FolderCover() {
  const gradient = useId();
  return <svg className="al-folder-cover" aria-hidden="true" viewBox="0 0 160 148">
    <defs><linearGradient id={gradient} x1="0" y1="0" x2="0" y2="1" gradientUnits="objectBoundingBox">
      <stop offset="0" stopColor="var(--folder-cover-front-top)"/>
      <stop offset="1" stopColor="var(--folder-cover-front-bottom)"/>
    </linearGradient></defs>
    <path fill="var(--folder-cover-back)" d="M9 0h141l-5 64H14z"/>
    <g fill="var(--library-folder-mid-paper)">
      <path opacity=".65" d="M23 12h114l6 53H17z"/>
      <path opacity=".82" d="M20 18h120l3 47H17z"/>
      <path d="M17 26h126v39H17z"/>
    </g>
    <path fill={"url(#" + gradient + ")"} d="M0 36h63l12 12h85l-7 100H7z"/>
    <path fill="var(--folder-cover-mouth)" d="M0 36h63l12 12h85l-.6 8H.8z"/>
  </svg>;
}

const coverListeners=new Map<Element,(visible:boolean)=>void>();
let coverObserver:IntersectionObserver | undefined;

/** The snapshot owner calls this only after checking the current clipped viewport. */
export function activateShelfPreview(element:Element): void {
  coverListeners.get(element)?.(true);
}

export function useShelfPreview(key:string|null,read:()=>Promise<CoverPreview>) {
  const element=useRef<HTMLSpanElement>(null);
  const [loaded,setLoaded]=useState<{key:string;value:CoverPreview}>();
  useEffect(()=>{
    const target=element.current;
    if(!target || !key) return;
    let unsubscribe: (() => void) | undefined;
    let visible:boolean | undefined;
    coverObserver ??= new IntersectionObserver(entries=>{
      for(const entry of entries) coverListeners.get(entry.target)?.(entry.isIntersecting);
    },{rootMargin:"128px"});
    coverListeners.set(target,nextVisible=>{
      if(visible===nextVisible) return;
      visible=nextVisible;
      unsubscribe?.();
      unsubscribe = undefined;
      if (!visible) { setLoaded(undefined); return; }
      unsubscribe = watchDocumentCover(key, read, value => setLoaded({key, value}));
    });
    coverObserver.observe(target);
    return ()=>{
      unsubscribe?.();coverListeners.delete(target);coverObserver?.unobserve(target);
      if(!coverListeners.size) {coverObserver?.disconnect();coverObserver=undefined;}
    };
  },[key,read]);
  return {element,preview:loaded && loaded.key===key ? loaded.value : undefined};
}

function sourceTitle(doc: AexusDocument, embedded?: string): string {
  if (!embedded) return doc.title;
  const filename = (doc.originalFilePath || doc.filePath).split(/[\\\\/]/).pop() ?? "";
  const stem = filename.replace(/\.[^.]+$/, "");
  return doc.title === stem || !doc.title ? embedded : doc.title;
}

const previewMathSymbols: Record<string,string> = {
  "%":"%", "_":"_", cong:"≅", dashv:"⊣", circ:"∘", hookrightarrow:"↪", leftarrow:"←",
  rightarrow:"→", implies:"⇒", cdot:"·", times:"×", approx:"≈", le:"≤", ge:"≥", neq:"≠",
  to:"→", land:"∧", lor:"∨", neg:"¬", top:"⊤", inf:"inf", in:"∈",
  mathcal:"", mathbb:"", mathrm:"", mathbf:"", operatorname:"", text:"", left:"", right:"", frac:""
};

function markdownCoverExcerpt(content:string, title:string): string {
  const excerpt: string[] = [];
  for (const [raw] of content.matchAll(/[^\r\n]+/g)) {
    const line = raw.trim()
      .replace(/^(?:[#>*-]\s*)+/, "")
      .replace(/\*\*|[\x60$\u007b\u007d]/g, "")
      .replace(/\\([a-zA-Z]+|.)/g, (_match, token:string) => Object.hasOwn(previewMathSymbols, token) ? previewMathSymbols[token] : token);
    if (!line || line === title) continue;
    if (excerpt.length) excerpt.push("\n");
    for (const character of line) {
      if (excerpt.length === 280) return excerpt.join("");
      excerpt.push(character);
    }
    if (excerpt.length === 280) break;
  }
  return excerpt.length ? excerpt.join("") : Array.from(title).slice(0,280).join("");
}

function MarkdownCover({ title, excerpt }: { title:string; excerpt:string }) {
  return <svg className="al-markdown-preview" viewBox="0 0 160 220" preserveAspectRatio="xMidYMid meet" aria-hidden="true">
    <rect width="160" height="220" fill="#fff"/>
    <foreignObject x="14" y="18" width="134" height="34">
      <div className="al-markdown-heading">{title}</div>
    </foreignObject>
    <path d="M14 57h132" stroke="#e4e4e4" strokeOpacity=".75" strokeWidth=".5"/>
    <foreignObject x="14" y="64" width="134" height="138">
      <div className="al-markdown-excerpt">{excerpt}</div>
    </foreignObject>
    <text x="80" y="214" fontSize="6.5" textAnchor="middle" fill="#747378" opacity=".65">1</text>
  </svg>;
}

function BoundPaperCover() {
  const id = useId();
  return <svg className="al-bound-epub" viewBox="0 0 132 180" preserveAspectRatio="none" aria-hidden="true">
    <defs><linearGradient id={id} x1="0" y1="0" x2="0" y2="180" gradientUnits="userSpaceOnUse">
      <stop stopColor="var(--virtual-cover-top)"/><stop offset="1" stopColor="var(--virtual-cover-bottom)"/>
    </linearGradient></defs>
    <rect y="2" width="132" height="178" fill={`url(#${id})`}/>
    <rect y="2" width="26" height="178" fill="var(--virtual-cover-spine)"/>
    <rect x="125" y="2" width="7" height="178" fill="var(--primary-text)" opacity=".07"/>
    <rect x="106" width="8" height="180" fill="var(--accent)"/>
    <path d="M40 47H106 M60 131H92 M60 149H92" fill="none" stroke="var(--virtual-cover-spine)" strokeOpacity=".8" strokeWidth="1.5"/>
  </svg>;
}

function PdfCoverImage({tile}: {tile:PdfRenderedTile}) {
  const url = usePdfTileUrl(tile);
  return url ? <img alt="" src={url} draggable={false}/> : null;
}

function CoverArt({ doc, preview }: { doc:AexusDocument; preview?:CoverPreview }) {
  if (preview?.tile) return <PdfCoverImage tile={preview.tile}/>;
  if (preview?.url) return <img alt="" src={preview.url} draggable={false}/>;
  if (doc.format === "epub") return <BoundPaperCover/>;
  if (preview?.text) return <MarkdownCover title={sourceTitle(doc,preview.heading)} excerpt={preview.text}/>;
  return <span className="al-binding"><FileText size={16}/>{doc.title}</span>;
}

export const DocumentCover = memo(function DocumentCover({ doc }: { doc: AexusDocument }) {
  const cacheKey=JSON.stringify([doc.id,doc.coverImagePath,doc.filePath,doc.updatedAt]);
  const read=useCallback(async ():Promise<CoverPreview>=>{
    let url: string | undefined;
    if (doc.coverImagePath && doc.format !== "markdown") {
      try { url = await api.readMediaBase64(doc.coverImagePath); } catch { /* Fall through to the managed source. */ }
    }
    if (doc.format === "epub" || url) return { url };
    if (doc.format === "pdf") {
      const tile = await api.renderPdfPage(doc.id, 0, 0.45, "lightWhite", true);
      return { tile };
    }
    if (doc.format === "markdown") {
      const content = await api.getMarkdownContent(doc.id);
      const heading = content.match(/^\s{0,3}#\s+(.+?)\s*#*\s*$/m)?.[1]?.trim();
      const text = markdownCoverExcerpt(content,sourceTitle(doc,heading));
      return { heading, text };
    }
    if (doc.format === "image" && doc.fileSize <= 4_000_000) return { url: await api.readMediaBase64(doc.filePath) };
    return {};
  },[cacheKey,doc.format,doc.fileSize,doc.title]);
  const {element,preview}=useShelfPreview(cacheKey,read);
  return <span ref={element} data-cover-ready={preview === undefined ? "pending" : preview.failed ? "failed" : "ready"} className={"al-cover al-cover-" + doc.format} aria-hidden="true"><CoverArt doc={doc} preview={preview}/></span>;
});

interface ShelfProps {
  title: string; subtitle?: string; badge?: string; pageCount?: number; pinned?: boolean;
  kind?: LibraryKind; itemID?: string; selected?: boolean; onOpen: (event:MouseEvent<HTMLButtonElement>) => void; onMenu: (e: MouseEvent<HTMLButtonElement | HTMLElement>) => void;
  children: ReactNode; rowColumns?: ReactNode; draggableId?: string; nativeDragIds?: () => string[]; moreControlId?: string; openControlId?: string;
  batchMode?: boolean; description?: string; due?: number; onPlay?: () => void; onToggle?: () => void;
}
export function ShelfItem({ title, subtitle, badge, pageCount, pinned, selected, kind, itemID, onOpen, onMenu, children, rowColumns, draggableId, nativeDragIds, moreControlId, openControlId, batchMode, description, due, onPlay, onToggle }: ShelfProps) {
  const t = useText();
  const displayTitle = title.replace(/_/g,"\u200B_");
  const folderRow = (kind ?? "folder") === "folder" && !!rowColumns;
  const usesNativeDrag = Boolean(nativeDragIds && isTauri());
  // Keep short Chinese endings together as in the native two-line shelf caption.
  const ending = kind === "document" ? displayTitle.match(/\p{Script=Han}{3}$/u)?.[0] : undefined;
  return <article data-shelf-kind={kind ?? "folder"} className={"al-card" + (selected ? " al-selected" : "")} onContextMenu={e => { e.preventDefault(); onMenu(e); }}
    draggable={usesNativeDrag ? false : !!draggableId}
    onPointerDown={usesNativeDrag && nativeDragIds ? e => handleNativeDocumentPointerDown(e, nativeDragIds) : undefined}
    onDragStart={usesNativeDrag ? e => e.preventDefault() : e => { if (draggableId) { e.dataTransfer.setData("application/x-aexus-document", draggableId); e.dataTransfer.effectAllowed = "move"; } }}>
    <button type="button" data-control-id={openControlId} data-library-kind={kind} data-library-id={itemID} className="al-card-open" onClick={e => { if (wasNativeDragClickSuppressed()) { e.preventDefault(); return; } onOpen(e); }} title={description ? title+" · "+description : title} aria-label={title} aria-description={description} aria-pressed={selected}>
      <span className="al-card-name"><span className="al-cover-stage">{children}</span>
        <span className="al-card-title">{ending ? <>{displayTitle.slice(0,-ending.length)}<span className="al-title-ending">{ending}</span></> : displayTitle}</span><span className="al-card-meta">{subtitle && <span className="al-card-meta-text">{subtitle}</span>}{pinned && <Pin className="al-card-pin" size={10} fill="currentColor" color="var(--status-warning)" aria-label={t("已置顶", "Pinned")}/>}</span></span>
      {badge && !(batchMode || selected) && <span className="al-format" data-format={badge}>{badge}</span>}
      {pageCount !== undefined && <span className="al-pages">{pageCount}</span>}
      {rowColumns}
    </button>
    {((due ?? 0)>0 || batchMode || selected) && <span className="al-card-marks">
      {(due ?? 0)>0 && <span className="al-due">{due}</span>}
      {(batchMode || selected) && <button type="button" className="al-selection" aria-pressed={!!selected}
        aria-label={t(selected?"取消选择":"选择",selected?"Deselect":"Select")+" · "+title} onClick={onToggle}>{selected && <Check size={12}/>}</button>}
    </span>}
    {onPlay && <button type="button" className="al-card-play" onClick={onPlay} aria-label={t("开始复习","Start review")+" · "+title}><Play size={16}/></button>}
    <button type="button" data-control-id={folderRow ? undefined : moreControlId} data-library-action={folderRow ? "open-folder" : undefined} className="al-card-more"
      aria-label={t(folderRow ? "打开文件夹" : "更多操作",folderRow ? "Open folder" : "More actions") + " · " + title}
      aria-haspopup={folderRow ? undefined : "menu"} onClick={folderRow ? onOpen : onMenu}>{folderRow ?
        <svg width={12.5} height={12.5} viewBox="0 0 100 100" fill="none" stroke="currentColor" strokeWidth={readerIconLineWidth(12.5) * 100 / 12.5}
          strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false"><path d="M36 20L68 50L36 80"/></svg> : <LibraryGlyph name="more" size={14.5}/>}</button>
  </article>;
}

export function DocumentShelfItem({ doc, ...props }: { doc: AexusDocument } & Omit<ShelfProps,"children"|"title">) {
  return <ShelfItem {...props} moreControlId={"reader.library.doc.more." + doc.id} title={doc.title}>
    <DocumentCover doc={doc}/>
  </ShelfItem>;
}
