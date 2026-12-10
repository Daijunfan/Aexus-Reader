import type { SheetLayout, Workbook } from "../../types/aexus";
import type { GraphCameraHandle } from "./GraphSurface";
import type { Box } from "./GraphSurfaceGeometry";
import type { MapTelemetry } from "./MapLiveCommands";
import type { MapReplayObservation } from "./MapReplay";
import { readMapDomFrames } from "./MapSceneControls";

export interface ReplayEditorObservationOwner {
  host():HTMLElement|null;
  book():Workbook;
  camera():GraphCameraHandle|null;
  layout():SheetLayout|null;
  inspect():MapTelemetry;
  history():{undoCount:number;redoCount:number};
  composing():boolean;
  dirty():boolean;
}

const transientSelectors = {
  annotations:".ma-dialog[open]", templates:".mtg-gallery", presentation:".mp-stage[open]",
  outlineNotes:".mm-outline-notes", outlineMenu:".mm-outline-menu", taskEditor:".mm-task-pop",
  codeMenu:".lc-menu", canvasMenu:".gs-context", zoomMenu:".gs-zoom", sheetMenu:".mm-sheet-menu",
  workspaceMenu:".mm-menu:not(.mm-sheet-menu)", search:".mm-searchbox", filters:"#map-filter-panel",
  insert:"[data-map-detail=insert]", topicDetail:".td-panel"
};

function hostFrames(frames:Record<string,Box>,host:HTMLElement) {
  const origin=host.getBoundingClientRect();
  const result:Record<string,Box>=Object.create(null);
  for(const [id,b] of Object.entries(frames))result[id]={...b,x:b.x-origin.x,y:b.y-origin.y};
  return result;
}

function textInput(node:Element|null):HTMLInputElement|HTMLTextAreaElement|null {
  if(node instanceof HTMLTextAreaElement)return node;
  if(node instanceof HTMLInputElement&&["text","search","tel","url"].includes(node.type))return node;
  return null;
}

function editorState(host:HTMLElement,telemetry:MapTelemetry,composing:boolean) {
  const overlay=host.querySelector<HTMLElement>(".mtg-gallery,.mp-stage[open]");
  const scope=overlay??host;
  const title=scope.querySelector<HTMLTextAreaElement|HTMLInputElement>(".gs-editor,.mm-tree-text > input");
  const active=scope.contains(host.ownerDocument.activeElement)?host.ownerDocument.activeElement:null;
  const input=title??textInput(active),row=title?.closest<HTMLElement>("[role=treeitem]");
  const editingID=title?.dataset.topicId??row?.dataset.topicId??(title?telemetry.editingID:null);
  const section=scope.querySelector<HTMLElement>("[data-map-detail]");
  const outline=scope.querySelector<HTMLElement>(".mm-outline-detail");
  const inspector=scope.querySelector<HTMLElement>("[data-map-inspector]");
  const code=scope.querySelector<HTMLElement>(".lc-pane"),annotation=scope.querySelector<HTMLElement>(".ma-dialog[open]");
  const transients=Object.entries(transientSelectors).filter(([,selector])=>{
    const element=scope.matches(selector)?scope:scope.querySelector(selector);
    return !!element?.getClientRects().length;
  }).map(([name])=>name);
  const start=input?.selectionStart,end=input?.selectionEnd;
  return {
    editing:!!title,editingID,editorText:input?.value??null,marked:!!input&&(input.dataset.composing==="true"||composing),
    editorSelection:typeof start==="number"&&typeof end==="number"?{location:start,length:end-start,direction:input?.selectionDirection??"none"}:null,
    selectedID:telemetry.selectedNodeIDs[0]??null,selectionCount:telemetry.selectedNodeIDs.length,
    focused:telemetry.focusID!==null,inspector:!!inspector,inspectorTab:inspector?.dataset.mapInspector??null,
    detail:overlay?.dataset.mapDetail??section?.dataset.mapDetail??null,detailTopicID:section?.dataset.topicId??null,
    annotation:annotation?.dataset.mapAnnotation??null,transients,query:scope.querySelector<HTMLInputElement>(".mm-searchbox input")?.value??null,
    outline:outline?{rowCount:outline.querySelectorAll("[role=treeitem]").length,
      selectedID:outline.querySelector<HTMLElement>("[role=treeitem][aria-selected=true]")?.dataset.topicId??null,
      query:outline.querySelector<HTMLInputElement>("input[type=search]")?.value??""}:null,
    codeLanguage:code?.dataset.mapLanguage??null,codeState:code?.dataset.mapCodeState??null
  };
}

/** Reads committed controls and one matching Canvas paint without moving focus, camera or selection. */
export function observeReplayEditor(owner:ReplayEditorObservationOwner):MapReplayObservation {
  const host=owner.host(),book=owner.book(),info=owner.inspect();
  if(!host?.isConnected||!info.activeSheetID||!book.sheets.some(s=>s.id===info.activeSheetID))
    throw new Error("Replay requires the current mounted workbook sheet");
  if(host.dataset.mapMode!==info.mode)throw new Error("The current mode has not finished painting");
  const elements=hostFrames(readMapDomFrames(host,info.mode),host);
  const history=owner.history(), fields=editorState(host,info,owner.composing());
  const state={...info,...fields,dirty:info.isDirty||owner.dirty(),canUndo:history.undoCount>0,canRedo:history.redoCount>0,
    undoCount:history.undoCount,redoCount:history.redoCount,minimap:!!elements["canvas.minimap"],namedElements:elements,
    canvasPresent:!!elements.canvas};
  const result:MapReplayObservation={book,sheetID:info.activeSheetID,state,elements};
  if(!elements.canvas){
    if(["map","zen","code"].includes(info.mode)&&!elements.gallery&&!elements.welcome)
      throw new Error("The current map canvas has not finished painting");
    return result;
  }

  const canvas=host.querySelector<HTMLCanvasElement>("canvas.gs-canvas"),camera=owner.camera();
  if(!canvas?.isConnected||!camera)throw new Error("The canvas owner has not finished painting");
  const requested=owner.layout(),geometry=camera.sceneGeometry(),paint=camera.replayLayoutFrames(),layout=paint.layout,target=paint.targetLayout;
  // filterLayout creates a new outer object for a filtered view but retains the measured node instances.
  if(!requested||requested.sheetId!==info.activeSheetID||target.sheetId!==info.activeSheetID||layout.sheetId!==info.activeSheetID||
    requested!==target&&(requested.nodes.length!==target.nodes.length||requested.nodes.some((n,i)=>n!==target.nodes[i])))
    throw new Error("The current filtered layout has not finished painting");
  const viewport=camera.telemetry(),{x,y,width,height}=canvas.getBoundingClientRect();
  if(!(width>0&&height>0&&viewport.zoom>0)||![x,y,width,height,viewport.zoom,viewport.pan.x,viewport.pan.y].every(Number.isFinite))
    throw new Error("The canvas viewport has not finished painting");
  const canvasBounds={x,y,width,height},topics:Record<string,Box>=Object.create(null);
  for(const node of layout.nodes){
    topics[node.id]={x:x+viewport.pan.x+node.x*viewport.zoom,y:y+viewport.pan.y+node.y*viewport.zoom,
      width:node.width*viewport.zoom,height:node.height*viewport.zoom};
  }
  return {...result,state:{...state,zoom:viewport.zoom,viewport},geometry,layout,canvasBounds,canvas,
    frames:{topics,images:paint.images},hoverDamage:camera.hoverDamage,motion:camera.motion,branchClipboard(operation,buffer){
      const current=owner.camera();
      if(!current||!canvas.isConnected||owner.host()!==host||host.querySelector("canvas.gs-canvas")!==canvas||
        owner.inspect().activeSheetID!==result.sheetID)
        throw new Error("The replay clipboard no longer owns this canvas");
      current.branchClipboard(operation,buffer);
    }};
}
