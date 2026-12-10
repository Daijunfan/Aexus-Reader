import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import { sceneContext, onScreen, type SceneContext } from "./workspaceSnapshotEvidence";
import { DOCUMENT_SCENES, documentScene } from "./workspaceSnapshotDocument";
import { READER_EXTRA_SCENES, prepareReaderScene } from "../reader/readerSnapshotScenes";
import { CARD_SCENES,prepareCardScene } from "./workspaceSnapshotCards";
import { dismissWorkspaceControls } from "./workspaceSnapshotDismiss";
import { rememberSnapshotDrafts } from "./workspaceSnapshotDrafts";
import { STUDY_SCENES, studyScene } from "./workspaceSnapshotStudy";
import { readLiveCodeTextGeometry } from "../mindmap/LiveCodeTextGeometry";
import { liveCodeInputSelector } from "../mindmap/LiveCodeDocument";
import { REVIEW_SCENES, reviewScene } from "./workspaceSnapshotReview";

export const WORKSPACE_SNAPSHOT_SCENES:readonly string[]=[
  ...DOCUMENT_SCENES,...STUDY_SCENES,...REVIEW_SCENES,...READER_EXTRA_SCENES,...CARD_SCENES,
];
const reviews=new Set<string>(REVIEW_SCENES);

/** Internal downstream operation. Native isolation and the window/route transition belong to the shell. */
export function prepareWorkspaceSnapshot(req:LiveRequest):Promise<LiveResult>|undefined {
  if(req.command!=="snapshot-prepare-workspace" || !WORKSPACE_SNAPSHOT_SCENES.includes(req.args.scene)) return undefined;
  return prepare(req);
}

async function prepare(req:LiveRequest):Promise<LiveResult> {
  const {scene,theme}=req.args;
  req.reportPhase?.("Snapshot "+scene+"/"+theme+" during workspace mount and appearance");
  const kind=scene.startsWith("document-reader")?"document":reviews.has(scene)?"review":"study";
  const state=useAexusStore.getState();
  if(!state.headlessHost) throw new Error("Workspace scene preparation requires an isolated headless host");
  if(state.route.kind!==kind || state.theme!==theme || document.documentElement.dataset.theme!==theme)
    throw new Error("The requested snapshot workspace and appearance must already be active");
  const host=document.querySelector<HTMLElement>({document:".doc-ws",study:".study-shell",review:".rv-workspace"}[kind]);
  if(!host || !onScreen(host)) throw new Error("The snapshot workspace has not mounted");
  const c=sceneContext(req,host);
  try{return await prepareMounted(c,kind);}catch(error){throw c.failure(error);}
}

async function prepareMounted(c:SceneContext,kind:"document"|"study"|"review"):Promise<LiveResult> {
  const {scene}=c.req.args,host=c.host,state=useAexusStore.getState();
  c.register("workspace",host);
  c.check("dismiss previous workspace controls");
  if(activeHost===host)await dismissWorkspaceControls(c);
  activeHost=host;
  if(state.settings["excerpt.recall-mask"]==="true") {
    c.check("reset persisted recall mask");
    await state.setSetting("excerpt.recall-mask","false");
    c.check();
  }
  c.check("prepare "+kind+" presentation and content");
  let detail:LiveResult=await (kind==="document"?documentScene(c):kind==="study"?studyScene(c):reviewScene(c));
  if(READER_EXTRA_SCENES.includes(scene)) {
    c.check("prepare reader controls for "+scene);
    c.resetRegions();
    detail={...detail,...await prepareReaderScene(c)};
  }
  if(CARD_SCENES.includes(scene)){
    c.check("prepare card content for "+scene);
    detail={...detail,...await prepareCardScene(c)};
  }
  const primaryScroll=c.element(".ar-reader:not(.ar-reader-reference) .ar-reader-scroll");
  if(primaryScroll) c.register("pdfReader",primaryScroll);
  const workspaceRegions=await c.settle();
  c.check();
  if(scene==="study-split-livecode" || scene==="mindmap-livecode") {
    c.check("measure the mounted Live Code text geometry");
    if(!host.dataset.studySetId || host.dataset.studySetId!==detail.activeStudySetID)throw new Error("Live Code belongs to a different study set");
    const pane=c.element('.study-map .lc-pane[data-map-code-state="ready"]');
    if(!pane)throw new Error("The prepared Live Code editor is no longer visible or ready");
    if(pane.querySelector(liveCodeInputSelector+'[data-composing="true"]'))throw new Error("Live Code is composing text during geometry capture");
    detail={...detail,liveCodeTextGeometry:readLiveCodeTextGeometry(pane)};
  }
  const paintedSelection=c.paintedSelection();
  rememberSnapshotDrafts(c);
  return {scene,...detail,...(paintedSelection?{paintedSelection}:{}),workspaceRegions};
}

let activeHost:HTMLElement|null=null;

/** Close the previous, unchanged workspace before the next request changes its theme or route. */
export async function dismissPreparedWorkspaceSnapshot(req: LiveRequest): Promise<void> {
  const host=activeHost;
  if (!host?.isConnected) return;
  const state=useAexusStore.getState();
  if (!state.headlessHost || !state.ready || req.signal?.aborted || !onScreen(host))
    throw new Error("The previous snapshot workspace is not available");
  const c=sceneContext(req,host);
  try {
    c.check("dismiss unchanged controls before changing appearance");
    await dismissWorkspaceControls(c);
    c.check();
  } catch (error) { throw c.failure(error); }
}
