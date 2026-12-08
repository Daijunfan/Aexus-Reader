import { useAexusStore } from "../../store/useAexusStore";
import { studySession } from "../mindmap/WorkbookSession";
import { entries } from "../mindmap/workbookEditing";
import { bodyOf,commentsOf,hasRichDraft,locateCard } from "./StudyCardModel";
import { sceneAction } from "./workspaceSnapshotActions";
import { onScreen,type SceneContext } from "./workspaceSnapshotEvidence";
import type { CardPanel } from "./StudyCardPopover";

const panels=["review-actions","color","comment-actions","image","formula","hierarchy","more"] as const;
export const CARD_SCENES:readonly string[]=["card-editor",...panels.map(p=>"card-"+p+"-panel")];

export async function prepareCardScene(c:SceneContext){
  const scene=c.req.args.scene,state=useAexusStore.getState(),route=state.route;
  if(!CARD_SCENES.includes(scene)||route.kind!=="study"||!state.headlessHost)throw new Error("Node card requires an isolated study workspace");
  const study=route.studySetId,session=studySession(study),panel:CardPanel|undefined=panels.find(p=>"card-"+p+"-panel"===scene);
  if(c.req.studySetID&&c.req.studySetID!==study)throw new Error("Snapshot study changed");
  if(hasRichDraft(state.dbPath,study))throw new Error("Cannot change scene with a pending card draft");
  const active=await c.wait(()=>session.snapshot().book,"loaded study workbook");
  const all=active.sheets.flatMap(sheet=>entries(sheet).map(row=>({...row,sheet})));
  const explicit=c.req.nodeID||c.req.args.nodeID;
  const target=explicit?locateCard(active,explicit):panel==="comment-actions"?all.find(r=>commentsOf(r.topic).length>=2):all.find(r=>bodyOf(r.topic).trim())??all[0];
  if(!target)throw new Error(panel==="comment-actions"?"This study has no card with two structured comments":"No workbook node available for this scene");
  const node=target.topic,blocks=commentsOf(node);
  if(panel==="comment-actions"&&blocks.length<2)throw new Error("Comment actions scene requires at least two real structured comments");
  const selection=await sceneAction(c,"mind.select",{topic:node.id,sheetID:target.sheet.id});
  if(!Array.isArray(selection.selectedNodeIDs)||!selection.selectedNodeIDs.includes(node.id))throw new Error("Mind-map selection did not commit");
  c.check();
  window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{id:crypto.randomUUID(),surface:"card-editor",isPresented:true,studySetID:study,nodeID:node.id}}));
  const editor=await c.wait(()=>{
    const el=c.element(".study-rich-card");
    return el?.dataset.nodeId===node.id&&el.dataset.studyId===study&&el.querySelector<HTMLInputElement>("[data-card-title]")?.value===node.title?el:null;
  },"mounted rich editor on the specified node");
  c.register("floatingCardEditor",editor);
  const title=editor.querySelector<HTMLInputElement>("[data-card-title]");if(title)c.register("cardTitle",title);
  if(panel){
    const blockID=panel==="comment-actions"?blocks[0].id:undefined;
    const button=await c.wait(()=>Array.from(editor.querySelectorAll<HTMLButtonElement>("[data-card-trigger]"))
      .find(b=>b.dataset.cardTrigger===panel&&(!blockID||b.dataset.commentId===blockID)&&!b.disabled),"card toolbar control");
    // nearest preserves a visible control and scrolls the paper only when needed.
    button.scrollIntoView({block:"nearest",inline:"nearest"});
    await c.wait(()=>onScreen(button),"visible card toolbar control");
    if(button.getAttribute("aria-expanded")!=="true")button.click();
    const surface=await c.wait(()=>{
      const el=c.element("[data-card-panel="+panel+"]");
      return el&&button.getAttribute("aria-expanded")==="true"&&(!blockID||el.dataset.commentId===blockID)?el:null;
    },"visible anchored card menu");
    await c.wait(()=>{
      const enabled=surface.querySelectorAll("button:not(:disabled)").length;
      if(panel==="color")return surface.querySelectorAll("[data-color-index]").length===16&&!!surface.querySelector("[aria-pressed=true]");
      if(panel==="review-actions")return !!surface.querySelector('[data-card-membership="linked"],[data-card-membership="unlinked"]')&&enabled>=1;
      if(panel==="comment-actions")return enabled>=2&&editor.querySelectorAll(".study-card-comments article[data-comment-id]").length===blocks.length;
      if(panel==="formula")return enabled===9;
      if(panel==="image")return enabled===2;
      if(panel==="hierarchy")return enabled===3;
      return enabled>=3;
    },"production card actions and content");
    c.register("cardMenuControl",button);c.register("snapshotSurface",surface);
  }
  return {studySetID:study,nodeID:node.id,cardEditorOpen:true,cardPanel:panel??null,commentCount:blocks.length};
}
