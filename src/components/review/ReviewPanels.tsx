import { useMemo, useRef, useState, type CSSProperties, type FormEvent } from "react";
import { BarChart3, Brackets, ChevronRight, Trash2 } from "lucide-react";
import { isTauri } from "@tauri-apps/api/core";
import { confirm as confirmDialog } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { HIGHLIGHT_PALETTE, type Flashcard, type ReviewStats } from "../../types/aexus";
import { splitClozes, useResource, type Translate } from "./ReviewContent";
import { lightBands } from "../../types/cardBands";
import { questionModes as modeNames } from "./ReviewQueueState";
import "./reviewPanelForms.css";
import { ReviewAnalytics, reviewHeatColor } from "./ReviewAnalytics";

export { Panel } from "./ReviewPanelHost";

export function ClozeKeyword({source,apply,t}: {source:string;apply:(value:string)=>void;t:Translate}) {
  const [word,setWord]=useState(""),[error,setError]=useState("");
  function wrap() {
    const needle=word.trim(),parts=splitClozes(source);
    if(!needle||/[{}\r\n]/.test(needle)){setError(t("请输入不含花括号或换行的关键词","Enter a term without braces or line breaks"));return;}
    const group=parts.reduce((max,part)=>Math.max(max,part.group??0),0)+1;
    if(group>999){setError(t("挖空组已满","All cloze groups are in use"));return;}
    const marker="{{c"+group+"::"+needle+"}}";
    const chunks=source.split(/(\{\{[^{}]*\}\}|==[^=\r\n]+==|<span\b[^>]*>[\s\S]*?<\/span\s*>)/gi);
    const i=chunks.findIndex((part,index)=>index%2===0&&part.includes(needle));
    if(i>=0) { chunks[i]=chunks[i].replace(needle,()=>marker); apply(chunks.join("")); }
    else if(!source.includes(needle)) apply(source ? source+" "+marker : marker);
    setWord("");setError("");
  }
  return <><div className="rv-form-row"><input aria-label={t("挖空关键词","Cloze keyword")} placeholder={t("输入要设为挖空的词语","Enter a term to turn into a cloze")}
    value={word} onChange={event=>{setWord(event.target.value);setError("");}}/>
    <button className="rv-cloze-action" type="button" disabled={!word.trim()} onClick={wrap}><Brackets size={12}/>{t("挖空","Make cloze")}</button></div>
    {error && <p role="alert">{error}</p>}</>;
}

export function CardColors({value,change,t}: {value:number;change:(value:number)=>void;t:Translate}) {
  const current=HIGHLIGHT_PALETTE.find(color=>color.index===value);
  const dot=(color:typeof HIGHLIGHT_PALETTE[number]) =>
    <i aria-hidden="true" style={{"--swatch-light":lightBands[color.index],"--swatch-dark":color.base,"--swatch-border":color.cardHeader} as CSSProperties}/>;
  return <section><div className="rv-swatch-title"><strong>{t("卡片颜色","Card color")}</strong>{current &&
    <span>{dot(current)}{t(current.name,"Color "+(current.index+1))}</span>}</div>
    <div className="rv-color-choices" role="group" aria-label={t("卡片颜色","Card color")}>{HIGHLIGHT_PALETTE.map(color =>
      <button key={color.index} type="button" aria-label={t(color.name,"Color "+(color.index+1))} aria-pressed={value===color.index}
        onClick={()=>change(color.index)}>{dot(color)}</button>)}</div></section>;
}

export function Editor({ card, onSave, onCancel, onDelete, t }: {
  card: Flashcard; onSave: (original: Flashcard, draft: Flashcard) => Promise<void>; onCancel?: () => void;
  onDelete?: (original: Flashcard) => Promise<void>; t: Translate;
}) {
  const opened = useRef(card);
  const [original, setOriginal] = useState(card);
  const [title, setTitle] = useState(card.frontTitle), [prompt, setPrompt] = useState(card.frontPrompt);
  const [markup, setMarkup] = useState(card.clozeMarkup), [back, setBack] = useState(card.backContent);
  const [tags, setTags] = useState(card.tags.join(" ")), [pending, setPending] = useState(false);
  const [deck, setDeck] = useState(card.deckName), [mode, setMode] = useState(card.questionMode), [color, setColor] = useState(card.colorIndex);
  const cloze = mode === "cloze", form = useRef<HTMLFormElement>(null);
  const [failure,setFailure] = useState("");
  const fields = ["frontTitle","frontPrompt","clozeMarkup","backContent","tags","deckName","questionMode","colorIndex"] as const;
  const hasExternalChange = fields.some(key => JSON.stringify(card[key]) !== JSON.stringify(original[key]));
  function mergeLatest() {
    if (title === original.frontTitle) setTitle(card.frontTitle);
    if (prompt === original.frontPrompt) setPrompt(card.frontPrompt);
    if (markup === original.clozeMarkup) setMarkup(card.clozeMarkup);
    if (back === original.backContent) setBack(card.backContent);
    if (tags === original.tags.join(" ")) setTags(card.tags.join(" "));
    if (deck === original.deckName) setDeck(card.deckName);
    if (mode === original.questionMode) setMode(card.questionMode);
    if (color === original.colorIndex) setColor(card.colorIndex);
    setOriginal(card);
  }
  async function submit(event: FormEvent) {
    event.preventDefault();
    if (pending || hasExternalChange) return;
    const updated = { ...original, frontTitle:title, backContent:back, deckName:deck.trim()||original.deckName, questionMode:mode, colorIndex:color };
    if (tags !== original.tags.join(" ")) updated.tags=tags.split(/[\s,#，]+/u).filter(Boolean);
    if (prompt !== original.frontPrompt || title !== original.frontTitle || mode !== original.questionMode) updated.frontPrompt=prompt || title;
    if (markup !== original.clozeMarkup || mode !== original.questionMode) {
      const parts=cloze?splitClozes(markup):[];
      updated.clozeMarkup=cloze?markup:"";
      if (parts.some(part=>part.group!==undefined)) updated.frontPrompt=parts.map(part=>part.group===undefined?part.text:"["+(part.hint||"…")+"]").join("");
    }
    setFailure(""); setPending(true);
    try { await onSave(original, updated); }
    catch (error) { setFailure(String(error)); }
    finally { setPending(false); }
  }
  async function remove() {
    if (!onDelete || pending || hasExternalChange) return;
    const target = form.current;
    const message = t("删除这张复习卡片？", "Delete this review card?") + "\n\n" + (original.frontTitle || original.frontPrompt);
    setFailure(""); setPending(true);
    try {
      const confirmed = isTauri() ? await confirmDialog(message, {title:t("删除卡片","Delete card"), kind:"warning", okLabel:t("删除","Delete"), cancelLabel:t("取消","Cancel")}) : window.confirm(message);
      if (confirmed && target?.isConnected) await onDelete(opened.current);
    } catch (error) { setFailure(String(error)); }
    finally { setPending(false); }
  }
  const modeName = (m:Flashcard["questionMode"]) => t(modeNames[m][0],modeNames[m][1]);
  return <form ref={form} className="rv-form-fields" data-card-id={card.id} onSubmit={submit}><fieldset disabled={pending}>
    <div className="rv-form-row rv-deck-mode"><input aria-label={t("复习卡片组","Review deck")} value={deck} onChange={e=>setDeck(e.target.value)}/>
      <select aria-label={t("制卡模板","Question type")} value={mode} onChange={e=>setMode(e.target.value as Flashcard["questionMode"])}>
        {(Object.keys(modeNames) as Flashcard["questionMode"][]).map(m=><option key={m} value={m}>{modeName(m)}</option>)}</select></div>
    <input aria-label={t("标题","Title")} placeholder={t("正面标题（问题）","Front title (question)")} value={title} onChange={e=>setTitle(e.target.value)}/>
    {cloze ? <><ClozeKeyword source={markup || back} apply={setMarkup} t={t}/>
      <textarea className="rv-cloze-text" aria-label={t("问题 / 挖空","Question / cloze")} value={markup} onChange={e=>setMarkup(e.target.value)}/></> :
      <input aria-label={t("正面提问正文","Front question")} value={prompt} onChange={e=>setPrompt(e.target.value)}/>}
    <textarea className="rv-back-text" aria-label={t("答案","Answer")} placeholder={t("背面完整答案与解析…","Full answer and explanation…")} value={back} onChange={e=>setBack(e.target.value)}/>
    <input aria-label={t("标签（以空格分隔）","Tags (space-separated)")} placeholder={t("#标签（以空格分隔）","#Tags (space-separated)")} value={tags} onChange={e=>setTags(e.target.value)}/>
    <CardColors value={color} change={setColor} t={t}/>
    {failure && <p role="alert">{failure}</p>}
    {hasExternalChange && <details open><summary>{t("卡片在其他位置已被修改","Card changed elsewhere")}</summary>
      <p>{[card.frontTitle,card.clozeMarkup||card.frontPrompt,card.backContent].join("\n\n")}</p>
      <button type="button" onClick={mergeLatest}>{t("合并最新版本并保留草稿","Merge latest version and keep draft")}</button></details>}
    <footer className="rv-form-footer">{onDelete && <button className="rv-danger" type="button" disabled={hasExternalChange} onClick={()=>void remove()}><Trash2 size={12}/>{t("删除","Delete")}</button>}
      {onCancel && <button type="button" onClick={onCancel}>{t("取消","Cancel")}</button>}
      <button className="rv-primary" disabled={hasExternalChange}>{t("保存","Save")}</button></footer>
  </fieldset></form>;
}

function Heatmap({ days, compact, t }: { days: ReviewStats["heatmap"]; compact?: boolean; t: Translate }) {
  const visible = compact ? days.slice(-16 * 7) : days;
  const first = visible[0];
  const offset = first ? new Date(first.date + "T00:00:00Z").getUTCDay() : 0;
  return <div className={compact ? "rv-mini-heat" : "rv-heat"} aria-label={compact ? t("最近 16 周复习活动","Review activity over 16 weeks") : t("全年复习活动","Yearly review activity")}>
    {visible.map((day, i) => <i key={day.date} title={day.date + " · " + day.count}
      style={{ gridRow: i === 0 ? offset + 1 : undefined, background: reviewHeatColor(day) } as CSSProperties}/>)}
  </div>;
}

export function Stats({ studyId, t, onExpand, onSelectDeck }: { studyId: string | null; t: Translate; onExpand?: () => void; onSelectDeck?: (name: string) => void }) {
  const data = useResource(useMemo(() => () => api.getReviewStats(studyId), [studyId]));
  if (!data?.data) return <p role={data?.error ? "alert" : "status"}>{data?.error ?? t("正在读取复习日志…","Loading review history…")}</p>;
  const s = data.data;
  if (onExpand) return <div className="rv-quick-stats">
    <header><BarChart3 size={16}/><strong>{t("复习统计与记忆热力图","Review statistics and activity")}</strong>
      <span>{t("保留率 ","Retention ")}{s.totalReviews ? Math.round(100*s.retentionRate) + "%" : "—"}</span></header>
    <dl className="rv-stats">{[[t("待复习","Due"),s.dueCards],[t("今日已刷","Today"),s.reviewedToday],[t("连续天数","Streak"),s.streakDays+"d"],
      [t("平均稳定","Avg. stability"),s.averageStability.toFixed(1)+"d"]].map(([label,value]) =>
      <div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>
    <button type="button" className="rv-streak-strip" onClick={onExpand}><span><strong>{t("连续学习 "+s.streakDays+" 天",s.streakDays+"-day streak")}</strong>
      {t("今日 "+s.reviewedToday+" 次",s.reviewedToday+" today")}<ChevronRight size={12}/></span><Heatmap days={s.heatmap} compact t={t}/></button>
    <button type="button" className="rv-expand-stats" onClick={onExpand}>{t("打开完整 365 天统计与遗忘曲线","Open 365-day statistics and forgetting curve")}<ChevronRight size={12}/></button>
  </div>;
  return <ReviewAnalytics stats={s} t={t} onSelectDeck={onSelectDeck}/>;
}

export function Scratch({ t }: { t: Translate }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const active = useRef<number | null>(null);
  const [text, setText] = useState("");
  const [erase, setErase] = useState(false);
  return <><textarea rows={2} aria-label={t("草稿文字","Scratch notes")} value={text} onChange={e => setText(e.target.value)}/>
    <canvas ref={canvas} width={800} height={420} className="rv-scratch" aria-label={t("草稿画布","Scratch canvas")}
      onPointerDown={e => { const c = e.currentTarget, ctx = c.getContext("2d"); if (!ctx) return; e.preventDefault(); active.current=e.pointerId; c.setPointerCapture(e.pointerId); const b=c.getBoundingClientRect(); ctx.globalCompositeOperation=erase?"destination-out":"source-over"; ctx.strokeStyle="#458ff4"; ctx.lineWidth=erase?22:3; ctx.lineCap="round"; ctx.beginPath(); ctx.moveTo((e.clientX-b.left)*c.width/b.width,(e.clientY-b.top)*c.height/b.height); }}
      onPointerMove={e => { if(active.current !== e.pointerId) return; const c=e.currentTarget,ctx=c.getContext("2d"),b=c.getBoundingClientRect(); if(ctx){ctx.lineTo((e.clientX-b.left)*c.width/b.width,(e.clientY-b.top)*c.height/b.height);ctx.stroke();} }}
      onPointerUp={() => { active.current = null; }} onLostPointerCapture={() => { active.current = null; }} />
    <button onClick={() => setErase(!erase)}>{erase?t("切换到画笔","Use pen"):t("切换到橡皮","Use eraser")}</button>
    <p>{t("草稿随本次面板关闭而清除。","Closing this scratchpad clears its contents.")}</p></>;
}
