import { invoke } from "@tauri-apps/api/core";
import type { CommentBlock, Relationship, Workbook } from "../../types/aexus";
import { entries } from "../mindmap/workbookEditing";
import { planMapAction } from "../mindmap/MapLiveActions";
import { applyTextDraft, bodyOf, colorOf, commentsOf, keepRichDraft, locateCard, makeBlock, nodeKey, rawDetail, captureRichDraft, draftKey, writeDetails, type CardLocation } from "./StudyCardModel";
import { useAexusStore } from "../../store/useAexusStore";
import { studySession } from "../mindmap/WorkbookSession";

export interface Change { book?:Workbook; select?:string }
type Mutation=(book:Workbook,row:CardLocation,revision:number)=>Promise<Change|void>|Change|void;

export async function persistRichCard(study:string,node:string,key:string,flush:()=>Promise<boolean>,mutation:Mutation|undefined,submitComposer:boolean,ownsEditor:()=>boolean) {
  const session=studySession(study), ownsSession=session.captureOwner();
  const {dbPath,route}=useAexusStore.getState(), original=captureRichDraft(key);
  const owns=()=>{
    const state=useAexusStore.getState();
    return state.dbPath===dbPath && route===state.route && route.kind==="study" && route.studySetId===study &&
      key===draftKey(dbPath,study,node) && ownsSession() && ownsEditor() && original.owns();
  };
  function check() {
    if(!owns())throw new Error("The card editor or draft changed. Your draft was retained.");
  }
  check();
  if(!await flush())throw new Error("Workbook edits could not be committed");
  check();
  const saved=session.snapshot();
  if(!saved.book||saved.dirty||saved.saving||saved.conflict)throw new Error("Resolve the pending workbook edit before changing this card");
  const draft=original.draft,hasText=!!(draft.title||draft.body||draft.tags||Object.keys(draft.blocks).length);
  if(!hasText&&!mutation&&!(submitComposer&&draft.composer.trim()))return {};
  const book=structuredClone(saved.book),row=locateCard(book,node);
  if(!row)throw new Error("Card no longer exists");
  applyTextDraft(row,study,draft);
  const comment=submitComposer?draft.composer.trim():"";
  if(comment){
    const kind=draft.kind==="plainText" && /\$|\*\*|# |- |> |\{\{c/.test(comment)?"markdown":draft.kind;
    writeDetails(row,study,{comments:[...commentsOf(row.topic),makeBlock(kind,comment)]});
  }
  const change=await mutation?.(book,row,saved.revision);
  check();
  if(!await session.applyReplacement(saved.book,change?.book??book,saved.revision,owns,owns))throw new Error(session.snapshot().error||"Workbook changed. Your draft was retained.");
  check();
  keepRichDraft(key,{blocks:{},composer:submitComposer?"":draft.composer,kind:comment?"plainText":draft.kind});
  return change??{};
}

export function hierarchy(book:Workbook,row:CardLocation,study:string,action:"child"|"sibling"|"child-map",title=""):Change {
  const change=planMapAction(book,{sheetId:row.sheet.id,ids:[row.topic.id]},action,action==="child-map"?{}:{value:title});
  if(action!=="child-map"){
    const added=locateCard(change.workbook,change.ids[0]);
    if(!added)throw new Error("New card was not created");
    writeDetails(added,study,{color:colorOf(row.topic)});
  }
  return {book:change.workbook,select:change.ids[0]};
}

export function changeComment(book:Workbook,row:CardLocation,study:string,id:string,action:"up"|"down"|"split"|"merge"|"remove",observed:CommentBlock):Change|void{
  let blocks=[...commentsOf(row.topic)],index=blocks.findIndex(b=>b.id===id);
  if(index<0)throw new Error("Comment no longer exists");
  const block=blocks[index];
  if(block.content!==observed.content || block.imagePath!==observed.imagePath || block.kind!==observed.kind)throw new Error("Comment changed. Inspect its current contents before continuing.");
  if(action==="up"||action==="down"){
    const to=index+(action==="up"?-1:1);
    if(to<0||to>=blocks.length)throw new Error("Comment order changed");
    [blocks[index],blocks[to]]=[blocks[to],blocks[index]];
    writeDetails(row,study,{comments:blocks});return;
  }
  blocks=blocks.filter(b=>b.id!==id);
  if(action==="split"){
    const firstLine=block.content.split(/\r?\n/).find(s=>s.trim())?.trim();
    if(!firstLine)throw new Error("Empty comment");
    writeDetails(row,study,{comments:blocks});
    const next=hierarchy(book,row,study,"child",Array.from(firstLine).length<=32?firstLine:Array.from(firstLine).slice(0,30).join("")+"…");
    const child=locateCard(next.book!,next.select);
    if(!child)throw new Error("New child card is unavailable");
    // Retain attachments and rich block identity when moving the comment.
    if(block.kind!=="image"&&block.kind!=="drawing")writeDetails(child,study,{body:block.content.trim()});
    else writeDetails(child,study,{comments:[block]});
    return {book:next.book};
  }
  if(action==="merge"&&(block.kind==="image"||block.kind==="drawing"))throw new Error("A media block cannot be merged into plain text");
  const body=action==="merge"?[bodyOf(row.topic),block.content.trim()].filter(Boolean).join("\n\n"):undefined;
  writeDetails(row,study,{comments:blocks,body});
}

export async function pngForCard(blob:Blob) {
  if(!blob.type.startsWith("image/") || blob.size>32*1024*1024)throw new Error("Choose an image under 32 MiB");
  const url=URL.createObjectURL(blob);
  try {
    const image=new Image();
    image.src=url;await image.decode();
    if(!image.naturalWidth||!image.naturalHeight||image.naturalWidth*image.naturalHeight>24_000_000)throw new Error("Image dimensions are too large");
    const canvas=document.createElement("canvas");
    canvas.width=image.naturalWidth;canvas.height=image.naturalHeight;
    const ctx=canvas.getContext("2d");if(!ctx)throw new Error("Image decoder unavailable");
    ctx.drawImage(image,0,0);
    const data=canvas.toDataURL("image/png");
    if(!data.startsWith("data:image/png;base64,"))throw new Error("Image could not be encoded");
    return data.slice(data.indexOf(",")+1);
  } finally{URL.revokeObjectURL(url);}
}

export async function storeCardImage(row:CardLocation,study:string,revision:number,pngBase64:string) {
  const path=await invoke<string>("store_card_comment_image",{studySetId:study,nodeId:row.topic.id,expectedRevision:revision,pngBase64});
  if(!path)throw new Error("The image was not stored");
  return path;
}
export async function appendImage(row:CardLocation,study:string,revision:number,pngBase64:string){
  const path=await storeCardImage(row,study,revision,pngBase64);
  writeDetails(row,study,{comments:[...commentsOf(row.topic),makeBlock("image","",path)]});
}

/** Maintain the native card back-references while updating the editable map relationship. */
export function changeCardLink(row:CardLocation,study:string,peerID:string,change:
  {remove:string}|{title:string;style:"arrow"|"both"|"dash";color:number}){
  const sheet=row.sheet,source=row.topic.id;
  const peer=entries(sheet).find(entry=>entry.topic.id===peerID);
  if(!peer || source===peerID)throw new Error("This related card is unavailable");
  const connects=(r:Relationship)=>r.source===source && r.target===peerID || r.source===peerID && r.target===source;
  if("remove" in change){
    const index=sheet.relationships.findIndex(r=>r.id===change.remove && connects(r));
    if(index<0)throw new Error("The card relationship changed");
    sheet.relationships.splice(index,1);
  }else{
    sheet.relationships.push({id:crypto.randomUUID(),source,target:peerID,title:change.title,
      ...{"aexus.margin.colorIndex":change.color},lineStyle:change.style==="dash"?"dashed":"solid",startArrow:change.style==="both"?"arrow":"none",endArrow:"arrow"});
  }
  const linked=sheet.relationships.some(connects);
  for(const [entry,other] of [[row,peer.topic],[{...peer,sheet},row.topic]] as const){
    writeDetails(entry,study,{});
    const detail=rawDetail(entry.topic),ids=detail.linkedNodeIDs??[],id=nodeKey(other);
    if(!Array.isArray(ids))throw new Error("Unrecognized card link metadata");
    detail.linkedNodeIDs=linked?(ids.includes(id)?ids:[...ids,id]):ids.filter(value=>value!==id);
  }
}

export const snippets=[
  ["分式","Fraction",String.raw`\frac{a}{b}`],["根号","Square root",String.raw`\sqrt{x}`],
  ["求和","Sum",String.raw`\sum_{i=1}^{n}`],["定积分","Integral",String.raw`\int_{a}^{b}`],
  ["矩阵","Matrix",String.raw`\begin{pmatrix} a & b \\ c & d \end{pmatrix}`],
  ["分段","Cases",String.raw`\begin{cases} x & x \ge 0 \\ -x & x < 0 \end{cases}`],
  ["期望","Expectation",String.raw`\mathbb{E}_{x \sim p}[f(x)]`],["梯度","Gradient",String.raw`\nabla_{\theta}\mathcal{L}`]
] as const;
