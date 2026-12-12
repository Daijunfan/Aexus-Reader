import { useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties } from "react";
import { convertFileSrc, invoke } from "@tauri-apps/api/core";
import { Check, Network, X } from "lucide-react";
import { StudyCardGlyph } from "../study/StudyCardGlyph";
import { LibraryGlyph } from "../library/LibraryGlyph";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { MiddleEllipsis } from "../common/MiddleEllipsis";
import { ReviewPaper } from "./ReviewPaper";
import { ReviewQueue } from "./ReviewQueue";
import { ReviewClozeFlow } from "./ReviewClozeFlow";
import { ReviewToolbarGlyph } from "./ReviewToolbarGlyph";
import { api, flashcardChanges, flashcardEditSnapshot } from "../../api/tauri";
import { showNativeContextMenu } from "../../api/nativeContextMenu";
import { useAexusFields, useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { finishPresentation } from "../../store/presentationAck";
import type { PresentationRequest } from "../../types/presentation";
import { HIGHLIGHT_PALETTE, type Flashcard, type ReviewLog } from "../../types/aexus";
import { isDarkTheme } from "../../types/themePresets";
import { RichText, splitClozes, cardClozes, useResource, type ClozePart } from "./ReviewContent";
import { ReviewRetentionSelect } from "../common/ReviewRetentionSelect";
import { answerText, clozeHeading, frontPrompt, suppressFrontOnBack } from "./ReviewPrompt";
import { averageRecall, Editor, Panel, Scratch, Stats } from "./ReviewPanels";
import type { ScratchSession } from "./ReviewScratch";
import type { ReviewPanelAnchor } from "./ReviewPanelHost";
import { saveStudyAs } from "../../api/studyExport";
import { menuExportFormat, ReviewExportConfiguration, type ReviewExportFormat } from "./ReviewExportConfiguration";
import { ReviewDeckActions, type DeckAction, type ReviewChange } from "./ReviewDeckActions";
import { hasInputFocus } from "../../store/desktopCommands";
import { ReviewSource, type Perspective } from "./ReviewSource";
import { openReviewMapNode, openReviewSource, reviewSourcePage } from "./reviewSourceNavigation";
import { createReviewResources, type ReviewBranch } from "./reviewSourceContext";
import { drawerNames, reviewDeckTotals, filterReviewCards, initialOptions, latestRatings, sortNames, studyQueue, type Order, type QueuedReview, type ReviewOptions, type ReviewTab } from "./ReviewQueueState";
import { ReviewWorkbench, ReviewQueueFilters, tabLabel } from "./ReviewWorkbench";
import { useReviewReload, type ReviewRead } from "./useReviewReload";
import { languageKey, rateFor, reviewSpeechLanguages, reviewSpeechRates, speedKey, useReviewSpeech } from "./ReviewSpeech";
import type { DeckHomeAction, DeckTarget } from "./ReviewDeckHome";
import "./review.css";

type Pane = DeckAction | "deck" | "sort" | "filter" | "settings" | "stats" | "export" | "edit" | "speech" | null;

type RevealMode = "step" | "all" | "group";

function clozeColors(index: number, dark: boolean): CSSProperties & Record<`--rv-cloze-${string}`, string> {
  const count = HIGHLIGHT_PALETTE.length;
  const swatch = Number.isSafeInteger(index) ? HIGHLIGHT_PALETTE[((index % count) + count) % count] : undefined;
  const neutral = !swatch || swatch.index === 12 || swatch.index === 13;
  const tint = (color: string, percent: number) => `color-mix(in srgb, ${color} ${percent}%, transparent)`;
  const stroke = neutral ? "var(--accent)" : dark ? swatch.base : swatch.cardHeader;
  return {
    "--rv-cloze-stroke": stroke,
    "--rv-cloze-mask": neutral ? "var(--selection-fill)" : dark ? tint(swatch.cardHeader, 24) : tint(swatch.base, 32),
    "--rv-cloze-revealed": neutral ? "var(--selection-fill)" : dark ? tint(swatch.headerBandDark, 65) : tint(swatch.headerBandLight, 72),
    "--rv-cloze-underline": tint(stroke, dark ? 88 : 82),
  };
}

const panelAnchors:Partial<Record<NonNullable<Pane>,string>>={
  deck:".rv-deck",newCard:".rv-chrome",generate:".rv-chrome",
  settings:'[data-review-anchor="settings"]',
  filter:'[data-review-anchor="filter"]',stats:'[data-review-anchor="stats"]',
  sort:".rv-sort",speech:"#review\\.speech\\.settings",
};
const reviewSurfaces: Partial<Record<PresentationRequest["surface"], NonNullable<Pane>>> = {
  "review-settings": "settings", "review-statistics": "stats", "review-export": "export", "card-editor": "edit",
};


export function ReviewWorkspace({ studySetId, initialTab, initialDeckName }: {
  studySetId?: string | null; initialTab?: ReviewTab; initialDeckName?: string;
}) {
  return <Session key={studySetId ?? ""} studyId={studySetId ?? null} initialTab={initialTab} initialDeckName={initialDeckName}/>;
}

function Session({ studyId, initialTab, initialDeckName }: { studyId: string | null; initialTab?: ReviewTab; initialDeckName?: string }) {
  const { documents, setRoute, studySets, setSetting, showToast, platform, showOmniSearch, showShortcuts } = useAexusFields("documents", "setRoute", "studySets", "setSetting", "showToast", "platform", "showOmniSearch", "showShortcuts");
  const t = useText();
  const dark = useAexusStore(s => isDarkTheme(s.theme));
  const dbPath = useAexusStore(s => s.dbPath);
  const scratch = useMemo<ScratchSession>(() => new Map(), [dbPath]);
  const [epoch, setEpoch] = useState(0);
  const [exportDefault,setExportDefault]=useState<ReviewExportFormat>("md");
  const [all, setAll] = useState<Flashcard[] | null>(null);
  const [loadError, setLoadError] = useState("");
  const [focus, setFocus] = useState("");
  const [cramDone, setCramDone] = useState<string[]>([]);
  const [reviewed, setReviewed] = useState(0);
  const [undo, setUndo] = useState<{ id: string; logId: string; wasIncorrect:boolean }[]>([]);
  const [queueOpen, setQueueOpen] = useState(false);
  const [contextOpen, setContextOpen] = useState(false);
  const [perspective, setPerspective] = useState<Perspective>("card");
  const [scratchOpen, setScratchOpen] = useState(false);
  const [revealedImage, setRevealedImage] = useState<string|null>(null);

  const [branch,setBranch]=useState<ReviewBranch|null>(null);
  const [pane, setPane] = useState<Pane>(null);
  const [opt,setOptions]=useState<ReviewOptions>(()=>({...initialOptions,tab:initialTab??initialOptions.tab,deckName:initialDeckName??""}));
  const [logs,setLogs]=useState<ReviewLog[]>([]);
  const [stamp,setStamp]=useState(0), [editRevision,bumpEditRevision]=useState(0);
  const resourceRevision=stamp+editRevision;
  const hasSnapshot=useRef(false);
  const [incorrect,setIncorrect]=useState<Set<string>>(()=>new Set());
  const patch=(values:Partial<ReviewOptions>)=>setOptions(previous=>({...previous,...values}));
  const {search,starredOnly:stars,tag,sort}=opt;
  const setSort=(value:Order)=>patch({sort:value});
  const [mode,setMode]=useState("");
  const activeFilterCount=[opt.dueOnly,opt.rating!==0,stars,!!tag,!!opt.documentID,opt.colorIndex>=0,!!mode].filter(Boolean).length;
  const scopedStats=Boolean(opt.deckName || branch || activeFilterCount || search.trim());
  const cram=opt.tab==="cramAllStage"||opt.tab==="incorrect";
  const setCram=(value:boolean)=>patch({tab:value?"cramAllStage":"dueStage"});
  const [asOf, setAsOf] = useState(Date.now);
  const [seed, setSeed] = useState(() => Math.random());
  const [reveal, setReveal] = useState<{ id: string; ids: number[]; back: boolean; group?: number; flip?:boolean } | null>(null);
  const [notes, setNotes] = useState<Record<string,string[]>>({});
  const [addingNote, setAddingNote] = useState(false);
  const [working, setWorking] = useState(false);
  const [problem, setProblem] = useState("");
  const [pendingRequest, setPendingRequest] = useState<PresentationRequest | null>(null);
  const activeRequest = useRef<PresentationRequest | null>(null);
  const reviewRoot = useRef<HTMLElement>(null);
  const speechLanguage = useAexusStore(s => s.settings[languageKey] || "auto");
  const speechRate = rateFor(useAexusStore(s => s.settings[speedKey]));
  const inFlight = useRef(false);
  const writeRevision = useRef(0);
  const presented = useRef(Date.now());
  const alive = useRef(true);
  const stage = useRef<HTMLDivElement>(null);
  const [editTarget, setEditTarget] = useState<string | null>(null);
  const editCard = pane==="edit" ? all?.find(c => c.id === editTarget) : undefined;
  function openEditor(target:Flashcard) {
    if (inFlight.current || pane==="edit") return;
    setFocus(target.id);
    setEditTarget(target.id);
    setPane("edit");
  }
  const words = [t("重来","Again"),t("困难","Hard"),t("良好","Good"),t("简单","Easy")];
  const algo = useAexusStore(s => s.settings["review.algorithm"] || "fsrs");
  const retention = useAexusStore(s => s.settings["review.desired-retention"] || "0.9");
  const revealMode = useAexusStore(s => s.settings["review.cloze-mode"] || "step") as RevealMode;
  const set = studySets.find(s => s.id === studyId && !s.isTrashed);
  useLayoutEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);
  const ratings=useMemo(()=>opt.rating ? latestRatings(logs) : new Map<string,ReviewLog>(),[logs,!!opt.rating]);
  const documentTitles=useMemo(()=>new Map(documents.map(document=>[document.id,document.title])),[documents]);
  const scoped=useMemo(()=>branch?all?.filter(branch.includes)??[]:all??[],[all,branch]);
  const filtered=useMemo(()=>filterReviewCards(scoped,opt,mode,asOf,seed,ratings,documentTitles),
    [scoped,opt.deckName,opt.documentID,opt.dueOnly,opt.colorIndex,opt.starredOnly,opt.tag,opt.rating,opt.search,opt.sort,mode,asOf,seed,ratings,documentTitles]);
  const doneIDs=useMemo(()=>new Set(cramDone),[cramDone]);
  const left=useMemo(()=>studyQueue(filtered,opt.tab,doneIDs,incorrect,asOf),[filtered,opt.tab,doneIDs,incorrect,asOf]);
  const selectedIndex = useMemo(()=>focus ? Math.max(0,left.findIndex(c=>c.id===focus)) : 0,[focus,left]);
  const card = left[selectedIndex];
  // Refresh once at the next local deadline, even when the last card was rated Again.
  // Preserve the frontmost card while newly due cards enter the selected sort order.
  const deadline=useMemo(()=>{
    if(opt.tab!=="dueStage" && !opt.dueOnly)return Infinity;
    let next=Infinity;
    for(const row of scoped)if(row.dueAt>asOf && row.dueAt<next)next=row.dueAt;
    return next;
  },[scoped,opt.tab,opt.dueOnly,asOf]);
  useEffect(()=>{
    if(!Number.isFinite(deadline))return;
    let timer:number;
    const wake=()=>{
      window.clearTimeout(timer);
      const now=Date.now();
      if(now<deadline){timer=window.setTimeout(wake,Math.min(2147483647,deadline-now));return;}
      if(card)setFocus(card.id);
      setAsOf(now);
    };
    wake();
    window.addEventListener("focus",wake);
    document.addEventListener("visibilitychange",wake);
    return ()=>{
      window.clearTimeout(timer);
      window.removeEventListener("focus",wake);
      document.removeEventListener("visibilitychange",wake);
    };
  },[deadline,card?.id]);
  // A conflict may move the edited card outside the active filter. Keep its
  // form mounted as a sheet instead of anchoring it to a different card.
  const editedCardID=editCard?.id===card?.id ? editCard?.id : undefined;
  const panelAnchor=useMemo<ReviewPanelAnchor|undefined>(()=>{
    if(pane==="edit"&&editedCardID)return {edge:opt.tab==="cardBrowser"?"leading":"bottom",resolve:()=>{
      return Array.from(reviewRoot.current?.querySelectorAll<HTMLElement>("[data-review-edit-card]")??[])
        .find(button=>button.dataset.reviewEditCard===editedCardID)??null;
    }};
    const selector=pane?panelAnchors[pane]:undefined;
    if(!selector)return undefined;
    const resolve=()=>reviewRoot.current?.querySelector<HTMLElement>(selector)??null;
    return pane==="filter"?{resolve}:{resolve,edge:"bottom"};
  },[pane,editedCardID,opt.tab]);
  const currentIndex = card ? reviewed + selectedIndex + 1 : reviewed;
  const completed = !card && !!all && (reviewed > 0 || filtered.length > 0);
  const completedCount = Math.max(reviewed, filtered.length);
  const missed = !card ? filtered.filter(c=>incorrect.has(c.id)).length : 0;
  const emptyFilter = !filtered.length && !!(activeFilterCount || search.trim()) && scoped.some(c=>!opt.deckName || c.deckName===opt.deckName);
  const recall = useMemo(()=>completed && reviewed ? averageRecall(opt.deckName ? scoped.filter(c=>c.deckName===opt.deckName) : scoped,asOf) : 0,
    [completed,reviewed,scoped,opt.deckName,asOf]);
  const tokens = useMemo(() => card ? cardClozes(card) : [],[card]);
  const plainFront = tokens.map(token => token.text).join("").trim();
  const rawAnswer = useMemo(() => splitClozes(card?.backContent ?? "").map(p => p.text).join("").trim(),[card?.backContent]);
  const blanks = tokens.filter((p): p is ClozePart & {group: number} => p.group !== undefined);
  const order = [...blanks].sort((a,b) => a.group - b.group || a.index - b.index);
  const groups = [...new Set(order.map(p => p.group))];
  const revealed = reveal?.id === card?.id ? reveal : null;
  const activeGroup = revealed?.group && groups.includes(revealed.group) ? revealed.group : groups[0];
  const targets = order.filter(p => revealMode !== "group" || p.group === activeGroup);
  const flipped = !!revealed?.back;
  const hasCloze = blanks.length > 0;
  const prompt = card ? frontPrompt(card) : "";
  const heading = card && hasCloze ? clozeHeading(card, tokens, flipped) : "";
  const hideFront = suppressFrontOnBack(prompt, rawAnswer, hasCloze, flipped);
  const sourceDocument = documents.find(document => document.id === card?.documentID);
  const shown = (p: ClozePart) => p.group === undefined || flipped || (revealMode === "group" && p.group !== activeGroup) || !!revealed?.ids.includes(p.index);
  function toggleBlank(index: number) {
    if (!card || inFlight.current) return;
    if (flipped) setAddingNote(false);
    const current = flipped ? targets.map(p => p.index) : revealed?.ids ?? [];
    const group = targets.find(p => p.index === index)?.group;
    const siblings = targets.filter(p => p.group === group).map(p => p.index);
    const ids = current.includes(index) ? current.filter(id => !siblings.includes(id)) : [...new Set([...current,...siblings])];
    setReveal({ id:card.id, group:activeGroup, ids, back:targets.every(p => ids.includes(p.index)) });
  }
  const hiddenBlanks = targets.filter(p => !shown(p));
  const nextBlank = hiddenBlanks[0];
  const remainingGroups = new Set(hiddenBlanks.map(p => p.group)).size;
  const progressive = !flipped && revealMode === "step" && remainingGroups > 1;
  const revealLabel = progressive
    ? t("揭示下一处 ("+(groups.length-remainingGroups+1)+"/"+groups.length+")","Reveal next ("+(groups.length-remainingGroups+1)+"/"+groups.length+")")
    : t("显示答案","Show answer");
  const revealHelp = progressive ? t("逐项揭示下一处挖空 (Space)","Reveal the next blank (Space)") : t("翻转卡片查看答案 (Space)","Flip to show the answer (Space)");
  function flipCard() {
    if (!card || inFlight.current) return;
    speech.stop();
    if (flipped) { setRevealedImage(null); setAddingNote(false); }
    setReveal({ id:card.id, group:activeGroup, ids:flipped ? [] : blanks.map(p=>p.index), back:!flipped, flip:true });
  }
  function advance() {
    if (!card || inFlight.current) return;
    if (!progressive || !nextBlank) { flipCard(); return; }
    speech.stop();
    toggleBlank(nextBlank.index);
  }
  const previewId = opt.tab === "dueStage" ? card?.id : undefined;
  const preview = useResource(useMemo(() => previewId ? () => api.previewFlashcardRatings(previewId) : null, [previewId, algo, retention, card?.reps, dbPath, resourceRevision]));
  const lock = () => { if (inFlight.current) return false; inFlight.current = true; setWorking(true); setProblem(""); return true; };
  const unlock = () => { writeRevision.current++; inFlight.current = false; if (alive.current) setWorking(false); };
  const showError = (e: unknown) => { if (alive.current) setProblem(String(e)); };

  const speechStage = opt.tab === "dueStage" || opt.tab === "cramAllStage" || opt.tab === "incorrect";
  const speech = useReviewSpeech({
    card, study: studyId, flipped,
    active: speechStage && (!pane || pane === "speech" || pane === "settings") && !showOmniSearch && !showShortcuts,
    visiblePrompt: tokens.map(part => shown(part) ? part.text : part.hint || t("空白","blank")).join(""),
    clozeText: plainFront, hasCloze: blanks.length > 0, t, error: showError,
    reveal: () => { if (card) setReveal({id:card.id, group:activeGroup, ids:targets.map(p=>p.index), back:true}); },
  });
  useLayoutEffect(() => {
    presented.current = Date.now();
    setRevealedImage(null);
    setAddingNote(false);
    setReveal(old => old && old.id !== card?.id ? null : old);
  }, [card?.id]);
  useEffect(() => { if (!speechStage) setScratchOpen(false); }, [speechStage]);
  const resources=useMemo(()=>createReviewResources(card?.studySetID ?? ""),[card?.studySetID,dbPath,resourceRevision]);
  const sourceImage=useResource(useMemo(()=>{
    const id=card?.sourceExcerptID;
    return id && !card?.imagePath && (speechStage || opt.tab==="cardBrowser") ? () => resources.image(id) : null;
  },[card?.sourceExcerptID,card?.imagePath,speechStage,opt.tab,resources]));
  const imgPath = card?.imagePath || sourceImage?.data;
  const image = imgPath && "__TAURI_INTERNALS__" in window ? convertFileSrc(imgPath) : imgPath;
  const sourceComments=useResource(useMemo(()=>{
    const id=card?.sourceNodeID;
    return id && speechStage && flipped ? () => resources.comments(id,t) : null;
  },[card?.sourceNodeID,speechStage,flipped,resources,t]));
  const answer = useMemo(()=>flipped ? answerText(rawAnswer, hideFront ? "" : prompt, hasCloze ? plainFront : "",
    sourceComments?.data?.map(c=>c.content) ?? []) : "",[flipped,rawAnswer,hideFront,prompt,hasCloze,plainFront,sourceComments]);
  useEffect(() => { if (resourceRevision) void speech.refresh(); }, [resourceRevision]);
  useEffect(() => { if (pane === "speech") void speech.refresh(); }, [pane]);
  async function rate(grade: number) {
    if (!card || inFlight.current) return;
    if (!flipped) { flipCard(); return; }
    // Keyboard grading uses the scheduler directly. Preview IPC only supplies the interval labels.
    if (!cram && preview?.error) return;
    const advanceQueue = () => {
      if (grade!==3) setIncorrect(old=>{
        const next=new Set(old);
        if(grade===4)next.delete(card.id);else next.add(card.id);
        return next;
      });
      setReviewed(count=>count+1);
      setReveal(null); setRevealedImage(null); setAddingNote(false);
      setFocus(left.find(c=>c.id!==card.id)?.id ?? "");
      presented.current=Date.now();
    };
    if (cram) {
      if (grade!==1) setCramDone(prev=>[...prev,card.id]);
      advanceQueue();
      return;
    }
    if (!lock()) return;
    try {
      const result = await api.rateFlashcard(card.id, grade, Math.min(120000, Math.max(250,Date.now()-presented.current)));
      if (!alive.current) return;
      setAll(old => old?.map(c => c.id === card.id ? result.updatedCard : c) ?? []);
      setLogs(prev=>[...prev,result.reviewLog]);
      setUndo(prev => [...prev,{ id: card.id, logId: result.reviewLog.id, wasIncorrect:incorrect.has(card.id) }]);
      setAsOf(Date.now());
      advanceQueue();
    } catch (e) { showError(e); } finally { unlock(); }
  }
  async function postpone() {
    if (!card || !lock()) return;
    try {
      const updated = await api.setFlashcardDueDate(card.id, Date.now() + 86400000);
      if (!alive.current) return;
      setAll(old => old?.map(c => c.id === card.id ? updated : c) ?? []);
      setUndo(prev => prev.filter(item => item.id !== card.id));
      setCramDone(prev => [...prev, card.id]);
      setAsOf(Date.now());
      setReveal(null);
      setFocus(left.find(c => c.id !== card.id)?.id ?? "");
      showToast(t("已推迟该卡片至明日复习", "Postponed to tomorrow"));
    } catch (error) { showError(error); } finally { unlock(); }
  }
  async function undoRating() {
    const last = undo.at(-1);
    if (cram || !last || !lock()) return;
    try {
      const restored = await invoke<Flashcard>("undo_flashcard_rating",{ reviewLogId: last.logId });
      if (!alive.current) return;
      setAll(old => old?.map(c => c.id === restored.id ? restored : c) ?? []);
      setLogs(rows=>rows.filter(row=>row.id!==last.logId));
      setIncorrect(old=>{const next=new Set(old);if(last.wasIncorrect)next.add(last.id);else next.delete(last.id);return next;});
      setReviewed(count=>Math.max(0,count-1)); setAsOf(Date.now());
      setUndo(prev => prev.slice(0,-1));
      setFocus(restored.id); setReveal(null);
      showToast(t("已撤销评分","Rating undone"));
    } catch(e) { showError(e); } finally { unlock(); }
  }
  async function reloadEditBase() {
    try {
      const fresh=await api.listFlashcards(studyId,false), present=new Map(fresh.map(row=>[row.id,row]));
      // Keep the open draft if another writer removed this card. The conflict stays visible.
      if(alive.current)setAll(previous=>previous?.map(row=>present.get(row.id)??row)??fresh);
    } catch(error) {showError(error);}
  }
  async function saveFields(original:Flashcard,draft:Flashcard,close:boolean) {
    if (!lock()) return;
    try {
      const {expected,changes}=flashcardChanges(original,draft);
      if (Object.keys(changes).length) {
        const saved=await api.patchFlashcardText(original.id,expected,changes);
        if (!alive.current) return;
        setAll(old=>old?.map(row=>row.id===saved.id?saved:row)??[]);
        setUndo(history=>history.filter(entry=>entry.id!==saved.id));
        bumpEditRevision(value=>value+1);
      }
      if (alive.current && close) setPane(null);
      else if (alive.current && changes.isStarred !== undefined) showToast(draft.isStarred ? t("已加入星标重点卡片","Card starred") : t("已取消星标重点","Star removed"));
    } catch(error) {showError(error);await reloadEditBase();} finally {unlock();}
  }
  async function deleteCard(original:Flashcard) {
    if(!lock()) return;
    try {
      await api.deleteReviewCard(original.id,flashcardEditSnapshot(original));
      if(!alive.current) return;
      const id=original.id;
      setAll(old=>old?.filter(row=>row.id!==id)??[]);
      setCramDone(old=>old.filter(doneID=>doneID!==id));setUndo(old=>old.filter(entry=>entry.id!==id));
      setIncorrect(old=>{const next=new Set(old);next.delete(id);return next;});
      setOptions(old=>({...old,selectedCardIDs:old.selectedCardIDs.filter(value=>value!==id)}));
      setFocus(current=>current===id?"":current);setReveal(current=>current?.id===id?null:current);
      if(card?.id===id) speech.stop();
      setEditTarget(null);setPane(null);bumpEditRevision(value=>value+1);
    } catch(error) {showError(error);await reloadEditBase();} finally {unlock();}
  }
  async function updateBatch(ids:string[], starred:boolean|"remove") {
    if (!lock()) return;
    try {
      const selected = new Set(ids);
      const targets = filtered.filter(row=>selected.has(row.id) && row.isStarred!==starred);
      if (!targets.length) return;
      const changed = new Set(targets.map(row=>row.id));
      await api.applyReviewBatch(starred==="remove"
        ? {action:"remove",cards:targets.map(row=>[row.id,flashcardEditSnapshot(row)])}
        : {action:"star",ids:[...changed],starred});
      if (!alive.current) return;
      setUndo(prev=>prev.filter(item=>!changed.has(item.id)));
      if (starred==="remove") {
        setAll(old=>old?.filter(row=>!changed.has(row.id))??[]);
        setCramDone(prev=>prev.filter(id=>!changed.has(id)));
        setIncorrect(prev=>new Set([...prev].filter(id=>!changed.has(id))));
        if (card && changed.has(card.id)) { speech.stop(); setReveal(null); setFocus(""); }
      } else {
        setAll(old=>old?.map(row=>changed.has(row.id)?{...row,isStarred:starred}:row)??[]);
      }
      bumpEditRevision(value=>value+1);
    } catch(error) { showError(error); await reloadEditBase(); }
    finally { unlock(); }
  }
  async function changeSetting(key: string, value: string) {
    if (!lock()) return;
    try { await setSetting(key,value); } catch(e) { showError(e); } finally { unlock(); }
  }
  const resetFilters = () => { patch({starredOnly:false,tag:"",search:"",documentID:"",colorIndex:-1,rating:0,dueOnly:false});setMode(""); };
  const restart = () => { hasSnapshot.current=false; setLoadError(""); setAll(null); setCramDone([]); setReviewed(0); setUndo([]); setFocus(""); setAsOf(Date.now()); setReveal(null); setEpoch(v=>v+1); };
  async function refreshQuestions() {
    const selected = opt.tab==="cardBrowser" && opt.multiSelect ? new Set(opt.selectedCardIDs) : null;
    const ids=filtered.filter(c=>!selected || selected.has(c.id)).map(c=>c.id);
    if (!ids.length) {showToast(t("请先选择要更新的复习卡片","Select review cards to update"));return;}
    if (!lock()) return;
    setPane(null);
    try {
      const result=await api.refreshReviewQuestions(ids);
      if (!alive.current) return;
      if (result.updatedCount) {
        const updated=new Set(result.updatedCardIDs);
        setUndo(history=>history.filter(entry=>!updated.has(entry.id)));
        if (card && updated.has(card.id)) {speech.stop();setReveal(null);}
        const fresh=await api.listFlashcards(studyId,false);
        if (!alive.current) return;
        setAll(fresh);bumpEditRevision(value=>value+1);
        const available=new Set(fresh.map(c=>c.id));
        setOptions(old=>({...old,selectedCardIDs:old.selectedCardIDs.filter(id=>available.has(id))}));
      }
      const notes=[t("已更新 "+result.updatedCount+" 张","Updated: "+result.updatedCount)];
      for (const [n,zh,en] of [[result.unchangedCount,"已是最新","up to date"],[result.unlinkedCardCount,"保留手动卡","manual cards kept"],[result.unavailableSourceCount,"来源不可用","sources unavailable"],[result.unmatchedSplitClozeCount,"保留原挖空","original clozes kept"],[result.missingCardCount,"已移除","removed"]] as const) if(n) notes.push(t(zh+" "+n,en+": "+n));
      showToast(notes.join(t("；","; ")));
    } catch(error) {showError(error);} finally {unlock();}
  }
  async function syncScope() {
    if (!set || !lock()) return;
    try { const count=await api.syncStudyFlashcards(set.id); if(alive.current){showToast(t("已同步卡片数 ","Cards synced: ")+count);setEpoch(value=>value+1);} }
    catch(error){showError(error);} finally {unlock();}
  }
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
        const edited = editCard;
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
      : editCard ?? card) : null;
    if (next === "edit" && !target) { finish(t("找不到关联卡片","Linked card unavailable")); return; }
    if (pane === next && dialog && (!target || dialog.querySelector("form")?.dataset.cardId === target.id)) {
      if(dialog.dataset.reviewPlacementError) {finish(dialog.dataset.reviewPlacementError);return;}
      if (dialog.getClientRects().length && getComputedStyle(dialog).visibility !== "hidden") finish();
      else finish(t("复习面板未能显示","The review panel is not visible"));
      return;
    }
    if (inFlight.current) { finish(t("当前操作尚未完成","A review operation is still in progress")); return; }
    if (pane==="edit") { finish(t("请先完成当前卡片的编辑","Finish editing the current card first")); return; }
    if (target) { openEditor(target); return; }
    if (next==="export") setExportDefault("md");
    setPane(next);
  }, [pendingRequest,all,studyId,pane,editCard,card,loadError,showOmniSearch,showShortcuts,t]);
  useLayoutEffect(() => {
    const listener = (e: KeyboardEvent) => {
      if (!["dueStage","cramAllStage","incorrect"].includes(opt.tab) || working || pane || showOmniSearch || showShortcuts || e.defaultPrevented || e.isComposing || e.keyCode === 229 || e.repeat) return;
      if (document.querySelector('[aria-modal="true"],[role="menu"]')) return;
      if (e.key === "Escape" && !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey) {
        if (addingNote) setAddingNote(false);
        else if (scratchOpen) setScratchOpen(false);
        else if (contextOpen) setContextOpen(false);
        else if (queueOpen) setQueueOpen(false);
        else return;
        e.preventDefault();
        stage.current?.focus({preventScroll:true});
        return;
      }
      if (addingNote || (e.target instanceof Element && e.target.closest("input,textarea,select,[contenteditable=true],[role=dialog],[role=menu]"))) return;
      if (!card || e.altKey || e.shiftKey) return;
      const letter=e.key.toLowerCase(),modifier=e.ctrlKey||e.metaKey;
      if ((!modifier&&letter==="m"&&card.sourceNodeID) || (!modifier&&(letter==="o"||letter==="s") || modifier&&letter==="l")&&
        (card.documentID||card.sourceExcerptID||card.sourceNodeID)) {
        const host=reviewRoot.current;
        if(!host)return;
        e.preventDefault();
        const owns=()=>reviewRoot.current===host&&host.isConnected&&host.querySelector<HTMLElement>(".rv-paper")?.dataset.cardId===card.id;
        void (letter==="m"?openReviewMapNode:openReviewSource)(card,owns,t);
        return;
      }
      if (modifier) return;
      const focusedControl = e.target instanceof Element && e.target.closest("button,a,[role=button],[tabindex]:not([tabindex='-1']):not(.rv-paper)");
      if (/^[1-4]$/.test(e.key)) { e.preventDefault(); void rate(Number(e.key)); }
      else if (e.key === "Enter" && !focusedControl && !flipped) { e.preventDefault(); flipCard(); }
      else if (letter === "c") { e.preventDefault(); toggleContext(); }
      else if (letter === "b") { e.preventDefault(); void postpone(); }
      else if (e.code === "Space" && !focusedControl) { e.preventDefault(); advance(); }
      else if (e.key === "Tab" && !focusedControl && !flipped && hasCloze) {
        if (nextBlank) { e.preventDefault(); toggleBlank(nextBlank.index); }
      }
      else if (["ArrowLeft","ArrowRight","[","]"].includes(e.key)) {
        e.preventDefault();
        const delta=e.key==="ArrowLeft"||e.key==="["?-1:1;
        setFocus(left[(selectedIndex+delta+left.length)%left.length].id);
        setReveal(null);
        setRevealedImage(null);
        presented.current=Date.now();
        stage.current?.focus({preventScroll:true});
      }
      else if (e.key.toLowerCase() === "e") openEditor(card);
      else if (e.key.toLowerCase() === "f") void saveFields(card,{...card,isStarred:!card.isStarred},false);
    };
    const onMenu = (e: Event) => {
      const command=(e as CustomEvent<string>).detail;
      if (set && !pane && !inFlight.current && typeof command==="string" && command.startsWith("export.")) {
        if (command==="export.xmind") {if(lock()) void saveStudyAs(set,"xmind",useAexusStore.getState().theme).catch(showError).finally(unlock);return;}
        const format=menuExportFormat(command);
        if(format) {setExportDefault(format);setPane("export");} return;
      }
      if (command==="review.sync_current" && set && !pane) {void syncScope();return;}
      if (command === "review.undo_rating" && !scratchOpen && !addingNote && !cram && undo.length && !working && !pane && !showOmniSearch && !showShortcuts && !hasInputFocus()) void undoRating();
    };
    window.addEventListener("aexus-menu-action",onMenu);
    window.addEventListener("keydown",listener);
    return () => {window.removeEventListener("keydown",listener);window.removeEventListener("aexus-menu-action",onMenu);};
  });

  function applyRead({cards,logs:updatedLogs,command,searchSelection,stamp:nextStamp}:ReviewRead){
    const now=Date.now();
    const intent:Pick<QueuedReview,"patch"|"cardID"|"back"|"drawer"|"leftSidebar">|null=searchSelection
      ? {patch:{tab:"cramAllStage",deckName:searchSelection.deckName},cardID:searchSelection.cardID,back:false}
      : command;
    if(intent){
      // A search hit starts an unfiltered practice session. CLI requests keep their strict filters.
      const next={...(searchSelection ? initialOptions : opt),...intent.patch};
      const random=intent.patch.sort==="random"?Math.random():seed;
      const resetCram=intent.patch.tab==="cramAllStage"||intent.patch.tab==="incorrect";
      const previousDone=resetCram?new Set<string>():doneIDs;
      const matches=filterReviewCards(cards,next,searchSelection?"":mode,now,random,latestRatings(updatedLogs),documentTitles);
      const choices=studyQueue(matches,next.tab,previousDone,incorrect,now);
      const selected=choices.find(c=>c.id===(intent.cardID??focus))??choices[0];
      if(intent.cardID && selected?.id!==intent.cardID)throw new Error("Requested card is outside the filtered review queue");
      if(intent.patch.deckName && !cards.some(c=>c.deckName===intent.patch.deckName))throw new Error("Review deck not found in this study");
      if(next.selectedCardIDs.length) {
        const visible=new Set(matches.map(row=>row.id));
        if(intent.patch.selectedCardIDs?.some(id=>!visible.has(id)))throw new Error("Selected review cards are outside the current filters");
        next.selectedCardIDs=next.selectedCardIDs.filter(id=>visible.has(id));
      }
      setBranch(null);setOptions(next);setSeed(random);
      if(resetCram)setCramDone([]);
      if(searchSelection){setMode("");setReviewed(0);setContextOpen(false);}
      setFocus(selected?.id??"");
      if(intent.back!==undefined||intent.cardID||!selected) {
        const ids=selected&&intent.back?cardClozes(selected).filter(p=>p.group!==undefined).map(p=>p.index):[];
        setReveal(selected?{id:selected.id,ids,back:!!intent.back}:null);
      }
      if(intent.drawer){setContextOpen(intent.drawer!=="closed");if(intent.drawer!=="closed")setPerspective(intent.drawer);}
      if(intent.leftSidebar!==undefined)setQueueOpen(intent.leftSidebar);
      if(searchSelection)setProblem("");
    }
    hasSnapshot.current=true;setAll(cards);setLogs(updatedLogs);setAsOf(now);setLoadError("");setStamp(nextStamp);
  }
  useReviewReload({root:reviewRoot,study:studyId,loading:all===null,writeRevision,blocked:()=>!!(inFlight.current||pane||activeRequest.current||showOmniSearch||showShortcuts||
    document.querySelector("dialog[open]") || reviewRoot.current?.querySelector("input:focus, textarea:focus,[contenteditable=true]:focus")),
    apply:applyRead,error:message=>{if(!hasSnapshot.current)setLoadError(message);else setProblem(message);}},epoch);
  const currentTab=opt.tab==="incorrect"?"cramAllStage":opt.tab;
  const selectedIDs=useMemo(()=>{
    if(!opt.selectedCardIDs.length)return [];
    const visible=new Set(filtered.map(row=>row.id));
    return opt.selectedCardIDs.filter(id=>visible.has(id)).sort();
  },[opt.selectedCardIDs,filtered]);
  useLayoutEffect(()=>{
    if (opt.tab==="cardBrowser" && selectedIDs.length!==opt.selectedCardIDs.length) patch({selectedCardIDs:selectedIDs});
  },[opt.tab,selectedIDs,opt.selectedCardIDs.length]);
  const alternative=opt.tab==="deckHome" || opt.tab==="statsHeatmap" || opt.tab==="cardBrowser";
  const actualReview={tab:currentTab,cardID:card?.id??null,deckName:opt.deckName,isBackRevealed:flipped,
    rightDrawer:!alternative&&contextOpen?drawerNames[perspective]:"closed",leftSidebar:!alternative&&queueOpen,dueOnly:opt.dueOnly,rating:opt.rating,
    documentID:opt.documentID,tag,colorIndex:opt.colorIndex,starredOnly:stars,sort:sortNames[sort],search,
    compact:opt.compact,multiSelect:opt.multiSelect,selectedCardIDs:selectedIDs};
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
        setBranch(null);setCramDone([]);setReviewed(0);setUndo([]);setReveal(null);setFocus(result.cardID??"");setMode("");
        setOptions({...initialOptions,deckName:result.deck,tab:result.cardID?"cramAllStage":"deckHome"});
        setEpoch(v=>v+1);
      }
    } catch(reason){showError(reason);} finally {unlock();}
  }

  const [deckDialogTarget, setDeckDialogTarget] = useState<DeckTarget | null>(null);
  useEffect(() => { if (!pane) setDeckDialogTarget(null); }, [pane]);
  async function activateDeck(target: DeckTarget, tab: ReviewTab) {
    if (!lock()) return;
    try {
      if (target.studySetID && target.studySetID !== studyId) {
        setRoute({ kind: "review", studySetId: target.studySetID, initialTab: tab, initialDeckName: target.deckName });
      } else {
        setOptions({ ...initialOptions, tab, deckName: target.deckName });
        setBranch(null);setMode(""); setCramDone([]); setReviewed(0); setAsOf(Date.now()); setReveal(null); setFocus(""); setContextOpen(false); setQueueOpen(false);
      }
    } catch (error) { showError(error); } finally { unlock(); }
  }
  async function deckHomeAction(action: DeckHomeAction, target?: DeckTarget) {
    if (inFlight.current) return;
    if (action === "generate" || action === "newCard" || action === "rename" || action === "export") {
      setDeckDialogTarget(target ?? null);
      if (action === "export") setExportDefault(target ? "apkg" : "md");
      setPane(action);
      return;
    }
    if (!target?.studySetID || !lock()) return;
    try {
      if (action === "reset") {
        await invoke<number>("reset_review_deck", { studySetId: target.studySetID, deckName: target.deckName });
        showToast(t("已重置「" + target.deckName + "」复习进度", "Reset review progress for " + target.deckName));
      } else if (action === "delete") {
        const expectedIds = (all ?? []).filter(c => c.studySetID === target.studySetID && c.deckName === target.deckName).map(c => c.id);
        await invoke<number>("delete_review_deck", { studySetId: target.studySetID, deckName: target.deckName, expectedIds });
        showToast(t("已移除复习卡片组「" + target.deckName + "」，原笔记保留", "Removed " + target.deckName + "; source notes were retained"));
      } else {
        await api.syncStudyFlashcards(target.studySetID);
        showToast(t("已从学习集添加复习卡片", "Added review cards from the study set"));
      }
      setCramDone([]); setReviewed(0); setUndo([]); setIncorrect(new Set()); setReveal(null); setFocus(""); setEpoch(value => value + 1);
    } catch (error) { showError(error); } finally { unlock(); }
  }

  const names = {generate:t("添加卡片到复习卡片组","Generate review cards"),newCard:t("新建复习卡片","New review card"),rename:t("重命名复习卡片组","Rename review deck"), deck:t("选择复习卡片组","Choose review deck"),sort:t("队列排序","Queue order"),filter:t("筛选卡片","Filter cards"),settings:t("复习设置","Review settings"),stats:t("复习统计","Review statistics"),export:t("导出卡片","Export cards"),edit:t("编辑卡片","Edit card"),speech:t("朗读设置","Speech settings") };
  const perspectives = { card:t("卡片","Card"),map:t("脑图","Map"),document:t("文档","Document"),dual:t("双栏","Both") };
  const hasBook=!!(card?.documentID||card?.sourceExcerptID);
  const available={card:true,map:!!card?.sourceNodeID,document:hasBook,dual:!!card?.sourceNodeID&&hasBook};
  function toggleContext() {
    if (!contextOpen) setQueueOpen(false);
    setContextOpen(!contextOpen);
  }
  const chooseContext=(key:Perspective)=>{
    setPerspective(key);
    setContextOpen(key!=="card");
    if(key!=="card")setQueueOpen(false);
    stage.current?.focus({preventScroll:true});
  };
  const changeBranch=(value:ReviewBranch|null)=>{
    if(working)return;
    if(card)setFocus(card.id);
    setBranch(value);
  };
  const sorts: Record<Order,string> = { due:t("到期时间","Due date"),new:t("最新创建","Newest"),title:t("标题","Title"),page:t("原文位置","Source position"),difficulty:t("难度","Difficulty"),random:t("随机","Shuffle") };
  const settingRow=(id:string,label:string,onClick:()=>void,checked?:boolean,disabled=false)=><button type="button" key={id} className="rv-row" data-review-setting={id} title={id==="new" ? names.newCard : undefined} disabled={disabled||working} aria-pressed={checked} onClick={onClick}><span className="rv-setting-indicator" aria-hidden="true">{checked && <Check size={10.5}/>}</span>{label}</button>;
  const sortRows=(["new","due","page","title","random","difficulty"] as const).map(key=>settingRow("sort."+key,sorts[key],()=>{setSort(key);if(key==="random")setSeed(Math.random());setPane(null);},key===sort));
  function openCardContextMenu(event: React.MouseEvent<HTMLElement>) {
    if (!card || working) return;
    event.preventDefault();
    event.stopPropagation();
    const owner = event.currentTarget;
    void showNativeContextMenu([
      { kind: "item", id: "flip", label: flipped ? t("翻回正面", "Return to front") : t("显示答案", "Show answer"), accelerator: "Space", enabled: true },
      { kind: "item", id: "star", label: card.isStarred ? t("取消标记重点", "Remove star") : t("标记重点", "Star card"), enabled: true },
      { kind: "item", id: "edit", label: t("编辑卡片…", "Edit card…"), enabled: true },
      { kind: "item", id: "comment", label: t("添加本轮批注…", "Add session comment…"), enabled: flipped },
      { kind: "separator" },
      ...(speech.supported ? [{ kind: "item" as const, id: "speech", label: speech.phase === "off" ? t("朗读卡片", "Read card aloud") : t("停止朗读", "Stop reading"), enabled: true }] : []),
      { kind: "item", id: "source", label: contextOpen ? t("收起来源对照", "Hide source context") : t("查看来源对照", "Show source context"), enabled: available.document || available.map },
      ...(available.document ? [{ kind: "item" as const, id: "open-doc", label: t("查看原文", "Open Source Document"), enabled: true }] : []),
      ...(available.map ? [{ kind: "item" as const, id: "open-map", label: t("在脑图中定位", "Locate in Mind Map"), enabled: true }] : []),
      { kind: "separator" },
      { kind: "item", id: "postpone", label: t("推迟至明日", "Postpone to Tomorrow"), enabled: true },
      ...( !cram && undo.length > 0 ? [{ kind: "separator" as const }, { kind: "item" as const, id: "undo", label: t("撤销上次评分", "Undo last rating"), accelerator: "⌘Z", enabled: true }] : []),
    ]).then(result => {
      if (!result.handled || !result.selectedId || !owner.isConnected || owner.inert) return;
      if (result.selectedId === "flip") flipCard();
      else if (result.selectedId === "star") void saveFields(card, { ...card, isStarred: !card.isStarred }, false);
      else if (result.selectedId === "edit") openEditor(card);
      else if (result.selectedId === "comment") { setScratchOpen(false); setAddingNote(true); }
      else if (result.selectedId === "speech") speech.toggle();
      else if (result.selectedId === "source") {
        if (contextOpen) setContextOpen(false);
        else chooseContext(available.document ? "document" : "map");
      } else if (result.selectedId === "open-doc" || result.selectedId === "open-map") {
        const host = reviewRoot.current;
        if (host) {
          const owns = () => reviewRoot.current === host && host.isConnected && host.querySelector<HTMLElement>(".rv-paper")?.dataset.cardId === card.id;
          void (result.selectedId==="open-doc"?openReviewSource:openReviewMapNode)(card, owns, t);
        }
      } else if (result.selectedId === "postpone") void postpone();
      else if (result.selectedId === "undo") void undoRating();
    });
  }
  const completionTitle = emptyFilter ? t("没有符合筛选的卡片","No matching cards")
    : !filtered.length ? t("复习卡片组是空的","This deck is empty")
    : opt.tab==="incorrect" ? t("错题演练已完成","Mistakes practice complete")
    : cram ? t("本轮演练已完成","Practice complete") : t("今日待复习卡片已完成","All due cards reviewed");
  const title = opt.deckName || set?.title || card?.deckName || t("复习","Review");
  const deckRows = useMemo(()=>pane==="deck" ? reviewDeckTotals(all ?? [], Date.now()).filter(([name])=>name.trim()) : [], [all,pane]);
  return <main ref={reviewRoot} className="rv-workspace" onClickCapture={event=>{
    // After pointer activation the stage owns Space again. Keyboard users retain normal button focus.
    if (speechStage && event.detail && event.target instanceof Element && event.target.closest(".rv-tools button,.rv-queue button,.rv-paper button,.rv-scratch-bar button,.rv-primary-reveal,.rv-ratings button"))
      stage.current?.focus({preventScroll:true});
  }} data-headless={useAexusStore.getState().headlessHost ? "true" : undefined} data-can-undo-rating={!cram && undo.length > 0 && !working && !pane && !scratchOpen && !addingNote} data-review-deck-id={studyId??""} data-review-read={stamp} data-review-state={JSON.stringify(actualReview)}>
    <header className="rv-chrome" tabIndex={-1}><div className="rv-titlebar" data-tauri-drag-region>{alternative?t("复习工作区","Review workspace"):completed?t("已完成 ","Completed ")+completedCount+" / "+completedCount:t("复习","Review")+" · "+currentIndex+" / "+(reviewed+left.length)}</div>
      <div className="rv-tools" data-tauri-drag-region><div><button className="rv-back" title={t("返回复习主库","Back to review library")} onClick={() => setRoute({kind:"library",section:"review"})}><ReviewToolbarGlyph kind="back"/>{t("复习","Review")}</button>
      {alternative?<button onClick={()=>patch({tab:"dueStage"})}>{t("继续复习","Continue review")}</button>:<button className="rv-queue-trigger" title={t("复习队列","Review queue")} aria-pressed={queueOpen} onClick={() => { if (!queueOpen) setContextOpen(false); setQueueOpen(!queueOpen); }}><ReviewToolbarGlyph kind="queue"/></button>}
      {branch && <button type="button" className="rv-branch" title={branch.title} disabled={working}
        aria-label={t("取消分支筛选","Clear branch filter")} onClick={()=>changeBranch(null)}>
        <Network size={12}/><span>{branch.title}</span><X size={10}/>
      </button>}
      </div>
      <button className="rv-deck" disabled={working} aria-haspopup="dialog" aria-expanded={pane==="deck"} onClick={() => setPane("deck")}><MiddleEllipsis text={title}/><StudyCardGlyph kind="chevronDown" size={9} lineWidth={1.45}/></button>
      <div className="rv-actions">
        {!cram && undo.length > 0 && <button disabled={working} title={t("撤销评分","Undo rating") + (platform === "macos" ? " (⌘Z)" : " (Ctrl+Z)")} onClick={undoRating}><ReviewToolbarGlyph kind="undo"/></button>}
        {!alternative && <>
        {speech.supported && <span className="rv-speech" role="group" aria-label={names.speech}>
          <button id="review.speech" disabled={!card || !speechStage} data-review-speech={speech.phase} aria-label={speech.phase==="off"?t("朗读卡片","Read card aloud"):t("停止朗读","Stop reading")} title={speech.phase==="off"?t("朗读卡片","Read card aloud"):t("停止朗读","Stop reading")} aria-pressed={speech.phase!=="off"} onClick={speech.toggle}><ReviewToolbarGlyph kind="speech"/></button>
          <span aria-hidden="true"/>
          <button id="review.speech.settings" aria-label={names.speech} title={names.speech} aria-haspopup="dialog" aria-expanded={pane==="speech"} onClick={()=>setPane("speech")}><StudyCardGlyph kind="chevronDown" size={8.5}/></button>
        </span>}
        {(speech.phase==="speaking" || speech.phase==="paused") && <button id="review.speech.pause" title={speech.phase==="paused"?t("继续朗读","Resume reading"):t("暂停朗读","Pause reading")} aria-label={speech.phase==="paused"?t("继续朗读","Resume reading"):t("暂停朗读","Pause reading")} onClick={speech.pause}>{speech.phase==="paused"?<StudyCardGlyph kind="play" size={13}/>:<ReviewToolbarGlyph kind="pause"/>}</button>}
        {speech.phase!=="off" && <button id="review.speech.stop" aria-label={t("结束朗读","End reading")} title={t("结束朗读","End reading")} onClick={speech.stop}><StudyCardGlyph kind="close" size={11}/></button>}
        <button className="rv-sort" title={names.sort} onClick={() => setPane("sort")}><ReviewToolbarGlyph kind="sort"/></button>
        <button className="rv-filter-trigger" title={names.filter} data-review-anchor="filter" data-filter-count={activeFilterCount} aria-haspopup="dialog" aria-expanded={pane==="filter"}
          aria-label={t("筛选复习卡片","Filter review cards")} aria-description={activeFilterCount ? t(activeFilterCount+" 项条件",activeFilterCount+" active filters") : t("未筛选","No filters")}
          aria-pressed={pane==="filter" || activeFilterCount>0} onClick={() => setPane(pane==="filter" ? null : "filter")}><ReviewToolbarGlyph kind="filter"/>{activeFilterCount>0 && <span className="rv-filter-count" aria-hidden="true">{activeFilterCount}</span>}</button>
        <button data-review-flip title={flipped?t("翻回正面 (Space)","Return to front (Space)"):t("显示答案 (Space)","Show answer (Space)")}
          aria-label={t("翻转卡片","Flip card")} aria-pressed={flipped} disabled={!card || working} onClick={flipCard}><ReviewToolbarGlyph kind="flip"/></button>
        <button title={t("手写草稿演练","Scratchpad")} data-review-anchor="scratch" aria-pressed={scratchOpen} disabled={!card}
          onClick={()=>{setAddingNote(false);setScratchOpen(!scratchOpen);}}><ReviewToolbarGlyph kind="pencil"/></button>
        <button title={t("查看原卡片、脑图与文档上下文 (C)","Source context (C)")} aria-pressed={contextOpen} disabled={!card} onClick={toggleContext}><StudyCardGlyph kind="mindMapTree" size={17}/></button>
        </>}<button title={names.stats} data-review-anchor="stats" aria-haspopup="dialog" aria-expanded={pane==="stats"} onClick={() => setPane("stats")}><ReviewToolbarGlyph kind="stats"/></button>
        <button title={names.settings} data-review-anchor="settings" aria-haspopup="dialog" aria-expanded={pane==="settings"} onClick={() => setPane(pane==="settings" ? null : "settings")}><StudyCardGlyph kind="ellipsis" size={17}/></button>
      </div></div>
      {alternative && <div className="rv-view-switcher" role="tablist" aria-label={t("复习视图","Review views")}>
        {(["deckHome","dueStage","cardBrowser","statsHeatmap"] as ReviewTab[]).map(tab => (
          <button key={tab} type="button" role="tab" aria-selected={opt.tab===tab} aria-pressed={opt.tab===tab} onClick={() => { patch({ tab }); setPane(null); }}>{tabLabel(tab, t)}</button>
        ))}
      </div>}</header>
    {problem && <div className="rv-error" role="alert">{problem}<button onClick={() => setProblem("")}>×</button></div>}
    <div className="rv-body">
      {!alternative && (queueOpen || contextOpen) && <div className="rv-drawer-shade" onClick={()=>{setQueueOpen(false);setContextOpen(false);}}/>}
      {!alternative && queueOpen && <ReviewQueue scope={scoped} cards={left} current={card} opt={opt} patch={patch} mode={mode}
        setMode={setMode} select={setFocus} busy={working} t={t}/>}
      <div ref={stage} tabIndex={-1} className={"rv-stage"+(opt.tab==="statsHeatmap"?" rv-analytics-stage":opt.tab==="deckHome"?" rv-deck-home-stage":"")} data-review-page={alternative?undefined:currentTab}>{alternative&&all?
        <ReviewWorkbench scopedStats={scopedStats} opt={opt} patch={patch} cards={filtered} all={all} card={card} studyId={studyId} select={setFocus} image={image} back={flipped} t={t} revision={resourceRevision} logs={logs} deckControls={{activate:activateDeck,action:deckHomeAction,busy:working}}
          onEdit={openEditor}
          onReviewNow={target=>{
            const now = Date.now();
            setAsOf(now);
            setCramDone(prev => prev.filter(id => id !== target.id));
            setFocus(target.id);
            setReveal(null);
            patch({tab: target.dueAt <= now ? "dueStage" : "cramAllStage"});
          }}
          onBatchStar={(ids,starred)=>updateBatch(ids,starred)}
          onBatchDelete={ids=>updateBatch(ids,"remove")}
          onSetDueToday={async (target) => {
            if (!lock()) return;
            try {
              const now = Date.now();
              const updated = await api.setFlashcardDueDate(target.id, now);
              setAll(old => old?.map(c => c.id === target.id ? updated : c) ?? []);
              setUndo(prev => prev.filter(item => item.id !== target.id));
              setCramDone(prev => prev.filter(id => id !== target.id));
              setAsOf(now);
              showToast(t("已设为今日到期", "Scheduled due today"));
            } catch (e) { showError(e); } finally { unlock(); }
          }}
          onOpenSource={target => {
            const host=reviewRoot.current;
            if(!host)return;
            const owns=()=>reviewRoot.current===host && host.isConnected &&
              !!host.querySelector('[data-review-page="cardBrowser"] [data-review-browser-card="'+CSS.escape(target.id)+'"]');
            void openReviewSource(target,owns,t);
          }}
          onLocateMap={target => {
            if (!target.sourceNodeID) return;
            const host = reviewRoot.current;
            if (!host) return;
            const owns = () => reviewRoot.current === host && host.isConnected;
            void openReviewMapNode(target, owns, t);
          }}/>:
        <><div className="rv-tabs" aria-hidden={!flipped&&!contextOpen} style={{visibility:flipped||contextOpen?"visible":"hidden"}} aria-label={t("来源视图","Source view")}>
          {(Object.keys(perspectives) as Perspective[]).map(k => <button type="button" key={k} disabled={!available[k]}
            aria-pressed={contextOpen ? perspective===k : k==="card"} onClick={()=>chooseContext(k)}>{perspectives[k]}</button>)}
        </div>
      {loadError ? <div className="rv-empty" role="alert"><p>{loadError}</p><button onClick={restart}>{t("重试","Retry")}</button></div> : !all ? <div className="rv-empty" role="status">{t("正在载入卡片…","Loading cards…")}</div> : !card ?
        <div className="rv-empty rv-complete">
          {filtered.length ? <ReaderGlyph kind="check" size={32}/> : <LibraryGlyph name="review" size={32}/>}
          <strong>{completionTitle}</strong>
          <p>{emptyFilter ? t("清除筛选，即可继续查看此卡片组。","Clear filters to see this deck.")
            : filtered.length ? t("可以再次演练全部卡片，或复习本轮需要巩固的卡片。","Practice the whole deck again or review the cards you missed.")
            : t("从学习集中的脑图或摘录添加卡片，即可开始复习。","Add cards from your mind map or excerpts to start reviewing.")}</p>
          {reviewed>0 && <div className="rv-completion-stats">
            <span>{t("本轮复习","Reviewed")} <b>{t(reviewed+" 张",String(reviewed))}</b></span>
            <span>{t("待巩固","Missed")} <b>{t(missed+" 张",String(missed))}</b></span>
            <span>{t("保留率","Retention")} <b>{Math.round(recall*100)}%</b></span>
          </div>}
          <div className="rv-empty-actions">
            <button onClick={()=>setRoute({kind:"library",section:"review"})}>{t("返回卡片组","Back to decks")}</button>
            {emptyFilter ? <button onClick={resetFilters}>{t("清除筛选","Clear filters")}</button> : filtered.length ? <>
              {missed>0 && <button className="rv-danger-btn" onClick={()=>{setCramDone([]);patch({tab:"incorrect"});}}>{t("复习错题","Practice mistakes")} ({missed})</button>}
              <button className="rv-primary" onClick={()=>{setCramDone([]);setCram(true);}}>{t("全卡演练","Practice all")} ({filtered.length})</button>
            </> : <button className="rv-primary" onClick={()=>setPane("generate")}><ReaderGlyph kind="plus" size={12}/>{t("添加卡片到复习","Add review cards")}</button>}
          </div>
        </div> :
      <><ReviewPaper cardID={card.id} back={flipped} flip={!!revealed?.flip} scratch={scratchOpen &&
        <Scratch session={scratch} key={card.id} cardId={card.id} t={t} close={()=>setScratchOpen(false)}/>}>
        <article key={card.id + (flipped ? ":back" : ":front")} className="rv-paper" data-card-id={card.id} tabIndex={0} aria-label={t("复习卡片，空格揭示答案","Review card. Press Space to reveal.")} onContextMenu={openCardContextMenu} onClick={e => {
          if (flipped || e.defaultPrevented || window.getSelection()?.toString()) return;
          const target = e.target;
          if (!(target instanceof Element) || target.closest("button,a,input,select,textarea,[contenteditable=true],[role=button],[role=link]")) return;
          if (target.classList.contains("rv-paper-scroll") || (!hasCloze && target.closest(".rv-question-prompt"))) advance();
        }}>
        <div className="rv-corners"><button title={card.isStarred?t("取消星标重点 (F)","Remove star (F)"):t("标记星标重点卡片 (F)","Star card (F)")} aria-pressed={card.isStarred} disabled={working} onClick={() => saveFields(card,{...card,isStarred:!card.isStarred},false)}><ReviewToolbarGlyph kind="star"/></button><button title={t("编辑卡片内容与挖空 (E)","Edit card (E)")} data-review-edit-card={card.id} aria-haspopup="dialog" aria-expanded={pane==="edit"&&editedCardID===card.id} disabled={working} onClick={()=>openEditor(card)}><ReviewToolbarGlyph kind="pencil"/></button></div>
        <div className="rv-paper-scroll">
        {heading && <h2><RichText text={heading}/></h2>}
        {revealMode === "group" && groups.length > 1 && <div className="rv-groups" aria-label={t("选择遮挡组","Choose hidden group")}>
          {groups.map(group => <button key={group} aria-pressed={activeGroup === group} onClick={() => setReveal({id:card.id, group, ids:flipped ? blanks.map(p=>p.index) : [], back:flipped})}>{t("填空 ","Blank ") + group}</button>)}
        </div>}
        {!hideFront && <div className={"rv-question"+(hasCloze?" rv-question-cloze":" rv-question-prompt")}
          style={hasCloze ? clozeColors(card.colorIndex, dark) : undefined}>{hasCloze ?
          <ReviewClozeFlow tokens={tokens} activeGroup={activeGroup} groupOnly={revealMode==="group"}
            shown={shown} nextIndex={nextBlank?.index} working={working} t={t} toggle={toggleBlank}/>
          : <RichText text={prompt}/>}</div>}
        {(() => {
          if (!image) return null;
          // Match Swift ReviewStudioCardStage.swift:1200 & ReviewStudioView.swift:496:
          // compute effectiveQuestionMode (cloze when parsed clozes exist), and only exempt excerptToComment from masking.
          const effectiveQuestionMode = hasCloze ? "cloze" : card.questionMode;
          const shouldOcclude = effectiveQuestionMode !== "excerptToComment";
          const revealed = !shouldOcclude || flipped || revealedImage===card.id;
          return <div className={"rv-card-image" + (revealed ? " is-revealed" : " is-occluded")}>
            <img src={image} alt={card.frontTitle || t("复习图片卡片", "Review image card")} onClick={e => { if (!revealed) { e.stopPropagation(); setRevealedImage(card.id); } }}/>
            {!revealed && <button type="button" className="rv-image-reveal-pill" onClick={e => { e.stopPropagation(); setRevealedImage(card.id); }}><ReaderGlyph kind="recallMask" size={13}/>{t("点击显示图片摘录","Reveal image")}</button>}
          </div>;
        })()}
        {flipped && answer && <div className={"rv-answer"+(hideFront?" rv-answer-only":"")}><RichText text={answer}/></div>}
        {flipped && sourceComments?.data?.map(c=><div key={c.id} className="rv-node-comment">
          <RichText text={c.kind==="latex"?"$"+c.content+"$":c.content}/>
        </div>)}
        {flipped && notes[card.id]?.length > 0 && <section className="rv-comments">
          <header><ReaderGlyph kind="comment" size={12}/>{t("本轮批注","Session comments")}
            <button aria-label={t("清空当前卡片的本轮批注","Clear session comments")} onClick={()=>setNotes(old=>({...old,[card.id]:[]}))}>{t("清空","Clear")}</button>
          </header>
          {notes[card.id].map((n,i) => <p key={i}><RichText text={n}/></p>)}
        </section>}
        {flipped && <div className="rv-card-footer">
          <div>{card.tags.length ? card.tags.map(name => name.startsWith("#")?name:"#"+name).join("  ") : sourceDocument &&
            <span className="rv-source-caption">{sourceDocument.title} · p.{reviewSourcePage(card.pageIndex,sourceDocument.pageCount)+1}</span>}</div>
          {!addingNote && <button onClick={()=>setAddingNote(true)}><ReaderGlyph kind="comment" size={13}/>{t("批注","Comment")}</button>}
        </div>}
        {flipped && addingNote && <form className="rv-add-note" onSubmit={e=>{
          e.preventDefault();
          const text = String(new FormData(e.currentTarget).get("text")).trim();
          if (!text) return;
          setNotes(old=>({...old,[card.id]:[...(old[card.id]??[]),text]}));
          setAddingNote(false);
          showToast(t("已添加本次复习临时批注","Session comment added"));
        }}>
          <input autoFocus name="text" aria-label={t("本轮批注","Session comment")} placeholder={t("在这里添加复习过程的批注…","Add a session comment…")}/>
          <button className="rv-primary">{t("保存","Save")}</button>
          <button type="button" aria-label={t("取消","Cancel")} onClick={()=>setAddingNote(false)}><X size={12}/></button>
        </form>}
        </div>
      </article></ReviewPaper>{!flipped ? <button className="rv-primary-reveal" data-review-show-answer disabled={working} onClick={advance} aria-label={revealLabel} title={revealHelp}><span>{revealLabel}</span><kbd>Space</kbd></button> : <div className="rv-ratings">{words.map((word,i) => { const p=preview?.data?.find(p => p.rating===i+1); return <button key={i} disabled={working || (!cram && !p)} onClick={() => rate(i+1)} aria-label={word + (!cram && p ? " " + t(p.formattedInterval,p.compactEnglishInterval) : "")}><kbd>{i+1}</kbd> {word} {!cram && <span>{p ? t(p.formattedInterval,p.compactEnglishInterval) : "…"}</span>}</button>; })}</div>}
      {preview?.error && <div className="rv-error" role="alert">{preview.error}<button onClick={()=>bumpEditRevision(value=>value+1)}>{t("重试","Retry")}</button></div>}</>}</>}</div>
      {!alternative && card && contextOpen && <ReviewSource key={JSON.stringify([dbPath,card.id])} resources={resources} revision={resourceRevision} card={card} perspective={perspective}
        logs={logs} back={flipped} preview={()=>chooseContext("document")} onBranch={changeBranch} close={()=>setContextOpen(false)} t={t}/>}
      {!alternative && !card && contextOpen && all && <aside className="rv-source"><header><strong>{perspectives[perspective]}</strong><button aria-label={t("关闭对照","Close context")} onClick={()=>setContextOpen(false)}>×</button></header><p>{t("选择卡片以查看来源","Select a card to view its source")}</p></aside>}
    </div>
    {pane && <Panel key={pane} surface={pane} anchor={panelAnchor} fallbackFocus={()=>reviewRoot.current?.querySelector<HTMLElement>(".rv-chrome")??null} title={pane==="filter"?t("筛选","Filters"):pane==="export"?t("导出脑图、大纲与复习卡片","Export mind maps, outlines and review cards"):names[pane]} t={t} close={() => { if (!inFlight.current) setPane(null); }}>
      {problem && <p role="alert">{problem}</p>}
      {pane==="deck" && <><button className="rv-row" aria-pressed={!opt.deckName} onClick={()=>{patch({deckName:""});setPane(null);}}>
        {t("全部复习卡片","All review cards")} ({all?.length ?? 0}){!opt.deckName && <Check/>}</button>
        {!!deckRows.length && <hr/>}{deckRows.map(([name,totals])=><button className="rv-row" key={name} aria-pressed={opt.deckName===name}
          onClick={()=>{patch({deckName:name});setPane(null);}}>{name} ({totals.due} {t("待复习","due")} / {totals.count}){opt.deckName===name && <Check/>}</button>)}</>}
      {pane==="sort" && sortRows}
      {pane==="filter" && <ReviewQueueFilters cards={all??[]} documents={documents} opt={opt} patch={patch} t={t}
        mode={mode} setMode={setMode} count={filtered.length} activeFilterCount={activeFilterCount} clear={resetFilters}/>}
      {(pane==="generate"||pane==="newCard"||pane==="rename") && <ReviewDeckActions action={pane} initial={deckDialogTarget?.studySetID??studyId??card?.studySetID??null} initialDeck={deckDialogTarget?.deckName??opt.deckName} cards={all??[]} pending={working} t={t} onCancel={()=>{if(!inFlight.current)setPane(null);}} run={changeDeck}/>}
      {pane==="settings" && <><h4>{t("挖空遮挡揭晓方式","Cloze reveal mode")}</h4>
        {([["step","全遮单显 (渐进揭示)","Reveal one at a time"],["all","全遮全显","Reveal all at once"],["group","单遮单显","Hide one group"]] as const).map(([id,zh,en])=>settingRow("cloze."+id,t(zh,en),()=>{setReveal(null);void changeSetting("review.cloze-mode",id);setPane(null);},revealMode===id))}
        <hr/><h4>{t("队列排序方式","Queue order")}</h4>{sortRows}
        <hr/><h4>{t("记忆调度算法","Scheduling algorithm")}</h4>{(["fsrs","sm2"] as const).map(id=>settingRow("algorithm."+id,id==="fsrs"?t("FSRS v5 现代算法","FSRS v5"):t("经典 SM-2 算法","Classic SM-2"),()=>void changeSetting("review.algorithm",id),algo===id))}
        <div className="rv-retention"><span>{t("保留率","Retention")}</span><ReviewRetentionSelect variant="buttons" value={retention} disabled={working} onChange={value=>void changeSetting("review.desired-retention",value)}/></div>
        <hr/>{settingRow("cram",cram?t("切回正常到期队列","Return to due cards"):t("进入全卡强化演练","Practice all cards"),()=>{setCramDone([]);setCram(!cram);setPane(null);},cram)}
        {settingRow("refresh",t("更新卡片问题","Update review questions"),()=>void refreshQuestions(),undefined,!filtered.length)}
        {settingRow("new",t("手动新建复习卡片…","New review card…"),()=>setPane("newCard"))}
        {settingRow("anki",t("导出 Anki 卡包 (.apkg)…","Export Anki deck (.apkg)…"),()=>{setExportDefault("apkg");setPane("export");})}
        <hr/>
        {settingRow("generate",t("添加卡片到复习卡片组","Generate review cards"),()=>setPane("generate"))}
        {settingRow("rename",t("重命名复习卡片组","Rename review deck"),()=>setPane("rename"),undefined,!all?.length)}
        {settingRow("export",t("导出卡片","Export cards"),()=>{setExportDefault("md");setPane("export");})}
        {speech.supported && settingRow("speech",names.speech,()=>setPane("speech"))}
      </>}
      {pane==="speech" && speech.supported && <>
        <label>{t("朗读语言","Speech language")}<select data-review-speech-language value={speechLanguage} disabled={working} onChange={e=>void changeSpeechSetting(languageKey,e.target.value)}>{reviewSpeechLanguages.map(([code,zh,en])=><option key={code} value={code}>{t(zh,en)}</option>)}</select></label>
        <label>{t("朗读速度","Speech rate")}<select data-review-speech-speed value={speechRate} disabled={working} onChange={e=>void changeSpeechSetting(speedKey,e.target.value)}>{reviewSpeechRates.map(([value,zh,en])=><option key={value} value={value}>{t(zh,en)} · {value}×</option>)}{!reviewSpeechRates.some(([value])=>value===speechRate) && <option value={speechRate}>{speechRate}×</option>}</select></label>
        {pane==="speech" && (speech.phase==="paused"||speech.phase==="speaking") && <button className="rv-row" onClick={speech.pause}>{speech.phase==="paused"?t("继续朗读","Resume reading"):t("暂停朗读","Pause reading")}</button>}
        {pane==="speech" && speech.phase!=="off" && <button className="rv-row" onClick={speech.stop}>{t("停止朗读","Stop reading")}</button>}
      </>}
      {pane==="stats" && <Stats studyId={studyId} scopedCards={scopedStats ? filtered : undefined} scopedLogs={logs} scopeLabel={branch?.title || opt.deckName || undefined} t={t} onExpand={()=>{patch({tab:"statsHeatmap"});setPane(null);}}/>}
      {pane==="export" && <ReviewExportConfiguration initialFormat={exportDefault} initial={deckDialogTarget?.studySetID ?? studyId ?? card?.studySetID ?? null} initialDeck={deckDialogTarget?.deckName} t={t} busyChanged={value=>{inFlight.current=value;setWorking(value);}} onClose={()=>{if(!inFlight.current)setPane(null);}}/>}
      {pane==="edit" && (editCard ? <Editor key={editCard.id} card={editCard} t={t} onCancel={()=>{if(!inFlight.current)setPane(null);}} onDelete={deleteCard} onSave={(original,draft)=>saveFields(original,draft,true)}/> : <p>{t("没有选中的卡片","No card selected")}</p>)}
    </Panel>}
  </main>;
}
