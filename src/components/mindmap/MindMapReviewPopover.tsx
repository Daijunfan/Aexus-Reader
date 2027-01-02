import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { Check, Layers, Plus, Trash2, X } from "lucide-react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import type { Sheet, Topic } from "../../types/aexus";
import type {
  MindMapNodeReviewStatus,
  MindMapReviewAddResult,
  MindMapReviewRemoveResult,
} from "../../types/reviewSync";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import { listFocusableElements, trapTabFocus } from "../common/focusTrap";
import { entries } from "./workbookEditing";
import "./MindMapReviewPopover.css";

const REVIEW_MEMBERSHIP_EVENT = "aexus-review-membership-changed";
const EMPTY_MAP: ReadonlyMap<string, MindMapNodeReviewStatus> = new Map();

export function notifyReviewMembershipChanged(studySetId: string): void {
  if (typeof window !== "undefined") {
    window.dispatchEvent(new CustomEvent(REVIEW_MEMBERSHIP_EVENT, { detail: { studySetId } }));
  }
}

export function useStudyReviewMembership(studySetId: string | undefined): {
  decks: string[];
  byNodeId: ReadonlyMap<string, MindMapNodeReviewStatus>;
  loading: boolean;
  refresh: () => Promise<void>;
} {
  const [decks, setDecks] = useState<string[]>([]);
  const [byNodeId, setByNodeId] = useState<ReadonlyMap<string, MindMapNodeReviewStatus>>(EMPTY_MAP);
  const [loading, setLoading] = useState(false);
  const reqIdRef = useRef(0);

  const refresh = useCallback(async () => {
    const reqId = ++reqIdRef.current;
    if (!studySetId) {
      setDecks([]);
      setByNodeId(EMPTY_MAP);
      setLoading(false);
      return;
    }
    setLoading(true);
    try {
      const result = await api.getStudyReviewMembership(studySetId);
      if (reqIdRef.current !== reqId) return;
      setDecks(result.decks ?? []);
      setByNodeId(new Map((result.nodes ?? []).map(item => [item.nodeId, item])));
    } catch {
      if (reqIdRef.current !== reqId) return;
      setDecks([]);
      setByNodeId(EMPTY_MAP);
    } finally {
      if (reqIdRef.current === reqId) setLoading(false);
    }
  }, [studySetId]);

  useEffect(() => {
    void refresh();
  }, [refresh]);

  useEffect(() => {
    if (typeof window === "undefined" || !studySetId) return;
    const onChanged = (event: Event) => {
      const detail = (event as CustomEvent<{ studySetId?: string }>).detail;
      if (!detail?.studySetId || detail.studySetId === studySetId) void refresh();
    };
    window.addEventListener(REVIEW_MEMBERSHIP_EVENT, onChanged);
    return () => window.removeEventListener(REVIEW_MEMBERSHIP_EVENT, onChanged);
  }, [studySetId, refresh]);

  return { decks, byNodeId, loading, refresh };
}

export function collectTargetNodeIds(
  sheet: Sheet,
  nodeIds: readonly string[],
  includeDescendants: boolean,
): string[] {
  const byId = new Map<string, Topic>(entries(sheet).map(row => [row.topic.id, row.topic]));
  const result: string[] = [];
  const seen = new Set<string>();
  const visit = (id: string) => {
    if (seen.has(id)) return;
    seen.add(id);
    result.push(id);
    if (!includeDescendants) return;
    const topic = byId.get(id);
    if (topic) for (const child of topic.children) visit(child.id);
  };
  for (const id of nodeIds) visit(id);
  return result;
}

export interface MindMapReviewPopoverProps {
  studySetId: string;
  studyTitle?: string;
  sheet: Sheet;
  nodeIds: readonly string[];
  initialIncludeDescendants?: boolean;
  membership: { decks: readonly string[]; byNodeId: ReadonlyMap<string, MindMapNodeReviewStatus> };
  anchor?: DOMRect | null;
  flushWorkbook: () => Promise<boolean>;
  onDone: (
    result:
      | { kind: "added"; data: MindMapReviewAddResult; openReview?: boolean }
      | { kind: "removed"; data: MindMapReviewRemoveResult },
  ) => void;
  onClose: () => void;
}

export function MindMapReviewPopover({
  studySetId,
  studyTitle,
  sheet,
  nodeIds,
  initialIncludeDescendants = false,
  membership,
  anchor,
  flushWorkbook,
  onDone,
  onClose,
}: MindMapReviewPopoverProps) {
  const t = useText();
  const dialogRef = useRef<HTMLDialogElement>(null);
  const popoverRef = useRef<HTMLDivElement>(null);
  const isAnchored = Boolean(anchor);
  const ime = useDialogImeGuard(onClose);

  const topicById = useMemo(() => new Map<string, Topic>(entries(sheet).map(r => [r.topic.id, r.topic])), [sheet]);
  const singleTopic = nodeIds.length === 1 ? topicById.get(nodeIds[0]) : undefined;
  const hasChildren = Boolean(singleTopic && singleTopic.children.length > 0);

  const singleNodeIds = useMemo(() => collectTargetNodeIds(sheet, nodeIds, false), [sheet, nodeIds]);
  const branchNodeIds = useMemo(() => collectTargetNodeIds(sheet, nodeIds, true), [sheet, nodeIds]);
  const [includeDescendants, setIncludeDescendants] = useState(Boolean(initialIncludeDescendants && hasChildren));
  const effectiveIncludeDescendants = nodeIds.length === 1 && hasChildren && includeDescendants;
  const targetNodeIds = effectiveIncludeDescendants ? branchNodeIds : singleNodeIds;

  const [customDecks, setCustomDecks] = useState<string[]>([]);
  const [newDeckDraft, setNewDeckDraft] = useState("");
  const defaultDeckFallback = studyTitle?.trim() || t("默认卡片组", "Default Deck");

  const availableDecks = useMemo(() => {
    const merged: string[] = [];
    const seen = new Set<string>();
    for (const d of [...membership.decks, ...customDecks]) {
      const trimmed = d.trim();
      if (!trimmed || seen.has(trimmed)) continue;
      seen.add(trimmed);
      merged.push(trimmed);
    }
    if (!merged.length) merged.push(defaultDeckFallback);
    return merged;
  }, [membership.decks, customDecks, defaultDeckFallback]);

  const initialDeck = useMemo(() => {
    for (const id of targetNodeIds) {
      const existing = membership.byNodeId.get(id)?.deckNames[0];
      if (existing) return existing;
    }
    return availableDecks[0] ?? defaultDeckFallback;
  }, [targetNodeIds, membership.byNodeId, availableDecks, defaultDeckFallback]);

  const [selectedDeck, setSelectedDeck] = useState<string>(initialDeck);
  useEffect(() => {
    if (!availableDecks.includes(selectedDeck)) {
      setSelectedDeck(availableDecks[0] ?? defaultDeckFallback);
    }
  }, [availableDecks, selectedDeck, defaultDeckFallback]);

  const effectiveDeck = newDeckDraft.trim() || selectedDeck.trim();
  const enrolledCount = useMemo(
    () => targetNodeIds.filter(id => membership.byNodeId.get(id)?.deckNames.includes(effectiveDeck)).length,
    [targetNodeIds, membership.byNodeId, effectiveDeck],
  );
  const enrolledAnyDeckCount = useMemo(
    () => targetNodeIds.filter(id => (membership.byNodeId.get(id)?.cardCount ?? 0) > 0).length,
    [targetNodeIds, membership.byNodeId],
  );
  const enrolledOtherDecksCount = useMemo(
    () => targetNodeIds.filter(id => (membership.byNodeId.get(id)?.deckNames ?? []).some(d => d !== effectiveDeck)).length,
    [targetNodeIds, membership.byNodeId, effectiveDeck],
  );
  const newCount = targetNodeIds.length - enrolledCount;

  const [busy, setBusy] = useState<"add" | "study" | "remove" | "removeAll" | null>(null);
  const [error, setError] = useState("");
  const [pos, setPos] = useState<{ left: number; top: number } | null>(null);

  useLayoutEffect(() => {
    if (!anchor || typeof window === "undefined") { setPos(null); return; }
    const width = popoverRef.current?.offsetWidth || 320;
    const height = popoverRef.current?.offsetHeight || 360;
    const margin = 12;
    const left = Math.max(margin, Math.min(anchor.left, window.innerWidth - width - margin));
    const belowTop = anchor.bottom + 8;
    const top = belowTop + height <= window.innerHeight - margin ? belowTop : Math.max(margin, anchor.top - height - 8);
    setPos({ left, top });
  }, [anchor, availableDecks.length, enrolledCount]);

  useLayoutEffect(() => {
    const previousFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    const nativeDialog = !isAnchored ? dialogRef.current : null;
    if (nativeDialog && typeof nativeDialog.showModal === "function" && !nativeDialog.open) {
      nativeDialog.showModal();
    }
    const container: HTMLElement | null = isAnchored ? popoverRef.current : dialogRef.current;
    const target = container?.querySelector<HTMLElement>('[data-control-id="mindmap.review.confirmAdd"]:not(:disabled)')
      ?? listFocusableElements(container)[0]
      ?? container;
    target?.focus({ preventScroll: true });
    return () => {
      if (nativeDialog?.open) nativeDialog.close();
      if (previousFocus?.isConnected && (!document.activeElement || document.activeElement === document.body)) {
        previousFocus.focus({ preventScroll: true });
      }
    };
  }, [isAnchored]);

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const container: HTMLElement | null = isAnchored ? popoverRef.current : dialogRef.current;
      if (event.key === "Tab") {
        trapTabFocus(container, event);
        return;
      }
      if (event.key === "Escape") {
        if (busy || ime.isImeActive(event)) return;
        event.preventDefault();
        event.stopPropagation();
        onClose();
        return;
      }
      if (event.target instanceof Node && container?.contains(event.target)) return;
      event.preventDefault();
      event.stopPropagation();
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => window.removeEventListener("keydown", onKeyDown, true);
  }, [busy, ime, isAnchored, onClose]);

  const commitNewDeck = () => {
    const name = newDeckDraft.trim();
    if (!name) return;
    setCustomDecks(prev => (prev.includes(name) ? prev : [...prev, name]));
    setSelectedDeck(name);
    setNewDeckDraft("");
  };

  const handleAdd = async (openReview: boolean) => {
    if (busy || !targetNodeIds.length) return;
    const draftName = newDeckDraft.trim();
    const targetDeck = draftName || selectedDeck.trim();
    if (draftName) {
      setCustomDecks(prev => (prev.includes(draftName) ? prev : [...prev, draftName]));
      setSelectedDeck(draftName);
      setNewDeckDraft("");
    }
    setBusy(openReview ? "study" : "add");
    setError("");
    try {
      const flushed = await flushWorkbook();
      if (!flushed) {
        setError(t("保存导图失败，请重试", "Failed to save mind map before adding to review"));
        return;
      }
      const data = await api.addMindmapNodesToReview({
        studySetId,
        nodeIds: [...nodeIds],
        includeDescendants: effectiveIncludeDescendants,
        deckName: targetDeck || null,
        preferredMode: "auto",
        splitCloze: true,
        onlyMarked: false,
      });
      notifyReviewMembershipChanged(studySetId);
      onDone({ kind: "added", data, openReview });
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(null);
    }
  };

  const handleRemove = async (allDecks: boolean) => {
    if (busy || (allDecks ? enrolledAnyDeckCount === 0 : enrolledCount === 0)) return;
    setBusy(allDecks ? "removeAll" : "remove");
    setError("");
    try {
      const flushed = await flushWorkbook();
      if (!flushed) {
        setError(t("保存导图失败，请重试", "Failed to save mind map before removing from review"));
        return;
      }
      const data = await api.removeMindmapNodesFromReview({
        studySetId,
        nodeIds: [...nodeIds],
        includeDescendants: effectiveIncludeDescendants,
        deckName: allDecks ? null : (effectiveDeck || null),
      });
      notifyReviewMembershipChanged(studySetId);
      onDone({ kind: "removed", data });
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(null);
    }
  };

  const style = pos ? { left: `${pos.left}px`, top: `${pos.top}px` } : undefined;
  const content = (
    <div className="mm-rev-shell">
      <header className="mm-rev-head">
        <div className="mm-rev-title">
          <Layers size={14} strokeWidth={1.8} aria-hidden="true" />
          <span>{t("复习卡片组", "Review Deck")}</span>
        </div>
        <button type="button" className="mm-rev-close" aria-label={t("关闭", "Close")} disabled={busy !== null} onClick={onClose}>
          <X size={14} />
        </button>
      </header>

      <div className="mm-rev-body">
        <div className="mm-rev-selection-pill">
          {nodeIds.length > 1
            ? t(`已选 ${singleNodeIds.length} 个节点`, `${singleNodeIds.length} nodes selected`)
            : t(`当前节点：${singleTopic?.title || "1"}`, `Selected: ${singleTopic?.title || "1 node"}`)}
        </div>
        {nodeIds.length === 1 && hasChildren && (
          <div className="mm-rev-scope" role="group" aria-label={t("添加范围", "Selection scope")}>
            <button
              type="button"
              className="mm-rev-scope-btn"
              data-control-id="mindmap.review.scopeSingle"
              aria-pressed={!includeDescendants}
              onClick={() => setIncludeDescendants(false)}
            >
              {t("仅当前节点 (1)", "Current node (1)")}
            </button>
            <button
              type="button"
              className="mm-rev-scope-btn"
              data-control-id="mindmap.review.scopeBranch"
              aria-pressed={includeDescendants}
              onClick={() => setIncludeDescendants(true)}
            >
              {t(`整个分支 (${branchNodeIds.length})`, `Entire branch (${branchNodeIds.length})`)}
            </button>
          </div>
        )}

        <div className="mm-rev-preview" data-control-id="mindmap.review.preview">
          {t(
            `目标「${effectiveDeck}」：将新增 ${newCount} 张 · 同步更新 ${enrolledCount} 张`,
            `Deck "${effectiveDeck}": ${newCount} new · ${enrolledCount} existing updated`,
          )}
        </div>

        <div className="mm-rev-deck-section">
          <span className="mm-rev-label">{t("选择卡片组", "Target deck")}</span>
          <div className="mm-rev-deck-list" role="radiogroup" aria-label={t("卡片组列表", "Deck list")} data-control-id="mindmap.review.deckList">
            {availableDecks.map(deck => {
              const selected = selectedDeck === deck;
              return (
                <button key={deck} type="button" role="radio" aria-checked={selected} className="mm-rev-deck-row" onClick={() => setSelectedDeck(deck)}>
                  <span className="mm-rev-deck-name">{deck}</span>
                  <span className="mm-rev-deck-check" aria-hidden="true">{selected && <Check size={12} strokeWidth={2.4} />}</span>
                </button>
              );
            })}
          </div>
          <div className="mm-rev-new-deck">
            <input
              type="text"
              data-control-id="mindmap.review.newDeckInput"
              placeholder={t("+ 新建卡片组…", "+ New deck…")}
              aria-label={t("新建卡片组", "New deck")}
              value={newDeckDraft}
              onChange={e => setNewDeckDraft(e.currentTarget.value)}
              onKeyDown={e => {
                if (e.key === "Enter" && !ime.isImeActive(e)) {
                  e.preventDefault();
                  commitNewDeck();
                }
              }}
            />
            <button type="button" className="mm-rev-new-deck-btn" aria-label={t("添加卡片组", "Add deck")} disabled={!newDeckDraft.trim()} onClick={commitNewDeck}>
              <Plus size={13} />
            </button>
          </div>
        </div>

        {error && <p className="mm-rev-error" role="alert">{error}</p>}
      </div>

      <footer className="mm-rev-footer">
        <div className="mm-rev-actions-primary">
          <button type="button" className="mm-rev-btn mm-rev-btn-primary" data-control-id="mindmap.review.confirmAdd" disabled={busy !== null || !targetNodeIds.length} onClick={() => void handleAdd(false)}>
            {busy === "add" ? t("添加中…", "Adding…") : t("添加到复习", "Add to Review")}
          </button>
          <button type="button" className="mm-rev-btn mm-rev-btn-secondary" data-control-id="mindmap.review.confirmAndStudy" disabled={busy !== null || !targetNodeIds.length} onClick={() => void handleAdd(true)}>
            {busy === "study" ? t("准备中…", "Opening…") : t("添加并开始复习", "Add & Study")}
          </button>
        </div>
        {enrolledCount > 0 ? (
          <>
            <button type="button" className="mm-rev-btn mm-rev-btn-danger" data-control-id="mindmap.review.remove" disabled={busy !== null} onClick={() => void handleRemove(false)}>
              <Trash2 size={12} aria-hidden="true" />
              <span>{busy === "remove" ? t("移出中…", "Removing…") : t(`从「${effectiveDeck}」移出`, `Remove from "${effectiveDeck}"`)}</span>
            </button>
            {enrolledOtherDecksCount > 0 && (
              <button type="button" className="mm-rev-btn mm-rev-btn-danger" data-control-id="mindmap.review.removeAll" disabled={busy !== null} onClick={() => void handleRemove(true)}>
                <Trash2 size={12} aria-hidden="true" />
                <span>{busy === "removeAll" ? t("移出中…", "Removing…") : t("从全部卡片组移出", "Remove from all decks")}</span>
              </button>
            )}
          </>
        ) : enrolledOtherDecksCount > 0 && (
          <button type="button" className="mm-rev-btn mm-rev-btn-danger" data-control-id="mindmap.review.remove" disabled={busy !== null} onClick={() => void handleRemove(true)}>
            <Trash2 size={12} aria-hidden="true" />
            <span>{busy === "removeAll" ? t("移出中…", "Removing…") : t("从全部卡片组移出", "Remove from all decks")}</span>
          </button>
        )}
      </footer>
    </div>
  );

  if (!isAnchored) {
    return createPortal(
      <dialog
        ref={dialogRef}
        className="mm-rev-popover mm-rev-dialog"
        role="dialog"
        aria-modal="true"
        tabIndex={-1}
        aria-label={t("添加到复习卡片组", "Add to Review Deck")}
        onCancel={e => {
          e.preventDefault();
          if (!busy && !ime.isImeActive()) onClose();
        }}
        onMouseDown={e => {
          if (e.target === e.currentTarget && !busy) onClose();
        }}
        onCompositionStartCapture={ime.onCompositionStart}
        onCompositionEndCapture={ime.onCompositionEnd}
        onKeyDown={e => e.stopPropagation()}
      >
        {content}
      </dialog>,
      document.body,
    );
  }

  return createPortal(
    <div
      className="mm-rev-backdrop mm-rev-anchored"
      onMouseDown={e => { if (e.target === e.currentTarget && !busy) onClose(); }}
      onKeyDown={e => e.stopPropagation()}
    >
      <div
        ref={popoverRef}
        className="mm-rev-popover"
        role="dialog"
        aria-modal="true"
        tabIndex={-1}
        aria-label={t("添加到复习卡片组", "Add to Review Deck")}
        style={style}
        onCompositionStartCapture={ime.onCompositionStart}
        onCompositionEndCapture={ime.onCompositionEnd}
        onKeyDown={e => e.stopPropagation()}
      >
        {content}
      </div>
    </div>,
    document.body,
  );
}
