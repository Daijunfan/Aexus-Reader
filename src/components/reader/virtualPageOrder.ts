import type { AexusDocument } from "../../types/aexus";

export type OrganizerMode = "create" | "append" | "edit";
export interface SourcePageSelection {
  documentID:string;
  firstPage:number;
  lastPage:number;
  kind:"pages" | "contents" | "selection";
  excerptIDs?:string[];
}
export interface DraftOccurrence {
  id:string;
  sourceId:string;
  sourcePage:number;
  original:boolean;
  policy:SourcePageSelection["kind"];
  excerptIDs?:string[];
  sourceKey?:string;
}

// Progress and note recovery can change updatedAt without replacing a PDF.
// This only compares the reader's visible source identity. Core checks files during publication.
export function virtualSourceKey(doc:AexusDocument):string {
  return JSON.stringify([doc.id,doc.format,doc.filePath,doc.fileSize,doc.pageCount,
    doc.virtualPDF?.pages.map(p=>[p.id,p.documentID,p.pageIndex])??null]);
}

export function existingOccurrences(doc:AexusDocument):DraftOccurrence[] {
  return (doc.virtualPDF?.pages??[]).map(p=>({id:p.id,sourceId:p.documentID,sourcePage:p.pageIndex,original:true,policy:"pages"}));
}

export function selectedPages(sourceId:string,first:number,last:number,policy:DraftOccurrence["policy"]="pages",
  excerptIDs?:string[],sourceKey?:string):DraftOccurrence[] {
  return Array.from({length:last-first+1},(_,i)=>({
    id:crypto.randomUUID(),sourceId,sourcePage:first+i,original:false,policy,excerptIDs,sourceKey,
  }));
}

export function currentPDF(doc:AexusDocument|undefined):doc is AexusDocument {
  return !!doc && !doc.isTrashed && doc.format==="pdf" && Number.isSafeInteger(doc.pageCount) && doc.pageCount>0 &&
    (!doc.virtualPDF || doc.virtualPDF.pages.length===doc.pageCount);
}

type Expansion = {rows:DraftOccurrence[];error:null} | {rows:[];error:"source"|"limit"};
const maxPages=65_535; // document_ops::handle stores the published PDF page count as u16.

/** Preserve source row order, overlaps and duplicates. Each insertion owns a new occurrence. */
export function orderedOccurrences(
  selections:readonly SourcePageSelection[], documents:readonly AexusDocument[], occupied:number,
): Expansion {
  const sources=new Map(documents.map(doc=>[doc.id,doc]));
  const keys=new Map<string,string>();
  let count=occupied;
  for(const item of selections) {
    const source=sources.get(item.documentID);
    if(!currentPDF(source) || !Number.isSafeInteger(item.firstPage) || !Number.isSafeInteger(item.lastPage) ||
       item.firstPage<0 || item.lastPage<item.firstPage || item.lastPage>=source.pageCount ||
       !["pages","contents","selection"].includes(item.kind) ||
       (item.kind==="selection" && !item.excerptIDs?.length) ||
       (item.kind!=="selection" && item.excerptIDs?.length)) return {rows:[],error:"source"};
    count+=item.lastPage-item.firstPage+1;
    if(count>maxPages)return {rows:[],error:"limit"};
    if(!keys.has(source.id))keys.set(source.id,virtualSourceKey(source));
  }
  const rows=selections.flatMap(item=>selectedPages(item.documentID,item.firstPage,item.lastPage,
    item.kind,item.excerptIDs?.slice(),keys.get(item.documentID)));
  return {rows,error:null};
}

export function sourcesMatch(rows:readonly DraftOccurrence[],documents:readonly AexusDocument[]):boolean {
  const sources=new Map(documents.map(doc=>[doc.id,doc]));
  const keys=new Map<string,string>();
  for(const row of rows) {
    if(row.original)continue;
    if(!keys.has(row.sourceId)) {
      const source=sources.get(row.sourceId);
      if(!currentPDF(source))return false;
      keys.set(row.sourceId,virtualSourceKey(source));
    }
    if(!row.sourceKey || keys.get(row.sourceId)!==row.sourceKey)return false;
  }
  return true;
}

export const pdfPageDragType="application/x-aexus-pdf-page";

/** The original thumbnail payload and ordered batches of ordinary pages/chapters share this drag type. */
export function droppedPages(payload:string):SourcePageSelection[] | null {
  let decoded:unknown;
  try {decoded=JSON.parse(payload);}catch{return null;}
  const items=Array.isArray(decoded)?decoded:[decoded];
  if(!items.length || items.length>maxPages)return null;
  const batch:SourcePageSelection[]=[];
  for(const value of items) {
    if(!value || typeof value!=="object")return null;
    const item=value as Record<string,unknown>;
    const {documentID,pageIndex,firstPage,lastPage,kind}=item;
    if(typeof documentID!=="string" || !documentID || "rects" in item || "regionSource" in item || "excerptIDs" in item)return null;
    if(typeof pageIndex==="number" && firstPage===undefined && lastPage===undefined && kind===undefined)
      batch.push({documentID,firstPage:pageIndex,lastPage:pageIndex,kind:"pages"});
    else if(pageIndex===undefined && typeof firstPage==="number" && typeof lastPage==="number" && (kind==="pages" || kind==="contents"))
      batch.push({documentID,firstPage,lastPage,kind});
    else return null;
  }
  return batch;
}

export function sourceSelection(p:DraftOccurrence):SourcePageSelection{
  return {documentID:p.sourceId,firstPage:p.sourcePage,lastPage:p.sourcePage,kind:p.policy,...(p.excerptIDs?.length?{excerptIDs:p.excerptIDs}:{})};
}
export function stepOccurrences(rows:DraftOccurrence[],ids:Set<string>,direction:-1|1){
  const next=rows.slice();
  for(let step=0;step<rows.length-1;step++){
    const i=direction<0?step+1:rows.length-2-step,j=i+direction;
    if(ids.has(next[i].id)&&!ids.has(next[j].id))[next[i],next[j]]=[next[j],next[i]];
  }
  return next;
}
export function dropOccurrences(rows:DraftOccurrence[],moving:Set<string>,target:string){
  if(moving.has(target))return rows;
  const origin=rows.findIndex(p=>moving.has(p.id)),end=rows.findIndex(p=>p.id===target);
  if(origin<0||end<0)return rows;
  const group=rows.filter(p=>moving.has(p.id)),rest=rows.filter(p=>!moving.has(p.id));
  rest.splice(rest.findIndex(p=>p.id===target)+(origin<end?1:0),0,...group);return rest;
}
