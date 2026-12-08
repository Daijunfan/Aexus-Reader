import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import { sceneContext, onScreen, type SceneContext } from "./workspaceSnapshotEvidence";
import { DOCUMENT_SCENES, documentScene } from "./workspaceSnapshotDocument";
import { READER_EXTRA_SCENES, prepareReaderScene } from "../reader/readerSnapshotScenes";
import { CARD_SCENES,prepareCardScene } from "./workspaceSnapshotCards";
import { hasRichDraft } from "./StudyCardModel";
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
  await dismissPrevious(c);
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
  return {scene,...detail,...(paintedSelection?{paintedSelection}:{}),workspaceRegions};
}

let activeHost:HTMLElement|null=null;
async function dismissPrevious(c:SceneContext) {
  if(activeHost!==c.host) return;
  const preview=c.element(".ar-rail-preview");
  if(preview){
    const slider=preview.closest(".ar-reader-footer")?.querySelector<HTMLInputElement>(".ar-page-track input");
    if(slider){
      slider.dispatchEvent(new PointerEvent("pointerout",{bubbles:true,pointerType:"mouse",relatedTarget:c.host}));
      await c.wait(()=>!preview.isConnected,"closed previous page preview");
    }
  }
  // Close surfaces left by a prior capture via their production dismissal handlers.
  for(let i=0;i<5;i++) {
    c.check();
    const dialog=Array.from(c.host.querySelectorAll<HTMLDialogElement>("dialog[open]")).filter(onScreen).at(-1);
    const popup=c.element(".study-card-popover,[data-map-study-scene],#map-filter-panel") ?? c.element(".rv-panel,.ar-reader-pop,.ar-virtual-pages,.ar-jump,[data-reader-pen-box]") ??
      (c.host.matches(".study-shell")?document.querySelector<HTMLElement>(".study-popup"):null);
    if(dialog instanceof HTMLDialogElement) {
      dialog.dispatchEvent(new Event("cancel",{bubbles:false,cancelable:true}));
      await c.wait(()=>!dialog.isConnected||!dialog.open,"dismissed prior reader dialog");
    }else if(popup && onScreen(popup)){
      if(popup.matches("[data-reader-pen-box]")) {
        const docID=popup.closest<HTMLElement>(".ar-reader")?.dataset.documentId;
        window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{id:crypto.randomUUID(),surface:"reader-pen-box",isPresented:false,documentID:docID}}));
        await c.wait(()=>!popup.isConnected,"closed prior pen box");
        continue;
      }
      const close=c.button(["关闭","Close","完成","Done","取消","Cancel"],popup);
      if(close) close.click();
      else popup.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}));
      await c.wait(()=>!popup.isConnected||!onScreen(popup),"dismissed prior workspace panel");
    }else {
      const editor=c.element(".study-rich-card");
      if(!editor)break;
      if(hasRichDraft(useAexusStore.getState().dbPath,editor.dataset.studyId??""))throw new Error("The card editor has a pending draft");
      await c.click(["收起卡片编辑器","Close card editor"],editor);
      await c.wait(()=>!editor.isConnected,"closed prior card editor");
    }
  }
}
