import type { CSSProperties } from "react";
import { useMemo } from "react";
import { marked } from "marked";
import katex from "katex";
import "katex/dist/katex.min.css";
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
  return root.innerHTML;
}
function anchorID(fragment?:string){
  if(!fragment)return undefined;
  try{return decodeURIComponent(fragment);}catch{return fragment;}
}
export function ReaderArticle({source,markdown,fontSize,lineHeight,family="system",margin,paragraphSpacing=.6,justified=false,chapters,index,onNavigate}:{source:string;markdown:boolean;fontSize:number;lineHeight:number;family?:string;margin?:number;paragraphSpacing?:number;justified?:boolean;chapters?:ParsedEpub["chapters"];index:number;onNavigate:(index:number,anchor?:string)=>void}){
  const html=useMemo(()=>articleHTML(source,markdown),[source,markdown]);
  const faces:Record<string,string>={system:"system-ui,sans-serif",serif:"Georgia,serif",sans:"system-ui,sans-serif",rounded:"ui-rounded,system-ui,sans-serif",monospaced:"ui-monospace,monospace"};
  const style={fontSize,lineHeight,fontFamily:faces[family]??faces.system,padding:margin===undefined?undefined:Math.max(16,Math.min(100,margin)),textAlign:justified?"justify":"start","--ar-paragraph-spacing":Math.max(0,Math.min(2,paragraphSpacing))+"em"} as CSSProperties;
  return <article className="ar-reader-article" style={style} onClick={e=>{
    const link=(e.target as Element).closest<HTMLElement>("[data-reader-href]");
    if(!link)return;e.preventDefault();
    const target=link.dataset.readerChapter;if(target!==undefined&&chapters){const section=Number(target);if(Number.isSafeInteger(section)&&section>=0&&section<chapters.length)onNavigate(section,anchorID(link.dataset.readerFragment));return;}
    const href=link.dataset.readerHref!,separator=href.indexOf("#");
    const path=separator<0?href:href.slice(0,separator),anchor=separator<0?undefined:anchorID(href.slice(separator+1));
    const base=chapters?.[index]?.href??"";
    const absolute=(p:string,from="")=>new URL(p,new URL(from,"https://reader.invalid/")).pathname;
    let next=index;
    if(path && chapters)next=chapters.findIndex(c=>absolute(c.href)===absolute(path,base) || c.href===path);
    if(next>=0)onNavigate(next,anchor);
  }} dangerouslySetInnerHTML={{__html:html}}/>;
}
