import type { AexusDocument } from "../../types/aexus";

export type OrganizerMode="create"|"append"|"edit";
export interface SourcePageSelection { documentID:string;firstPage:number;lastPage:number;kind:"pages"|"contents"|"selection";excerptIDs?:string[] }
export interface DraftOccurrence {id:string;sourceId:string;sourcePage:number;original:boolean;policy:SourcePageSelection["kind"];excerptIDs?:string[]}

export function existingOccurrences(doc:AexusDocument):DraftOccurrence[]{
  return (doc.virtualPDF?.pages??[]).map(p=>({id:p.id,sourceId:p.documentID,sourcePage:p.pageIndex,original:true,policy:"pages"}));
}
export function selectedPages(sourceId:string,first:number,last:number,policy:DraftOccurrence["policy"]="pages",excerptIDs?:string[]):DraftOccurrence[]{
  return Array.from({length:last-first+1},(_,i)=>({id:crypto.randomUUID(),sourceId,sourcePage:first+i,original:false,policy,excerptIDs}));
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
