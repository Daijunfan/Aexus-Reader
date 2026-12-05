import Foundation
import SwiftUI
import MarginCore

extension ReviewStudioView {
    /// Explicitly refreshes the currently filtered membership (or the actual
    /// browser selection) without regenerating a deck or changing its schedule.
    func refreshExistingReviewQuestions() {
        guard !isRefreshingReviewQuestions else { return }
        let visibleIDs = Set(filteredCards.map(\.id))
        let usesSelection = activeTab == .cardBrowser && isBrowserMultiSelectEnabled
        let requestedIDs = usesSelection
            ? visibleIDs.intersection(browserSelectedCardIDs) : visibleIDs
        guard !requestedIDs.isEmpty else {
            store.showToast(usesSelection ? "请先选择要更新的复习卡片" : "当前筛选没有复习卡片")
            return
        }

        let database = store.database
        let originRoute = store.activeRoute
        let originScope = effectiveStudySetScopeID
        let originDeck = selectedDeckName
        let originTab = activeTab
        isSettingsPopoverPresented = false
        isRefreshingReviewQuestions = true

        Task { @MainActor in
            defer { isRefreshingReviewQuestions = false }
            do {
                // Finish the captured transaction even if the user navigates.
                // Rendering and local selection remain on the main actor.
                let result = try await Task.detached(priority: .userInitiated) {
                    try FlashcardDeckGenerator.refreshExistingCards(
                        cardIDs: requestedIDs, in: database
                    )
                }.value
                let updatedIDs = Set(result.updatedCardIDs)
                // Invalidate stale question snapshots even after a tab change.
                discardReviewUndo(for: updatedIDs)
                store.reloadAll()

                if store.activeRoute == originRoute,
                   effectiveStudySetScopeID == originScope,
                   selectedDeckName == originDeck,
                   activeTab == originTab {
                    browserActionError = nil
                    let currentVisibleIDs = Set(filteredCards.map(\.id))
                    browserSelectedCardIDs.formIntersection(currentVisibleIDs)
                    if let selectedID = browserSelectedCardID,
                       !currentVisibleIDs.contains(selectedID) {
                        browserSelectedCardID = filteredCards.first?.id
                    }
                    syncCurrentCardSelection()
                    if let currentID = currentCard?.id, updatedIDs.contains(currentID) {
                        reviewSpeechSession.stop()
                        cardQuestionModeOverride = nil
                        resetCardRevealState()
                        refreshReviewCardResources()
                        loadSourceCropPreview()
                    }
                }
                store.showToast(questionRefreshMessage(result))
            } catch {
                let message = "更新复习卡片失败：\(error.localizedDescription)"
                if store.activeRoute == originRoute,
                   effectiveStudySetScopeID == originScope,
                   selectedDeckName == originDeck,
                   activeTab == originTab {
                    browserActionError = message
                }
                store.showToast(message)
            }
        }
    }

    private func questionRefreshMessage(_ result: ExistingFlashcardRefreshSummary) -> String {
        var parts = ["已更新 \(result.updatedCount) 张复习卡片"]
        if result.unchangedCount > 0 {
            parts.append("\(result.unchangedCount) 张已是最新")
        }
        if result.unlinkedCardCount > 0 {
            parts.append("\(result.unlinkedCardCount) 张手动卡片保留")
        }
        if result.unavailableSourceCount > 0 {
            parts.append("\(result.unavailableSourceCount) 张原笔记不可用或已清空")
        }
        if result.unmatchedSplitClozeCount > 0 {
            parts.append("\(result.unmatchedSplitClozeCount) 张挖空目标已变化，保留原题")
        }
        if result.missingCardCount > 0 {
            parts.append("\(result.missingCardCount) 张已被移除")
        }
        return parts.joined(separator: "；")
    }
}
