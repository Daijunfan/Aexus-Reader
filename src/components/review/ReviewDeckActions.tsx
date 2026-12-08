import { useMemo, useState, type FormEvent } from "react";
import { invoke } from "@tauri-apps/api/core";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { HIGHLIGHT_PALETTE, type Flashcard, type Topic } from "../../types/aexus";
import { splitClozes, useResource, type Translate } from "./ReviewContent";

export type DeckAction = "generate" | "newCard" | "rename";
export interface ReviewChange {studyID:string;deck:string;count:number;cardID?:string}
interface Props {
  action:DeckAction; initial:string|null; initialDeck:string; cards:Flashcard[]; pending:boolean; t:Translate;
  run:(operation:()=>Promise<ReviewChange>)=>Promise<void>;
}

const modeNames = {
  cloze:["挖空","Cloze"], titleToContent:["标题到内容","Title to content"],
  frontBack:["正反面","Front and back"], excerptToComment:["摘录到批注","Excerpt to comment"],
} as const;

function branchList(roots:Topic[]) {
  const pending=roots.slice().reverse(),items:{id:string;title:string}[]=[];
  while(pending.length) {
    const node=pending.pop()!;
    if(node.title.trim()) items.push({id:node.id,title:node.title});
    for(let i=node.children.length-1;i>=0;i--) pending.push(node.children[i]);
  }
  return items;
}

export function ReviewDeckActions({action,initial,initialDeck,cards,pending,t,run}:Props) {
  const sets=useAexusStore(s=>s.studySets).filter(s=>!s.isTrashed);
  const [scope,setScope]=useState(initial??sets[0]?.id??"");
  const queriedCards=useResource(useMemo(()=>action==="rename"&&scope&&scope!==initial?()=>api.listFlashcards(scope,false):null,[action,initial,scope]));
  const scopedCards=scope===initial?cards.filter(c=>c.studySetID===scope):queriedCards?.data??[];
  const available=[...new Set(scopedCards.map(c=>c.deckName))].sort((a,b)=>a.localeCompare(b));
  const [oldDeck,setOldDeck]=useState(()=>available.includes(initialDeck)?initialDeck:available[0]??"");
  const selectedDeck=available.includes(oldDeck)?oldDeck:available[0]??"";
  const [deck,setDeck]=useState(()=>action==="rename"?oldDeck:initialDeck||sets.find(s=>s.id===scope)?.title||"");
  const [mode,setMode]=useState<Flashcard["questionMode"]>(action==="generate"?"titleToContent":"cloze");
  const [branch,setBranch]=useState(""),[marked,setMarked]=useState(false),[split,setSplit]=useState(true);
  const [title,setTitle]=useState(""),[prompt,setPrompt]=useState(""),[back,setBack]=useState("");
  const [markup,setMarkup]=useState(""),[word,setWord]=useState(""),[color,setColor]=useState(7),[error,setError]=useState("");
  const workbook=useResource(useMemo(()=>action==="generate"&&scope?()=>api.getStudyWorkbook(scope):null,[scope,action]));
  const branches=useMemo(()=>workbook?.data?branchList(workbook.data.workbook.sheets.flatMap(s=>[s.root,...s.floating])):[],[workbook]);
  function chooseScope(id:string) {
    setScope(id);setBranch("");setError("");
    const first=id===initial?cards.find(c=>c.studySetID===id)?.deckName??"":"";
    setOldDeck(first);setDeck(action==="rename"?first:sets.find(s=>s.id===id)?.title??"");
  }
  function wrap() {
    const needle=word.trim(),source=markup||back;
    const parts=splitClozes(source);
    if(!needle||/[{}\r\n]/.test(needle)){setError(t("请输入不含花括号或换行的关键词","Enter a term without braces or line breaks"));return;}
    const used=new Set(parts.flatMap(p=>p.group===undefined?[]:[p.group]));
    let group=1;while(used.has(group)&&group<=999)group++;
    if(group>999){setError(t("挖空组已满","All cloze groups are in use"));return;}
    const marker="{{c"+group+"::"+needle+"}}";
    const chunks=source.split(/(\{\{[^{}]*\}\}|==[^=\r\n]+==|<span\b[^>]*>[\s\S]*?<\/span\s*>)/gi);
    const i=chunks.findIndex((part,index)=>index%2===0&&part.includes(needle));
    if(i<0){setError(t("正文中没有未标记的匹配词","No unmarked occurrence in the text"));return;}
    chunks[i]=chunks[i].replace(needle,()=>marker);setMarkup(chunks.join(""));setWord("");setError("");
  }
  const isGenerate=action==="generate",isNew=action==="newCard";
  const createsDefault=isNew&&!sets.length;
  const valid=(scope||createsDefault) && (isNew?Boolean(title.trim()||back.trim()||(mode==="cloze"?markup.trim():prompt.trim())):
    isGenerate?Boolean(deck.trim() && workbook?.data):Boolean(selectedDeck&&deck.trim()&&selectedDeck!==deck.trim()));
  async function submit(event:FormEvent) {
    event.preventDefault();if(!valid||pending)return;
    const chosen=deck.trim()||(isNew?t("默认卡片组","Default deck"):"");
    await run(async()=>{
      if(action==="rename") {
        const count=await invoke<number>("rename_review_deck",{studySetId:scope,oldName:selectedDeck,newName:chosen});
        return {studyID:scope,deck:chosen,count};
      }
      if(isGenerate) {
        const count=await invoke<number>("generate_review_deck",{studySetId:scope,deckName:chosen,branchNodeId:branch||null,preferredMode:mode,onlyMarked:marked,splitCloze:split});
        return {studyID:scope,deck:chosen,count};
      }
      const parts=mode==="cloze"?splitClozes(markup):[],cloze=parts.some(p=>p.group!==undefined);
      const plain=parts.map(p=>p.text).join(""),resolvedTitle=title.trim()||Array.from(plain||prompt.trim()||back.trim()).slice(0,32).join("");
      const front=cloze?parts.map(p=>p.group===undefined?p.text:"["+(p.hint||"…")+"]").join(""):prompt.trim()||plain||resolvedTitle;
      const card=await invoke<Flashcard>("create_manual_review_card",{studySetId:scope||null,deckName:chosen,questionMode:mode,
        frontTitle:resolvedTitle,frontPrompt:front,backContent:back.trim()?back:plain,clozeMarkup:cloze?markup:"",colorIndex:color});
      if(!scope) await useAexusStore.getState().refreshLibrary().catch(e=>useAexusStore.getState().showToast(String(e)));
      return {studyID:card.studySetID,deck:card.deckName,count:1,cardID:card.id};
    });
  }
  return <form onSubmit={submit} data-review-deck-action={action}>
    <fieldset disabled={pending}>
      {(isGenerate||sets.length>1||!scope) && <label>{t("来源学习集","Study set")}<select value={scope} onChange={e=>chooseScope(e.target.value)}>
        {!sets.length && <option value="">{t("默认学习集","Default study set")}</option>}
        {sets.map(s=><option key={s.id} value={s.id}>{s.title}</option>)}</select></label>}
      {action==="rename" && <label>{t("复习卡片组","Review deck")}<select value={selectedDeck} onChange={e=>{setOldDeck(e.target.value);setDeck(e.target.value);}}>
        {available.map(name=><option key={name}>{name}</option>)}</select></label>}
      <label>{action==="rename"?t("新名称","New name"):t("目标复习卡片组名称","Destination deck")}<input value={deck} autoComplete="off" onChange={e=>setDeck(e.target.value)}/></label>
      {isGenerate && <label>{t("限定脑图分支","Limit to branch")}<select value={branch} onChange={e=>setBranch(e.target.value)}>
        <option value="">{t("整套学习集全部节点与摘录","All study nodes and excerpts")}</option>
        {branches.map(n=><option value={n.id} key={n.id}>{n.title}</option>)}</select></label>}
      {(isGenerate||isNew) && <label>{t("制卡模板","Question type")}<select value={mode} onChange={e=>setMode(e.target.value as Flashcard["questionMode"])}>
        {(Object.keys(modeNames) as Flashcard["questionMode"][]).filter(m=>isGenerate||m!=="excerptToComment").map(m=><option key={m} value={m}>{t(modeNames[m][0],modeNames[m][1])}</option>)}</select></label>}
      {isGenerate && <><label><input type="checkbox" checked={marked} onChange={e=>setMarked(e.target.checked)}/>{t("仅导入含挖空或重点标记的卡片","Only clozes or marked sources")}</label>
        <label><input type="checkbox" checked={split} onChange={e=>setSplit(e.target.checked)}/>{t("多组挖空自动拆分为独立子卡片","Split cloze groups into separate cards")}</label></>}
      {isNew && <><label>{t("卡片正面标题","Front title")}<input value={title} onChange={e=>setTitle(e.target.value)}/></label>
        {mode==="cloze"?<><label>{t("挖空正文","Cloze text")}<textarea rows={3} value={markup} onChange={e=>setMarkup(e.target.value)}/></label>
          <label>{t("关键词","Keyword")}<span><input value={word} onChange={e=>setWord(e.target.value)}/><button type="button" disabled={!word.trim()} onClick={wrap}>{t("挖空","Make cloze")}</button></span></label></>:
          <label>{t("正面问题","Front question")}<textarea rows={2} value={prompt} onChange={e=>setPrompt(e.target.value)}/></label>}
        <label>{t("背面答案","Back answer")}<textarea rows={3} value={back} onChange={e=>setBack(e.target.value)}/></label>
        <div className="rv-color-choices" role="group" aria-label={t("卡片标色","Card color")}>{HIGHLIGHT_PALETTE.map(s=><button key={s.index} type="button" aria-label={t(s.name,"Color "+(s.index+1))} aria-pressed={color===s.index} style={{background:s.base}} onClick={()=>setColor(s.index)}/>)}</div></>}
      {(error||workbook?.error||queriedCards?.error) && <p role="alert">{error||workbook?.error||queriedCards?.error}</p>}
      <button className="rv-primary" disabled={!valid||pending}>{action==="rename"?t("保存新名称","Rename deck"):isNew?t("创建卡片","Create card"):t("生成卡片","Generate cards")}</button>
    </fieldset>
  </form>;
}
