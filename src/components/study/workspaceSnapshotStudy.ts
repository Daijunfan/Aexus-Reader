import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { SplitOrientation, StudyViewMode } from "../../types/aexus";
import { MAP_EDITOR_SCENES, prepareMapEditorScene, selectMapEditorTarget } from "./workspaceSnapshotMap";
import { updateStudy } from "./StudyControls";
import { liveCodeInputSelector,readLiveCodeText } from "../mindmap/LiveCodeDocument";
import { navigator, sceneAction, setChrome } from "./workspaceSnapshotActions";
import { decoded, observeMap, observePage, onScreen, type SceneContext } from "./workspaceSnapshotEvidence";

export const STUDY_SCENES=[
  ...MAP_EDITOR_SCENES,
  "study-split","study-split-doc-left","study-split-doc-top","study-split-map-top","study-split-inspector","study-split-livecode",
  "mindmap-livecode","mindmap-detail","outline","study-navigator","research-drawer","study-drawer","study-thumbnails","study-bookmarks","study-excerpts",
  "study-comparison","page-jump-panel","export-page-selection-thumbnails","workspace-split-layout-panel","study-quick-manage-panel","study-attach-documents-panel","document-list-panel",
] as const;

const defaultRootScenes=new Set([
  "study-split","study-split-inspector","study-split-livecode","mindmap-livecode","mindmap-frame-editor","study-split-doc-left","study-split-doc-top","study-split-map-top","research-drawer","mindmap-detail",
]);

function activePopup() {
  const pop=document.querySelector<HTMLElement>(".study-popup");
  return pop && onScreen(pop)?pop:null;
}
async function studyPopup(c:SceneContext,labels:string[]) {
  await c.click(labels);
  return c.wait(activePopup,"the active study popover");
}

async function comparison(c:SceneContext,primaryID:string) {
  const scope=c.element(".study-doc");
  if(!scope) throw new Error("The primary document pane is not visible");
  const menu=await studyPopup(c,["更多","More"]);
  await c.click(["开启双文对照","Compare documents"],menu);
  const reference=await c.region("referenceDocumentPane",".study-reference");
  const read=await c.region("referenceReader",".study-reference .ar-reader-reference");
  const candidates=Array.from(reference.querySelectorAll<HTMLOptionElement>(".study-reference-picker option"));
  const docs=useAexusStore.getState().documents;
  const target=candidates.find(o=>o.value!==primaryID && docs.some(d=>d.id===o.value&&!d.isTrashed&&d.format==="pdf"&&d.pageCount>0));
  if(!target) throw new Error("The study comparison requires two distinct attached PDFs");
  let current=read;
  if(reference.dataset.referenceDocumentId!==target.value){
    const picker=reference.querySelector<HTMLSelectElement>(".study-reference-picker select");
    if(!picker)throw new Error("Reference document selection unavailable");
    picker.value=target.value;picker.dispatchEvent(new Event("change",{bubbles:true}));
    current=await c.wait(()=>{
      const row=c.element(".study-reference .ar-reader-reference");
      return row?.dataset.documentId===target.value?row:null;
    },"selected secondary reader");
    c.register("referenceReader",current);
  }
  await c.wait(()=>reference.dataset.referenceDocumentId===target.value && current.dataset.documentId===target.value,"reference identity");
  const image=await c.wait(()=>Array.from(current.querySelectorAll<HTMLImageElement>(".ar-reader-page > img")).find(decoded),"decoded reference PDF page");
  c.register("referencePage",image);
  const first=scope.querySelector(".ar-reader:not(.ar-reader-reference)")?.getBoundingClientRect();
  const second=reference.getBoundingClientRect();
  if(!first || first.right>second.left+1 || Math.abs(first.top-second.top)>1 || second.height<=0)
    throw new Error("Reference and primary PDFs did not render side by side");
  return {referenceDocumentID:target.value,referenceTopDeltaPt:Math.abs(first.top-second.top)};
}

export async function studyScene(c:SceneContext) {
  const scene=c.req.args.scene,state=useAexusStore.getState(),route=state.route;
  if(route.kind!=="study" || (c.req.studySetID && route.studySetId!==c.req.studySetID)) throw new Error("Snapshot study route changed");
  const study=state.studySets.find(s=>s.id===route.studySetId&&!s.isTrashed);
  if(!study) throw new Error("Snapshot study set missing");
  const compare=scene==="study-comparison",secondaryJump=scene==="reader-secondary-page-jump-panel";
  const outline=scene==="outline" || scene.startsWith("outline-"),solo=scene.startsWith("mindmap-"),code=scene==="mindmap-livecode"||scene==="study-split-livecode";
  const orientation:SplitOrientation=scene.endsWith("-doc-top")?"topDocBottomMap":scene.endsWith("-map-top")?"topMapBottomDoc":
    scene.endsWith("-doc-left")||compare||outline?"leftDocRightMap":"leftMapRightDoc";
  const view:StudyViewMode=compare?"docOnly":outline?"splitDocAndOutline":solo?"mindMapOnly":"splitDocAndMindMap";
  await setChrome(c,"immersive",false,".study-exit-immersive");
  const prior=c.element(".study-reference");
  if(prior){
    await c.click(["关闭双文对照","Close comparison"],prior);
    await c.wait(()=>!c.element(".study-reference"),"closed former reference");
  }
  const stage=await c.region("studyWorkspace",".study-stage");
  const splitter=stage.querySelector(".study-splitter");
  if(study.viewMode!==view || study.splitOrientation!==orientation || Math.abs(study.splitRatio-.54)>.00001 ||
    stage.dataset.studyMode!==view || (!compare&&!solo && splitter?.getAttribute("aria-valuenow")!=="54")){
    c.check("persist requested study mode and split layout");
    await updateStudy(study.id,()=>{c.check();return {viewMode:view,splitOrientation:orientation,splitRatio:.54};});
    await sceneAction(c,"study.reload-layout",{studySetID:study.id});
  }
  await c.wait(()=>stage.dataset.studyMode===view,"requested study presentation");
  await setChrome(c,"library",scene==="study-navigator",".study-side");
  await setChrome(c,"inspector",scene==="research-drawer",".study-research");
  let map:HTMLElement|undefined;
  let preparePanel:(()=>ReturnType<typeof prepareMapEditorScene>)|undefined;
  if(!compare) {
    map=await c.region("synthesisPane",".study-map");
    await c.region("mindMapToolbar",".mm-bar");
    const telemetry=await sceneAction(c,"mind.mode",{value:outline?"outline":code?"code":"map"});
    if(!(Number(telemetry.nodeCount)>0) || telemetry.studySetID!==study.id)
      throw new Error("Snapshot requires the active study workbook and a real topic");
    const target=MAP_EDITOR_SCENES.some(id=>id===scene)?await selectMapEditorTarget(c,study.id,telemetry.activeSheetID):undefined;
    if(outline){
      c.check("load active worksheet for topic selection");
      const {workbook}=await api.getStudyWorkbook(study.id);
      const sheet=workbook.sheets.find(s=>s.id===(target?.sheetID??telemetry.activeSheetID));
      if(!sheet)throw new Error("The active workbook sheet is unavailable");
      const focus=(sheet.root.collapsed?undefined:sheet.root.children[0])??sheet.floating[0];
      if(focus) {
        const chosen=await sceneAction(c,"mind.select",{topic:focus.id,sheetID:sheet.id});
        if(!Array.isArray(chosen.selectedNodeIDs)||!chosen.selectedNodeIDs.includes(focus.id))throw new Error("Topic selection did not apply");
      }
      await c.region("outline",focus?".mm-outline [role=treeitem][aria-selected=true]":".mm-outline [role=treeitem]");
    }else if(defaultRootScenes.has(scene)) {
      c.check("resolve the active worksheet root");
      const {workbook}=await api.getStudyWorkbook(study.id);
      const sheet=workbook.sheets.find(item=>item.id===(target?.sheetID??telemetry.activeSheetID));
      if(!sheet)throw new Error("The active worksheet could not be matched to the study workbook");
      const chosen=await sceneAction(c,"mind.select",{topic:"root",sheetID:sheet.id});
      if(chosen.studySetID!==study.id || chosen.activeSheetID!==sheet.id || !Array.isArray(chosen.selectedNodeIDs) ||
        chosen.selectedNodeIDs.length!==1 || chosen.selectedNodeIDs[0]!==sheet.root.id)
        throw new Error("The mounted worksheet did not select its single root topic");
      c.requirePaintedRoot(study.id,sheet.id,sheet.root.id);
    }else await sceneAction(c,"mind.clear");
    await c.toggle(["格式检查器","Format inspector"],scene==="study-split-inspector","aria-pressed",map);
    if(scene==="study-split-inspector") {
      await c.region("mapInspector",".mi-panel");
      await c.region("inspectorControls",".mi-panel .mi-scroll");
    }
    if(code) {
      const status=await c.region("liveCodeStatus",'.study-map .lc-pane[data-map-code-state="ready"] .lc-status.lc-ok');
      const pane=status.closest<HTMLElement>(".lc-pane");
      if(!pane || !map.contains(pane))throw new Error("The Live Code status does not belong to the active study map");
      const editor=await c.wait(()=>{
        if(!onScreen(pane) || pane.dataset.mapCodeState!=="ready")return false;
        const inputs=Array.from(pane.querySelectorAll<HTMLElement>(liveCodeInputSelector))
          .filter(el=>onScreen(el) && el.isContentEditable);
        const surfaces=inputs.length?inputs:Array.from(pane.querySelectorAll("textarea")).filter(onScreen);
        if(surfaces.length>1)throw new Error("Several visible Live Code editors match the same pane");
        const source=surfaces[0];
        if(!source || source.dataset.composing==="true")return false;
        return readLiveCodeText(source).trim()?source:false;
      },"serialized source in the active Live Code editor");
      c.register("liveCodeEditor",editor);
    }
    if(!outline) await observeMap(c);
    if(target) preparePanel=()=>prepareMapEditorScene(c,study.id,target);
  }else if(c.element(".study-map")) throw new Error("Comparison scene unexpectedly rendered a map");
  if(scene==="research-drawer") await c.region("researchDrawer",".study-research");
  if(scene==="study-navigator") await c.region("studyNavigator",".study-side");
  if(solo) {
    if(c.element(".study-doc")) throw new Error("A document pane is visible in the map-only scene");
    return {activeStudySetID:study.id,...(await preparePanel?.())};
  }
  const docPane=await c.region("documentPane",".study-doc");
  const reader=await c.region("pdfReader",".study-doc .ar-reader:not(.ar-reader-reference)"),docID=reader.dataset.documentId;
  const doc=state.documents.find(d=>d.id===docID && !d.isTrashed && study.documentIDs.includes(d.id));
  if(!doc || (doc.format!=="pdf" && doc.format!=="epub") || (c.req.documentID && doc.id!==c.req.documentID))
    throw new Error("This scene requires a mounted PDF or EPUB belonging to the study set");
  await observePage(c,doc.format==="epub");
  await sceneAction(c,"reader.tool",{value:"selectText"});
  if(!c.element(".ar-mode-continuous")) await sceneAction(c,"reader.mode",{value:"continuous"});
  await setChrome(c,"progress",true,".ar-reader-footer");
  await setChrome(c,"tabs",true,".study-doc-tabs");
  const scroll=c.element(".ar-reader-scroll");
  if(scroll && getComputedStyle(scroll).filter!=="none")await sceneAction(c,"reader.brightness",{value:"1"});
  if(c.element(".ar-reader-page[data-shows-annotations=false]"))await sceneAction(c,"reader.annotations",{value:"true"});
  const drawers:Record<string,number>={"study-drawer":0,"study-thumbnails":5,"study-bookmarks":1,"study-excerpts":2};
  const tab=drawers[scene]??null;
  if(tab===5 && doc.format!=="pdf") throw new Error("Thumbnail scene requires a real PDF");
  await navigator(c,tab);
  await observePage(c,doc.format==="epub");
  let reference:Record<string,unknown>={};
  if(compare||secondaryJump){
    if(doc.format!=="pdf")throw new Error("Comparison snapshots require a primary PDF");
    reference=await comparison(c,doc.id);
  }
  if(compare) return {activeStudySetID:study.id,activeDocumentID:doc.id,...reference,paneArrangement:"side-by-side",topDeltaPt:reference.referenceTopDeltaPt};
  if(!map)throw new Error("The split scene is missing its map");
  const horizontal=orientation.startsWith("left"),mapFirst=orientation==="leftMapRightDoc"||orientation==="topMapBottomDoc";
  const a=map.getBoundingClientRect(),b=docPane.getBoundingClientRect();
  const seam=horizontal?Math.abs(a.y-b.y):Math.abs(a.x-b.x);
  const first=mapFirst?a:b,second=mapFirst?b:a;
  // The actual separator is a 1 CSS px grid track. The general evidence picker
  // requires both dimensions to exceed 1 px, as appropriate for content and controls.
  const divider=stage.querySelector<HTMLElement>(":scope > .study-splitter[role=separator]");
  if(!divider?.isConnected || !divider.getClientRects().length || !onScreen(stage) ||
     getComputedStyle(divider).visibility!=="visible" || getComputedStyle(divider).opacity==="0" ||
     divider.getAttribute("aria-valuenow")!=="54" || divider.getAttribute("aria-orientation")!==(horizontal?"vertical":"horizontal"))
    throw new Error("The active study stage did not render its 54% split separator");
  const d=divider.getBoundingClientRect(),s=stage.getBoundingClientRect();
  const start=horizontal?"left":"top",end=horizontal?"right":"bottom",size=horizontal?"width":"height";
  const crossStart=horizontal?"top":"left",crossEnd=horizontal?"bottom":"right";
  const thickness=d[size],available=s[size]-thickness;
  const minimum=Math.min(220,available/2);
  const expected=Math.min(available-minimum,Math.max(minimum,available*.54));
  const extentErrors=[first[start]-s[start],first[end]-d[start],d[end]-second[start],second[end]-s[end],
    ...[first,d,second].flatMap(rect=>[rect[crossStart]-s[crossStart],rect[crossEnd]-s[crossEnd]])];
  if(available<=0 || Math.abs(thickness-1)>.1 || Math.abs(first[size]-expected)>1 || extentErrors.some(delta=>Math.abs(delta)>1))
    throw new Error(`Rendered ${orientation} split disagrees with its panes: leading ${first[size]} (expected ${expected}), divider ${thickness}, edge deltas ${extentErrors.join(", ")}`);

  if(scene==="page-jump-panel") {
    const menu=await studyPopup(c,["更多","More"]);
    await c.click(doc.format==="epub"?["跳转到指定章节…","Go to chapter…"]:["跳转到指定页码…","Go to page number…"],menu);
    const pop=await c.wait(()=>{const popup=activePopup();return popup?.querySelector(".study-workspace-jump")?popup:null;},"workspace page jump popover");
    const form=await c.wait(()=>pop.querySelector<HTMLElement>(".study-workspace-jump form"),"workspace page navigation controls");
    if(!onScreen(form)||form.closest<HTMLElement>(".study-workspace-jump")?.dataset.documentId!==doc.id || !form.querySelector("input")?.value)
      throw new Error("Page navigation did not read the primary document");
    c.register("snapshotSurface",pop);
  }
  if(scene==="export-page-selection-thumbnails") {
    if(doc.format!=="pdf")throw new Error("Export page selection requires a PDF");
    const menu=await studyPopup(c,["更多","More"]);
    await c.click(["导出学习集","Export study set"],menu);
    await c.click(["带批注 PDF (.pdf)","Annotated PDF (.pdf)"],menu);
    const exportDialog=await c.region("exportConfiguration","dialog.doc-pdf-export[open]");
    await c.click(["选择页面…","Select pages…"],exportDialog);
    const picker=await c.region("snapshotSurface","dialog.doc-page-dialog[open]");
    await c.wait(()=>{
      const cells=Array.from(picker.querySelectorAll<HTMLElement>(".doc-page-thumb")).filter(onScreen);
      return cells.length>0 && cells.every(cell=>decoded(cell.querySelector("img")) && cell.closest("button")?.getAttribute("aria-pressed")==="true");
    },"decoded and selected export page thumbnails");
  }
  const panels:Record<string,[string[],string]>={
    "workspace-split-layout-panel":[["分栏布局","Split layout"],".sp-split-card, .study-option"],
    "study-quick-manage-panel":[[study.title],"form input"],
    "study-attach-documents-panel":[["关联文档","Attach document"],"input[type=search]"],
    "document-list-panel":[["切换文档","Switch document"],".study-document-select"],
  };
  const panel=panels[scene];
  if(panel) {
    const pop=await studyPopup(c,panel[0]);
    const control=await c.wait(()=>Array.from(pop.querySelectorAll<HTMLElement>(panel[1])).find(onScreen),"rendered study menu content");
    c.register("snapshotSurface",pop);c.register("studyMenuControl",control);
  }
  return {activeStudySetID:study.id,activeDocumentID:doc.id,...reference,...(await preparePanel?.()),paneArrangement:horizontal?"side-by-side":"stacked",
    splitDividerThicknessPt:thickness,splitLeadingFraction:first[size]/available,topDeltaPt:horizontal?seam:null,leftDeltaPt:horizontal?null:seam};
}
