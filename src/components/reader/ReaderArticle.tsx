import { scaleArticleImages } from "./epubPagination";
import type { CSSProperties } from "react";
import { useEffect, useLayoutEffect, useMemo, useRef } from "react";
import { marked } from "marked";
import katex from "katex";
import "katex/dist/katex.min.css";
import { acquireEpubAssetUrl } from "../../api/epubAssetCache";
import { useAexusStore } from "../../store/useAexusStore";
import { alignEpubBaselines, epubFaces, epubLineHeight } from "./epubTextMetrics";
import { composeMarkdownCodeFontFamily, composeMarkdownFontFamily, MARKDOWN_CJK_FONT_KEY, MARKDOWN_CODE_FONT_KEY, MARKDOWN_FALLBACK_FONT_KEY, MARKDOWN_LATIN_FONT_KEY } from "./markdownTypography";
import { protectMarkdownMath, splitProtectedMathText, type ProtectedMathToken } from "./markdownMath";
import type { ParsedEpub } from "../../types/aexus";

const MAX_EPUB_CONCURRENT_FETCH = 6;

/** Delimiter-aware inline/display math splitter that rejects ordinary currency spans like "$10 and $20". */
function appendTextWithMath(value: string, to: Node) {
  if (!value.includes("$")) { to.appendChild(document.createTextNode(value)); return; }
  let i = 0, plain = "";
  const flushPlain = () => { if (plain) { to.appendChild(document.createTextNode(plain)); plain = ""; } };
  const isWordChar = (ch: string | undefined) => !!ch && /[A-Za-z0-9]/.test(ch);
  while (i < value.length) {
    if (value[i] === "\\" && value[i + 1] === "$") {
      plain += "$"; i += 2; continue;
    }
    if (value[i] !== "$") { plain += value[i++]; continue; }
    // Display math: $$...$$
    if (value[i + 1] === "$") {
      const close = value.indexOf("$$", i + 2);
      if (close > i + 2) {
        const body = value.slice(i + 2, close);
        flushPlain();
        const math = document.createElement("span");
        math.dataset.readerMathSource = value.slice(i, close + 2);
        katex.render(body, math, { displayMode: true, throwOnError: false, trust: false });
        to.appendChild(math);
        i = close + 2;
        continue;
      }
      plain += "$$"; i += 2; continue;
    }
    // Inline math: $...$
    const prev = i > 0 ? value[i - 1] : undefined;
    const next = value[i + 1];
    if (!next || /\s/.test(next) || isWordChar(prev)) {
      plain += value[i++]; continue;
    }
    let close = -1;
    for (let j = i + 1; j < value.length; j++) {
      if (value[j] === "\n") break;
      if (value[j] === "\\" && j + 1 < value.length) { j++; continue; }
      if (value[j] === "$") { close = j; break; }
    }
    if (close > i + 1) {
      const body = value.slice(i + 1, close);
      const after = value[close + 1];
      const looksLikeCurrency = /^\d[\d,.]*\s/.test(body) && !/[\\^_=+\-*/<>(){}[\]]/.test(body);
      if (!/\s/.test(body[body.length - 1]) && !/\d/.test(after ?? "") && !looksLikeCurrency) {
        flushPlain();
        const math = document.createElement("span");
        math.dataset.readerMathSource = value.slice(i, close + 1);
        katex.render(body, math, { displayMode: false, throwOnError: false, trust: false });
        to.appendChild(math);
        i = close + 1;
        continue;
      }
    }
    plain += value[i++];
  }
  flushPlain();
}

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

function appendProtectedMath(value: string, to: Node, tokens: readonly ProtectedMathToken[]) {
  for (const part of splitProtectedMathText(value, tokens)) {
    if (typeof part === "string") {
      if (part) appendTextWithMath(part, to);
      continue;
    }
    const math = document.createElement("span");
    math.dataset.readerMathSource = part.raw;
    katex.render(part.body, math, { displayMode: part.display, throwOnError: false, trust: false });
    to.appendChild(math);
  }
}

const allowed = new Set("p div span article section header footer main aside blockquote h1 h2 h3 h4 h5 h6 br hr strong b em i s del ins sup sub small u pre code ol ul li dl dt dd table thead tbody tfoot tr th td caption figure figcaption img a ruby rt kbd mark".split(" "));
function articleHTML(source: string, markdown: boolean) {
  const protectedMath=markdown?protectMarkdownMath(source):null;
  const html=markdown?marked.parse(protectedMath!.text,{async:false}):source;
  // Imported books can contain active content. Build a new tree using only reading elements.
  const inert=document.createElement("template"); inert.innerHTML=html;
  const root=document.createElement("div");
  function copy(from:Node,to:Node) {
    if(from.nodeType===Node.TEXT_NODE){
      const value=from.textContent||"";
      if((to as Element).closest?.("pre,code")){to.appendChild(document.createTextNode(value));return;}
      if(protectedMath&&protectedMath.tokens.length){appendProtectedMath(value,to,protectedMath.tokens);return;}
      appendTextWithMath(value,to);return;
    }
    if(!(from instanceof Element))return;
    const tag=from.localName.toLowerCase();
    if(["script","style","iframe","object","embed","form","svg","math","link","meta","base"].includes(tag))return;
    const out=allowed.has(tag)?document.createElement(tag):null;
    if(out){
      if(from.id)out.id="reader-anchor-"+from.id;
      if(tag==="img"){
        const src=from.getAttribute("src")||"";
        if(/^data:image\/(?:png|jpeg|gif|webp);base64,/i.test(src))out.setAttribute("src",src);
        const epubAsset=from.getAttribute("data-aexus-epub-asset");
        if(epubAsset)out.setAttribute("data-aexus-epub-asset",epubAsset);
        out.setAttribute("alt",from.getAttribute("alt")||"");
      }
      if(tag==="a"&&!markdown){const chapter=from.getAttribute("data-aexus-chapter");if(chapter&&/^\d+$/.test(chapter)){out.dataset.readerChapter=chapter;const fragment=from.getAttribute("data-aexus-fragment");if(fragment)out.dataset.readerFragment=fragment;}}
      if(tag==="a"){const href=from.getAttribute("href");if(href && !/^[a-z][a-z0-9+.-]*:|^\/\//i.test(href)){out.setAttribute("href","#");out.dataset.readerHref=href;}}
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
      const slug=(heading.textContent??"").trim().toLowerCase().replace(/\s/g,"-").replace(/[^\p{L}\p{N}_-]/gu,"");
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
export function ReaderArticle({source,markdown,documentId,plainText=false,smartCrop=false,zoom=1,fontSize,lineHeight,family="system",fontFamily,codeFontFamily,maxWidth,margin,paragraphSpacing=.6,justified=false,chapters,index,onNavigate}:{source:string;markdown:boolean;documentId?:string;plainText?:boolean;smartCrop?:boolean;zoom?:number;fontSize:number;lineHeight:number;family?:string;fontFamily?:string;codeFontFamily?:string;maxWidth?:string;margin?:number;paragraphSpacing?:number;justified?:boolean;chapters?:ParsedEpub["chapters"];index:number;onNavigate:(index:number,anchor?:string)=>void}){
  const article=useRef<HTMLElement>(null);
  const storeMarkdownFont=useAexusStore(state=>markdown&&!plainText&&!fontFamily
    ? composeMarkdownFontFamily(
      state.settings[MARKDOWN_LATIN_FONT_KEY]??state.settings["reader.markdown_latin_font"],
      state.settings[MARKDOWN_CJK_FONT_KEY]??state.settings["reader.markdown_cjk_font"],
      state.settings[MARKDOWN_FALLBACK_FONT_KEY]??state.settings["reader.markdown_font_fallback"],
    ) : undefined);
  const storeCodeFont=useAexusStore(state=>markdown&&!plainText&&!codeFontFamily
    ? composeMarkdownCodeFontFamily(
      state.settings[MARKDOWN_CODE_FONT_KEY]??state.settings["reader.markdown_code_font"],
      state.settings[MARKDOWN_CJK_FONT_KEY]??state.settings["reader.markdown_cjk_font"],
    ) : undefined);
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
  const resolvedFontFamily=fontFamily ?? storeMarkdownFont ?? (epubFaces[family]??epubFaces.system);
  const resolvedCodeFontFamily=codeFontFamily ?? storeCodeFont;
  const style={"--ar-zoom":zoom,fontSize,lineHeight:markdown?lineHeight:lineHeight*epubLineHeight,fontFamily:resolvedFontFamily,textAlign:justified?"var(--epub-align,justify)":"start",
    ...(resolvedCodeFontFamily?{"--ar-code-font":resolvedCodeFontFamily}:{}),
    ...(maxWidth?{"--ar-article-max-width":maxWidth}:{}),
    "--ar-text-size":fontSize+"px","--ar-inline-inset":inset+"px","--ar-block-inset":Math.max(24,Math.min(56,inset*.8))+"px","--ar-paragraph-spacing":Math.max(0,Math.min(2,paragraphSpacing))+"em","--ar-paragraph-space-px":fontSize*Math.max(0,Math.min(2,paragraphSpacing))+"px"} as CSSProperties;
  useLayoutEffect(()=>{
    if(markdown)return;
    let alive=true;
    const align=()=>{if(alive&&article.current)alignEpubBaselines(article.current,fontSize,lineHeight,family);};
    align();void document.fonts.ready.then(align);return()=>{alive=false;};
  },[html,markdown,fontSize,lineHeight,family]);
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
    const link=(e.target as Element).closest<HTMLElement>("[data-reader-href]");
    if(!link)return;e.preventDefault();
    const target=link.dataset.readerChapter;if(target!==undefined&&chapters){const section=Number(target);if(Number.isSafeInteger(section)&&section>=0&&section<chapters.length)onNavigate(section,anchorID(link.dataset.readerFragment));return;}
    const href=link.dataset.readerHref!,separator=href.indexOf("#");
    const path=separator<0?href:href.slice(0,separator),anchor=separator<0?undefined:anchorID(href.slice(separator+1));
    const base=chapters?.[index]?.href??"";
    const absolute=(p:string,from="")=>new URL(p,new URL(from,"https://reader.invalid/")).pathname;
    let next=index;
    if(path && chapters)next=chapters.findIndex(c=>absolute(c.href)===absolute(path,base) || c.href===path);
    if(markdown&&anchor){
      const headings=e.currentTarget.querySelectorAll("h1,h2,h3,h4,h5,h6");
      const name=anchor.toLowerCase();
      const match=Array.from(headings).find(h=>h.id==="reader-anchor-"+name||(h.textContent??"").trim().toLowerCase()===name);
      if(match){onNavigate(index,match.id.slice("reader-anchor-".length));return;}
    }
    if(next>=0)onNavigate(next,anchor);
  }} dangerouslySetInnerHTML={markup}/>;
}
