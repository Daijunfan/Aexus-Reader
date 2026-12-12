import type { CSSProperties } from "react";
import { useLayoutEffect, useMemo, useRef } from "react";
import { marked } from "marked";
import katex from "katex";
import "katex/dist/katex.min.css";
import { alignEpubBaselines, epubFaces, epubLineHeight } from "./epubTextMetrics";
import type { ParsedEpub } from "../../types/aexus";

const allowed = new Set("p div span article section header footer main aside blockquote h1 h2 h3 h4 h5 h6 br hr strong b em i s del ins sup sub small u pre code ol ul li dl dt dd table thead tbody tfoot tr th td caption figure figcaption img a ruby rt kbd mark".split(" "));
function articleHTML(source: string, markdown: boolean) {
  const html=markdown?marked.parse(source,{async:false}):source;
  // Imported books can contain active content. Build a new tree using only reading elements.
  const inert=document.createElement("template"); inert.innerHTML=html;
  const root=document.createElement("div");
  function copy(from:Node,to:Node) {
    if(from.nodeType===Node.TEXT_NODE){
      const value=from.textContent||"";
      if((to as Element).closest?.("pre,code")){to.appendChild(document.createTextNode(value));return;}
      const exp=/(\$\$)([\s\S]+?)\1|\$([^$\n]+?)\$/g;let last=0;
      for(const m of value.matchAll(exp)){
        const at=m.index??0;to.appendChild(document.createTextNode(value.slice(last,at)));
        const math=document.createElement("span");math.dataset.readerMathSource=m[0];
        katex.render(m[2]??m[3],math,{displayMode:!!m[1],throwOnError:false,trust:false});
        to.appendChild(math);last=at+m[0].length;
      }
      to.appendChild(document.createTextNode(value.slice(last)));return;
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
export function ReaderArticle({source,markdown,plainText=false,smartCrop=false,fontSize,lineHeight,family="system",margin,paragraphSpacing=.6,justified=false,chapters,index,onNavigate}:{source:string;markdown:boolean;plainText?:boolean;smartCrop?:boolean;fontSize:number;lineHeight:number;family?:string;margin?:number;paragraphSpacing?:number;justified?:boolean;chapters?:ParsedEpub["chapters"];index:number;onNavigate:(index:number,anchor?:string)=>void}){
  const article=useRef<HTMLElement>(null);
  const html=useMemo(()=>plainText?"":articleHTML(source,markdown),[source,markdown,plainText]);
  const inset=Math.max(16,Math.min(smartCrop?26:100,margin??52));
  // TextKit's default 16 pt system font has an 18 pt line fragment before its
  // user line-spacing multiplier. Keep that baseline separate from CSS font size.
  const style={fontSize,lineHeight:markdown?lineHeight:lineHeight*epubLineHeight,fontFamily:epubFaces[family]??epubFaces.system,padding:markdown?(margin===undefined?undefined:inset):undefined,textAlign:justified?"justify":"start",
    "--ar-text-size":fontSize+"px","--ar-inline-inset":inset+"px","--ar-block-inset":Math.max(24,Math.min(56,inset*.8))+"px","--ar-paragraph-spacing":Math.max(0,Math.min(2,paragraphSpacing))+"em","--ar-paragraph-space-px":fontSize*Math.max(0,Math.min(2,paragraphSpacing))+"px"} as CSSProperties;
  useLayoutEffect(()=>{
    if(markdown)return;
    let alive=true;
    const align=()=>{if(alive&&article.current)alignEpubBaselines(article.current,fontSize,lineHeight,family);};
    align();void document.fonts.ready.then(align);return()=>{alive=false;};
  },[html,markdown,fontSize,lineHeight,family]);
  if(plainText)return <article className="ar-reader-article" style={{...style,whiteSpace:"pre-wrap",textAlign:"start",tabSize:4}}>{source}</article>;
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
  }} dangerouslySetInnerHTML={{__html:html}}/>;
}
