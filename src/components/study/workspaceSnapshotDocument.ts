import { useAexusStore } from "../../store/useAexusStore";
import { navigator, sceneAction, setChrome } from "./workspaceSnapshotActions";
import { decoded, observePage, onScreen, type SceneContext } from "./workspaceSnapshotEvidence";
import { snapshotAppearanceReady } from "../common/snapshotPanels";
import { activateShelfPreview } from "../library/ShelfItem";

export const DOCUMENT_SCENES=[
  "document-reader","document-reader-horizontal","document-reader-two-page","document-reader-immersive",
  "document-reader-research","document-reader-library","document-reader-tabs-hidden","document-reader-dimmed","document-reader-progress-hidden",
  "document-reader-drawer","document-reader-thumbnails","document-reader-bookmarks","document-reader-excerpts",
  "document-reader-appearance","document-reader-attach-study-set","document-reader-attach-new-study-set","document-reader-open-document",
  "document-reader-epub","document-reader-epub-appearance","document-reader-epub-immersive",
] as const;

export async function documentScene(c:SceneContext) {
  const scene=c.req.args.scene, state=useAexusStore.getState(), route=state.route;
  if(route.kind!=="document" || (c.req.documentID && c.req.documentID!==route.documentId)) throw new Error("Snapshot document route changed");
  const doc=state.documents.find(d=>d.id===route.documentId && !d.isTrashed);
  const epub=scene.startsWith("document-reader-epub"), format=epub?"epub":"pdf";
  if(doc?.format!==format) throw new Error("This scene requires a real "+format.toUpperCase()+" document in the isolated database");
  const reader=await c.region("documentPane",".ar-reader");
  if(reader.dataset.documentId!==doc.id) throw new Error("The requested source is not mounted");
  await setChrome(c,"immersive",false,".doc-immersive-exit");
  await setChrome(c,"library",scene==="document-reader-library",".doc-sidebar");
  await setChrome(c,"inspector",scene==="document-reader-research",".study-research");
  await setChrome(c,"tabs",scene!=="document-reader-tabs-hidden",".doc-ws-tabs");
  await observePage(c,epub);
  const display=scene==="document-reader-two-page"?"spread":scene==="document-reader-horizontal"?"single":"continuous";
  if(!c.element(".ar-page-stack.ar-mode-"+display)) await sceneAction(c,"reader.mode",{value:display});
  const {viewport}=await sceneAction(c,"reader.viewport");
  const position=viewport as {pageCount?:number;pageIndex?:number}|undefined;
  if(!position?.pageCount)throw new Error("The selected source has no renderable pages");
  const opened=Math.max(0,Math.min(position.pageCount-1,doc.currentPage));
  if(position.pageIndex!==opened)await sceneAction(c,"reader.page",{value:String(opened)});
  await sceneAction(c,"reader.tool",{value:"selectText"});
  const dimmed=scene==="document-reader-dimmed",scroll=c.element(".ar-reader-scroll");
  if(!scroll||getComputedStyle(scroll).filter!==(dimmed?"brightness(0.55)":"none"))
    await sceneAction(c,"reader.brightness",{value:dimmed?"0.55":"1"});
  if(c.element(".ar-reader-page[data-shows-annotations=false]"))await sceneAction(c,"reader.annotations",{value:"true"});
  await setChrome(c,"progress",scene!=="document-reader-progress-hidden",".ar-reader-footer");
  const tab=scene.endsWith("-thumbnails")?5:scene.endsWith("-bookmarks")?1:scene.endsWith("-excerpts")?2:0;
  const showsNavigator=epub || ["document-reader","document-reader-progress-preview","document-reader-drawer","document-reader-thumbnails","document-reader-bookmarks","document-reader-excerpts"].includes(scene);
  if(!scene.endsWith("-immersive")) await navigator(c,showsNavigator?tab:null);
  if(scene.endsWith("-immersive")){
    await setChrome(c,"immersive",true,".doc-immersive-exit");
    await c.wait(()=>!c.element(".ar-reader-footer")&&!c.element(".ar-reader-header"),"immersive reader chrome");
  }
  if(scene.endsWith("-appearance")){
    await c.click(["阅读外观","Reading appearance"]);
    const appearance=await c.region("snapshotSurface","dialog.ax-theme-right[open]");
    if(appearance.dataset.appearanceExpanded!=="true") await c.click(["更多设置","More settings"],appearance);
    await c.wait(()=>appearance.dataset.appearanceExpanded==="true"&&snapshotAppearanceReady(appearance),"expanded native reading controls");
    if(epub) await c.region("epubTypography",".ax-type-settings");
  }else if(scene.includes("-attach-")){
    await c.click(["加入学习集","Add to study set"]);
    const dialog=await c.region("snapshotSurface","dialog.doc-attach[open]");
    const create=scene.endsWith("-new-study-set");
    await c.toggle(create?["新建学习集","New study set"]:["已有学习集","Existing study set"],true,"aria-pressed",dialog);
    await c.region("attachDestination",create?".doc-attach input[required]":".doc-attach-results");
  }else if(scene==="document-reader-open-document"){
    await c.click(["打开文档","Open document"]);
    await c.region("snapshotSurface","dialog.doc-picker[open]");
    await c.region("documentPickerList",".doc-picker .doc-browser-list");
  }
  if(scene.endsWith("-library")) await c.region("documentLibrary",".doc-sidebar");
  if(scene==="document-reader-research") await c.region("researchDrawer",".study-research");
  if(!scene.endsWith("-immersive") && scene!=="document-reader-progress-hidden") await c.region("readerProgressRail",".ar-reader-footer");
  await observePage(c,epub,display==="spread");
  await c.wait(()=>{
    const covers=Array.from(c.host.querySelectorAll<HTMLElement>(".doc-ws-tabs .doc-tab-cover > .al-cover[data-cover-ready]")).filter(onScreen);
    let ready=true;
    for(const cover of covers){
      const id=cover.closest<HTMLElement>('button[role="tab"][data-document-id]')?.dataset.documentId??"unknown";
      if(cover.dataset.coverReady==="failed")throw new Error("Document tab cover failed to load: "+id);
      if(cover.dataset.coverReady==="pending")activateShelfPreview(cover);
      if(cover.dataset.coverReady!=="ready"){ready=false;continue;}
      const image=cover.querySelector<HTMLImageElement>("img");
      if(image?.complete&&(!image.naturalWidth||!image.naturalHeight))throw new Error("Document tab cover could not be decoded: "+id);
      if(image&&!decoded(image))ready=false;
    }
    return ready;
  },"decoded visible document tab covers");
  return {activeDocumentID:doc.id};
}
