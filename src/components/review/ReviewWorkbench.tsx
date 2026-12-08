import type { AexusDocument, Flashcard } from "../../types/aexus";
import { RichText, type Translate } from "./ReviewContent";
import { Stats } from "./ReviewPanels";
import type { ReviewOptions, ReviewTab } from "./ReviewQueueState";

export function tabLabel(tab:ReviewTab,t:Translate) {
  switch(tab) {
    case "deckHome":return t("卡片组","Decks");
    case "dueStage":return t("卡片复习","Due queue");
    case "cramAllStage":return t("全卡演练","Practice all");
    case "incorrect":return t("错题演练","Practice mistakes");
    case "cardBrowser":return t("卡片浏览","Card browser");
    case "statsHeatmap":return t("复习统计","Analytics");
  }
}

export function ReviewWorkbench({opt,patch,cards,all,card,studyId,select,flip,back,t,revision}:{
  opt:ReviewOptions;patch:(values:Partial<ReviewOptions>)=>void; cards:Flashcard[];all:Flashcard[];card?:Flashcard;
  studyId:string|null;select:(id:string)=>void;flip:()=>void;back:boolean;t:Translate;revision:number;
}){
  if(opt.tab==="statsHeatmap")return <section className="rv-workbench" data-review-page="statsHeatmap"><h2>{tabLabel(opt.tab,t)}</h2><Stats key={revision} studyId={studyId} t={t}/></section>;
  if(opt.tab==="deckHome"){
    const decks=new Map<string,{count:number;due:number}>();
    for(const c of all){const d=decks.get(c.deckName)??{count:0,due:0};d.count++;if(c.dueAt<=Date.now())d.due++;decks.set(c.deckName,d);}
    return <section className="rv-workbench" data-review-page="deckHome"><h2>{tabLabel(opt.tab,t)}</h2>
      {Array.from(decks).sort(([a],[b])=>a.localeCompare(b)).map(([name,d])=><div className="rv-deck-line" key={name}>
        <strong>{name||t("未命名卡片组","Untitled deck")}</strong><small>{t("到期","Due")} {d.due} / {d.count}</small>
        <button onClick={()=>patch({tab:"dueStage",deckName:name})}>{t("复习","Review")}</button>
        <button onClick={()=>patch({tab:"cardBrowser",deckName:name})}>{t("浏览","Browse")}</button></div>)}
      {!decks.size&&<p>{t("尚无卡片组","No decks yet")}</p>}</section>;
  }
  return <section className={"rv-workbench rv-browser"+(opt.compact?" compact":"")} data-review-page="cardBrowser">
    <header><h2>{tabLabel("cardBrowser",t)}</h2><span>{cards.length}</span></header>
    <div className="rv-browser-controls"><input value={opt.search} aria-label={t("搜索卡片","Search cards")} placeholder={t("搜索卡片","Search cards")} onChange={e=>patch({search:e.target.value})}/>
      <label><input type="checkbox" checked={opt.compact} onChange={e=>patch({compact:e.target.checked})}/>{t("单行","Compact")}</label>
      <label><input type="checkbox" checked={opt.multiSelect} onChange={e=>patch({multiSelect:e.target.checked,selectedCardIDs:[]})}/>{t("多选","Multi-select")}</label></div>
    {opt.multiSelect&&<small>{t("已选","Selected")} {opt.selectedCardIDs.filter(id=>cards.some(c=>c.id===id)).length}</small>}
    <div className="rv-browser-list">{cards.map(c=><div key={c.id} data-review-browser-card={c.id} className="rv-browser-line">
      {opt.multiSelect&&<input type="checkbox" aria-label={t("选中卡片 ","Select card ")+c.frontTitle} checked={opt.selectedCardIDs.includes(c.id)}
        onChange={e=>patch({selectedCardIDs:e.target.checked?[...opt.selectedCardIDs,c.id]:opt.selectedCardIDs.filter(id=>id!==c.id)})}/>}
      <button aria-pressed={c.id===card?.id} onClick={()=>select(c.id)}><strong>{c.frontTitle||c.frontPrompt}</strong>
        {!opt.compact&&<small>{c.deckName} · {c.frontPrompt||c.backContent}</small>}</button></div>)}
      {!cards.length&&<p>{t("没有符合筛选条件的卡片","No cards match these filters")}</p>}</div>
    {card&&<article className="rv-browser-preview" data-review-browser-preview={card.id}><header><strong>{card.frontTitle}</strong>
      <button aria-pressed={back} onClick={flip}>{back?t("正面","Show front"):t("背面","Show back")}</button></header>
      <RichText text={back?card.backContent:card.frontPrompt}/></article>}
  </section>;
}

export function ReviewQueueFilters({opt,patch,cards,documents,t}:{
  opt:ReviewOptions;patch:(values:Partial<ReviewOptions>)=>void;cards:Flashcard[];documents:AexusDocument[];t:Translate;
}){
  const decks=Array.from(new Set(cards.map(c=>c.deckName).filter(Boolean))).sort();
  const sources=new Set(cards.map(c=>c.documentID));
  const colors=Array.from(new Set(cards.map(c=>c.colorIndex))).sort((a,b)=>a-b);
  return <><label>{t("卡片组","Deck")}<select value={opt.deckName} onChange={e=>patch({deckName:e.target.value})}>
    <option value="">{t("全部","All")}</option>{decks.map(d=><option key={d}>{d}</option>)}</select></label>
    <label>{t("来源文档","Source document")}<select value={opt.documentID} onChange={e=>patch({documentID:e.target.value})}>
      <option value="">{t("全部","All")}</option>{documents.filter(d=>sources.has(d.id)).map(d=><option key={d.id} value={d.id}>{d.title}</option>)}</select></label>
    <label>{t("最近评分","Latest rating")}<select value={opt.rating} onChange={e=>patch({rating:Number(e.target.value)})}>
      {[t("全部","All"),t("重来","Again"),t("困难","Hard"),t("良好","Good"),t("简单","Easy")].map((name,i)=><option key={i} value={i}>{name}</option>)}</select></label>
    <label>{t("颜色","Color")}<select value={opt.colorIndex} onChange={e=>patch({colorIndex:Number(e.target.value)})}>
      <option value={-1}>{t("全部","All")}</option>{colors.map(index=><option key={index} value={index}>{index+1}</option>)}</select></label>
    <label><input type="checkbox" checked={opt.dueOnly} onChange={e=>patch({dueOnly:e.target.checked})}/>{t("仅限到期","Due only")}</label></>;
}
