import { useText } from "../../store/i18n";
import { useEffect, useId, useRef, useState, type ReactNode, type MouseEvent } from "react";
import { Check, FileText, MoreHorizontal, Pin } from "lucide-react";
import { api } from "../../api/tauri";
import type { LibraryKind } from "./librarySnapshots";
import type { AexusDocument } from "../../types/aexus";

export const formatName: Record<AexusDocument["format"], string> = {
  pdf: "PDF", epub: "EPUB", markdown: "MD", image: "图像", media: "媒体"
};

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

interface CoverPreview { failed?: boolean; url?: string; text?: string; heading?: string }
const cached = new Map<string, CoverPreview>();
let coverGeneration = 0;

export function invalidateDocumentCovers(documentIds: ReadonlySet<string>): void {
  coverGeneration++;
  for (const key of cached.keys()) {
    const [documentId] = JSON.parse(key) as [string];
    if (documentIds.has(documentId)) cached.delete(key);
  }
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
  const cleaned = content.split(/\r\n?|\n/).map(line => line.trim()
    .replace(/^(?:[#>*-]\s*)+/, "")
    .replace(/\*\*|[\x60$\u007b\u007d]/g, "")
    .replace(/\\([a-zA-Z]+|.)/g, (_match, token:string) => Object.hasOwn(previewMathSymbols, token) ? previewMathSymbols[token] : token)
  ).filter(line => line && line !== title).join("\n");
  return Array.from(cleaned || title).slice(0, 280).join("");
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

function CoverArt({ doc, preview }: { doc:AexusDocument; preview?:CoverPreview }) {
  if (preview?.url) return <img alt="" src={preview.url}/>;
  if (doc.format === "epub") return <span className="al-bound-epub"><i/><b/></span>;
  if (preview?.text) return <MarkdownCover title={sourceTitle(doc,preview.heading)} excerpt={preview.text}/>;
  return <span className="al-binding"><FileText size={16}/>{doc.title}</span>;
}

export function DocumentCover({ doc, onTitle }: { doc: AexusDocument; onTitle?: (name:string) => void }) {
  const element = useRef<HTMLSpanElement>(null);
  const cacheKey = JSON.stringify([doc.id, doc.coverImagePath, doc.filePath, doc.updatedAt]);
  const [preview, setPreview] = useState(cached.get(cacheKey));
  useEffect(() => {
    if (preview?.heading && onTitle) onTitle(preview.heading);
  }, [preview, onTitle]);
  useEffect(() => {
    const hit = cached.get(cacheKey);
    setPreview(hit);
    if (hit) return;
    let active = true;
    const generation = coverGeneration;
    const observer = new IntersectionObserver(entries => {
      if (!entries.some(entry => entry.isIntersecting)) return;
      observer.disconnect();
      async function read(): Promise<CoverPreview> {
        let url: string | undefined;
        if (doc.coverImagePath && doc.format !== "markdown") {
          try { url = await api.readMediaBase64(doc.coverImagePath); } catch { /* Fall through to the managed source. */ }
        }
        if (doc.format === "epub") {
          const publication = await api.getEpubContent(doc.id).catch(() => undefined);
          return { url, heading:publication?.title?.trim() };
        }
        if (url) return { url };
        if (doc.format === "pdf") {
          const page = await api.renderPdfPage(doc.id, 0, 0.45, "lightWhite");
          return { url: "data:image/png;base64," + page.pngBase64 };
        }
        if (doc.format === "markdown") {
          const content = await api.getMarkdownContent(doc.id);
          const heading = content.match(/^\s{0,3}#\s+(.+?)\s*#*\s*$/m)?.[1]?.trim();
          const text = markdownCoverExcerpt(content,sourceTitle(doc,heading));
          return { heading, text };
        }
        if (doc.format === "image" && doc.fileSize <= 4_000_000) return { url: await api.readMediaBase64(doc.filePath) };
        return {};
      }
      void read().then(result => {
        if (!active || generation !== coverGeneration) return;
        if (cached.size >= 100) { const first = cached.keys().next().value; if (first !== undefined) cached.delete(first); }
        cached.set(cacheKey, result);
        setPreview(result);
      }).catch(() => { if (active) setPreview({failed:true}); });
    }, { rootMargin: "128px" });
    if (element.current) observer.observe(element.current);
    return () => { active = false; observer.disconnect(); };
  }, [cacheKey, doc.id, doc.format, doc.coverImagePath, doc.filePath, doc.fileSize]);
  return <span ref={element} data-cover-ready={preview === undefined ? "pending" : preview.failed ? "failed" : "ready"} className={"al-cover al-cover-" + doc.format} aria-hidden="true"><CoverArt doc={doc} preview={preview}/></span>;
}

interface ShelfProps {
  title: string; subtitle?: string; badge?: string; pageCount?: number; pinned?: boolean;
  kind?: LibraryKind; itemID?: string; selected?: boolean; onOpen: (event:MouseEvent<HTMLButtonElement>) => void; onMenu: (e: MouseEvent<HTMLButtonElement | HTMLElement>) => void;
  children: ReactNode; draggableId?: string; moreControlId?: string; openControlId?: string;
}
export function ShelfItem({ title, subtitle, badge, pageCount, pinned, selected, kind, itemID, onOpen, onMenu, children, draggableId, moreControlId, openControlId }: ShelfProps) {
  const t = useText();
  const displayTitle = title.replace(/_/g,"\u200B_");
  // Keep short Chinese endings together as in the native two-line shelf caption.
  const ending = kind === "document" ? displayTitle.match(/\p{Script=Han}{3}$/u)?.[0] : undefined;
  return <article className={"al-card" + (selected ? " al-selected" : "")} onContextMenu={e => { e.preventDefault(); onMenu(e); }}
    draggable={!!draggableId} onDragStart={e => { if (draggableId) { e.dataTransfer.setData("application/x-aexus-document", draggableId); e.dataTransfer.effectAllowed = "move"; } }}>
    <button type="button" data-control-id={openControlId} data-library-kind={kind} data-library-id={itemID} className="al-card-open" onClick={onOpen} title={title} aria-label={title} aria-pressed={selected}>
      <span className="al-cover-stage">{children}</span>
      {badge && <span className="al-format" data-format={badge}>{badge}</span>}
      {pageCount !== undefined && <span className="al-pages">{pageCount}</span>}
      {selected && <span className="al-selected-check"><Check size={12}/></span>}
      <span className="al-card-title">{ending ? <>{displayTitle.slice(0,-ending.length)}<span className="al-title-ending">{ending}</span></> : displayTitle}</span><span className="al-card-meta">{pinned && <Pin size={10}/>} {subtitle}</span>
    </button>
    <button data-control-id={moreControlId} className="al-card-more" aria-label={t("更多操作","More actions") + " · " + title} aria-haspopup="menu" onClick={onMenu}><MoreHorizontal size={15}/></button>
  </article>;
}

export function DocumentShelfItem({ doc, ...props }: { doc: AexusDocument } & Omit<ShelfProps,"children"|"title">) {
  const [heading, setHeading] = useState<string>();
  return <ShelfItem {...props} moreControlId={"reader.library.doc.more." + doc.id} title={sourceTitle(doc,heading)}>
    <DocumentCover doc={doc} onTitle={setHeading}/>
  </ShelfItem>;
}
