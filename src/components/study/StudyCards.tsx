import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { ArrowUpRight, Copy, RotateCw, X } from "lucide-react";
import { api, flashcardChanges } from "../../api/tauri";
import { finishPresentation } from "../../store/presentationAck";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { studySession } from "../mindmap/WorkbookSession";
import { fields, flashcardDrafts as drafts, keepRichDraft, locateCard, orphanedRichDrafts, type CardDraft, type CardText, type Field } from "./StudyCardModel";
export { hasStudyCardDraft } from "./StudyCardModel";
import { StudyCardRich } from "./StudyCardRich";
import { AxSelect } from "../common/AxSelect";
import type { BeginCardTitleEdit } from "./useStudyCardTitleDraft";
import { sourcesFor } from "../mindmap/SourceMerge";
import type { Flashcard, Topic } from "../../types/aexus";

interface Props {
  studyId: string;
  colorRevision?: number;
  target?: string;
  requestId?: string | null;
  close: () => void;
  goTo: (doc: string, page: number, excerpt?: string) => void;
  flush: () => Promise<boolean>;
  beginCardTitleEdit?: BeginCardTitleEdit;
  getFocusBranchId?: () => string | null;
}

let revision = 0;
const listeners = new Set<() => void>();
function subscribe(notify: () => void) {
  listeners.add(notify);
  return () => { listeners.delete(notify); };
}
const snapshot = () => revision;
function remember(key: string, next?: CardDraft) {
  if (next && fields.some(field => next.base[field] !== next.text[field])) drafts.set(key, next);
  else drafts.delete(key);
  revision++;
  listeners.forEach(notify => notify());
}
function textOf(card: Flashcard): CardText {
  return { frontTitle: card.frontTitle, frontPrompt: card.frontPrompt, backContent: card.backContent, clozeMarkup: card.clozeMarkup };
}

// A question is compared as a unit. Refresh untouched fields in both the draft
// and its baseline, leaving divergent edits for the explicit conflict choices.
function reconcileDraft(key:string, card:Flashcard) {
  const draft=drafts.get(key);
  if (!draft || draft.questionMode!==card.questionMode) return;
  const base={...draft.base}, text={...draft.text};
  for (const field of fields) {
    if (base[field]===text[field] || card[field]===text[field]) base[field]=text[field]=card[field];
  }
  remember(key,{...draft,base,text});
}

function normalized(value: unknown): string | undefined {
  if (typeof value !== "string" || !value) return;
  // UUIDs in Swift fixtures can use upper-case hex. Opaque XMind IDs remain case-sensitive.
  return /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value) ? value.toLowerCase() : value;
}

async function resolveTarget(studyId: string, target: string, rows: Flashcard[]) {
  const id = normalized(target);
  if (!id) return;
  const direct = rows.find(c => normalized(c.id) === id)
    ?? rows.find(c => normalized(c.sourceNodeID) === id)
    ?? rows.find(c => normalized(c.sourceExcerptID) === id);
  if (direct) return direct;
  const { workbook } = await api.getStudyWorkbook(studyId);
  const topics = workbook.sheets.flatMap(sheet => [sheet.root, ...sheet.floating]);
  const aliases = (n: Topic) => [n.id, n.foreignID, n.extras?.["aexus.margin.legacyNodeID"], n.extras?.aexusLegacyNodeID]
    .map(normalized).filter((v): v is string => v !== undefined);
  while (topics.length) {
    const topic = topics.pop()!;
    const nodeIDs = aliases(topic);
    if (nodeIDs.includes(id)) {
      const sourceIDs = sourcesFor(topic).map(s => normalized(s.extras?.aexusExcerptID));
      return rows.find(c => c.sourceNodeID && nodeIDs.includes(normalized(c.sourceNodeID)!))
        ?? rows.find(c => c.sourceExcerptID && sourceIDs.includes(normalized(c.sourceExcerptID)));
    }
    topics.push(...topic.children);
  }
}

export function StudyCards(props: Props) {
  const db=useAexusStore(s=>s.dbPath);
  return <StudyCardHost key={JSON.stringify([db,props.studyId,props.target,props.requestId])} {...props}/>;
}

function StudyCardHost(props:Props) {
  const t=useText(),session=studySession(props.studyId),db=useAexusStore(s=>s.dbPath);
  const state=useSyncExternalStore(session.subscribe,session.snapshot);
  const [focus,setFocus]=useState(props.target),[attempt,setAttempt]=useState(0);
  useEffect(()=>{if(!session.snapshot().book)void session.load();},[session,attempt]);
  const resolved=state.book?locateCard(state.book,focus):undefined;
  if(!state.book)return <aside className="study-side study-cards" aria-label={t("卡片编辑器","Card editor")}>
    <p role={state.error?"alert":"status"}>{state.error||t("正在读取卡片…","Loading card…")}</p>
    {state.error&&<button onClick={()=>setAttempt(n=>n+1)}>{t("重试","Retry")}</button>}
    <button onClick={props.close}>{t("关闭","Close")}</button></aside>;
  const orphaned=orphanedRichDrafts(db,props.studyId,state.book),removed=orphaned.find(o=>o.id===focus);
  if(removed)return <aside className="study-side study-cards" aria-label={t("卡片草稿","Card draft")}>
    <strong>{t("原节点已移除，草稿保留在此窗口","The topic was removed. Its draft is kept in this window.")}</strong>
    <textarea aria-label={t("未保存的内容","Unsaved content")} readOnly value={removed.text}/>
    <button onClick={()=>{keepRichDraft(removed.key,{blocks:{},composer:"",kind:"plainText"});setFocus(undefined);setAttempt(n=>n+1);}}>{t("放弃草稿","Discard draft")}</button>
    <button onClick={props.close}>{t("保留草稿并关闭","Keep draft and close")}</button></aside>;
  if(resolved)return <StudyCardRich key={resolved.topic.id} study={props.studyId} node={resolved.topic.id}
    requestId={props.requestId} colorRevision={props.colorRevision} close={props.close} goTo={props.goTo} flush={props.flush} select={setFocus} beginCardTitleEdit={props.beginCardTitleEdit} getFocusBranchId={props.getFocusBranchId} orphaned={orphaned.map(o=>o.id)}/>;
  return <FlashcardTextEditor {...props} target={focus}/>;
}

function FlashcardTextEditor({ studyId, target, requestId, close, goTo, flush, colorRevision }: Props) {
  const t = useText();
  const db = useAexusStore(s => s.dbPath);
  const study = JSON.stringify([db, studyId]);
  const [cards, setCards] = useState<Flashcard[]>([]);
  const [selected, setSelected] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(true);
  const [serial, setSerial] = useState(0);
  const titleInput = useRef<HTMLInputElement>(null);
  const [resolved, setResolved] = useState<{id: string; cardId?: string; error?: string} | null>(null);
  const activeRequest = useRef<string | null>(null);
  const completed = useRef<string | null>(null);
  const lock = useRef(false);
  const generation = useRef(0);
  useSyncExternalStore(subscribe, snapshot);
  const recovered = [...drafts.values()].filter(d => d.study === study);
  const card = cards.find(c => c.id === selected);
  const key = JSON.stringify([study, selected]);
  const draft = drafts.get(key);
  const text = draft?.text ?? (card && textOf(card));
  const modeConflict = !!card && !!draft && draft.questionMode !== card.questionMode;
  const conflicts = card && draft ? fields.filter(f => draft.base[f] !== draft.text[f] && card[f] !== draft.base[f] && card[f] !== draft.text[f]) : [];
  const labels: Record<Field, string> = {
    frontTitle: t("标题", "Title"), frontPrompt: t("正面", "Front"), backContent: t("背面", "Back"), clozeMarkup: t("挖空", "Cloze"),
  };

  useEffect(() => {
    const id = requestId || null;
    activeRequest.current = id;
    return () => {
      activeRequest.current = null;
      // React StrictMode reinstalls this effect immediately for the same request.
      if (id && completed.current !== id) queueMicrotask(() => {
        if (activeRequest.current !== id && completed.current !== id) {
          finishPresentation({ id }, false, "Card editor closed or superseded");
        }
      });
    };
  }, [requestId]);

  useEffect(() => {
    const session = ++generation.current;
    setLoading(true);
    setError("");
    setResolved(null);
    api.listFlashcards(studyId).then(async rows => {
      if (session !== generation.current) return;
      for (const draft of drafts.values()) {
        if (draft.study!==study) continue;
        const row=rows.find(c=>c.id===draft.id);
        if (row) reconcileDraft(JSON.stringify([study,row.id]),row);
      }
      setCards(rows);
      const hit = target ? await resolveTarget(studyId, target, rows) : undefined;
      if (session !== generation.current) return;
      const parked = [...drafts.values()].filter(d => d.study === study);
      const missing = t("当前节点没有关联卡片", "No card is linked to this topic");
      if (target && !hit && !parked.some(d => d.id === target)) setError(missing);
      if (requestId) setResolved({id:requestId, cardId:hit?.id, error:!hit ? missing : undefined});
      setSelected(prev => hit?.id ?? (target ? parked.find(d => d.id === target)?.id ?? "" :
        rows.some(c => c.id === prev) || parked.some(d => d.id === prev) ? prev : parked[0]?.id ?? rows[0]?.id ?? ""));
    }).catch(err => {
      if (session !== generation.current) return;
      setError(String(err));
      if (requestId) setResolved({id:requestId, error:String(err)});
    })
      .finally(() => { if (session === generation.current) setLoading(false); });
    return () => { generation.current++; };
  }, [study, studyId, target, requestId, serial, t]);

  useEffect(() => {
    if (!requestId || resolved?.id !== requestId || loading || completed.current === requestId) return;
    const applied = !!resolved.cardId && card?.id === resolved.cardId && selected === resolved.cardId
      && titleInput.current?.dataset.cardId === resolved.cardId;
    completed.current = requestId;
    finishPresentation({id:requestId}, applied, applied ? undefined : resolved.error ?? "Card editor target did not mount");
  }, [requestId, resolved, loading, selected, card]);

  useEffect(()=>{
    if(!colorRevision || loading)return;
    let live=true;
    // Refresh only the persisted colors. Selection, editor focus and revisioned text
    // drafts belong to this editor and stay attached to the same card.
    api.listFlashcards(studyId).then(rows=>{
      if(!live)return;
      const colors=new Map(rows.filter(row=>row.studySetID===studyId).map(row=>[row.id,row.colorIndex]));
      setCards(previous=>previous.map(row=>{
        const color=colors.get(row.id);
        return color===undefined || row.colorIndex===color ? row : {...row,colorIndex:color};
      }));
    }).catch(reason=>{if(live)setError(String(reason));});
    return()=>{live=false;};
  },[studyId,colorRevision,loading]);

  function edit(field: Field, value: string) {
    if (!text || (!card && !draft)) return;
    const previous = drafts.get(key);
    const base = previous?.base ?? textOf(card!);
    const next = { ...base, ...previous?.text, [field]: value };
    remember(key, { id: selected, study, base, text: next, questionMode: previous?.questionMode ?? card!.questionMode });
  }

  function resolve(field: Field, keepMine: boolean) {
    if (!card || !draft) return;
    const base = { ...draft.base, [field]: card[field] };
    remember(key, { ...draft, base, text: keepMine ? draft.text : { ...draft.text, [field]: card[field] } });
    setError("");
  }

  async function persist() {
    if (!draft) return true;
    if (!card || modeConflict || lock.current || conflicts.length) return false;
    const session = generation.current;
    const original = { ...card, ...draft.base, questionMode:draft.questionMode };
    const {expected,changes} = flashcardChanges(original, { ...original, ...draft.text });
    lock.current = true;
    setBusy(true);
    try {
      const updated = await api.patchFlashcardText(selected, expected, changes);
      if (drafts.get(key) === draft) remember(key);
      if (generation.current !== session) return false;
      setCards(rows => rows.map(c => c.id === updated.id ? updated : c));
      setError("");
      return true;
    } catch (err) {
      if (generation.current === session) {
        setError(String(err));
        try {
          const rows = await api.listFlashcards(studyId);
          if (generation.current === session) {
            setCards(rows);
            const latest = rows.find(c => c.id === selected);
            if (latest && drafts.get(key) === draft) reconcileDraft(key,latest);
          }
        } catch { /* The original save error remains visible and the draft is retained. */ }
      }
      return false;
    } finally { lock.current = false; setBusy(false); }
  }
  async function sync() {
    if (lock.current || recovered.length) return;
    lock.current = true;
    setBusy(true);
    try {
      if (await flush()) { await api.syncStudyFlashcards(studyId); setSerial(v => v + 1); }
    } catch (err) { setError(String(err)); }
    finally { lock.current = false; setBusy(false); }
  }

  const orphaned = recovered.filter(d => !cards.some(c => c.id === d.id));
  return <aside className="study-side study-cards" aria-label={t("卡片编辑器", "Card editor")}>
    <header><strong>{t("卡片", "Cards")} · {cards.length}</strong>
      <button title={t("同步脑图卡片", "Sync cards from map")} aria-label={t("同步脑图卡片", "Sync cards from map")} disabled={busy || loading || recovered.length > 0} onClick={() => void sync()}><RotateCw size={14}/></button>
      <button title={t("关闭", "Close")} aria-label={t("关闭", "Close")} disabled={busy} onClick={async () => { if (await persist()) close(); }}><X size={15}/></button>
    </header>
    {(error || modeConflict) && <p role="alert">{modeConflict ? t("题型已变更。请先复制草稿，再放弃草稿并按新题型编辑。","The question type changed. Copy your draft before discarding it and editing the new question.") : error} <button disabled={busy} onClick={() => setSerial(v => v + 1)}>{t("重新读取", "Reload")}</button></p>}
    {loading ? <p>{t("正在载入卡片…","Loading cards…")}</p> : !cards.length && !orphaned.length ? <p>{t("此学习集还没有卡片。可先创建摘录，再同步脑图卡片。","Create an excerpt and sync the map to add cards to this study set.")}</p> : <>
      <AxSelect
        size="sm"
        className="study-cards-select"
        aria-label={t("选择卡片","Select a card")}
        value={selected}
        disabled={busy}
        options={[
          ...(!selected ? [{ value: "", label: t("选择卡片","Select a card") }] : []),
          ...cards.map(c => ({ value: c.id, label: (c.frontTitle || c.frontPrompt) + (recovered.some(d => d.id === c.id) ? " •" : "") })),
          ...orphaned.map(d => ({ value: d.id, label: `${d.text.frontTitle || d.text.frontPrompt} · ${t("草稿", "Draft")}` })),
        ]}
        onChange={v => { setSelected(v); setError(""); }}
      />
      {text && <>
        {fields.filter(f => f !== "clozeMarkup" || (draft?.questionMode ?? card?.questionMode) === "cloze").map(field =>
          <label key={field}>{labels[field]}
            {field === "frontTitle" ? <input ref={titleInput} data-card-id={card?.id} value={text[field]} disabled={busy} onChange={e => edit(field,e.target.value)}/>
              : <textarea value={text[field]} disabled={busy} onChange={e => edit(field,e.target.value)}/>}
          </label>)}
        {draft && !card && <p>{t("原卡片已移除，可复制草稿。", "The original card was removed. You can copy the draft.")}</p>}
        {card && !modeConflict && conflicts.map(field => <div key={field}>
          <p>{labels[field]} · {t("资料库中的新值", "New library value")}</p><blockquote>{card[field]}</blockquote>
          <button onClick={() => resolve(field,false)}>{t("采用资料库值", "Use library value")}</button>
          <button onClick={() => resolve(field,true)}>{t("保留我的修改", "Keep my edit")}</button>
        </div>)}
        {draft && <p role="status">{t("未保存的草稿将在本窗口内保留。", "Unsaved edits are kept in this window.")}</p>}
        {draft && <button disabled={busy} onClick={async () => {
          try { await navigator.clipboard.writeText(fields.filter(f => text[f]).map(f => text[f]).join("\n\n")); }
          catch (err) { setError(String(err)); }
        }}><Copy size={14}/>{t("复制草稿","Copy draft")}</button>}
        <button className="study-cards-primary" disabled={!draft || !card || busy || modeConflict || conflicts.length > 0} onClick={() => void persist()}>{t("保存卡片","Save card")}</button>
        {draft && <button disabled={busy} onClick={close}>{t("保留草稿并关闭", "Keep draft and close")}</button>}
        {draft && <button disabled={busy} onClick={() => { remember(key); setError(""); if (!card) setSelected(cards[0]?.id ?? ""); }}>{t("放弃草稿", "Discard draft")}</button>}
        {card?.documentID && <button onClick={() => goTo(card.documentID!, card.pageIndex ?? 0, card.sourceExcerptID ?? undefined)}><ArrowUpRight size={14}/>{t("返回原文","Open source")}</button>}
      </>}
    </>}
  </aside>;
}
