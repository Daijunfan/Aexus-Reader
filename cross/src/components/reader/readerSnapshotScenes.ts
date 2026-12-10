import { epubViewport } from "./epubPagination";
import { excerptContent } from "./ReaderExcerptMenuActions";
import { api } from "../../api/tauri";
import type { AexusDocument, PageAnnotation } from "../../types/aexus";
import { useAexusStore } from "../../store/useAexusStore";
import { navigator, sceneAction, setChrome } from "../study/workspaceSnapshotActions";
import { decoded,onScreen,observePage,type SceneContext } from "../study/workspaceSnapshotEvidence";

const penSurfaces:Record<string,string>={
  "study-pen-box":"capsule","study-pen-box-left":"left","reader-pen-toolbar":"capsule","reader-pen-collapsed-panel":"mini","reader-pen-expanded-panel":"brush",
  "reader-pen-tools-panel":"tools","reader-reading-options":"rules","reader-pen-options-overview-panel":"overview","reader-pen-options-brush-panel":"brush",
  "reader-pen-options-rules-panel":"rules","reader-pen-options-dock-panel":"dock","reader-dock-panel":"dock","reader-more-tools-panel":"tools","reader-pen-width-panel":"penWidth","reader-highlighter-width-panel":"highlighterWidth"
};
export const READER_EXTRA_SCENES:readonly string[]=[
  ...Object.keys(penSurfaces),"document-reader-epub-paged","document-reader-epub-two-page","document-reader-immersive-writing","document-reader-immersive-recall",
  "document-reader-epub-immersive-writing","document-reader-epub-immersive-recall","study-excerpt-palette","reader-excerpt-overflow-panel",
  "document-reader-progress-preview","document-reader-epub-progress-preview","document-reader-annotations",
  "document-reader-annotations-hidden","document-reader-annotations-visible","study-annotations",
  "document-reader-virtual-pdf-editor","document-reader-excerpt-bar","study-excerpt-bar",
  "reader-page-jump-panel","reader-secondary-page-jump-panel"
];

async function prepareInk(c:SceneContext,doc:AexusDocument,scope:string){
  let marks=await api.listAnnotations(scope,doc.id,null);
  if(!marks.length){
    if(!(await api.hostWindowMode()).headless)throw new Error("Annotation fixture requires an isolated capture window");
    const base={documentID:doc.id,studySetID:scope,pageIndex:0,createdAt:Date.now(),opacity:.94};
    const pen:PageAnnotation={...base,id:crypto.randomUUID(),kind:"inkPen",colorIndex:2,lineWidth:2.4,
      points:[{x:78,y:600},{x:105,y:618},{x:145,y:606},{x:178,y:624}],rect:{x:78,y:600,width:100,height:24,isNormalized:false}};
    const frame:PageAnnotation={...base,id:crypto.randomUUID(),kind:"rect",pageIndex:Math.min(1,Math.max(0,doc.pageCount-1)),colorIndex:4,lineWidth:2,opacity:.92,
      points:[],rect:{x:72,y:240,width:260,height:72,isNormalized:false}};
    for(const record of [pen,frame]){c.check();await api.saveAnnotation(record);}
    marks=await api.listAnnotations(scope,doc.id,null);
    await sceneAction(c,"reader.reload-data",{documentID:doc.id});
  }
  const mark=marks.find(m=>m.pageIndex===0)??marks[0];if(!mark)throw new Error("No persisted annotation for this reader");
  await sceneAction(c,"reader.page",{value:String(mark.pageIndex)});
  await sceneAction(c,"reader.annotations",{value:"true"});
  const find=()=>c.host.querySelector<SVGElement>('[data-ink-id="'+CSS.escape(mark.id)+'"]');
  const shape=await c.wait(()=>find(),"persisted annotation shape");shape.scrollIntoView({block:"nearest",inline:"nearest"});
  const actual=await c.wait(()=>{const el=find();return el&&onScreen(el)?el:false;},"painted annotation");
  if(c.req.args.scene.endsWith("-hidden")){
    await sceneAction(c,"reader.annotations",{value:"false"});
    await c.wait(()=>!find()&&c.element(".ar-reader-page[data-shows-annotations=false]"),"hidden annotation layer");
  }else if(c.req.args.scene.endsWith("-visible"))c.register("readerAnnotation",actual);
  else{
    await navigator(c,3);
    await c.region("snapshotSurface",".ar-reader-nav .ar-annotation-row[data-annotation-id]");
  }
}

async function showSelectedExcerpt(c:SceneContext,doc:AexusDocument,scope:string){
  await useAexusStore.getState().setSetting("excerpt.recall-mask","false");
  await sceneAction(c,"reader.tool",{value:"selectText"});
  const rows=await api.listExcerpts(scope,doc.id);
  const source=rows.find(row=>row.studySetID===scope && row.documentID===doc.id && row.text.trim().length>0 &&
    Number.isInteger(row.pageIndex) && row.pageIndex>=0 && row.pageIndex<doc.pageCount &&
    row.rects.some(rect=>[rect.x,rect.y,rect.width,rect.height].every(Number.isFinite) && rect.width>0 && rect.height>0));
  if(!source)throw new Error("The excerpt scene requires a persisted excerpt with page geometry");
  await sceneAction(c,"reader.annotations",{value:"true"});
  await sceneAction(c,"reader.page",{value:String(source.pageIndex)});
  const marker=await c.wait(()=>c.host.querySelector<HTMLButtonElement>('button[data-excerpt-id="'+CSS.escape(source.id)+'"]'),"real excerpt geometry");
  marker.scrollIntoView({block:"center"});await c.wait(()=>onScreen(marker),"visible excerpt geometry");
  marker.click();const bar=await c.region("snapshotSurface",".ar-excerpt-hud");
  if(bar.querySelector("blockquote")?.textContent!==excerptContent(source))throw new Error("The excerpt toolbar did not bind its source");
  const active=await c.wait(()=>Array.from(c.host.querySelectorAll<HTMLButtonElement>('button[data-excerpt-id="'+CSS.escape(source.id)+'"]')).find(onScreen),"active excerpt geometry");
  c.register("pdfSelectionAnchor",active);
  return bar;
}

async function clickControl(c:SceneContext,parent:ParentNode,selector:string){const btn=await c.wait(()=>Array.from(parent.querySelectorAll<HTMLButtonElement>(selector)).find(b=>onScreen(b)&&!b.disabled),selector);btn.click();}

async function preparePen(c:SceneContext,reader:HTMLElement,kind:string){
  const scene=c.req.args.scene,side=kind==="left"||scene.includes("-pen-options-")||scene==="reader-pen-tools-panel";
  await sceneAction(c,"reader.tool",{value:kind==="highlighterWidth"?"highlighter":"pen"});
  await useAexusStore.getState().setSetting("reader.pen-dock",side?"leading":"top");c.check();
  const detail={surface:"reader-pen-box",isPresented:true,documentID:reader.dataset.documentId};
  window.dispatchEvent(new CustomEvent("aexus-presentation",{detail}));
  const box=await c.wait(()=>Array.from(reader.querySelectorAll<HTMLElement>("[data-reader-pen-box]")).find(el=>onScreen(el)&&el.dataset.dock===(side?"leading":"top")),"live pen box dock");
  if(box.dataset.mini==="true")await clickControl(c,box,'[data-pen-action="expand"]');
  const capsule=await c.wait(()=>box.querySelector<HTMLElement>("[role=toolbar]"),"pen toolbar");
  if(kind==="mini"){await clickControl(c,box,'[data-pen-action="collapse"]');await c.wait(()=>box.dataset.mini==="true"&&!!box.querySelector('[data-pen-action="expand"]'),"collapsed pen");}
  else{
    const dismiss=box.querySelector<HTMLButtonElement>(".ar-pen-panel header button:last-child");if(dismiss){dismiss.click();await c.wait(()=>!box.querySelector(".ar-pen-panel"),"closed initial pen panel");}
    if(kind!=="left"&&kind!=="capsule"){
      if(kind==="overview"||side||kind==="dock"||kind==="rules"){
        await clickControl(c,box,'[data-pen-action="overview"]');
        if(kind!=="overview")await clickControl(c,box,'[data-pen-link="'+kind+'"]');
      }else if(kind.endsWith("Width") && box.dataset.compact!=="true"){
        const preset=await c.wait(()=>box.querySelector<HTMLButtonElement>("[data-pen-width]"),"inline stroke preset");
        preset.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}));
      }else await clickControl(c,box,'[data-pen-action="'+(kind.endsWith("Width")?"width":kind)+'"]');
      const panel=await c.wait(()=>Array.from(box.querySelectorAll<HTMLElement>('[data-pen-panel="'+kind+'"]')).find(onScreen),"active pen panel");
      const content=kind==="brush"?panel.querySelectorAll(".ar-swatches button").length===16:kind==="rules"?panel.querySelectorAll("input[type=checkbox]").length>=3:
        kind==="tools"?panel.querySelectorAll("[data-extra-tool]").length>2:kind==="dock"?panel.querySelectorAll("[data-dock-edge]").length===4:
        kind==="overview"?panel.querySelectorAll("[data-pen-link]").length===4:panel.querySelectorAll(".ar-pen-presets button").length===3;
      if(!content)throw new Error("Pen panel lacks its production controls");
      c.register("snapshotSurface",panel);
    }
  }
  if((capsule.getAttribute("aria-orientation")==="vertical")!==side)throw new Error("Pen box orientation was not committed");
  c.register("readerPenBox",capsule);
}

async function preparePagination(c:SceneContext,reader:HTMLElement,spread:boolean){
  await sceneAction(c,"reader.mode",{value:spread?"spread":"single"});await sceneAction(c,"reader.page",{value:"first"});
  const port=reader.querySelector<HTMLElement>(".ar-reader-scroll")!;
  if(!spread){await c.wait(()=>{const v=epubViewport(port);return v.axis==="y"&&v.index===0&&v.stride>0&&v.pages>=1&&reader.querySelector(".ar-mode-single article")?.textContent?.trim();},"paged chapter");return;}
  const leaves=await c.wait(()=>{
    const flow=reader.querySelector<HTMLElement>(".ar-epub-flow");if(!flow||Number(flow.dataset.epubLeaves)<1)return false;
    const a=flow.querySelector<HTMLElement>('[data-epub-leaf="0"]'),b=flow.querySelector<HTMLElement>('[data-epub-leaf="1"]'),article=flow.querySelector("article");
    if(!onScreen(a)||!onScreen(b)||!article||Math.abs(b.getBoundingClientRect().left-a.getBoundingClientRect().right-(port.clientWidth>600?16:10))>.5)return false;
    const walker=document.createTreeWalker(article,NodeFilter.SHOW_TEXT),range=document.createRange(),parts:DOMRect[]=[];
    while(walker.nextNode()){if(!walker.currentNode.textContent?.trim())continue;range.selectNodeContents(walker.currentNode);parts.push(...Array.from(range.getClientRects()));}
    article.querySelectorAll("img").forEach(img=>parts.push(img.getBoundingClientRect()));
    const contains=(el:HTMLElement)=>{const r=el.getBoundingClientRect();return parts.some(p=>p.width>.5&&p.height>.5&&p.left<r.right-1&&p.right>r.left+1&&p.top<r.bottom&&p.bottom>r.top);};
    return contains(a)&&(b.dataset.blank==="true"?!contains(b):contains(b))?[a,b]:false;
  },"two measured EPUB leaves and their paragraph fragments");
  c.register("epubPage1",leaves[0]);c.register("epubPage2",leaves[1]);
}

export async function prepareReaderScene(c:SceneContext):Promise<Record<string,unknown>>{
  const scene=c.req.args.scene,secondary=scene==="reader-secondary-page-jump-panel";
  const reader=await c.region(secondary?"referenceReader":"pdfReader",secondary?".study-reference .ar-reader":".ar-reader:not(.ar-reader-reference)");
  const id=reader.dataset.documentId,state=useAexusStore.getState(),route=state.route;
  const doc=state.documents.find(d=>d.id===id&&!d.isTrashed);if(!doc)throw new Error("Scene needs its real reader document");
  const scope=route.kind==="study"?route.studySetId:"",isEpub=doc.format==="epub";
  if(scene in penSurfaces)await preparePen(c,reader,penSurfaces[scene]);
  else if(scene==="document-reader-epub-paged"||scene==="document-reader-epub-two-page")await preparePagination(c,reader,scene.endsWith("two-page"));
  else if(scene.includes("-immersive-")){
    const write=scene.endsWith("-writing");
    if(!write){await sceneAction(c,"reader.tool",{value:"hand"});await useAexusStore.getState().setSetting("excerpt.recall-mask","true");}
    await setChrome(c,"immersive",true,".doc-immersive-exit");c.resetRegions();c.register("documentPane",reader);await c.region("immersiveExit",".doc-immersive-exit");
    await c.wait(()=>!reader.querySelector(".ar-reader-header,.ar-reader-footer"),"hidden reader chrome");
    if(write)await preparePen(c,reader,"capsule");else{
      const records=await api.listExcerpts(scope,doc.id),ex=records.find(r=>r.rects.some(b=>b.width>0&&b.height>0));
      if(ex){await sceneAction(c,"reader.page",{value:String(ex.pageIndex)});const hit=await c.wait(()=>reader.querySelector<HTMLElement>('[data-excerpt-id="'+CSS.escape(ex.id)+'"][data-recall-masked=true]'),"masked source excerpt");hit.scrollIntoView({block:"center"});await c.wait(()=>onScreen(hit),"visible recall mask");c.register("recallMask",hit);}
      const surface=await c.region("recallReader",".ar-reader-page.ar-tool-hand[data-recall-enabled=true]");if(!surface)throw new Error("Recall reader unavailable");
    }
  }else if(scene.endsWith("progress-preview")){
    const slider=await c.wait(()=>reader.querySelector<HTMLInputElement>(".ar-page-track input:not(:disabled)"),"enabled progress control");
    const r=slider.getBoundingClientRect();slider.dispatchEvent(new PointerEvent("pointermove",{bubbles:true,pointerType:"mouse",clientX:r.left+r.width*.63,clientY:r.top+r.height/2}));
    const preview=await c.region("progressPreview",".ar-rail-preview");
    if(!isEpub)await c.wait(()=>decoded(preview.querySelector("img")),"decoded preview thumbnail");
  }else if(scene.includes("annotations"))await prepareInk(c,doc,scope);
  else if(scene==="document-reader-virtual-pdf-editor"){
    await sceneAction(c,"reader.page",{value:"first"});
    await c.click(["阅读显示","Reader display"],reader);await c.click(["组合虚拟 PDF","Assemble virtual PDF"],reader);
    const panel=await c.region("snapshotSurface",".ar-virtual-pages");
    const total=Math.min(3,doc.pageCount);for(let i=0;i<total;i++){
      await c.click(["加入清单","Add to list"],panel);await c.wait(()=>panel.querySelectorAll("ol li").length===i+1,"source page selection");
    }
    c.register("virtualPageSelection",panel.querySelector("ol")!);
  }else if(scene.endsWith("excerpt-bar")||scene==="study-excerpt-palette"||scene==="reader-excerpt-overflow-panel"){
    const bar=await showSelectedExcerpt(c,doc,scope);
    if(scene==="study-excerpt-palette"){await clickControl(c,bar,'[data-excerpt-action="palette"]');const colors=await c.region("excerptPalette","[data-excerpt-palette=true]");if(colors.querySelectorAll("button").length!==16)throw new Error("Full excerpt palette unavailable");}
    if(scene==="reader-excerpt-overflow-panel"){
      await clickControl(c,bar,'[data-excerpt-action="overflow"]');
      const more=await c.wait(()=>{
        const id=bar.querySelector('[data-excerpt-action="overflow"]')?.getAttribute("aria-controls");
        const panel=id?document.getElementById(id):null;
        return panel?.dataset.excerptOverflow==="true"&&onScreen(panel)?panel:false;
      },"real excerpt overflow");
      c.register("excerptMore",more);
      for(const action of ["cloze","contents","recognize","delete","clear"])
        if(!more.querySelector('[data-excerpt-menu-action="'+action+'"]'))throw new Error("Excerpt action unavailable: "+action);
    }
  }
  else if(scene.endsWith("page-jump-panel")){
    await c.click(["页码或百分比跳转","Go to page or percentage"],reader);
    const panel=await c.wait(()=>Array.from(reader.querySelectorAll<HTMLElement>(".ar-jump")).find(onScreen),"real page jump surface");c.register("snapshotSurface",panel);
    if(doc.format==="pdf")await c.wait(()=>{
      const images=Array.from(panel.querySelectorAll<HTMLImageElement>(".ar-jump-thumbs img"));return images.length===Math.min(5,doc.pageCount)&&images.every(decoded);
    },"jump page thumbnails");
  }else throw new Error("Unsupported reader snapshot "+scene);
  if(!secondary)await observePage(c,isEpub);
  return {activeDocumentID:secondary?c.host.querySelector<HTMLElement>(".ar-reader:not(.ar-reader-reference)")?.dataset.documentId:id,
    ...(scope?{activeStudySetID:scope}:{}),...(secondary?{referenceDocumentID:id}:{})};
}
