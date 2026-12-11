import type { AexusDocument, Excerpt, Sheet, StudySet, Topic, Workbook } from "../../types/aexus";
import { bodyOf, rawDetail } from "../study/StudyCardModel";
import { sourcesFor } from "./SourceMerge";
import { graphOwners } from "./StudyGraphScope";
import { entries, fixedBoundaryRect } from "./workbookEditing";

export const studyPanels=[
  "mindmap-node-editor","mindmap-cross-link-editor","mindmap-frame-editor","mindmap-filter-panel","mindmap-style-panel",
  "mindmap-options-panel","mindmap-hierarchy-panel","mindmap-hierarchy-row-options-panel","outline-filter-panel",
  "outline-sort-panel","outline-expand-level-panel","outline-more-panel","outline-batch-color-panel"
] as const;
export type StudyMapPanel=typeof studyPanels[number];
export interface StudyMapSceneTarget {
  sheetID:string;
  sheetIndex:number;
  recordID?:string;
  topicIDs?:string[];
}

// Migration may use a real legacy card as the sheet root. Generated empty roots also
// have an ID and title, so neither alone establishes a stored card for a capture.
function card(topic:Topic,sheet:Sheet):boolean {
  if(topic!==sheet.root)return true;
  const detail=topic.extras["aexus.margin.nodeDetails"];
  return Boolean(topic.foreignID || topic.extras["aexus.margin.legacyNodeID"] || topic.extras.aexusLegacyNodeID ||
    (detail && typeof detail==="object" && !Array.isArray(detail) && "id" in detail && detail.id) ||
    topic.notes.trim() || topic.labels.length || topic.markers.length || topic.image || topic.task || topic.callout || topic.equation ||
    topic.sticker || (topic.link && !topic.link.startsWith("xmind:#")));
}

function visibleTopics(sheet:Sheet):Topic[] {
  const hidden=new Set<string>();
  const topics:Topic[]=[];
  for(const {topic,parent} of entries(sheet)){
    if(parent&&(parent.collapsed||hidden.has(parent.id))){hidden.add(topic.id);continue;}
    topics.push(topic);
  }
  return topics;
}

function hasExcerptBody(topic:Topic,excerptIDs:ReadonlySet<string>):boolean {
  if(!bodyOf(topic).trim())return false;
  const direct=rawDetail(topic).excerptID;
  if(typeof direct==="string"&&excerptIDs.has(direct))return true;
  return sourcesFor(topic).some(source=>{
    const id=source.extras.aexusExcerptID;
    return typeof id==="string"&&excerptIDs.has(id);
  });
}

/** The route, panel and visible-editor checks must accept the same live source IDs. */
export function eligibleStudyExcerptIDs(
  study:StudySet, documents:readonly AexusDocument[], excerpts:readonly Excerpt[],
):Set<string> {
  const ids=new Set<string>();
  if(study.isTrashed)return ids;
  const attached=new Set(study.documentIDs);
  const live=new Set<string>();
  for(const doc of documents)if(!doc.isTrashed&&attached.has(doc.id))live.add(doc.id);
  for(const row of excerpts){
    if(row.studySetID===study.id&&live.has(row.documentID)&&row.id.trim())ids.add(row.id);
  }
  return ids;
}

export function findStudyMapSceneTarget(
  book:Workbook,scene:string,preferredSheetID:string|undefined,excerptIDs:ReadonlySet<string>|undefined,
):StudyMapSceneTarget|null {
  if(!studyPanels.some(key=>key===scene))return null;
  const sheets=book.sheets.map((sheet,sheetIndex)=>({sheet,sheetIndex}));
  const preferred=sheets.find(row=>row.sheet.id===preferredSheetID);
  const ordered=preferred?[preferred,...sheets.filter(row=>row!==preferred)]:sheets;
  if(scene==="mindmap-hierarchy-row-options-panel"){
    const owners=graphOwners(book);
    const owner=owners.find(row=>row.child.id===preferredSheetID)??owners[0];
    if(!owner)return null;
    return {sheetID:owner.child.id,sheetIndex:book.sheets.indexOf(owner.child),recordID:owner.topic.id};
  }
  for(const {sheet,sheetIndex} of ordered){
    const base={sheetID:sheet.id,sheetIndex};
    if(scene==="mindmap-node-editor"){
      if(!excerptIDs?.size)return null;
      const topic=visibleTopics(sheet).find(candidate=>hasExcerptBody(candidate,excerptIDs));
      if(topic)return {...base,recordID:topic.id};
    }else if(scene==="outline-batch-color-panel"){
      const topics=visibleTopics(sheet).filter(topic=>card(topic,sheet));
      if(topics.length>=2)return {...base,topicIDs:topics.slice(0,2).map(t=>t.id)};
    }else if(scene==="mindmap-cross-link-editor"||scene==="mindmap-frame-editor"){
      const ids=new Set(visibleTopics(sheet).map(topic=>topic.id));
      const record=scene==="mindmap-cross-link-editor"
        ?sheet.relationships.find(link=>link.id&&ids.has(link.source)&&ids.has(link.target))
        :sheet.boundaries.find(frame=>frame.id&&(fixedBoundaryRect(frame)||(frame.topics.length>0&&frame.topics.some(id=>ids.has(id)))));
      if(record)return {...base,recordID:record.id};
    }else return base;
  }
  return null;
}
