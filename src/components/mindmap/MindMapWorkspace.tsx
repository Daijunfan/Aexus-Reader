import { forwardRef, useContext, useEffect, useImperativeHandle, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore, type CSSProperties } from "react";
import { ArrowLeftRight, CircleEllipsis, ListTree, PanelRight, Search, Workflow, X } from "lucide-react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { StandaloneOwnerContext } from "../../store/standaloneOwner";
import { applyBranchClipboard, type BranchClipboard, type BranchOperation } from "./GraphSurfaceClipboard";
import { getStandaloneFileStatus, useAexusStore } from "../../store/useAexusStore";
import type { Excerpt, MindMapViewTab, Sheet, SheetLayout, Topic, Workbook } from "../../types/aexus";
import { useMapActionCommands } from "./MapActionCommands";
import { prepareMapScene, readCurrentMapGeometry, type MapSceneOwner, type MapSceneView } from "./MapSceneControls";
import { dispatchLiveCommand, useLiveCommands } from "../../store/liveCommands";
import { replayMapActions } from "./MapReplay";
import { observeReplayEditor } from "./MapReplayObservation";
import { filterLayout } from "./GraphSurfaceGeometry";
import { relationshipAnchor } from "./GraphSurfacePaint";
import { useMapWorkspaceActions } from "./MapWorkspaceActions";
import { useStudyMapSnapshot } from "./MapStudySnapshot";
import { StudyMapRecordEditor, type StudyMapRecord, type StudyRecordScene } from "./StudyMapRecordEditor";
import type { StudyGraphPanel } from "./StudyGraphOptions";
import { StudyGraphOptionsHost } from "./StudyGraphOptionsHost";
import { planMapAction } from "./MapLiveActions";
import { useWorkbookExec } from "./WorkbookExecCommands";
import { WorkbookRecovery } from "./WorkbookRecovery";
import { WorkbookSheetsBar } from "./WorkbookSheetsBar";
import { studySession } from "./WorkbookSession";
import { entries, moveTopic, reorderTopic, newSheet, newTopic, removeBranches } from "./workbookEditing";
import { MindMapCanvas } from "./MindMapCanvas";
import { FormatInspector } from "./FormatInspector";
import { LiveCodeSplit, hasLiveCodeDraft, type LiveCodeHandle } from "./LiveCodeSplit";
import { OutlineView, TaskBoardView } from "./OutlineAndTasks";
import { PresentationView } from "./PresentationView";
import { layoutResourcesForSheet } from "./MapLayoutResources";
import { MapFilter, useMapFilter } from "./MapFilter";
import type { GraphCameraHandle } from "./GraphSurface";
import { inspectMap, useMapLiveCommands, type MapDisplayMode, type MapTelemetry } from "./MapLiveCommands";
import { isMapRequest, useMapPresentation } from "./MapPresentation";
import type { PresentationRequest } from "../../types/presentation";
import { finishPresentation } from "../../store/presentationAck";
import { canMergeSources, mergeSources, sourcesFor } from "./SourceMerge";
import { useMapSourceLocations } from "./MapSourceLocations";
import { useMapBenchCommands } from "./MapBenchCommands";
import { useAdaptiveDarkCanvas } from "./MapCanvasPreferences";
import { readLayoutHostColors } from "./GraphSurfacePalette";
import { liveCodeInputSelector } from "./LiveCodeDocument";
import { useMapPanelCommands, type EditorPanel } from "./MapPanelCommands";
import { MapTemplateGallery } from "./MapTemplateGallery";
import { TopicDetailPanel } from "./TopicDetailPanel";
import { MapInsertPanel } from "./MapInsertPanel";
import { MapAnnotations } from "./MapAnnotations";
import "./editor.css";

export interface MindMapWorkspaceHandle {
  reloadLayoutWorkbook(signal?:AbortSignal,mode?:"map"|"outline"):Promise<number>;
  setStudyGraphLayout(style:string):Promise<void>;
  colorSelectedStudyTopics(index:number):Promise<void>;
  inspect():MapTelemetry; flush():Promise<boolean>; reload(topicId?:string):Promise<boolean>; selectTopic(id:string):void;
  selection():{sheetIndex:number;topicId:string|null}; undo():Promise<void>; redo():Promise<void>;
  setMode(mode:MindMapViewTab):Promise<void>; toggleInspector():void; attachExcerpt(excerpt:Excerpt):Promise<boolean>;
}
interface HostProps {
  studySetId?:string; onJumpSource?:(id:string,topic:Topic)=>void; onSelectionChange?:(id:string|null,topic:Topic|null)=>void;
  onPickExcerpt?:()=>void; onSwapPanes?:()=>void;
}
interface EditorProps extends HostProps {
  filePath?:string;isDirty?:()=>boolean;
  readLayoutStorage?:(canAdopt:()=>boolean)=>Promise<{workbook:Workbook;revision:number}>;
  applyStorage?:(before:Workbook,next:Workbook,revision:number)=>Promise<boolean>;
  revision?:()=>number; workbook:Workbook; onChange:(book:Workbook)=>void; flushStorage?:()=>Promise<boolean>; reloadStorage?:()=>Promise<Workbook|null>;
}
const tabs = [["map","导图","Map"],["outline","大纲","Outline"],["tasks","任务","Tasks"],["code","代码","Code"]] as const;
function initialSheet(workbook:Workbook) {
  const active=workbook.metadata.activeSheetId;
  return workbook.sheets.find(sheet=>sheet.id===active||Boolean(sheet.foreignID&&sheet.foreignID===active))??workbook.sheets[0];
}
export const WorkbookEditor=forwardRef<MindMapWorkspaceHandle,EditorProps>(function WorkbookEditor(props,ref){
  const t=useText(), theme=useAexusStore(s=>s.theme),scopedOwner=useContext(StandaloneOwnerContext);
  const [sceneAppearance,setSceneAppearance]=useState<"light"|"dark"|null>(null);
  const dark=sceneAppearance?sceneAppearance==="dark":theme==="darkBlack"||theme==="softGray";
  const adaptiveDarkCanvas=useAdaptiveDarkCanvas();
  const adaptLayout=dark&&adaptiveDarkCanvas;
  const layoutAppearanceKey=(adaptLayout?"dark:":"light:")+(props.studySetId?(sceneAppearance??theme):"standalone");
  const [inspectorTab,setInspectorTab]=useState<"style"|"structure"|"map"|"theme">("style"),[panelEpoch,setPanelEpoch]=useState(0);
  const [detail,setDetail]=useState<EditorPanel>(null),[pitchNotes,setPitchNotes]=useState(false);
  const [studyRecord,setStudyRecord]=useState<StudyMapRecord|null>(null),[studyPanel,setStudyPanel]=useState<StudyGraphPanel|null>(null);
  const [sessionID]=useState(()=>crypto.randomUUID());
  const [sheetId,setSheetId]=useState(initialSheet(props.workbook)?.id??"");
  const [ids,setIds]=useState<string[]>(()=>{const active=initialSheet(props.workbook);return active?[active.root.id]:[];});
  const activeSelection=useRef({sheetId,ids});
  const [mode,setTab]=useState<MindMapViewTab>("map"),[panel,setPanel]=useState(false),[menu,setMenu]=useState(false);
  const [filterOpen,setFilterOpen]=useState(false),[focusBranch,setFocusBranch]=useState<string|null>(null);
  const observedView=useRef({focusID:focusBranch,mode:"map" as MapDisplayMode});
  const camera=useRef<GraphCameraHandle|null>(null),composing=useRef(false);
  const [search,setSearch]=useState(false),[query,setQuery]=useState(""),[annotations,setAnnotations]=useState<"boundaries"|"summaries"|"relationships"|null>(null);
  const [pitch,setPitch]=useState(false),[zen,setZen]=useState(false),[grid,setGrid]=useState(false);
  useLayoutEffect(()=>{observedView.current={focusID:focusBranch,mode:pitch?"pitch":zen?"zen":mode};});
  const [sheetMenu,setSheetMenu]=useState(false);
  const [error,setError]=useState("");
  const [layout,setLayout]=useState<SheetLayout|null>(null),[layoutError,setLayoutError]=useState(""),[version,retry]=useState(0);
  const host=useRef<HTMLDivElement>(null),canvas=useRef<HTMLCanvasElement|null>(null), code=useRef<LiveCodeHandle|null>(null);
  const book=useRef(props.workbook), seen=useRef(props.workbook);
  const measuredAppearance=useRef<string|null>(null);
  const measuredSheet=useRef<Sheet|null>(null),generation=useRef(0),applying=useRef<Workbook|null>(null);
  const refreshing=useRef(false),rendered=useRef<{book:Workbook;sheet:Sheet|undefined;mode:MindMapViewTab;measured:boolean}|null>(null);
  const history=useRef<{past:Workbook[];future:Workbook[]}>({past:[],future:[]});
  const codeHistory=useRef<{group:symbol;after:Workbook}|null>(null);
  const historyCommands=useRef(Promise.resolve());
  if(seen.current!==props.workbook){
    if(book.current!==props.workbook){generation.current++;codeHistory.current=null;if(applying.current!==props.workbook)history.current={past:[],future:[]};}
    seen.current=props.workbook;book.current=props.workbook;
  }
  const sheet=props.workbook.sheets.find(s=>s.id===sheetId)??props.workbook.sheets[0];
  const hasSheet=!!sheet;
  useLayoutEffect(()=>{
    const element=host.current;
    if(!element)return;
    let density:MediaQueryList|undefined;
    function matchDisplay(){
      const scale=window.devicePixelRatio||1;
      element!.style.setProperty("--mm-rule-height",(1/scale)+"px");
      density?.removeEventListener("change",matchDisplay);
      density=window.matchMedia("(resolution: "+scale+"dppx)");
      density.addEventListener("change",matchDisplay);
    }
    matchDisplay();
    return ()=>density?.removeEventListener("change",matchDisplay);
  },[hasSheet]);
  const layoutResources=useMemo(()=>sheet?layoutResourcesForSheet(sheet,props.workbook.resources):undefined,[sheet,props.workbook.resources]);
  useLayoutEffect(()=>{rendered.current={book:props.workbook,sheet,mode,measured:!!sheet&&layout?.sheetId===sheet.id&&measuredSheet.current===sheet&&measuredAppearance.current===layoutAppearanceKey};});
  const rows=useMemo(()=>sheet?entries(sheet):[],[sheet]);
  const byId=useMemo(()=>new Map(rows.map(row=>[row.topic.id,row])),[rows]);
  const selected=byId.get(ids[0])?.topic??null;
  // WorkspaceProjections.swift counts whitespace-delimited tokens in the active sheet, including notes.
  const wordCount=useMemo(()=>rows.reduce((sum,{topic})=>sum+(topic.title.trim().match(/\S+/gu)?.length??0)+(topic.notes.match(/\S+/gu)?.length??0),0),[rows]);
  const language=t("zh","en") as "zh"|"en";
  const mapFilter=useMapFilter(sheet,props.studySetId,filterOpen);
  const visibleIds=useMemo(()=>{
    if(!focusBranch)return mapFilter.ids;
    const branch=new Set<string>();
    for(const {topic,parent} of rows)if(topic.id===focusBranch||(parent&&branch.has(parent.id)))branch.add(topic.id);
    if(!branch.size)return mapFilter.ids;
    if(mapFilter.ids)for(const id of branch)if(!mapFilter.ids.has(id))branch.delete(id);
    return branch;
  },[rows,focusBranch,mapFilter.ids]);
  const linkTargets=useMemo(()=>detail==="links"?props.workbook.sheets.flatMap(s=>entries(s).map(({topic})=>({id:topic.id,title:topic.title}))):[],[props.workbook,detail]);
  const mergeable=useMemo(()=>!!sheet&&ids.length>1&&canMergeSources(sheet,ids),[sheet,ids]);
  useMapPresentation(host,props.studySetId,panel,filterOpen,request=>{
    if(!sheet)return false;
    if(request.nodeID && request.isPresented){
      if(!book.current.sheets.some(s=>entries(s).some(({topic})=>topic.id===request.nodeID||topic.foreignID===request.nodeID)))return false;
      locate(request.nodeID);
    }
    if(request.surface==="mindmap-style")setPanel(request.isPresented);
    else setFilterOpen(request.isPresented);
    return true;
  });
  useEffect(()=>{
    let valid=true;setLayoutError("");
    const {hostPaper,hostInk}=readLayoutHostColors(host.current);
    if(sheet)api.computeMindmapLayout(sheet,adaptLayout,layoutResources,hostPaper,hostInk).then(next=>{if(valid){measuredAppearance.current=layoutAppearanceKey;measuredSheet.current=sheet;setLayout(next);}}).catch(e=>{if(valid){setLayout(null);setLayoutError(String(e));}});
    return ()=>{valid=false;};
  },[sheet,adaptLayout,layoutAppearanceKey,layoutResources,version]);
  function replace(next:Workbook,group:symbol|null=null) {
    codeHistory.current=group?{group,after:next}:null;
    generation.current++;book.current=next;props.onChange(next);
  }
  function recordEdit(before:Workbook,next:Workbook,group:symbol|null=null){
    const previous=codeHistory.current;
    if(!group||previous?.group!==group||previous.after!==before||!history.current.past.length||history.current.future.length){
      history.current.past=[...history.current.past.slice(-39),before];
    }
    history.current.future=[];replace(next,group);
  }
  function mutate(fn:(w:Workbook)=>void){
    const before=book.current,next=structuredClone(before);fn(next);
    recordEdit(before,next);
  }
  function edit(fn:(s:Sheet)=>void){
    if(!sheet)return;
    const before=book.current, index=before.sheets.findIndex(s=>s.id===activeSelection.current.sheetId);
    if(index<0)return;
    const nextSheet=structuredClone(before.sheets[index]);
    fn(nextSheet);
    const sheets=before.sheets.slice(); sheets[index]=nextSheet;
    recordEdit(before,{...before,sheets});
  }
  function commitCodeSheet(next:Sheet,base:Sheet,group:symbol|null){
    const before=book.current,index=before.sheets.findIndex(s=>s.id===activeSelection.current.sheetId);
    if(applying.current||refreshing.current||index<0||before.sheets[index]!==base||next.id!==base.id){
      throw new Error(t("解析期间工作表已更改，请重新同步。","The sheet changed while parsing. Sync the draft again."));
    }
    const sheets=before.sheets.slice();sheets[index]=next;
    recordEdit(before,{...before,sheets},group);
  }
  function currentSelection(){
    const active=activeSelection.current;
    const sheetIndex=Math.max(0,book.current.sheets.findIndex(s=>s.id===active.sheetId));
    const s=book.current.sheets[sheetIndex];
    const topicId=s && active.ids[0] ? entries(s).find(r=>r.topic.id===active.ids[0])?.topic.id??s.root.id : null;
    return {sheetIndex,topicId};
  }
  function select(next:string[],targetSheet?:Sheet){
    const targetId=targetSheet?.id??activeSelection.current.sheetId;
    const s=book.current.sheets.find(v=>v.id===targetId)??book.current.sheets[0];
    if(!s)return;
    const index=new Map(entries(s).map(r=>[r.topic.id,r.topic]));
    const valid=next.filter(id=>index.has(id));
    activeSelection.current={sheetId:s.id,ids:valid};
    setSheetId(s.id);setIds(valid);
    props.onSelectionChange?.(valid[0]??null,index.get(valid[0])??null);
  }
  function locate(id:string,targetBook=book.current){
    for(const s of targetBook.sheets){
      const all=entries(s), match=all.find(r=>r.topic.id===id||r.topic.foreignID===id||r.topic.extras["aexus.margin.legacyNodeID"]===id||sourcesFor(r.topic).some(source=>source.extras.aexusExcerptID===id||source.id===id));
      if(!match)continue;
      const index=new Map(all.map(row=>[row.topic.id,row]));const hidden=new Set<string>();
      for(let p=match.parent;p;p=index.get(p.id)?.parent??null)if(p.collapsed)hidden.add(p.id);
      if(hidden.size)mutate(w=>{const target=w.sheets.find(x=>x.id===s.id);if(target)for(const {topic} of entries(target))if(hidden.has(topic.id))topic.collapsed=false;});
      setSheetId(s.id);select([match.topic.id],s);return;
    }
  }
  async function flushCode(){return !code.current||await code.current.flush();}
  function detailHasDraft(){
    return !!host.current?.querySelector("[data-map-detail][data-workbook-editing=true],[data-map-detail] [data-workbook-editing=true],[data-map-study-scene][data-workbook-editing=true]");
  }
  async function flush(){
    if(detailHasDraft()){
      setError(t("请先应用或取消主题详情中的编辑。","Apply or cancel the topic detail edits first."));
      return false;
    }
    if(!await flushCode())return false;
    return props.flushStorage?await props.flushStorage():true;
  }
  async function setMode(v:MindMapViewTab){if(await flushCode()){setTab(v);setMenu(false);}}
  function undoRedo(redo:boolean):Promise<void>{
    const element=host.current;
    const owns=()=>!!element&&element.isConnected&&host.current===element&&scopedOwner?.active()!==false;
    const run=async()=>{
      if(!owns()||detailHasDraft()||(code.current&&!await code.current.prepareHistory(redo)))return;
      if(owns())changeHistory(redo);
    };
    const result=historyCommands.current.then(run);
    historyCommands.current=result.catch(()=>{});
    return result;
  }
  function changeHistory(redo:boolean){
    codeHistory.current=null;
    const from=redo?history.current.future:history.current.past,to=redo?history.current.past:history.current.future;
    const next=from.pop();if(next){
      camera.current?.revokeEditor();
      to.push(book.current);replace(next);
      const target=next.sheets.find(s=>s.id===activeSelection.current.sheetId)??initialSheet(next);
      if(target){
        const valid=new Set(entries(target).map(r=>r.topic.id));
        const stillSelected=activeSelection.current.ids.filter(id=>valid.has(id));
        select(stillSelected.length?stillSelected:[target.root.id],target);
      }
    }
  }
  function patch(id:string,fn:(node:Topic)=>void) {edit(s=>{const item=entries(s).find(r=>r.topic.id===id);if(item)fn(item.topic);});}
  function add(child:boolean,parentId?:string,before=false){
    if(!sheet)return;const topic=newTopic(child?t("子主题","Subtopic"):t("主题","Topic"));
    edit(s=>{const anchor=entries(s).find(r=>r.topic.id===(parentId??activeSelection.current.ids[0]));
      if(child||!anchor||anchor.topic===s.root){const p=anchor?.topic??s.root;p.collapsed=false;p.children.push(topic);}
      else{const siblings=anchor.parent?.children??s.floating;siblings.splice(siblings.indexOf(anchor.topic)+(before?0:1),0,topic);}
    });select([topic.id]);
  }
  function addParent(){
    const before=book.current,active=activeSelection.current,s=before.sheets.find(row=>row.id===active.sheetId);
    if(!s||!active.ids[0]||active.ids[0]===s.root.id)return;
    const operation=planMapAction(before,active,"parent",{});
    const target=operation.workbook.sheets.find(row=>row.id===operation.sheetId);
    if(!target)return;
    const parent=entries(target).find(row=>row.topic.id===operation.ids[0]);
    if(parent)parent.topic.title=t("父主题","Parent Topic");
    history.current.past=[...history.current.past.slice(-39),before];history.current.future=[];
    replace(operation.workbook);select(operation.ids,target);
  }
  function toggleBold(){
    const chosen=new Set(activeSelection.current.ids);
    if(!chosen.size)return;
    edit(s=>{
      const topics=entries(s).map(row=>row.topic).filter(n=>chosen.has(n.id));
      const bold=!topics.every(n=>n.style.bold===true);
      topics.forEach(n=>{n.style.bold=bold;});
    });
  }
  function toggleDescendants(id:string){
    const initial=byId.get(id)?.topic;
    if(!initial?.children.length)return;
    patch(id,node=>{
      const branches:Topic[]=[],pending=[node];
      while(pending.length){
        const n=pending.pop()!;
        if(n.children.length){branches.push(n);for(const child of n.children)pending.push(child);}
      }
      const collapse=branches.some(n=>!n.collapsed);
      branches.forEach(n=>{n.collapsed=collapse;});
    });
  }
  function branchClipboard(operation:BranchOperation,clipboard:BranchClipboard){
    const {sheetId,ids}=activeSelection.current;
    const target=book.current.sheets.find(row=>row.id===sheetId);
    if(!target||detailHasDraft()||composing.current)throw new Error("The active sheet or clipboard selection is unavailable");
    if(operation==="copy"){applyBranchClipboard(clipboard,operation,target,ids);return;}
    let nextIDs:string[]=[];
    edit(next=>{nextIDs=applyBranchClipboard(clipboard,operation,next,ids);});
    select(nextIDs);
  }
  function resizeImage(id:string,width:number,height:number){
    if(![width,height].every(value=>Number.isFinite(value)&&value>0))return;
    patch(id,node=>{
      const source=node.extras.image;
      const dimensions=source&&typeof source==="object"&&!Array.isArray(source)?source:{};
      node.extras.image={...dimensions,width,height};
    });
  }
  function addFloatingAt(point:{x:number;y:number}){
    const node=newTopic(t("浮动主题","Floating topic"));node.position=point;
    edit(s=>s.floating.push(node));select([node.id]);setMenu(false);
  }
  function openChildMap(){
    if(!selected)return;
    void (async()=>{
      if(!await commitLiveInput())return;
      try{
        const before=book.current,operation=planMapAction(before,activeSelection.current,"child-map",{});
        if(before!==operation.workbook&&!await applyLiveWorkbook(before,operation.workbook,props.revision?.()??null))throw new Error(t("工作簿已改变。","Workbook changed."));
        const target=operation.workbook.sheets.find(row=>row.id===operation.sheetId);
        if(target)select(operation.ids,target);
        setMenu(false);
      }catch(reason){setError(String(reason));}
    })();
  }
  function moveFloating(id:string,position:{x:number;y:number}){
    edit(s=>{
      const row=entries(s).find(item=>item.topic.id===id);
      if(!row||row.topic===s.root)return;
      if(row.parent){if(!s.options.freePosition)return;row.parent.children=row.parent.children.filter(child=>child.id!==id);s.floating.push(row.topic);}
      row.topic.position=position;
    });
  }
  function deleteSelected(){if(!sheet||!ids.some(id=>id!==sheet.root.id))return;edit(s=>removeBranches(s,ids));select([sheet.root.id]);}
  function jump(id:string){
    const n=byId.get(id)?.topic;
    if(!n||!props.onJumpSource)return;
    props.onJumpSource(id,n);
  }
  async function mergeSelection(){
    if(!await flushCode())return;
    const current=book.current.sheets.find(s=>s.id===activeSelection.current.sheetId);
    if(!current||!canMergeSources(current,activeSelection.current.ids)){
      setError(t("请选择至少两张来自不同摘录的卡片。","Select at least two cards with distinct sources."));return;
    }
    let merged:string|null=null;
    edit(s=>{merged=mergeSources(s,activeSelection.current.ids);});
    if(merged)select([merged]);
    else setError(t("请选择至少两张来自不同摘录的卡片。","Select at least two cards with distinct sources."));
    setMenu(false);
  }
  function showMap(id:string){void setMode("map");locate(id);}
  async function changeSheet(s:Sheet){if(await flushCode()){if(s.id!==sheet?.id){const before=book.current;replace({...before,metadata:{...before.metadata,activeSheetId:s.foreignID??s.id}});}setSheetId(s.id);select([s.root.id],s);setMenu(false);setAnnotations(null);}}
  async function addSheet(){if(!await flushCode())return;const s=newSheet(t("工作表 ","Sheet ")+(book.current.sheets.length+1));mutate(b=>{b.sheets.push(s);b.metadata.activeSheetId=s.id;});setSheetId(s.id);select([s.root.id],s);setTab("map");}
  async function attachExcerpt(ex:Excerpt) {
    if(!sheet||!await flush())return false;
    const all=book.current.sheets.flatMap(entries);
    const source=(n:Topic)=>n.extras.aexusExcerptID??n.extras.excerptID;
    const existing=all.find(r=>sourcesFor(r.topic).some(item=>item.extras.aexusExcerptID===ex.id))??all.find(r=>!source(r.topic)&&
      [r.topic.id,r.topic.foreignID,r.topic.extras["aexus.margin.legacyNodeID"]].some(id=>typeof id==="string"&&id.toLowerCase()===ex.linkedNodeID?.toLowerCase()));
    const n=existing?.topic??newTopic(ex.text.trim()||ex.ocrText?.trim()||t("摘录","Excerpt"));
    const metadata={aexusExcerptID:ex.id,aexusDocumentID:ex.documentID,aexusPageIndex:ex.pageIndex,aexusColorIndex:ex.colorIndex};
    if(!existing){
      n.labels=[...ex.tags];n.notes=ex.commentText??"";n.extras=metadata;
      edit(s=>{const p=entries(s).find(r=>r.topic.id===selected?.id)?.topic??s.root;p.collapsed=false;p.children.push(n);});
    }
    const secondary=existing&&sourcesFor(n).length>1&&source(n)!==ex.id;
    if(secondary){
      mutate(w=>{
        const node=w.sheets.flatMap(entries).find(r=>r.topic.id===n.id)?.topic;
        if(!node)return;
        const list=Array.isArray(node.extras.aexusSources)?node.extras.aexusSources.slice():[];
        const i=list.findIndex(row=>row?.excerptID===ex.id);
        const address={...list[i],documentID:ex.documentID,pageIndex:ex.pageIndex,excerptID:ex.id,colorIndex:ex.colorIndex};
        if(i>=0)list[i]=address;else list.push(address);
        node.extras.aexusSources=list;
      });
    }
    if(existing && !secondary && Object.entries(metadata).some(([key,value])=>n.extras[key]!==value)){
      mutate(w=>{const node=w.sheets.flatMap(entries).find(r=>r.topic.id===n.id)?.topic;if(node)Object.assign(node.extras,metadata);});
    }
    if(!await flush())return false;
    try{
      const list=await api.listExcerpts(ex.studySetID,ex.documentID);
      const current=list.find(item=>item.id===ex.id);
      if(!current)throw new Error(t("摘录已删除。","This excerpt was deleted."));
      if(current.linkedNodeID!==n.id)await api.updateExcerpt({...current,linkedNodeID:n.id});
      locate(n.id);return true;
    }catch(e){setError(String(e));return false;}
  }
  async function commitLiveInput(){
    if(composing.current||host.current?.querySelector(liveCodeInputSelector+"[data-composing=true]"))throw new Error(t("请先完成输入法组字。","Finish composing text before applying the live command."));
    if(detailHasDraft()||host.current?.querySelector(".mm-outline-notes,.mm-task-pop,.ma-dialog[open]"))throw new Error(t("请先应用或取消当前编辑。","Apply or cancel the open edit first."));
    const field=document.activeElement;
    if(field instanceof HTMLElement && host.current?.contains(field) && field.closest("input,textarea,[contenteditable=true],[contenteditable=plaintext-only],"+liveCodeInputSelector))field.blur();
    return flush();
  }
  async function reloadLayoutWorkbook(signal?:AbortSignal,desired?:"map"|"outline"){
    const element=host.current,reader=props.readLayoutStorage;
    if(!element||!reader||refreshing.current)throw new Error("The study workbook is unavailable or already refreshing");
    const initial=generation.current,expected=book.current;
    const localEditor=".gs-editor,[data-workbook-editing=true],.mm-tree-text input,.mm-sheetbar input,.mm-outline-notes,.mm-task-pop,.ma-dialog[open],[contenteditable=true]:focus-within,[contenteditable=plaintext-only]:focus-within,"+liveCodeInputSelector+":focus-within";
    const owns=()=>!signal?.aborted&&host.current===element&&element.isConnected;
    const noForm=()=>!applying.current&&!execBusy()&&!actionBusy()&&!composing.current&&!element.querySelector(localEditor)&&!hasLiveCodeDraft(book.current,scopedOwner);
    const safe=()=>owns()&&generation.current===initial&&book.current===expected&&noForm()&&(rendered.current?.mode!=="code"||code.current?.canReload()===true);
    if(!safe())throw new Error("The workbook has an active edit or command");
    refreshing.current=true;
    try{
      const {workbook,revision}=await reader(safe);
      const deadline=performance.now()+3000;
      let aligned=false,requestedMode=false;
      while(owns()){
        const state=rendered.current;
        if(state?.book===workbook&&state.sheet){
          if(desired&&state.mode!==desired){
            if(!noForm())throw new Error("The refreshed view has a new active edit");
            if(!requestedMode&&(state.mode!=="code"||code.current?.canReload()===true)){
              setPitch(false);setZen(false);setTab(desired);requestedMode=true;
            }
            if(performance.now()>=deadline)throw new Error("The requested workbook view is not ready");
            await new Promise(resolve=>setTimeout(resolve,16));
            continue;
          }
          if(!aligned){
            const active=activeSelection.current;
            const valid=new Set(entries(state.sheet).map(r=>r.topic.id));
            const ids=active.ids.filter(id=>valid.has(id));
            if(active.sheetId!==state.sheet.id||ids.length!==active.ids.length){
              select(ids.length?ids:[state.sheet.root.id],state.sheet);
            }
            aligned=true;
          }
          if(props.revision?.()!==revision||book.current!==workbook)throw new Error("Workbook changed after the refresh");
          const rect=element.getBoundingClientRect();
          if(!rect.width||!rect.height||state.mode==="outline"||state.mode==="tasks"||(state.measured&&camera.current))return revision;
        }
        if(performance.now()>=deadline)throw new Error("Refreshed workbook layout is not ready");
        await new Promise(resolve=>setTimeout(resolve,16));
      }
      throw new Error("Workbook refresh expired or its owner was unmounted");
    }finally{refreshing.current=false;}
  }
  async function changeDisplayMode(next:MapDisplayMode){
    if(!await flushCode())return;
    setPitch(next==="pitch");setZen(next==="zen");setMenu(false);
    if(next!=="pitch"&&next!=="zen")setTab(next);
  }
  async function applyLiveWorkbook(before:Workbook,next:Workbook,revision:number|null){
    if(applying.current||book.current!==before||!next.sheets.length)return false;
    const element=host.current;
    if(!element)return false;
    const wasInert=element.inert;
    applying.current=next;element.inert=true;
    try{
      if(props.applyStorage){
        if(revision===null||!await props.applyStorage(before,next,revision))return false;
        if(book.current!==before&&book.current!==next)return false;
        codeHistory.current=null;book.current=next;generation.current++;
      }else replace(next);
      history.current.past=[...history.current.past.slice(-39),before];history.current.future=[];
      const present=next.sheets.find(s=>s.id===activeSelection.current.sheetId)??initialSheet(next);
      const available=new Set(entries(present).map(row=>row.topic.id));
      const selected=activeSelection.current.ids.filter(id=>available.has(id));
      select(selected.length?selected:[present.root.id],present);
      setFocusBranch(previous=>previous&&available.has(previous)?previous:null);
      return true;
    }finally{element.inert=wasInert;applying.current=null;}
  }
  async function chooseTemplate(template:Workbook,appendSheet=false,checkOwner?:()=>void){
    if(!template.sheets[0]||!await commitLiveInput())throw new Error(t("请先完成当前编辑。","Finish the current edit first."));
    checkOwner?.();
    const before=book.current;
    if(!appendSheet&&!props.studySetId&&!useAexusStore.getState().headlessHost){
      const [{save},{writeFile}]=await Promise.all([import("@tauri-apps/plugin-dialog"),import("@tauri-apps/plugin-fs")]);
      const filename=(template.sheets[0].title||"Mind Map").replace(/[\\\\/:*?"<>|]/g,"_");
      const path=await save({defaultPath:filename+".xmind",filters:[{name:"XMind",extensions:["xmind"]}]});
      if(!path)return;
      const contents=await api.encodeMindmapFile(template,template.sheets[0].id,"xmind",dark);
      await writeFile(path,Uint8Array.from(atob(contents),char=>char.charCodeAt(0)),{createNew:true});
      setDetail(null);useAexusStore.getState().setRoute({kind:"workbook",path});return;
    }
    let next=template;
    if(appendSheet||props.studySetId){
      const keys=new Set(before.sheets.map(s=>s.id));
      if(template.sheets.some(s=>keys.has(s.id)))throw new Error("The template returned a duplicate sheet ID");
      const resources={...before.resources};
      for(const [key,value] of Object.entries(template.resources??{})){
        if(Object.hasOwn(resources,key)&&resources[key]!==value)throw new Error("Conflicting template resource: "+key);
        Object.defineProperty(resources,key,{value,enumerable:true,configurable:true,writable:true});
      }
      next={...before,sheets:[...before.sheets,...template.sheets],resources,metadata:{...before.metadata,activeSheetId:template.sheets[0].id}};
    }
    if(!await applyLiveWorkbook(before,next,props.revision?.()??null))throw new Error("Workbook changed before the template could be applied");
    select([template.sheets[0].root.id],template.sheets[0]);setDetail(null);
  }
  function fileStatus(){
    if(props.studySetId)return null;
    if(scopedOwner)return scopedOwner.status();
    const route=useAexusStore.getState().route,file=getStandaloneFileStatus();
    if(!file || route.kind!=="workbook" || route.path!==file.filePath || !host.current?.closest(".workbook-window"))throw new Error("The standalone workbook file has not finished opening");
    return file;
  }
  const liveOwner={
    sessionID,fileStatus,filePath:props.filePath,dirty:()=>!!props.isDirty?.()||hasLiveCodeDraft(book.current,scopedOwner)||!!host.current?.querySelector("[data-workbook-editing=true]"),
    host:()=>host.current,camera:()=>camera.current,book:()=>book.current,active:()=>activeSelection.current,view:(pitch?"pitch":zen?"zen":mode) as MapDisplayMode,
    focus:focusBranch,pendingLayout:!layout||measuredAppearance.current!==layoutAppearanceKey||measuredSheet.current!==book.current.sheets.find(s=>s.id===activeSelection.current.sheetId),revision:()=>props.revision?.()??fileStatus()?.revision??generation.current,
    history:()=>({undoCount:history.current.past.length,redoCount:history.current.future.length}),
    flush,commitInput:commitLiveInput,changeMode:changeDisplayMode,navigate:locate,clear:()=>select([]),setFocus:setFocusBranch,
    collapse:(sid:string,id:string,collapsed:boolean)=>mutate(w=>{
      const target=w.sheets.find(s=>s.id===sid);const topic=target&&entries(target).find(row=>row.topic.id===id)?.topic;
      if(topic)topic.collapsed=collapsed;
    }),undoRedo,studySetId:props.studySetId
  };
  const replayView=useRef({owner:liveOwner,layout,sheet,visibleIds});
  useLayoutEffect(()=>{replayView.current={owner:liveOwner,layout,sheet,visibleIds};});
  const replayActive=useRef(false);
  function observeReplay(){
    const current=replayView.current;
    return observeReplayEditor({
      host:()=>host.current,book:()=>book.current,camera:()=>camera.current,
      layout:()=>!current.owner.pendingLayout&&current.sheet&&measuredSheet.current===current.sheet&&current.layout?.sheetId===current.sheet.id
        ?filterLayout(current.layout,current.sheet,current.visibleIds):null,
      inspect:()=>inspectMap(current.owner),history:current.owner.history,
      composing:()=>composing.current,dirty:current.owner.dirty,
    });
  }
  function closeSearch(){setSearch(false);setQuery("");}
  function clearStudyPanels(){
    setStudyRecord(null);setStudyPanel(null);setFilterOpen(false);setMenu(false);setAnnotations(null);setDetail(null);closeSearch();setSheetMenu(false);
  }
  function navigateStudySheet(sheetID:string,id:string){
    const target=book.current.sheets.find(row=>row.id===sheetID);
    if(!target||!entries(target).some(row=>row.topic.id===id))throw new Error("The requested study sheet or topic is unavailable");
    select([id],target);
  }
  function studyAnchor(scene:StudyRecordScene,id:string){
    const handle=camera.current,element=canvas.current;
    if(!handle||!element)return null;
    const geometry=handle.sceneGeometry();
    if(scene==="mindmap-node-editor")return geometry.topics[id]??null;
    if(scene==="mindmap-cross-link-editor"){
      const edge=handle.replayLayoutFrames().layout.relationships.find(r=>r.id===id);
      if(!edge||!geometry.annotations[id])return null;
      const vp=handle.telemetry(),rect=element.getBoundingClientRect();
      const ctx=element.getContext("2d");if(!ctx)return null;
      const model=sheet?.relationships.find(r=>r.id===id);
      const anchor=relationshipAnchor(ctx,edge,model?.lineShape==="straight"||edge.lineStyle==="straight");
      return {x:rect.x+vp.pan.x+anchor.x*vp.zoom,y:rect.y+vp.pan.y+anchor.y*vp.zoom,
        width:Math.max(16,anchor.width*vp.zoom),height:Math.max(16,anchor.height*vp.zoom)};
    }
    return geometry.annotations[id]??null;
  }
  async function openStudyRecord(scene:StudyRecordScene,id:string,signal?:AbortSignal){
    if(signal?.aborted||!props.studySetId||!sheet||!await commitLiveInput()||signal?.aborted)throw new Error("The study editor is unavailable");
    const target=sheet.id,element=host.current;
    if(scene==="mindmap-node-editor")locate(id);
    let fitted=false;
    const deadline=performance.now()+3500;
    while(scene!=="mindmap-frame-editor"){
      if(signal?.aborted||!element?.isConnected||activeSelection.current.sheetId!==target)throw new Error("The study sheet changed");
      try{
        if(studyAnchor(scene,id))break;
        if(!fitted){if(scene==="mindmap-node-editor")camera.current?.center(id);else camera.current?.fit();fitted=true;}
      }catch{/* Wait for the active sheet and selection to finish painting. */}
      if(performance.now()>deadline)throw new Error("The study record has no visible canvas anchor");
      await new Promise(resolve=>setTimeout(resolve,16));
    }
    if(signal?.aborted||!element?.isConnected||activeSelection.current.sheetId!==target)throw new Error("The study sheet changed");
    clearStudyPanels();setStudyRecord({scene,id,sheetID:target});
  }
  function showStudyPanel(panel:StudyGraphPanel){
    if(detailHasDraft()){setError(t("请先保存当前编辑。","Save or cancel the current edit first."));return;}
    clearStudyPanels();setStudyPanel(panel);
  }
  function openCard(id:string){
    if(props.studySetId)window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{id:crypto.randomUUID(),surface:"card-editor",isPresented:true,studySetID:props.studySetId,nodeID:id}}));
  }
  useStudyMapSnapshot({study:props.studySetId,host:()=>host.current,book:()=>book.current,sheet:()=>sheet,openRecord:openStudyRecord,
    graph:setStudyPanel,filter:()=>setFilterOpen(true),clear:clearStudyPanels,inspectMode:()=>observedView.current.mode});
  const replayOptions={observeReplay,filter:query,setFilter:setQuery,setLayoutOption:(property:"compact"|"auto-balance",value:boolean)=>{
    const field=property==="compact"?"compact":"autoBalance";
    if(sheet&&sheet.options[field]!==value)edit(next=>{next.options[field]=value;});
  }};
  useMapWorkspaceActions({...liveOwner,...replayOptions,composing:()=>composing.current,undoNow:()=>changeHistory(false),
    openBoundaries:()=>{setDetail(null);setAnnotations("boundaries");}});
  useMapLiveCommands(liveOwner);
  useMapBenchCommands({...liveOwner,dark:adaptLayout,appearanceKey:layoutAppearanceKey});
  useMapSourceLocations(liveOwner);
  const execBusy=useWorkbookExec({...liveOwner,accepting:()=>!refreshing.current&&!actionBusy(),inspect:()=>inspectMap(liveOwner),generation:()=>generation.current,replace:applyLiveWorkbook,
    ready:next=>props.workbook===next && ((mode!=="map"&&mode!=="code")||(!liveOwner.pendingLayout&&!!camera.current))});
  const actionBusy:()=>boolean=useMapActionCommands({...liveOwner,available:()=>!refreshing.current&&!applying.current&&!execBusy(),apply:applyLiveWorkbook,
    select:(sid,list)=>{const s=book.current.sheets.find(x=>x.id===sid);if(s)select(list,s);},ready:(next,sid)=>{const r=rendered.current;return !!r&&r.book===next&&r.sheet?.id===sid&&((r.mode!=="map"&&r.mode!=="code")||(r.measured&&!!camera.current));},inspect:()=>inspectMap(liveOwner)});
  async function applyScene(view:MapSceneView,signal?:AbortSignal){
    const element=host.current;
    const owns=()=>!!element&&host.current===element&&!signal?.aborted;
    if(!owns()||refreshing.current||applying.current||actionBusy()||execBusy())throw new Error("Workbook is not available for a scene change");
    if(!await commitLiveInput()||!owns())throw new Error("Could not commit input before preparing the scene");
    const target=book.current.sheets.find(row=>row.id===view.sheetID);
    if(!target)throw new Error("The requested sheet has been removed");
    if(view.focusID)locate(view.focusID);
    select(view.selectedIDs,target);setFocusBranch(view.focusID);
    setSceneAppearance(view.appearance);setPitchNotes(view.pitchNotes);
    setTab(view.mode==="zen"||view.mode==="pitch"?"map":view.mode);setPitch(view.mode==="pitch");setZen(view.mode==="zen");
    setPanel(!!view.inspector);setInspectorTab(view.inspector??"style");setPanelEpoch(n=>n+1);
    setDetail(view.detail);setAnnotations(view.annotation);setSearch(view.query!==null);setQuery(view.query??"");
    setMenu(false);setSheetMenu(false);setFilterOpen(view.filter);
    if(view.language){
      const deadline=performance.now()+3000;
      while(owns()&&(!code.current||rendered.current?.sheet?.id!==target.id||rendered.current?.mode!=="code")){
        if(performance.now()>deadline)throw new Error("The requested sheet's code editor did not mount");
        await new Promise(resolve=>setTimeout(resolve,16));
      }
      if(!owns()||!code.current)throw new Error("The requested code editor is unavailable");
      await code.current.setLanguageForScene(view.language);
    }
  }
  const sceneOwner:MapSceneOwner={host:()=>host.current,book:()=>book.current,camera:()=>camera.current,
    active:()=>({...activeSelection.current,...observedView.current}),applyView:applyScene};
  useLiveCommands(req=>{
    if(req.command==="mind.editor-append-template"){
      const owner=scopedOwner,id=req.args.id?.trim(),element=host.current;
      if(props.studySetId||!owner||!element||!id||Object.keys(req.args).length!==1)throw new Error("An active standalone document and a template ID are required");
      const session=owner.status().sessionID,original=book.current;
      const check=()=>{
        if(req.signal?.aborted||host.current!==element||!element.isConnected||!owner.active()||owner.status().sessionID!==session)
          throw new Error("The destination document changed or the request expired");
      };
      return (async()=>{
        check();const template=await api.makeMindmapTemplate(id);check();
        if(book.current!==original)throw new Error("The destination workbook changed while creating the template");
        await chooseTemplate(template,true,check);check();
        const added=template.sheets[0];
        if(!added||activeSelection.current.sheetId!==added.id||!book.current.sheets.some(s=>s.id===added.id))throw new Error("The new template sheet was not selected");
        return {templateID:id,sheetID:added.id,sheetCount:book.current.sheets.length,sessionID:session};
      })();
    }
    if(!["mind.editor-snapshot-scene","mind.editor-scene-geometry","mind.editor-replay","mind.replay-save-workbook"].includes(req.command))return undefined;
    if(props.studySetId||!useAexusStore.getState().headlessHost)throw new Error("Workbook snapshot preparation requires an isolated standalone host");
    const file=fileStatus(),element=host.current;
    const checkOwner=()=>{
      if(scopedOwner?.active()===false||req.signal?.aborted||!element?.isConnected||host.current!==element||!file||fileStatus()?.sessionID!==file.sessionID)
        throw new Error("The isolated workbook session changed or the request expired");
    };
    checkOwner();
    if(req.command==="mind.replay-save-workbook"){
      const {path}=req.args,workbook=book.current;
      const sheet=workbook.sheets.find(item=>item.id===activeSelection.current.sheetId);
      if(!sheet||!path?.trim()||Object.keys(req.args).length!==1)throw new Error("A new workbook archive path and an active sheet are required");
      const snapshot={...workbook,metadata:{...workbook.metadata,activeSheetId:sheet.foreignID??sheet.id}};
      return (async()=>{
        const {invoke}=await import("@tauri-apps/api/core");
        checkOwner();
        const digest=await invoke<string>("create_workbook_archive",{path,workbook:snapshot});
        if(!/^[a-f\d]{64}$/i.test(digest))throw new Error("The new workbook archive has no verified content digest");
        checkOwner();return {artifactPath:path,sha256:digest,sheetID:sheet.id};
      })();
    }
    if(req.command==="mind.editor-replay"){
      const {kind,stepsJSON}=req.args;
      if(kind!=="actions"&&kind!=="workspaceActions")throw new Error("Unknown workbook replay script type");
      if(typeof stepsJSON!=="string"||!stepsJSON.trim())throw new Error("Workbook replay needs a JSON script");
      if(replayActive.current)throw new Error("Another workbook replay is active");
      replayActive.current=true;
      const observe=()=>{checkOwner();return observeReplay();};
      const dispatch=async(command:string,args:Record<string,string>)=>{
        checkOwner();
        const receipt=await dispatchLiveCommand({...req,command,args});
        checkOwner();return receipt;
      };
      return replayMapActions(kind,stepsJSON,dispatch,observe,req.signal).finally(()=>{replayActive.current=false;});
    }
    if(req.command==="mind.editor-scene-geometry")return readCurrentMapGeometry(sceneOwner,req.args.scene,req.args.appearance,req.signal);
    return prepareMapScene(sceneOwner,req.args,req.signal);
  });
  useMapPanelCommands({host:()=>host.current,prepare:commitLiveInput,inspect:()=>inspectMap(liveOwner),panel:detail,showPanel:setDetail,
    search:value=>{if(value!==undefined)setQuery(value);setSearch(true);},inspector:setPanel,mode:changeDisplayMode});
  async function setStudyGraphLayout(style:string){
    const study=props.studySetId;
    if(!study)throw new Error("A mounted study is required to change its layout");
    const {restyleStudyMap}=await import("./StudyMapAppearance");
    await restyleStudyMap(study,style,{book:()=>book.current,prepare:commitLiveInput,
      reload:async()=>{await reloadLayoutWorkbook();camera.current?.fit();}});
  }
  async function colorSelectedStudyTopics(index:number){
    const study=props.studySetId;
    if(!study)throw new Error("A mounted study is required to color its topics");
    const {colorStudyMapSelection}=await import("./StudyMapAppearance");
    await colorStudyMapSelection(study,index,{book:()=>book.current,prepare:commitLiveInput,
      selection:()=>activeSelection.current,apply:applyLiveWorkbook});
  }
  useImperativeHandle(ref,()=>({reloadLayoutWorkbook,setStudyGraphLayout,colorSelectedStudyTopics,inspect:()=>inspectMap(liveOwner),flush,selectTopic:locate,selection:currentSelection,
    reload:async id=>{if(!await flushCode())return false;const updated=props.reloadStorage?await props.reloadStorage():book.current;if(!updated)return false;codeHistory.current=null;book.current=updated;history.current={past:[],future:[]};if(id)locate(id,updated);return true;},
    undo:()=>undoRedo(false),redo:()=>undoRedo(true),setMode,toggleInspector:()=>setPanel(v=>!v),attachExcerpt}));
  useEffect(()=>{
    const onMenu=(e:Event)=>{const id=(e as CustomEvent).detail;
      if(scopedOwner?.active()===false||applying.current||typeof id!=="string"||pitch||annotations||host.current?.querySelector("dialog[open]"))return;
      const tab=tabs.find(([key])=>id==="mind.mode_"+key);
      if(tab)void setMode(tab[0]);
      if(id==="study.toggle_inspector")setPanel(v=>!v);
      if(id==="study.add_child")add(true);
      if(id==="study.add_sibling")add(false);
      if(id==="study.add_summary")setAnnotations("summaries");
      if(id==="study.add_relationship")setAnnotations("relationships");
      if(id==="study.add_boundary")setAnnotations("boundaries");
    };
    window.addEventListener("aexus-menu-action",onMenu);
    return()=>window.removeEventListener("aexus-menu-action",onMenu);
  });
  async function copyPng(){const c=canvas.current;if(!c)throw new Error(t("画布未就绪","Canvas is unavailable"));
    const blob=await new Promise<Blob>((resolve,reject)=>c.toBlob(b=>b?resolve(b):reject(new Error(t("图像导出失败","Image export failed"))),"image/png"));
    await navigator.clipboard.write([new ClipboardItem({"image/png":blob})]);
  }
  const keyDown=(e:React.KeyboardEvent<HTMLDivElement>)=>{
    const el=e.target as HTMLElement;
    if(e.defaultPrevented||e.nativeEvent.isComposing||e.nativeEvent.keyCode===229||el.closest("input,textarea,select,[contenteditable=true],[contenteditable=plaintext-only],[role=dialog],"+liveCodeInputSelector)||pitch)return;
    const key=e.key.toLowerCase();
    if(key==="escape"){setZen(false);closeSearch();setMenu(false);setAnnotations(null);return;}
    if(el.closest("button")||mode==="tasks"||mode==="outline")return;
    if((e.metaKey||e.ctrlKey)&&key==="z"){e.preventDefault();void undoRedo(e.shiftKey);}
    else if((e.ctrlKey||e.metaKey)&&!e.shiftKey&&!e.altKey&&key==="m"){e.preventDefault();void mergeSelection();}
    else if((e.ctrlKey||e.metaKey)&&key==="l"&&selected){e.preventDefault();jump(selected.id);}
    else if((e.ctrlKey||e.metaKey)&&key==="f"){e.preventDefault();setSearch(true);}
    else if((e.ctrlKey||e.metaKey)&&e.altKey&&(e.code==="KeyI"||key==="i")){e.preventDefault();e.stopPropagation();setPanel(v=>!v);}
    else if(e.ctrlKey||e.metaKey||e.altKey)return;
    else if(key==="tab"&&!e.shiftKey){e.preventDefault();add(true);}
    else if(key==="enter"){e.preventDefault();add(false);}
    else if(key==="delete"||key==="backspace"){e.preventDefault();deleteSelected();}
    else if(key==="l"&&selected){jump(selected.id);}
  };
  if(!sheet)return <div className="mm-empty"><button onClick={()=>void addSheet()}>{t("新建工作表","Create sheet")}</button></div>;
  const liveLayout=layout?.sheetId===sheet.id&&measuredAppearance.current===layoutAppearanceKey?layout:null;
  const matches=rows.filter(({topic})=>[topic.title,topic.notes,...topic.labels].join(" ").toLocaleLowerCase().includes(query.trim().toLocaleLowerCase()));
  return <div ref={host} style={{"--mm-host-surface":props.studySetId ? "1" : "0"} as CSSProperties} data-map-mode={pitch?"pitch":zen?"zen":mode} data-theme={sceneAppearance?(sceneAppearance==="dark"?"darkBlack":"lightWhite"):undefined} className={"mm-workspace"+(zen?" mm-zen":"")} tabIndex={-1} onCompositionStartCapture={()=>{composing.current=true;}} onCompositionEndCapture={()=>{composing.current=false;}} onBlurCapture={()=>{composing.current=false;}} onKeyDown={keyDown}>
    <header className="mm-bar">
      <label className="mm-mode"><select aria-label={t("脑图模式","Map mode")} value={mode} onChange={e=>void setMode(e.target.value as MindMapViewTab)}>{tabs.map(([key,zh,en])=><option value={key} key={key}>{t(zh,en)}</option>)}</select></label>
      {props.onPickExcerpt&&<button onClick={props.onPickExcerpt}><ListTree size={13}/>{t("摘录","Excerpts")}</button>}
      <button onClick={()=>add(false)}><Workflow size={14}/><span>{t("同级","Topic")}</span></button>
      <button onClick={()=>add(true)}><ListTree size={14}/><span>{t("子主题","Subtopic")}</span></button><i className="mm-spacer"/>
      {props.onSwapPanes&&<button aria-label={t("交换分栏","Swap panes")} onClick={props.onSwapPanes}><ArrowLeftRight size={15}/></button>}
      {focusBranch&&<button onClick={()=>setFocusBranch(null)}>{t("退出聚焦","Exit focus")}</button>}
      {zen&&<button onClick={()=>setZen(false)}>{t("退出禅模式","Exit Zen")}</button>}
      {props.studySetId&&mode==="map"&&host.current?.closest("[data-study-mode=mindMapOnly]")&&<>
        <button data-study-graph-open="mindmap-hierarchy-panel" aria-label={t("脑图层级","Map hierarchy")} aria-expanded={studyPanel==="mindmap-hierarchy-panel"} onClick={()=>showStudyPanel("mindmap-hierarchy-panel")}><ListTree size={15}/></button>
        <button data-study-graph-open="mindmap-options-panel" aria-label={t("脑图选项","Map options")} aria-expanded={studyPanel==="mindmap-options-panel"} onClick={()=>showStudyPanel("mindmap-options-panel")}><Workflow size={15}/></button>
      </>}
      <button aria-label={t("更多","More")} aria-expanded={menu} onClick={()=>setMenu(!menu)}><CircleEllipsis size={15}/></button>
      <button aria-label={t("查找主题","Find topics")} onClick={()=>{if(search)closeSearch();else setSearch(true);}}><Search size={15}/></button>
      <button aria-label={t("格式检查器","Format inspector")} aria-pressed={panel} onClick={()=>setPanel(!panel)}><PanelRight size={15}/></button>
    </header>
    <div className="mm-workspace-rule" aria-hidden="true"/>
    {menu&&<><div className="mm-dismiss" onClick={()=>setMenu(false)}/><div className="mm-menu">
      <button disabled={!history.current.past.length} onClick={()=>{void undoRedo(false);setMenu(false);}}>{t("撤销","Undo")}</button>
      <button disabled={!history.current.future.length} onClick={()=>{void undoRedo(true);setMenu(false);}}>{t("重做","Redo")}</button>
      <button onClick={()=>{setMenu(false);setAnnotations("boundaries");}}>{t("外框、概要与联系","Boundaries, summaries and relationships")}</button>
      {props.studySetId&&mode==="map"&&<>
        <button onClick={()=>showStudyPanel("mindmap-hierarchy-panel")}>{t("脑图层级…","Map hierarchy…")}</button>
        <button onClick={()=>showStudyPanel("mindmap-options-panel")}>{t("脑图选项…","Map options…")}</button>
        <button disabled={!selected} onClick={()=>{if(selected)void openStudyRecord("mindmap-node-editor",selected.id).catch(e=>setError(String(e)));}}>{t("快速编辑卡片…","Quick edit card…")}</button>
        {sheet.relationships.filter(r=>!ids.length||ids.includes(r.source)||ids.includes(r.target)).map(r=><button key={r.id} onClick={()=>void openStudyRecord("mindmap-cross-link-editor",r.id).catch(e=>setError(String(e)))}>{t("编辑连线","Edit link")} · {r.title||byId.get(r.target)?.topic.title||r.id}</button>)}
        {sheet.boundaries.filter(b=>!ids.length||!b.topics.length||b.topics.some(id=>ids.includes(id))).map(b=><button key={b.id} onClick={()=>void openStudyRecord("mindmap-frame-editor",b.id).catch(e=>setError(String(e)))}>{t("编辑外框","Edit frame")} · {b.title||b.id}</button>)}
      </>}
      <button disabled={!selected} onClick={()=>{setMenu(false);setDetail("details");}}>{t("主题详情…","Topic details…")}</button>
      <button onClick={()=>{setMenu(false);setDetail("gallery");}}>{t("模板库…","Templates…")}</button>
      <button onClick={()=>{setMenu(false);setDetail("insert");}}>{t("插入…","Insert…")}</button>
      <button disabled={!selected} onClick={openChildMap}>{t("打开或创建子脑图","Open or create child map")}</button>
      <button onClick={()=>addFloatingAt({x:(liveLayout?.boundsMaxX??0)+36,y:liveLayout?.boundsMinY??0})}>{t("添加浮动主题","Add floating topic")}</button>
      <button disabled={!mergeable} onClick={()=>void mergeSelection()}>{t("合并来源卡片","Merge source cards")}</button>
      <button onClick={()=>{deleteSelected();setMenu(false);}} disabled={!ids.some(id=>id!==sheet.root.id)}>{t("删除选中主题","Delete selected topics")}</button>
      <button aria-controls="map-filter-panel" aria-pressed={mapFilter.active} onClick={()=>{setFilterOpen(true);setMenu(false);}}>{t("筛选主题","Filter topics")}</button>
      <button aria-pressed={grid} onClick={()=>{setGrid(!grid);setMenu(false);}}>{t("网格","Grid")}</button>
      <button onClick={async()=>{if(await flushCode()){setPitch(true);setMenu(false);}}}>{t("演讲","Present")}</button>
      <button onClick={()=>{setZen(!zen);setMenu(false);host.current?.focus();}}>{t("禅模式","Zen mode")}</button>
    </div></>}
    {search&&<div className="mm-searchbox"><div><Search size={14}/><input autoFocus placeholder={t("查找主题、笔记、标签","Find topics, notes, tags")} value={query} onChange={e=>setQuery(e.target.value)} onKeyDown={e=>{if(!e.nativeEvent.isComposing&&e.key==="Escape")closeSearch();}}/><button aria-label={t("关闭","Close")} onClick={closeSearch}><X size={14}/></button></div><section>{matches.map(r=><button key={r.topic.id} onClick={()=>{locate(r.topic.id);closeSearch();}}>{r.topic.title}</button>)}{!matches.length&&t("没有匹配主题","No matches")}</section></div>}
    {error&&<div className="mm-error" role="alert">{error}<button onClick={()=>setError("")}>{t("关闭","Dismiss")}</button></div>}
    <div className="mm-body">
      {mode==="code"&&<LiveCodeSplit key={sheet.id} ref={code} sheet={sheet} workbook={book.current} onHistory={undoRedo} onSheetFromCode={commitCodeSheet} onCopyPng={copyPng} onToggleInspector={()=>setPanel(!panel)}/>}
      {(mode==="map"||mode==="code")&&<div className="mm-surface">
        {layoutError?<div className="mm-empty" role="alert">{layoutError}<button onClick={()=>retry(v=>v+1)}>{t("重试","Retry")}</button></div>:!liveLayout?<div className="mm-empty" role="status">{t("正在布局…","Laying out map…")}</div>:
        <MindMapCanvas sheet={sheet} resources={book.current.resources} layout={liveLayout} isDark={dark} lang={language} selectedTopicId={selected?.id??null} selectedTopicIds={ids} onSelectionChange={list=>select(list)} onSelectTopic={id=>select(id?[id]:[])}
          cameraRef={camera} showGrid={grid} searchQuery={query} filterIds={visibleIds} onClearFilter={()=>{mapFilter.reset();setFocusBranch(null);}} inspectorInset={panel?Math.min(284,Math.max(0,(host.current?.clientWidth??600)-120)):0} canvasRefOut={canvas}
          onAddFloatingAt={addFloatingAt} onRenameTopic={(id,title)=>patch(id,n=>{n.title=title;})} onToggleCollapse={id=>patch(id,n=>{n.collapsed=!n.collapsed;})}
          onResizeTopic={(id,width)=>patch(id,n=>{n.style.fixedWidth=width;})} onMoveFloating={moveFloating} onResizeImage={resizeImage} onBranchClipboard={branchClipboard}
          onReparentTopic={(id,parent)=>edit(s=>moveTopic(s,id,parent))} onReorderTopic={(id,anchor,placement)=>edit(s=>reorderTopic(s,id,anchor,placement))} onJumpSource={props.onJumpSource?jump:undefined}
          onMergeSelected={mergeable?()=>void mergeSelection():undefined} onToggleTask={(id,p)=>patch(id,n=>{if(n.task)n.task.progress=p;})}
          onAddChild={id=>add(true,id)} onAddSibling={()=>add(false)} onAddSiblingBefore={()=>add(false,undefined,true)} onAddParent={addParent} onToggleBold={toggleBold} onToggleDescendantCollapse={toggleDescendants} onDeleteTopic={deleteSelected}
          onAddBoundary={()=>setAnnotations("boundaries")} onAddSummary={()=>setAnnotations("summaries")} onAddRelationship={()=>setAnnotations("relationships")}/>}
      </div>}
      {mode==="outline"&&<OutlineView key={sheet.id} sheet={sheet} studySetId={props.studySetId} allSheets={book.current.sheets} focusId={focusBranch} onNavigateSheet={navigateStudySheet} onEditAll={fn=>mutate(w=>fn(w.sheets))} onSelectMany={list=>select(list,sheet)} selectedTopicId={selected?.id??null} onSelect={id=>select([id])} onRename={(id,title)=>patch(id,n=>{n.title=title;})} onAddChild={id=>add(true,id)} onToggleCollapse={id=>patch(id,n=>{n.collapsed=!n.collapsed;})} onEdit={edit} onShowMap={showMap} onJumpSource={props.onJumpSource?jump:undefined}/>}
      {mode==="tasks"&&<TaskBoardView key={sheet.id} sheet={sheet} selectedTopicId={selected?.id} onEdit={edit} onToggleTask={(id,p)=>patch(id,n=>{n.task={...n.task,assignee:n.task?.assignee??"",progress:p};})} onShowMap={showMap}/>}
      {panel&&<FormatInspector key={panelEpoch} initialTab={inspectorTab} sheet={sheet} layout={liveLayout} selectedTopic={selected} onUpdateTopic={(id,partial)=>patch(id,n=>Object.assign(n,partial))} onUpdateTopicStyle={(id,partial)=>patch(id,n=>Object.assign(n.style,partial))} onUpdateSheet={partial=>edit(s=>Object.assign(s,partial))}/>}
      {props.studySetId&&studyPanel&&<StudyGraphOptionsHost panel={studyPanel} study={props.studySetId} book={book.current} sheet={sheet} selectedIds={ids} mode={mode} grid={grid} focus={focusBranch}
        onGrid={()=>setGrid(v=>!v)} onPanel={setStudyPanel} onClose={()=>setStudyPanel(null)} onPrepare={commitLiveInput}
        onNavigate={navigateStudySheet} onExitFocus={()=>setFocusBranch(null)}
        onApply={async(before,plan)=>{
          if(plan.workbook!==before&&!await applyLiveWorkbook(before,plan.workbook,props.revision?.()??null))return false;
          const dest=plan.workbook.sheets.find(s=>s.id===plan.sheetId);
          if(!dest)return false;
          select(plan.ids,dest);return true;
        }}
        onRestyleCommitted={async()=>{await reloadLayoutWorkbook(undefined,"map");camera.current?.fit();}}/>}
      {props.studySetId&&studyRecord&&studyRecord.sheetID===sheet.id&&mode==="map"&&<StudyMapRecordEditor key={studyRecord.scene+studyRecord.id} study={props.studySetId} target={studyRecord} book={book.current}
        save={(before,next)=>applyLiveWorkbook(before,next,props.revision?.()??null)} anchor={()=>studyAnchor(studyRecord.scene,studyRecord.id)} close={()=>setStudyRecord(null)} showCard={openCard}/>}
      {filterOpen&&<MapFilter studyScene={!!props.studySetId} filter={mapFilter} onClose={()=>setFilterOpen(false)}/>}
      {detail&&detail!=="insert"&&detail!=="welcome"&&detail!=="gallery"&&<TopicDetailPanel key={sheet.id+"."+String(selected?.id)} detail={detail} topic={selected} resources={book.current.resources} update={partial=>{if(selected)patch(selected.id,n=>Object.assign(n,partial));}} linkTargets={linkTargets} onFollowTopic={id=>{setDetail(null);locate(id);}} onClose={()=>setDetail(null)}/>}
      {detail==="insert"&&<MapInsertPanel hasTopic={!!selected} onClose={()=>setDetail(null)} detail={setDetail} annotation={key=>{setDetail(null);setAnnotations(key);}} float={()=>{setDetail(null);const vp=camera.current?.telemetry();addFloatingAt(vp?{x:(vp.width/2-vp.pan.x)/vp.zoom,y:(vp.height/2-vp.pan.y)/vp.zoom}:{x:0,y:0});}}/>}
      {annotations&&<MapAnnotations sheet={sheet} selectedIds={ids} initialGroup={annotations} onEdit={edit} onClose={()=>setAnnotations(null)}/>}
    </div>
    <div className="mm-workspace-rule" aria-hidden="true"/>
    <WorkbookSheetsBar book={book.current} activeSheetId={sheet.id} topicCount={rows.length} wordCount={wordCount}
      listOpen={sheetMenu} onListOpen={setSheetMenu} onSelect={changeSheet} onAdd={addSheet} commitInput={commitLiveInput} onError={setError}
      applyPlan={async(before,next,activeSheetId)=>{
        const target=next.sheets.find(s=>s.id===activeSheetId);if(!target)return false;
        if(!await applyLiveWorkbook(before,next,props.revision?.()??null))return false;
        if(activeSelection.current.sheetId!==target.id)select([target.root.id],target);
        return true;
      }}/>
    {(detail==="welcome"||detail==="gallery")&&<MapTemplateGallery key={detail} variant={detail} onChoose={chooseTemplate} onClose={()=>setDetail(null)}/>}
    {pitch&&<PresentationView key={panelEpoch} initialNotes={pitchNotes} sheet={sheet} initialId={selected?.id} onExit={()=>setPitch(false)}/>}
  </div>;
});

export const MindMapWorkspace=forwardRef<MindMapWorkspaceHandle,HostProps & {studySetId:string}>(function MindMapWorkspace(props,ref){
  const t=useText(),session=useMemo(()=>studySession(props.studySetId),[props.studySetId]);
  const state=useSyncExternalStore(session.subscribe,session.snapshot);
  const waiting=useRef<PresentationRequest|null>(null);
  useLayoutEffect(()=>{
    const capture=(event:WindowEventMap["aexus-presentation"])=>{
      const req=event.detail;if(!isMapRequest(req)||(req.studySetID&&req.studySetID!==props.studySetId)||session.snapshot().book)return;
      if(waiting.current&&waiting.current.id!==req.id)finishPresentation(waiting.current,false,"Request superseded");
      waiting.current=req;
    };
    window.addEventListener("aexus-presentation",capture);
    return()=>{window.removeEventListener("aexus-presentation",capture);if(waiting.current)finishPresentation(waiting.current,false,"Editor closed");waiting.current=null;};
  },[props.studySetId,session]);
  useEffect(()=>{if(!waiting.current||(!state.book&&!state.error))return;const req=waiting.current;waiting.current=null;
    if(state.book)window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:req}));
    else finishPresentation(req,false,state.error);
  },[state.book,state.error]);
  useEffect(()=>{if(!session.snapshot().dirty)void session.load();},[session]);
  return <div className="mm-host">
    <WorkbookRecovery session={session}/>
    {state.book?<WorkbookEditor key={props.studySetId} {...props} workbook={state.book} onChange={session.setBook} isDirty={()=>session.snapshot().dirty} revision={()=>session.snapshot().revision} flushStorage={session.flush} applyStorage={session.applyReplacement} readLayoutStorage={session.refreshLayout} reloadStorage={async()=>await session.load()?session.snapshot().book:null} ref={ref}/>:!state.error&&<p className="mm-empty" role="status">{t("正在读取工作簿…","Loading workbook…")}</p>}
  </div>;
});
