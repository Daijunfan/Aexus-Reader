import React, { useEffect, useMemo, useRef, useState } from "react";
import {
  Bookmark,
  BookOpen,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  Copy,
  FileText,
  FoldVertical,
  Highlighter,
  Layers,
  List,
  MessageSquarePlus,
  Network,
  PanelRight,
  PenTool,
  Play,
  ScanText,
  Scissors,
  Trash2,
  Undo2,
  X,
} from "lucide-react";
import { marked } from "marked";
import katex from "katex";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import {
  HIGHLIGHT_PALETTE,
  QUICK_SWATCH_INDICES,
  type AexusDocument,
  type CodablePoint,
  type CodableRect,
  type Excerpt,
  type PageAnnotation,
  type ParsedEpub,
  type PdfExtendedNote,
  type PdfRenderedTile,
  type PdfTextSpan,
  type ReaderToolMode,
} from "../../types/aexus";

interface Props {
  document: AexusDocument;
  studySetId: string;
  toolMode: ReaderToolMode;
  activeColorIndex: number;
  initialPage?: number;
  jumpRequest?: { pageIndex: number; excerptId?: string; nonce: number } | null;
  onExcerptCreated?: (ex: Excerpt, linkedTopicId?: string | null) => void;
  onSelectColor?: (idx: number) => void;
  onDocumentUpdated?: (doc: AexusDocument) => void;
  targetParentTopicId?: string | null;
  sheetIndex?: number;
  headerCenter?: React.ReactNode;
  headerRightExtra?: React.ReactNode;
  onFocusTopic?: (topicId: string) => void;
}

export const DocumentReaderPane: React.FC<Props> = ({
  document: doc,
  studySetId,
  toolMode,
  activeColorIndex,
  initialPage = 0,
  jumpRequest,
  onExcerptCreated,
  onSelectColor,
  onDocumentUpdated,
  targetParentTopicId,
  sheetIndex = 0,
  headerCenter,
  headerRightExtra,
  onFocusTopic,
}) => {
  const { theme, showToast, settings, setSetting } = useAexusStore();
  const isDark = theme === "darkBlack" || theme === "softGray";

  const [currentPage, setCurrentPage] = useState(initialPage || doc.currentPage || 0);
  const [zoom, setZoom] = useState(1.15);
  const [displayMode, setDisplayMode] = useState<"single" | "twoPage">("single");
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [drawerTab, setDrawerTab] = useState<"toc" | "bookmarks" | "excerpts" | "annotations" | "folds">("toc");

  // Format-specific payloads
  const [pdfTile, setPdfTile] = useState<PdfRenderedTile | null>(null);
  const [pdfTileRight, setPdfTileRight] = useState<PdfRenderedTile | null>(null);
  const [pdfError, setPdfError] = useState<string | null>(null);
  const [pdfSpans, setPdfSpans] = useState<PdfTextSpan[]>([]);
  const [epubData, setEpubData] = useState<ParsedEpub | null>(null);
  const [mdContent, setMdContent] = useState<string>("");
  const [mediaSrc, setMediaSrc] = useState<string>("");
  const handPanRef = useRef<{ x: number; y: number; scrollLeft: number; scrollTop: number; el: HTMLElement } | null>(null);

  // Annotations / Excerpts / Extended Notes
  const [excerpts, setExcerpts] = useState<Excerpt[]>([]);
  const [annotations, setAnnotations] = useState<PageAnnotation[]>([]);
  const [extendedNotes, setExtendedNotes] = useState<PdfExtendedNote[]>([]);
  const [showExtendedMargin, setShowExtendedMargin] = useState(false);

  // Interactive selection / OCR / drawing
  const [dragBox, setDragBox] = useState<{ startX: number; startY: number; curX: number; curY: number } | null>(null);
  const [activeStroke, setActiveStroke] = useState<CodablePoint[]>([]);
  const [pendingExcerpt, setPendingExcerpt] = useState<{
    text: string;
    rects: CodableRect[];
    screenX: number;
    screenY: number;
    kind?: "text" | "ocrText" | "rectImage";
  } | null>(null);
  const [pulseExcerptId, setPulseExcerptId] = useState<string | null>(null);
  const [selectedExcerptHud, setSelectedExcerptHud] = useState<{ excerpt: Excerpt; x: number; y: number } | null>(null);
  const [showAll16Colors, setShowAll16Colors] = useState(false);
  const [showReaderDisplayMenu, setShowReaderDisplayMenu] = useState(false);
  const [showPageJump, setShowPageJump] = useState(false);
  const [pageJumpInput, setPageJumpInput] = useState("");
  const [penWidth, setPenWidth] = useState<number>(2.5);

  // Media clip state
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const [clipStartMs, setClipStartMs] = useState<number>(0);

  // EPUB typography settings
  const epubFontSize = Number(settings["reader.epub-font-size"] ?? "16") || 16;
  const epubLineHeight = Number(settings["reader.epub-line-spacing"] ?? "1.65") || 1.65;

  const pageBoxRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    setCurrentPage(Math.min(Math.max(0, initialPage || doc.currentPage || 0), Math.max(0, doc.pageCount - 1)));
  }, [doc.id]);

  useEffect(() => {
    if (jumpRequest) {
      setCurrentPage(Math.max(0, Math.min(doc.pageCount - 1, jumpRequest.pageIndex)));
      if (jumpRequest.excerptId) {
        setPulseExcerptId(jumpRequest.excerptId);
        window.setTimeout(() => setPulseExcerptId(null), 1800);
      }
    }
  }, [jumpRequest?.nonce]);

  // Load excerpts, annotations, extended notes
  useEffect(() => {
    api.listExcerpts(studySetId || null, doc.id).then(setExcerpts).catch(() => {});
    api.listAnnotations(studySetId, doc.id, null).then(setAnnotations).catch(() => {});
    api.listExtendedNotes(studySetId, doc.id).then(setExtendedNotes).catch(() => {});
  }, [doc.id, studySetId]);

  // Persist reading page & progress (debounced)
  useEffect(() => {
    if (currentPage === doc.currentPage) return;
    const timer = window.setTimeout(() => {
      const prog = doc.pageCount > 1 ? currentPage / (doc.pageCount - 1) : 1;
      api.updateDocument({ ...doc, currentPage, readingProgress: prog }).catch(() => {});
    }, 650);
    return () => window.clearTimeout(timer);
  }, [currentPage, doc.id]);

  // Render PDF tile via Rust PDFium
  useEffect(() => {
    if (doc.format !== "pdf") return;
    let cancelled = false;
    setPdfError(null);
    api
      .renderPdfPage(doc.id, currentPage, zoom * 1.45, theme)
      .then((tile) => {
        if (!cancelled) {
          setPdfTile(tile);
          setPdfError(null);
        }
      })
      .catch((e) => {
        if (!cancelled) setPdfError(String(e));
      });
    api
      .getPdfTextSpans(doc.id, currentPage)
      .then((spans) => {
        if (!cancelled) setPdfSpans(spans);
      })
      .catch(() => {});

    if (displayMode === "twoPage" && currentPage + 1 < doc.pageCount) {
      api
        .renderPdfPage(doc.id, currentPage + 1, zoom * 1.25, theme)
        .then((tile) => {
          if (!cancelled) setPdfTileRight(tile);
        })
        .catch(() => {});
    } else {
      setPdfTileRight(null);
    }
    return () => {
      cancelled = true;
    };
  }, [doc.id, doc.format, currentPage, zoom, theme, displayMode]);

  // Load EPUB / Markdown / Image / Media content
  useEffect(() => {
    if (doc.format === "epub") {
      api.getEpubContent(doc.id).then(setEpubData).catch(() => {});
    } else if (doc.format === "markdown") {
      api.getMarkdownContent(doc.id).then(setMdContent).catch(() => {});
    } else if (doc.format === "image" || doc.format === "media") {
      api.readMediaBase64(doc.filePath).then(setMediaSrc).catch(() => {});
    }
  }, [doc.id, doc.format, doc.filePath]);

  const pageExcerpts = useMemo(
    () => excerpts.filter((e) => e.pageIndex === currentPage),
    [excerpts, currentPage]
  );
  const pageAnnotations = useMemo(
    () => annotations.filter((a) => a.pageIndex === currentPage),
    [annotations, currentPage]
  );
  const pageNotes = useMemo(
    () => extendedNotes.filter((n) => n.pageIndex === currentPage),
    [extendedNotes, currentPage]
  );
  const pageFolds = useMemo(
    () => (doc.pdfReadingFolds ?? []).filter((f) => f.bands.some((b) => b.pageIndex === currentPage)),
    [doc.pdfReadingFolds, currentPage]
  );

  const commitExcerpt = async (
    text: string,
    rects: CodableRect[],
    colorIdx: number,
    kind: "text" | "ocrText" | "rectImage" | "mediaClip" = "text",
    mediaRange?: { startMilliseconds: number; endMilliseconds: number } | null
  ) => {
    if (!text.trim()) return;
    try {
      const res = await api.createExcerpt({
        studySetId,
        documentId: doc.id,
        pageIndex: currentPage,
        text: text.trim(),
        colorIndex: colorIdx,
        rects,
        kind,
        mediaRange: mediaRange ?? null,
        autoAddToMindMap: !!studySetId,
        targetParentTopicId: targetParentTopicId ?? null,
        sheetIndex,
      });
      setExcerpts((prev) => [...prev, res.excerpt]);
      setPendingExcerpt(null);
      onExcerptCreated?.(res.excerpt, res.linkedTopicId);
      showToast(studySetId ? "已摘录高亮并同步至脑图" : "已创建高亮摘录");
    } catch (e) {
      showToast(`摘录失败：${String(e)}`);
    }
  };

  const handleToggleBookmark = async () => {
    const exists = doc.bookmarks.includes(currentPage);
    const nextBm = exists
      ? doc.bookmarks.filter((p) => p !== currentPage)
      : [...doc.bookmarks, currentPage].sort((a, b) => a - b);
    const updated = await api.updateDocument({ ...doc, bookmarks: nextBm });
    onDocumentUpdated?.(updated);
    showToast(exists ? `已取消第 ${currentPage + 1} 页书签` : `已添加第 ${currentPage + 1} 页书签`);
  };

  const handleAddFold = async () => {
    const fold = {
      id: crypto.randomUUID(),
      title: `第 ${currentPage + 1} 页折叠段`,
      bands: [{ pageIndex: currentPage, from: 0.45, to: 0.72 }],
      collapsed: true,
    };
    const nextFolds = [...(doc.pdfReadingFolds ?? []), fold];
    const updated = await api.updateDocument({ ...doc, pdfReadingFolds: nextFolds });
    onDocumentUpdated?.(updated);
    showToast("已创建书页折叠区域（可随时展开或取消）");
  };

  const handleAddExtendedNote = async (anchorY = 0.25) => {
    const note: PdfExtendedNote = {
      id: crypto.randomUUID(),
      documentID: doc.id,
      studySetID: studySetId,
      pageIndex: currentPage,
      anchorY,
      displayMode: "margin",
      blocks: [
        {
          id: crypto.randomUUID(),
          kind: "markdown",
          content: "在此输入页边扩展笔记，支持 Markdown 与 $LaTeX$ 公式...",
          drawingStrokes: [],
          createdAt: Date.now(),
        },
      ],
      revision: 0,
      updatedAt: Date.now(),
    };
    const saved = await api.saveExtendedNote(note);
    setExtendedNotes((prev) => [...prev, saved]);
    setShowExtendedMargin(true);
    showToast("已在页边创建扩展笔记");
  };

  const eraseNearPoint = async (nx: number, ny: number) => {
    const hit = pageAnnotations.find((ann) =>
      ann.points.some((p) => Math.hypot(p.x - nx, p.y - ny) < 0.035)
    );
    if (hit) {
      setAnnotations((prev) => prev.filter((a) => a.id !== hit.id));
      await api.deleteAnnotation(hit.id).catch(() => {});
    }
  };

  // Mouse handlers on PDF / Image overlay for hand pan, eraser, rect excerpt, OCR, ink pen & highlighter
  const handlePageMouseDown = (e: React.MouseEvent) => {
    const box = pageBoxRef.current?.getBoundingClientRect();
    if (!box) return;
    const nx = (e.clientX - box.left) / box.width;
    const ny = (e.clientY - box.top) / box.height;

    if (toolMode === "hand") {
      const scroller = pageBoxRef.current?.parentElement?.parentElement;
      if (scroller) {
        handPanRef.current = {
          x: e.clientX,
          y: e.clientY,
          scrollLeft: scroller.scrollLeft,
          scrollTop: scroller.scrollTop,
          el: scroller,
        };
      }
      return;
    }
    if (toolMode === "eraser") {
      eraseNearPoint(nx, ny);
      return;
    }
    if (toolMode === "extendNote") {
      handleAddExtendedNote(Math.max(0.05, Math.min(0.9, ny)));
      return;
    }
    if (toolMode === "pen" || toolMode === "highlighter") {
      setActiveStroke([{ x: nx, y: ny }]);
      return;
    }
    if (toolMode === "rectExcerpt" || toolMode === "ocrBox" || toolMode === "selectText") {
      setPendingExcerpt(null);
      setDragBox({ startX: nx, startY: ny, curX: nx, curY: ny });
    }
  };

  const handlePageMouseMove = (e: React.MouseEvent) => {
    if (handPanRef.current) {
      const h = handPanRef.current;
      h.el.scrollLeft = h.scrollLeft - (e.clientX - h.x);
      h.el.scrollTop = h.scrollTop - (e.clientY - h.y);
      return;
    }
    const box = pageBoxRef.current?.getBoundingClientRect();
    if (!box) return;
    const nx = Math.max(0, Math.min(1, (e.clientX - box.left) / box.width));
    const ny = Math.max(0, Math.min(1, (e.clientY - box.top) / box.height));
    if (toolMode === "eraser" && e.buttons === 1) {
      eraseNearPoint(nx, ny);
      return;
    }
    if (activeStroke.length > 0) {
      setActiveStroke((prev) => [...prev, { x: nx, y: ny }]);
    } else if (dragBox) {
      setDragBox((prev) => (prev ? { ...prev, curX: nx, curY: ny } : null));
    }
  };

  const handlePageMouseUp = async (e: React.MouseEvent) => {
    if (handPanRef.current) {
      handPanRef.current = null;
      return;
    }
    const box = pageBoxRef.current?.getBoundingClientRect();
    if (!box) return;

    if (activeStroke.length > 1) {
      const pts = activeStroke;
      setActiveStroke([]);
      const ann: PageAnnotation = {
        id: crypto.randomUUID(),
        studySetID: studySetId,
        documentID: doc.id,
        pageIndex: currentPage,
        kind: toolMode === "highlighter" ? "highlighterStroke" : "inkPen",
        points: pts,
        rect: { x: 0, y: 0, width: 1, height: 1, isNormalized: true },
        colorIndex: activeColorIndex,
        lineWidth: toolMode === "highlighter" ? Math.max(12, penWidth * 4) : penWidth,
        opacity: toolMode === "highlighter" ? 0.42 : 0.92,
        createdAt: Date.now(),
        inkLayerID: "default",
      };
      const saved = await api.saveAnnotation(ann);
      setAnnotations((prev) => [...prev, saved]);
      return;
    }

    if (dragBox) {
      const rx = Math.min(dragBox.startX, dragBox.curX);
      const ry = Math.min(dragBox.startY, dragBox.curY);
      const rw = Math.abs(dragBox.curX - dragBox.startX);
      const rh = Math.abs(dragBox.curY - dragBox.startY);
      setDragBox(null);
      if (rw < 0.015 || rh < 0.01) return;

      const normRect: CodableRect = { x: rx, y: ry, width: rw, height: rh, isNormalized: true };

      if (toolMode === "ocrBox") {
        showToast("正在运行系统原生离线 OCR 识别...");
        try {
          const ocr = await api.runOcrOnRegion(doc.id, currentPage, normRect);
          const txt = ocr.text || `离线 OCR 区域摘录 (P.${currentPage + 1})`;
          setPendingExcerpt({
            text: txt,
            rects: [normRect],
            screenX: e.clientX,
            screenY: e.clientY,
            kind: "ocrText",
          });
        } catch (err) {
          showToast(`离线 OCR：${String(err)}`);
        }
        return;
      }

      // Extract overlapping PDFium text spans inside drag rectangle
      const matchedSpans = pdfSpans.filter(
        (sp) =>
          sp.x + sp.width >= rx &&
          sp.x <= rx + rw &&
          sp.y + sp.height >= ry &&
          sp.y <= ry + rh
      );
      const text =
        matchedSpans.length > 0
          ? matchedSpans.map((s) => s.text).join(" ").trim()
          : `P.${currentPage + 1} 框选摘录片段`;
      const finalRects: CodableRect[] =
        toolMode === "selectText" && matchedSpans.length > 0
          ? matchedSpans.map((s) => ({ x: s.x, y: s.y, width: s.width, height: s.height, isNormalized: true }))
          : [normRect];
      setPendingExcerpt({
        text,
        rects: finalRects,
        screenX: e.clientX,
        screenY: e.clientY,
        kind: toolMode === "rectExcerpt" ? "rectImage" : "text",
      });
    }
  };

  // Native DOM text selection for Markdown & EPUB
  const handleRichTextMouseUp = (e: React.MouseEvent) => {
    const sel = window.getSelection()?.toString().trim();
    if (sel && sel.length >= 2) {
      setPendingExcerpt({
        text: sel,
        rects: [],
        screenX: e.clientX,
        screenY: e.clientY,
        kind: "text",
      });
    }
  };

  const renderedMarkdownHtml = useMemo(() => {
    if (doc.format !== "markdown" || !mdContent) return "";
    // Render $$...$$ and $...$ via KaTeX before marked
    const withMath = mdContent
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
    return marked.parse(withMath) as string;
  }, [doc.format, mdContent]);

  return (
    <div
      style={{
        display: "flex",
        flexDirection: "column",
        width: "100%",
        height: "100%",
        background: "var(--reader-backdrop)",
        position: "relative",
        overflow: "hidden",
      }}
    >
      {/* Reader Sub-toolbar (34px exact 1:1 with DocumentTabStripView.swift & hero-study-split.png) */}
      <div
        style={{
          height: 34,
          padding: "0 8px",
          background: "var(--doc-tab-bg)",
          borderBottom: "0.5px solid var(--divider)",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 6,
          flexShrink: 0,
          position: "relative",
        }}
      >
        <div style={{ display: "flex", alignItems: "center", gap: 3 }}>
          <button
            className={`icon-btn ${drawerOpen ? "active" : ""}`}
            style={{ width: 26, height: 26 }}
            title="目录 / 书签 / 摘录 / 标注侧栏"
            onClick={() => setDrawerOpen((v) => !v)}
          >
            <BookOpen size={14} strokeWidth={1.55} />
          </button>
          <button
            className={`icon-btn ${displayMode === "twoPage" ? "active" : ""}`}
            style={{ width: 26, height: 26 }}
            title="切换单页 / 双页阅读"
            onClick={() => setDisplayMode((m) => (m === "single" ? "twoPage" : "single"))}
          >
            <List size={14} strokeWidth={1.55} />
          </button>
        </div>

        {headerCenter ? (
          <div style={{ flex: 1, minWidth: 0, height: "100%", display: "flex", alignItems: "flex-end", gap: 4, overflowX: "auto" }}>
            {headerCenter}
          </div>
        ) : (
          <div
            style={{
              fontSize: 12,
              fontWeight: 500,
              color: "var(--primary-text)",
              overflow: "hidden",
              textOverflow: "ellipsis",
              whiteSpace: "nowrap",
              flex: 1,
              textAlign: "center",
            }}
          >
            {doc.title}
          </div>
        )}

        <div style={{ display: "flex", alignItems: "center", gap: 3, position: "relative" }}>
          {headerRightExtra}
          <button
            className="icon-btn"
            style={{ height: 26, padding: "0 5px", gap: 2 }}
            title="页面显示、书签、页边扩展笔记与书页折叠"
            onClick={(e) => {
              e.stopPropagation();
              setShowReaderDisplayMenu((v) => !v);
            }}
          >
            <PanelRight size={14} strokeWidth={1.55} />
            <ChevronDown size={10} />
          </button>

          {showReaderDisplayMenu && (
            <div
              onClick={(e) => e.stopPropagation()}
              style={{
                position: "absolute",
                top: 32,
                right: 0,
                width: 214,
                background: "var(--card-elevated)",
                border: "0.5px solid var(--card-border)",
                borderRadius: 10,
                boxShadow: "var(--shadow-popover)",
                padding: 8,
                zIndex: 700,
              }}
            >
              {doc.format === "pdf" && (
                <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", padding: "4px 6px", marginBottom: 6 }}>
                  <span style={{ fontSize: 12, color: "var(--secondary-text)" }}>页面缩放</span>
                  <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
                    <button className="icon-btn" style={{ width: 22, height: 22 }} onClick={() => setZoom((z) => Math.max(0.6, +(z - 0.15).toFixed(2)))}>
                      −
                    </button>
                    <span style={{ fontSize: 11.5, minWidth: 36, textAlign: "center", fontVariantNumeric: "tabular-nums" }}>
                      {Math.round(zoom * 100)}%
                    </span>
                    <button className="icon-btn" style={{ width: 22, height: 22 }} onClick={() => setZoom((z) => Math.min(2.4, +(z + 0.15).toFixed(2)))}>
                      +
                    </button>
                  </div>
                </div>
              )}
              {doc.format === "epub" && (
                <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", padding: "4px 6px", marginBottom: 6 }}>
                  <span style={{ fontSize: 12, color: "var(--secondary-text)" }}>EPUB 字号</span>
                  <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
                    <button className="icon-btn" style={{ width: 24, height: 22 }} onClick={() => setSetting("reader.epub-font-size", String(Math.max(12, epubFontSize - 2)))}>
                      A-
                    </button>
                    <span style={{ fontSize: 11.5 }}>{epubFontSize}</span>
                    <button className="icon-btn" style={{ width: 24, height: 22 }} onClick={() => setSetting("reader.epub-font-size", String(Math.min(32, epubFontSize + 2)))}>
                      A+
                    </button>
                  </div>
                </div>
              )}
              <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
              <button
                onClick={() => {
                  setShowReaderDisplayMenu(false);
                  handleToggleBookmark();
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12, display: "flex", alignItems: "center", gap: 7 }}
              >
                <Bookmark size={13} color={doc.bookmarks.includes(currentPage) ? "var(--accent)" : "var(--secondary-text)"} />
                {doc.bookmarks.includes(currentPage) ? "取消本页书签" : "添加本页书签"}
              </button>
              {doc.format === "pdf" && (
                <>
                  <button
                    onClick={() => {
                      setShowReaderDisplayMenu(false);
                      setShowExtendedMargin((v) => !v);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12, display: "flex", alignItems: "center", gap: 7 }}
                  >
                    <MessageSquarePlus size={13} color={showExtendedMargin ? "var(--accent)" : "var(--secondary-text)"} />
                    {showExtendedMargin ? "收起页边扩展笔记" : "开启页边扩展笔记"}
                  </button>
                  <button
                    onClick={() => {
                      setShowReaderDisplayMenu(false);
                      handleAddFold();
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12, display: "flex", alignItems: "center", gap: 7 }}
                  >
                    <FoldVertical size={13} color="var(--secondary-text)" />
                    折叠当前书页次要区域
                  </button>
                </>
              )}
            </div>
          )}
        </div>
      </div>

      {/* Main Reader Body + Optional Navigator Drawer + Optional Extended Margin Notes */}
      <div style={{ flex: 1, display: "flex", minHeight: 0, overflow: "hidden" }}>
        {/* Left/Side Navigator Drawer */}
        {drawerOpen && (
          <div
            style={{
              width: 236,
              background: "var(--sidebar-bg)",
              borderRight: "1px solid var(--divider)",
              display: "flex",
              flexDirection: "column",
              flexShrink: 0,
            }}
          >
            <div style={{ display: "flex", borderBottom: "1px solid var(--divider)", padding: 4, gap: 2 }}>
              {(
                [
                  ["toc", "目录"],
                  ["excerpts", "摘录"],
                  ["bookmarks", "书签"],
                  ["annotations", "手写"],
                ] as const
              ).map(([k, label]) => (
                <button
                  key={k}
                  onClick={() => setDrawerTab(k)}
                  style={{
                    flex: 1,
                    height: 24,
                    borderRadius: 5,
                    fontSize: 11,
                    fontWeight: drawerTab === k ? 600 : 400,
                    background: drawerTab === k ? "var(--selection-fill)" : "transparent",
                    color: drawerTab === k ? "var(--accent)" : "var(--secondary-text)",
                  }}
                >
                  {label}
                </button>
              ))}
            </div>
            <div style={{ flex: 1, overflowY: "auto", padding: 8 }}>
              {drawerTab === "toc" && (
                (doc.customToc ?? epubData?.toc ?? []).length > 0 ? (
                  (doc.customToc ?? epubData?.toc ?? []).map((item) => (
                    <button
                      key={item.id}
                      onClick={() => setCurrentPage(item.pageIndex)}
                      style={{
                        width: "100%",
                        textAlign: "left",
                        padding: "6px 8px",
                        borderRadius: 6,
                        fontSize: 12,
                        color: currentPage === item.pageIndex ? "var(--accent)" : "var(--primary-text)",
                        background: currentPage === item.pageIndex ? "var(--selection-fill)" : "transparent",
                        marginBottom: 2,
                      }}
                    >
                      {item.title}
                      <span style={{ float: "right", color: "var(--muted-text)", fontSize: 11 }}>
                        P.{item.pageIndex + 1}
                      </span>
                    </button>
                  ))
                ) : (
                  <div style={{ padding: 12, color: "var(--muted-text)", fontSize: 12 }}>暂无目录项</div>
                )
              )}

              {drawerTab === "excerpts" && (
                excerpts.length > 0 ? (
                  excerpts.map((ex) => {
                    const sw = HIGHLIGHT_PALETTE[ex.colorIndex] ?? HIGHLIGHT_PALETTE[0];
                    return (
                      <div
                        key={ex.id}
                        onClick={() => setCurrentPage(ex.pageIndex)}
                        style={{
                          padding: 8,
                          borderRadius: 7,
                          borderLeft: `3px solid ${sw.cardHeader}`,
                          background: "var(--subtle-surface)",
                          marginBottom: 8,
                          cursor: "pointer",
                          fontSize: 12,
                        }}
                      >
                        <div style={{ display: "flex", justifyContent: "space-between", fontSize: 10.5, color: "var(--muted-text)", marginBottom: 4 }}>
                          <span>P.{ex.pageIndex + 1}</span>
                          <button
                            className="icon-btn"
                            style={{ width: 18, height: 18 }}
                            onClick={async (e) => {
                              e.stopPropagation();
                              await api.deleteExcerpt(ex.id);
                              setExcerpts((prev) => prev.filter((x) => x.id !== ex.id));
                            }}
                          >
                            <Trash2 size={11} />
                          </button>
                        </div>
                        <div style={{ lineHeight: 1.4 }}>{ex.text}</div>
                      </div>
                    );
                  })
                ) : (
                  <div style={{ padding: 12, color: "var(--muted-text)", fontSize: 12 }}>在正文拖选即可创建 16 色摘录</div>
                )
              )}

              {drawerTab === "bookmarks" && (
                doc.bookmarks.length > 0 ? (
                  doc.bookmarks.map((p) => (
                    <button
                      key={p}
                      onClick={() => setCurrentPage(p)}
                      style={{
                        width: "100%",
                        textAlign: "left",
                        padding: "7px 8px",
                        borderRadius: 6,
                        fontSize: 12,
                      }}
                    >
                      第 {p + 1} 页书签
                    </button>
                  ))
                ) : (
                  <div style={{ padding: 12, color: "var(--muted-text)", fontSize: 12 }}>暂无书签</div>
                )
              )}

              {drawerTab === "annotations" && (
                <div>
                  <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 8 }}>
                    当前页共 {pageAnnotations.length} 条手写/标注
                  </div>
                  {pageAnnotations.map((a) => (
                    <div
                      key={a.id}
                      style={{
                        display: "flex",
                        justifyContent: "space-between",
                        alignItems: "center",
                        padding: "5px 6px",
                        borderRadius: 6,
                        background: "var(--subtle-surface)",
                        marginBottom: 4,
                        fontSize: 11.5,
                      }}
                    >
                      <span>{a.kind} ({a.points.length} 点)</span>
                      <button
                        className="icon-btn"
                        style={{ width: 20, height: 20 }}
                        onClick={async () => {
                          await api.deleteAnnotation(a.id);
                          setAnnotations((prev) => prev.filter((x) => x.id !== a.id));
                        }}
                      >
                        <Trash2 size={11} />
                      </button>
                    </div>
                  ))}
                </div>
              )}
            </div>
          </div>
        )}

        {/* Document Viewport */}
        <div
          style={{
            flex: 1,
            overflowY: "auto",
            overflowX: "auto",
            padding: "20px 24px 68px",
            display: "flex",
            justifyContent: "center",
            alignItems: "flex-start",
            gap: 16,
          }}
        >
          {/* PDFium High-DPI Tile Viewer */}
          {doc.format === "pdf" && (
            <div style={{ display: "flex", gap: 16, alignItems: "flex-start" }}>
              <div
                ref={pageBoxRef}
                onMouseDown={handlePageMouseDown}
                onMouseMove={handlePageMouseMove}
                onMouseUp={handlePageMouseUp}
                style={{
                  position: "relative",
                  background: "var(--reader-paper-bg)",
                  boxShadow: "var(--shadow-paper)",
                  borderRadius: 4,
                  overflow: "hidden",
                  width: pdfTile ? Math.round(pdfTile.pageWidthPt * zoom) : Math.round(595 * zoom),
                  minHeight: pdfTile ? Math.round(pdfTile.pageHeightPt * zoom) : Math.round(842 * zoom),
                  cursor:
                    toolMode === "hand"
                      ? "grab"
                      : toolMode === "eraser"
                        ? "cell"
                        : toolMode === "pen" || toolMode === "highlighter" || toolMode === "ocrBox" || toolMode === "rectExcerpt"
                          ? "crosshair"
                          : "text",
                }}
              >
                {pdfTile ? (
                  <img
                    src={`data:image/png;base64,${pdfTile.pngBase64}`}
                    alt={`Page ${currentPage + 1}`}
                    draggable={false}
                    style={{ width: "100%", height: "auto", display: "block", pointerEvents: "none" }}
                  />
                ) : pdfError ? (
                  <div style={{ padding: 48, textAlign: "center", color: "var(--status-danger)", fontSize: 13 }}>
                    PDF 渲染失败：{pdfError}
                  </div>
                ) : (
                  <div style={{ padding: 48, textAlign: "center", color: "var(--muted-text)" }}>
                    正在由 PDFium 离屏渲染第 {currentPage + 1} 页...
                  </div>
                )}

                {/* 16-Color Excerpt Highlights (clickable to inspect, recolor, jump to MindMap, or delete!) */}
                {pageExcerpts.map((ex) => {
                  const sw = HIGHLIGHT_PALETTE[ex.colorIndex] ?? HIGHLIGHT_PALETTE[0];
                  const isPulsing = pulseExcerptId === ex.id;
                  return ex.rects.map((r, ri) => (
                    <div
                      key={`${ex.id}-${ri}`}
                      title={`点击操作摘录：${ex.text}`}
                      onMouseDown={(e) => e.stopPropagation()}
                      onClick={(e) => {
                        e.stopPropagation();
                        setSelectedExcerptHud({ excerpt: ex, x: e.clientX, y: e.clientY });
                      }}
                      style={{
                        position: "absolute",
                        left: `${r.x * 100}%`,
                        top: `${r.y * 100}%`,
                        width: `${r.width * 100}%`,
                        height: `${r.height * 100}%`,
                        background: sw.base,
                        opacity: isDark ? 0.34 : 0.48,
                        mixBlendMode: isDark ? "screen" : "multiply",
                        borderRadius: 3,
                        outline: isPulsing ? "2.5px solid var(--accent)" : "none",
                        cursor: "pointer",
                      }}
                    />
                  ));
                })}

                {/* Page Folds Overlay */}
                {pageFolds.map((fold) =>
                  fold.bands
                    .filter((b) => b.pageIndex === currentPage)
                    .map((b, bi) => (
                      <div
                        key={`${fold.id}-${bi}`}
                        style={{
                          position: "absolute",
                          left: 0,
                          right: 0,
                          top: `${b.from * 100}%`,
                          height: fold.collapsed ? 28 : `${(b.to - b.from) * 100}%`,
                          background: isDark ? "rgba(40,44,52,0.92)" : "rgba(235,241,250,0.94)",
                          borderTop: "1.5px dashed var(--accent)",
                          borderBottom: "1.5px dashed var(--accent)",
                          display: "flex",
                          alignItems: "center",
                          justifyContent: "space-between",
                          padding: "0 14px",
                          fontSize: 11.5,
                          color: "var(--accent)",
                          zIndex: 8,
                        }}
                        onMouseDown={(e) => e.stopPropagation()}
                      >
                        <span>已折叠：{fold.title}</span>
                        <div style={{ display: "flex", gap: 8 }}>
                          <button
                            onClick={async () => {
                              const next = (doc.pdfReadingFolds ?? []).map((f) =>
                                f.id === fold.id ? { ...f, collapsed: !f.collapsed } : f
                              );
                              const updated = await api.updateDocument({ ...doc, pdfReadingFolds: next });
                              onDocumentUpdated?.(updated);
                            }}
                          >
                            {fold.collapsed ? "展开" : "收起"}
                          </button>
                          <button
                            onClick={async () => {
                              const next = (doc.pdfReadingFolds ?? []).filter((f) => f.id !== fold.id);
                              const updated = await api.updateDocument({ ...doc, pdfReadingFolds: next });
                              onDocumentUpdated?.(updated);
                            }}
                          >
                            移除
                          </button>
                        </div>
                      </div>
                    ))
                )}

                {/* SVG Ink Layer (Saved + Live Drawing) */}
                <svg
                  viewBox="0 0 1000 1000"
                  preserveAspectRatio="none"
                  style={{ position: "absolute", inset: 0, width: "100%", height: "100%", pointerEvents: "none" }}
                >
                  {pageAnnotations.map((a) => {
                    const sw = HIGHLIGHT_PALETTE[a.colorIndex] ?? HIGHLIGHT_PALETTE[7];
                    const d = a.points
                      .map((p, i) => `${i === 0 ? "M" : "L"} ${(p.x * 1000).toFixed(1)} ${(p.y * 1000).toFixed(1)}`)
                      .join(" ");
                    return (
                      <path
                        key={a.id}
                        d={d}
                        fill="none"
                        stroke={sw.cardHeader}
                        strokeWidth={a.lineWidth * 1.4}
                        strokeOpacity={a.opacity}
                        strokeLinecap="round"
                        strokeLinejoin="round"
                      />
                    );
                  })}
                  {activeStroke.length > 1 && (
                    <path
                      d={activeStroke
                        .map((p, i) => `${i === 0 ? "M" : "L"} ${(p.x * 1000).toFixed(1)} ${(p.y * 1000).toFixed(1)}`)
                        .join(" ")}
                      fill="none"
                      stroke={HIGHLIGHT_PALETTE[activeColorIndex]?.cardHeader ?? "#458FF4"}
                      strokeWidth={toolMode === "highlighter" ? 18 : 3.5}
                      strokeOpacity={toolMode === "highlighter" ? 0.42 : 0.9}
                      strokeLinecap="round"
                    />
                  )}
                </svg>

                {/* Live Drag Selection: real per-line PDFium span highlights for `selectText`, viewfinder L-ticks for `rectExcerpt`/`ocrBox`! */}
                {dragBox &&
                  (() => {
                    const rx = Math.min(dragBox.startX, dragBox.curX);
                    const ry = Math.min(dragBox.startY, dragBox.curY);
                    const rw = Math.abs(dragBox.curX - dragBox.startX);
                    const rh = Math.abs(dragBox.curY - dragBox.startY);
                    const sw = HIGHLIGHT_PALETTE[activeColorIndex] ?? HIGHLIGHT_PALETTE[1];
                    if (toolMode === "selectText" && pdfSpans.length > 0) {
                      const hits = pdfSpans.filter(
                        (sp) => sp.x + sp.width >= rx && sp.x <= rx + rw && sp.y + sp.height >= ry && sp.y <= ry + rh
                      );
                      if (hits.length > 0) {
                        return (
                          <>
                            {hits.map((sp, i) => (
                              <div
                                key={i}
                                style={{
                                  position: "absolute",
                                  left: `${sp.x * 100}%`,
                                  top: `${sp.y * 100}%`,
                                  width: `${sp.width * 100}%`,
                                  height: `${sp.height * 100}%`,
                                  background: sw.base,
                                  opacity: 0.42,
                                  mixBlendMode: isDark ? "screen" : "multiply",
                                  borderRadius: 2.5,
                                  pointerEvents: "none",
                                }}
                              />
                            ))}
                          </>
                        );
                      }
                    }
                    const accentCol = toolMode === "ocrBox" ? "var(--accent)" : sw.cardHeader;
                    return (
                      <div
                        style={{
                          position: "absolute",
                          left: `${rx * 100}%`,
                          top: `${ry * 100}%`,
                          width: `${rw * 100}%`,
                          height: `${rh * 100}%`,
                          border: `1.6px dashed ${accentCol}`,
                          background: toolMode === "ocrBox" ? "rgba(69, 143, 244, 0.14)" : `${sw.base}24`,
                          borderRadius: 2,
                          pointerEvents: "none",
                        }}
                      >
                        <span style={{ position: "absolute", top: -1, left: -1, width: 9, height: 9, borderTop: `2.4px solid ${accentCol}`, borderLeft: `2.4px solid ${accentCol}` }} />
                        <span style={{ position: "absolute", top: -1, right: -1, width: 9, height: 9, borderTop: `2.4px solid ${accentCol}`, borderRight: `2.4px solid ${accentCol}` }} />
                        <span style={{ position: "absolute", bottom: -1, left: -1, width: 9, height: 9, borderBottom: `2.4px solid ${accentCol}`, borderLeft: `2.4px solid ${accentCol}` }} />
                        <span style={{ position: "absolute", bottom: -1, right: -1, width: 9, height: 9, borderBottom: `2.4px solid ${accentCol}`, borderRight: `2.4px solid ${accentCol}` }} />
                      </div>
                    );
                  })()}
              </div>

              {/* Second Page in Two-Page Spread Mode */}
              {displayMode === "twoPage" && pdfTileRight && (
                <div
                  style={{
                    background: "var(--reader-paper-bg)",
                    boxShadow: "var(--shadow-paper)",
                    borderRadius: 4,
                    overflow: "hidden",
                    width: Math.round(pdfTileRight.pageWidthPt * zoom),
                  }}
                >
                  <img
                    src={`data:image/png;base64,${pdfTileRight.pngBase64}`}
                    alt={`Page ${currentPage + 2}`}
                    draggable={false}
                    style={{ width: "100%", height: "auto", display: "block" }}
                  />
                </div>
              )}
            </div>
          )}

          {/* EPUB Reader with Independent Typography Engine */}
          {doc.format === "epub" && (
            <div
              className="selectable-text"
              onMouseUp={handleRichTextMouseUp}
              style={{
                width: "100%",
                maxWidth: 740,
                background: "var(--reader-paper-bg)",
                color: "var(--reader-paper-ink)",
                boxShadow: "var(--shadow-paper)",
                borderRadius: 8,
                padding: "36px 44px",
                fontSize: epubFontSize,
                lineHeight: epubLineHeight,
              }}
              dangerouslySetInnerHTML={{
                __html: epubData?.chapters[currentPage]?.html ?? "<p>正在解析 EPUB 章节...</p>",
              }}
            />
          )}

          {/* Markdown / Office Reader with KaTeX Math */}
          {doc.format === "markdown" && (
            <article
              className="selectable-text"
              onMouseUp={handleRichTextMouseUp}
              style={{
                width: "100%",
                maxWidth: 760,
                background: "var(--reader-paper-bg)",
                color: "var(--reader-paper-ink)",
                boxShadow: "var(--shadow-paper)",
                borderRadius: 8,
                padding: "36px 44px",
                fontSize: 15,
                lineHeight: 1.75,
              }}
              dangerouslySetInnerHTML={{ __html: renderedMarkdownHtml }}
            />
          )}

          {/* Image Reader with Excerpt / Ink / OCR Overlays */}
          {doc.format === "image" && (
            <div
              ref={pageBoxRef}
              onMouseDown={handlePageMouseDown}
              onMouseMove={handlePageMouseMove}
              onMouseUp={handlePageMouseUp}
              style={{
                position: "relative",
                maxWidth: "90%",
                cursor: toolMode === "hand" ? "grab" : "crosshair",
              }}
            >
              {mediaSrc && (
                <img
                  src={mediaSrc}
                  alt={doc.title}
                  draggable={false}
                  style={{ maxWidth: "100%", display: "block", borderRadius: 6, boxShadow: "var(--shadow-paper)" }}
                />
              )}
              {pageExcerpts.map((ex) => {
                const sw = HIGHLIGHT_PALETTE[ex.colorIndex] ?? HIGHLIGHT_PALETTE[0];
                return ex.rects.map((r, ri) => (
                  <div
                    key={`img-${ex.id}-${ri}`}
                    title={ex.text}
                    style={{
                      position: "absolute",
                      left: `${r.x * 100}%`,
                      top: `${r.y * 100}%`,
                      width: `${r.width * 100}%`,
                      height: `${r.height * 100}%`,
                      background: sw.base,
                      opacity: 0.42,
                      border: `1.5px solid ${sw.cardHeader}`,
                      borderRadius: 3,
                      pointerEvents: "none",
                    }}
                  />
                ));
              })}
              {dragBox && (
                <div
                  style={{
                    position: "absolute",
                    left: `${Math.min(dragBox.startX, dragBox.curX) * 100}%`,
                    top: `${Math.min(dragBox.startY, dragBox.curY) * 100}%`,
                    width: `${Math.abs(dragBox.curX - dragBox.startX) * 100}%`,
                    height: `${Math.abs(dragBox.curY - dragBox.startY) * 100}%`,
                    background: "rgba(69, 143, 244, 0.16)",
                    border: "1.5px dashed var(--accent)",
                    borderRadius: 3,
                    pointerEvents: "none",
                  }}
                />
              )}
            </div>
          )}

          {/* Audio / Video Reader with Millisecond Clip Excerpting */}
          {doc.format === "media" && (
            <div
              style={{
                width: "100%",
                maxWidth: 760,
                background: "var(--card-bg)",
                border: "1px solid var(--divider)",
                borderRadius: 10,
                padding: 20,
              }}
            >
              {mediaSrc && (
                <video
                  ref={videoRef}
                  src={mediaSrc}
                  controls
                  style={{ width: "100%", borderRadius: 8, background: "#000", maxHeight: 420 }}
                />
              )}
              <div style={{ display: "flex", alignItems: "center", gap: 10, marginTop: 14 }}>
                <button
                  className="pill-btn subtle"
                  onClick={() => {
                    const ms = Math.round((videoRef.current?.currentTime ?? 0) * 1000);
                    setClipStartMs(ms);
                    showToast(`已标记片段起点：${(ms / 1000).toFixed(2)}s`);
                  }}
                >
                  <Play size={13} /> 标记起点 ({(clipStartMs / 1000).toFixed(1)}s)
                </button>
                <button
                  className="pill-btn primary"
                  onClick={() => {
                    const endMs = Math.round((videoRef.current?.currentTime ?? 0) * 1000);
                    const label = `音视频片段 [${(clipStartMs / 1000).toFixed(2)}s – ${(endMs / 1000).toFixed(2)}s]`;
                    commitExcerpt(label, [], activeColorIndex, "mediaClip", {
                      startMilliseconds: Math.min(clipStartMs, endMs),
                      endMilliseconds: Math.max(clipStartMs, endMs),
                    });
                  }}
                >
                  <Scissors size={13} /> 摘录此时间片段至脑图
                </button>
              </div>
            </div>
          )}
        </div>

        {/* Right Margin Extended Notes Column */}
        {showExtendedMargin && (
          <div
            style={{
              width: 264,
              background: "var(--sidebar-bg)",
              borderLeft: "1px solid var(--divider)",
              display: "flex",
              flexDirection: "column",
              flexShrink: 0,
            }}
          >
            <div
              style={{
                padding: "10px 12px",
                borderBottom: "1px solid var(--divider)",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
              }}
            >
              <span style={{ fontWeight: 600, fontSize: 12.5 }}>页边扩展笔记 (P.{currentPage + 1})</span>
              <div style={{ display: "flex", gap: 4 }}>
                <button className="icon-btn" title="新增扩展笔记" onClick={() => handleAddExtendedNote(0.25)}>
                  <MessageSquarePlus size={14} />
                </button>
                <button className="icon-btn" onClick={() => setShowExtendedMargin(false)}>
                  <X size={14} />
                </button>
              </div>
            </div>
            <div style={{ flex: 1, overflowY: "auto", padding: 10, display: "flex", flexDirection: "column", gap: 10 }}>
              {pageNotes.length === 0 ? (
                <div style={{ fontSize: 12, color: "var(--muted-text)", padding: 12 }}>
                  本页暂无扩展笔记，点击右上角图标即可在页边记录推导、公式或批注。
                </div>
              ) : (
                pageNotes.map((note) => (
                  <div
                    key={note.id}
                    style={{
                      background: "var(--card-bg)",
                      border: "1px solid var(--card-border)",
                      borderRadius: 8,
                      padding: 10,
                    }}
                  >
                    <div style={{ display: "flex", justifyContent: "space-between", marginBottom: 6, fontSize: 11, color: "var(--muted-text)" }}>
                      <span>锚点 {Math.round(note.anchorY * 100)}%</span>
                      <button
                        className="icon-btn"
                        style={{ width: 18, height: 18 }}
                        onClick={async () => {
                          await api.deleteExtendedNote(note.id);
                          setExtendedNotes((prev) => prev.filter((x) => x.id !== note.id));
                        }}
                      >
                        <Trash2 size={11} />
                      </button>
                    </div>
                    <textarea
                      value={note.blocks[0]?.content ?? ""}
                      onChange={async (e) => {
                        const updated: PdfExtendedNote = {
                          ...note,
                          blocks: [
                            {
                              ...(note.blocks[0] ?? {
                                id: crypto.randomUUID(),
                                kind: "markdown",
                                drawingStrokes: [],
                                createdAt: Date.now(),
                              }),
                              content: e.target.value,
                            },
                          ],
                        };
                        setExtendedNotes((prev) => prev.map((x) => (x.id === note.id ? updated : x)));
                        await api.saveExtendedNote(updated);
                      }}
                      rows={4}
                      style={{
                        width: "100%",
                        border: "none",
                        background: "transparent",
                        color: "var(--primary-text)",
                        fontSize: 12,
                        resize: "vertical",
                        outline: "none",
                      }}
                    />
                  </div>
                ))
              )}
            </div>
          </div>
        )}
      </div>

      {/* Floating Pen-Box Capsule (36px tall, shown when pen/highlighter/eraser active, matches AnnotationToolbarCapsule) */}
      {(toolMode === "pen" || toolMode === "highlighter" || toolMode === "eraser") && (
        <div
          onClick={(e) => e.stopPropagation()}
          style={{
            position: "absolute",
            top: 44,
            left: "50%",
            transform: "translateX(-50%)",
            height: 36,
            padding: "0 12px",
            borderRadius: 18,
            background: "var(--floating-bar-bg)",
            border: "0.5px solid var(--card-border)",
            boxShadow: "var(--shadow-hud)",
            display: "flex",
            alignItems: "center",
            gap: 10,
            zIndex: 55,
          }}
        >
          <span style={{ fontSize: 11.5, fontWeight: 500, color: "var(--secondary-text)" }}>
            {toolMode === "pen" ? "钢笔" : toolMode === "highlighter" ? "荧光笔" : "橡皮擦"}
          </span>
          <div style={{ width: 0.5, height: 14, background: "var(--divider)" }} />
          <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
            {[1.5, 2.5, 5.0].map((w) => (
              <button
                key={w}
                onClick={() => setPenWidth(w)}
                title={`线宽 ${w}pt`}
                style={{
                  width: 22,
                  height: 22,
                  borderRadius: "50%",
                  background: penWidth === w ? "var(--selection-fill)" : "transparent",
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                }}
              >
                <span
                  style={{
                    width: w * 2 + 2,
                    height: w * 2 + 2,
                    borderRadius: "50%",
                    background: penWidth === w ? "var(--accent)" : "var(--primary-text)",
                  }}
                />
              </button>
            ))}
          </div>
          <div style={{ width: 0.5, height: 14, background: "var(--divider)" }} />
          <div style={{ display: "flex", alignItems: "center", gap: 5 }}>
            {QUICK_SWATCH_INDICES.map((ci) => (
              <button
                key={ci}
                onClick={() => onSelectColor?.(ci)}
                style={{
                  width: 16,
                  height: 16,
                  borderRadius: "50%",
                  background: HIGHLIGHT_PALETTE[ci].base,
                  border: activeColorIndex === ci ? "2px solid var(--primary-text)" : "0.5px solid rgba(0,0,0,0.2)",
                }}
              />
            ))}
          </div>
          <div style={{ width: 0.5, height: 14, background: "var(--divider)" }} />
          <button
            className="icon-btn"
            style={{ width: 24, height: 24 }}
            title="撤销最后一笔"
            onClick={async () => {
              const last = annotations[annotations.length - 1];
              if (!last) return;
              await api.deleteAnnotation(last.id);
              setAnnotations((prev) => prev.slice(0, -1));
            }}
          >
            <Undo2 size={13} />
          </button>
        </div>
      )}

      {/* Existing Excerpt Action Popover (when clicking any existing highlight on PDF!) */}
      {selectedExcerptHud && (
        <div
          onClick={(e) => e.stopPropagation()}
          style={{
            position: "fixed",
            left: Math.max(16, Math.min(window.innerWidth - 360, selectedExcerptHud.x - 160)),
            top: Math.max(56, selectedExcerptHud.y - 58),
            background: "rgba(38, 40, 46, 0.96)",
            color: "#FFFFFF",
            borderRadius: 9,
            padding: "7px 10px",
            boxShadow: "var(--shadow-hud)",
            display: "flex",
            flexDirection: "column",
            gap: 8,
            zIndex: 620,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <button
              style={{ fontSize: 11.5, color: "#D8DCE5", display: "inline-flex", alignItems: "center", gap: 3 }}
              onClick={() => {
                navigator.clipboard?.writeText(selectedExcerptHud.excerpt.text);
                showToast("已复制摘录内容");
                setSelectedExcerptHud(null);
              }}
            >
              <Copy size={12} /> 复制
            </button>
            {selectedExcerptHud.excerpt.linkedNodeID && onFocusTopic && (
              <button
                style={{ fontSize: 11.5, color: "#6EB5FF", fontWeight: 600, display: "inline-flex", alignItems: "center", gap: 3 }}
                onClick={() => {
                  onFocusTopic(selectedExcerptHud.excerpt.linkedNodeID!);
                  setSelectedExcerptHud(null);
                }}
              >
                <Network size={12} /> 定位脑图
              </button>
            )}
            <div style={{ width: 0.5, height: 14, background: "rgba(255,255,255,0.22)" }} />
            <div style={{ display: "flex", alignItems: "center", gap: 5 }}>
              {QUICK_SWATCH_INDICES.map((ci) => (
                <button
                  key={ci}
                  onClick={async () => {
                    const updated = await api.updateExcerpt({
                      ...selectedExcerptHud.excerpt,
                      colorIndex: ci,
                    });
                    setExcerpts((prev) => prev.map((x) => (x.id === updated.id ? updated : x)));
                    setSelectedExcerptHud(null);
                  }}
                  style={{
                    width: 15,
                    height: 15,
                    borderRadius: "50%",
                    background: HIGHLIGHT_PALETTE[ci].base,
                    border: selectedExcerptHud.excerpt.colorIndex === ci ? "2px solid #FFF" : "1px solid rgba(255,255,255,0.35)",
                  }}
                />
              ))}
            </div>
            <div style={{ width: 0.5, height: 14, background: "rgba(255,255,255,0.22)" }} />
            <button
              style={{ color: "#FF7875", display: "inline-flex", alignItems: "center" }}
              title="删除此摘录"
              onClick={async () => {
                await api.deleteExcerpt(selectedExcerptHud.excerpt.id);
                setExcerpts((prev) => prev.filter((x) => x.id !== selectedExcerptHud.excerpt.id));
                setSelectedExcerptHud(null);
                showToast("已删除摘录");
              }}
            >
              <Trash2 size={13} />
            </button>
            <button style={{ color: "#AAA" }} onClick={() => setSelectedExcerptHud(null)}>
              <X size={13} />
            </button>
          </div>
        </div>
      )}

      {/* Floating Excerpt Action HUD (dark capsule with Copy + 16-Color Palette + Excerpt + Cloze) */}
      {pendingExcerpt && (
        <div
          style={{
            position: "fixed",
            left: Math.max(16, Math.min(window.innerWidth - 360, pendingExcerpt.screenX - 160)),
            top: Math.max(56, pendingExcerpt.screenY - 56),
            background: "rgba(40, 42, 48, 0.96)",
            color: "#FFFFFF",
            borderRadius: 9,
            padding: "7px 10px",
            boxShadow: "var(--shadow-hud)",
            display: "flex",
            flexDirection: "column",
            gap: 8,
            zIndex: 600,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 7 }}>
            <button
              style={{ fontSize: 11.5, color: "#D8DCE5", display: "inline-flex", alignItems: "center", gap: 3 }}
              onClick={() => {
                navigator.clipboard?.writeText(pendingExcerpt.text);
                showToast("已复制选中文本");
                setPendingExcerpt(null);
              }}
            >
              <Copy size={11.5} /> 复制
            </button>
            <div style={{ width: 0.5, height: 14, background: "rgba(255,255,255,0.22)" }} />
            {QUICK_SWATCH_INDICES.map((ci) => {
              const sw = HIGHLIGHT_PALETTE[ci];
              return (
                <button
                  key={ci}
                  title={`以${sw.name}摘录`}
                  onClick={() => {
                    onSelectColor?.(ci);
                    commitExcerpt(pendingExcerpt.text, pendingExcerpt.rects, ci, pendingExcerpt.kind);
                  }}
                  style={{
                    width: 17,
                    height: 17,
                    borderRadius: "50%",
                    background: sw.base,
                    border: activeColorIndex === ci ? "2px solid #FFFFFF" : "1px solid rgba(255,255,255,0.38)",
                  }}
                />
              );
            })}
            <button
              style={{ fontSize: 10.5, color: "#C5CBD6", padding: "0 3px" }}
              title="展开全部 16 色"
              onClick={() => setShowAll16Colors((v) => !v)}
            >
              16色
            </button>
            <div style={{ width: 0.5, height: 14, background: "rgba(255,255,255,0.22)" }} />
            <button
              style={{ fontSize: 11.5, fontWeight: 600, color: "#6EB5FF" }}
              onClick={() =>
                commitExcerpt(
                  pendingExcerpt.text,
                  pendingExcerpt.rects,
                  activeColorIndex,
                  pendingExcerpt.kind
                )
              }
            >
              摘录
            </button>
            <button
              style={{ fontSize: 11.5, color: "#D8D8D8" }}
              onClick={() => {
                const cloze = `{{c1::${pendingExcerpt.text}}}`;
                commitExcerpt(cloze, pendingExcerpt.rects, activeColorIndex, pendingExcerpt.kind);
              }}
            >
              挖空
            </button>
            <button style={{ color: "#AAA" }} onClick={() => setPendingExcerpt(null)}>
              <X size={13} />
            </button>
          </div>
          {showAll16Colors && (
            <div style={{ display: "grid", gridTemplateColumns: "repeat(8, 1fr)", gap: 6, paddingTop: 4, borderTop: "0.5px solid rgba(255,255,255,0.16)" }}>
              {HIGHLIGHT_PALETTE.map((sw, ci) => (
                <button
                  key={sw.name}
                  title={sw.name}
                  onClick={() => {
                    onSelectColor?.(ci);
                    commitExcerpt(pendingExcerpt.text, pendingExcerpt.rects, ci, pendingExcerpt.kind);
                  }}
                  style={{
                    width: 18,
                    height: 18,
                    borderRadius: "50%",
                    background: sw.base,
                    border: activeColorIndex === ci ? "2px solid #FFF" : "1px solid rgba(255,255,255,0.35)",
                  }}
                />
              ))}
            </div>
          )}
        </div>
      )}

      {/* Bottom Floating Page Progress Rail (clickable `1 / 3` PageJumpPopover matching ReaderProgressRailView.swift!) */}
      {doc.pageCount > 1 && (
        <div
          style={{
            position: "absolute",
            left: 0,
            right: 0,
            bottom: 0,
            padding: "0 16px 10px",
            display: "flex",
            flexDirection: "column",
            alignItems: "center",
            gap: 6,
            pointerEvents: "none",
          }}
        >
          <div style={{ position: "relative", pointerEvents: "auto" }}>
            {showPageJump && (
              <div
                style={{
                  position: "absolute",
                  bottom: 28,
                  left: "50%",
                  transform: "translateX(-50%)",
                  width: 150,
                  padding: 8,
                  borderRadius: 8,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  boxShadow: "var(--shadow-popover)",
                  display: "flex",
                  gap: 6,
                  alignItems: "center",
                  zIndex: 60,
                }}
              >
                <input
                  autoFocus
                  type="number"
                  min={1}
                  max={doc.pageCount}
                  value={pageJumpInput}
                  onChange={(e) => setPageJumpInput(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") {
                      const n = Math.max(1, Math.min(doc.pageCount, Number(pageJumpInput) || 1));
                      setCurrentPage(n - 1);
                      setShowPageJump(false);
                    } else if (e.key === "Escape") {
                      setShowPageJump(false);
                    }
                  }}
                  placeholder={`1–${doc.pageCount}`}
                  style={{
                    width: 68,
                    padding: "3px 6px",
                    borderRadius: 5,
                    border: "0.5px solid var(--divider)",
                    background: "var(--subtle-surface)",
                    color: "var(--primary-text)",
                    fontSize: 12,
                  }}
                />
                <button
                  className="pill-btn primary"
                  style={{ height: 24, fontSize: 11.5, padding: "0 8px" }}
                  onClick={() => {
                    const n = Math.max(1, Math.min(doc.pageCount, Number(pageJumpInput) || 1));
                    setCurrentPage(n - 1);
                    setShowPageJump(false);
                  }}
                >
                  跳转
                </button>
              </div>
            )}
            <button
              onClick={() => {
                setPageJumpInput(String(currentPage + 1));
                setShowPageJump((v) => !v);
              }}
              title="点击输入页码快速跳转"
              style={{
                padding: "2px 18px",
                height: 22,
                borderRadius: 6,
                background: isDark ? "rgba(61, 63, 70, 0.95)" : "rgba(110, 114, 122, 0.94)",
                color: "#FFFFFF",
                fontSize: 11.5,
                fontWeight: 500,
                fontVariantNumeric: "tabular-nums",
                boxShadow: "0 1px 4px rgba(0,0,0,0.18)",
              }}
            >
              {currentPage + 1} / {doc.pageCount}
            </button>
          </div>
          <div
            style={{
              width: "100%",
              display: "flex",
              alignItems: "center",
              gap: 10,
              pointerEvents: "auto",
            }}
          >
            <button
              onClick={() => setCurrentPage((p) => Math.max(0, p - 1))}
              disabled={currentPage === 0}
              style={{
                width: 22,
                height: 22,
                borderRadius: "50%",
                background: isDark ? "rgba(86,89,97,0.85)" : "rgba(180,184,192,0.85)",
                color: "#FFFFFF",
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
              }}
            >
              <ChevronLeft size={13} />
            </button>
            <input
              type="range"
              min={0}
              max={Math.max(0, doc.pageCount - 1)}
              value={currentPage}
              onChange={(e) => setCurrentPage(Number(e.target.value))}
              style={{ flex: 1, accentColor: "var(--primary-text)", height: 3 }}
            />
            <button
              onClick={() => setCurrentPage((p) => Math.min(doc.pageCount - 1, p + 1))}
              disabled={currentPage >= doc.pageCount - 1}
              style={{
                width: 22,
                height: 22,
                borderRadius: "50%",
                background: isDark ? "rgba(86,89,97,0.85)" : "rgba(180,184,192,0.85)",
                color: "#FFFFFF",
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
              }}
            >
              <ChevronRight size={13} />
            </button>
          </div>
        </div>
      )}
    </div>
  );
};
