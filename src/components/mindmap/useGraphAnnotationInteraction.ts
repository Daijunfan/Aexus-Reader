import { useLayoutEffect, useRef, useState } from "react";
import type { Sheet, Topic } from "../../types/aexus";
import { annotationExists, annotationText, type GraphAnnotationHit } from "./GraphAnnotationHit";
import type { GraphAnnotationEditorHandle } from "./GraphAnnotationEditor";

interface AnnotationDraft { sheetID:string; annotation:GraphAnnotationHit; value:string; original:string }
interface Options {
  sheet:Sheet;
  topics:ReadonlyMap<string,Topic>;
  topicSelectionCount:number;
  readOnly:boolean;
  active():boolean;
  clearTopics():void;
  focusCanvas():void;
  rename?(annotation:GraphAnnotationHit,value:string,original:string,sheetID:string):void;
  remove?(annotation:GraphAnnotationHit):void;
}

/** Annotation selection outlives its menu, but never outlives its sheet or model. */
export function useGraphAnnotationInteraction(options:Options) {
  const [selected,setSelected]=useState<GraphAnnotationHit|null>(null);
  const [draft,setDraft]=useState<AnnotationDraft|null>(null);
  const selectedRef=useRef<GraphAnnotationHit|null>(null);
  const draftRef=useRef<AnnotationDraft|null>(null);
  const editorRef=useRef<GraphAnnotationEditorHandle|null>(null);
  const sheetID=useRef(options.sheet.id);
  const current=useRef(options);
  current.current=options;

  function setSelection(annotation:GraphAnnotationHit|null) {
    selectedRef.current=annotation;setSelected(annotation);
  }
  function setEditing(value:AnnotationDraft|null) {
    draftRef.current=value;setDraft(value);
  }
  function revoke() {
    setEditing(null);setSelection(null);
  }
  useLayoutEffect(()=>{
    const changed=sheetID.current!==options.sheet.id;
    sheetID.current=options.sheet.id;
    const annotation=selectedRef.current;
    if(changed || (annotation && (options.topicSelectionCount>0 ||
      !annotationExists(options.sheet,options.topics,annotation))))revoke();
  },[options.sheet,options.topics,options.topicSelectionCount]);

  function select(annotation:GraphAnnotationHit) {
    const owner=current.current;
    if(!owner.active()||!annotationExists(owner.sheet,owner.topics,annotation))return false;
    owner.clearTopics();setSelection(annotation);return true;
  }
  function begin(annotation:GraphAnnotationHit) {
    const owner=current.current,editing=draftRef.current;
    if(editing?.sheetID===owner.sheet.id&&editing.annotation.kind===annotation.kind&&editing.annotation.id===annotation.id)return;
    if(owner.readOnly||!owner.rename||!commit()||!select(annotation))return;
    const value=annotationText(owner.sheet,owner.topics,annotation);
    if(value!==null)setEditing({sheetID:owner.sheet.id,annotation,value,original:value});
  }
  function finish(value:string,reason:"keyboard"|"blur"|"external") {
    const editing=draftRef.current,owner=current.current;
    if(!editing)return;
    setEditing(null);
    if(owner.active() && owner.sheet.id===editing.sheetID && !owner.readOnly && annotationExists(owner.sheet,owner.topics,editing.annotation) &&
      annotationText(owner.sheet,owner.topics,editing.annotation)===editing.original && value!==editing.original)
      owner.rename?.(editing.annotation,value,editing.original,editing.sheetID);
    if(reason!=="blur"&&owner.active())owner.focusCanvas();
  }
  function cancel() {
    if(!draftRef.current)return;
    setEditing(null);if(current.current.active())current.current.focusCanvas();
  }
  function commit() {
    if(!draftRef.current)return true;
    if(editorRef.current)return editorRef.current.commit();
    finish(draftRef.current.value,"external");return true;
  }
  function change(value:string) {
    const editing=draftRef.current;if(editing)setEditing({...editing,value});
  }
  function remove(annotation=selectedRef.current) {
    const owner=current.current;
    if(!annotation||owner.readOnly||!owner.active()||!owner.remove||
      !annotationExists(owner.sheet,owner.topics,annotation))return false;
    setEditing(null);setSelection(null);owner.remove(annotation);owner.focusCanvas();return true;
  }
  return {selected,draft,editorRef,select,begin,finish,cancel,commit,change,remove,revoke,
    clear(){if(selectedRef.current||draftRef.current)revoke();},
    current:()=>selectedRef.current,editing:()=>draftRef.current};
}
