import { useCallback, useMemo } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { Excerpt } from "../../types/aexus";
import { studySession } from "../mindmap/WorkbookSession";
import { notifyReviewMembershipChanged, useStudyReviewMembership } from "../mindmap/MindMapReviewPopover";

export function useReaderReviewBridge(studySetId: string, beforeSync?: () => Promise<boolean>) {
  const t = useText();
  const showToast = useAexusStore(s => s.showToast);
  const membership = useStudyReviewMembership(studySetId || undefined);

  const reviewNodeIds = useMemo(
    () => new Set(membership.byNodeId.keys()),
    [membership.byNodeId],
  );

  const isExcerptInReview = useCallback((excerpt: Excerpt | null) => {
    return Boolean(excerpt?.linkedNodeID && reviewNodeIds.has(excerpt.linkedNodeID));
  }, [reviewNodeIds]);

  const addNodesToReview = useCallback(async (nodeIds: string[]) => {
    if (!studySetId) return false;
    const unique = [...new Set(nodeIds.filter(Boolean))];
    if (!unique.length) {
      showToast(t("所选摘录尚未关联脑图卡片，请先加入脑图", "Selected excerpts have no linked mind map cards yet"));
      return false;
    }
    const flush = beforeSync ?? (() => studySession(studySetId).flush());
    if (!await flush()) {
      showToast(t("请先完成脑图编辑后再加入复习", "Finish pending mind map edits before adding to review"));
      return false;
    }
    const res = await api.addMindmapNodesToReview({
      studySetId,
      nodeIds: unique,
      includeDescendants: false,
      deckName: membership.decks[0] ?? null,
      preferredMode: "auto",
      splitCloze: true,
      onlyMarked: false,
    });
    notifyReviewMembershipChanged(studySetId);
    await membership.refresh();
    showToast(t(
      `已加入复习「${res.deckName}」：新增 ${res.createdCount} · 更新 ${res.updatedCount}`,
      `Added to review "${res.deckName}": ${res.createdCount} new · ${res.updatedCount} updated`,
    ));
    return true;
  }, [studySetId, beforeSync, membership, showToast, t]);

  const addExcerptsToReview = useCallback(async (excerpts: Excerpt[]) => {
    const nodeIds = excerpts
      .map(ex => ex.linkedNodeID)
      .filter((id): id is string => Boolean(id));
    await addNodesToReview(nodeIds);
  }, [addNodesToReview]);

  return {
    reviewNodeIds,
    isExcerptInReview,
    addNodesToReview,
    addExcerptsToReview,
  };
}
