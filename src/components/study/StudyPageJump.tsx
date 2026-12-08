import { useEffect, useRef, useState } from "react";
import { BookOpenCheck } from "lucide-react";
import { useText } from "../../store/i18n";
import { dispatchLiveCommand } from "../../store/liveCommands";
import type { AexusDocument } from "../../types/aexus";
import { Popup } from "./StudyControls";
import "./StudyPageJump.css";

interface Position {index:number;count:number}
interface Props {
  document:AexusDocument;
  studyID:string;
  onOpen?:()=>void;
  onNavigate?:(documentID:string,pageIndex:number)=>void;
}
export function StudyPageJump({document:doc,studyID,onOpen,onNavigate}:Props){
  const t=useText(),trigger=useRef<HTMLButtonElement>(null),input=useRef<HTMLInputElement>(null);
  const [anchor,setAnchor]=useState<DOMRect|null>(null),[position,setPosition]=useState<Position|null>(null);
  const [text,setText]=useState(""),[error,setError]=useState(""),[pending,setPending]=useState(false);
  const owner=useRef<AbortController|null>(null),busy=useRef(false),epub=doc.format==="epub";
  const label=t(epub?"跳转到章节":"跳转到页码",epub?"Go to chapter":"Go to page number");
  function close(){
    owner.current?.abort();owner.current=null;busy.current=false;setPending(false);setAnchor(null);
  }
  useEffect(()=>()=>{owner.current?.abort();owner.current=null;busy.current=false;},[doc.id,studyID]);
  useEffect(()=>{if(position&&anchor){input.current?.focus();input.current?.select();}},[position,anchor]);
  async function read(controller:AbortController,index?:number) {
    const result=await dispatchLiveCommand({id:crypto.randomUUID(),command:index===undefined?"reader.viewport":"reader.page",
      args:index===undefined?{}:{value:String(index)},studySetID:studyID,documentID:doc.id,signal:controller.signal});
    const value=result.viewport as {documentID?:string;pageIndex?:number;pageCount?:number}|undefined;
    const count=value?.pageCount,current=value?.pageIndex;
    if(value?.documentID!==doc.id || typeof count!=="number" || typeof current!=="number" ||
      !Number.isSafeInteger(count) || !Number.isSafeInteger(current) || count<1 || current<0 || current>=count || (index!==undefined&&current!==index))
      throw new Error(t("无法读取此文档的位置","The current document position is unavailable"));
    return {index:current,count};
  }
  const open=async()=>{
    if(anchor){close();return;}
    onOpen?.();
    const controller=new AbortController();owner.current=controller;
    setError("");setPosition(null);setAnchor(trigger.current?.getBoundingClientRect()??null);
    try{
      const current=await read(controller);
      if(owner.current===controller){setPosition(current);setText(String(current.index+1));}
    }catch(reason){if(owner.current===controller)setError(String(reason));}
  };
  async function jump(index:number){
    const controller=owner.current;
    if(!controller||!position||busy.current)return;
    busy.current=true;setPending(true);setError("");
    try{
      const actual=await read(controller,Math.max(0,Math.min(index,position.count-1)));
      if(owner.current!==controller || controller.signal.aborted)return;
      onNavigate?.(doc.id,actual.index);
      close();
    }
    catch(reason){if(owner.current===controller)setError(String(reason));}
    finally{if(owner.current===controller){busy.current=false;setPending(false);}}
  }
  if(doc.format==="media")return null;
  return <><button type="button" ref={trigger} className="study-control study-menu-trigger" title={label} aria-label={label}
    aria-haspopup="dialog" aria-expanded={!!anchor} onClick={()=>void open()}><BookOpenCheck size={14}/></button>
    {anchor&&<Popup anchor={anchor} label={label} close={close} trigger={trigger.current}><section className="study-workspace-jump" data-document-id={doc.id}>
      <header><strong>{label}</strong>{position&&<small>{position.index+1} / {position.count}</small>}</header>
      {position ? <><form onSubmit={e=>{e.preventDefault();const clean=text.normalize("NFKC").trim();if(!/^[-+]?\d+$/.test(clean)||!Number.isSafeInteger(Number(clean))){setError(t("请输入整数页码","Enter an integer page number"));return;}void jump(Number(clean)-1);}}>
        <label><span>{epub?t("章","Ch."):"P."}</span><input ref={input} inputMode="numeric" aria-label={t(epub?"目标章节":"目标页码",epub?"Target chapter":"Target page")}
          value={text} placeholder={"1 – "+position.count} onChange={e=>setText(e.target.value)} disabled={pending}/></label>
        <button type="submit" disabled={pending||!text.trim()}>{t("前往","Go")}</button></form>
        {position.count>1&&<div className="study-jump-steps">
          {[[0,t(epub?"首章":"首页","First")],[position.index-1,t(epub?"上一章":"上一页","Previous")],
            [position.index+1,t(epub?"下一章":"下一页","Next")],[position.count-1,t(epub?"末章":"末页","Last")]].map(([n,name])=>
            <button type="button" key={name} onClick={()=>void jump(Number(n))} disabled={pending||Number(n)===position.index||Number(n)<0||Number(n)>=position.count}>{name}</button>)}</div>}
        {doc.bookmarks.some(n=>n>=0&&n<position.count)&&<div className="study-jump-marks"><small>{t("文档书签","Document bookmarks")}</small>
          <div>{doc.bookmarks.filter(n=>n>=0&&n<position.count).map(n=><button type="button" key={n} onClick={()=>void jump(n)} disabled={pending}>{epub?t("章 ","Ch. "):"P."}{n+1}</button>)}</div></div>}
      </>:!error&&<p role="status">{t("正在读取页码…","Reading document position…")}</p>}
      {error&&<p role="alert">{error}</p>}
    </section></Popup>}</>;
}
