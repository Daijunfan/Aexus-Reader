import { useAexusStore, type AppRoute } from "../../store/useAexusStore";
import { studySession } from "../mindmap/WorkbookSession";
import { hasRichDraft } from "./StudyCardModel";
import { onScreen, type SceneContext } from "./workspaceSnapshotEvidence";

interface PreparedDrafts {
  host:HTMLElement;
  db:string|null;
  requestID:string;
  route:AppRoute;
  theme:string;
  forms:Map<HTMLElement,string>;
  virtual?:{panel:HTMLElement;reader:HTMLElement;source:string};
}
let prepared:PreparedDrafts|undefined;

function sourceStamp(reader:HTMLElement) {
  const doc=useAexusStore.getState().documents.find(value=>value.id===reader.dataset.documentId&&!value.isTrashed);
  return doc?JSON.stringify([doc.id,doc.format,doc.filePath,doc.fileSize,doc.pageCount,doc.virtualPDF]):"";
}
function formState(surface:HTMLElement) {
  const belongs=(element:HTMLElement)=>{
    const owner=element.closest('dialog[open],[role="dialog"],[role="menu"],[role="listbox"]');
    return !owner||owner===surface||!surface.contains(owner);
  };
  const fields=Array.from(surface.querySelectorAll<HTMLElement>("input,textarea,select,[contenteditable=true]")).filter(belongs).map(element=>{
    if(element instanceof HTMLInputElement)return [element.tagName,element.type,element.name,element.value,element.checked,element.matches(":disabled")];
    if(element instanceof HTMLTextAreaElement||element instanceof HTMLSelectElement)return [element.tagName,element.name,element.value,element.matches(":disabled")];
    return [element.tagName,element.textContent];
  });
  const choices=Array.from(surface.querySelectorAll<HTMLElement>("[aria-pressed],[aria-checked]")).filter(belongs)
    .map(element=>[element.tagName,element.getAttribute("aria-label"),element.getAttribute("aria-pressed"),element.getAttribute("aria-checked")]);
  const pages=Array.from(surface.querySelectorAll<HTMLElement>("[data-occurrence]"))
    .map(row=>[row.dataset.occurrence,row.textContent,row.querySelector("[aria-pressed]")?.getAttribute("aria-pressed")]);
  return JSON.stringify([surface.dataset.mode,fields,choices,pages]);
}
function ownsPrepared(c:SceneContext) {
  return prepared?.host===c.host&&prepared.db===useAexusStore.getState().dbPath;
}
function ownsVirtualDraft(c:SceneContext,reader:HTMLElement) {
  const lease=prepared?.virtual;
  return !!(ownsPrepared(c)&&lease&&lease.reader===reader&&lease.panel.closest(".ar-reader")===reader&&
    onScreen(lease.panel)&&lease.source&&lease.source===sourceStamp(reader)&&
    prepared?.forms.get(lease.panel)===formState(lease.panel));
}

function expectedDialog(scene:string,dialog:HTMLDialogElement) {
  switch(scene) {
    case "document-reader-appearance":
    case "document-reader-epub-appearance":return dialog.matches(".ax-theme-right");
    case "document-reader-attach-study-set":
    case "document-reader-attach-new-study-set":return dialog.matches(".doc-attach");
    case "document-reader-open-document":return dialog.matches(".doc-picker");
    case "document-reader-virtual-pdf-editor":return dialog.matches(".ar-virtual-pages");
    case "export-page-selection-thumbnails":return dialog.matches(".doc-pdf-export,.doc-page-dialog");
    default:return false;
  }
}

/** Remember only the actual, successfully prepared scene. No form values or product state are written. */
export function rememberSnapshotDrafts(c:SceneContext) {
  c.check();
  const surfaces=Array.from(c.host.querySelectorAll<HTMLElement>(".rv-panel,dialog[open],form[data-map-record][data-map-study-scene]")).filter(onScreen);
  if(c.host.matches(".study-shell"))surfaces.push(...Array.from(document.querySelectorAll<HTMLElement>(".study-popup")).filter(onScreen));
  if(surfaces.some(surface=>surface instanceof HTMLDialogElement&&!expectedDialog(c.req.args.scene,surface)))
    throw new Error("An unexpected dialog was opened in the prepared workspace");
  const forms=new Map(surfaces.map(surface=>[surface,formState(surface)] as const));
  const {dbPath,route,theme}=useAexusStore.getState();
  prepared={host:c.host,requestID:c.req.id,db:dbPath,route,theme,forms};
  if(c.req.args.scene==="document-reader-virtual-pdf-editor"){
    const panel=c.element(".ar-virtual-pages"),reader=panel?.closest<HTMLElement>(".ar-reader");
    if(!panel||!reader||panel.dataset.mode!=="create"||!panel.querySelector("[data-occurrence]"))
      throw new Error("The prepared virtual-page draft has no actual source and page selection");
    prepared.virtual={panel,reader,source:sourceStamp(reader)};
  }
}

/** The common modal is mounted after study-split. Its search query arrives even later. */
export function rememberCommonDialog(requestID:string,dialog:HTMLDialogElement) {
  const state=useAexusStore.getState(), previous=prepared;
  if(!previous || previous.requestID!==requestID || !state.headlessHost || previous.db!==state.dbPath ||
    previous.route!==state.route || previous.theme!==state.theme ||
    state.route.kind!=="study" || !previous.host.isConnected || previous.host.dataset.studySetId!==state.route.studySetId ||
    !dialog.open || !dialog.matches(":modal") || !onScreen(dialog) ||
    dialog.closest(".aexus-shell")!==previous.host.closest(".aexus-shell") ||
    !dialog.matches(".ax-search,.ax-shortcuts,.ax-theme-right"))
    throw new Error("The common snapshot dialog lost its prepared study owner");
  previous.forms.set(dialog,formState(dialog));
}

/** Focus and Escape can blur inputs or cancel an editor, so validate before either action. */
export function checkSnapshotDrafts(c:SceneContext,surface?:HTMLElement) {
  c.check();
  const state=useAexusStore.getState();
  if(!state.headlessHost||prepared?.host===c.host&&prepared.db!==state.dbPath)
    throw new Error("The previous snapshot database or host changed");
  const editor=c.element(".study-rich-card");
  if(editor){
    const study=editor.dataset.studyId;
    if(!study||hasRichDraft(state.dbPath,study)||editor.dataset.cardTitlePending==="true")
      throw new Error("The card editor has a pending draft or title request");
    const workbook=studySession(study).snapshot();
    if(workbook.dirty||workbook.saving||workbook.conflict)
      throw new Error("The card workbook has an unfinished save or conflict");
  }
  if(c.host.querySelector('[data-workbook-editing="true"]'))
    throw new Error("The workbook editor has a pending draft");
  for(const reader of c.host.querySelectorAll<HTMLElement>('.ar-reader[data-reader-pending-edit="true"]')){
    // Only this harness's unchanged virtual-page draft may be cancelled. Other edits stay protected.
    if(reader.dataset.readerNonvirtualPending!=="false"||!ownsVirtualDraft(c,reader))
      throw new Error("The reader has a pending edit outside the prepared virtual-page draft");
  }
  if(!surface)return;
  if(surface.matches("[aria-busy=true]")||surface.querySelector('fieldset:disabled,.ax-reading-panel[aria-busy=true]')||surface.closest("[inert]"))
    throw new Error("The previous workspace surface is busy or inert");
  if(surface.matches(".ar-virtual-pages")){
    const reader=surface.closest<HTMLElement>(".ar-reader");
    if(!reader||!ownsVirtualDraft(c,reader))throw new Error("The virtual-page draft is not the unchanged prepared scene");
  }else{
    const localForm=surface instanceof HTMLDialogElement||surface.matches('form[data-map-record][data-map-study-scene]')||surface.matches(".rv-panel,.study-popup")&&
      !!surface.querySelector('textarea,input:not([type=range]):not([type=checkbox]):not([type=radio]),[contenteditable=true]');
    if(localForm&&(!prepared||!ownsPrepared(c)||prepared.route!==state.route||prepared.theme!==state.theme||
      document.documentElement.dataset.theme!==state.theme||prepared.forms.get(surface)!==formState(surface)))
      throw new Error("The previous workspace form changed after scene preparation");
  }
}
