import React, { useEffect, useMemo, useRef, useState } from "react";
import {
  ArrowUpDown,
  BarChart3,
  BookOpen,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  ExternalLink,
  Filter,
  FlipHorizontal2,
  List,
  MessageSquare,
  MoreHorizontal,
  Network,
  PenLine,
  PenTool,
  RotateCcw,
  Search,
  Star,
  Undo2,
  Volume2,
  X,
} from "lucide-react";
import { save as saveDialog } from "@tauri-apps/plugin-dialog";
import katex from "katex";
import { marked } from "marked";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { MindMapCanvas } from "../mindmap/MindMapCanvas";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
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

type ReviewSortMode = "due" | "newest" | "random" | "docPosition" | "difficulty" | "title";
type ClozeRevealMode = "hideAllRevealOne" | "hideAllRevealAll" | "hideOneRevealAll";
type ContextTab = "card" | "mindmap" | "document" | "dual";

export const ReviewWorkspace: React.FC<Props> = ({ studySetId }) => {
  const { setRoute, documents, studySets, theme, settings, setSetting, showToast, platform } = useAexusStore();
  const [selectedDeckId, setSelectedDeckId] = useState<string | null>(studySetId ?? null);
  const [allCards, setAllCards] = useState<Flashcard[]>([]);
  const [idx, setIdx] = useState(0);
  const [previews, setPreviews] = useState<ReviewSchedulePreview[]>([]);
  const [stats, setStats] = useState<ReviewStats | null>(null);
  const [revealed, setRevealed] = useState(false);
  const [revealedClozeCount, setRevealedClozeCount] = useState(0);
  const [cramMode, setCramMode] = useState(false);
  const [clozeMode, setClozeMode] = useState<ClozeRevealMode>("hideAllRevealOne");

  // Drawers & Perspective (matches ReviewStudioView.swift & review-fsrs.png)
  const [leftQueueOpen, setLeftQueueOpen] = useState(false);
  const [rightContextOpen, setRightContextOpen] = useState(true);
  const [perspective, setPerspective] = useState<ContextTab>("document");

  // Sort & Filter state
  const [sortMode, setSortMode] = useState<ReviewSortMode>("due");
  const [randomSeed, setRandomSeed] = useState(1);
  const [queueSearch, setQueueSearch] = useState("");
  const [queueChip, setQueueChip] = useState<"all" | "cloze" | "qa" | "starred">("all");
  const [filterStarOnly, setFilterStarOnly] = useState(false);
  const [filterDueOnly, setFilterDueOnly] = useState(false);
  const [filterTag, setFilterTag] = useState<string | null>(null);
  const [filterColor, setFilterColor] = useState<number | null>(null);

  // Popovers & Modals
  const [openMenu, setOpenMenu] = useState<
    null | "deck" | "speech" | "sort" | "filter" | "settings" | "editCard" | "stats"
  >(null);
  const [speechRate, setSpeechRate] = useState(1.0);
  const [isSpeaking, setIsSpeaking] = useState(false);

  // Inline Review Notes (`批注`) & Overlay Scratchpad
  const [addingNote, setAddingNote] = useState(false);
  const [noteDraft, setNoteDraft] = useState("");
  const [sessionNotes, setSessionNotes] = useState<Record<string, string[]>>({});
  const [showScratchpad, setShowScratchpad] = useState(false);
  const [scratchMode, setScratchMode] = useState<"pen" | "type" | "eraser">("pen");
  const [scratchText, setScratchText] = useState("");
  const scratchRef = useRef<HTMLCanvasElement>(null);
  const drawingRef = useRef(false);

  // Card Editor Draft
  const [editTitle, setEditTitle] = useState("");
  const [editPrompt, setEditPrompt] = useState("");
  const [editBack, setEditBack] = useState("");
  const [editTags, setEditTags] = useState("");
  const [editColor, setEditColor] = useState(1);

  // Session progress & Undo stack
  const [sessionDone, setSessionDone] = useState(false);
  const [ratedInSession, setRatedInSession] = useState(0);
  const [undoStack, setUndoStack] = useState<{ card: Flashcard; prevIdx: number }[]>([]);

  // Context Preview state
  const [sourceTile, setSourceTile] = useState<PdfRenderedTile | null>(null);
  const [sourceTextHtml, setSourceTextHtml] = useState<string>("");
  const [sourceImgSrc, setSourceImgSrc] = useState<string>("");
  const [sourcePage, setSourcePage] = useState(0);
  const [sourceZoom, setSourceZoom] = useState(1.0);
  const [reviewSheet, setReviewSheet] = useState<Sheet | null>(null);
  const [reviewLayout, setReviewLayout] = useState<SheetLayout | null>(null);

  const isDark = theme === "darkBlack" || theme === "softGray";
  const algo = settings["review.algorithm"] || "fsrs";
  const retention = Number(settings["review.desired-retention"] || "0.9");

  const loadQueue = async (deckId: string | null = selectedDeckId) => {
    const [fetched, st] = await Promise.all([
      api.listFlashcards(deckId, false),
      api.getReviewStats(deckId),
    ]);
    setAllCards(fetched);
    setStats(st);
    setIdx(0);
    setRevealed(false);
    setRevealedClozeCount(0);
    setSessionDone(false);
    setRatedInSession(0);
    setUndoStack([]);
  };

  useEffect(() => {
    setSelectedDeckId(studySetId ?? null);
    loadQueue(studySetId ?? null);
  }, [studySetId]);

  const allTags = useMemo(() => {
    const s = new Set<string>();
    allCards.forEach((c) => c.tags.forEach((t) => s.add(t)));
    return Array.from(s).sort();
  }, [allCards]);

  const activeFilterCount =
    (filterStarOnly ? 1 : 0) +
    (filterDueOnly ? 1 : 0) +
    (filterTag ? 1 : 0) +
    (filterColor !== null ? 1 : 0);

  const cards = useMemo(() => {
    const now = Date.now();
    let list = allCards.filter((c) => {
      if (filterStarOnly && !c.isStarred) return false;
      if (filterDueOnly && c.dueAt > now) return false;
      if (filterTag && !c.tags.includes(filterTag)) return false;
      if (filterColor !== null && c.colorIndex !== filterColor) return false;
      if (queueChip === "starred" && !c.isStarred) return false;
      if (queueChip === "cloze" && !/\{\{[cC]\d+::/.test(c.clozeMarkup || c.frontPrompt)) return false;
      if (queueChip === "qa" && /\{\{[cC]\d+::/.test(c.clozeMarkup || c.frontPrompt)) return false;
      if (queueSearch.trim()) {
        const q = queueSearch.trim().toLowerCase();
        if (
          !c.frontTitle.toLowerCase().includes(q) &&
          !c.frontPrompt.toLowerCase().includes(q) &&
          !c.tags.some((t) => t.toLowerCase().includes(q))
        ) {
          return false;
        }
      }
      return true;
    });
    const sorted = [...list];
    if (sortMode === "due") sorted.sort((a, b) => a.dueAt - b.dueAt);
    else if (sortMode === "newest") sorted.sort((a, b) => b.dueAt - a.dueAt);
    else if (sortMode === "docPosition") sorted.sort((a, b) => (a.pageIndex ?? 0) - (b.pageIndex ?? 0));
    else if (sortMode === "difficulty") sorted.sort((a, b) => b.difficulty - a.difficulty);
    else if (sortMode === "title") sorted.sort((a, b) => a.frontTitle.localeCompare(b.frontTitle));
    else if (sortMode === "random") {
      sorted.sort((a, b) => {
        const ha = ((a.id.charCodeAt(0) * 31 + randomSeed * 17) % 97) - ((b.id.charCodeAt(0) * 31 + randomSeed * 17) % 97);
        return ha;
      });
    }
    return sorted;
  }, [allCards, filterStarOnly, filterDueOnly, filterTag, filterColor, queueChip, queueSearch, sortMode, randomSeed]);

  const currentCard = cards[Math.min(idx, Math.max(0, cards.length - 1))] ?? null;
  const sourceDoc = useMemo(
    () => (currentCard?.documentID ? documents.find((d) => d.id === currentCard.documentID) ?? null : null),
    [currentCard, documents]
  );
  const activeStudy = useMemo(
    () => studySets.find((s) => s.id === (selectedDeckId ?? currentCard?.studySetID)) ?? null,
    [studySets, selectedDeckId, currentCard]
  );

  useEffect(() => {
    if (!currentCard) {
      setPreviews([]);
      return;
    }
    api.previewFlashcardRatings(currentCard.id).then(setPreviews).catch(() => {});
    setSourcePage(currentCard.pageIndex ?? 0);
    setAddingNote(false);
    setNoteDraft("");
  }, [currentCard?.id]);

  // Render right-hand Original Source Document preview
  useEffect(() => {
    setSourceTile(null);
    setSourceTextHtml("");
    setSourceImgSrc("");
    if (!sourceDoc || !rightContextOpen) return;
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
  }, [sourceDoc?.id, sourceDoc?.format, sourcePage, theme, rightContextOpen]);

  // Load live MindMap workbook for "mindmap" and "dual" perspectives
  useEffect(() => {
    const targetStudyId = currentCard?.studySetID ?? selectedDeckId;
    if (!targetStudyId || !rightContextOpen || (perspective !== "mindmap" && perspective !== "dual")) {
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
  }, [currentCard?.studySetID, selectedDeckId, perspective, rightContextOpen, isDark]);

  const countClozes = (raw: string) => (raw.match(/\{\{[cC]\d+::[^{}]+?\}\}/g) ?? []).length;

  const handleRevealStep = (toggleBackIfRevealed = false) => {
    if (!currentCard) return;
    if (revealed) {
      if (toggleBackIfRevealed) {
        setRevealed(false);
        setRevealedClozeCount(0);
      }
      return;
    }
    const totalClozes = countClozes(currentCard.clozeMarkup || currentCard.frontPrompt);
    if (clozeMode === "hideAllRevealOne" && totalClozes > 1 && revealedClozeCount + 1 < totalClozes) {
      setRevealedClozeCount((c) => c + 1);
    } else {
      setRevealedClozeCount(Math.max(totalClozes, 1));
      setRevealed(true);
    }
  };

  const handleRate = async (rating: 1 | 2 | 3 | 4) => {
    if (!currentCard || sessionDone) return;
    // Native gating: pressing 1-4 before reveal reveals back first without blind grading!
    if (!revealed) {
      setRevealedClozeCount(Math.max(countClozes(currentCard.clozeMarkup || currentCard.frontPrompt), 1));
      setRevealed(true);
      return;
    }
    try {
      const snapshot = { ...currentCard };
      const res = await api.rateFlashcard(currentCard.id, rating, 1500);
      setUndoStack((s) => [...s.slice(-20), { card: snapshot, prevIdx: idx }]);
      showToast(cramMode ? "强练模式已记录" : `已记录评分 · 下次复习：${res.formattedInterval}`);
      const [st, refreshedCards] = await Promise.all([
        api.getReviewStats(selectedDeckId),
        api.listFlashcards(selectedDeckId, false),
      ]);
      setStats(st);
      setAllCards(refreshedCards);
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

  const handleUndoRating = async () => {
    if (undoStack.length === 0) return;
    const last = undoStack[undoStack.length - 1];
    setUndoStack((s) => s.slice(0, -1));
    await api.updateFlashcard(last.card);
    const refreshed = await api.listFlashcards(selectedDeckId, false);
    setAllCards(refreshed);
    setIdx(last.prevIdx);
    setSessionDone(false);
    setRevealed(true);
    setRatedInSession((n) => Math.max(0, n - 1));
    showToast("已撤销上次评分");
  };

  const handleToggleStar = async () => {
    if (!currentCard) return;
    const updated = await api.updateFlashcard({ ...currentCard, isStarred: !currentCard.isStarred });
    setAllCards((prev) => prev.map((c) => (c.id === updated.id ? updated : c)));
  };

  const handleBuryCard = async () => {
    if (!currentCard) return;
    const tomorrow = Date.now() + 86400_000;
    const updated = await api.updateFlashcard({ ...currentCard, dueAt: tomorrow });
    setAllCards((prev) => prev.map((c) => (c.id === updated.id ? updated : c)));
    if (idx + 1 < cards.length) setIdx(idx + 1);
    else setSessionDone(true);
    setRevealed(false);
    setRevealedClozeCount(0);
    showToast("已推迟至明日复习");
  };

  const openCardEditor = () => {
    if (!currentCard) return;
    setEditTitle(currentCard.frontTitle);
    setEditPrompt(currentCard.clozeMarkup || currentCard.frontPrompt);
    setEditBack(currentCard.backContent);
    setEditTags(currentCard.tags.join(", "));
    setEditColor(currentCard.colorIndex);
    setOpenMenu("editCard");
  };

  const handleSaveCardEdit = async () => {
    if (!currentCard) return;
    const tags = editTags
      .split(/[,，\s]+/)
      .map((s) => s.replace(/^#/, "").trim())
      .filter(Boolean);
    const updated = await api.updateFlashcard({
      ...currentCard,
      frontTitle: editTitle.trim() || currentCard.frontTitle,
      frontPrompt: editPrompt,
      clozeMarkup: editPrompt,
      backContent: editBack,
      tags,
      colorIndex: editColor,
    });
    setAllCards((prev) => prev.map((c) => (c.id === updated.id ? updated : c)));
    setOpenMenu(null);
    showToast("已保存卡片修改");
  };

  const handleSpeak = () => {
    if (!currentCard || !("speechSynthesis" in window)) return;
    if (isSpeaking) {
      window.speechSynthesis.cancel();
      setIsSpeaking(false);
      return;
    }
    window.speechSynthesis.cancel();
    const text = revealed
      ? `${currentCard.frontTitle}。${currentCard.frontPrompt}。${currentCard.backContent}`
      : `${currentCard.frontTitle}。${currentCard.frontPrompt}`;
    const utter = new SpeechSynthesisUtterance(text.replace(/\{\{[cC]\d+::([^}:]+)(?:::[^}]+)?\}\}/g, "$1"));
    utter.lang = "zh-CN";
    utter.rate = speechRate;
    utter.onend = () => setIsSpeaking(false);
    utter.onerror = () => setIsSpeaking(false);
    setIsSpeaking(true);
    window.speechSynthesis.speak(utter);
  };

  // Native Review Keyboard Shortcuts (`ReviewStudioRuntime.swift:140-265`)
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement)?.tagName;
      if (tag === "INPUT" || tag === "TEXTAREA") return;
      if (e.key === "Escape") {
        if (openMenu) setOpenMenu(null);
        else if (showScratchpad) setShowScratchpad(false);
        else if (addingNote) setAddingNote(false);
        return;
      }
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z") {
        e.preventDefault();
        handleUndoRating();
        return;
      }
      if (e.code === "Space") {
        e.preventDefault();
        handleRevealStep(true);
      } else if (e.key === "Tab") {
        e.preventDefault();
        handleRevealStep(false);
      } else if (e.key === "Enter") {
        e.preventDefault();
        if (!revealed && currentCard) {
          setRevealedClozeCount(Math.max(countClozes(currentCard.clozeMarkup || currentCard.frontPrompt), 1));
          setRevealed(true);
        }
      } else if (e.key === "1") handleRate(1);
      else if (e.key === "2") handleRate(2);
      else if (e.key === "3") handleRate(3);
      else if (e.key === "4") handleRate(4);
      else if (e.key.toLowerCase() === "f") handleToggleStar();
      else if (e.key.toLowerCase() === "e") openCardEditor();
      else if (e.key.toLowerCase() === "c") setRightContextOpen((v) => !v);
      else if (e.key.toLowerCase() === "b") handleBuryCard();
      else if (e.key === "ArrowLeft" || e.key === "[") {
        setIdx((i) => Math.max(0, i - 1));
        setRevealed(false);
        setRevealedClozeCount(0);
      } else if (e.key === "ArrowRight" || e.key === "]") {
        setIdx((i) => Math.min(Math.max(0, cards.length - 1), i + 1));
        setRevealed(false);
        setRevealedClozeCount(0);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  const renderRichPrompt = (raw: string) => {
    let clozeSeq = 0;
    const html = raw
      .replace(/\{\{[cC]\d+::([^{}:]+?)(?:::([^{}]+?))?\}\}/g, (_, ans, hint) => {
        clozeSeq += 1;
        const shouldReveal =
          revealed ||
          (clozeMode === "hideAllRevealOne" && clozeSeq <= revealedClozeCount) ||
          (clozeMode === "hideOneRevealAll" && clozeSeq !== 1);
        if (shouldReveal) {
          return `<span class="cloze-revealed">${ans}</span>`;
        }
        return `<span class="cloze-hidden">[ ${hint || `••• · 填空 ${clozeSeq}`} ]</span>`;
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

  const totalClozes = currentCard ? countClozes(currentCard.clozeMarkup || currentCard.frontPrompt) : 0;
  const currentNotes = currentCard ? sessionNotes[currentCard.id] ?? [] : [];
  const cardSwatch = HIGHLIGHT_PALETTE[(currentCard?.colorIndex ?? 1) % HIGHLIGHT_PALETTE.length];

  return (
    <div
      style={{ display: "flex", flexDirection: "column", width: "100%", height: "100%", background: "var(--reader-backdrop)" }}
      onClick={() => openMenu && openMenu !== "editCard" && openMenu !== "stats" && setOpenMenu(null)}
    >
      {/* Two-Tier Native Review Top Bar (28px title drag rail + 32px control bar, exact 1:1 with review-fsrs.png) */}
      <header
        style={{
          background: "var(--toolbar-bg)",
          borderBottom: "0.5px solid var(--divider)",
          flexShrink: 0,
          position: "relative",
          zIndex: 50,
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
          {sessionDone
            ? `已完成 ${ratedInSession} / ${Math.max(cards.length, ratedInSession)}`
            : `复习 · ${cards.length > 0 ? `${idx + 1} / ${cards.length}` : "0 / 0"}`}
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
          {/* Left: < 复习 + Queue Drawer Toggle + Conditional Undo */}
          <div style={{ display: "flex", alignItems: "center", gap: 4, width: 200 }}>
            <button
              className="icon-btn"
              style={{ gap: 3, fontSize: 12.5, fontWeight: 500, padding: "0 6px", height: 26, color: "var(--primary-text)" }}
              onClick={() => setRoute({ kind: "library", section: "review" })}
            >
              <ChevronLeft size={14} strokeWidth={1.7} /> 复习
            </button>
            <button
              className="icon-btn"
              style={{
                width: 30,
                height: 26,
                borderRadius: 7,
                background: leftQueueOpen ? "var(--selection-fill)" : "transparent",
                color: leftQueueOpen ? "var(--accent)" : "var(--secondary-text)",
              }}
              title="复习队列侧栏"
              onClick={() => {
                setLeftQueueOpen((v) => {
                  if (!v) setRightContextOpen(false);
                  return !v;
                });
              }}
            >
              <List size={14.5} strokeWidth={1.55} />
            </button>
            {undoStack.length > 0 && (
              <button
                className="icon-btn"
                style={{ width: 26, height: 26 }}
                title="撤销上次评分 (⌘Z)"
                onClick={handleUndoRating}
              >
                <Undo2 size={14} />
              </button>
            )}
          </div>

          {/* Center: Clickable Deck Switcher Popover (matches ReviewStudioToolbar.swift) */}
          <div style={{ position: "relative" }}>
            <button
              onClick={(e) => {
                e.stopPropagation();
                setOpenMenu((m) => (m === "deck" ? null : "deck"));
              }}
              style={{
                height: 26,
                padding: "0 10px",
                borderRadius: 6,
                display: "flex",
                alignItems: "center",
                gap: 4,
                fontSize: 13,
                fontWeight: 500,
                color: "var(--primary-text)",
              }}
              onMouseEnter={(e) => (e.currentTarget.style.background = "var(--hover-fill)")}
              onMouseLeave={(e) => (e.currentTarget.style.background = "transparent")}
            >
              <span style={{ maxWidth: 260, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                {activeStudy?.title ?? "全部复习卡片"}
              </span>
              <ChevronDown size={11} color="var(--secondary-text)" />
            </button>

            {openMenu === "deck" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 32,
                  left: "50%",
                  transform: "translateX(-50%)",
                  width: 248,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 10,
                  boxShadow: "var(--shadow-popover)",
                  padding: 6,
                  zIndex: 700,
                }}
              >
                <button
                  onClick={() => {
                    setSelectedDeckId(null);
                    setOpenMenu(null);
                    loadQueue(null);
                  }}
                  style={{
                    width: "100%",
                    textAlign: "left",
                    padding: "7px 9px",
                    borderRadius: 6,
                    fontSize: 12.5,
                    fontWeight: selectedDeckId === null ? 600 : 400,
                    background: selectedDeckId === null ? "var(--selection-fill)" : "transparent",
                    color: selectedDeckId === null ? "var(--accent)" : "var(--primary-text)",
                  }}
                >
                  全部复习卡片
                </button>
                <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
                {studySets
                  .filter((s) => !s.isTrashed)
                  .map((s) => (
                    <button
                      key={s.id}
                      onClick={() => {
                        setSelectedDeckId(s.id);
                        setOpenMenu(null);
                        loadQueue(s.id);
                      }}
                      style={{
                        width: "100%",
                        textAlign: "left",
                        padding: "7px 9px",
                        borderRadius: 6,
                        fontSize: 12.5,
                        fontWeight: selectedDeckId === s.id ? 600 : 400,
                        background: selectedDeckId === s.id ? "var(--selection-fill)" : "transparent",
                        color: selectedDeckId === s.id ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      {s.title}
                    </button>
                  ))}
                <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
                <button
                  onClick={() => {
                    setOpenMenu(null);
                    setRoute({ kind: "library", section: "review" });
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 6, fontSize: 12, color: "var(--secondary-text)" }}
                >
                  管理复习卡片组…
                </button>
              </div>
            )}
          </div>

          {/* Right Cluster (exact 1:1 order with review-fsrs.png: Speech+▾, Sort, Filter, Flip, Scratchpad, Context, Stats, Settings ⋯) */}
          <div style={{ display: "flex", alignItems: "center", gap: 4, position: "relative" }}>
            {/* Speech Capsule */}
            <div
              style={{
                display: "inline-flex",
                alignItems: "center",
                border: "0.5px solid var(--divider)",
                borderRadius: 6,
                height: 24,
                overflow: "hidden",
              }}
            >
              <button
                className="icon-btn"
                style={{
                  width: 24,
                  height: 24,
                  borderRadius: 0,
                  color: isSpeaking ? "var(--accent)" : "var(--secondary-text)",
                  background: isSpeaking ? "var(--selection-fill)" : "transparent",
                }}
                title={isSpeaking ? "停止朗读" : "语音朗读当前卡片"}
                onClick={handleSpeak}
              >
                <Volume2 size={13.5} />
              </button>
              <div style={{ width: 0.5, height: 14, background: "var(--divider)" }} />
              <button
                className="icon-btn"
                style={{ width: 16, height: 24, borderRadius: 0 }}
                title="朗读语速设置"
                onClick={(e) => {
                  e.stopPropagation();
                  setOpenMenu((m) => (m === "speech" ? null : "speech"));
                }}
              >
                <ChevronDown size={10} />
              </button>
            </div>

            <button
              className="icon-btn"
              style={{ width: 26, height: 26, color: sortMode !== "due" ? "var(--accent)" : undefined }}
              title="复习队列排序"
              onClick={(e) => {
                e.stopPropagation();
                setOpenMenu((m) => (m === "sort" ? null : "sort"));
              }}
            >
              <ArrowUpDown size={13.5} />
            </button>

            <button
              className="icon-btn"
              style={{
                width: 26,
                height: 26,
                position: "relative",
                color: activeFilterCount > 0 ? "var(--accent)" : undefined,
              }}
              title="按到期 / 星标 / 标签 / 颜色筛选"
              onClick={(e) => {
                e.stopPropagation();
                setOpenMenu((m) => (m === "filter" ? null : "filter"));
              }}
            >
              <Filter size={13.5} />
              {activeFilterCount > 0 && (
                <span
                  style={{
                    position: "absolute",
                    top: 1,
                    right: 1,
                    width: 12,
                    height: 12,
                    borderRadius: "50%",
                    background: "var(--accent)",
                    color: "#FFF",
                    fontSize: 8.5,
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "center",
                  }}
                >
                  {activeFilterCount}
                </span>
              )}
            </button>

            <button
              className="icon-btn"
              style={{
                width: 26,
                height: 26,
                borderRadius: 6,
                background: revealed ? "var(--selection-fill)" : "transparent",
                color: revealed ? "var(--accent)" : "var(--secondary-text)",
              }}
              title="翻转正反面 (Space)"
              onClick={() => handleRevealStep(true)}
            >
              <FlipHorizontal2 size={14} />
            </button>

            <button
              className="icon-btn"
              style={{
                width: 26,
                height: 26,
                borderRadius: 6,
                background: showScratchpad ? "var(--selection-fill)" : "transparent",
                color: showScratchpad ? "var(--accent)" : "var(--secondary-text)",
              }}
              title="卡片内草稿纸演算"
              onClick={() => setShowScratchpad((v) => !v)}
            >
              <PenTool size={13.5} />
            </button>

            <button
              className="icon-btn"
              style={{
                width: 26,
                height: 26,
                borderRadius: 6,
                background: rightContextOpen ? "var(--selection-fill)" : "transparent",
                color: rightContextOpen ? "var(--accent)" : "var(--secondary-text)",
              }}
              title="开关右侧来源与原文抽屉 (C)"
              onClick={() => {
                setRightContextOpen((v) => {
                  if (!v) setLeftQueueOpen(false);
                  return !v;
                });
              }}
            >
              <Network size={14} />
            </button>

            <button
              className="icon-btn"
              style={{ width: 26, height: 26 }}
              title="年度复习热力图与记忆统计"
              onClick={() => setOpenMenu("stats")}
            >
              <BarChart3 size={14} />
            </button>

            <button
              className="icon-btn"
              style={{ width: 26, height: 26 }}
              title="复习算法、保留率与卡组设置"
              onClick={(e) => {
                e.stopPropagation();
                setOpenMenu((m) => (m === "settings" ? null : "settings"));
              }}
            >
              <MoreHorizontal size={15} />
            </button>

            {/* Popover: Speech Speed */}
            {openMenu === "speech" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 32,
                  right: 140,
                  width: 184,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 10,
                  boxShadow: "var(--shadow-popover)",
                  padding: 10,
                  zIndex: 700,
                }}
              >
                <div style={{ fontSize: 11.5, color: "var(--muted-text)", marginBottom: 6 }}>语音朗读语速</div>
                <div style={{ display: "flex", gap: 4 }}>
                  {[0.8, 1.0, 1.25, 1.5].map((r) => (
                    <button
                      key={r}
                      onClick={() => {
                        setSpeechRate(r);
                        setOpenMenu(null);
                      }}
                      style={{
                        flex: 1,
                        height: 24,
                        borderRadius: 5,
                        fontSize: 11.5,
                        background: speechRate === r ? "var(--selection-fill)" : "var(--subtle-surface)",
                        color: speechRate === r ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      {r}x
                    </button>
                  ))}
                </div>
              </div>
            )}

            {/* Popover: Sort Menu */}
            {openMenu === "sort" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 32,
                  right: 110,
                  width: 184,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 10,
                  boxShadow: "var(--shadow-popover)",
                  padding: 6,
                  zIndex: 700,
                }}
              >
                {(
                  [
                    ["due", "到期时间"],
                    ["newest", "添加时间（最新在前）"],
                    ["random", "随机"],
                    ["docPosition", "文档位置"],
                    ["difficulty", "记忆难度"],
                    ["title", "文本"],
                  ] as const
                ).map(([k, lbl]) => (
                  <button
                    key={k}
                    onClick={() => {
                      setSortMode(k);
                      setOpenMenu(null);
                    }}
                    style={{
                      width: "100%",
                      textAlign: "left",
                      padding: "6px 8px",
                      borderRadius: 5,
                      fontSize: 12,
                      color: sortMode === k ? "var(--accent)" : "var(--primary-text)",
                      background: sortMode === k ? "var(--selection-fill)" : "transparent",
                    }}
                  >
                    {sortMode === k ? "✓ " : ""}{lbl}
                  </button>
                ))}
                <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
                <button
                  onClick={() => {
                    setSortMode("random");
                    setRandomSeed((s) => s + 1);
                    setOpenMenu(null);
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12, color: "var(--accent)" }}
                >
                  重新随机排序
                </button>
              </div>
            )}

            {/* Popover: Filter Menu */}
            {openMenu === "filter" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 32,
                  right: 84,
                  width: 260,
                  maxHeight: 380,
                  overflowY: "auto",
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 10,
                  boxShadow: "var(--shadow-popover)",
                  padding: 12,
                  zIndex: 700,
                }}
              >
                <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 8 }}>
                  <span style={{ fontSize: 12.5, fontWeight: 600 }}>筛选队列 ({cards.length} 张)</span>
                  <button
                    style={{ fontSize: 11.5, color: "var(--accent)" }}
                    onClick={() => {
                      setFilterStarOnly(false);
                      setFilterDueOnly(false);
                      setFilterTag(null);
                      setFilterColor(null);
                    }}
                  >
                    清除筛选
                  </button>
                </div>
                <div style={{ display: "flex", gap: 6, marginBottom: 10 }}>
                  <button
                    onClick={() => setFilterDueOnly((v) => !v)}
                    style={{
                      flex: 1,
                      height: 26,
                      borderRadius: 6,
                      fontSize: 12,
                      background: filterDueOnly ? "var(--selection-fill)" : "var(--subtle-surface)",
                      color: filterDueOnly ? "var(--accent)" : "var(--primary-text)",
                    }}
                  >
                    仅看已到期
                  </button>
                  <button
                    onClick={() => setFilterStarOnly((v) => !v)}
                    style={{
                      flex: 1,
                      height: 26,
                      borderRadius: 6,
                      fontSize: 12,
                      background: filterStarOnly ? "var(--selection-fill)" : "var(--subtle-surface)",
                      color: filterStarOnly ? "var(--accent)" : "var(--primary-text)",
                    }}
                  >
                    仅看星标重点
                  </button>
                </div>
                {allTags.length > 0 && (
                  <div style={{ marginBottom: 10 }}>
                    <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 5 }}>标签</div>
                    <div style={{ display: "flex", flexWrap: "wrap", gap: 4 }}>
                      {allTags.map((t) => (
                        <button
                          key={t}
                          onClick={() => setFilterTag((cur) => (cur === t ? null : t))}
                          style={{
                            padding: "2px 7px",
                            borderRadius: 4,
                            fontSize: 11.5,
                            background: filterTag === t ? "var(--selection-fill)" : "var(--subtle-surface)",
                            color: filterTag === t ? "var(--accent)" : "var(--secondary-text)",
                          }}
                        >
                          #{t}
                        </button>
                      ))}
                    </div>
                  </div>
                )}
                <div>
                  <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 5 }}>16 色摘录颜色</div>
                  <div style={{ display: "grid", gridTemplateColumns: "repeat(8, 1fr)", gap: 6 }}>
                    {HIGHLIGHT_PALETTE.map((c, i) => (
                      <button
                        key={c.name}
                        onClick={() => setFilterColor((cur) => (cur === i ? null : i))}
                        title={c.name}
                        style={{
                          width: 20,
                          height: 20,
                          borderRadius: "50%",
                          background: c.base,
                          border: filterColor === i ? "2px solid var(--primary-text)" : "1px solid rgba(0,0,0,0.12)",
                        }}
                      />
                    ))}
                  </div>
                </div>
              </div>
            )}

            {/* Popover: Review Settings ⋯ (exact match with ReviewStudioPopovers.swift) */}
            {openMenu === "settings" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 32,
                  right: 0,
                  width: 248,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 10,
                  boxShadow: "var(--shadow-popover)",
                  padding: 12,
                  zIndex: 700,
                }}
              >
                <div style={{ fontSize: 11.5, color: "var(--muted-text)", marginBottom: 5 }}>挖空遮挡揭晓方式</div>
                <div style={{ display: "flex", flexDirection: "column", gap: 2, marginBottom: 10 }}>
                  {(
                    [
                      ["hideAllRevealOne", "全遮单显（渐进揭示）"],
                      ["hideAllRevealAll", "全遮全显"],
                      ["hideOneRevealAll", "单遮单显"],
                    ] as const
                  ).map(([k, lbl]) => (
                    <button
                      key={k}
                      onClick={() => setClozeMode(k)}
                      style={{
                        textAlign: "left",
                        padding: "5px 8px",
                        borderRadius: 5,
                        fontSize: 12,
                        background: clozeMode === k ? "var(--selection-fill)" : "transparent",
                        color: clozeMode === k ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      {clozeMode === k ? "✓ " : ""}{lbl}
                    </button>
                  ))}
                </div>

                <div style={{ fontSize: 11.5, color: "var(--muted-text)", marginBottom: 5 }}>记忆调度算法</div>
                <div className="segmented" style={{ width: "100%", display: "grid", gridTemplateColumns: "1fr 1fr", marginBottom: 10 }}>
                  <button className={algo === "fsrs" ? "active" : ""} onClick={() => setSetting("review.algorithm", "fsrs")}>
                    FSRS v5
                  </button>
                  <button className={algo === "sm2" ? "active" : ""} onClick={() => setSetting("review.algorithm", "sm2")}>
                    SM-2
                  </button>
                </div>

                <div style={{ fontSize: 11.5, color: "var(--muted-text)", marginBottom: 5 }}>目标记忆保留率</div>
                <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 4, marginBottom: 10 }}>
                  {[0.85, 0.9, 0.93, 0.95].map((r) => (
                    <button
                      key={r}
                      onClick={() => setSetting("review.desired-retention", String(r))}
                      style={{
                        height: 24,
                        borderRadius: 5,
                        fontSize: 11.5,
                        background: Math.abs(retention - r) < 0.005 ? "var(--selection-fill)" : "var(--subtle-surface)",
                        color: Math.abs(retention - r) < 0.005 ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      {Math.round(r * 100)}%
                    </button>
                  ))}
                </div>

                <div style={{ height: 0.5, background: "var(--divider)", margin: "6px 0" }} />
                <button
                  onClick={() => {
                    setCramMode((v) => !v);
                    setOpenMenu(null);
                    showToast(!cramMode ? "已进入全卡强化演练模式" : "已切回正常到期队列");
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                >
                  {cramMode ? "切回正常到期队列" : "进入全卡强化演练"}
                </button>
                {activeStudy && (
                  <button
                    onClick={async () => {
                      setOpenMenu(null);
                      const out = await saveDialog({ defaultPath: `${activeStudy.title}.apkg` });
                      if (!out) return;
                      await api.exportStudyFile(activeStudy.id, "apkg", out, isDark);
                      showToast(`已导出 Anki 卡包 (.apkg) 至 ${out}`);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                  >
                    导出 Anki 卡包 (.apkg)…
                  </button>
                )}
              </div>
            )}
          </div>
        </div>
      </header>

      {/* Main Review Body: Optional Left Queue Sidebar + Center Card Stage + Optional Right 320px Context Drawer */}
      <div style={{ flex: 1, display: "flex", minHeight: 0, overflow: "hidden" }}>
        {/* Left Review Queue Sidebar (224px, matches ReviewStudioCardStage.swift:329-540) */}
        {leftQueueOpen && (
          <aside
            style={{
              width: 224,
              background: "var(--sidebar-bg)",
              borderRight: "0.5px solid var(--divider)",
              display: "flex",
              flexDirection: "column",
              flexShrink: 0,
            }}
          >
            <div style={{ padding: "10px 10px 8px", borderBottom: "0.5px solid var(--divider)" }}>
              <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 8 }}>
                <span style={{ fontSize: 12.5, fontWeight: 600 }}>复习队列</span>
                <span style={{ fontSize: 11, color: "var(--accent)", fontWeight: 500 }}>{cards.length} 张</span>
              </div>
              <div
                style={{
                  display: "flex",
                  alignItems: "center",
                  gap: 5,
                  background: "var(--subtle-surface)",
                  border: "0.5px solid var(--divider)",
                  borderRadius: 6,
                  padding: "0 7px",
                  height: 26,
                  marginBottom: 7,
                }}
              >
                <Search size={12} color="var(--muted-text)" />
                <input
                  value={queueSearch}
                  onChange={(e) => setQueueSearch(e.target.value)}
                  placeholder="筛选复习队列"
                  style={{ border: "none", background: "transparent", outline: "none", fontSize: 11.5, color: "var(--primary-text)", width: "100%" }}
                />
                {queueSearch && (
                  <button onClick={() => setQueueSearch("")}>
                    <X size={11} color="var(--muted-text)" />
                  </button>
                )}
              </div>
              <div style={{ display: "flex", gap: 4 }}>
                {(
                  [
                    ["all", "全部"],
                    ["cloze", "挖空"],
                    ["qa", "问答"],
                    ["starred", "重点"],
                  ] as const
                ).map(([k, lbl]) => (
                  <button
                    key={k}
                    onClick={() => setQueueChip(k)}
                    style={{
                      flex: 1,
                      height: 22,
                      borderRadius: 4,
                      fontSize: 11,
                      background: queueChip === k ? "var(--selection-fill)" : "var(--subtle-surface)",
                      color: queueChip === k ? "var(--accent)" : "var(--secondary-text)",
                    }}
                  >
                    {lbl}
                  </button>
                ))}
              </div>
            </div>

            <div style={{ flex: 1, overflowY: "auto", padding: 6 }}>
              {cards.map((c, i) => {
                const active = i === idx;
                const dotColor = HIGHLIGHT_PALETTE[c.colorIndex % HIGHLIGHT_PALETTE.length]?.base ?? "#458FF4";
                return (
                  <button
                    key={c.id}
                    onClick={() => {
                      setIdx(i);
                      setRevealed(false);
                      setRevealedClozeCount(0);
                      setSessionDone(false);
                    }}
                    style={{
                      width: "100%",
                      textAlign: "left",
                      padding: "7px 8px",
                      borderRadius: 6,
                      marginBottom: 2,
                      background: active ? "var(--selection-fill)" : "transparent",
                      display: "flex",
                      alignItems: "flex-start",
                      gap: 7,
                    }}
                  >
                    <span
                      style={{
                        width: 6.5,
                        height: 6.5,
                        borderRadius: "50%",
                        background: dotColor,
                        marginTop: 5,
                        flexShrink: 0,
                      }}
                    />
                    <div style={{ flex: 1, minWidth: 0 }}>
                      <div
                        style={{
                          fontSize: 12,
                          fontWeight: active ? 600 : 400,
                          color: active ? "var(--accent)" : "var(--primary-text)",
                          overflow: "hidden",
                          textOverflow: "ellipsis",
                          whiteSpace: "nowrap",
                        }}
                      >
                        {c.frontTitle}
                      </div>
                      <div style={{ fontSize: 10.5, color: "var(--muted-text)", marginTop: 1, display: "flex", justifyContent: "space-between" }}>
                        <span>{c.pageIndex !== null && c.pageIndex !== undefined ? `p.${c.pageIndex + 1}` : "卡片"}</span>
                        <span>{c.reps === 0 ? "新卡片" : c.state === 3 ? "重学" : "复习中"}</span>
                      </div>
                    </div>
                  </button>
                );
              })}
            </div>
          </aside>
        )}

        {/* Center Card Stage (82% width framing on readerBackdrop, exact match with ReviewStudioCardStage.swift) */}
        <div
          style={{
            flex: 1,
            display: "flex",
            flexDirection: "column",
            alignItems: "center",
            padding: "12px 20px 16px",
            minWidth: 0,
          }}
        >
          {/* Perspective Segmented Pill (24px height, 70x22px segments, exact match with review-fsrs.png) */}
          <div style={{ height: 24, marginBottom: 12, display: "flex", alignItems: "center", justifyContent: "center" }}>
            {(revealed || rightContextOpen) && (
              <div
                style={{
                  display: "inline-flex",
                  alignItems: "center",
                  height: 24,
                  padding: 1,
                  borderRadius: 6,
                  background: "var(--subtle-surface)",
                  border: "0.5px solid var(--divider)",
                }}
              >
                {(
                  [
                    ["card", "卡片"],
                    ["mindmap", "脑图"],
                    ["document", "文档"],
                    ["dual", "双栏"],
                  ] as const
                ).map(([k, label]) => {
                  const active = perspective === k;
                  return (
                    <button
                      key={k}
                      onClick={() => {
                        setPerspective(k);
                        setRightContextOpen(true);
                      }}
                      style={{
                        width: 70,
                        height: 22,
                        borderRadius: 5,
                        fontSize: 11.5,
                        fontWeight: active ? 600 : 400,
                        background: active ? "var(--card-elevated)" : "transparent",
                        color: active ? "var(--primary-text)" : "var(--secondary-text)",
                      }}
                    >
                      {label}
                    </button>
                  );
                })}
              </div>
            )}
          </div>

          {/* 82%-width Card Column */}
          <div style={{ width: "86%", maxWidth: 920, flex: 1, minHeight: 0, display: "flex", flexDirection: "column" }}>
            {sessionDone ? (
              <div
                style={{
                  flex: 1,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 6,
                  boxShadow: "var(--shadow-card)",
                  display: "flex",
                  flexDirection: "column",
                  alignItems: "center",
                  justifyContent: "center",
                  gap: 12,
                  padding: 32,
                }}
              >
                <div style={{ fontSize: 19, fontWeight: 600 }}>本轮 FSRS 复习已完成</div>
                <div style={{ fontSize: 13.5, color: "var(--secondary-text)" }}>
                  本轮共完成 {ratedInSession} 次回忆校准 · 平均稳定性 S = {stats?.averageStability.toFixed(1) ?? "0.0"} 天
                </div>
                <div style={{ display: "flex", gap: 10, marginTop: 8 }}>
                  <button className="pill-btn primary" onClick={() => loadQueue(selectedDeckId)}>
                    <RotateCcw size={13} /> 再复习全部卡片
                  </button>
                  <button className="pill-btn subtle" onClick={() => setOpenMenu("stats")}>
                    查看 365 天热力图
                  </button>
                </div>
              </div>
            ) : currentCard ? (
              <div
                onClick={() => !showScratchpad && !addingNote && handleRevealStep(false)}
                style={{
                  flex: 1,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 6,
                  boxShadow: "var(--shadow-card)",
                  padding: "12px 26px 20px",
                  display: "flex",
                  flexDirection: "column",
                  cursor: showScratchpad ? "default" : "pointer",
                  overflowY: "auto",
                  position: "relative",
                }}
              >
                {/* Card Top Header (34px: Star Left, Edit Pencil Right -> opens real Card Editor!) */}
                <div style={{ height: 34, display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 10 }}>
                  <button
                    className="icon-btn"
                    style={{ width: 28, height: 28 }}
                    title={currentCard.isStarred ? "取消星标 (F)" : "标记重点星标 (F)"}
                    onClick={(e) => {
                      e.stopPropagation();
                      handleToggleStar();
                    }}
                  >
                    <Star
                      size={15.5}
                      fill={currentCard.isStarred ? "#F0922B" : "none"}
                      color={currentCard.isStarred ? "#F0922B" : "var(--secondary-text)"}
                    />
                  </button>
                  <button
                    className="icon-btn"
                    style={{ width: 28, height: 28 }}
                    title="编辑卡片正反面与填空 (E)"
                    onClick={(e) => {
                      e.stopPropagation();
                      openCardEditor();
                    }}
                  >
                    <PenLine size={15} color="var(--secondary-text)" />
                  </button>
                </div>

                {/* Inline Card Overlay Scratchpad (exact match with ReviewScratchPadView.swift!) */}
                {showScratchpad ? (
                  <div
                    onClick={(e) => e.stopPropagation()}
                    style={{ flex: 1, display: "flex", flexDirection: "column", gap: 8 }}
                  >
                    <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", paddingBottom: 6, borderBottom: "0.5px solid var(--divider)" }}>
                      <div style={{ display: "flex", gap: 4 }}>
                        {(
                          [
                            ["pen", "钢笔"],
                            ["type", "打字"],
                            ["eraser", "橡皮"],
                          ] as const
                        ).map(([m, lbl]) => (
                          <button
                            key={m}
                            onClick={() => setScratchMode(m)}
                            style={{
                              padding: "3px 9px",
                              borderRadius: 5,
                              fontSize: 12,
                              background: scratchMode === m ? "var(--selection-fill)" : "var(--subtle-surface)",
                              color: scratchMode === m ? "var(--accent)" : "var(--secondary-text)",
                            }}
                          >
                            {lbl}
                          </button>
                        ))}
                      </div>
                      <div style={{ display: "flex", gap: 8 }}>
                        <button
                          style={{ fontSize: 12, color: "var(--accent)" }}
                          onClick={() => {
                            const ctx = scratchRef.current?.getContext("2d");
                            if (ctx && scratchRef.current) ctx.clearRect(0, 0, scratchRef.current.width, scratchRef.current.height);
                            setScratchText("");
                          }}
                        >
                          清空
                        </button>
                        <button className="icon-btn" style={{ width: 24, height: 24 }} onClick={() => setShowScratchpad(false)}>
                          <X size={14} />
                        </button>
                      </div>
                    </div>
                    {scratchMode === "type" ? (
                      <textarea
                        value={scratchText}
                        onChange={(e) => setScratchText(e.target.value)}
                        placeholder="在此快速默写推导过程或记忆要点..."
                        style={{
                          flex: 1,
                          width: "100%",
                          border: "0.5px solid var(--divider)",
                          borderRadius: 6,
                          padding: 12,
                          background: "var(--subtle-surface)",
                          color: "var(--primary-text)",
                          fontSize: 14,
                          resize: "none",
                          outline: "none",
                        }}
                      />
                    ) : (
                      <canvas
                        ref={scratchRef}
                        width={1400}
                        height={760}
                        style={{
                          flex: 1,
                          width: "100%",
                          height: "100%",
                          background: "var(--subtle-surface)",
                          borderRadius: 6,
                          cursor: "crosshair",
                        }}
                        onMouseDown={(e) => {
                          drawingRef.current = true;
                          const ctx = scratchRef.current?.getContext("2d");
                          const r = scratchRef.current?.getBoundingClientRect();
                          if (ctx && r && scratchRef.current) {
                            const sx = scratchRef.current.width / r.width;
                            const sy = scratchRef.current.height / r.height;
                            ctx.strokeStyle = scratchMode === "eraser" ? (isDark ? "#23252A" : "#F3F4F6") : "#458FF4";
                            ctx.lineWidth = scratchMode === "eraser" ? 26 : 3.5;
                            ctx.lineCap = "round";
                            ctx.beginPath();
                            ctx.moveTo((e.clientX - r.left) * sx, (e.clientY - r.top) * sy);
                          }
                        }}
                        onMouseMove={(e) => {
                          if (!drawingRef.current) return;
                          const ctx = scratchRef.current?.getContext("2d");
                          const r = scratchRef.current?.getBoundingClientRect();
                          if (ctx && r && scratchRef.current) {
                            const sx = scratchRef.current.width / r.width;
                            const sy = scratchRef.current.height / r.height;
                            ctx.lineTo((e.clientX - r.left) * sx, (e.clientY - r.top) * sy);
                            ctx.stroke();
                          }
                        }}
                        onMouseUp={() => (drawingRef.current = false)}
                        onMouseLeave={() => (drawingRef.current = false)}
                      />
                    )}
                  </div>
                ) : (
                  <>
                    <h2 style={{ fontSize: 18, fontWeight: 600, marginBottom: 14, color: "var(--primary-text)" }}>
                      {currentCard.frontTitle}
                    </h2>

                    <div
                      style={{ fontSize: 15, lineHeight: 1.78, marginBottom: 16 }}
                      dangerouslySetInnerHTML={{
                        __html: renderRichPrompt(currentCard.clozeMarkup || currentCard.frontPrompt),
                      }}
                    />

                    {/* Tags left + Clickable Inline `批注` Button right */}
                    <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginTop: 4 }}>
                      <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
                        {currentCard.tags.length > 0 ? (
                          currentCard.tags.map((t) => (
                            <span key={t} style={{ fontSize: 12, color: "var(--accent)", fontWeight: 500 }}>
                              #{t}
                            </span>
                          ))
                        ) : sourceDoc ? (
                          <span style={{ fontSize: 11.5, color: "var(--muted-text)" }}>
                            {sourceDoc.title} · p.{(currentCard.pageIndex ?? 0) + 1}
                          </span>
                        ) : null}
                      </div>
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          setAddingNote((v) => !v);
                        }}
                        style={{
                          display: "inline-flex",
                          alignItems: "center",
                          gap: 4,
                          fontSize: 11.5,
                          color: addingNote ? "var(--accent)" : "var(--muted-text)",
                          padding: "2px 6px",
                          borderRadius: 4,
                        }}
                      >
                        <MessageSquare size={12} /> 批注
                      </button>
                    </div>

                    {/* Inline Review Comment Composer (`ReviewStudioCardStage.swift:1344-1422`) */}
                    {addingNote && (
                      <div
                        onClick={(e) => e.stopPropagation()}
                        style={{
                          marginTop: 10,
                          padding: 8,
                          borderRadius: 6,
                          background: "var(--subtle-surface)",
                          border: "0.5px solid var(--divider)",
                          display: "flex",
                          gap: 6,
                          alignItems: "center",
                        }}
                      >
                        <input
                          autoFocus
                          value={noteDraft}
                          onChange={(e) => setNoteDraft(e.target.value)}
                          onKeyDown={(e) => {
                            if (e.key === "Enter" && noteDraft.trim()) {
                              setSessionNotes((prev) => ({
                                ...prev,
                                [currentCard.id]: [...(prev[currentCard.id] ?? []), noteDraft.trim()],
                              }));
                              setNoteDraft("");
                              setAddingNote(false);
                            }
                          }}
                          placeholder="在这里添加复习过程的批注..."
                          style={{
                            flex: 1,
                            border: "none",
                            background: "transparent",
                            outline: "none",
                            fontSize: 12.5,
                            color: "var(--primary-text)",
                          }}
                        />
                        <button
                          className="pill-btn primary"
                          style={{ height: 24, fontSize: 11.5, padding: "0 10px" }}
                          onClick={() => {
                            if (!noteDraft.trim()) return;
                            setSessionNotes((prev) => ({
                              ...prev,
                              [currentCard.id]: [...(prev[currentCard.id] ?? []), noteDraft.trim()],
                            }));
                            setNoteDraft("");
                            setAddingNote(false);
                          }}
                        >
                          保存
                        </button>
                        <button className="icon-btn" style={{ width: 22, height: 22 }} onClick={() => setAddingNote(false)}>
                          <X size={12} />
                        </button>
                      </div>
                    )}

                    {/* Saved Session Notes */}
                    {currentNotes.length > 0 && (
                      <div
                        onClick={(e) => e.stopPropagation()}
                        style={{
                          marginTop: 10,
                          padding: "8px 10px",
                          borderRadius: 6,
                          background: "var(--subtle-surface)",
                          fontSize: 12.5,
                        }}
                      >
                        <div style={{ display: "flex", justifyContent: "space-between", fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>
                          <span>本轮批注</span>
                          <button
                            style={{ color: "var(--accent)" }}
                            onClick={() => setSessionNotes((prev) => ({ ...prev, [currentCard.id]: [] }))}
                          >
                            清空
                          </button>
                        </div>
                        {currentNotes.map((n, i) => (
                          <div key={i} style={{ marginTop: 2, color: "var(--primary-text)" }}>
                            • {n}
                          </div>
                        ))}
                      </div>
                    )}

                    {/* Revealed Back Answer */}
                    {revealed && currentCard.backContent && currentCard.backContent !== currentCard.frontPrompt && (
                      <div
                        style={{
                          marginTop: 14,
                          paddingTop: 14,
                          borderTop: "0.5px dashed var(--divider)",
                          fontSize: 14,
                          color: "var(--secondary-text)",
                          lineHeight: 1.72,
                        }}
                        dangerouslySetInnerHTML={{ __html: renderRichPrompt(currentCard.backContent) }}
                      />
                    )}
                  </>
                )}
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
                <div style={{ fontSize: 15, fontWeight: 500, marginBottom: 10 }}>当前筛选条件下暂无复习卡片</div>
                <button className="pill-btn primary" onClick={() => setRoute({ kind: "library", section: "studySets" })}>
                  前往学习集生成卡片
                </button>
              </div>
            )}

            {/* Bottom Action Bar (34px height, 6px radius: Reveal-first gating matching ReviewStudioCardStage.swift:82-125!) */}
            {currentCard && !sessionDone && (
              <div style={{ marginTop: 12 }}>
                {!revealed ? (
                  <button
                    onClick={() => handleRevealStep(false)}
                    style={{
                      width: "100%",
                      height: 34,
                      borderRadius: 6,
                      background: "var(--accent)",
                      color: "#FFFFFF",
                      fontSize: 13,
                      fontWeight: 600,
                      display: "flex",
                      alignItems: "center",
                      justifyContent: "center",
                      gap: 8,
                    }}
                  >
                    <span>
                      {clozeMode === "hideAllRevealOne" && totalClozes > 1 && revealedClozeCount + 1 < totalClozes
                        ? `揭示下一处 (${revealedClozeCount + 1}/${totalClozes})`
                        : "显示答案"}
                    </span>
                    <kbd
                      style={{
                        fontSize: 10,
                        padding: "1px 5px",
                        borderRadius: 4,
                        background: "rgba(255,255,255,0.22)",
                        border: "0.5px solid rgba(255,255,255,0.3)",
                      }}
                    >
                      Space
                    </kbd>
                  </button>
                ) : (
                  <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 12 }}>
                    {ratingButtons.map((btn, i) => {
                      const preview = previews[i];
                      return (
                        <button
                          key={btn.grade}
                          onClick={() => handleRate(btn.grade)}
                          style={{
                            height: 34,
                            borderRadius: 6,
                            background: btn.bg,
                            color: "#FFFFFF",
                            fontWeight: 600,
                            fontSize: 13,
                            display: "flex",
                            alignItems: "center",
                            justifyContent: "center",
                            gap: 6,
                          }}
                        >
                          <kbd
                            style={{
                              fontSize: 10,
                              padding: "1px 4.5px",
                              borderRadius: 4,
                              background: "rgba(255,255,255,0.22)",
                              border: "0.5px solid rgba(255,255,255,0.3)",
                              fontFamily: "var(--font-mono)",
                            }}
                          >
                            {btn.grade}
                          </kbd>
                          <span>{btn.label}</span>
                          {!cramMode && (
                            <span style={{ fontSize: 11.5, fontWeight: 500, opacity: 0.9, fontVariantNumeric: "tabular-nums" }}>
                              {preview?.formattedInterval ?? ""}
                            </span>
                          )}
                        </button>
                      );
                    })}
                  </div>
                )}
              </div>
            )}
          </div>
        </div>

        {/* Single 320px Unified Right Context Drawer (card / mindmap / document / dual vertically split!) */}
        {rightContextOpen && currentCard && (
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
            {/* 34px Drawer Header */}
            <div
              style={{
                height: 34,
                padding: "0 12px",
                borderBottom: "0.5px solid var(--divider)",
                background: "var(--mindmap-subbar-bg)",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                fontSize: 12.5,
                fontWeight: 500,
                flexShrink: 0,
              }}
            >
              <span style={{ display: "flex", alignItems: "center", gap: 6 }}>
                <BookOpen size={13.5} color="var(--secondary-text)" />
                <span>
                  {perspective === "card"
                    ? "原卡片"
                    : perspective === "mindmap"
                      ? "脑图位置"
                      : perspective === "dual"
                        ? "脑图与原文"
                        : "原文对照"}
                </span>
              </span>
              <div style={{ display: "flex", gap: 4 }}>
                {sourceDoc && (
                  <button
                    className="icon-btn"
                    style={{ width: 24, height: 24 }}
                    title="打开完整学习集"
                    onClick={() =>
                      setRoute({
                        kind: "study",
                        studySetId: currentCard.studySetID || activeStudy?.id || "",
                        initialDocId: sourceDoc.id,
                        initialPage: sourcePage,
                      })
                    }
                  >
                    <ExternalLink size={13} />
                  </button>
                )}
                <button className="icon-btn" style={{ width: 24, height: 24 }} onClick={() => setRightContextOpen(false)}>
                  <X size={14} />
                </button>
              </div>
            </div>

            {/* Mode 1: Source Card Metadata (`原卡片`) */}
            {perspective === "card" && (
              <div style={{ flex: 1, overflowY: "auto", padding: 14, display: "flex", flexDirection: "column", gap: 12 }}>
                <div
                  style={{
                    padding: 12,
                    borderRadius: 8,
                    background: "var(--subtle-surface)",
                    borderLeft: `3px solid ${cardSwatch?.base ?? "#458FF4"}`,
                  }}
                >
                  <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>来源卡片</div>
                  <div style={{ fontSize: 13.5, fontWeight: 600, marginBottom: 6 }}>{currentCard.frontTitle}</div>
                  <div style={{ fontSize: 12, color: "var(--secondary-text)", lineHeight: 1.6 }}>
                    {currentCard.frontPrompt}
                  </div>
                </div>
                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 8 }}>
                  <div style={{ padding: 10, borderRadius: 6, background: "var(--subtle-surface)" }}>
                    <div style={{ fontSize: 10.5, color: "var(--muted-text)" }}>记忆稳定性 S</div>
                    <div style={{ fontSize: 15, fontWeight: 600, marginTop: 2 }}>{currentCard.stability.toFixed(1)} 天</div>
                  </div>
                  <div style={{ padding: 10, borderRadius: 6, background: "var(--subtle-surface)" }}>
                    <div style={{ fontSize: 10.5, color: "var(--muted-text)" }}>记忆难度 D</div>
                    <div style={{ fontSize: 15, fontWeight: 600, marginTop: 2 }}>{currentCard.difficulty.toFixed(1)}</div>
                  </div>
                </div>
                <div style={{ fontSize: 12, color: "var(--secondary-text)" }}>
                  累计复习：{currentCard.reps} 次 · 遗忘次数：{currentCard.lapses} 次
                </div>
              </div>
            )}

            {/* Mode 2 & 4 Top: Original Book PDF/MD Preview (`文档` / `双栏` top 54%) */}
            {(perspective === "document" || perspective === "dual") && sourceDoc && (
              <div
                style={{
                  flex: perspective === "dual" ? "0 0 54%" : 1,
                  minHeight: 0,
                  display: "flex",
                  flexDirection: "column",
                  borderBottom: perspective === "dual" ? "0.5px solid var(--divider)" : "none",
                }}
              >
                <div
                  style={{
                    height: 28,
                    padding: "0 10px",
                    borderBottom: "0.5px solid var(--divider)",
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                    fontSize: 11.5,
                    color: "var(--secondary-text)",
                    flexShrink: 0,
                  }}
                >
                  <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap", maxWidth: 112 }}>
                    {sourceDoc.title}
                  </span>
                  <div style={{ display: "flex", alignItems: "center", gap: 2, flexShrink: 0 }}>
                    <button className="icon-btn" style={{ width: 20, height: 20 }} onClick={() => setSourcePage((p) => Math.max(0, p - 1))}>
                      <ChevronLeft size={12} />
                    </button>
                    <button
                      onClick={() => setSourcePage(currentCard.pageIndex ?? 0)}
                      title="点击回到卡片原始页码"
                      style={{ color: "var(--accent)", fontWeight: 500, fontSize: 11.5, padding: "0 3px", whiteSpace: "nowrap" }}
                    >
                      p.{sourcePage + 1}/{sourceDoc.pageCount}
                    </button>
                    <button
                      className="icon-btn"
                      style={{ width: 20, height: 20 }}
                      onClick={() => setSourcePage((p) => Math.min(sourceDoc.pageCount - 1, p + 1))}
                    >
                      <ChevronRight size={12} />
                    </button>
                    <button className="icon-btn" style={{ width: 18, height: 20 }} onClick={() => setSourceZoom((z) => Math.max(0.7, +(z - 0.25).toFixed(2)))}>
                      −
                    </button>
                    <button className="icon-btn" style={{ fontSize: 11, padding: "0 4px", height: 20 }} onClick={() => setSourceZoom(1.0)}>
                      适宽
                    </button>
                    <button className="icon-btn" style={{ width: 18, height: 20 }} onClick={() => setSourceZoom((z) => Math.min(2.5, +(z + 0.25).toFixed(2)))}>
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
                    <img src={sourceImgSrc} alt="原图" style={{ width: "100%", borderRadius: 4, boxShadow: "var(--shadow-paper)" }} />
                  ) : sourceTextHtml ? (
                    <div
                      style={{
                        background: "var(--reader-paper-bg)",
                        color: "var(--primary-text)",
                        borderRadius: 6,
                        padding: 12,
                        fontSize: 12.5,
                        lineHeight: 1.65,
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
              </div>
            )}

            {/* Mode 3 & 4 Bottom: MindMap Context (`脑图` / `双栏` bottom 46%) */}
            {(perspective === "mindmap" || perspective === "dual") && (
              <div style={{ flex: 1, minHeight: 0, display: "flex", flexDirection: "column", background: "var(--canvas-bg)" }}>
                {reviewSheet && reviewLayout ? (
                  <MindMapCanvas
                    sheet={reviewSheet}
                    layout={reviewLayout}
                    selectedTopicId={currentCard.sourceNodeID ?? reviewSheet.root.id}
                    isDark={isDark}
                    onSelectTopic={() => {}}
                    onToggleCollapse={() => {}}
                    onRenameTopic={() => {}}
                    showGrid={false}
                  />
                ) : (
                  <div style={{ padding: 24, fontSize: 12, color: "var(--muted-text)", textAlign: "center" }}>
                    正在加载脑图知识脉络…
                  </div>
                )}
              </div>
            )}

            {/* 28px Footer (hidden in dualSplit matching ReviewStudioContextDrawer.swift) */}
            {perspective === "document" && sourceDoc && (
              <div
                style={{
                  height: 28,
                  padding: "0 12px",
                  borderTop: "0.5px solid var(--divider)",
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "space-between",
                  fontSize: 11.5,
                  flexShrink: 0,
                }}
              >
                <span style={{ color: "var(--muted-text)" }}>卡片来自 p.{(currentCard.pageIndex ?? 0) + 1}</span>
                <button
                  style={{ color: "var(--accent)", fontWeight: 500, display: "inline-flex", alignItems: "center", gap: 4 }}
                  onClick={() =>
                    activeStudy
                      ? setRoute({ kind: "study", studySetId: activeStudy.id, initialDocId: sourceDoc.id, initialPage: sourcePage })
                      : setRoute({ kind: "document", documentId: sourceDoc.id, initialPage: sourcePage })
                  }
                >
                  查看原书 <ExternalLink size={11} />
                </button>
              </div>
            )}
          </aside>
        )}
      </div>

      {/* Modal: Inline Flashcard Editor (416px wide, matches ReviewStudioPopovers.swift:292-571) */}
      {openMenu === "editCard" && currentCard && (
        <div className="modal-backdrop" onClick={() => setOpenMenu(null)}>
          <div className="modal-card" style={{ width: 430, padding: 18 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 12 }}>
              <span style={{ fontSize: 14.5, fontWeight: 600 }}>编辑复习卡片</span>
              <button className="icon-btn" style={{ width: 24, height: 24 }} onClick={() => setOpenMenu(null)}>
                <X size={14} />
              </button>
            </div>
            <div style={{ display: "flex", flexDirection: "column", gap: 10 }}>
              <div>
                <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 4 }}>卡片标题</div>
                <input
                  value={editTitle}
                  onChange={(e) => setEditTitle(e.target.value)}
                  style={{ width: "100%", padding: "7px 10px", borderRadius: 6, border: "0.5px solid var(--divider)", background: "var(--subtle-surface)", color: "var(--primary-text)", fontSize: 13 }}
                />
              </div>
              <div>
                <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 4 }}>
                  <span style={{ fontSize: 11.5, color: "var(--secondary-text)" }}>正面题干 / 挖空标记</span>
                  <button
                    style={{ fontSize: 11, color: "var(--accent)" }}
                    onClick={() => setEditPrompt((p) => `${p} {{c1::关键词}}`)}
                  >
                    + 插入挖空
                  </button>
                </div>
                <textarea
                  rows={3}
                  value={editPrompt}
                  onChange={(e) => setEditPrompt(e.target.value)}
                  style={{ width: "100%", padding: "7px 10px", borderRadius: 6, border: "0.5px solid var(--divider)", background: "var(--subtle-surface)", color: "var(--primary-text)", fontSize: 12.5, resize: "vertical" }}
                />
              </div>
              <div>
                <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 4 }}>背面答案 / 解析</div>
                <textarea
                  rows={3}
                  value={editBack}
                  onChange={(e) => setEditBack(e.target.value)}
                  style={{ width: "100%", padding: "7px 10px", borderRadius: 6, border: "0.5px solid var(--divider)", background: "var(--subtle-surface)", color: "var(--primary-text)", fontSize: 12.5, resize: "vertical" }}
                />
              </div>
              <div>
                <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 4 }}>标签（逗号或空格分隔）</div>
                <input
                  value={editTags}
                  onChange={(e) => setEditTags(e.target.value)}
                  placeholder="FSRS, 公式, 重点"
                  style={{ width: "100%", padding: "6px 10px", borderRadius: 6, border: "0.5px solid var(--divider)", background: "var(--subtle-surface)", color: "var(--primary-text)", fontSize: 12.5 }}
                />
              </div>
              <div>
                <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 5 }}>颜色标记</div>
                <div style={{ display: "grid", gridTemplateColumns: "repeat(8, 1fr)", gap: 6 }}>
                  {HIGHLIGHT_PALETTE.map((c, i) => (
                    <button
                      key={c.name}
                      onClick={() => setEditColor(i)}
                      style={{
                        width: 22,
                        height: 22,
                        borderRadius: "50%",
                        background: c.base,
                        border: editColor === i ? "2px solid var(--primary-text)" : "1px solid rgba(0,0,0,0.12)",
                      }}
                    />
                  ))}
                </div>
              </div>
              <div style={{ display: "flex", justifyContent: "flex-end", gap: 8, marginTop: 6 }}>
                <button className="pill-btn subtle" onClick={() => setOpenMenu(null)}>
                  取消
                </button>
                <button className="pill-btn primary" onClick={handleSaveCardEdit}>
                  保存修改
                </button>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* Modal: 365-Day Review Heatmap & FSRS Statistics */}
      {openMenu === "stats" && stats && (
        <div className="modal-backdrop" onClick={() => setOpenMenu(null)}>
          <div className="modal-card" style={{ width: 680, padding: 20 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 14 }}>
              <span style={{ fontSize: 15, fontWeight: 700 }}>FSRS v5 记忆曲线与年度复习热力图</span>
              <button className="icon-btn" onClick={() => setOpenMenu(null)}>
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
                    border: "0.5px solid var(--divider)",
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
