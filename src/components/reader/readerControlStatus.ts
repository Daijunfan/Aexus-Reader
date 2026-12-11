import { useAexusStore } from "../../store/useAexusStore";
import type { LiveReader } from "./readerLiveControls";
import { readerZoomPreference } from "./readerZoom";

export interface StatusViewport {
  pageIndex:number; zoomScale:number; displayMode:string; scrollFraction:number;
}
type ChromeState = {query?:string;requestID?:string;browserID?:string;browserResult?:Record<string,unknown>};
const researchByHost=new WeakMap<HTMLElement,{owner:string;state:ChromeState}>();
function ownerKey(host:HTMLElement){return host.dataset.studySetId??host.dataset.activeDocument??"";}

export function updateResearchStatus(drawer:HTMLElement|null,patch:ChromeState) {
  const host=drawer?.closest<HTMLElement>(".study-shell,.doc-ws");
  if(!host?.isConnected)return;
  const owner=ownerKey(host),existing=researchByHost.get(host);
  const state=existing?.owner===owner?existing.state:{};
  if(patch.browserID && patch.browserResult?.status!=="queued" && state.browserID!==patch.browserID)return;
  researchByHost.set(host,{owner,state:{...state,...patch}});
}

function visible(host:ParentNode|null,selector:string) {
  return Array.from(host?.querySelectorAll<HTMLElement>(selector)??[]).some(node=>{
    const box=node.getBoundingClientRect();
    return box.width>0&&box.height>0&&getComputedStyle(node).visibility!=="hidden";
  });
}

function viewportAnchor(view:LiveReader|null,viewport:StatusViewport|null) {
  if(!view||!viewport||!view.port)return null;
  if(view.doc.format==="epub") {
    let fraction=viewport.scrollFraction;
    if(view.display==="continuous") {
      const chapter=view.port.querySelector<HTMLElement>('[data-reader-sheet="'+view.page+'"]');
      if(!chapter)return null;
      const rect=chapter.getBoundingClientRect(),port=view.port.getBoundingClientRect();
      const span=Math.max(0,rect.height-port.height);
      fraction=span?Math.min(1,Math.max(0,(port.top-rect.top)/span)):0;
    }
    return {kind:"epub",x:0,y:fraction,zoom:view.zoom};
  }
  if(view.doc.format!=="pdf")return null;
  const port=view.port.getBoundingClientRect();
  const pages=view.port.querySelectorAll<HTMLElement>('[data-reader-sheet="'+view.page+'"] .ar-reader-page');
  for(const page of pages) {
    const rect=page.getBoundingClientRect(),slice=page.closest(".ar-page-slice")?.getBoundingClientRect()??rect;
    const x=Math.max(port.left,rect.left,slice.left),y=Math.max(port.top,rect.top,slice.top);
    if(x>=Math.min(port.right,rect.right,slice.right)||y>=Math.min(port.bottom,rect.bottom,slice.bottom))continue;
    const transform=page.dataset.displayToPage?.split(",").map(Number);
    if(!transform || transform.length!==6 || !transform.every(Number.isFinite))return null;
    const [a,b,c,d,e,f]=transform,u=(x-rect.left)/rect.width,v=(y-rect.top)/rect.height;
    return {kind:"pdf",x:a*u+c*v+e,y:b*u+d*v+f,zoom:viewport.zoomScale};
  }
  return null;
}

export function readMountedReaderStatus(host:HTMLElement,view:LiveReader|null,viewport:StatusViewport|null,history:{back:number;forward:number}) {
  const state=useAexusStore.getState(),prefs=state.settings;
  const setting=(key:string,fallback:string)=>prefs[key]??prefs[key.replaceAll("-","_")]??fallback;
  const boolean=(key:string,defaultValue:boolean)=>setting(key,String(defaultValue))==="true";
  const numeric=(key:string,fallback:number)=>{const n=Number(setting(key,String(fallback)));return Number.isFinite(n)?n:fallback;};
  const root=view?.port?.closest<HTMLElement>(".ar-reader")??null,study=host.matches(".study-shell");
  const mounted=!!root&&visible(host,'[data-reader-role="primary"] .ar-reader-scroll');
  const drawer=host.querySelector<HTMLElement>(".study-research");
  const entry=researchByHost.get(host),research=entry?.owner===ownerKey(host)?entry.state:undefined;
  const active=state.route,doc=view?.doc;
  if(!host.isConnected||(!study&&(active.kind!=="document"||active.documentId!==doc?.id))||
      (study&&(active.kind!=="study"||active.studySetId!==host.dataset.studySetId)))throw new Error("Reader status owner changed");
  const count=view?.count??0,index=count?Math.max(0,Math.min(count-1,view?.page??0)):0;
  const studyNavigatorVisible=study&&visible(host,".study-side");
  const configuredTab=root?.dataset.navigatorTab??"toc";
  const annotations=root?.querySelector<HTMLElement>('[data-reader-sheet="'+index+'"] [data-shows-annotations]');
  const filter=view?.port?getComputedStyle(view.port).filter:"",brightness=filter.match(/^brightness\(([\d.]+)\)$/);
  const result={
    positionUnit:doc?.format==="epub"?"section":"page",documentID:doc?.id??null,
    epub:{font:setting("reader.epub-font","system"),fontSize:numeric("reader.epub-font-size",16),
      lineSpacing:numeric("reader.epub-line-spacing",1.5),paragraphSpacing:numeric("reader.epub-paragraph-spacing",.6),
      margin:numeric("reader.epub-margin",52),justified:boolean("reader.epub-justified",true)},
    viewport:viewportAnchor(view,viewport),mode:viewport?.displayMode??(view?.display==="spread"?"twoPage":view?.display==="single"?"singlePage":view?.display??setting("reader.display-mode","singlePage")),
    zoom:view?.zoomPreference??readerZoomPreference(prefs),tool:view?.tool??setting("reader.tool-mode","selectText"),page:count?index+1:0,pageIndex:index,count,
    libraryVisible:!study&&visible(host,".doc-sidebar"),libraryEnabled:boolean("reader.library-visible",false),
    tabsVisible:mounted&&visible(host,".doc-ws-tabs,.study-doc-tabs"),tabsEnabled:boolean("reader.shows-tabs",true),
    sidebarVisible:mounted&&visible(root,".ar-reader-nav"),sidebarEnabled:root?.dataset.navigatorEnabled==="true",sidebarTab:configuredTab,
    inspectorVisible:visible(host,".study-research"),inspectorEnabled:study?host.dataset.researchEnabled==="true":boolean("reader.inspector-visible",false),
    progressVisible:mounted&&visible(root,".ar-reader-footer"),progressEnabled:boolean("reader.shows-progress",true),
    immersive:visible(host,".doc-immersive-exit,.study-exit-immersive"),
    annotationsVisible:annotations?annotations.dataset.showsAnnotations==="true":boolean("reader.shows-annotations",true),
    brightness:brightness?Number(brightness[1]):view?.port&&filter==="none"?1:numeric("reader.brightness",1),
    canNavigateBack:mounted&&history.back>0,canNavigateForward:mounted&&history.forward>0,
    studyLinkMode:setting("study.link-mode","both"),studyNavigatorVisible,
    researchQuery:research?.query??drawer?.querySelector<HTMLInputElement|HTMLTextAreaElement>(".study-research-query")?.value??null,
    researchRequestID:research?.requestID??null,researchBrowserRequestID:research?.browserID??null,researchBrowserResult:research?.browserResult??null,
  };
  return {readerState:result,viewport,history};
}
