import { scaleArticleImages, useEpubSinglePageGuard } from "./epubPagination";
import type { CSSProperties } from "react";
import { useEffect, useLayoutEffect, useMemo, useRef } from "react";
import { marked } from "marked";
import { appendProtectedMathNodes, protectMarkdownMath, restoreProtectedMathRaw, type ProtectedMarkdownMath } from "./markdownMath";
import { acquireEpubAssetUrl } from "../../api/epubAssetCache";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { openSafeExternalUrl, parseSafeDocumentExternalUrl } from "../../utils/externalUrl";
import { alignEpubBaselines, epubFaces, epubLineHeight } from "./epubTextMetrics";
import { markdownHeadingText } from "./readerToc";
import type { ParsedEpub } from "../../types/aexus";

const MAX_EPUB_CONCURRENT_FETCH = 6;

let lastMarkdownSource = "";
let lastMarkdownVisible = "";
/** Extracts cached visible text from Markdown (excluding base64 image data URIs and invisible link destinations). */
export function markdownVisibleText(source: string, plainText = false): string {
  if (plainText) return source;
  if (source === lastMarkdownSource) return lastMarkdownVisible;
  // Strip massive inline data URIs before parsing so multi-MB embedded images never stall search.
  const stripped = source.replace(/data:image\/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=]+/gi, "");
  const html = marked.parse(stripped, { async: false });
  const tpl = document.createElement("template");
  tpl.innerHTML = typeof html === "string" ? html : "";
  const visible = tpl.content.textContent ?? "";
  lastMarkdownSource = source;
  lastMarkdownVisible = visible;
  return visible;
}

const allowed = new Set("p div span article section header footer main aside blockquote h1 h2 h3 h4 h5 h6 br hr strong b em i s del ins sup sub small u pre code ol ul li dl dt dd table thead tbody tfoot tr th td caption figure figcaption img a ruby rt kbd mark".split(" "));
export function articleHTML(source: string, markdown: boolean) {
  let protectedMath: ProtectedMarkdownMath | undefined;
  let html: string;
  if (markdown) {
    protectedMath = protectMarkdownMath(source);
    const parsed = marked.parse(protectedMath.text, { async: false });
    html = typeof parsed === "string" ? parsed : "";
  } else {
    html = source;
  }
  // Imported books can contain active content. Build a new tree using only reading elements.
  const inert=document.createElement("template"); inert.innerHTML=html;
  const root=document.createElement("div");
  function copy(from:Node,to:Node) {
    if(from.nodeType===Node.TEXT_NODE){
      const value=from.textContent||"";
      if((to as Element).closest?.("pre,code")){to.appendChild(document.createTextNode(restoreProtectedMathRaw(value,protectedMath)));return;}
      appendProtectedMathNodes(value,to,protectedMath);return;
    }
    if(!(from instanceof Element))return;
    const tag=from.localName.toLowerCase();
    if(markdown && tag==="input" && from.getAttribute("type")?.toLowerCase()==="checkbox"){
      const checked=from.hasAttribute("checked");
      const box=document.createElement("span");
      box.className="ar-task-box";
      box.dataset.checked=checked?"true":"false";
      box.setAttribute("role","img");
      box.setAttribute("aria-label",checked?"checked":"unchecked");
      if(to instanceof Element && to.localName==="li")to.setAttribute("data-task-item","true");
      to.appendChild(box);
      return;
    }
    if(["script","style","iframe","object","embed","form","svg","math","link","meta","base"].includes(tag))return;
    const out=allowed.has(tag)?document.createElement(tag):null;
    if(out){
      if(from.id)out.id="reader-anchor-"+from.id;
      if(tag==="img"){
        const src=from.getAttribute("src")||"";
        if(/^data:image\/(?:png|jpeg|gif|webp);base64,/i.test(src))out.setAttribute("src",src);
        const epubAsset=from.getAttribute("data-aexus-epub-asset");
        if(epubAsset)out.setAttribute("data-aexus-epub-asset",epubAsset);
        out.setAttribute("alt",restoreProtectedMathRaw(from.getAttribute("alt")||"",protectedMath));
      }
      if(tag==="a"&&!markdown){const chapter=from.getAttribute("data-aexus-chapter");if(chapter&&/^\d+$/.test(chapter)){out.dataset.readerChapter=chapter;const fragment=from.getAttribute("data-aexus-fragment");if(fragment)out.dataset.readerFragment=fragment;}}
      if(tag==="a"){
        out.setAttribute("draggable","false");
        const href=from.getAttribute("href");
        const externalUrl=href?parseSafeDocumentExternalUrl(href):null;
        if(externalUrl){
          out.setAttribute("href",externalUrl);
          out.dataset.externalHref=externalUrl;
          out.setAttribute("title",externalUrl);
          out.setAttribute("rel","noopener noreferrer");
        } else if(href && !/^[a-z][a-z0-9+.-]*:|^\/\//i.test(href)){
          out.setAttribute("href","#");
          out.dataset.readerHref=href;
        }
      }
      for(const attr of ["rowspan","colspan","start"])if(/^\d{1,3}$/.test(from.getAttribute(attr)||""))out.setAttribute(attr,from.getAttribute(attr)!);
      to.appendChild(out);
    }
    from.childNodes.forEach(child=>copy(child,out??to));
  }
  inert.content.childNodes.forEach(child=>copy(child,root));
  // EPUB blockquotes often contain inline text directly. Give that text a line
  // box so native leading and paragraph metrics also apply to those quotes.
  if(!markdown) for(const quote of root.querySelectorAll("blockquote")) {
    if(!Array.from(quote.children).some(child=>/^(P|DIV|SECTION|BLOCKQUOTE|UL|OL|TABLE|PRE|H[1-6])$/.test(child.tagName))) {
      const paragraph=document.createElement("p");while(quote.firstChild)paragraph.append(quote.firstChild);quote.append(paragraph);
    }
  }
  if(!markdown) for(const paragraph of root.querySelectorAll("p,li")) {
    const text=paragraph.textContent??"";
    if(/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u.test(text)&&/[A-Za-z]/.test(text)) paragraph.setAttribute("data-reader-mixed-script","true");
  }
  if(markdown){
    const seen=new Map<string,number>();
    for(const heading of root.querySelectorAll("h1,h2,h3,h4,h5,h6")){
      if(heading.id)continue;
      const slug=markdownHeadingText(heading).trim().toLowerCase().replace(/\s/g,"-").replace(/[^\p{L}\p{N}_-]/gu,"");
      const count=seen.get(slug)??0;
      seen.set(slug,count+1);
      heading.id="reader-anchor-"+slug+(count?"-"+count:"");
    }
  }
  return root.innerHTML;
}
function anchorID(fragment?:string){
  if(!fragment)return undefined;
  try{return decodeURIComponent(fragment);}catch{return fragment;}
}
export function ReaderArticle({source,markdown,documentId,plainText=false,smartCrop=false,mode,layoutSig,zoom=1,fontSize,lineHeight,family="system",margin,paragraphSpacing=.6,justified=false,linksInteractive=true,chapters,index,onNavigate,onError}:{source:string;markdown:boolean;documentId?:string;plainText?:boolean;smartCrop?:boolean;mode?:string;layoutSig?:string;zoom?:number;fontSize:number;lineHeight:number;family?:string;margin?:number;paragraphSpacing?:number;justified?:boolean;linksInteractive?:boolean;chapters?:ParsedEpub["chapters"];index:number;onNavigate:(index:number,anchor?:string)=>void;onError?:(error:unknown)=>void}){
  const t=useText();
  const article=useRef<HTMLElement>(null);
  const html=useMemo(()=>plainText?"":articleHTML(source,markdown),[source,markdown,plainText]);
  const markup=useMemo(()=>({__html:html}),[html]);
  useEffect(()=>{
    if(markdown||plainText||!documentId||!article.current)return;
    let alive=true;
    const releases:(()=>void)[]=[];
    const boundImgs:HTMLImageElement[]=[];
    const imgs=Array.from(article.current.querySelectorAll<HTMLImageElement>("img[data-aexus-epub-asset]"))
      .filter(img=>Boolean(img.getAttribute("data-aexus-epub-asset")) && !img.getAttribute("src"));
    if(!imgs.length)return;
    const queued=new Set<HTMLImageElement>();
    const attempts=new Map<HTMLImageElement,number>();
    const retryTimers=new Set<number>();
    const pending:HTMLImageElement[]=[];
    let activeCount=0;
    let observer:IntersectionObserver|null=null;
    const pump=()=>{
      while(alive && activeCount<MAX_EPUB_CONCURRENT_FETCH && pending.length){
        const img=pending.shift()!;
        const assetPath=img.getAttribute("data-aexus-epub-asset");
        if(!assetPath||img.getAttribute("src")||!img.isConnected)continue;
        activeCount++;
        void acquireEpubAssetUrl(useAexusStore.getState().dbPath,documentId,assetPath).then(lease=>{
          if(alive&&img.isConnected){
            observer?.unobserve(img);
            releases.push(lease.release);
            boundImgs.push(img);
            img.setAttribute("src",lease.url);
          } else {
            lease.release();
          }
        }).catch(()=>{
          queued.delete(img);
          const tries=(attempts.get(img)??0)+1;
          attempts.set(img,tries);
          if(alive && img.isConnected && tries<3){
            if(observer){
              observer.unobserve(img);
              observer.observe(img);
            } else {
              const id=window.setTimeout(()=>{retryTimers.delete(id);if(alive&&img.isConnected)enqueue(img);},400*tries);
              retryTimers.add(id);
            }
          } else {
            observer?.unobserve(img);
          }
        }).finally(()=>{
          activeCount--;
          if(alive)pump();
        });
      }
    };
    const enqueue=(img:HTMLImageElement,front=false)=>{
      if(queued.has(img)||img.getAttribute("src")||(attempts.get(img)??0)>=3)return;
      queued.add(img);
      if(front)pending.unshift(img);
      else pending.push(img);
      pump();
    };
    if(typeof IntersectionObserver==="function" && imgs.length>MAX_EPUB_CONCURRENT_FETCH*2){
      observer=new IntersectionObserver(entries=>{
        for(const entry of entries){
          if(!entry.isIntersecting)continue;
          const img=entry.target as HTMLImageElement;
          enqueue(img,true);
        }
      },{rootMargin:"600px 600px"});
      for(const img of imgs)observer.observe(img);
    } else {
      for(const img of imgs)enqueue(img);
    }
    return()=>{
      alive=false;
      observer?.disconnect();
      for(const id of retryTimers)window.clearTimeout(id);
      retryTimers.clear();
      pending.length=0;
      for(const img of boundImgs){
        if(img.getAttribute("src")?.startsWith("blob:"))img.removeAttribute("src");
      }
      for(const release of releases)release();
    };
  },[html,markdown,plainText,documentId]);
  const inset=Math.max(16,Math.min(smartCrop?26:100,margin??52));
  // TextKit's default 16 pt system font has an 18 pt line fragment before its
  // user line-spacing multiplier. Keep that baseline separate from CSS font size.
  const style={"--ar-zoom":zoom,fontSize,lineHeight:markdown?lineHeight:lineHeight*epubLineHeight,fontFamily:epubFaces[family]??epubFaces.system,textAlign:justified?"var(--epub-align,justify)":"start",
    "--ar-text-size":fontSize+"px","--ar-inline-inset":inset+"px","--ar-block-inset":Math.max(24,Math.min(56,inset*.8))+"px","--ar-paragraph-spacing":Math.max(0,Math.min(2,paragraphSpacing))+"em","--ar-paragraph-space-px":fontSize*Math.max(0,Math.min(2,paragraphSpacing))+"px"} as CSSProperties;
  useLayoutEffect(()=>{
    if(markdown)return;
    let alive=true;
    const align=()=>{if(alive&&article.current&&!article.current.closest('[data-reader-wheel-zoom="preview"]'))alignEpubBaselines(article.current,fontSize,lineHeight,family);};
    align();void document.fonts.ready.then(align);return()=>{alive=false;};
  },[html,markdown,fontSize,lineHeight,family]);
  useEpubSinglePageGuard(article,!plainText&&mode==="single",layoutSig??[mode,zoom,fontSize,lineHeight,family,margin].join("|"));
  useLayoutEffect(()=>{
    const el=article.current;
    if(!el||!el.querySelector("img"))return;
    const fit=()=>scaleArticleImages(el,zoom);
    fit();
    el.addEventListener("load",fit,true);
    const sizes=new ResizeObserver(fit);
    sizes.observe(el);
    return()=>{sizes.disconnect();el.removeEventListener("load",fit,true);};
  },[html,zoom]);
  if(plainText)return <article ref={article} className="ar-reader-article" style={{...style,whiteSpace:"pre-wrap",textAlign:"start",tabSize:4}}>{source}</article>;
  return <article ref={article} className={"ar-reader-article"+(markdown?"":" ar-epub-article")} style={style} onClick={e=>{
    const anchorEl=(e.target as Element).closest<HTMLElement>("a");
    if(!anchorEl)return;
    e.preventDefault();
    if(!linksInteractive)return;
    if(window.getSelection()?.toString().trim())return;
    if(anchorEl.dataset.externalHref){
      e.stopPropagation();
      void openSafeExternalUrl(anchorEl.dataset.externalHref).catch(err=>onError?.(err));
      return;
    }
    if(!anchorEl.dataset.readerHref)return;
    const link=anchorEl;
    const target=link.dataset.readerChapter;if(target!==undefined&&chapters){const section=Number(target);if(Number.isSafeInteger(section)&&section>=0&&section<chapters.length)onNavigate(section,anchorID(link.dataset.readerFragment));return;}
    const href=link.dataset.readerHref!,separator=href.indexOf("#");
    const path=separator<0?href:href.slice(0,separator),anchor=separator<0?undefined:anchorID(href.slice(separator+1));
    const base=chapters?.[index]?.href??"";
    const absolute=(p:string,from="")=>new URL(p,new URL(from,"https://reader.invalid/")).pathname;
    let next=index;
    if(path && chapters)next=chapters.findIndex(c=>absolute(c.href)===absolute(path,base) || c.href===path);
    if(markdown && path){
      useAexusStore.getState().showToast(t(`无法打开相对链接：${href}`,`Cannot open relative link: ${href}`));
      return;
    }
    if(markdown&&anchor){
      const headings=e.currentTarget.querySelectorAll("h1,h2,h3,h4,h5,h6");
      const name=anchor.toLowerCase();
      const match=Array.from(headings).find(h=>h.id==="reader-anchor-"+name||markdownHeadingText(h).trim().toLowerCase()===name||(h.textContent??"").trim().toLowerCase()===name);
      if(match){onNavigate(index,match.id.slice("reader-anchor-".length));return;}
    }
    if(next>=0)onNavigate(next,anchor);
  }} dangerouslySetInnerHTML={markup}/>;
}
