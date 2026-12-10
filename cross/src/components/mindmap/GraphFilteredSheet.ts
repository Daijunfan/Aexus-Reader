import type { Sheet, Topic } from "../../types/aexus";
import { entries } from "./workbookEditing";

function projectTopics(topics:Topic[],retained:ReadonlyMap<string,Topic>):Topic[] {
  const result:Topic[]=[];
  let changed=false;
  for(const topic of topics){
    const projected=retained.get(topic.id);
    if(projected)result.push(projected);
    if(projected!==topic)changed=true;
  }
  return changed?result:topics;
}

function projectGroups<T extends {topics:string[]}>(groups:T[],retained:ReadonlyMap<string,Topic>):T[] {
  const result:T[]=[];
  let changed=false;
  for(const group of groups){
    const topics=group.topics.filter(id=>retained.has(id));
    // Native displayedSheet drops empty groups, including fixed empty frames.
    if(!topics.length){changed=true;continue;}
    if(topics.length===group.topics.length)result.push(group);
    else{result.push({...group,topics});changed=true;}
  }
  return changed?result:groups;
}

/**
 * A display-only projection matching MindMapCore.Store.displayedSheet.
 * The workbook is never mutated; unchanged topics and arrays remain shared.
 */
export function projectFilteredSheet(sheet:Sheet,ids:ReadonlySet<string>|null):Sheet {
  if(ids===null)return sheet;
  const retained=new Map<string,Topic>(),ordered=entries(sheet);
  // Reversing the iterative preorder visits children before their parents.
  for(let index=ordered.length-1;index>=0;index--){
    const topic=ordered[index].topic,children=projectTopics(topic.children,retained);
    // Only the sheet root is unconditional; floating roots must have a match.
    if(topic!==sheet.root&&!ids.has(topic.id)&&!children.length)continue;
    const collapsed=children.length?false:topic.collapsed;
    retained.set(topic.id,children===topic.children&&collapsed===topic.collapsed?
      topic:{...topic,children,collapsed});
  }
  const relationships=sheet.relationships.filter(item=>retained.has(item.source)&&retained.has(item.target));
  return {
    ...sheet,
    root:retained.get(sheet.root.id)??sheet.root,
    floating:projectTopics(sheet.floating,retained),
    relationships:relationships.length===sheet.relationships.length?sheet.relationships:relationships,
    boundaries:projectGroups(sheet.boundaries,retained),
    summaries:projectGroups(sheet.summaries,retained),
  };
}
