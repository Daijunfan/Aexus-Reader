import { Pencil } from "lucide-react";
import { HIGHLIGHT_PALETTE, type AexusDocument, type Flashcard, type ReviewLog } from "../../types/aexus";
import { RichText, type Translate } from "./ReviewContent";
import { questionModes } from "./ReviewQueueState";
import { Stats } from "./ReviewPanels";
import { ReviewDeckHome, type DeckHomeControls } from "./ReviewDeckHome";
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

export function ReviewWorkbench({opt,patch,cards,all,card,studyId,select,flip,back,t,revision,logs,deckControls,onEdit}:{
  opt:ReviewOptions;patch:(values:Partial<ReviewOptions>)=>void; cards:Flashcard[];all:Flashcard[];card?:Flashcard;
  studyId:string|null;select:(id:string)=>void;flip:()=>void;back:boolean;t:Translate;revision:number;logs:ReviewLog[];deckControls:DeckHomeControls;onEdit:(card:Flashcard)=>void;
}){
  if(opt.tab==="statsHeatmap")return <section className="rv-analytics" data-review-page="statsHeatmap"><Stats key={revision} studyId={studyId} t={t} onSelectDeck={name=>patch({deckName:name,tab:"dueStage"})}/></section>;
  if(opt.tab==="deckHome")return <ReviewDeckHome cards={all} logs={logs} studyId={studyId} t={t} {...deckControls}/>;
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
    {card&&<article className="rv-browser-preview" data-review-browser-preview={card.id} data-review-browser-back={back}><header><strong>{card.frontTitle}</strong>
      <div className="rv-browser-detail-actions"><button type="button" data-review-edit-card={card.id} aria-haspopup="dialog" disabled={deckControls.busy} onClick={()=>onEdit(card)}><Pencil size={11.5}/>{t("编辑","Edit")}</button>
        <button type="button" aria-pressed={back} onClick={flip}>{back?t("正面","Show front"):t("背面","Show back")}</button></div></header>
      <RichText text={back?card.backContent:card.frontPrompt}/></article>}
  </section>;
}

function FilterSelectionIndicator({selected}:{selected:boolean}) {
  return <span className="rv-filter-indicator" aria-hidden="true">{selected ?
    <svg width={16} height={16} viewBox="0 0 100 100" focusable="false">
      <circle cx="50" cy="50" r="44" fill="white" stroke="currentColor" strokeWidth={.35 * 100 / 16}/>
      <circle cx="50" cy="50" r="39" fill="var(--rv-selection-check-blue)"/>
      <path d="M20.5 52L25 47.5L40.5 63L75 28.5L79.5 33L40.5 72Z" fill="white"/>
    </svg> : <i/>}</span>;
}

export function ReviewQueueFilters({opt,patch,cards,documents,t,mode,setMode,count,activeFilterCount,clear}:{
  opt:ReviewOptions;patch:(values:Partial<ReviewOptions>)=>void;cards:Flashcard[];documents:AexusDocument[];t:Translate;
  mode:string;setMode:(value:string)=>void;count:number;activeFilterCount:number;clear:()=>void;
}) {
  const decks = [...new Set(cards.map(c=>c.deckName).filter(Boolean))].sort();
  const tags = [...new Set(cards.flatMap(c=>c.tags))].sort();
  const sourceIDs = new Set(cards.map(c=>c.documentID));
  const sources = documents.filter(doc=>sourceIDs.has(doc.id) && !doc.isTrashed)
    .sort((a,b)=>a.title.localeCompare(b.title) || a.id.localeCompare(b.id));
  const canClear = activeFilterCount > 0 || !!opt.search.trim();
  const row = (id:string,label:string,checked:boolean,choose:()=>void,color?:string) => <button key={id} type="button"
    className={color ? "rv-filter-color" : undefined} data-control-id={"review.filter."+id} aria-label={color ? label : undefined} aria-pressed={checked} onClick={choose}>
    <FilterSelectionIndicator selected={checked}/>{color ? <span className="rv-filter-swatch" style={{backgroundColor:color}} aria-hidden="true"/> : <span className="rv-filter-label">{label}</span>}</button>;
  return <><div className="rv-filter-list" aria-label={t("筛选选项","Filter options")}>
    <h4>{t("到期","Due")}</h4>{row("due",t("到期","Due"),opt.dueOnly,()=>patch({dueOnly:!opt.dueOnly}))}
    <h4>{t("评分","Rating")}</h4>{[t("重来","Again"),t("困难","Hard"),t("良好","Good"),t("简单","Easy")].map((label,i)=>
      row("rating."+(i+1),label,opt.rating===i+1,()=>patch({rating:opt.rating===i+1?0:i+1})))}
    <h4>{t("收藏","Favorites")}</h4>{row("starred",t("星标","Starred"),opt.starredOnly,()=>patch({starredOnly:!opt.starredOnly}))}
    <h4>{t("标签","Tags")}</h4>{tags.length?tags.map(tag=>row("tag."+tag,tag.startsWith("#")?tag:"#"+tag,opt.tag===tag,()=>patch({tag:opt.tag===tag?"":tag}))):<p>{t("当前范围没有标签","No tags in this scope")}</p>}
    <h4>{t("文档","Documents")}</h4>{sources.length?sources.map(doc=>row("document."+doc.id,doc.title,opt.documentID===doc.id,()=>patch({documentID:opt.documentID===doc.id?"":doc.id}))):<p>{t("当前范围没有来源文档","No source documents in this scope")}</p>}
    <h4>{t("颜色","Color")}</h4>{HIGHLIGHT_PALETTE.map(color=>row("color."+color.index,t(color.name,"Color "+(color.index+1)),opt.colorIndex===color.index,()=>patch({colorIndex:opt.colorIndex===color.index?-1:color.index}),color.cardHeader))}
    <h4>{t("题型","Question type")}</h4>{(Object.keys(questionModes) as (keyof typeof questionModes)[]).map(key=>row("mode."+key,t(questionModes[key][0],questionModes[key][1]),mode===key,()=>setMode(mode===key?"":key)))}
    {row("mode.qa",t("所有问答题","All question and answer cards"),mode==="qa",()=>setMode(mode==="qa"?"":"qa"))}
    {!!decks.length && <><h4>{t("卡片组","Deck")}</h4>{decks.map(deck=>row("deck."+deck,deck,opt.deckName===deck,()=>patch({deckName:opt.deckName===deck?"":deck})))}</>}
  </div><footer><button type="button" data-control-id="review.filter.clear" disabled={!canClear} onClick={clear}>{t("清除筛选与搜索","Clear filters and search")}</button><span>{t(count+" 张",count+" cards")}</span></footer></>;
}
