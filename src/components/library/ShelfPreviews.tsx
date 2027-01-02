import { memo, useCallback, useEffect, useId, useMemo, useRef, useState, type ComponentProps, type CSSProperties } from "react";
import { api, type LibraryPreviewNode, type LibraryStudyPreview } from "../../api/tauri";
import { HIGHLIGHT_PALETTE, type AexusDocument, type Flashcard, type StudySet } from "../../types/aexus";
import { darkBands, lightBands } from "../../types/cardBands";
import { useText } from "../../store/i18n";
import { LibraryGlyph } from "./LibraryGlyph";
import { ShelfTableCells } from "./StudyShelfTable";
import { DocumentCover, ShelfItem, useShelfPreview } from "./ShelfItem";

type Result = LibraryStudyPreview | Error | undefined;
type Watch = { id: string; publish: (value: Result) => void; visible: boolean };

// One observer and one IPC batch per group entering the viewport. Offscreen
// components release their nodes; the small cache belongs to this shelf revision.
export class StudyPreviewBatch {
  constructor(private readonly includeNodes:boolean) {}
  private observer?: IntersectionObserver;
  private watches = new Map<Element, Watch>();
  private cached = new Map<string, LibraryStudyPreview>();
  private pending = new Set<string>();

  observe(element: Element, id: string, publish: Watch["publish"]) {
    this.observer ??= new IntersectionObserver(entries => {
      const needed = new Set<string>();
      for (const { target, isIntersecting } of entries) {
        const watch = this.watches.get(target);
        if (!watch || watch.visible === isIntersecting) continue;
        watch.visible = isIntersecting;
        const hit = isIntersecting ? this.cached.get(watch.id) : undefined;
        watch.publish(hit);
        if (isIntersecting && !hit && !this.pending.has(watch.id)) needed.add(watch.id);
      }
      if (needed.size) void this.read([...needed]);
    }, { rootMargin: "64px" });
    this.watches.set(element, { id, publish, visible: false });
    this.observer.observe(element);
    return () => {
      this.watches.delete(element);
      this.observer?.unobserve(element);
      if (!this.watches.size) { this.observer?.disconnect(); this.observer = undefined; }
    };
  }

  private async read(ids: string[]) {
    const requested = new Set(ids);
    for (const id of ids) this.pending.add(id);
    let result: Record<string, LibraryStudyPreview> = {};
    let failure: Error | undefined;
    try { result = await api.libraryStudyPreviews(ids,this.includeNodes); }
    catch (error) { failure = new Error(String(error)); }
    for (const id of ids) {
      this.pending.delete(id);
      if (Object.hasOwn(result, id)) this.cached.set(id, result[id]);
    }
    for (const { visible, id, publish } of this.watches.values()) {
      if (visible && requested.has(id)) publish(this.cached.get(id) ?? failure ?? new Error("Missing study preview"));
    }
    while (this.cached.size > 64) this.cached.delete(this.cached.keys().next().value!);
  }
}

function pigments(index: number): CSSProperties {
  const swatch = HIGHLIGHT_PALETTE[index] ?? HIGHLIGHT_PALETTE[0];
  return { "--mini-light": lightBands[swatch.index], "--mini-dark": darkBands[swatch.index],
    "--mini-border": swatch.cardHeader, "--mini-base": swatch.base } as CSSProperties;
}

function plainText(value: string) {
  return value.replace(/\{\{(?:c\d+::)?([^{}:]+?)(?:::[^{}]*)?\}\}/gi,"$1")
    .replace(/==([^=\n]+)==/g,"$1").replace(/<span\b[^>]*class=["'][^"']*\bcloze\b[^"']*["'][^>]*>([^<>]*)<\/span>/gi,"$1");
}

const MindmapCover = memo(function MindmapCover({ nodes, width }: {nodes: LibraryPreviewNode[]; width: number}) {
  const height = 92;
  const rects = useMemo(() => {
    const valid = nodes.filter(n => [n.x,n.y,n.width,n.height].every(Number.isFinite) && n.width > 0 && n.height > 0);
    const rects = new Map<string, {node: LibraryPreviewNode; x:number; y:number; w:number; h:number}>();
    if (!valid.length) return rects;
    const left = Math.min(...valid.map(n => n.x)), top = Math.min(...valid.map(n => n.y));
    const w = Math.max(1, Math.max(...valid.map(n => n.x + n.width)) - left);
    const h = Math.max(1, Math.max(...valid.map(n => n.y + n.height)) - top);
    const scale = Math.min((width - 5) / w, (height - 5) / h);
    for (const node of valid) rects.set(node.id, {node, x:(width-w*scale)/2+(node.x-left)*scale,
      y:(height-h*scale)/2+(node.y-top)*scale, w:Math.max(2,node.width*scale), h:Math.max(2,node.height*scale)});
    return rects;
  }, [nodes,width]);
  const boxes = [...rects.values()];
  return <svg className="al-mini-map" viewBox={`0 0 ${width} ${height}`} aria-hidden="true">
    {boxes.map(({node,x,y,h}) => {
      const parent = node.parentID && rects.get(node.parentID);
      if (!parent) return null;
      const start = parent.x + parent.w, mid = (start+x)/2, y1 = parent.y+parent.h/2, y2 = y+h/2;
      return <path key={node.id} d={`M${start} ${y1} C${mid} ${y1} ${mid} ${y2} ${x} ${y2}`} fill="none" stroke="var(--default-branch-wire)" strokeWidth=".45" opacity=".7"/>;
    })}
    {boxes.map(({node,x,y,w,h}) => {
      const band = Math.max(2,Math.min(8,h*.26));
      return <svg key={node.id} x={x} y={y} width={w} height={h} style={pigments(node.colorIndex)}>
        <rect width={w} height={h} rx={Math.min(1.6,w*.04)} fill="var(--card-bg)"/>
        <rect width={w} height={band} fill="var(--mini-band)"/>
        <text x="1" y={band*.78} fontSize={Math.max(1.8,Math.min(5,band*.65))}>{plainText(node.title)}</text>
        {h > band+3 && <foreignObject x="1" y={band+1} width={Math.max(1,w-2)} height={h-band-2}>
          <span className="al-mini-body" style={{fontSize:Math.max(1.6,Math.min(4.5,w*.07))}}>{plainText(node.bodyText)}</span>
        </foreignObject>}
        <rect x=".2" y=".2" width={w-.4} height={h-.4} rx={Math.min(1.6,w*.04)} fill="none" stroke="var(--mini-border)" strokeWidth=".4" opacity=".6"/>
      </svg>;
    })}
  </svg>;
});

function NotebookCover() {
  const id = useId();
  return <svg className="al-notebook-cover" viewBox="0 0 138 176" aria-hidden="true">
    <defs><linearGradient id={id} x2="0" y2="1" gradientUnits="objectBoundingBox">
      <stop stopColor="var(--accent)" stopOpacity="var(--spiral-top,.46)"/>
      <stop offset="1" stopColor="var(--accent)" stopOpacity="var(--spiral-bottom,.34)"/>
    </linearGradient></defs>
    <rect x="6" width="130" height="176" rx="3" fill="var(--card-bg)"/>
    <rect x="6" width="130" height="176" rx="3" fill={`url(#${id})`}/>
    <path d="M6 0h8v176H6z" fill="var(--primary-text)" opacity=".12"/>
    {Array.from({length:13},(_,i)=><rect key={i} y={7+i*13} width="13" height="3" rx="1" fill="var(--secondary-text)" opacity=".72"/>)}
    <path d="M38 26h72v24H38zM78 128h32v8H78zM78 144h32v8H78z" fill="var(--on-accent)" opacity=".26"/>
  </svg>;
}


type StudyShelfProps = Omit<ComponentProps<typeof ShelfItem>,"children"|"title"> & {
  study:StudySet; linked:AexusDocument[]; folder?:string; rows:boolean; batch:StudyPreviewBatch; summary?:LibraryStudyPreview;
};

export function StudyShelfItem({study,linked,folder,rows,batch,summary,...item}:StudyShelfProps) {
  const t=useText(), element=useRef<HTMLSpanElement>(null);
  const [loaded,setLoaded]=useState<{batch:StudyPreviewBatch;id:string;value:Result}>();
  useEffect(()=>{
    if(!element.current || rows && summary) return;
    return batch.observe(element.current,study.id,value=>setLoaded({batch,id:study.id,value}));
  },[batch,study.id,rows,summary]);
  const result=loaded?.batch===batch && loaded.id===study.id ? loaded.value : undefined;
  const counts=rows && summary ? summary : result instanceof Error ? undefined : result;
  const doc=linked[0], nodes=rows ? undefined : counts?.nodes;
  const docsLabel=t(linked.length+" 份文档",`${linked.length} ${linked.length===1?"document":"documents"}`);
  const nodesLabel=counts && t(counts.nodeCount+" 节点",`${counts.nodeCount} ${counts.nodeCount===1?"node":"nodes"}`);
  const excerptLabel=counts && t(counts.excerptCount+" 条摘录",`${counts.excerptCount} ${counts.excerptCount===1?"excerpt":"excerpts"}`);
  const metric=[docsLabel,counts && t(counts.nodeCount+" 张卡片",`${counts.nodeCount} ${counts.nodeCount===1?"map card":"map cards"}`)].filter(Boolean).join(" · ");
  const dueLabel=counts && t(counts.dueCount+" 待复习",counts.dueCount+" due");
  const reviewLabel=counts && (counts.dueCount>0 ? dueLabel : counts.flashcardCount>0
    ? t(counts.flashcardCount+" 卡就绪",`${counts.flashcardCount} ${counts.flashcardCount===1?"card":"cards"} ready`) : t("未建卡","No review cards"));
  const description=[docsLabel,nodesLabel,excerptLabel,dueLabel].filter(Boolean).join(" · ");
  const totalBytes=rows ? linked.reduce((sum,document)=>sum+document.fileSize,0) : 0;
  const columns=rows && <ShelfTableCells folder={folder ?? t("根目录","Root")} tags={study.tags}
    count={nodesLabel} review={reviewLabel} due={Boolean(counts?.dueCount)} bytes={totalBytes || undefined} date={study.updatedAt}/>;
  return <ShelfItem {...item} kind="study" title={study.title} pinned={study.isPinned} description={description}
    subtitle={rows?metric:folder ?? study.tags[0]} rowColumns={columns}>
    <span ref={element} className={"al-contact"+(doc && nodes?.length ? " al-contact-split" : "")}
      data-cover-ready={counts ? "ready" : result instanceof Error ? "failed" : "pending"} title={result instanceof Error ? result.message : undefined}>
      {doc && <DocumentCover doc={doc}/>}
      {!!nodes?.length && <MindmapCover nodes={nodes} width={doc ? 172*.56-3 : 172}/>}
      {!doc && (rows || nodes?.length===0) && <NotebookCover/>}
      {result instanceof Error && <small className="al-preview-error">{t("预览读取失败","Preview unavailable")}</small>}
    </span>
  </ShelfItem>;
}

function CardThumbnail({ card }: { card: Flashcard }) {
  const path=card.imagePath;
  const read=useCallback(async()=>({url:path ? await api.readMediaBase64(path) : undefined}),[path]);
  const {element,preview}=useShelfPreview(path ? JSON.stringify([null,path]) : null,read);
  const image=preview?.url;
  return <span ref={element} className="al-mini-card" style={pigments(card.colorIndex)}
    data-cover-ready={path && !preview ? "pending" : preview?.failed ? "failed" : "ready"}>
    <b>{card.frontTitle.trim() || card.frontPrompt}</b>
    {image ? <img src={image} alt=""/> : <span>{card.backContent.trim() || card.frontPrompt}</span>}
  </span>;
}

export function DeckCover({cards,doc,compact}:{cards:Flashcard[];doc?:AexusDocument;compact:boolean}) {
  const t = useText();
  if (!cards.length) return doc ? <span className="al-deck-document"><DocumentCover doc={doc}/></span>
    : <span className="al-deck-empty"><LibraryGlyph name="review" size={26}/>{t("暂无卡片","No cards")}</span>;
  const count = compact ? 1 : cards.slice(0,3).some(card=>card.imagePath) ? 2 : 3;
  return <span className="al-deck-preview" data-preview-count={count}>{cards.slice(0,count).map(card=><CardThumbnail key={card.id} card={card}/>)}</span>;
}
