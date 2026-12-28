import { useCallback, useMemo, useState } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { leaveNotebookFor } from "../../store/useNotebookSession";
import { useAexusStore } from "../../store/useAexusStore";
import { HIGHLIGHT_PALETTE, type Sheet, type Topic } from "../../types/aexus";
import type { MindMapReviewAddResult, MindMapReviewRemoveResult } from "../../types/reviewSync";
import { notifyReviewMembershipChanged, useStudyReviewMembership } from "./MindMapReviewPopover";
import { canMergeTopics, mergeSelectedTopicsInSheet } from "./mindmapMergeCards";

export interface ReviewModalState {
  nodeIds: string[];
  includeDescendants: boolean;
  anchor: DOMRect | null;
}

interface Options {
  studySetId?: string;
  sheet: Sheet | undefined;
  selectedIds: string[];
  flush: () => Promise<boolean>;
  patch: (target: string | string[], fn: (topic: Topic, sheet: Sheet) => void, label?: readonly [string, string]) => void;
  applySheetReplacement: (next: Sheet, primaryId: string, label: readonly [string, string]) => void;
  colorSelectedStudyTopics: (index: number) => Promise<void>;
  reportError: (reason: unknown) => void;
}

export function useMindMapV22Actions({
  studySetId,
  sheet,
  selectedIds,
  flush,
  patch,
  applySheetReplacement,
  colorSelectedStudyTopics,
  reportError,
}: Options) {
  const t = useText();
  const showToast = useAexusStore(s => s.showToast);
  const membership = useStudyReviewMembership(studySetId);
  const [reviewModal, setReviewModal] = useState<ReviewModalState | null>(null);
  const [canvasBusy, setCanvasBusy] = useState(false);

  const reviewNodeIds = useMemo(
    () => new Set(membership.byNodeId.keys()),
    [membership.byNodeId],
  );

  const reviewBadgeTitle = useCallback((nodeId: string) => {
    const info = membership.byNodeId.get(nodeId);
    if (!info) return undefined;
    const deck = info.deckNames[0] ?? t("默认卡片组", "Default deck");
    return t(`已在复习卡片组「${deck}」中`, `In review deck "${deck}"`);
  }, [membership.byNodeId, t]);

  const openReview = useCallback((nodeIds: string[], includeDescendants = false, anchor: DOMRect | null = null) => {
    if (!studySetId || !nodeIds.length) return;
    setReviewModal({ nodeIds: [...new Set(nodeIds)], includeDescendants, anchor });
  }, [studySetId]);

  const syncSingleReview = useCallback(async (nodeId: string) => {
    if (!studySetId) return;
    try {
      if (!await flush()) return;
      const deckName = membership.byNodeId.get(nodeId)?.deckNames[0] ?? null;
      const res = await api.addMindmapNodesToReview({
        studySetId,
        nodeIds: [nodeId],
        includeDescendants: false,
        deckName,
        preferredMode: "auto",
        splitCloze: true,
        onlyMarked: false,
      });
      notifyReviewMembershipChanged(studySetId);
      await membership.refresh();
      showToast(t(
        `已同步到「${res.deckName}」（新增 ${res.createdCount} · 更新 ${res.updatedCount}）`,
        `Synced to "${res.deckName}" (${res.createdCount} new · ${res.updatedCount} updated)`,
      ));
    } catch (reason) {
      reportError(reason);
    }
  }, [studySetId, flush, membership, showToast, t, reportError]);

  const removeReview = useCallback(async (nodeIds: string[]) => {
    if (!studySetId || !nodeIds.length) return;
    try {
      if (!await flush()) return;
      const res = await api.removeMindmapNodesFromReview({
        studySetId,
        nodeIds,
        includeDescendants: false,
        deckName: null,
      });
      notifyReviewMembershipChanged(studySetId);
      await membership.refresh();
      showToast(t(`已从复习移除 ${res.removedCount} 张卡片`, `Removed ${res.removedCount} card(s) from review`));
    } catch (reason) {
      reportError(reason);
    }
  }, [studySetId, membership, showToast, t, reportError]);

  const openInReview = useCallback(() => {
    if (!studySetId) return;
    const origin = useAexusStore.getState().route;
    void flush().then(ok => {
      if (ok) void leaveNotebookFor({ kind: "review", studySetId }, origin);
    }).catch(reportError);
  }, [studySetId, flush, reportError]);

  const handleReviewDone = useCallback((
    result: { kind: "added"; data: MindMapReviewAddResult; openReview?: boolean } | { kind: "removed"; data: MindMapReviewRemoveResult },
  ) => {
    setReviewModal(null);
    void membership.refresh();
    if (result.kind === "added") {
      const { deckName, createdCount, updatedCount } = result.data;
      showToast(t(
        `已加入「${deckName}」：新增 ${createdCount} · 更新 ${updatedCount}`,
        `Added to "${deckName}": ${createdCount} new · ${updatedCount} updated`,
      ));
      if (result.openReview && studySetId) openInReview();
    } else {
      showToast(t(`已从复习移除 ${result.data.removedCount} 张卡片`, `Removed ${result.data.removedCount} card(s) from review`));
    }
  }, [membership, showToast, t, studySetId, openInReview]);

  const canMerge = useMemo(
    () => Boolean(sheet && canMergeTopics(sheet, selectedIds)),
    [sheet, selectedIds],
  );

  const mergeSelected = useCallback(() => {
    if (!sheet || !canMergeTopics(sheet, selectedIds)) return;
    const merged = mergeSelectedTopicsInSheet(sheet, selectedIds);
    if (!merged) return;
    applySheetReplacement(merged.sheet, merged.primaryId, ["合并卡片", "Merge Cards"]);
    showToast(t(`已合并 ${merged.mergedCount} 张卡片`, `Merged ${merged.mergedCount} cards`));
  }, [sheet, selectedIds, applySheetReplacement, showToast, t]);

  const recolorSelected = useCallback((colorIndex: number) => {
    if (!selectedIds.length) return;
    if (studySetId) {
      void colorSelectedStudyTopics(colorIndex).catch(reportError);
      return;
    }
    const swatch = HIGHLIGHT_PALETTE[colorIndex];
    if (!swatch) return;
    patch(selectedIds, topic => {
      topic.style.fill = swatch.base;
      topic.style.border = swatch.cardHeader;
    }, ["批量改色", "Batch Recolor"]);
  }, [selectedIds, studySetId, colorSelectedStudyTopics, reportError, patch]);

  const batchAddTag = useCallback((rawTag: string) => {
    const tag = rawTag.trim().replace(/^#+/, "");
    if (!tag || !selectedIds.length) return;
    patch(selectedIds, topic => {
      if (!topic.labels.includes(tag)) topic.labels = [...topic.labels, tag];
    }, ["批量添加标签", "Batch Add Tag"]);
  }, [selectedIds, patch]);

  return {
    membership,
    reviewNodeIds,
    reviewBadgeTitle,
    reviewModal,
    setReviewModal,
    canvasBusy,
    setCanvasBusy,
    openReview,
    syncSingleReview,
    removeReview,
    openInReview,
    handleReviewDone,
    canMerge,
    mergeSelected,
    recolorSelected,
    batchAddTag,
  };
}
