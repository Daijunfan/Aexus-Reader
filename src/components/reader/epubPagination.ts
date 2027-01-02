import { useLayoutEffect, useState } from "react";
import type { RefObject } from "react";
import type { ExcerptPageMargin } from "./ReaderExcerptMenu";
import { epubOffset,epubGlyph } from "./epubInkGeometry";
import type { ParsedEpub } from "../../types/aexus";
import { captureReflowAnchor, measureSpread, restoreReflowAnchor } from "./readerReflowAnchor";

export function scaleArticleImages(article: HTMLElement, zoom: number) {
  const style = getComputedStyle(article);
  const width = article.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
  const spread = style.columnCount === "2";
  const column = spread ? (width - parseFloat(style.columnGap)) / 2 : width;
  const height = spread ? parseFloat(style.getPropertyValue("--epub-content-height")) : 0;
  const sized: HTMLImageElement[] = [];
  for (const image of article.querySelectorAll("img")) {
    if (!(column > 0 && image.naturalWidth && image.naturalHeight)) {
      image.style.maxWidth = spread ? Math.min(1, zoom) * 100 + "%" : "100%";
      image.style.width = "";
      image.style.height = "auto";
      continue;
    }
    const ratio = image.naturalWidth / image.naturalHeight;
    const maxColumn = spread ? column * Math.min(1, zoom) : column;
    const fitted = Math.min(image.naturalWidth * zoom, maxColumn, height > 0 ? height * ratio : Infinity);
    image.style.maxWidth = "100%";
    image.style.width = fitted + "px";
    sized.push(image);
  }
  const widths = sized.map(image => parseFloat(getComputedStyle(image).width));
  sized.forEach((image, i) => {
    const w = widths[i];
    image.style.height = Number.isFinite(w) && w > 0 ? (w * image.naturalHeight / image.naturalWidth) + "px" : "auto";
  });
}

export function useEpubColumns(ref:RefObject<HTMLDivElement|null>,enabled:boolean,pageMargin:ExcerptPageMargin="none",layoutSig?:string){
  const [layout,setLayout]=useState({leaves:0,width:0,height:0,outer:0,gutter:0,verticalMargin:0,pageWidth:0,pageHeight:0,stride:0});
  useLayoutEffect(()=>{
    const surface=ref.current,port=surface?.closest<HTMLElement>(".ar-reader-scroll"),article=surface?.querySelector<HTMLElement>(".ar-reader-article");
    if(!enabled||!surface||!port||!article){setLayout(v=>v.leaves?{leaves:0,width:0,height:0,outer:0,gutter:0,verticalMargin:0,pageWidth:0,pageHeight:0,stride:0}:v);return;}
    let alive=true;
    function measure(){
      if(!alive||!surface||!port||!article)return;
      if(port.dataset.readerWheelZoom)return;
      const bounds=port.getBoundingClientRect(),width=bounds.width,height=bounds.height;
      if(width<=0||height<=0)return;
      surface.style.setProperty("--epub-port-width",width+"px");
      surface.style.setProperty("--epub-port-height",height+"px");
      const style=getComputedStyle(article);
      const outer=width>600?16:6,gutter=width>600?16:10,verticalMargin=height>400?12:4;
      const pageWidth=Math.max(100,(width-outer*2-gutter)/2),pageHeight=Math.max(80,height-verticalMargin*2);
      surface.style.setProperty("--epub-half-gutter",gutter/2+"px");
      surface.style.setProperty("--epub-seam-inset",6-verticalMargin+"px");
      const inset=Math.min(parseFloat(style.getPropertyValue("--ar-inline-inset"))||52,Math.max(16,pageWidth*.16));
      const requestedMargin=parseFloat(style.getPropertyValue("--ar-note-margin"))||0;
      const noteMargin=Math.min(requestedMargin,pageWidth*.35);
      const leftMargin=requestedMargin>0?noteMargin*(parseFloat(style.getPropertyValue("--ar-note-margin-left"))||0)/requestedMargin:0;
      const topMargin=parseFloat(style.getPropertyValue("--ar-note-margin-top"))||0;
      const bottomMargin=parseFloat(style.getPropertyValue("--ar-note-margin-bottom"))||0;
      const vertical=Math.min(parseFloat(style.getPropertyValue("--ar-block-inset"))||41.6,Math.max(16,pageHeight*.12));
      const leafWidth=pageWidth+gutter,stride=leafWidth*2;
      const column=pageWidth-inset*2-noteMargin;
      surface.toggleAttribute("data-narrow-columns",column<340);
      surface.style.setProperty("--epub-column-width",column+"px");
      surface.style.setProperty("--epub-column-gap",(inset*2+gutter+noteMargin)+"px");
      surface.style.setProperty("--epub-article-width",(pageWidth*2-inset*2+gutter-noteMargin)+"px");
      surface.style.setProperty("--epub-content-height",Math.max(80,pageHeight-vertical*2-topMargin-bottomMargin)+"px");
      surface.style.setProperty("--epub-text-left",(outer+inset+leftMargin)+"px");
      surface.style.setProperty("--epub-text-top",(verticalMargin+vertical+topMargin)+"px");
      if(article.querySelector("img"))scaleArticleImages(article,Number(style.getPropertyValue("--ar-zoom"))||1);
      const tables=Array.from(article.querySelectorAll("table"));
      const savedTables=tables.map(table=>({table,width:table.style.width,maxWidth:table.style.maxWidth}));
      for(const {table} of savedTables){
        table.style.removeProperty("--epub-table-fit");
        table.style.width="max-content";
        table.style.maxWidth="none";
      }
      const widths=savedTables.map(({table})=>{
        let maxRow=Math.max(table.scrollWidth,table.offsetWidth);
        for(const row of Array.from(table.rows)){
          const rw=Math.max(row.scrollWidth,row.offsetWidth);
          if(rw>maxRow)maxRow=rw;
        }
        return maxRow;
      });
      savedTables.forEach(({table,width:prevWidth,maxWidth:prevMaxWidth},i)=>{
        table.style.width=prevWidth;
        table.style.maxWidth=prevMaxWidth;
        const measured=widths[i];
        if(measured>column+.5 && column>0){
          const fit=Math.min(1,column/measured);
          table.style.setProperty("--epub-table-fit",String(fit));
        }
      });
      const leaves=measureSpread(article,stride);
      const maximum=(Math.ceil(leaves/2)-1)*stride;
      surface.style.setProperty("--epub-flow-width",(maximum+width)+"px");
      if(!port.dataset.readerWheelZoom&&port.scrollLeft>maximum)port.scrollLeft=maximum;
      setLayout(old=>old.leaves===leaves&&old.width===width&&old.height===height?old:{leaves,width,height,outer,gutter,verticalMargin,pageWidth,pageHeight,stride});
    }
    measure();const resize=new ResizeObserver(measure);resize.observe(port);resize.observe(article);
    const changes=new MutationObserver(measure);
    changes.observe(article,{childList:true,attributes:true,attributeFilter:["style"]});
    article.addEventListener("load",measure,true);void document.fonts.ready.then(measure);
    return()=>{alive=false;resize.disconnect();changes.disconnect();article.removeEventListener("load",measure,true);};
  },[enabled,ref,pageMargin,layoutSig]);
  return layout;
}
export function textPageAt(top:number, maximum:number, stride:number) {
  return top>=maximum-.5?Math.ceil(maximum/stride):Math.max(0,Math.floor(top/stride+.001));
}

function collectBoundaryRects(article: HTMLElement, bandTop: number, bandBottom: number, range: Range): DOMRect[] {
  const rects: DOMRect[] = [];
  const blocks = article.querySelectorAll<HTMLElement>("p,li,h1,h2,h3,h4,h5,h6,blockquote,pre,td,th,dt,dd,figcaption");
  const candidates: HTMLElement[] = blocks.length ? Array.from(blocks) : [article];
  for (const el of candidates) {
    const box = el.getBoundingClientRect();
    if (box.bottom < bandTop || box.top > bandBottom || box.height <= 0) continue;
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (!node.textContent?.trim()) continue;
      range.selectNodeContents(node);
      const lineRects = range.getClientRects();
      for (let i = 0; i < lineRects.length; i++) {
        const r = lineRects[i];
        if (r.height > 0 && r.bottom >= bandTop && r.top <= bandBottom) rects.push(r);
      }
    }
  }
  return rects;
}

export function useEpubSinglePageGuard(ref: RefObject<HTMLElement | null>, enabled: boolean, layoutSig?: string) {
  useLayoutEffect(() => {
    const article = ref.current;
    if (!enabled || !article) return;
    const port = article.closest<HTMLElement>(".ar-reader-scroll");
    const stack = article.closest<HTMLElement>(".ar-mode-single");
    if (!port || !stack || article.closest(".ar-epub-flow")) return;
    let raf = 0;
    let fallbackTimer = 0;
    const update = () => {
      if (raf) { cancelAnimationFrame(raf); raf = 0; }
      if (fallbackTimer) { window.clearTimeout(fallbackTimer); fallbackTimer = 0; }
      const portRect = port.getBoundingClientRect();
      if (portRect.height < 120) return;
      const computedLine = parseFloat(getComputedStyle(article).lineHeight);
      const maxMask = Math.max(68, Math.min(148, Number.isFinite(computedLine) ? Math.ceil(computedLine * 1.75) : 96));
      const safeTop = portRect.top + 20;
      const safeBottom = portRect.bottom - 14;
      const scrolled = port.scrollTop > 2;
      const atBottom = port.scrollHeight - port.clientHeight - port.scrollTop <= 2;
      let straddleTop: number | null = null;
      let topStraddleBottom: number | null = null;
      const range = document.createRange();
      if (scrolled) {
        for (const r of collectBoundaryRects(article, portRect.top - 4, portRect.top + maxMask, range)) {
          if (r.bottom > portRect.top && r.top < safeTop && r.bottom < portRect.top + maxMask) {
            topStraddleBottom = topStraddleBottom === null ? r.bottom : Math.max(topStraddleBottom, r.bottom);
          }
        }
      }
      if (!atBottom) {
        for (const r of collectBoundaryRects(article, portRect.bottom - maxMask - 4, portRect.bottom + 4, range)) {
          if (r.bottom > safeBottom && r.top < portRect.bottom && r.top > portRect.bottom - maxMask - 4) {
            straddleTop = straddleTop === null ? r.top : Math.min(straddleTop, r.top);
          }
        }
      }
      const topMask = scrolled
        ? (topStraddleBottom !== null ? Math.max(20, Math.min(maxMask, Math.ceil(topStraddleBottom - portRect.top) + 3)) : 20)
        : 0;
      const mask = atBottom
        ? 0
        : straddleTop !== null
          ? Math.max(14, Math.min(maxMask, Math.ceil(portRect.bottom - straddleTop) + 3))
          : 14;
      port.style.setProperty("--epub-single-top-mask", topMask + "px");
      port.style.setProperty("--epub-single-bottom-mask", mask + "px");
      port.dataset.epubSingleTopMask = String(topMask);
      port.dataset.epubSingleMask = String(mask);
    };
    const schedule = () => {
      if (document.hidden) { update(); return; }
      if (!raf) raf = requestAnimationFrame(update);
      if (!fallbackTimer) fallbackTimer = window.setTimeout(update, 32);
    };
    update();
    const ro = new ResizeObserver(schedule);
    ro.observe(port);
    ro.observe(article);
    port.addEventListener("scroll", schedule, { passive: true });
    void document.fonts.ready.then(schedule);
    return () => {
      if (raf) cancelAnimationFrame(raf);
      if (fallbackTimer) window.clearTimeout(fallbackTimer);
      ro.disconnect();
      port.removeEventListener("scroll", schedule);
      port.style.removeProperty("--epub-single-top-mask");
      port.style.removeProperty("--epub-single-bottom-mask");
      delete port.dataset.epubSingleTopMask;
      delete port.dataset.epubSingleMask;
    };
  }, [ref, enabled, layoutSig]);
}

export function epubViewport(port:HTMLElement){
  const spread=port.querySelector<HTMLElement>(".ar-epub-flow[data-epub-leaves]");
  if(spread){
    const pages=Math.max(1,Number(spread.dataset.epubLeaves)||1),stride=Math.max(1,Number(spread.dataset.epubStride)||port.clientWidth),views=Math.ceil(pages/2);
    const index=Math.max(0,Math.min(views-1,Math.round(port.scrollLeft/stride)));
    return {axis:"x" as const,pages,index:index*2,views,step:index,stride,maximum:Math.max(0,(views-1)*stride),fraction:views>1?index/(views-1):0};
  }
  const height=Math.max(1,port.clientHeight),maximum=Math.max(0,port.scrollHeight-height);
  const mask=Number(port.dataset.epubSingleMask)||0;
  const stride=Math.max(1,height-Math.max(mask?mask+6:0,Math.min(32,height*.08)));
  const pages=Math.ceil(maximum/stride)+1,index=textPageAt(port.scrollTop,maximum,stride);
  return {axis:"y" as const,pages,index,views:pages,step:index,stride,maximum,fraction:maximum?Math.max(0,Math.min(1,port.scrollTop/maximum)):0};
}

export async function stepEpubView(port: HTMLElement, direction: number, animate = false): Promise<boolean> {
  const v = epubViewport(port);
  if (v.axis === "x") {
    const next = v.step + direction;
    if (next < 0 || next >= v.views) return false;
    await scrollEpubView(port, next, animate);
    return true;
  }
  if (direction > 0 && port.scrollTop >= v.maximum - 1) return false;
  if (direction < 0 && port.scrollTop <= 1) return false;
  const mask = Number(port.dataset.epubSingleMask) || 0;
  const topMask = Number(port.dataset.epubSingleTopMask) || 0;
  const stepSize = mask || topMask
    ? Math.max(Math.min(port.clientHeight, 80), Math.round(port.clientHeight - topMask - mask))
    : v.stride;
  let target = Math.max(0, Math.min(v.maximum, Math.round(port.scrollTop + direction * stepSize)));
  if (direction < 0 && target <= topMask + 24) target = 0;
  if (direction > 0 && v.maximum - target <= 24) target = v.maximum;
  port.scrollTo({ top: target, behavior: "instant" });
  return true;
}
function chapterArticle(port:HTMLElement,page:number) {
  return port.querySelector<HTMLElement>('[data-reader-sheet="'+page+'"] .ar-epub-article');
}

export function readEpubPosition(port:HTMLElement,page:number,book:ParsedEpub) {
  const article=chapterArticle(port,page);
  if(!article)return;
  const view=port.getBoundingClientRect(),bounds=article.getBoundingClientRect();
  const spread=!!article.closest(".ar-epub-flow");
  const isLastChapter=page>=book.chapters.length-1;
  let fraction:number;
  if(spread){
    const vp=epubViewport(port);
    fraction=vp.views<=1&&isLastChapter?1:vp.fraction;
  } else {
    const maxScroll=bounds.height-port.clientHeight;
    fraction=maxScroll<=1?(isLastChapter?1:0):Math.max(0,Math.min(1,(view.top-bounds.top)/maxScroll));
  }
  const anchor=captureReflowAnchor(port,page,{spread});
  const offset=anchor?.page===page&&anchor.marker instanceof Range?epubOffset(article,anchor.marker):undefined;
  let total=0,read=0;
  book.chapters.forEach((chapter,i)=>{
    const length=Math.max(1,chapter.plainText.length);
    total+=length;if(i<=page)read+=length*(i===page?fraction:1);
  });
  return {offset,progress:read/Math.max(1,total)};
}

export function restoreEpubPosition(port:HTMLElement,page:number,offset:number){
  const article=chapterArticle(port,page);
  if(!article)return;
  const point=epubGlyph(article,offset);
  if(!point)return;
  restoreReflowAnchor(port,article.closest(".ar-epub-flow")?{kind:"spread",page,marker:point.range}:
    {kind:"line",page,marker:point.range,targetY:0});
}

const spreadTurns = new WeakMap<HTMLElement, { outgoing: HTMLElement; layers: Animation[] }>();

export function cancelEpubSpreadTurn(port: HTMLElement) {
  const turn = spreadTurns.get(port);
  if (!turn) return;
  spreadTurns.delete(port);
  turn.outgoing.remove();
  turn.layers.forEach(layer => layer.cancel());
}

export async function scrollEpubView(port:HTMLElement,index:number,animate=false){
  const v=epubViewport(port),position=Math.min(v.maximum,Math.max(0,index)*v.stride);
  if (v.axis === "y") {
    port.scrollTo({top:position,behavior:"instant"});
    return;
  }
  const previous = port.scrollLeft, parent = port.parentElement, width = port.clientWidth;
  cancelEpubSpreadTurn(port);
  if (!animate || document.hidden || !parent || !width || Math.abs(previous - position) < 1 || matchMedia("(prefers-reduced-motion: reduce)").matches) {
    port.scrollTo({left:position,top:0,behavior:"instant"});
    return;
  }

  // EPUBNativeSpreadView pushes the entire outgoing spread while the newly
  // committed spread enters from the other side, even for a nonadjacent seek.
  const outgoing = port.cloneNode(true) as HTMLElement;
  outgoing.classList.replace("ar-reader-scroll", "ar-epub-turn-outgoing");
  outgoing.inert = true;
  outgoing.setAttribute("aria-hidden", "true");
  outgoing.removeAttribute("tabindex");
  for (const element of outgoing.querySelectorAll("[id],[data-reader-sheet],[data-page-index],[data-excerpt-id],[data-epub-leaf],[data-control-id]")) {
    for (const name of ["id", "data-reader-sheet", "data-page-index", "data-excerpt-id", "data-epub-leaf", "data-control-id"]) {
      element.removeAttribute(name);
    }
  }
  parent.append(outgoing);
  outgoing.scrollTo({left:previous,top:0,behavior:"instant"});
  port.scrollTo({left:position,top:0,behavior:"instant"});

  const offset = position > previous ? width : -width;
  const timing = { duration: 160, easing: "cubic-bezier(0.22, 1, 0.36, 1)" };
  const layers = [
    outgoing.animate([{ transform: "translateX(0)" }, { transform: `translateX(${-offset}px)` }], timing),
    port.animate([{ transform: `translateX(${offset}px)` }, { transform: "translateX(0)" }], timing),
  ];
  spreadTurns.set(port, { outgoing, layers });
  let finishTimer: number | undefined;
  try {
    // A background WKWebView can pause its compositor while CLI commands keep running.
    await Promise.race([
      Promise.all(layers.map(layer => layer.finished)),
      new Promise<void>(resolve => { finishTimer = window.setTimeout(resolve, timing.duration + 50); }),
    ]);
  } catch (error) {
    if (!(error instanceof DOMException && error.name === "AbortError")) throw error;
  } finally {
    window.clearTimeout(finishTimer);
    if (spreadTurns.get(port)?.outgoing === outgoing) cancelEpubSpreadTurn(port);
  }
}

export function scrollToEpubAnchor(port: HTMLElement, page: number, frag: string, spread: boolean, onDone: () => void) {
  const tryScroll = () => {
    const article = port.querySelector<HTMLElement>('[data-reader-sheet="' + page + '"] .ar-reader-article');
    if (!article) return false;
    const target = article.querySelector<HTMLElement>("#" + CSS.escape("reader-anchor-" + frag));
    if (!target) { onDone(); return true; }
    if (spread) {
      const flow = article.closest<HTMLElement>(".ar-epub-flow");
      if (!flow || !(Number(flow.dataset.epubLeaves) > 0) || !(Number(flow.dataset.epubStride) > 0)) return false;
      const view = epubViewport(port);
      const x = target.getBoundingClientRect().left - port.getBoundingClientRect().left + port.scrollLeft;
      void scrollEpubView(port, Math.max(0, Math.floor(x / Math.max(1, view.stride))));
    } else {
      target.scrollIntoView({ block: "start", inline: "nearest" });
    }
    onDone();
    return true;
  };
  if (tryScroll()) return;
  const observer = new MutationObserver(() => { if (tryScroll()) observer.disconnect(); });
  observer.observe(port, { childList: true, subtree: true, attributes: true, attributeFilter: ["data-epub-leaves", "data-epub-stride"] });
  return () => observer.disconnect();
}
