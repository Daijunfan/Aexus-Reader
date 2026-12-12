import type { CommentBlock, Flashcard, Sheet, Topic, Workbook } from "../../types/aexus";
import { useAexusStore } from "../../store/useAexusStore";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import { entries, type Entry } from "../mindmap/workbookEditing";
import { sourcesFor } from "../mindmap/SourceMerge";

export interface CardLocation extends Entry { sheet:Sheet }
export const detailKey="aexus.margin.nodeDetails";
function record(value:unknown):Record<string,unknown>{return value && typeof value==="object"&&!Array.isArray(value)?value as Record<string,unknown>:{};}
export function rawDetail(topic:Topic){return record(topic.extras[detailKey]);}
// Migration may use a real legacy card as the sheet root. Generated empty roots also
// have an ID and title, so neither alone establishes a stored card in a study set.
export function isStudyCard(topic:Topic,sheet:Sheet):boolean {
  if(topic!==sheet.root)return true;
  return Boolean(topic.foreignID || topic.extras["aexus.margin.legacyNodeID"] || topic.extras.aexusLegacyNodeID ||
    rawDetail(topic).id ||
    topic.notes.trim() || topic.labels.length || topic.markers.length || topic.image || topic.task || topic.callout || topic.equation ||
    topic.sticker || (topic.link && !topic.link.startsWith("xmind:#")));
}

export function nodeKey(topic:Topic){return typeof topic.extras["aexus.margin.legacyNodeID"]==="string"?topic.extras["aexus.margin.legacyNodeID"]:topic.id;}
function equalID(left:unknown,right:string){return typeof left==="string" && (left===right || (/^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(left)&&left.toLowerCase()===right.toLowerCase()));}
export function locateCard(book:Workbook,id?:string):CardLocation|undefined{
  for(const sheet of book.sheets)for(const row of entries(sheet)){
    if(!id || [row.topic.id,row.topic.foreignID,nodeKey(row.topic)].some(key=>equalID(key,id)))return {...row,sheet};
  }
}
export function commentsOf(topic:Topic):CommentBlock[] {
  const blocks=rawDetail(topic).comments;
  return Array.isArray(blocks)?blocks.filter((b):b is CommentBlock=>!!b && typeof b==="object" && typeof b.id==="string" && typeof b.kind==="string"):[];
}
function notesFor(body:string,blocks:CommentBlock[]){return [body,...blocks.map(b=>b.content?(b.kind==="latex"?"$"+b.content+"$":b.content):"")].filter(Boolean).join("\n\n");}
export function bodyOf(topic:Topic){
  const details=rawDetail(topic),body=details.bodyText,blocks=commentsOf(topic);
  if(typeof body!=="string")return topic.notes;
  if(topic.notes===notesFor(body,blocks)||!topic.notes)return body;
  const appended=notesFor("",blocks);
  if(appended&&topic.notes.endsWith("\n\n"+appended))return topic.notes.slice(0,-(appended.length+2));
  return topic.notes;
}
export function colorOf(n:Topic){const val=n.extras.aexusColorIndex??rawDetail(n).colorIndex;return typeof val==="number"&&Number.isInteger(val)&&val>=0&&val<16?val:0;}
export function sourceOf(topic:Topic){
  const d=rawDetail(topic),s=sourcesFor(topic)[0];
  const documentID=s?.extras.aexusDocumentID??d.documentID;
  const excerptID=s?.extras.aexusExcerptID??d.excerptID;
  const page=s?.extras.aexusPageIndex??d.pageIndex;
  return {documentID:typeof documentID==="string"?documentID:"",excerptID:typeof excerptID==="string"?excerptID:undefined,page:typeof page==="number"?page:0};
}

export function writeDetails(row:CardLocation,study:string,values:{
  title?:string;body?:string;tags?:string[];color?:number;comments?:CommentBlock[];
}) {
  const {topic,parent,sheet}=row,old=rawDetail(topic),now=Date.now();
  const source=sourceOf(topic),body=values.body??bodyOf(topic),comments=values.comments??commentsOf(topic);
  if(Array.isArray(old.comments)&&commentsOf(topic).length!==old.comments.length)throw new Error("Unrecognized comment metadata; the card was not changed");
  const siblings=parent?.children??(sheet.root.id===topic.id?[sheet.root]:sheet.floating),order=siblings.findIndex(n=>n.id===topic.id);
  // Preserve foreign fields, structure, source ownership and imported geometry.
  const detail={id:nodeKey(topic),studySetID:study,parentID:parent?nodeKey(parent):null,childMindMapOwnerID:sheet.extras["aexus.margin.childMapID"]??null,
    hasChildMindMap:false,excerptID:source.excerptID??null,mergedExcerptIDs:[],documentID:source.documentID||null,
    pageIndex:source.documentID?source.page:null,x:topic.position?.x??0,y:topic.position?.y??0,width:236,height:92,
    isCollapsed:topic.collapsed,sortOrder:Math.max(0,order),linkedNodeIDs:[],createdAt:now,...old,
    title:values.title??topic.title,bodyText:body,comments,tags:values.tags??topic.labels,colorIndex:values.color??colorOf(topic),updatedAt:now};
  topic.extras[detailKey]=detail;
  topic.title=detail.title;topic.labels=detail.tags;
  if(values.body!==undefined||values.comments!==undefined)topic.notes=notesFor(body,comments);
  if(values.color!==undefined){topic.extras.aexusColorIndex=values.color;topic.style.fill=HIGHLIGHT_PALETTE[values.color].cardHeader;}
}
export const makeBlock=(kind:CommentBlock["kind"],content="",imagePath?:string):CommentBlock=>({
  id:crypto.randomUUID().toUpperCase(),kind,content,imagePath:imagePath??null,drawingStrokes:[],createdAt:Date.now(),
});

interface TextEdit {base:string;text:string}
export const fields = ["frontTitle", "frontPrompt", "backContent", "clozeMarkup"] as const;
export type Field = typeof fields[number];
export type CardText = Pick<Flashcard, Field>;
export interface CardDraft {
  study: string;
  id: string;
  questionMode: Flashcard["questionMode"];
  base: CardText;
  text: CardText;
}

// The editor may be closed by the workspace, a native menu, or a route change.
// Keep only unsaved text in the window, scoped to its database and study set.
export const flashcardDrafts = new Map<string, CardDraft>();
export function pendingStudyCard(id: string) {
  const db = useAexusStore.getState().dbPath;
  const key = JSON.stringify([db, id]);
  return richDraftId(db,id) ?? Array.from(flashcardDrafts.values()).find(draft => draft.study === key)?.id;
}
export const hasStudyCardDraft = (id:string) => pendingStudyCard(id)!==undefined;

export interface RichDraft {title?:TextEdit;body?:TextEdit;tags?:TextEdit;blocks:Record<string,TextEdit>;composer:string;kind:"plainText"|"latex"|"markdown"}
const drafts=new Map<string,RichDraft>();
export function draftKey(db:string|null,study:string,id:string){return JSON.stringify([db,study,id]);}
export function captureRichDraft(key:string) {
  const original=drafts.get(key);
  return {draft:original??richDraft(key), owns:()=>drafts.get(key)===original};
}
export function richDraft(key:string):RichDraft{return drafts.get(key)??{blocks:{},composer:"",kind:"plainText"};}
export function keepRichDraft(key:string,draft:RichDraft){
  if(draft.title||draft.body||draft.tags||Object.keys(draft.blocks).length||draft.composer||draft.kind!=="plainText")drafts.set(key,draft);
  else drafts.delete(key);
}
function richDraftId(db:string|null,study:string) {
  for (const [key,edit] of drafts) {
    const [d,s,id] = JSON.parse(key) as [string|null,string,string];
    if (d===db && s===study && (edit.title||edit.body||edit.tags||edit.composer||Object.keys(edit.blocks).length)) return id;
  }
}
export const hasRichDraft = (db:string|null,study:string) => richDraftId(db,study)!==undefined;

/** Only the ledger's confirmed title-only entry may use this narrower history guard. */
export function captureRichTitleHistory(db:string|null,study:string,topicId:string,readTopic:()=>Topic|undefined):()=>boolean {
  const target=draftKey(db,study,topicId),original=captureRichDraft(target);
  const draft=original.draft;
  const check=()=>{
    if(!topicId||useAexusStore.getState().dbPath!==db||draft.title||!original.owns())return false;
    for(const key of drafts.keys()){
      if(key===target)continue;
      const [database,owner]=JSON.parse(key);
      if(database===db&&owner===study)return false;
    }
    for(const editor of document.querySelectorAll<HTMLElement>(".study-rich-card[data-study-id]")){
      if(editor.dataset.studyId===study&&editor.matches('[data-card-title-pending="true"],[data-card-composing="true"],[aria-busy="true"]'))
        return false;
    }
    const topic=readTopic();
    if(!topic||topic.id!==topicId)return false;
    if(draft.body&&draft.body.base!==bodyOf(topic))return false;
    if(draft.tags&&draft.tags.base!==topic.labels.join(", "))return false;
    const blocks=commentsOf(topic);
    return Object.entries(draft.blocks).every(([id,edit])=>{
      const matches=blocks.filter(block=>block.id===id);
      return matches.length===1&&matches[0].content===edit.base;
    });
  };
  return check()?check:()=>false;
}

export function orphanedRichDrafts(db:string|null,study:string,book:Workbook) {
  return [...drafts].flatMap(([key,edit])=>{
    const [d,s,id]=JSON.parse(key) as [string|null,string,string];
    if(d!==db||s!==study||locateCard(book,id))return [];
    // Clearing a field is still an edit. Its owner must offer Discard after removal.
    const strings=[edit.title?.text,edit.body?.text,edit.tags?.text,...Object.values(edit.blocks).map(b=>b.text),edit.composer||undefined].filter(v=>v!==undefined);
    return strings.length?[{key,id,text:strings.join("\n\n")}]:[];
  });
}
export function editText(old:TextEdit|undefined,base:string,text:string):TextEdit|undefined {const original=old?.base??base;return original===text?undefined:{base:original,text};}
export function applyTextDraft(row:CardLocation,study:string,draft:RichDraft){
  function resolve(edit:TextEdit|undefined,actual:string){
    if(!edit)return undefined;
    if(edit.base!==actual && edit.text!==actual)throw new Error("This card was edited elsewhere. Your draft is retained.");
    return edit.text;
  }
  const title=resolve(draft.title,row.topic.title),body=resolve(draft.body,bodyOf(row.topic)),tags=resolve(draft.tags,row.topic.labels.join(", "));
  const blocks=commentsOf(row.topic),changes=Object.keys(draft.blocks);
  if(changes.some(id=>!blocks.some(b=>b.id===id)))throw new Error("An edited comment was removed. Your draft is retained.");
  const comments=changes.length?blocks.map(b=>({...b,content:resolve(draft.blocks[b.id],b.content)??b.content})):undefined;
  if(title!==undefined||body!==undefined||tags!==undefined||comments)writeDetails(row,study,{title,body,comments,tags:tags===undefined?undefined:[...new Set(tags.split(/[,，]/).map(s=>s.trim()).filter(Boolean))]});
}
