import { splitClozes } from "./clozeText";

const strip=(text:string)=>splitClozes(text).map(part=>part.text).join("");
const compact=(text:string)=>text.replace(/\s+/gu," ").trim();
const plain=(text:string)=>strip(text).replace(/[【】]/gu,"");

/** Matches GlobalOmniSearchOverlayView's query terms, including fielded FTS queries. */
export function searchHighlightTerms(query:string):string[]{
  const seen=new Set<string>();
  return query.trim().replace(/^#/,"").split(/[\s"'()*^]+/u).flatMap(part=>{
    if(!part || /^(and|or|not|near)$/iu.test(part))return [];
    const colon=part.indexOf(":"),term=colon>=0&&colon<part.length-1?part.slice(colon+1):part;
    const key=term.toLowerCase();if(seen.has(key))return [];seen.add(key);return [term];
  }).sort((a,b)=>Array.from(b).length-Array.from(a).length);
}

function skeleton(text:string){
  return plain(text).replace(/\[[^\]]*\]/gu,"").replace(/(?:…|\.\.\.)+$/u,"").replace(/[^\p{L}\p{N}]/gu,"").toLowerCase();
}
function bigrams(text:string){const chars=Array.from(text);return new Set(chars.length<2?chars:chars.slice(1).map((ch,i)=>chars[i]+ch));}
function duplicate(a:string,b:string){
  const x=skeleton(a),y=skeleton(b),xc=Array.from(x),yc=Array.from(y);
  if(xc.length<4||yc.length<4)return a.trim().toLowerCase()===b.trim().toLowerCase();
  if(x.includes(y)||y.includes(x))return true;
  if(xc.slice(0,10).join("")===yc.slice(0,10).join("")&&Math.min(xc.length,yc.length)>=10)return true;
  const ax=bigrams(x),by=bigrams(y);let common=0;for(const pair of ax)if(by.has(pair))common++;
  return common/Math.max(1,Math.min(ax.size,by.size))>=.55;
}

/** Deduplicate the displayed excerpt; storage and indexed source text remain lossless. */
export function deduplicatedSearchSnippet(raw:string,title="",query=""):string{
  const seen=new Set<string>(),lines=plain(raw).split(/\r\n?|\n|\u2028|\u2029/u).map(compact).filter(line=>{
    const key=line.toLowerCase();if(!line||seen.has(key))return false;seen.add(key);return true;
  });
  let joined=compact(lines.join(" "));
  const words=joined.split(" ");
  if(words.length>=2&&words.length%2===0){const half=words.length/2,a=words.slice(0,half).join(" "),b=words.slice(half).join(" ");if(a.toLowerCase()===b.toLowerCase())joined=a;}
  const segments=joined.match(/[^。！？;；]*[。！？;；]|[^。！？;；]+$/gu)?.map(s=>s.trim()).filter(Boolean)??[];
  if(segments.length>1){
    const terms=searchHighlightTerms(query).map(t=>t.toLowerCase());
    const score=(s:string)=>[terms.filter(t=>s.toLowerCase().includes(t)).length,Number(!(s.includes("[")&&s.includes("]"))),Number(!/(?:\.\.\.|…)$/u.test(s)),Array.from(s).length];
    const better=(a:string,b:string)=>{const x=score(a),y=score(b);for(let i=0;i<x.length;i++)if(x[i]!==y[i])return x[i]>y[i];return false;};
    const unique:string[]=[];
    for(const segment of segments){const index=unique.findIndex(other=>duplicate(other,segment));if(index<0)unique.push(segment);else if(better(segment,unique[index]))unique[index]=segment;}
    joined=unique.join(" ");
  }
  const cleanTitle=compact(strip(title));
  if(Array.from(cleanTitle).length>=2&&joined.toLowerCase().startsWith((cleanTitle+" "+cleanTitle).toLowerCase()))joined=joined.slice(cleanTitle.length+1);
  return joined;
}

export function searchHighlightSegments(raw:string,query:string):{text:string;highlighted:boolean}[]{
  const text=plain(raw),terms=searchHighlightTerms(query),ranges:[number,number][]=[];
  for(const term of terms){
    const escaped=term.replace(/[.*+?^${}()|[\]\\]/g,"\\$&");
    for(const match of text.matchAll(new RegExp(escaped,"giu")))ranges.push([match.index!,match.index!+match[0].length]);
  }
  ranges.sort((a,b)=>a[0]-b[0]||b[1]-a[1]);
  const merged:[number,number][]=[];
  for(const range of ranges){const last=merged.at(-1);if(last&&range[0]<=last[1])last[1]=Math.max(last[1],range[1]);else merged.push([...range]);}
  const parts:{text:string;highlighted:boolean}[]=[];let cursor=0;
  for(const [start,end] of merged){if(start>cursor)parts.push({text:text.slice(cursor,start),highlighted:false});parts.push({text:text.slice(start,end),highlighted:true});cursor=end;}
  if(cursor<text.length)parts.push({text:text.slice(cursor),highlighted:false});
  return parts;
}
