import { useLayoutEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { Flashcard } from "../../types/aexus";
import { splitClozes, type Translate } from "./ReviewContent";

export const reviewSpeechLanguages=[
  ["auto","自动","Automatic"],["en-US","英语","English"],["zh-CN","普通话","Mandarin Chinese"],["pt-PT","葡萄牙语","Portuguese"],
  ["fr-FR","法语","French"],["de-DE","德语","German"],["it-IT","意大利语","Italian"],["es-ES","西班牙语","Spanish"],
  ["ru-RU","俄语","Russian"],["ja-JP","日语","Japanese"],["ko-KR","韩语","Korean"],
] as const;
export const speedKey="review.speech.speed", languageKey="review.speech.language";
export const reviewSpeechRates=[[1,"默认","Default"],[.75,"慢","Slow"],[1.2,"快","Fast"],[1.4,"非常快","Very fast"]] as const;
export function rateFor(value:string|null|undefined) {
  const named:Record<string,number>={default:1,slow:.75,fast:1.2,"very-fast":1.4};
  const n=named[value??""]??Number(value??1);
  return Number.isFinite(n)&&n>=.5&&n<=2?n:1;
}
function languageFor(value:string|null|undefined) {
  return reviewSpeechLanguages.find(([id])=>id===value)?.[0]??"auto";
}
function bounded<T>(operation:Promise<T>,ms:number):Promise<T>{
  return new Promise((resolve,reject)=>{
    const timer=window.setTimeout(()=>reject(new Error("Speech preparation timed out")),ms);
    operation.then(v=>{clearTimeout(timer);resolve(v);},e=>{clearTimeout(timer);reject(e);});
  });
}
export async function readSpeechPreferences(accept:()=>boolean){
  const before=useAexusStore.getState().settings;
  const [language,rate]=await bounded(Promise.all([api.getSetting(languageKey),api.getSetting(speedKey)]),3500);
  if(!accept())return null;
  const current=useAexusStore.getState().settings;
  // A newer UI edit may have been published while IPC was returning. Only merge fields
  // whose in-memory values still match our read's starting point.
  const lang=languageFor(before[languageKey]===current[languageKey]?language:current[languageKey]);
  const speed=rateFor(before[speedKey]===current[speedKey]?rate:current[speedKey]);
  if(current[languageKey]!==lang || current[speedKey]!==String(speed))
    useAexusStore.setState({settings:{...current,[languageKey]:lang,[speedKey]:String(speed)}});
  return {language:lang,rate:speed};
}

function paragraphs(values:string[]) {
  return [...new Set(values.flatMap(s=>s.split(/\r?\n/)).map(s=>s.trim()).filter(Boolean))].join("\n");
}
function plain(s:string){return splitClozes(s).map(p=>p.text).join("");}
function frontTitle(title:string,blank:string){
  return splitClozes(title).map(p=>p.group===undefined?p.text:(p.hint||blank)).join("");
}
interface VoiceCard {
  card:Flashcard|undefined;study:string|null;flipped:boolean;active:boolean;
  visiblePrompt:string;clozeText:string;hasCloze:boolean;reveal:()=>void;error:(s:string)=>void;t:Translate;
}
type Phase="off"|"preparing"|"speaking"|"paused"|"waiting";
function speechText(view:VoiceCard,source:string,image:boolean){
  const card=view.card!;
  const title=frontTitle(card.frontTitle,view.t("空白","blank"));
  if(view.flipped){
    return paragraphs([view.hasCloze?view.clozeText:"",plain(card.backContent),
      image&&card.questionMode!=="excerptToComment"?plain(source):""])||plain(source);
  }
  const front=view.hasCloze
    ? paragraphs([title && !view.clozeText.startsWith(title.slice(0,10))?title:"",view.visiblePrompt])
    : card.questionMode==="titleToContent"?(title||card.frontPrompt):(card.frontPrompt||title);
  return paragraphs([front,image&&card.questionMode==="excerptToComment"?plain(source):""]);
}

/** The current utterance and each asynchronous preparation belong to exactly one mounted
 * card face. A late detector, cancellation, or OS completion cannot reveal a later card. */
export function useReviewSpeech(view:VoiceCard){
  const latest=useRef(view),enabled=useRef(false),generation=useRef(0),mounted=useRef(false);
  const pausedHere=useRef(false),active=useRef<SpeechSynthesisUtterance|null>(null),menuRead=useRef(0),[phase,setPhase]=useState<Phase>("off");
  const supported=typeof window.speechSynthesis!=="undefined"&&typeof SpeechSynthesisUtterance!=="undefined";
  useLayoutEffect(()=>{latest.current=view;});
  function interrupt(){
    generation.current++;
    if(active.current){
      active.current.onend=null;active.current.onerror=null;active.current.onstart=null;
      active.current=null;
      if(supported)window.speechSynthesis.cancel();
      if(pausedHere.current && supported){pausedHere.current=false;window.speechSynthesis.resume();}
    }
  }
  function stop(){
    enabled.current=false;interrupt();if(mounted.current)setPhase("off");
  }
  function owns(id:number,model:VoiceCard){
    const route=useAexusStore.getState().route,now=latest.current;
    return mounted.current&&enabled.current&&generation.current===id&&route.kind==="review"&&(route.studySetId??null)===model.study&&
      now.active&&now.card?.id===model.card?.id&&now.card?.studySetID===model.card?.studySetID&&now.flipped===model.flipped&&
      now.visiblePrompt===model.visiblePrompt&&now.card?.frontTitle===model.card?.frontTitle&&now.card?.backContent===model.card?.backContent;
  }
  async function play(){
    interrupt();
    const model=latest.current,card=model.card,id=generation.current;
    if(!card||!supported||!owns(id,model)){stop();return;}
    const prepareUntil=Date.now()+6500;
    setPhase("preparing");
    try{
      const needSource=!!card.sourceExcerptID && (!!card.imagePath||!card.backContent||card.questionMode==="excerptToComment"||!!model.flipped);
      const [prefs,ex]=await Promise.all([
        readSpeechPreferences(()=>owns(id,model)),
        needSource?bounded(api.listExcerpts(card.studySetID,card.documentID),3500).then(list=>list.find(e=>e.id===card.sourceExcerptID&&e.studySetID===card.studySetID)).catch(()=>undefined):Promise.resolve(undefined)
      ]);
      if(!prefs||!owns(id,model))return;
      const text=speechText(model,ex?.ocrText?.trim()||ex?.text||"",!!(card.imagePath||ex?.imagePath||ex?.kind==="rectImage"||ex?.kind==="lassoImage")).trim();
      if(!text){
        if(!model.flipped&&speechText({...model,flipped:true},ex?.ocrText?.trim()||ex?.text||"",!!(card.imagePath||ex?.imagePath)).trim()){model.reveal();return;}
        stop();model.error(model.t("当前卡片没有可朗读的文字","The current card has no text to read"));return;
      }
      const utter=new SpeechSynthesisUtterance(text);
      let lang:string|null=prefs.language;
      if(lang==="auto"){
        // Native identification is local and text-only. A missing or unavailable recognizer
        // leaves the voice unspecified, allowing the operating system to apply its default.
        let sample=text.slice(0,8192);
        if(/[\uD800-\uDBFF]$/.test(sample))sample=sample.slice(0,-1);
        lang=await bounded(invoke<string|null>("detect_review_speech_language",{text:sample}),2200).catch(()=>null);
      }
      if(!owns(id,model))return;
      if(Date.now()>prepareUntil){stop();model.error(model.t("朗读准备已超时","Speech preparation timed out"));return;}
      const currentPrefs=useAexusStore.getState().settings;
      if(languageFor(currentPrefs[languageKey])!==prefs.language || rateFor(currentPrefs[speedKey])!==prefs.rate){void play();return;}
      if(lang){
        utter.lang=lang;
        const voices=window.speechSynthesis.getVoices?.()??[];
        const normalized=lang.toLowerCase(),primary=normalized.split("-")[0];
        const local=voices.find(voice=>voice.localService&&voice.lang.toLowerCase()===normalized)
          ??voices.find(voice=>voice.localService&&voice.lang.toLowerCase().split("-")[0]===primary);
        if(local)utter.voice=local;
      }
      utter.rate=prefs.rate;
      utter.onstart=()=>{if(owns(id,model)&&active.current===utter)setPhase("speaking");};
      utter.onend=()=>{
        if(!owns(id,model)||active.current!==utter)return;
        active.current=null;
        if(!model.flipped){model.reveal();return;}
        setPhase("waiting");
      };
      utter.onerror=e=>{
        if(!owns(id,model)||active.current!==utter)return;
        stop();
        if(e.error!=="interrupted"&&e.error!=="canceled")model.error(model.t("朗读失败","Speech failed")+" · "+e.error);
      };
      active.current=utter;setPhase("speaking");window.speechSynthesis.speak(utter);
    }catch(reason){if(owns(id,model)){stop();model.error(String(reason));}}
  }
  function toggle(){if(enabled.current)stop();else if(latest.current.active&&latest.current.card&&supported){enabled.current=true;void play();}}
  function pause(){
    if(!active.current||!enabled.current||!supported)return;
    if(phase==="paused"){window.speechSynthesis.resume();pausedHere.current=false;setPhase("speaking");}
    else if(phase==="speaking"){window.speechSynthesis.pause();pausedHere.current=true;setPhase("paused");}
  }
  function refresh(){
    const id=++menuRead.current;
    return readSpeechPreferences(()=>mounted.current&&menuRead.current===id).catch(e=>{if(mounted.current&&menuRead.current===id)latest.current.error(String(e));});
  }
  useLayoutEffect(()=>{
    mounted.current=true;
    return()=>{mounted.current=false;menuRead.current++;enabled.current=false;interrupt();};
  },[]);
  useLayoutEffect(()=>{
    if(!enabled.current)return;
    if(view.active&&view.card)void play();else stop();
  },[view.active,view.study,view.card?.id,view.flipped,view.visiblePrompt,view.card?.frontTitle,view.card?.backContent]);
  return {phase,supported,toggle,pause,stop,refresh};
}
