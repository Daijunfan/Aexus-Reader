import { useLayoutEffect, useRef, useState } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument } from "../../types/aexus";

// A native recognition already in progress completes its guarded commit. Never enqueue
// another page after cancellation, replacement of the source, or leaving this reader.
export function useReaderOcr(doc:AexusDocument, page:number) {
  const db=useAexusStore(s=>s.dbPath),toast=useAexusStore(s=>s.showToast),t=useText();
  const [progress,setProgress]=useState("");
  const job=useRef<AbortController|null>(null);
  const available=!doc.virtualPDF && !!doc.filePath && doc.pageCount>0 &&
    (doc.format==="pdf"||doc.format==="image");
  useLayoutEffect(()=>{
    setProgress("");
    return ()=>{job.current?.abort();job.current=null;};
  },[db,doc.id,doc.filePath,doc.fileSize,doc.pageCount,available]);

  async function start(all:boolean) {
    if(!available||job.current)return;
    const active=new AbortController();
    job.current=active;
    const total=all?doc.pageCount:1;
    let indexed=0,attempted=0,firstError="";
    try {
      while(attempted<total&&!active.signal.aborted&&useAexusStore.getState().dbPath===db){
        const index=all?attempted:page;
        setProgress(all?(attempted+1)+"/"+total:"P."+(page+1)+"…");
        try {
          await api.indexOcrPage(doc.id,index);
          indexed++;
        }catch(reason){
          firstError ||= String(reason);
        }
        attempted++;
      }
      if(job.current!==active||useAexusStore.getState().dbPath!==db)return;
      const status=attempted<total?t("已停止离线 OCR","Offline OCR stopped"):t("离线 OCR 完成","Offline OCR finished");
      toast(status+" · "+t("已索引 ","Indexed ")+indexed+"/"+attempted+
        (firstError?" · "+t("未识别 ","Skipped ")+(attempted-indexed)+" · "+firstError:""));
    } finally {
      if(job.current===active){job.current=null;setProgress("");}
    }
  }
  return {available,progress,start,cancel:()=>job.current?.abort()};
}
