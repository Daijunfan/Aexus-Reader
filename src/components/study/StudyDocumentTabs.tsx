import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { ChevronLeft, ChevronRight } from "lucide-react";
import { isTauri } from "@tauri-apps/api/core";
import { useText } from "../../store/i18n";
import { handleNativeDocumentPointerDown, wasNativeDragClickSuppressed } from "../../store/nativeFileDrag";
import type { AexusDocument } from "../../types/aexus";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { focusReaderViewport } from "../reader/readerPaging";
import type { useReaderOrganizer } from "../reader/useReaderOrganizer";
import { DocumentTabPreview } from "./StudyDocumentStrip";
import { orderedTabs } from "./studyLiveControls";

export function StudyAttachPanel({ documents, linked, onAttach }: {
  documents: AexusDocument[];
  linked: string[];
  onAttach: (id: string) => void;
}) {
  const t = useText();
  const [query, setQuery] = useState("");
  const candidates = useMemo(() => {
    const mounted = new Set(linked);
    return documents.filter(d => !d.isTrashed && !mounted.has(d.id));
  }, [documents, linked]);
  const trimmed = query.trim().toLocaleLowerCase();
  const rows = candidates.filter(d => !trimmed || d.title.toLocaleLowerCase().includes(trimmed));
  return <div className="sp-attach">
    <div className="sp-attach-header">
      <strong>{t("管理学习集关联的文档", "Attach Documents to Study Set")}</strong>
    </div>
    <label className="sp-attach-search">
      <ReaderGlyph kind="search" size={13}/>
      <input autoFocus type="search" aria-label={t("筛选文档", "Filter documents")} placeholder={t("搜索未关联文档…", "Search available documents…")} value={query} onChange={e => setQuery(e.target.value)}/>
    </label>
    <div className="sp-attach-list">
      {rows.length ? rows.map(d => <button key={d.id} type="button" className="sp-attach-row" title={d.title} onClick={() => onAttach(d.id)}>
        <ReaderGlyph kind={d.format === "epub" ? "notebook" : "singleDocument"} size={15}/>
        <span className="sp-attach-text">
          <b>{d.title}</b>
          <small>{d.format.toUpperCase()} · {Math.max(1, d.pageCount || 1)} {d.format === "epub" ? t("章", "ch.") : t("页", "pp.")}</small>
        </span>
        <span className="sp-attach-plus"><ReaderGlyph kind="plus" size={13}/></span>
      </button>) : <div className="sp-attach-empty">
        <ReaderGlyph kind="singleDocument" size={22}/>
        <p>{t("没有可关联的文档", "No available documents to attach")}</p>
      </div>}
    </div>
  </div>;
}

export function StudyDocumentTabs({
  showTabs,
  tabs,
  activeDoc,
  referenceID,
  stageRef,
  organizer,
  onActivate,
  onCloseTab,
  onMoveTabs,
  onContextMenu,
}: {
  showTabs: boolean;
  tabs: AexusDocument[];
  activeDoc: AexusDocument | undefined;
  referenceID: string | null;
  stageRef: React.RefObject<HTMLDivElement | null>;
  organizer: ReturnType<typeof useReaderOrganizer>;
  onActivate: (id: string) => boolean;
  onCloseTab: (id: string) => void;
  onMoveTabs: (order: string[]) => void;
  onContextMenu: (doc: AexusDocument) => void;
}) {
  const t = useText();
  const stripRef = useRef<HTMLDivElement>(null);
  const [overflow, setOverflow] = useState({ left: false, right: false });

  const syncOverflow = useCallback(() => {
    const strip = stripRef.current;
    if (!strip) {
      setOverflow(prev => (prev.left || prev.right ? { left: false, right: false } : prev));
      return;
    }
    const maxScroll = strip.scrollWidth - strip.clientWidth;
    const left = strip.scrollLeft > 2;
    const right = maxScroll > 2 && strip.scrollLeft < maxScroll - 2;
    setOverflow(prev => (prev.left === left && prev.right === right ? prev : { left, right }));
  }, []);

  const ensureSelectedTabVisible = useCallback(() => {
    const strip = stripRef.current;
    const selectedTab = strip?.querySelector<HTMLElement>(".study-tab.selected");
    if (strip && selectedTab && strip.scrollWidth > strip.clientWidth) {
      const safeRight = 26;
      const safeLeft = 20;
      const tabLeft = selectedTab.offsetLeft;
      const tabWidth = selectedTab.offsetWidth;
      const tabRight = tabLeft + tabWidth;
      const viewLeft = strip.scrollLeft;
      const viewRight = viewLeft + strip.clientWidth;
      if (tabWidth >= strip.clientWidth - safeRight) {
        strip.scrollLeft = tabLeft;
      } else if (tabRight > viewRight - safeRight) {
        strip.scrollLeft = Math.max(0, tabRight - strip.clientWidth + safeRight);
      } else if (tabLeft < viewLeft + safeLeft) {
        strip.scrollLeft = Math.max(0, tabLeft - safeLeft);
      }
    }
    syncOverflow();
  }, [syncOverflow]);

  useLayoutEffect(() => {
    if (!showTabs) return;
    ensureSelectedTabVisible();
  }, [activeDoc?.id, showTabs, tabs.length, ensureSelectedTabVisible]);

  useEffect(() => {
    if (!showTabs) return;
    const strip = stripRef.current;
    if (!strip) return;
    ensureSelectedTabVisible();
    let lastWidth = strip.clientWidth;
    const ro = typeof ResizeObserver === "function" ? new ResizeObserver(() => {
      if (strip.clientWidth !== lastWidth) {
        lastWidth = strip.clientWidth;
        ensureSelectedTabVisible();
      } else {
        syncOverflow();
      }
    }) : null;
    ro?.observe(strip);
    return () => { ro?.disconnect(); };
  }, [showTabs, tabs.length, ensureSelectedTabVisible, syncOverflow]);

  const scrollStrip = (delta: number) => {
    const strip = stripRef.current;
    if (!strip) return;
    strip.scrollBy({ left: delta, behavior: "smooth" });
  };

  if (!showTabs) {
    return (
      <b
        className="study-current-title"
        title={activeDoc?.title}
        onPointerDown={activeDoc && isTauri() ? e => handleNativeDocumentPointerDown(e, () => [activeDoc.id]) : undefined}
      >
        {activeDoc?.title}
      </b>
    );
  }

  const nativeTabDrag = isTauri();
  return (
    <div className="study-doc-tabs-wrap">
      {overflow.left && (
        <button
          type="button"
          className="study-tab-scroll"
          aria-label={t("向左滚动标签", "Scroll tabs left")}
          onClick={() => scrollStrip(-180)}
        >
          <ChevronLeft size={13} />
        </button>
      )}
      <div
        ref={stripRef}
        className="study-doc-tabs"
        role="tablist"
        data-overflow-left={overflow.left ? "true" : undefined}
        data-overflow-right={overflow.right ? "true" : undefined}
        onScroll={syncOverflow}
      >
        {tabs.map(d => (
          <div
            className={"study-tab" + (activeDoc?.id === d.id ? " selected" : "")}
            key={d.id}
            onContextMenu={e => { e.preventDefault(); onContextMenu(d); }}
          >
            <button
              role="tab"
              draggable={!nativeTabDrag}
              onPointerDown={nativeTabDrag ? e => {
                const stripEl = e.currentTarget.closest<HTMLElement>(".study-doc-tabs");
                let lastOverId: string | null = null;
                handleNativeDocumentPointerDown(e, () => [d.id], {
                  verticalExitBand: () => stripEl?.getBoundingClientRect() ?? null,
                  onHorizontalReorder: (clientX, clientY) => {
                    const over = document.elementFromPoint(clientX, clientY)?.closest<HTMLElement>("[data-tab-document]");
                    const overId = over?.dataset.tabDocument;
                    if (!overId || overId === d.id || overId === lastOverId) return;
                    const current = stripEl
                      ? Array.from(stripEl.querySelectorAll<HTMLElement>("[data-tab-document]"), el => el.dataset.tabDocument ?? "").filter(Boolean)
                      : tabs.map(item => item.id);
                    const from = current.indexOf(d.id);
                    const to = current.indexOf(overId);
                    if (from < 0 || to < 0 || from === to) return;
                    lastOverId = overId;
                    onMoveTabs(orderedTabs(current, d.id, from < to ? { after: overId } : { before: overId }));
                  },
                });
              } : undefined}
              onDragStart={nativeTabDrag ? e => e.preventDefault() : e => {
                e.dataTransfer.effectAllowed = "move";
                e.dataTransfer.setData("application/x-aexus-study-tab", d.id);
              }}
              onDragOver={e => {
                if (!organizer.over(e, d.id) && e.dataTransfer.types.includes("application/x-aexus-study-tab")) {
                  e.preventDefault();
                }
              }}
              onDrop={e => {
                if (organizer.drop(e, d.id)) return;
                const id = e.dataTransfer.getData("application/x-aexus-study-tab");
                if (id && id !== d.id) {
                  e.preventDefault();
                  const ids = tabs.map(item => item.id);
                  const from = ids.indexOf(id);
                  const to = ids.indexOf(d.id);
                  onMoveTabs(orderedTabs(ids, id, from >= 0 && to >= 0 && from < to ? { after: d.id } : { before: d.id }));
                }
              }}
              data-tab-document={d.id}
              aria-selected={activeDoc?.id === d.id}
              onClick={e => {
                if (wasNativeDragClickSuppressed()) return;
                e.currentTarget.blur();
                if (!onActivate(d.id) || d.id === activeDoc?.id) focusReaderViewport(stageRef.current);
              }}
              title={d.title}
            >
              <DocumentTabPreview document={d} />
              <span>{d.title}</span>
              {referenceID === d.id && (
                <span className="study-tab-ref-badge" title={t("双文对照文档", "Comparison document")}>
                  <ReaderGlyph kind="compare" size={12} />
                </span>
              )}
            </button>
            <button
              className="study-tab-close"
              aria-label={t("关闭标签", "Close tab") + " " + d.title}
              onClick={() => onCloseTab(d.id)}
            >
              <ReaderGlyph kind="close" size={14} />
            </button>
          </div>
        ))}
      </div>
      {overflow.right && (
        <button
          type="button"
          className="study-tab-scroll"
          aria-label={t("向右滚动标签", "Scroll tabs right")}
          onClick={() => scrollStrip(180)}
        >
          <ChevronRight size={13} />
        </button>
      )}
    </div>
  );
}

/** Scroll a mounted Markdown/EPUB primary reader to a heading anchor, heading ID, or title after navigation. */
export function scrollReaderHeadingAnchor(
  stage: HTMLElement | null,
  documentId: string,
  anchor?: string,
  headingTitle?: string,
  headingId?: string,
): () => void {
  const cleanHeadingId = headingId?.trim() ?? "";
  const cleanAnchor = anchor?.trim() ?? "";
  const cleanTitle = headingTitle?.trim() ?? "";
  if (!stage || (!cleanHeadingId && !cleanAnchor && !cleanTitle)) return () => {};
  const titleSlug = cleanTitle
    .toLowerCase()
    .replace(/\s/g, "-")
    .replace(/[^\p{L}\p{N}_-]/gu, "");
  let cancelled = false;
  let attempts = 0;
  let timer = 0;

  const dispatchHeadingEvent = () => {
    const event = new CustomEvent("aexus:reader-jump-heading", {
      cancelable: true,
      detail: {
        docId: documentId,
        headingId: cleanHeadingId || undefined,
        anchor: cleanAnchor || undefined,
        title: cleanTitle || undefined,
      },
    });
    window.dispatchEvent(event);
    return event.defaultPrevented;
  };

  const locate = () => {
    if (cancelled || !stage.isConnected) return;
    const reader = stage.querySelector<HTMLElement>(
      `.study-doc .ar-reader[data-reader-role="primary"][data-reader-document-id="${CSS.escape(documentId)}"]`,
    );
    const article = reader?.querySelector<HTMLElement>(".ar-reader-article");
    if (article) {
      if (cleanHeadingId && dispatchHeadingEvent()) return;
      const exactSelectors = [
        cleanHeadingId ? `[data-heading-id="${CSS.escape(cleanHeadingId)}"]` : "",
        cleanHeadingId ? `#${CSS.escape(cleanHeadingId)}` : "",
        cleanAnchor ? `#${CSS.escape("reader-anchor-" + cleanAnchor)}` : "",
        cleanAnchor ? `#${CSS.escape(cleanAnchor)}` : "",
      ].filter(Boolean);
      let target: HTMLElement | null = null;
      for (const selector of exactSelectors) {
        target = article.querySelector<HTMLElement>(selector);
        if (target) break;
      }
      // Never fall back to ambiguous titleSlug matching when an explicit headingId was dispatched.
      if (!target && !cleanHeadingId) {
        if (titleSlug) {
          target = article.querySelector<HTMLElement>(`#${CSS.escape("reader-anchor-" + titleSlug)}`);
        }
        if (!target && cleanTitle) {
          const lowerTitle = cleanTitle.toLowerCase();
          target = Array.from(article.querySelectorAll<HTMLElement>("h1,h2,h3,h4,h5,h6"))
            .find(h => (h.textContent ?? "").trim().toLowerCase() === lowerTitle) ?? null;
        }
      }
      if (target) {
        target.scrollIntoView({ behavior: "smooth", block: "start" });
        return;
      }
      if (cleanHeadingId) return;
    }
    if (++attempts < 14) {
      timer = window.setTimeout(locate, 45);
    } else if (cleanHeadingId) {
      dispatchHeadingEvent();
    }
  };
  const immediateReader = stage.querySelector<HTMLElement>(
    `.study-doc .ar-reader[data-reader-role="primary"][data-reader-document-id="${CSS.escape(documentId)}"] .ar-reader-article`,
  );
  if (immediateReader && cleanHeadingId) {
    locate();
  } else {
    timer = window.setTimeout(locate, 30);
  }
  return () => {
    cancelled = true;
    window.clearTimeout(timer);
  };
}
