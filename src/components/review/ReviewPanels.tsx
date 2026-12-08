import { useEffect, useMemo, useRef, useState, type FormEvent, type ReactNode } from "react";
import { X } from "lucide-react";
import { api } from "../../api/tauri";
import type { Flashcard } from "../../types/aexus";
import { splitClozes, useResource, type Translate } from "./ReviewContent";

export function Panel({ title, children, close, t, surface }: { surface: string; title: string; children: ReactNode; close: () => void; t: Translate }) {
  const pane = useRef<HTMLDivElement>(null);
  const closeRef = useRef(close);
  closeRef.current = close;
  useEffect(() => {
    const previous = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    pane.current?.focus();
    const keyboard = (e: KeyboardEvent) => {
      if (e.isComposing || e.keyCode === 229 || document.querySelector("dialog[open]")) return;
      if (e.key === "Escape") { e.stopPropagation(); closeRef.current(); }
      if (e.key !== "Tab") return;
      const nodes = Array.from(pane.current?.querySelectorAll<HTMLElement>("button:not(:disabled),input:not(:disabled),textarea:not(:disabled),select:not(:disabled),[tabindex='0']") ?? []);
      if (e.shiftKey && (document.activeElement === pane.current || document.activeElement === nodes[0])) { e.preventDefault(); nodes.at(-1)?.focus(); }
      if (!e.shiftKey && document.activeElement === nodes.at(-1)) { e.preventDefault(); nodes[0]?.focus(); }
    };
    document.addEventListener("keydown",keyboard,true);
    return () => { document.removeEventListener("keydown",keyboard,true); if (previous?.isConnected) previous.focus(); };
  }, []);
  return <div className="rv-shade" onPointerDown={e => { if (e.target === e.currentTarget) close(); }}>
    <div data-review-surface={surface} ref={pane} tabIndex={-1} className="rv-panel" role="dialog" aria-modal="true" aria-label={title}><header><strong>{title}</strong><button onClick={close} aria-label={t("关闭","Close")}><X size={16}/></button></header>{children}</div>
  </div>;
}

export function Editor({ card, onSave, t }: { card: Flashcard; onSave: (original: Flashcard, draft: Flashcard) => Promise<void>; t: Translate }) {
  const [original, setOriginal] = useState(card);
  const [title, setTitle] = useState(card.frontTitle);
  const [front, setFront] = useState(card.clozeMarkup || card.frontPrompt);
  const [back, setBack] = useState(card.backContent);
  const [tags, setTags] = useState(card.tags.join(", "));
  const [pending, setPending] = useState(false);
  const latestFront = card.clozeMarkup || card.frontPrompt;
  const originalFront = original.clozeMarkup || original.frontPrompt;
  const hasExternalChange = card.frontTitle !== original.frontTitle || latestFront !== originalFront || card.backContent !== original.backContent || JSON.stringify(card.tags) !== JSON.stringify(original.tags);
  function mergeLatest() {
    if (title === original.frontTitle) setTitle(card.frontTitle);
    if (front === originalFront) setFront(latestFront);
    if (back === original.backContent) setBack(card.backContent);
    if (tags === original.tags.join(", ")) setTags(card.tags.join(", "));
    setOriginal(card);
  }
  async function submit(e: FormEvent) {
    e.preventDefault(); if (!front.trim() || pending) return;
    setPending(true);
    const updated = { ...original, frontTitle: title.trim(), backContent: back, tags: [...new Set(tags.split(/[,，]/).map(s=>s.trim().replace(/^#/,"")).filter(Boolean))] };
    if (front !== (original.clozeMarkup || original.frontPrompt)) {
      const parts = splitClozes(front);
      updated.clozeMarkup = parts.some(p => p.group !== undefined) ? front : "";
      updated.frontPrompt = parts.map(p => p.group === undefined ? p.text : "[" + (p.hint || "…") + "]").join("");
    }
    try { await onSave(original, updated); }
    finally { setPending(false); }
  }
  return <form data-card-id={card.id} onSubmit={submit}><label>{t("标题","Title")}<input value={title} onChange={e => setTitle(e.target.value)} /></label>
    <label>{t("问题 / 挖空","Question / cloze")}<textarea value={front} onChange={e => setFront(e.target.value)} required rows={4}/></label>
    <label>{t("答案","Answer")}<textarea value={back} onChange={e => setBack(e.target.value)} rows={3}/></label>
    <label>{t("标签（逗号分隔）","Tags (comma-separated)")}<input value={tags} onChange={e => setTags(e.target.value)}/></label>
    {hasExternalChange && <details open><summary>{t("卡片在其他位置已被修改","Card changed elsewhere")}</summary><p>{[card.frontTitle,latestFront,card.backContent].join("\n\n")}</p><button type="button" onClick={mergeLatest}>{t("合并最新版本并保留草稿","Merge latest version and keep draft")}</button></details>}
    <button className="rv-primary" disabled={pending || hasExternalChange || !front.trim()}>{t("保存卡片","Save card")}</button></form>;
}

export function Stats({ studyId, t }: { studyId: string | null; t: Translate }) {
  const data = useResource(useMemo(() => () => api.getReviewStats(studyId), [studyId]));
  if (!data?.data) return <p role="status">{data?.error ?? t("正在读取复习日志…","Loading review history…")}</p>;
  const s = data.data;
  return <><dl className="rv-stats">{[
    [t("卡片总数","Cards"),s.totalCards],[t("待复习","Due"),s.dueCards],[t("今日已复习","Today"),s.reviewedToday],
    [t("连续天数","Streak"),s.streakDays],[t("复习次数","Reviews"),s.totalReviews],[t("记忆保持率","Retention"),s.totalReviews ? Math.round(s.retentionRate*100)+"%" : "—"],
    [t("新卡","New"),s.newCards],[t("学习中","Learning"),s.learningCards],[t("复习中","Reviewing"),s.reviewCards],[t("重新学习","Relearning"),s.relearningCards],
  ].map(([k,v]) => <div key={k}><dt>{k}</dt><dd>{v}</dd></div>)}</dl><p>{t("过去一年","Past year")}</p>
  <div className="rv-heat">{s.heatmap.map(d => <i key={d.date} title={d.date + " · " + d.count} style={{ background: d.count ? "color-mix(in srgb,var(--accent) " + (20 + 18*d.level) + "%,var(--card-bg))" : "var(--divider)" }}/>)}</div></>;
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
