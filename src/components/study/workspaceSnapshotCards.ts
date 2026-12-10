import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { studySession } from "../mindmap/WorkbookSession";
import { entries } from "../mindmap/workbookEditing";
import { bodyOf,commentsOf,hasRichDraft,locateCard,nodeKey,sourceOf,type CardLocation } from "./StudyCardModel";
import { sceneAction } from "./workspaceSnapshotActions";
import { type SceneContext } from "./workspaceSnapshotEvidence";
import { openSnapshotCardMenu,openSnapshotCommentMenu } from "./workspaceSnapshotCardMenu";
import type { CardPanel } from "./StudyCardPopover";

const panels=["review-actions","color","comment-actions","image","formula","hierarchy","more"] as const;
export const CARD_SCENES:readonly string[]=["card-editor",...panels.map(p=>"card-"+p+"-panel")];

function orderedPanelCards(all:CardLocation[],panel:CardPanel,reviewNodes:ReadonlySet<string>){
  return all.map(row=>({
    row,id:nodeKey(row.topic),comments:commentsOf(row.topic).length,
    content:bodyOf(row.topic).length>0||sourceOf(row.topic).excerptID!==undefined,
    review:reviewNodes.has(nodeKey(row.topic))||reviewNodes.has(row.topic.id),
  })).filter(item=>panel!=="comment-actions"||item.comments>=2).sort((left,right)=>{
    if(panel==="review-actions"&&left.review!==right.review)return left.review?-1:1;
    if(left.comments!==right.comments)return right.comments-left.comments;
    if(left.content!==right.content)return left.content?-1:1;
    return left.id<right.id?-1:left.id>right.id?1:0;
  }).map(item=>item.row);
}

export async function prepareCardScene(c:SceneContext){
  const scene=c.req.args.scene,state=useAexusStore.getState(),route=state.route,dbPath=state.dbPath;
  if(!CARD_SCENES.includes(scene)||route.kind!=="study"||!state.headlessHost)throw new Error("Node card requires an isolated study workspace");
  const study=route.studySetId,session=studySession(study),panel:CardPanel|undefined=panels.find(p=>"card-"+p+"-panel"===scene);
  const check=()=>{
    c.check();
    const current=useAexusStore.getState();
    if(current.dbPath!==dbPath||current.route!==route||!current.headlessHost)throw new Error("Card snapshot source changed");
  };
  if(c.req.studySetID&&c.req.studySetID!==study)throw new Error("Snapshot study changed");
  if(hasRichDraft(dbPath,study))throw new Error("Cannot change scene with a pending card draft");
  const active=await c.wait(()=>{check();return session.snapshot().book;},"loaded study workbook");
  const all=active.sheets.flatMap(sheet=>entries(sheet).map(row=>({...row,sheet})));
  const explicit=c.req.nodeID||c.req.args.nodeID;
  let reviewNodes:ReadonlySet<string>=new Set();
  if(panel==="review-actions"){
    const cards=await api.listFlashcards(study);check();
    if(session.snapshot().book!==active)throw new Error("Workbook changed while resolving card membership");
    reviewNodes=new Set(cards.flatMap(card=>card.studySetID===study&&card.sourceNodeID?[card.sourceNodeID]:[]));
  }
  const target=explicit?locateCard(active,explicit):panel?orderedPanelCards(all,panel,reviewNodes)[0]:all.find(row=>bodyOf(row.topic).trim())??all[0];
  if(!target)throw new Error(panel==="comment-actions"?"This study has no card with two structured comments":"No workbook node available for this scene");
  const node=target.topic,blocks=commentsOf(node);
  if(panel==="comment-actions"&&blocks.length<2)throw new Error("Comment actions scene requires at least two real structured comments");
  const interior=blocks.findIndex((block,index)=>index>0&&index<blocks.length-1&&block.content.length>0);
  const commentIndex=panel==="comment-actions"?(interior>=0?interior:1):null;
  const comment=commentIndex===null?undefined:blocks[commentIndex];
  check();
  const selection=await sceneAction(c,"mind.select",{topic:node.id,sheetID:target.sheet.id});
  if(!Array.isArray(selection.selectedNodeIDs)||!selection.selectedNodeIDs.includes(node.id))throw new Error("Mind-map selection did not commit");
  check();
  window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{id:crypto.randomUUID(),surface:"card-editor",isPresented:true,studySetID:study,nodeID:node.id}}));
  const editor=await c.wait(()=>{
    check();
    const element=c.element(".study-rich-card");
    return element?.dataset.nodeId===node.id&&element.dataset.studyId===study&&element.querySelector<HTMLTextAreaElement>("[data-card-title]")?.value===node.title?element:null;
  },"mounted rich editor on the specified node");
  c.register("floatingCardEditor",editor);
  const title=editor.querySelector<HTMLTextAreaElement>("[data-card-title]");if(title)c.register("cardTitle",title);
  let commentEntry:string|null=null;
  if(panel){
    const owner={c,editor,check};
    const menu=comment?await openSnapshotCommentMenu(owner,comment):await openSnapshotCardMenu(owner,panel);
    const {surface,control}=menu;
    if(comment)commentEntry=menu.entry;
    await c.wait(()=>{
      check();
      const enabled=surface.querySelectorAll("button:not(:disabled)").length;
      if(panel==="color")return surface.querySelectorAll("[data-color-index]").length===16&&!!surface.querySelector("[aria-pressed=true]");
      if(panel==="review-actions")return !!surface.querySelector('[data-card-membership="linked"],[data-card-membership="unlinked"]')&&enabled>=1;
      if(panel==="comment-actions")return enabled>=2&&surface.dataset.commentId===comment?.id&&editor.querySelectorAll(".study-card-comments article[data-comment-id]").length===blocks.length;
      if(panel==="formula")return enabled===9;
      if(panel==="image")return enabled===2;
      if(panel==="hierarchy")return enabled===3;
      return enabled>=3;
    },"production card actions and content");
    c.register("cardMenuControl",control);c.register("snapshotSurface",surface);
  }
  check();
  return {studySetID:study,nodeID:node.id,sourceNodeID:nodeKey(node),sheetID:target.sheet.id,
    cardEditorOpen:true,cardPanel:panel??null,commentCount:blocks.length,
    commentID:comment?.id??null,commentIndex,commentKind:comment?.kind??null,commentEntry};
}
