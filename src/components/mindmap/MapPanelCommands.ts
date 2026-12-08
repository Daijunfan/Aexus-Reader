import { useLiveCommands } from "../../store/liveCommands";
import type { MapDisplayMode, MapTelemetry } from "./MapLiveCommands";
import type { TopicDetailKind } from "./TopicDetailPanel";

export type EditorPanel=TopicDetailKind|"insert"|"gallery"|"welcome"|null;
const nativeActions=new Set(["inspector","find","query","details","marker","insert","close-insert","templates","close-templates","close-mode",
  "notes","media","equation","links","task","show-outline","show-code","show-tasks","show-map","show-pitch","show-zen","outline","code","tasks","zen","pitch"]);
interface PanelOwner {
  host():HTMLElement|null;
  prepare():Promise<boolean>;
  inspect():MapTelemetry;
  panel:EditorPanel;
  showPanel(panel:EditorPanel):void;
  search(value?:string):void;
  inspector(open:boolean):void;
  mode(mode:MapDisplayMode):Promise<void>;
}
export function useMapPanelCommands(owner:PanelOwner){
  useLiveCommands(request=>{
    if(!request.command.startsWith("mind."))return undefined;
    const name=request.command.slice(5);
    if(!nativeActions.has(name))return undefined;
    return (async()=>{
      const host=owner.host();
      const check=()=>{if(!host?.isConnected||!host.getBoundingClientRect().width||request.signal?.aborted)throw new Error("The map workspace is unavailable");};
      check();
      const initial=owner.inspect();
      if(!await owner.prepare())throw new Error("Apply the pending workbook input first");
      check();
      const visible=(selector:string)=>!!host?.querySelector<HTMLElement>(selector)?.getBoundingClientRect().height;
      let applied:()=>boolean;
      if(name==="inspector"){
        const open=!visible(".mi-panel");owner.inspector(open);applied=()=>visible(".mi-panel")===open;
      }else if(name==="query"||name==="find"){
        const query=name==="query"?(request.args.value??""):undefined;
        owner.search(query);applied=()=>visible(".mm-searchbox")&&(query===undefined||host?.querySelector<HTMLInputElement>(".mm-searchbox input")?.value===query);
      }else if(name==="close-insert"||name==="close-templates"){
        const panel=name==="close-insert"?"insert":owner.panel==="welcome"?"welcome":"gallery";
        if(owner.panel===panel)owner.showPanel(null);
        applied=()=>!visible('[data-map-detail="'+panel+'"]');
      }else if(["insert","marker","templates","details","notes","media","equation","links","task"].includes(name)){
        const key=name==="templates"?"gallery":name as Exclude<EditorPanel,null>;
        const toggles=key==="insert"||key==="marker";
        const open=!toggles||owner.panel!==key;
        if(open&&key!=="insert"&&key!=="gallery"&&!initial.selectedNodeIDs.length)throw new Error("Select a topic first");
        owner.showPanel(open?key:null);applied=()=>visible('[data-map-detail="'+key+'"]')===open;
      }else{
        const wanted=name==="close-mode"?"map":name.replace(/^show-/,"") as MapDisplayMode;
        const toggle=["outline","tasks","code"].includes(name)&&initial.mode===wanted;
        const next=toggle?"map":wanted;
        await owner.mode(next);applied=()=>host?.dataset.mapMode===next;
      }
      const deadline=performance.now()+3000;
      while(!applied()){check();if(performance.now()>deadline)throw new Error("The requested workbook panel did not settle");await new Promise(resolve=>setTimeout(resolve,16));}
      check();return {action:name,applied:true,mode:host?.dataset.mapMode,inspector:visible(".mi-panel"),detail:host?.querySelector<HTMLElement>("[data-map-detail]")?.dataset.mapDetail??null,query:host?.querySelector<HTMLInputElement>(".mm-searchbox input")?.value??null};
    })();
  });
}
