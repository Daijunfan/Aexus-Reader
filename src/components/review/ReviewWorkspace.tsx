import { useEffect, useMemo, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { ArrowDownWideNarrow, BarChart3, Check, ChevronDown, ChevronLeft, Filter, FlipHorizontal2, List, MessageSquare, MoreHorizontal, Network, PenLine, Pencil, Star, Undo2, Volume2, Pause, Play, X } from "lucide-react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { finishPresentation } from "../../store/presentationAck";
import type { PresentationRequest } from "../../types/presentation";
import type { Flashcard, ReviewLog } from "../../types/aexus";
import { RichText, splitClozes, cardClozes, useResource, type ClozePart } from "./ReviewContent";
import { ReviewRetentionSelect } from "../common/ReviewRetentionSelect";
import { Editor, Panel, Scratch, Stats } from "./ReviewPanels";
import { ReviewExportConfiguration } from "./ReviewExportConfiguration";
import { ReviewDeckActions, type DeckAction, type ReviewChange } from "./ReviewDeckActions";
import { ReviewSource, type Perspective } from "./ReviewSource";
import { drawerNames, filterReviewCards, initialOptions, latestRatings, sortNames, studyQueue, type Order, type ReviewOptions, type ReviewTab } from "./ReviewQueueState";
import { ReviewWorkbench, ReviewQueueFilters, tabLabel } from "./ReviewWorkbench";
import { useReviewReload, type ReviewRead } from "./useReviewReload";
import { languageKey, rateFor, reviewSpeechLanguages, reviewSpeechRates, speedKey, useReviewSpeech } from "./ReviewSpeech";
import "./review.css";

type Pane = DeckAction | "deck" | "sort" | "filter" | "more" | "settings" | "stats" | "export" | "edit" | "scratch" | "note" | "speech" | null;

type RevealMode = "step" | "all" | "group";
const reviewSurfaces: Partial<Record<PresentationRequest["surface"], NonNullable<Pane>>> = {
  "review-settings": "settings", "review-statistics": "stats", "review-export": "export", "card-editor": "edit",
};


export function ReviewWorkspace({ studySetId }: { studySetId?: string | null }) {
  return <Session key={studySetId ?? ""} studyId={studySetId ?? null}/>;
}

function Session({ studyId }: { studyId: string | null }) {
  const { setRoute, studySets, settings, setSetting, showToast, platform, showOmniSearch, showShortcuts } = useAexusStore();
  const t = useText();
  const [epoch, setEpoch] = useState(0);
  const [all, setAll] = useState<Flashcard[] | null>(null);
  const [loadError, setLoadError] = useState("");
  const [focus, setFocus] = useState("");
  const [done, setDone] = useState<string[]>([]);
  const [undo, setUndo] = useState<{ id: string; logId: string; wasIncorrect:boolean }[]>([]);
  const [queueOpen, setQueueOpen] = useState(false);
  const [contextOpen, setContextOpen] = useState(true);
  const [perspective, setPerspective] = useState<Perspective>("document");
  const [pane, setPane] = useState<Pane>(null);
  const [opt,setOptions]=useState<ReviewOptions>(initialOptions);
  const [logs,setLogs]=useState<ReviewLog[]>([]);
  const [stamp,setStamp]=useState(0);
  const hasSnapshot=useRef(false);
  const [incorrect,setIncorrect]=useState<Set<string>>(()=>new Set());
  const patch=(values:Partial<ReviewOptions>)=>setOptions(previous=>({...previous,...values}));
  const {search,starredOnly:stars,tag,sort}=opt;
  const setSearch=(value:string)=>patch({search:value});
  const setStars=(value:boolean)=>patch({starredOnly:value});
  const setTag=(value:string)=>patch({tag:value});
  const setSort=(value:Order)=>patch({sort:value});
  const [mode,setMode]=useState("");
  const cram=opt.tab==="cramAllStage"||opt.tab==="incorrect";
  const setCram=(value:boolean)=>patch({tab:value?"cramAllStage":"dueStage"});
  const [asOf, setAsOf] = useState(Date.now);
  const [seed, setSeed] = useState(() => Math.random());
  const [reveal, setReveal] = useState<{ id: string; ids: number[]; back: boolean; group?: number } | null>(null);
  const [notes, setNotes] = useState<Record<string,string[]>>({});
  const [note, setNote] = useState("");
  const [working, setWorking] = useState(false);
  const [problem, setProblem] = useState("");
  const [pendingRequest, setPendingRequest] = useState<PresentationRequest | null>(null);
  const activeRequest = useRef<PresentationRequest | null>(null);
  const reviewRoot = useRef<HTMLElement>(null);
  const speechLanguage = settings[languageKey] || "auto";
  const speechRate = rateFor(settings[speedKey]);
  const inFlight = useRef(false);
  const presented = useRef(Date.now());
  const alive = useRef(true);
  const stage = useRef<HTMLDivElement>(null);
  const [editTarget, setEditTarget] = useState<string | null>(null);
  const editCard = editTarget ? all?.find(c => c.id === editTarget) : undefined;
  const words = [t("重来","Again"),t("困难","Hard"),t("良好","Good"),t("简单","Easy")];
  const algo = settings["review.algorithm"] || "fsrs";
  const retention = settings["review.desired-retention"] || "0.9";
  const revealMode = (settings["review.cloze-mode"] || "step") as RevealMode;
  const set = studySets.find(s => s.id === studyId);
  useEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);
  const ratings=useMemo(()=>latestRatings(logs),[logs]);
  const filtered=useMemo(()=>filterReviewCards(all??[],opt,mode,asOf,seed,ratings),[all,opt,mode,asOf,seed,ratings]);
  const ordered=useMemo(()=>studyQueue(filtered,opt.tab,done,incorrect,asOf),[filtered,opt.tab,done,incorrect,asOf]);
  const left = opt.tab==="cardBrowser"?ordered:ordered.filter(c => !done.includes(c.id));
  const card = left.find(c => c.id === focus) ?? left[0];
  const completed = ordered.length - left.length;
  const currentIndex = card ? completed + left.findIndex(c => c.id === card.id) + 1 : completed;
  const tokens = useMemo(() => card ? cardClozes(card) : [],[card]);
  const plainFront = tokens.map(token => token.text).join("").trim();
  const rawAnswer = useMemo(() => splitClozes(card?.backContent ?? "").map(p => p.text).join("").trim(),[card?.backContent]);
  const answer = plainFront && rawAnswer.startsWith(plainFront) ? rawAnswer.slice(plainFront.length).trimStart() : rawAnswer;
  const blanks = tokens.filter((p): p is ClozePart & {group: number} => p.group !== undefined);
  const order = [...blanks].sort((a,b) => a.group - b.group || a.index - b.index);
  const groups = [...new Set(order.map(p => p.group))];
  const revealed = reveal?.id === card?.id ? reveal : null;
  const activeGroup = revealed?.group && groups.includes(revealed.group) ? revealed.group : groups[0];
  const targets = order.filter(p => revealMode !== "group" || p.group === activeGroup);
  const flipped = !!revealed?.back;
  const shown = (p: ClozePart) => p.group === undefined || flipped || (revealMode === "group" && p.group !== activeGroup) || !!revealed?.ids.includes(p.index);
  function toggleBlank(index: number) {
    if (!card || inFlight.current) return;
    const current = flipped ? targets.map(p => p.index) : revealed?.ids ?? [];
    const ids = current.includes(index) ? current.filter(id => id !== index) : [...current,index];
    setReveal({ id:card.id, group:activeGroup, ids, back:targets.every(p => ids.includes(p.index)) });
  }
  function advance() {
    if (!card || inFlight.current) return;
    if (flipped) { setReveal({id:card.id,group:activeGroup,ids:[],back:false}); return; }
    const next = targets.find(p => !shown(p));
    if (revealMode === "step" && next) { toggleBlank(next.index); return; }
    setReveal({ id:card.id, group:activeGroup, ids:targets.map(p=>p.index), back:true });
  }
  const previewId = card?.id;
  const preview = useResource(useMemo(() => previewId ? () => api.previewFlashcardRatings(previewId) : null, [previewId, algo, retention,card?.reps]));
  const allTags = Array.from(new Set((all ?? []).flatMap(c => c.tags))).sort();
  const lock = () => { if (inFlight.current) return false; inFlight.current = true; setWorking(true); setProblem(""); return true; };
  const unlock = () => { inFlight.current = false; if (alive.current) setWorking(false); };
  const showError = (e: unknown) => { if (alive.current) setProblem(String(e)); };

  const speechStage = opt.tab === "dueStage" || opt.tab === "cramAllStage" || opt.tab === "incorrect";
  const speech = useReviewSpeech({
    card, study: studyId, flipped,
    active: speechStage && (!pane || pane === "speech" || pane === "settings") && !showOmniSearch && !showShortcuts,
    visiblePrompt: tokens.map(part => shown(part) ? part.text : part.hint || t("空白","blank")).join(""),
    clozeText: plainFront, hasCloze: blanks.length > 0, t, error: showError,
    reveal: () => { if (card) setReveal({id:card.id, group:activeGroup, ids:targets.map(p=>p.index), back:true}); },
  });
  useEffect(() => { presented.current = Date.now(); }, [card?.id]);
  useEffect(() => { if (stamp) void speech.refresh(); }, [stamp]);
  useEffect(() => { if (pane === "speech" || pane === "settings") void speech.refresh(); }, [pane]);
  async function rate(grade: number) {
    if (!card || !preview?.data || inFlight.current) return;
    if (!flipped) { setReveal({ id:card.id, group:activeGroup, ids:targets.map(p=>p.index), back:true }); return; }
    if (!lock()) return;
    try {
      const result = await api.rateFlashcard(card.id, grade, Math.min(2147483647, Math.max(0,Date.now()-presented.current)));
      if (!alive.current) return;
      setAll(old => old?.map(c => c.id === card.id ? result.updatedCard : c) ?? []);
      setLogs(prev=>[...prev,result.reviewLog]);
      setUndo(prev => [...prev,{ id: card.id, logId: result.reviewLog.id, wasIncorrect:incorrect.has(card.id) }]);
      setIncorrect(old=>{const next=new Set(old);if(grade<=2)next.add(card.id);else if(grade===4)next.delete(card.id);return next;});
      setDone(prev => [...prev,card.id]); setReveal(null);
      const i = left.findIndex(c => c.id === card.id);
      setFocus(left[i + 1]?.id ?? left[0]?.id ?? "");
    } catch (e) { showError(e); } finally { unlock(); }
  }
  async function undoRating() {
    const last = undo.at(-1);
    if (!last || !lock()) return;
    try {
      const restored = await invoke<Flashcard>("undo_flashcard_rating",{ reviewLogId: last.logId });
      if (!alive.current) return;
      setAll(old => old?.map(c => c.id === restored.id ? restored : c) ?? []);
      setLogs(rows=>rows.filter(row=>row.id!==last.logId));
      setIncorrect(old=>{const next=new Set(old);if(last.wasIncorrect)next.add(last.id);else next.delete(last.id);return next;});
      setDone(prev => prev.filter(id => id !== last.id)); setUndo(prev => prev.slice(0,-1));
      setFocus(restored.id); setReveal({ id: restored.id, ids:[], back:true });
      showToast(t("已撤销评分","Rating undone"));
    } catch(e) { showError(e); } finally { unlock(); }
  }
  async function saveFields(original: Flashcard, draft: Flashcard, close: boolean) {
    if (!lock()) return;
    const expected: Record<string, string | string[] | boolean> = {};
    const changes: Record<string, string | string[] | boolean> = {};
    for (const key of ["frontTitle","frontPrompt","clozeMarkup","backContent","tags","isStarred"] as const) {
      if (JSON.stringify(original[key]) !== JSON.stringify(draft[key])) {
        expected[key] = original[key];
        changes[key] = draft[key];
      }
    }
    try {
      if (Object.keys(changes).length) {
        const saved = await invoke<Flashcard>("patch_flashcard_text",{ cardId: original.id, expected, changes });
        if (alive.current) setAll(old => old?.map(c => c.id === saved.id ? saved : c) ?? []);
      }
      if (alive.current && close) setPane(null);
    } catch (e) {
      showError(e);
      // Refresh the merge base without reapplying queued UI commands over the open draft.
      try {
        const fresh=await api.listFlashcards(studyId,false);
        if(alive.current)setAll(previous=>previous?.map(card=>fresh.find(row=>row.id===card.id)??card)??fresh);
      } catch(reason){showError(reason);}
    } finally { unlock(); }
  }
  async function changeSetting(key: string, value: string) {
    if (!lock()) return;
    try { await setSetting(key,value); } catch(e) { showError(e); } finally { unlock(); }
  }
  const resetFilters = () => { patch({starredOnly:false,tag:"",search:"",deckName:"",documentID:"",colorIndex:-1,rating:0,dueOnly:false});setMode(""); };
  const restart = () => { setAll(null); setDone([]); setUndo([]); setFocus(""); setAsOf(Date.now()); setReveal(null); setEpoch(v=>v+1); };
  async function changeSpeechSetting(key: string, value: string) {
    if (!lock()) return;
    try { await setSetting(key,value); await speech.refresh(); }
    catch (e) { showError(e); }
    finally { unlock(); }
  }
  useEffect(() => {
    const receive = ({detail: req}: WindowEventMap["aexus-presentation"]) => {
      const old = activeRequest.current;
      if (old?.id === req.id) return;
      if (old) finishPresentation(old,false,"A newer presentation request replaced this one");
      activeRequest.current = reviewSurfaces[req.surface] ? req : null;
      setPendingRequest(activeRequest.current);
    };
    window.addEventListener("aexus-presentation",receive);
    return () => {
      window.removeEventListener("aexus-presentation",receive);
      if (activeRequest.current) finishPresentation(activeRequest.current,false,"Review session closed");
      activeRequest.current = null;
    };
  }, []);
  useEffect(() => {
    const req = pendingRequest;
    if (!req || req !== activeRequest.current) return;
    const next = reviewSurfaces[req.surface];
    if (!next) return;
    const finish = (error?: string) => {
      activeRequest.current = null;
      setPendingRequest(null);
      if (error) setProblem(error);
      finishPresentation(req,!error,error);
    };
    if ((req.studySetID && req.studySetID !== studyId) || req.folderID ||
      ((req.documentID || req.nodeID) && next !== "edit")) {
      finish(t("请求的来源与当前复习会话不匹配","The requested source does not match this review session")); return;
    }
    const dialog = reviewRoot.current?.querySelector<HTMLElement>('[data-review-surface="'+next+'"]');
    if (!req.isPresented) {
      if (next === "edit" && dialog && (req.nodeID || req.documentID)) {
        const edited = editCard ?? card;
        if (!edited || (req.nodeID && edited.id !== req.nodeID && edited.sourceNodeID !== req.nodeID) ||
          (req.documentID && req.documentID !== edited.documentID)) {
          finish(t("当前编辑器属于另一张卡片","The editor belongs to a different card")); return;
        }
      }
      if (!dialog && pane !== next) { finish(); return; }
      if (inFlight.current || dialog?.querySelector("dialog[open]")) { finish(t("请先完成当前子对话框或保存","Finish the current dialog or save first")); return; }
      setPane(null);
      return;
    }
    if (document.querySelector("dialog[open]") || showOmniSearch || showShortcuts) {
      finish(t("请先关闭当前对话框","Close the active dialog first")); return;
    }
    if (next === "edit" && !all) { if (loadError) finish(loadError); return; }
    const target = next === "edit" ? (req.nodeID || req.documentID
      ? all?.find(c => (!req.nodeID || c.id === req.nodeID || c.sourceNodeID === req.nodeID) && (!req.documentID || c.documentID === req.documentID))
      : card) : null;
    if (next === "edit" && !target) { finish(t("找不到关联卡片","Linked card unavailable")); return; }
    if (pane === next && dialog && (!target || dialog.querySelector("form")?.dataset.cardId === target.id)) {
      if (dialog.getClientRects().length && getComputedStyle(dialog).visibility !== "hidden") finish();
      else finish(t("复习面板未能显示","The review panel is not visible"));
      return;
    }
    if (inFlight.current) { finish(t("当前操作尚未完成","A review operation is still in progress")); return; }
    if (target) setEditTarget(target.id);
    setPane(next);
  }, [pendingRequest,all,studyId,pane,editCard,card,loadError,showOmniSearch,showShortcuts,t]);
  useEffect(() => {
    const listener = (e: KeyboardEvent) => {
      if (!["dueStage","cramAllStage","incorrect"].includes(opt.tab) || working || pane || showOmniSearch || showShortcuts || e.defaultPrevented || e.isComposing || e.keyCode === 229 || e.repeat) return;
      if (e.target instanceof Element && e.target.closest("input,textarea,select,[contenteditable=true],[role=dialog],[role=menu]")) return;
      if (document.querySelector('[aria-modal="true"],[role="menu"]')) return;
      if (e.metaKey || e.ctrlKey) { if (!e.shiftKey && !e.altKey && e.key.toLowerCase() === "z" && undo.length) { e.preventDefault(); void undoRating(); } return; }
      if (e.altKey || e.shiftKey || !card) return;
      if (/^[1-4]$/.test(e.key)) { e.preventDefault(); void rate(Number(e.key)); }
      else if (e.code === "Space" && !(e.target instanceof Element && e.target.closest("button,a"))) { e.preventDefault(); advance(); }
      else if (e.key === "ArrowLeft" || e.key === "ArrowRight") { e.preventDefault(); const next = left[left.indexOf(card) + (e.key === "ArrowLeft" ? -1 : 1)]; if(next) {setFocus(next.id);stage.current?.focus({preventScroll:true});} }
      else if (e.key.toLowerCase() === "e") { setEditTarget(null); setPane("edit"); }
      else if (e.key.toLowerCase() === "f") void saveFields(card,{...card,isStarred:!card.isStarred},false);
    };
    window.addEventListener("keydown",listener); return () => window.removeEventListener("keydown",listener);
  });

  function applyRead({cards,logs:updatedLogs,command,stamp:nextStamp}:ReviewRead){
    const now=Date.now();
    if(command){
      const next={...opt,...command.patch};
      const random=command.patch.sort==="random"?Math.random():seed;
      const resetCram=command.patch.tab==="cramAllStage"||command.patch.tab==="incorrect";
      const previousDone=resetCram?[]:done;
      const matches=filterReviewCards(cards,next,mode,now,random,latestRatings(updatedLogs));
      const choices=studyQueue(matches,next.tab,previousDone,incorrect,now)
        .filter(c=>next.tab==="cardBrowser"||!previousDone.includes(c.id));
      const selected=choices.find(c=>c.id===(command.cardID??focus))??choices[0];
      if(command.cardID && selected?.id!==command.cardID)throw new Error("Requested card is outside the filtered review queue");
      if(command.patch.deckName && !cards.some(c=>c.deckName===command.patch.deckName))throw new Error("Review deck not found in this study");
      if(command.patch.selectedCardIDs?.some(id=>!matches.some(c=>c.id===id)))throw new Error("Selected review cards are outside the current filters");
      next.selectedCardIDs=next.selectedCardIDs.filter(id=>matches.some(c=>c.id===id));
      setOptions(next);setSeed(random);if(resetCram)setDone([]);
      setFocus(selected?.id??"");
      if(command.back!==undefined||command.cardID||!selected) {
        const ids=selected&&command.back?cardClozes(selected).filter(p=>p.group!==undefined).map(p=>p.index):[];
        setReveal(selected?{id:selected.id,ids,back:!!command.back}:null);
      }
      if(command.drawer){setContextOpen(command.drawer!=="closed");if(command.drawer!=="closed")setPerspective(command.drawer);}
      if(command.leftSidebar!==undefined)setQueueOpen(command.leftSidebar);
    }
    hasSnapshot.current=true;setAll(cards);setLogs(updatedLogs);setAsOf(now);setLoadError("");setStamp(nextStamp);
  }
  useReviewReload({root:reviewRoot,study:studyId,blocked:()=>!!(inFlight.current||pane||activeRequest.current||showOmniSearch||showShortcuts||
    document.querySelector("dialog[open]") || reviewRoot.current?.querySelector("input:focus, textarea:focus,[contenteditable=true]:focus")),
    apply:applyRead,error:message=>{if(!hasSnapshot.current)setLoadError(message);else setProblem(message);}},epoch);
  const currentTab=opt.tab==="incorrect"?"cramAllStage":opt.tab;
  const selectedIDs=opt.selectedCardIDs.filter(id=>filtered.some(c=>c.id===id)).sort();
  const actualReview={tab:currentTab,cardID:card?.id??null,deckName:opt.deckName,isBackRevealed:flipped,
    rightDrawer:contextOpen?drawerNames[perspective]:"closed",leftSidebar:queueOpen,dueOnly:opt.dueOnly,rating:opt.rating,
    documentID:opt.documentID,tag,colorIndex:opt.colorIndex,starredOnly:stars,sort:sortNames[sort],search,
    compact:opt.compact,multiSelect:opt.multiSelect,selectedCardIDs:selectedIDs};
  const alternative=opt.tab==="deckHome" || opt.tab==="statsHeatmap" || opt.tab==="cardBrowser";
  async function changeDeck(operation:()=>Promise<ReviewChange>) {
    if(!lock()) return;
    try {
      const result=await operation();
      if(!alive.current) return;
      showToast(t("已更新卡片数 ","Cards updated: ")+result.count);
      setPane(null);
      if(studyId && studyId!==result.studyID) {
        setRoute({kind:"review",studySetId:result.studyID});
      } else {
        setDone([]);setUndo([]);setReveal(null);setFocus(result.cardID??"");setMode("");
        setOptions({...initialOptions,deckName:result.deck,tab:result.cardID?"cramAllStage":"deckHome"});
        setEpoch(v=>v+1);
      }
    } catch(reason){showError(reason);} finally {unlock();}
  }
  const names = {generate:t("添加卡片到复习卡片组","Generate review cards"),newCard:t("新建复习卡片","New review card"),rename:t("重命名复习卡片组","Rename review deck"), deck:t("选择学习集","Choose study set"),sort:t("队列排序","Queue order"),filter:t("筛选卡片","Filter cards"),more:t("复习选项","Review options"),settings:t("复习设置","Review settings"),stats:t("复习统计","Review statistics"),export:t("导出卡片","Export cards"),edit:t("编辑卡片","Edit card"),scratch:t("草稿纸","Scratchpad"),note:t("复习批注","Session comment"),speech:t("朗读设置","Speech settings") };
  const perspectives = { card:t("卡片","Card"),map:t("脑图","Map"),document:t("文档","Document"),dual:t("双栏","Both") };
  const sorts: Record<Order,string> = { due:t("到期时间","Due date"),new:t("最新创建","Newest"),title:t("标题","Title"),page:t("原文位置","Source position"),difficulty:t("难度","Difficulty"),random:t("随机","Shuffle") };
  const title = set?.title ?? (studyId ? card?.deckName : t("全部学习集","All study sets"));
  const noteKey = card?.id ?? "";
  return <main ref={reviewRoot} className="rv-workspace" data-review-deck-id={studyId??""} data-review-read={stamp} data-review-state={JSON.stringify(actualReview)}>
    <header className="rv-chrome"><div className="rv-titlebar" data-tauri-drag-region>{t("复习","Review")} · {currentIndex} / {ordered.length}</div>
      <div className="rv-tools" data-tauri-drag-region><div><button onClick={() => setRoute({kind:"library",section:"review"})}><ChevronLeft/>{t("复习","Review")}</button>
      <button title={t("复习队列","Review queue")} aria-pressed={queueOpen} onClick={() => setQueueOpen(!queueOpen)}><List/></button>
      {undo.length > 0 && <button disabled={working} title={t("撤销评分","Undo rating") + (platform === "macos" ? " (⌘Z)" : " (Ctrl+Z)")} onClick={undoRating}><Undo2/></button>}</div>
      <button className="rv-deck" disabled={working} onClick={() => setPane("deck")}>{title}<ChevronDown size={12}/></button>
      <div className="rv-actions">
        {speech.supported && <span role="group" aria-label={names.speech} style={{display:"inline-flex",alignItems:"center",gap:0,borderRadius:6,boxShadow:"inset 0 0 0 1px var(--divider)"}}>
          <button id="review.speech" disabled={!card || !speechStage} data-review-speech={speech.phase} aria-label={speech.phase==="off"?t("朗读卡片","Read card aloud"):t("停止朗读","Stop reading")} title={speech.phase==="off"?t("朗读卡片","Read card aloud"):t("停止朗读","Stop reading")} aria-pressed={speech.phase!=="off"} onClick={speech.toggle}><Volume2/></button>
          <span aria-hidden="true" style={{height:12,width:1,background:"var(--divider)"}}/>
          <button id="review.speech.settings" aria-label={names.speech} title={names.speech} aria-haspopup="dialog" aria-expanded={pane==="speech"} onClick={()=>setPane("speech")} style={{width:16,minWidth:16,padding:0}}><ChevronDown style={{width:9,height:9}}/></button>
        </span>}
        {(speech.phase==="speaking" || speech.phase==="paused") && <button id="review.speech.pause" title={speech.phase==="paused"?t("继续朗读","Resume reading"):t("暂停朗读","Pause reading")} aria-label={speech.phase==="paused"?t("继续朗读","Resume reading"):t("暂停朗读","Pause reading")} onClick={speech.pause}>{speech.phase==="paused"?<Play/>:<Pause/>}</button>}
        {speech.phase!=="off" && <button id="review.speech.stop" aria-label={t("结束朗读","End reading")} title={t("结束朗读","End reading")} onClick={speech.stop}><X/></button>}
        <button title={names.sort} onClick={() => setPane("sort")}><ArrowDownWideNarrow/></button>
        <button title={names.filter} aria-pressed={stars || !!mode || !!tag || !!opt.deckName || !!opt.documentID || !!opt.rating || opt.colorIndex>=0 || opt.dueOnly} onClick={() => setPane("filter")}><Filter/></button>
        <button data-review-flip title={t("翻转卡片","Flip card")} aria-pressed={flipped} disabled={!card || working} onClick={advance}><FlipHorizontal2/></button>
        <button title={names.scratch} onClick={() => setPane("scratch")}><Pencil/></button>
        <button title={t("来源对照","Source context")} aria-pressed={contextOpen} onClick={() => setContextOpen(!contextOpen)}><Network/></button>
        <button title={names.stats} onClick={() => setPane("stats")}><BarChart3/></button>
        <button title={names.more} onClick={() => setPane("more")}><MoreHorizontal/></button>
      </div></div></header>
    {problem && <div className="rv-error" role="alert">{problem}<button onClick={() => setProblem("")}>×</button></div>}
    <div className="rv-body">{queueOpen && <aside className="rv-queue"><strong>{t("复习队列","Review queue")} · {left.length}</strong><input aria-label={t("搜索卡片","Find cards")} placeholder={t("搜索卡片","Find cards")} value={search} onChange={e => setSearch(e.target.value)}/>
      {left.map((c,i) => <button key={c.id} disabled={working} aria-pressed={c.id===card?.id} onClick={() => setFocus(c.id)}><small>{i+1}</small><span>{c.frontTitle || c.frontPrompt}</span>{c.isStarred && <Star size={12}/>}</button>)}</aside>}
      <div ref={stage} tabIndex={-1} className="rv-stage" data-review-page={alternative?undefined:currentTab}>{alternative&&all?
        <ReviewWorkbench opt={opt} patch={patch} cards={filtered} all={all} card={card} studyId={studyId} select={setFocus} flip={()=>setReveal(card?{id:card.id,ids:[],back:!flipped}:null)} back={flipped} t={t} revision={stamp}/>:
        <><div className="rv-tabs" aria-label={t("来源视图","Source view")}>{(Object.keys(perspectives) as Perspective[]).map(k => <button key={k} aria-pressed={contextOpen && perspective===k} onClick={() => {setPerspective(k);setContextOpen(true);stage.current?.focus({preventScroll:true});}}>{perspectives[k]}</button>)}</div>
      {loadError ? <div className="rv-empty" role="alert"><p>{loadError}</p><button onClick={restart}>{t("重试","Retry")}</button></div> : !all ? <div className="rv-empty" role="status">{t("正在载入卡片…","Loading cards…")}</div> : !card ? <div className="rv-empty"><strong>{done.length ? t("本轮复习完成","Session complete") : t("当前队列没有待复习卡片","No cards due in this queue")}</strong><p>{done.length ? t("本轮已评分 ","Cards reviewed: ") + done.length : ""}</p>
        <div><button onClick={() => { resetFilters(); setCram(true); restart(); }}>{t("练习全部卡片","Practice all cards")}</button>{undo.length > 0 && <button onClick={undoRating} disabled={working}>{t("撤销最后评分","Undo last rating")}</button>}{studyId && !(all.length) && <button disabled={working} onClick={async () => { if (!lock()) return; try { const n=await api.syncStudyFlashcards(studyId); if(alive.current){showToast(t("已同步卡片数 ","Cards synced: ")+n);restart();} } catch(e){showError(e);}finally{unlock();} }}>{t("从学习集生成卡片","Generate from study set")}</button>}</div></div> :
      <><article className="rv-paper" data-card-id={card.id} tabIndex={0} aria-label={t("复习卡片，空格揭示答案","Review card. Press Space to reveal.")} onClick={e => { if (!(e.target as Element).closest("button,input,textarea") && !window.getSelection()?.toString()) advance(); }}>
        <div className="rv-corners"><button title={t("标记重点","Star card")} aria-pressed={card.isStarred} disabled={working} onClick={() => saveFields(card,{...card,isStarred:!card.isStarred},false)}><Star fill={card.isStarred?"currentColor":"none"}/></button><button title={names.edit} disabled={working} onClick={() => {setEditTarget(null);setPane("edit");}}><PenLine/></button></div>
        <h2>{card.frontTitle}</h2>
        {revealMode === "group" && groups.length > 1 && <div className="rv-groups" aria-label={t("选择遮挡组","Choose hidden group")}>
          {groups.map(group => <button key={group} aria-pressed={activeGroup === group} onClick={() => setReveal({id:card.id, group, ids:[], back:false})}>{t("填空 ","Blank ") + group}</button>)}
        </div>}
        <div className="rv-question">{tokens.map((u,i) => u.group === undefined || (revealMode==="group" && u.group !== activeGroup)
          ? <RichText key={i} text={u.text}/>
          : <button key={i} className="rv-cloze" aria-pressed={shown(u)} title={shown(u)?t("再次遮住此空","Hide this blank"):t("揭示此空","Reveal this blank")} onClick={()=>toggleBlank(u.index)}>{shown(u) ? u.text : u.hint || "•••"}</button>)}</div>
        {flipped && answer && <div className="rv-answer"><RichText text={answer}/></div>}
        <div className="rv-card-footer"><div>{card.tags.map(tagName => <button key={tagName} onClick={() => setTag(tag === tagName ? "" : tagName)}>#{tagName}</button>)}</div><button onClick={() => {setNote("");setPane("note");}}><MessageSquare size={13}/>{t("批注","Comment")}</button></div>
        {(notes[card.id] ?? []).map((n,i) => <p key={i} className="rv-comment">{n}</p>)}
      </article><div className="rv-ratings">{words.map((word,i) => { const p=preview?.data?.find(p => p.rating===i+1); return <button key={i} disabled={working || !p} onClick={() => rate(i+1)} aria-label={word + (p ? " " + t(p.formattedInterval,p.compactEnglishInterval) : "")}><kbd>{i+1}</kbd> {word} <span>{p ? t(p.formattedInterval,p.compactEnglishInterval) : "…"}</span></button>; })}</div>
      {preview?.error && <div className="rv-error" role="alert">{preview.error}<button onClick={restart}>{t("重试","Retry")}</button></div>}</>}</>}</div>
      {card && contextOpen && <ReviewSource key={card.id} revision={stamp} card={card} perspective={perspective} close={() => setContextOpen(false)} t={t}/>}
      {!card && contextOpen && all && <aside className="rv-source"><header><strong>{perspectives[perspective]}</strong><button aria-label={t("关闭对照","Close context")} onClick={()=>setContextOpen(false)}>×</button></header><p>{t("选择卡片以查看来源","Select a card to view its source")}</p></aside>}
    </div>
    {pane && <Panel key={pane} surface={pane} title={names[pane]} t={t} close={() => { if (!inFlight.current) setPane(null); }}>
      {problem && <p role="alert">{problem}</p>}
      {pane==="deck" && [null,...studySets.filter(s=>!s.isTrashed)].map(s => <button className="rv-row" key={s?.id??"all"} onClick={() => {setPane(null);setRoute({kind:"review",studySetId:s?.id??null});}}>{s?.title ?? t("全部学习集","All study sets")}{(s?.id??null)===studyId && <Check/>}</button>)}
      {pane==="sort" && (Object.keys(sorts) as Order[]).map(k => <button key={k} className="rv-row" onClick={() => {setSort(k);if(k==="random")setSeed(Math.random());setPane(null);}}>{sorts[k]}{k===sort && <Check/>}</button>)}
      {pane==="filter" && <><ReviewQueueFilters cards={all??[]} documents={useAexusStore.getState().documents} opt={opt} patch={patch} t={t}/><label><input type="checkbox" checked={stars} onChange={e=>setStars(e.target.checked)}/>{t("仅重点卡片","Starred only")}</label>
        <label>{t("题型","Question type")}<select value={mode} onChange={e=>setMode(e.target.value)}><option value="">{t("全部","All")}</option><option value="cloze">{t("挖空","Cloze")}</option><option value="qa">{t("问答","Question and answer")}</option></select></label>
        <label>{t("标签","Tag")}<select value={tag} onChange={e=>setTag(e.target.value)}><option value="">{t("全部","All")}</option>{allTags.map(tag => <option key={tag}>{tag}</option>)}</select></label><button onClick={resetFilters}>{t("清除筛选","Clear filters")}</button></>}
      {pane==="more" && <>{(["deckHome","dueStage","cramAllStage","incorrect","cardBrowser","statsHeatmap"] as ReviewTab[]).map(tab=>
        <button className="rv-row" key={tab} aria-pressed={opt.tab===tab} onClick={()=>{patch({tab});if(tab==="cramAllStage"||tab==="incorrect")setDone([]);setPane(null);}}>{tabLabel(tab,t)}</button>)}{(["generate","newCard","rename","settings","stats","export"] as const).map(k => <button className="rv-row" key={k} disabled={k==="rename"&&!all?.length} onClick={() => setPane(k)}>{names[k]}</button>)}<button className="rv-row" onClick={() => {setCram(!cram);setPane(null);}}>{cram?t("只复习到期卡片","Review due cards only"):t("包括未到期卡片","Include future cards")}</button></>}
      {(pane==="generate"||pane==="newCard"||pane==="rename") && <ReviewDeckActions action={pane} initial={studyId??card?.studySetID??null} initialDeck={opt.deckName} cards={all??[]} pending={working} t={t} run={changeDeck}/>}
      {pane==="settings" && <><label>{t("排程算法","Scheduler")}<select value={algo} disabled={working} onChange={e=>changeSetting("review.algorithm",e.target.value)}><option value="fsrs">FSRS v5</option><option value="sm2">SM-2</option></select></label>
        <label>{t("目标记忆保持率","Desired retention")}<ReviewRetentionSelect value={retention} disabled={working || algo==="sm2"} onChange={value=>void changeSetting("review.desired-retention",value)}/></label>
        <label>{t("挖空揭示","Cloze reveal")}<select disabled={working} value={revealMode} onChange={e=>{setReveal(null);void changeSetting("review.cloze-mode",e.target.value);}}><option value="step">{t("逐个揭示","One blank at a time")}</option><option value="group">{t("单组遮挡","Hide one group")}</option><option value="all">{t("全部揭示","All at once")}</option></select></label>
      </>}
      {(pane==="speech" || pane==="settings") && speech.supported && <>
        <label>{t("朗读语言","Speech language")}<select data-review-speech-language value={speechLanguage} disabled={working} onChange={e=>void changeSpeechSetting(languageKey,e.target.value)}>{reviewSpeechLanguages.map(([code,zh,en])=><option key={code} value={code}>{t(zh,en)}</option>)}</select></label>
        <label>{t("朗读速度","Speech rate")}<select data-review-speech-speed value={speechRate} disabled={working} onChange={e=>void changeSpeechSetting(speedKey,e.target.value)}>{reviewSpeechRates.map(([value,zh,en])=><option key={value} value={value}>{t(zh,en)} · {value}×</option>)}{!reviewSpeechRates.some(([value])=>value===speechRate) && <option value={speechRate}>{speechRate}×</option>}</select></label>
        {pane==="speech" && (speech.phase==="paused"||speech.phase==="speaking") && <button className="rv-row" onClick={speech.pause}>{speech.phase==="paused"?t("继续朗读","Resume reading"):t("暂停朗读","Pause reading")}</button>}
        {pane==="speech" && speech.phase!=="off" && <button className="rv-row" onClick={speech.stop}>{t("停止朗读","Stop reading")}</button>}
      </>}
      {pane==="stats" && <Stats studyId={studyId} t={t}/>}
      {pane==="export" && <ReviewExportConfiguration initial={studyId ?? card?.studySetID ?? null} t={t} busyChanged={value=>{inFlight.current=value;setWorking(value);}}/>}
      {pane==="edit" && (editCard || card ? <Editor key={(editCard ?? card)!.id} card={(editCard ?? card)!} t={t} onSave={(original,draft)=>saveFields(original,draft,true)}/> : <p>{t("没有选中的卡片","No card selected")}</p>)}
      {pane==="scratch" && <Scratch t={t}/>}
      {pane==="note" && card && <form onSubmit={e=>{e.preventDefault();if(note.trim()){setNotes(all=>({...all,[noteKey]:[...(all[noteKey]??[]),note.trim()]}));setPane(null);}}}><label>{t("本轮批注","Session comment")}<textarea value={note} onChange={e=>setNote(e.target.value)} rows={4}/></label><button disabled={!note.trim()} className="rv-primary">{t("添加批注","Add comment")}</button></form>}
    </Panel>}
  </main>;
}
