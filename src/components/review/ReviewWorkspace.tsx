import React, { useEffect, useMemo, useRef, useState } from "react";
import {
  BarChart3,
  BookOpen,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  ExternalLink,
  List,
  MessageSquare,
  MoreHorizontal,
  PenLine,
  PenTool,
  RotateCcw,
  Star,
  Volume2,
  X,
} from "lucide-react";
import katex from "katex";
import { marked } from "marked";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { MindMapCanvas } from "../mindmap/MindMapCanvas";
import { ThemePopover } from "../common/ThemePopover";
import type {
  Flashcard,
  PdfRenderedTile,
  ReviewSchedulePreview,
  ReviewStats,
  Sheet,
  SheetLayout,
} from "../../types/aexus";

interface Props {
  studySetId?: string | null;
}

export const ReviewWorkspace: React.FC<Props> = ({ studySetId }) => {
  const { setRoute, documents, studySets, theme, showToast, platform } = useAexusStore();
  const [cards, setCards] = useState<Flashcard[]>([]);
  const [idx, setIdx] = useState(0);
  const [previews, setPreviews] = useState<ReviewSchedulePreview[]>([]);
  const [stats, setStats] = useState<ReviewStats | null>(null);
  const [revealed, setRevealed] = useState(false);
  const [revealedClozeCount, setRevealedClozeCount] = useState(0);
  const [perspective, setPerspective] = useState<"card" | "mindmap" | "document" | "dual">("document");
  const [showStatsModal, setShowStatsModal] = useState(false);
  const [showScratchpad, setShowScratchpad] = useState(false);
  const [showThemeMenu, setShowThemeMenu] = useState(false);
  const [sourceTile, setSourceTile] = useState<PdfRenderedTile | null>(null);
  const [sourceTextHtml, setSourceTextHtml] = useState<string>("");
  const [sourceImgSrc, setSourceImgSrc] = useState<string>("");
  const [sourcePage, setSourcePage] = useState(0);
  const [sourceZoom, setSourceZoom] = useState(1.0);
  const [reviewSheet, setReviewSheet] = useState<Sheet | null>(null);
  const [reviewLayout, setReviewLayout] = useState<SheetLayout | null>(null);
  const [sessionDone, setSessionDone] = useState(false);
  const [ratedInSession, setRatedInSession] = useState(0);
  const scratchRef = useRef<HTMLCanvasElement>(null);
  const drawingRef = useRef(false);
  const isDark = theme === "darkBlack" || theme === "softGray";

  const loadQueue = async (preferDueOnly = true) => {
    const [dueCards, allCards, st] = await Promise.all([
      api.listFlashcards(studySetId ?? null, true),
      api.listFlashcards(studySetId ?? null, false),
      api.getReviewStats(studySetId ?? null),
    ]);
    const queue = preferDueOnly && dueCards.length > 0 ? dueCards : allCards;
    setCards(queue);
    setStats(st);
    setIdx(0);
    setRevealed(false);
    setRevealedClozeCount(0);
    setSessionDone(false);
    setRatedInSession(0);
  };

  useEffect(() => {
    loadQueue(true);
  }, [studySetId]);

  const currentCard = cards[idx] ?? null;
  const sourceDoc = useMemo(
    () => (currentCard?.documentID ? documents.find((d) => d.id === currentCard.documentID) ?? null : null),
    [currentCard, documents]
  );
  const activeStudy = useMemo(
    () => studySets.find((s) => s.id === (studySetId ?? currentCard?.studySetID)) ?? null,
    [studySets, studySetId, currentCard]
  );

  // Fetch live 4-grade FSRS v5 / SM-2 previews
  useEffect(() => {
    if (!currentCard) {
      setPreviews([]);
      return;
    }
    api.previewFlashcardRatings(currentCard.id).then(setPreviews).catch(() => {});
    const p = currentCard.pageIndex ?? 0;
    setSourcePage(p);
  }, [currentCard?.id]);

  // Render right-hand Original Source Document preview (PDF via PDFium, Markdown/KaTeX, EPUB, Image)
  useEffect(() => {
    setSourceTile(null);
    setSourceTextHtml("");
    setSourceImgSrc("");
    if (!sourceDoc) return;
    let cancelled = false;
    if (sourceDoc.format === "pdf") {
      api
        .renderPdfPage(sourceDoc.id, sourcePage, 1.0, theme)
        .then((t) => {
          if (!cancelled) setSourceTile(t);
        })
        .catch(() => {});
    } else if (sourceDoc.format === "markdown") {
      api
        .getMarkdownContent(sourceDoc.id)
        .then((md) => {
          if (!cancelled) setSourceTextHtml(marked.parse(md) as string);
        })
        .catch(() => {});
    } else if (sourceDoc.format === "epub") {
      api
        .getEpubContent(sourceDoc.id)
        .then((ep) => {
          const ch = ep.chapters[Math.min(sourcePage, Math.max(0, ep.chapters.length - 1))];
          if (!cancelled) setSourceTextHtml(ch?.html ?? "");
        })
        .catch(() => {});
    } else if (sourceDoc.format === "image") {
      api
        .readMediaBase64(sourceDoc.filePath)
        .then((src) => {
          if (!cancelled) setSourceImgSrc(src);
        })
        .catch(() => {});
    }
    return () => {
      cancelled = true;
    };
  }, [sourceDoc?.id, sourceDoc?.format, sourcePage, theme]);

  // Load live MindMap workbook for "mindmap" and "dual" perspectives
  useEffect(() => {
    const targetStudyId = currentCard?.studySetID ?? studySetId;
    if (!targetStudyId || (perspective !== "mindmap" && perspective !== "dual")) {
      return;
    }
    let cancelled = false;
    api
      .getStudyWorkbook(targetStudyId)
      .then(async (env) => {
        const sh = env.workbook.sheets[0] ?? null;
        if (!sh || cancelled) return;
        setReviewSheet(sh);
        const lay = await api.computeMindmapLayout(sh, isDark);
        if (!cancelled) setReviewLayout(lay);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [currentCard?.studySetID, studySetId, perspective, isDark]);

  const handleRate = async (rating: 1 | 2 | 3 | 4) => {
    if (!currentCard || sessionDone) return;
    try {
      const res = await api.rateFlashcard(currentCard.id, rating, 1500);
      showToast(`已记录评分 · 下次复习：${res.formattedInterval}`);
      const [st, refreshedCards] = await Promise.all([
        api.getReviewStats(studySetId ?? null),
        api.listFlashcards(studySetId ?? null, false),
      ]);
      setStats(st);
      const updatedMap = new Map(refreshedCards.map((c) => [c.id, c]));
      setCards((prev) => prev.map((c) => updatedMap.get(c.id) ?? c));
      setRatedInSession((n) => n + 1);
      if (idx + 1 < cards.length) {
        setIdx(idx + 1);
      } else {
        setSessionDone(true);
      }
      setRevealed(false);
      setRevealedClozeCount(0);
    } catch (e) {
      showToast(`评分失败：${String(e)}`);
    }
  };

  const countClozes = (raw: string) => (raw.match(/\{\{[cC]\d+::[^{}]+?\}\}/g) ?? []).length;

  const handleRevealStep = () => {
    if (!currentCard) return;
    const totalClozes = countClozes(currentCard.clozeMarkup || currentCard.frontPrompt);
    if (totalClozes > 1 && revealedClozeCount + 1 < totalClozes) {
      setRevealedClozeCount((c) => c + 1);
    } else {
      setRevealedClozeCount(Math.max(totalClozes, 1));
      setRevealed(true);
    }
  };

  const handleSpeak = () => {
    if (!currentCard || !("speechSynthesis" in window)) return;
    window.speechSynthesis.cancel();
    const utter = new SpeechSynthesisUtterance(`${currentCard.frontTitle}。${currentCard.frontPrompt}`);
    utter.lang = "zh-CN";
    window.speechSynthesis.speak(utter);
  };

  // Keyboard shortcuts: Space reveal, 1/2/3/4 FSRS grade
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if ((e.target as HTMLElement)?.tagName === "INPUT" || (e.target as HTMLElement)?.tagName === "TEXTAREA") return;
      if (e.code === "Space") {
        e.preventDefault();
        handleRevealStep();
      } else if (e.key === "1") handleRate(1);
      else if (e.key === "2") handleRate(2);
      else if (e.key === "3") handleRate(3);
      else if (e.key === "4") handleRate(4);
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  const renderRichPrompt = (raw: string) => {
    let clozeSeq = 0;
    let html = raw
      .replace(/\{\{[cC]\d+::([^{}:]+?)(?:::([^{}]+?))?\}\}/g, (_, ans, hint) => {
        clozeSeq += 1;
        if (revealed || clozeSeq <= revealedClozeCount) {
          return `<span class="cloze-revealed">${ans}</span>`;
        }
        return `<span class="cloze-hidden">[${hint || `填空 ${clozeSeq} · 按空格揭示`}]</span>`;
      })
      .replace(/\$\$([\s\S]+?)\$\$/g, (_, tex) => {
        try {
          return katex.renderToString(tex.trim(), { displayMode: true, throwOnError: false });
        } catch {
          return tex;
        }
      })
      .replace(/\$([^$\n]+?)\$/g, (_, tex) => {
        try {
          return katex.renderToString(tex.trim(), { displayMode: false, throwOnError: false });
        } catch {
          return tex;
        }
      });
    return html.replace(/\n/g, "<br/>");
  };

  const ratingButtons: { grade: 1 | 2 | 3 | 4; label: string; bg: string }[] = [
    { grade: 1, label: "重来", bg: "#E54D4D" },
    { grade: 2, label: "困难", bg: "#F0922B" },
    { grade: 3, label: "良好", bg: "#3BB273" },
    { grade: 4, label: "简单", bg: "#3B82F6" },
  ];

  return (
    <div
      style={{ display: "flex", flexDirection: "column", width: "100%", height: "100%", background: "var(--window-bg)" }}
      onClick={() => showThemeMenu && setShowThemeMenu(false)}
    >
      {showThemeMenu && <ThemePopover onClose={() => setShowThemeMenu(false)} />}
      {/* Two-Tier Native Review Top Bar (28px title drag rail + 32px control bar, exact 1:1 with review-fsrs.png) */}
      <header
        style={{
          background: "var(--toolbar-bg)",
          borderBottom: "0.5px solid var(--divider)",
          flexShrink: 0,
        }}
      >
        <div
          data-tauri-drag-region
          style={{
            height: platform === "macos" ? 28 : 22,
            display: "flex",
            alignItems: "center",
            justifyContent: "center",
            fontSize: 11.5,
            fontWeight: 500,
            color: "var(--secondary-text)",
            fontVariantNumeric: "tabular-nums",
          }}
        >
          复习 · {cards.length > 0 ? `${idx + 1} / ${cards.length}` : "0 / 0"}
        </div>
        <div
          data-tauri-drag-region
          style={{
            height: 32,
            padding: "0 12px",
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 6, width: 160 }}>
            <button
              className="icon-btn"
              style={{ gap: 3, fontSize: 12.5, fontWeight: 500, padding: "0 6px", height: 26, color: "var(--primary-text)" }}
              onClick={() =>
                studySetId
                  ? setRoute({ kind: "study", studySetId })
                  : setRoute({ kind: "library", section: "review" })
              }
            >
              <ChevronLeft size={14} strokeWidth={1.7} /> 复习
            </button>
            <button
              className="icon-btn"
              style={{ width: 26, height: 26 }}
              title="卡组与队列统计"
              onClick={() => setShowStatsModal(true)}
            >
              <List size={14.5} strokeWidth={1.55} />
            </button>
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: 4, fontSize: 13, fontWeight: 500, color: "var(--primary-text)" }}>
            <span>{activeStudy?.title ?? "全部到期卡组"}</span>
            <ChevronDown size={11} color="var(--secondary-text)" />
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: 4, width: 160, justifyContent: "flex-end" }}>
            <button className="icon-btn" style={{ width: 26, height: 26 }} title="本地语音朗读" onClick={handleSpeak}>
              <Volume2 size={14.5} strokeWidth={1.55} />
            </button>
            <button
              className={`icon-btn ${showScratchpad ? "active" : ""}`}
              style={{ width: 26, height: 26 }}
              title="草稿纸手写演算"
              onClick={() => setShowScratchpad((v) => !v)}
            >
              <PenTool size={14} strokeWidth={1.55} />
            </button>
            <button
              className="icon-btn"
              style={{
                width: 26,
                height: 26,
                borderRadius: 6,
                background: perspective === "document" || perspective === "dual" ? "var(--selection-fill)" : "transparent",
                color: perspective === "document" || perspective === "dual" ? "var(--accent)" : "var(--secondary-text)",
              }}
              title="开关右侧原文对照抽屉"
              onClick={() => setPerspective((p) => (p === "document" || p === "dual" ? "card" : "document"))}
            >
              <BookOpen size={14} strokeWidth={1.55} />
            </button>
            <button
              className="icon-btn"
              style={{ width: 26, height: 26 }}
              title="年度复习热力图与记忆统计"
              onClick={() => setShowStatsModal(true)}
            >
              <BarChart3 size={14.5} strokeWidth={1.55} />
            </button>
            <button
              className="icon-btn"
              style={{ width: 26, height: 26 }}
              title="护眼主题与设置"
              onClick={(e) => {
                e.stopPropagation();
                setShowThemeMenu((v) => !v);
              }}
            >
              <MoreHorizontal size={15} strokeWidth={1.55} />
            </button>
          </div>
        </div>
      </header>

      {/* Main Review Body: Left Card Stage + Right Source Document Context */}
      <div style={{ flex: 1, display: "flex", minHeight: 0, overflow: "hidden" }}>
        {/* Left: Perspective Switcher + Card + 4 FSRS Buttons */}
        <div style={{ flex: 1, display: "flex", flexDirection: "column", padding: "14px 36px 22px", minWidth: 0 }}>
          {/* Centered 4-Perspective Switcher: 卡片 | 脑图 | 文档 | 双栏 */}
          <div style={{ display: "flex", justifyContent: "center", marginBottom: 14 }}>
            <div className="segmented">
              {(
                [
                  ["card", "卡片"],
                  ["mindmap", "脑图"],
                  ["document", "文档"],
                  ["dual", "双栏"],
                ] as const
              ).map(([k, label]) => (
                <button
                  key={k}
                  className={perspective === k ? "active" : ""}
                  style={{ minWidth: 64 }}
                  onClick={() => setPerspective(k)}
                >
                  {label}
                </button>
              ))}
            </div>
          </div>

          {/* Flashcard Main Sheet */}
          {sessionDone ? (
            <div
              style={{
                flex: 1,
                background: "var(--card-elevated)",
                border: "1px solid var(--card-border)",
                borderRadius: 12,
                boxShadow: "var(--shadow-card)",
                display: "flex",
                flexDirection: "column",
                alignItems: "center",
                justifyContent: "center",
                gap: 12,
                padding: 32,
              }}
            >
              <div style={{ fontSize: 20, fontWeight: 700 }}>本轮 FSRS 复习已完成</div>
              <div style={{ fontSize: 13.5, color: "var(--secondary-text)" }}>
                本轮共完成 {ratedInSession} 次回忆校准 · 平均稳定性 S = {stats?.averageStability.toFixed(1) ?? "0.0"} 天
              </div>
              <div style={{ display: "flex", gap: 10, marginTop: 8 }}>
                <button className="pill-btn primary" onClick={() => loadQueue(false)}>
                  <RotateCcw size={13} /> 再复习全部卡片
                </button>
                <button className="pill-btn subtle" onClick={() => setShowStatsModal(true)}>
                  查看 365 天热力图
                </button>
              </div>
            </div>
          ) : currentCard ? (
            <div
              onClick={handleRevealStep}
              style={{
                flex: 1,
                background: "var(--card-elevated)",
                border: "0.5px solid var(--card-border)",
                borderRadius: 6,
                boxShadow: "var(--shadow-card)",
                padding: "14px 26px 20px",
                display: "flex",
                flexDirection: "column",
                cursor: "pointer",
                overflowY: "auto",
              }}
            >
              <div style={{ height: 34, display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 10 }}>
                <button
                  className="icon-btn"
                  style={{ width: 28, height: 28 }}
                  title={currentCard.isStarred ? "取消星标" : "标记重点星标"}
                  onClick={async (e) => {
                    e.stopPropagation();
                    const updated = await api.updateFlashcard({
                      ...currentCard,
                      isStarred: !currentCard.isStarred,
                    });
                    setCards((prev) => prev.map((c) => (c.id === updated.id ? updated : c)));
                  }}
                >
                  <Star
                    size={15}
                    fill={currentCard.isStarred ? "#F0922B" : "none"}
                    color={currentCard.isStarred ? "#F0922B" : "var(--secondary-text)"}
                  />
                </button>
                <button
                  className="icon-btn"
                  style={{ width: 28, height: 28 }}
                  title={`稳定性 S = ${currentCard.stability.toFixed(1)}d · 难度 D = ${currentCard.difficulty.toFixed(1)} · 复习 ${currentCard.reps} 次`}
                  onClick={(e) => {
                    e.stopPropagation();
                    setShowScratchpad((v) => !v);
                  }}
                >
                  <PenLine size={14.5} color="var(--secondary-text)" />
                </button>
              </div>

              <h2 style={{ fontSize: 18, fontWeight: 600, marginBottom: 14, color: "var(--primary-text)" }}>{currentCard.frontTitle}</h2>

              <div
                style={{ fontSize: 15, lineHeight: 1.75, marginBottom: 16 }}
                dangerouslySetInnerHTML={{
                  __html: renderRichPrompt(currentCard.clozeMarkup || currentCard.frontPrompt),
                }}
              />

              <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginTop: 4 }}>
                <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
                  {currentCard.tags.map((t) => (
                    <span key={t} style={{ fontSize: 12, color: "var(--accent)", fontWeight: 500 }}>
                      #{t}
                    </span>
                  ))}
                </div>
                <span style={{ display: "inline-flex", alignItems: "center", gap: 4, fontSize: 11.5, color: "var(--muted-text)" }}>
                  <MessageSquare size={12} /> 批注
                </span>
              </div>

              {revealed && currentCard.backContent && currentCard.backContent !== currentCard.frontPrompt && (
                <div
                  style={{
                    marginTop: 14,
                    paddingTop: 14,
                    borderTop: "1px dashed var(--divider)",
                    fontSize: 14,
                    color: "var(--secondary-text)",
                    lineHeight: 1.7,
                  }}
                  dangerouslySetInnerHTML={{ __html: renderRichPrompt(currentCard.backContent) }}
                />
              )}

              <div style={{ marginTop: "auto", paddingTop: 16, display: "flex", justifyContent: "flex-end", alignItems: "center" }}>
                {!revealed && (
                  <span style={{ fontSize: 11.5, color: "var(--muted-text)" }}>点击卡片或按 Space 揭示答案</span>
                )}
              </div>
            </div>
          ) : (
            <div
              style={{
                flex: 1,
                display: "flex",
                flexDirection: "column",
                alignItems: "center",
                justifyContent: "center",
                color: "var(--muted-text)",
              }}
            >
              <div style={{ fontSize: 16, fontWeight: 600, marginBottom: 8 }}>当前卡组暂无复习卡片</div>
              <button className="pill-btn primary" onClick={() => setRoute({ kind: "library", section: "studySets" })}>
                前往学习集生成卡片
              </button>
            </div>
          )}

          {/* Bottom 4 Equal-Width Colored FSRS Rating Buttons (exact 34px/6px match with review-fsrs.png) */}
          {currentCard && !sessionDone && (
            <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 10, marginTop: 14 }}>
              {ratingButtons.map((btn, i) => {
                const preview = previews[i];
                return (
                  <button
                    key={btn.grade}
                    onClick={() => handleRate(btn.grade)}
                    style={{
                      height: 36,
                      borderRadius: 6,
                      background: btn.bg,
                      color: "#FFFFFF",
                      fontWeight: 500,
                      fontSize: 13,
                      display: "flex",
                      alignItems: "center",
                      justifyContent: "center",
                      gap: 6,
                    }}
                  >
                    <kbd
                      style={{
                        fontSize: 10.5,
                        padding: "0px 4px",
                        borderRadius: 3,
                        background: "rgba(255,255,255,0.22)",
                      }}
                    >
                      {btn.grade}
                    </kbd>
                    <span>{btn.label}</span>
                    <span style={{ fontWeight: 400, opacity: 0.92 }}>
                      {preview?.formattedInterval ?? ""}
                    </span>
                  </button>
                );
              })}
            </div>
          )}
        </div>

        {/* MindMap Context Drawer for "mindmap" & "dual" perspectives */}
        {(perspective === "mindmap" || perspective === "dual") && reviewSheet && reviewLayout && (
          <aside
            style={{
              width: perspective === "dual" ? 320 : 420,
              background: "var(--canvas-bg)",
              borderLeft: "1px solid var(--divider)",
              display: "flex",
              flexDirection: "column",
              flexShrink: 0,
            }}
          >
            <div
              style={{
                height: 36,
                padding: "0 12px",
                borderBottom: "1px solid var(--divider)",
                background: "var(--sidebar-bg)",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                fontSize: 12.5,
                fontWeight: 600,
              }}
            >
              <span>脑图知识脉络</span>
              <button className="icon-btn" onClick={() => setPerspective("card")}>
                <X size={14} />
              </button>
            </div>
            <div style={{ flex: 1, minHeight: 0 }}>
              <MindMapCanvas
                sheet={reviewSheet}
                layout={reviewLayout}
                selectedTopicId={currentCard?.sourceNodeID ?? reviewSheet.root.id}
                isDark={isDark}
                onSelectTopic={() => {}}
                onToggleCollapse={() => {}}
                onRenameTopic={() => {}}
                showGrid={false}
              />
            </div>
          </aside>
        )}

        {/* Right Drawer: Original Document Reference (320px, exact 1:1 match with review-fsrs.png) */}
        {(perspective === "document" || perspective === "dual") && sourceDoc && (
          <aside
            style={{
              width: 320,
              background: "var(--sidebar-bg)",
              borderLeft: "0.5px solid var(--divider)",
              display: "flex",
              flexDirection: "column",
              flexShrink: 0,
            }}
          >
            <div
              style={{
                height: 34,
                padding: "0 12px",
                borderBottom: "0.5px solid var(--divider)",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                fontSize: 12.5,
                fontWeight: 500,
              }}
            >
              <span>原文对照</span>
              <div style={{ display: "flex", gap: 4 }}>
                <button
                  className="icon-btn"
                  title="打开完整原书"
                  onClick={() =>
                    setRoute({
                      kind: "study",
                      studySetId: currentCard?.studySetID ?? activeStudy?.id ?? "",
                      initialDocId: sourceDoc.id,
                      initialPage: sourcePage,
                    })
                  }
                >
                  <ExternalLink size={13} />
                </button>
                <button className="icon-btn" onClick={() => setPerspective("card")}>
                  <X size={14} />
                </button>
              </div>
            </div>

            <div
              style={{
                height: 32,
                padding: "0 10px",
                borderBottom: "1px solid var(--divider)",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                fontSize: 11.5,
                color: "var(--secondary-text)",
              }}
            >
              <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap", maxWidth: 112 }}>
                {sourceDoc.title}
              </span>
              <div style={{ display: "flex", alignItems: "center", gap: 3, flexShrink: 0 }}>
                <button className="icon-btn" onClick={() => setSourcePage((p) => Math.max(0, p - 1))}>
                  <ChevronLeft size={12} />
                </button>
                <span style={{ color: "var(--accent)", fontWeight: 500, whiteSpace: "nowrap" }}>
                  p.{sourcePage + 1}/{sourceDoc.pageCount}
                </span>
                <button
                  className="icon-btn"
                  onClick={() => setSourcePage((p) => Math.min(sourceDoc.pageCount - 1, p + 1))}
                >
                  <ChevronRight size={12} />
                </button>
                <button className="icon-btn" title="缩小原文" onClick={() => setSourceZoom((z) => Math.max(0.7, +(z - 0.15).toFixed(2)))}>
                  −
                </button>
                <button className="icon-btn" style={{ fontSize: 11, padding: "0 4px", whiteSpace: "nowrap" }} title="重置适宽" onClick={() => setSourceZoom(1.0)}>
                  适宽
                </button>
                <button className="icon-btn" title="放大原文" onClick={() => setSourceZoom((z) => Math.min(1.8, +(z + 0.15).toFixed(2)))}>
                  +
                </button>
              </div>
            </div>

            <div style={{ flex: 1, overflow: "auto", padding: 12, background: "var(--reader-backdrop)" }}>
              {sourceTile ? (
                <img
                  src={`data:image/png;base64,${sourceTile.pngBase64}`}
                  alt="原文页"
                  style={{ width: `${Math.round(sourceZoom * 100)}%`, borderRadius: 4, boxShadow: "var(--shadow-paper)", display: "block" }}
                />
              ) : sourceImgSrc ? (
                <img
                  src={sourceImgSrc}
                  alt="原图"
                  style={{ width: "100%", borderRadius: 4, boxShadow: "var(--shadow-paper)" }}
                />
              ) : sourceTextHtml ? (
                <div
                  style={{
                    background: "var(--reader-paper-bg)",
                    color: "var(--primary-text)",
                    borderRadius: 6,
                    padding: 14,
                    fontSize: 13,
                    lineHeight: 1.7,
                    boxShadow: "var(--shadow-paper)",
                  }}
                  dangerouslySetInnerHTML={{ __html: sourceTextHtml }}
                />
              ) : (
                <div style={{ padding: 20, fontSize: 12, color: "var(--muted-text)", textAlign: "center" }}>
                  正在加载原书第 {sourcePage + 1} 页…
                </div>
              )}
            </div>

            <div
              style={{
                height: 34,
                padding: "0 12px",
                borderTop: "1px solid var(--divider)",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                fontSize: 11.5,
              }}
            >
              <span style={{ color: "var(--muted-text)" }}>卡片来自 p.{(currentCard?.pageIndex ?? 0) + 1}</span>
              <button
                style={{ color: "var(--accent)", fontWeight: 500 }}
                onClick={() =>
                  setRoute({
                    kind: "document",
                    documentId: sourceDoc.id,
                    initialPage: sourcePage,
                  })
                }
              >
                查看原书
              </button>
            </div>
          </aside>
        )}
      </div>

      {/* Floating Scratchpad for Handwriting Derivation */}
      {showScratchpad && (
        <div
          style={{
            position: "fixed",
            right: 24,
            bottom: 76,
            width: 340,
            height: 220,
            background: "var(--card-elevated)",
            border: "1px solid var(--card-border)",
            borderRadius: 12,
            boxShadow: "var(--shadow-popover)",
            display: "flex",
            flexDirection: "column",
            zIndex: 500,
          }}
        >
          <div style={{ padding: "6px 10px", borderBottom: "1px solid var(--divider)", display: "flex", justifyContent: "space-between", fontSize: 12, fontWeight: 600 }}>
            <span>复习草稿纸</span>
            <div style={{ display: "flex", gap: 6 }}>
              <button
                style={{ fontSize: 11, color: "var(--accent)" }}
                onClick={() => {
                  const ctx = scratchRef.current?.getContext("2d");
                  if (ctx && scratchRef.current) ctx.clearRect(0, 0, scratchRef.current.width, scratchRef.current.height);
                }}
              >
                清空
              </button>
              <button onClick={() => setShowScratchpad(false)}>
                <X size={13} />
              </button>
            </div>
          </div>
          <canvas
            ref={scratchRef}
            width={680}
            height={372}
            style={{ width: 340, height: 186, cursor: "crosshair" }}
            onMouseDown={(e) => {
              drawingRef.current = true;
              const ctx = scratchRef.current?.getContext("2d");
              const r = scratchRef.current?.getBoundingClientRect();
              if (ctx && r) {
                ctx.strokeStyle = "#458FF4";
                ctx.lineWidth = 3.5;
                ctx.lineCap = "round";
                ctx.beginPath();
                ctx.moveTo((e.clientX - r.left) * 2, (e.clientY - r.top) * 2);
              }
            }}
            onMouseMove={(e) => {
              if (!drawingRef.current) return;
              const ctx = scratchRef.current?.getContext("2d");
              const r = scratchRef.current?.getBoundingClientRect();
              if (ctx && r) {
                ctx.lineTo((e.clientX - r.left) * 2, (e.clientY - r.top) * 2);
                ctx.stroke();
              }
            }}
            onMouseUp={() => (drawingRef.current = false)}
            onMouseLeave={() => (drawingRef.current = false)}
          />
        </div>
      )}

      {/* Modal: 365-Day Review Heatmap & FSRS Statistics */}
      {showStatsModal && stats && (
        <div className="modal-backdrop" onClick={() => setShowStatsModal(false)}>
          <div className="modal-card" style={{ width: 680, padding: 20 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 14 }}>
              <span style={{ fontSize: 15, fontWeight: 700 }}>FSRS v5 记忆曲线与年度复习热力图</span>
              <button className="icon-btn" onClick={() => setShowStatsModal(false)}>
                <X size={15} />
              </button>
            </div>

            <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 10, marginBottom: 16 }}>
              {[
                ["今日已复习", `${stats.reviewedToday} 次`],
                ["记忆保留率", `${(stats.retentionRate * 100).toFixed(1)}%`],
                ["平均稳定性 S", `${stats.averageStability.toFixed(1)} 天`],
                ["连续坚持", `${stats.streakDays} 天`],
              ].map(([k, v]) => (
                <div
                  key={k}
                  style={{
                    padding: 12,
                    borderRadius: 8,
                    background: "var(--subtle-surface)",
                    border: "1px solid var(--divider)",
                  }}
                >
                  <div style={{ fontSize: 11, color: "var(--muted-text)" }}>{k}</div>
                  <div style={{ fontSize: 18, fontWeight: 700, marginTop: 4 }}>{v}</div>
                </div>
              ))}
            </div>

            <div style={{ fontSize: 12, color: "var(--secondary-text)", marginBottom: 8 }}>
              近 365 天复习热力图（总复习 {stats.totalReviews} 次 · 卡片 {stats.totalCards} 张）
            </div>
            <div style={{ display: "grid", gridTemplateColumns: "repeat(53, 1fr)", gap: 3 }}>
              {stats.heatmap.map((d) => {
                const colors = [
                  "var(--subtle-surface)",
                  "#9BE9A8",
                  "#40C463",
                  "#30A14E",
                  "#216E39",
                ];
                return (
                  <div
                    key={d.date}
                    title={`${d.date}: ${d.count} 次复习`}
                    style={{
                      width: "100%",
                      aspectRatio: "1",
                      borderRadius: 2,
                      background: colors[d.level] ?? colors[0],
                    }}
                  />
                );
              })}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};
