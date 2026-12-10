import { api } from "../../api/tauri";
import { dispatchLiveCommand, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import { guardLiveDeparture } from "../../store/liveReaderActions";
import { waitForLiveValue } from "../../store/liveWait";
import { useAexusStore, type AppRoute } from "../../store/useAexusStore";
import { joinedSourceRects } from "../reader/readerSourceJump";
import type { CodableRect, SearchHit } from "../../types/aexus";

type SourceHit = Pick<SearchHit,"entityID"|"documentID"|"pageIndex"|"studySetID"> & {kind:"excerpt"|"comment"|"mindMapNode"};
type Location = {documentID:string;pageIndex:number;excerptID?:string;rects?:CodableRect[]};

export async function openSourceSearchHit(hit:SourceHit, signal:AbortSignal, options:{selectOnly?:boolean;presentation?:"outline"}={}) {
  const request:LiveRequest={id:crypto.randomUUID(),command:"reader.jump",args:{},signal};
  let route=useAexusStore.getState().route;
  function check(expected:AppRoute=route) {
    if(signal.aborted || useAexusStore.getState().route!==expected || useAexusStore.getState().showOmniSearch) throw new Error("Search navigation was superseded");
  }
  async function call(command:string, context:Partial<LiveRequest>={}) {
    check();
    const result=await dispatchLiveCommand({...request,...context,command});
    check();return result;
  }
  async function open(studyID:string|null, documentID?:string) {
    check();
    guardLiveDeparture(request,route);
    if(studyID ? route.kind==="study"&&route.studySetId===studyID : route.kind==="document"&&route.documentId===documentID)return;
    await dispatchLiveCommand({...request,command:"app.open",studySetID:studyID,documentID});
    route=useAexusStore.getState().route;check();
    if(studyID ? route.kind!=="study"||route.studySetId!==studyID : route.kind!=="document"||route.documentId!==documentID) throw new Error("The requested search workspace did not open");
  }
  function shell(studyID:string) {
    check();
    const element=document.querySelector<HTMLElement>(".study-shell");
    if(!element?.isConnected || element.dataset.studySetId!==studyID)throw new Error("The source study is no longer open");
    return element;
  }
  async function showMap(studyID:string) {
    const host=shell(studyID);
    const mounted=()=>Boolean(host.querySelector<HTMLElement>(".study-map .mm-workspace")?.offsetWidth);
    if(mounted())return;
    if(host.querySelector(".study-exit-immersive"))await call("reader.immersive",{studySetID:studyID,args:{value:"false"}});
    if(mounted())return;
    const control=Array.from(host.querySelectorAll<HTMLButtonElement>(".study-toolbar button")).find(button=>
      [button.getAttribute("aria-label"),button.title].some(name=>name==="显示脑图"||name==="Show mind map"));
    if(!control||control.disabled||!control.getClientRects().length)throw new Error("The study cannot reveal its mind map");
    guardLiveDeparture(request,route);control.click();
    await waitForLiveValue(()=>{check();return shell(studyID)===host&&mounted()?true:null;},signal);
  }
  async function showOutline(studyID:string) {
    const host=shell(studyID);
    if(host.querySelector(".study-exit-immersive"))await call("reader.immersive",{studySetID:studyID,args:{value:"false"}});
    function mode() {
      if(shell(studyID)!==host)throw new Error("The study view changed during search navigation");
      const value=host.querySelector<HTMLElement>(".study-stage")?.dataset.studyMode;
      if(value!=="docOnly"&&value!=="mindMapOnly"&&value!=="outlineOnly"&&value!=="splitDocAndMindMap"&&value!=="splitDocAndOutline")
        throw new Error("The study view is unavailable");
      return value;
    }
    async function committed(expected:ReturnType<typeof mode>) {
      await waitForLiveValue(()=>{
        const current=mode(),stored=useAexusStore.getState().studySets.find(study=>study.id===studyID&&!study.isTrashed);
        if(!stored)throw new Error("The search study is no longer available");
        return current===expected&&stored.viewMode===expected?true:null;
      },signal);
    }
    async function activate(controlID:string,expected:ReturnType<typeof mode>) {
      const control=host.querySelector<HTMLButtonElement>(`.study-toolbar [data-control-id="${controlID}"]`);
      if(!control||control.disabled||!control.offsetWidth||!control.offsetHeight)throw new Error("The study cannot reveal its outline");
      check();guardLiveDeparture(request,route);control.click();
      await committed(expected);
    }
    const initial=mode(),expected=initial==="outlineOnly"?"outlineOnly":"splitDocAndOutline";
    if(initial==="mindMapOnly")await activate("study.view.document","splitDocAndMindMap");
    const current=mode();
    if(current!==expected){
      if(current!=="docOnly"&&current!=="splitDocAndMindMap")throw new Error("The study view changed during search navigation");
      await activate("study.view.outline",expected);
    }
    await committed(expected);
    const map=await waitForLiveValue(()=>{
      mode();const element=host.querySelector<HTMLElement>(".study-map .mm-workspace");
      return element?.offsetWidth&&element.offsetHeight?element:null;
    },signal);
    if(map.dataset.mapMode!=="outline"){
      guardLiveDeparture(request,route);
      const result=await call("mind.mode",{studySetID:studyID,args:{value:"outline"}});
      if(result.studySetID!==studyID||result.mode!=="outline")throw new Error("The study did not confirm its outline");
    }
    await waitForLiveValue(()=>{
      const current=mode(),stored=useAexusStore.getState().studySets.find(study=>study.id===studyID&&!study.isTrashed);
      return current===expected&&stored?.viewMode===expected&&map.isConnected&&map.offsetWidth&&map.offsetHeight&&
        map.dataset.mapMode==="outline"&&host.querySelector(".study-map .mm-workspace")===map?true:null;
    },signal);
  }
  async function lookup(studyID:string,nodeID:string) {
    await waitForLiveValue(()=>shell(studyID).querySelector(".study-map .mm-workspace"),signal);
    const result=await call("mind.source-locations",{studySetID:studyID,nodeID,args:{nodeID}});
    if(result.studySetID!==studyID||typeof result.nodeID!=="string"||!Array.isArray(result.sources))throw new Error("The source node has changed");
    return {id:result.nodeID,sources:result.sources as Location[]};
  }
  async function select(studyID:string,nodeID:string) {
    guardLiveDeparture(request,route);
    if(options.presentation==="outline")await showOutline(studyID);else await showMap(studyID);
    const result=await call("study.select-source-node",{studySetID:studyID,nodeID,args:{nodeID}});
    if(result.studySetID!==studyID||result.nodeID!==nodeID||!Array.isArray(result.selectedNodeIDs)||
      result.selectedNodeIDs.length!==1||result.selectedNodeIDs[0]!==nodeID||result.focusedNodeID!==nodeID)throw new Error("The linked topic was not selected");
  }
  async function jump(studyID:string|null, source:Location) {
    const {documentID,pageIndex,excerptID}=source;
    const doc=useAexusStore.getState().documents.find(candidate=>candidate.id===documentID&&!candidate.isTrashed);
    if(!doc||!Number.isSafeInteger(pageIndex)||pageIndex<0)throw new Error("The excerpt source is unavailable");
    const args:Record<string,string>={documentID,pageIndex:String(pageIndex)};
    if(excerptID)args.excerptID=excerptID;
    const rect=joinedSourceRects(source.rects??[]);
    if(rect && (doc.format==="pdf"||doc.format==="image"||!excerptID&&doc.format!=="media")) {
      args.rect=[rect.x,rect.y,rect.width,rect.height].join(",");
      args.rectNormalized=String(rect.isNormalized??(rect.x>=0&&rect.y>=0&&rect.x+rect.width<=1&&rect.y+rect.height<=1));
    }
    const result=await call("reader.jump",{studySetID:studyID,documentID,args});
    if(result.documentID!==documentID||result.pageIndex!==pageIndex||(excerptID&&result.excerptID!==excerptID))throw new Error("The reader did not confirm this search result");
    if(rect&&doc.format!=="media" && (result.pulse as LiveResult|undefined)?.applied!==true)throw new Error("The source highlight did not appear");
    if(studyID&&options.presentation==="outline")await waitForLiveValue(()=>{
      const host=shell(studyID),stored=useAexusStore.getState().studySets.find(study=>study.id===studyID&&!study.isTrashed);
      return stored?.viewMode==="splitDocAndOutline"&&host.querySelector<HTMLElement>(".study-stage")?.dataset.studyMode==="splitDocAndOutline"&&
        host.querySelector<HTMLElement>(".study-map .mm-workspace")?.dataset.mapMode==="outline"?true:null;
    },signal);
  }
  function matchingSource(all:Location[]) {
    const sources=all.filter(source=>(!hit.documentID||source.documentID===hit.documentID)&&(hit.pageIndex==null||source.pageIndex===hit.pageIndex));
    if(!sources.length){
      if(all.length||hit.documentID)throw new Error("The matched topic no longer has this source");
      return;
    }
    if(sources.length!==1)throw new Error("The selected topic has several source excerpts. Open the matching excerpt to highlight it.");
    return sources[0];
  }
  check();guardLiveDeparture(request,route);
  if(hit.kind==="excerpt"){
    const rows=await api.listExcerpts(hit.studySetID??null,hit.documentID??null);
    check();
    const source=rows.find(row=>row.id===hit.entityID);
    if(!source || hit.studySetID && source.studySetID!==hit.studySetID || hit.documentID && source.documentID!==hit.documentID)throw new Error("This search excerpt is no longer available");
    const studyID=source.studySetID||null;
    await open(studyID,source.documentID);
    if(studyID&&source.linkedNodeID){
      let match:Awaited<ReturnType<typeof lookup>>|undefined;
      try{match=await lookup(studyID,source.linkedNodeID);}
      catch(error){check();if(!(error instanceof Error)||!error.message.includes("source node ID does not exist"))throw error;}
      if(match){await select(studyID,match.id);if(options.selectOnly)return match.id;}
    }
    if(options.selectOnly)throw new Error("This excerpt no longer has a linked topic");
    await jump(studyID,{documentID:source.documentID,pageIndex:source.pageIndex,excerptID:source.id,rects:source.rects});
    return;
  }
  if(!hit.studySetID)throw new Error("The search result has no study set");
  await open(hit.studySetID);
  const match=await lookup(hit.studySetID,hit.entityID);
  // Resolve an outline result before selection so an ambiguous source never causes an implicit jump.
  const outlineSource=options.presentation==="outline"&&!options.selectOnly?matchingSource(match.sources):undefined;
  await select(hit.studySetID,match.id);
  // Active card actions need the verified canonical node, without choosing one of its sources.
  if(options.selectOnly)return match.id;
  const source=options.presentation==="outline"?outlineSource:matchingSource(match.sources);
  if(source)await jump(hit.studySetID,source);
}
