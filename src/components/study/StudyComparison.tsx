import { useLayoutEffect, useRef, useState, type ComponentProps, type CSSProperties, type ReactNode } from "react";
import { Columns2, X } from "lucide-react";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, Excerpt, ReaderToolMode, StudySet } from "../../types/aexus";
import { DocumentReaderPane, supportedReaderTools } from "../reader/DocumentReaderPane";
import { ReaderComparisonContext } from "../reader/readerComparison";
import "./StudyComparison.css";

function candidates(study:StudySet,documents:AexusDocument[],primaryID:string) {
  return study.documentIDs.map(id=>documents.find(d=>d.id===id && !d.isTrashed && d.id!==primaryID))
    .filter((d):d is AexusDocument=>!!d);
}

/** Native comparison gives an attached notebook pair priority over the next mounted document. */
export function chooseStudyReference(study:StudySet,documents:AexusDocument[],primaryID:string) {
  const available=candidates(study,documents,primaryID);
  const pair=study.attachedNotebooks?.find(n=>n.sourceDocumentID===primaryID || n.notebookDocumentID===primaryID);
  const pairedID=pair?.sourceDocumentID===primaryID?pair.notebookDocumentID:pair?.sourceDocumentID;
  return available.find(d=>d.id===pairedID)??available[0]??null;
}

interface Props {
  study:StudySet;documents:AexusDocument[];primary:AexusDocument;referenceID:string|null;
  onReferenceChange:(id:string|null)=>void;tool:ReaderToolMode;color:number;
  onToolChange:(tool:ReaderToolMode)=>void;onSelectColor:(color:number)=>void;
  onExcerptChanged?:()=>void|Promise<void>;onDocumentUpdated?:(document:AexusDocument)=>void;
  committedExcerpts?:ReadonlyMap<string,Excerpt>;
  mapBindings:Pick<ComponentProps<typeof DocumentReaderPane>,"autoAddToMindMap"|"beforeCreateExcerpt"|"getFocusedTopicId"|"getInsertionTarget"|"targetParentTopicId"|"sheetIndex"|"onImportTOC">;
  onNavigateTopic:(documentID:string,nodeID:string,edit?:boolean,ownsSelection?:()=>boolean)=>void|Promise<void>;
  children:ReactNode;
}

export function StudyComparison({study,documents,primary,referenceID,onReferenceChange,tool,color,
  onToolChange,onSelectColor,onExcerptChanged,onDocumentUpdated,committedExcerpts,mapBindings,onNavigateTopic,children}:Props) {
  const t=useText(),immersive=useAexusStore(s=>s.settings["reader.immersive"]==="true");
  const [ratio,setRatio]=useState(.5);
  const host=useRef<HTMLDivElement>(null),drag=useRef<number|null>(null);
  const available=candidates(study,documents,primary.id),reference=available.find(d=>d.id===referenceID);
  const allowed=reference?supportedReaderTools(reference.format):[];
  const pair=study.attachedNotebooks?.find(item=>reference && (
    (item.sourceDocumentID===primary.id && item.notebookDocumentID===reference.id) ||
    (item.notebookDocumentID===primary.id && item.sourceDocumentID===reference.id)));
  const pairKey=pair ? [study.id,primary.id,reference!.id,pair.pageOffset].join("/") : "";
  // Keep the actual visible positions when either pane becomes the primary tab.
  const [positions,setPositions]=useState<Record<string,number>>({});
  const primaryCount=primary.virtualPDF?.pages.length??primary.pageCount;
  const referenceCount=reference?.virtualPDF?.pages.length??reference?.pageCount??0;
  const primaryPage=Math.max(0,Math.min(primaryCount-1,positions[primary.id]??primary.currentPage));
  const offset=pair ? (pair.sourceDocumentID===primary.id?-pair.pageOffset:pair.pageOffset) : 0;
  const referencePage=Math.max(0,Math.min(referenceCount-1,primaryPage+offset));
  useLayoutEffect(()=>{
    if(pair && reference)setPositions(old=>({...old,[primary.id]:primaryPage,[reference.id]:referencePage}));
  },[pairKey]);
  const comparison={
    attached:!!pair,primaryID:primary.id,referenceID:reference?.id??"",primaryPage,referencePage,
    navigate:(documentID:string,page:number)=>{
      if(!pair || !reference){
        setPositions(old=>old[documentID]===page?old:{...old,[documentID]:page});
        return true;
      }
      const destination=documentID===primary.id?page:page-offset;
      if(!Number.isSafeInteger(destination)||destination<0||destination>=primaryCount)return false;
      const following=Math.max(0,Math.min(referenceCount-1,destination+offset));
      setPositions(old=>old[primary.id]===destination && old[reference.id]===following?old:
        {...old,[primary.id]:destination,[reference.id]:following});
      return true;
    },
  };
  const bound=(value:number)=>{
    const width=(host.current?.clientWidth??0)-6;
    return width>=500?Math.max(260/width,Math.min(1-240/width,value)):Math.max(.25,Math.min(.75,value));
  };
  return <ReaderComparisonContext.Provider value={comparison}><div ref={host} className={"study-comparison"+(reference?" has-reference":"")} style={{"--comparison-width":ratio*100+"%"} as CSSProperties}>
    <div className="study-primary">{children}</div>
    {reference && <><div className="study-reference-divider" role="separator" aria-label={t("调整双文对照比例","Resize document comparison")}
      aria-orientation="vertical" aria-valuenow={Math.round(ratio*100)} tabIndex={0}
      onKeyDown={e=>{if(e.key==="ArrowLeft"||e.key==="ArrowRight") {e.preventDefault();e.stopPropagation();setRatio(v=>bound(v+(e.key==="ArrowLeft"?-.025:.025)));}}}
      onDoubleClick={()=>setRatio(bound(.5))}
      onPointerDown={e=>{if(e.button!==0)return;e.preventDefault();drag.current=e.pointerId;e.currentTarget.setPointerCapture(e.pointerId);}}
      onPointerMove={e=>{const box=host.current?.getBoundingClientRect();if(drag.current===e.pointerId&&box&&box.width>6)setRatio(bound((e.clientX-box.left-3)/(box.width-6)));}}
      onPointerUp={()=>{drag.current=null;}} onLostPointerCapture={()=>{drag.current=null;}}/>
      <section className="study-reference" data-reference-document-id={reference.id} aria-label={t("对照文档","Reference document")}>
        <DocumentReaderPane key={reference.id} role="reference" document={reference} studySetId={study.id} committedExcerpts={committedExcerpts}
          {...mapBindings} onNavigateTopic={(nodeID,edit,ownsSelection)=>onNavigateTopic(reference.id,nodeID,edit,ownsSelection)}
          toolMode={allowed.includes(tool)?tool:(allowed[0]??"hand")} activeColorIndex={color} immersive={immersive}
          onToolChange={onToolChange} onSelectColor={onSelectColor} onExcerptChanged={onExcerptChanged}
          onExcerptCreated={onExcerptChanged?async()=>{await onExcerptChanged();}:undefined} onDocumentUpdated={onDocumentUpdated}
          headerCenter={<label className="study-reference-picker"><Columns2 size={13}/>
            <select aria-label={t("对照文档","Reference document")} value={reference.id} onChange={e=>onReferenceChange(e.target.value)}>
              {available.map(d=><option key={d.id} value={d.id}>{d.title}</option>)}</select></label>}
          headerRightExtra={<button type="button" aria-label={t("关闭双文对照","Close comparison")} title={t("关闭双文对照","Close comparison")} onClick={()=>onReferenceChange(null)}><X size={14}/></button>}/>
      </section></>}
  </div></ReaderComparisonContext.Provider>;
}
