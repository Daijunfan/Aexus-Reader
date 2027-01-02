import { useEffect, useMemo, useState, type FormEvent } from "react";
import { invoke } from "@tauri-apps/api/core";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { Flashcard } from "../../types/aexus";
import { entries } from "../mindmap/workbookEditing";
import { AxSegmented, AxSelect } from "../common/AxSelect";
import { UNTITLED_DECK_SENTINEL, deckDisplayLabel, deckNameFromFilter, questionModes as modeNames } from "./ReviewQueueState";
import { splitClozes, useResource, type Translate } from "./ReviewContent";
import { CardColors, ClozeKeyword } from "./ReviewPanels";

export type DeckAction = "generate" | "newCard" | "rename";
export interface ReviewChange {studyID:string;deck:string;count:number;cardID?:string;mode?:Flashcard["questionMode"];onlyMarked?:boolean}
interface Props {
  action:DeckAction; initial:string|null; initialDeck:string; cards:Flashcard[]; pending:boolean; t:Translate;
  onCancel?: () => void;
  onDirtyChange?: (dirty: boolean) => void;
  run:(operation:()=>Promise<ReviewChange>)=>Promise<void>;
}

export function ReviewDeckActions({action,initial,initialDeck,cards,pending,t,run,onCancel,onDirtyChange}:Props) {
  const librarySets=useAexusStore(s=>s.studySets);
  const sets=useMemo(()=>librarySets.filter(s=>!s.isTrashed),[librarySets]);
  const [scope,setScope]=useState(initial??sets[0]?.id??"");
  const queriedCards=useResource(useMemo(()=>action==="rename"&&scope&&scope!==initial?()=>api.listFlashcards(scope,false):null,[action,initial,scope]));
  const available=useMemo(()=>{
    if(action!=="rename") return [];
    const scoped=scope===initial?cards.filter(c=>c.studySetID===scope):queriedCards?.data??[];
    return [...new Set(scoped.map(c=>c.deckName))].sort((a,b)=>a.localeCompare(b));
  },[action,scope,initial,cards,queriedCards]);
  const isUntitledTarget = initialDeck === UNTITLED_DECK_SENTINEL;
  const normalizedInitialDeck = deckNameFromFilter(initialDeck);
  const [oldDeck,setOldDeck]=useState<string|null>(null);
  const selectedDeck=(oldDeck!==null&&available.includes(oldDeck))?oldDeck:(available.includes(normalizedInitialDeck)?normalizedInitialDeck:available[0]??"");
  const [deck,setDeck]=useState(()=>action==="rename"?"":isUntitledTarget?"":normalizedInitialDeck||sets.find(s=>s.id===scope)?.title||"");
  const [mode,setMode]=useState<Flashcard["questionMode"]>(action==="generate"?"titleToContent":"cloze");
  const [branch,setBranch]=useState(""),[marked,setMarked]=useState(false),[split,setSplit]=useState(false);
  const [title,setTitle]=useState(""),[prompt,setPrompt]=useState(""),[back,setBack]=useState("");
  const [markup,setMarkup]=useState(""),[tags,setTags]=useState(""),[color,setColor]=useState(7);
  const workbook=useResource(useMemo(()=>action==="generate"&&scope?()=>api.getStudyWorkbook(scope):null,[scope,action]));
  const branches=useMemo(()=>workbook?.data?.workbook.sheets.flatMap(sheet=>
    entries(sheet).map(row=>row.topic).filter(topic=>topic.title.trim()))??[],[workbook]);
  function chooseScope(id:string) {
    setScope(id);setBranch("");
    setOldDeck(null);
    setDeck(action==="rename"?"":(id===initial&&isUntitledTarget)?"":sets.find(s=>s.id===id)?.title??"");
  }
  const isGenerate=action==="generate",isNew=action==="newCard";
  const isDirty = isNew ? Boolean(title.trim() || prompt.trim() || back.trim() || markup.trim() || tags.trim())
    : action==="rename" ? Boolean(deck.trim() && deck.trim() !== selectedDeck)
    : false;
  function changeMode(nextMode: Flashcard["questionMode"]) {
    if (nextMode === mode) return;
    if (isNew) {
      if (nextMode === "cloze" && !markup.trim()) {
        const seed = prompt.trim() || back.trim() || title.trim();
        if (seed) setMarkup(seed);
      } else if (mode === "cloze" && nextMode !== "cloze") {
        const parts = splitClozes(markup);
        const plain = parts.map(p => p.text).join("").trim();
        if (!prompt.trim() && plain) setPrompt(plain);
      }
    }
    setMode(nextMode);
  }
  useEffect(() => {
    onDirtyChange?.(isDirty);
    return () => { onDirtyChange?.(false); };
  }, [isDirty, onDirtyChange]);
  const createsDefault=isNew&&!sets.length;
  const allowUntitledGenerate = isGenerate && isUntitledTarget && scope === initial;
  const valid=(scope||createsDefault) && (isNew?Boolean(title.trim()||back.trim()||(mode==="cloze"?markup.trim():prompt.trim())):
    isGenerate?Boolean((deck.trim() || allowUntitledGenerate) && workbook?.data):Boolean(available.includes(selectedDeck)&&deck.trim()&&selectedDeck!==deck.trim()));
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
        return {studyID:scope,deck:chosen,count,mode,onlyMarked:marked};
      }
      const parts=mode==="cloze"?splitClozes(markup):[],cloze=parts.some(p=>p.group!==undefined);
      const plain=parts.map(p=>p.text).join(""),resolvedTitle=title.trim()||Array.from(plain||prompt.trim()||back.trim()).slice(0,32).join("");
      const front=cloze?parts.map(p=>p.group===undefined?p.text:"["+(p.hint||"…")+"]").join(""):prompt.trim()||plain||resolvedTitle;
      const card=await invoke<Flashcard>("create_manual_review_card",{studySetId:scope||null,deckName:chosen,questionMode:mode,
        frontTitle:resolvedTitle,frontPrompt:front,backContent:back.trim()?back:plain,clozeMarkup:cloze?markup:"",colorIndex:color});
      const parsedTags=tags.split(/[\s,#，]+/u).filter(Boolean);
      if(parsedTags.length) {
        await api.patchFlashcardText(card.id,{tags:card.tags},{tags:parsedTags});
      }
      if(!scope) await useAexusStore.getState().refreshLibrary().catch(e=>useAexusStore.getState().showToast(String(e)));
      return {studyID:card.studySetID,deck:card.deckName,count:1,cardID:card.id};
    });
  }
  const scopeOptions = sets.length
    ? sets.map(s => ({ value: s.id, label: s.title }))
    : [{ value: "", label: t("默认学习集","Default study set") }];
  const scopeSelect = <div className="rv-field-group"><span>{t("来源学习集","Study set")}</span>
    <AxSelect aria-label={t("来源学习集","Study set")} value={scope} options={scopeOptions} onChange={chooseScope}/></div>;
  const sourceError = workbook?.error || queriedCards?.error;
  const showScopeRow = !isGenerate && (sets.length > 1 || (action === "rename" && (available.length > 0 || scope !== initial)));
  return <form className="rv-form-fields" onSubmit={submit} data-review-deck-action={action}>
    <div className="rv-form-scroll"><fieldset disabled={pending}>
      {isGenerate ? scopeSelect : showScopeRow && <div className="rv-scope-row">
        {sets.length > 1 && scopeSelect}
        {action === "rename" && (available.length > 0 ? <div className="rv-field-group"><span>{t("复习卡片组","Review deck")}</span>
          <AxSelect aria-label={t("复习卡片组","Review deck")} value={selectedDeck}
            options={available.map(name => ({ value: name, label: deckDisplayLabel(name, t) }))}
            onChange={val => { setOldDeck(val); setDeck(""); }}/></div>
          : <p>{scope !== initial && !queriedCards ? t("正在读取卡片组…","Loading decks…") : t("此学习集暂无可重命名的复习卡片组。","This study set has no review decks to rename.")}</p>)}
      </div>}
      <label><span>{action==="rename"?t("新卡片组名称","New deck name"):isGenerate?t("目标复习卡片组名称","Destination deck"):t("卡片组","Deck")}</span>
        <input aria-label={action==="rename"?t("新名称","New name"):t("目标复习卡片组名称","Destination deck")}
          placeholder={action==="rename"?t("请输入新的复习卡片组名称","Enter the new deck name"):allowUntitledGenerate?t("留空则添加到未命名卡片组","Leave blank for Untitled deck"):t("所属复习卡片组名称","Deck name")}
          value={deck} autoComplete="off" onChange={e=>setDeck(e.target.value)}/></label>
      {isGenerate && <><div className="rv-field-group"><span>{t("限定脑图分支（可选）","Limit to branch (optional)")}</span>
        <AxSelect aria-label={t("限定脑图分支（可选）","Limit to branch (optional)")} value={branch}
          options={[{ value: "", label: t("整套学习集全部节点与摘录","All study nodes and excerpts") }, ...branches.map(n => ({ value: n.id, label: n.title }))]}
          onChange={setBranch}/></div>
        <div className="rv-field-group rv-field-mode"><span>{t("普通卡片制卡模板","Card template")}</span>
          <AxSegmented aria-label={t("普通卡片制卡模板","Card template")} value={mode}
            options={(Object.keys(modeNames) as Flashcard["questionMode"][]).map(m => ({ value: m, label: t(modeNames[m][0], modeNames[m][1]) }))}
            onChange={changeMode}/>
          {mode === "cloze" && <p className="rv-cloze-hint">{t(
            "仅导入含挖空语法或重点标记的卡片，普通摘录请选择“正反面”",
            "Cloze template only imports cards with cloze syntax or highlight marks; use Front/Back for regular excerpts",
          )}</p>}</div>
        <div className="rv-checks"><label><input type="checkbox" checked={marked} onChange={e=>setMarked(e.target.checked)}/>{t("只导入含挖空或重点标记的卡片","Only clozes or marked sources")}</label>
          <label><input type="checkbox" checked={split} onChange={e=>setSplit(e.target.checked)}/>{t("多组挖空自动拆分为独立子卡片","Split cloze groups into separate cards")}</label></div></>}
      {isNew && <><div className="rv-field-group rv-field-mode"><span>{t("题型","Type")}</span>
        <AxSegmented aria-label={t("制卡模板","Question type")} value={mode}
          options={(Object.keys(modeNames) as Flashcard["questionMode"][]).map(m => ({ value: m, label: t(modeNames[m][0], modeNames[m][1]) }))}
          onChange={changeMode}/></div>
        <label><span>{t("正面标题","Front title")}</span><input aria-label={t("卡片正面标题","Front title")} placeholder={t("卡片正面（问题或概念标题）","Front title (question or concept)")} value={title} onChange={e=>setTitle(e.target.value)}/></label>
        {mode==="cloze" ? <><ClozeKeyword source={markup||back} apply={setMarkup} t={t}/>
          <label><span>{t("问题 / 挖空","Question / cloze")}</span><textarea className="rv-cloze-text" aria-label={t("挖空正文","Cloze text")} placeholder={t("挖空语法：{{c1::答案}} 或 {{c1::答案::提示}}","Cloze syntax: {{c1::answer}} or {{c1::answer::hint}}")} value={markup} onChange={e=>setMarkup(e.target.value)}/></label></> :
          <label><span>{t("正面提问","Front question")}</span><textarea className="rv-front-text" aria-label={t("正面问题","Front question")} placeholder={t("正面提问正文（可选，留空使用标题）","Question (optional if the title is filled)")} value={prompt} onChange={e=>setPrompt(e.target.value)}/></label>}
        <label><span>{t("背面答案","Answer")}</span><textarea className="rv-back-text" aria-label={t("背面答案","Back answer")} placeholder={t("输入背面完整答案、公式推导或批注…","Enter the full answer, derivation or notes…")} value={back} onChange={e=>setBack(e.target.value)}/></label>
        <label><span>{t("标签","Tags")}</span><input aria-label={t("标签（以空格分隔）","Tags (space-separated)")} placeholder={t("#标签（以空格分隔）","#Tags (space-separated)")} value={tags} onChange={e=>setTags(e.target.value)}/></label>
        <CardColors value={color} change={setColor} t={t}/></>}
      {sourceError && <p role="alert">{sourceError}</p>}
    </fieldset></div>
    <footer className="rv-form-footer">{onCancel && <button type="button" disabled={pending} onClick={onCancel}>{t("取消","Cancel")}</button>}
      <button className="rv-primary" disabled={!valid||pending}>{action==="rename"?t("确定","Rename"):isNew?t("创建卡片","Create card"):t("添加到复习卡片组","Add to review deck")}</button></footer>
  </form>;
}
