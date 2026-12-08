import { studyPanels, type StudyMapSceneTarget } from "../mindmap/StudyMapSceneTargets";
import { sceneAction } from "./workspaceSnapshotActions";
import { onScreen, type SceneContext } from "./workspaceSnapshotEvidence";

export const MAP_EDITOR_SCENES=studyPanels;

export async function selectMapEditorTarget(c:SceneContext,studyID:string,activeSheetID:unknown):Promise<StudyMapSceneTarget> {
  const scene=c.req.args.scene;
  const result=await sceneAction(c,"mind.study-snapshot-target",{scene,studySetID:studyID});
  const {sheetID,sheetIndex,recordID,topicIDs}=result;
  if(result.scene!==scene || result.studySetID!==studyID || typeof sheetID!=="string" || !sheetID ||
      typeof sheetIndex!=="number" || !Number.isSafeInteger(sheetIndex) || sheetIndex<0)
    throw new Error("The study workbook could not resolve the requested worksheet");
  if(recordID!==undefined && (typeof recordID!=="string" || !recordID))throw new Error("Invalid workbook record");
  if(topicIDs!==undefined && (!Array.isArray(topicIDs) || topicIDs.some(id=>typeof id!=="string" || !id)))throw new Error("Invalid workbook topics");
  if(scene==="outline-batch-color-panel" && (!Array.isArray(topicIDs) || new Set(topicIDs).size<2))
    throw new Error("Batch color requires two distinct visible workbook topics");
  if(activeSheetID!==sheetID) {
    const selected=await sceneAction(c,"mind.sheet",{value:String(sheetIndex),studySetID:studyID});
    if(selected.applied!==true || selected.studySetID!==studyID || selected.activeSheetID!==sheetID || selected.sheetIndex!==sheetIndex)
      throw new Error("The requested worksheet did not become active");
  }
  return {sheetID,sheetIndex,...(typeof recordID==="string"?{recordID}:{}),...(Array.isArray(topicIDs)?{topicIDs}: {})};
}

export async function prepareMapEditorScene(c:SceneContext, studyID:string, target:StudyMapSceneTarget) {
  const scene=c.req.args.scene,{sheetID,recordID}=target;
  const mode=scene.startsWith("outline-")?"outline":"map";
  if(c.element(".study-map .mm-workspace")?.dataset.mapMode!==mode)
    throw new Error("The requested workbook mode is unavailable");
  const result=await sceneAction(c,"mind.study-snapshot-panel",{scene,studySetID:studyID,sheetID,...(recordID?{recordID}:{})});
  if(result.scene!==scene || result.studySetID!==studyID || result.sheetID!==sheetID)
    throw new Error("The editor did not acknowledge the requested study, sheet and panel");
  const needsRecord=scene.endsWith("-editor") || scene==="mindmap-hierarchy-row-options-panel";
  if(needsRecord && (!recordID || result.recordID!==recordID))
    throw new Error("The requested workbook editor has no selected record");
  const panel=await c.region("snapshotSurface",'[data-map-study-scene="'+scene+'"]');
  const control=await c.wait(()=>Array.from(panel.querySelectorAll<HTMLElement>(
    'button:not(:disabled),input:not(:disabled),textarea:not(:disabled),select:not(:disabled),[role=menuitem],[role=checkbox]',
  )).find(onScreen),"the requested workbook panel controls");
  c.register("workspacePanelControl",control);
  return {activeSheetID:sheetID,...(needsRecord?{selectedRecordID:result.recordID}:{})};
}
