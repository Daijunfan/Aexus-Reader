import { assertNoOtherSnapshotDialog, excerptOverflow } from "../common/snapshotPanels";
import { checkSnapshotDrafts } from "./workspaceSnapshotDrafts";
import { onScreen, type SceneContext } from "./workspaceSnapshotEvidence";

const scopes='dialog[open],[role="dialog"],[role="menu"],[role="listbox"]';
const panels=".study-card-popover,[data-map-study-scene],#map-filter-panel,.rv-panel,.ar-reader-pop,.ar-excerpt-hud .ar-hud-palette,.ar-virtual-pages,.ar-jump,[data-reader-pen-box]";
const controls='button:not(:disabled),input:not(:disabled),textarea:not(:disabled),select:not(:disabled),[tabindex]';

function ownControl(element:HTMLElement,surface:HTMLElement) {
  const owner=element.closest(scopes);
  return onScreen(element)&&!element.closest("[inert]")&&!element.matches(':disabled,[aria-disabled="true"]')&&
    (surface.matches(scopes)?owner===surface:!owner||!surface.contains(owner));
}
function describe(surface:HTMLElement) {
  return surface.dataset.cardPanel??surface.dataset.mapStudyScene??surface.dataset.reviewSurface??
    surface.getAttribute("aria-label")??surface.className;
}
function focusSurface(c:SceneContext,surface:HTMLElement,readerEscape=false) {
  checkSnapshotDrafts(c,surface);
  const current=document.activeElement;
  const candidates=[
    ...(current instanceof HTMLElement&&surface.contains(current)?[current]:[]),
    ...(surface.hasAttribute("tabindex")?[surface]:[]),
    ...Array.from(surface.querySelectorAll<HTMLElement>(controls)),
  ];
  const accepts=(element:HTMLElement)=>ownControl(element,surface)&&(!readerEscape||
    !element.closest('input,textarea,select,[contenteditable]:not([contenteditable="false"]),[role="textbox"]'));
  const control=candidates.find(accepts);
  if(!control)throw new Error("No enabled focus target belongs to the previous panel: "+describe(surface));
  control.focus({preventScroll:true});
  checkSnapshotDrafts(c,surface);
  const active=document.activeElement;
  if(!(active instanceof HTMLElement)||!surface.contains(active)||!accepts(active))
    throw new Error("Focus did not enter the previous panel: "+describe(surface));
  return active;
}
function escapeSurface(c:SceneContext,surface:HTMLElement) {
  const active=focusSurface(c,surface,surface.matches("div.ar-reader-settings,.ar-excerpt-hud,.ar-hud-palette"));
  c.check("dismiss previous "+describe(surface)+" from "+active.tagName.toLowerCase());
  active.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",code:"Escape",bubbles:true,cancelable:true}));
}
function nextPanel(c:SceneContext) {
  const dialog=Array.from(document.querySelectorAll<HTMLDialogElement>("dialog[open]")).filter(onScreen).at(-1);
  if(dialog && !c.host.contains(dialog) && !dialog.matches(".ax-search,.ax-shortcuts"))
    throw new Error("An unknown dialog is outside the prepared workspace");
  const nested=excerptOverflow(c.host)??c.element("[data-review-export-deck-list]");
  if(nested&&(!dialog||dialog.contains(nested)))return nested;
  if(dialog)return dialog;
  const visible=Array.from(c.host.querySelectorAll<HTMLElement>(panels)).filter(onScreen);
  const inner=visible.filter(surface=>!visible.some(other=>other!==surface&&surface.contains(other)));
  const focused=inner.find(surface=>surface.contains(document.activeElement));
  return focused??inner[0]??(c.host.matches(".study-shell")?
    Array.from(document.querySelectorAll<HTMLElement>(".study-popup")).find(onScreen):null);
}
function closed(surface:HTMLElement) {
  if(surface.matches("dialog.ax-dialog,form[data-map-record][data-map-study-scene]"))return !surface.isConnected;
  return !surface.isConnected||!onScreen(surface)||surface instanceof HTMLDialogElement&&!surface.open;
}
async function dismissPanel(c:SceneContext,panel:HTMLElement) {
  checkSnapshotDrafts(c,panel);
  const virtualReader=panel.matches(".ar-virtual-pages")?panel.closest<HTMLElement>(".ar-reader"):null;
  if(panel.matches("[data-reader-pen-box]")){
    const reader=panel.closest<HTMLElement>(".ar-reader"),documentID=reader?.dataset.documentId;
    if(!reader||!c.host.contains(reader)||!documentID)throw new Error("The previous pen box lost its reader owner");
    focusSurface(c,panel);
    window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{id:crypto.randomUUID(),
      surface:"reader-pen-box",isPresented:false,documentID}}));
  }else if(panel instanceof HTMLDialogElement){
    focusSurface(c,panel);
    panel.dispatchEvent(new Event("cancel",{bubbles:false,cancelable:true}));
  }else if(panel.matches("form.ar-reader-settings")){
    // This form's Escape reaches the reader but does not close the text annotation editor.
    const cancel=Array.from(panel.querySelectorAll<HTMLButtonElement>('button[type="button"]'))
      .find(button=>["取消","Cancel"].includes(button.textContent?.trim()??"")&&ownControl(button,panel));
    if(!cancel)throw new Error("The clean text annotation editor has no cancel control");
    cancel.focus({preventScroll:true});
    checkSnapshotDrafts(c,panel);
    cancel.click();
  }else escapeSurface(c,panel);
  await c.wait(()=>closed(panel)&&(!virtualReader||virtualReader.dataset.readerPendingEdit==="false"),
    "dismissed prior workspace panel: "+describe(panel));
}

/** Drive the real innermost owner. Never click a generic Done/Save action or remove/reset a surface. */
export async function dismissWorkspaceControls(c:SceneContext) {
  checkSnapshotDrafts(c);
  const preview=c.element(".ar-rail-preview");
  if(preview){
    const slider=preview.closest(".ar-reader-footer")?.querySelector<HTMLInputElement>(".ar-page-track input");
    if(!slider)throw new Error("The previous page preview lost its progress control");
    slider.dispatchEvent(new PointerEvent("pointerout",{bubbles:true,pointerType:"mouse",relatedTarget:c.host}));
    await c.wait(()=>!preview.isConnected,"closed previous page preview");
  }
  const finder=c.element(".ar-immersive-finder");
  if(finder){
    checkSnapshotDrafts(c);
    await c.click(["关闭书页查找","Close page finder"],finder);
    await c.wait(()=>!finder.isConnected,"closed previous immersive page finder");
  }
  while(true){
    checkSnapshotDrafts(c);
    const panel=nextPanel(c);
    if(panel){await dismissPanel(c,panel);continue;}
    const editor=c.element(".study-rich-card");
    if(!editor){
      // A record can briefly lose its anchor during a layout change. Hidden is not dismissed.
      const record=c.host.querySelector<HTMLElement>("form[data-map-record][data-map-study-scene]");
      if(record){
        await c.wait(()=>!record.isConnected||onScreen(record),"previous map editor anchor or actual unmount");
        continue;
      }
      assertNoOtherSnapshotDialog();
      return;
    }
    checkSnapshotDrafts(c);
    const close=editor.querySelector<HTMLButtonElement>(":scope > header .study-card-close");
    if(!close||!onScreen(close)||close.disabled)throw new Error("The clean card editor has no active close control");
    close.focus({preventScroll:true});
    checkSnapshotDrafts(c);
    close.click();
    await c.wait(()=>!editor.isConnected,"closed prior card editor");
  }
}
