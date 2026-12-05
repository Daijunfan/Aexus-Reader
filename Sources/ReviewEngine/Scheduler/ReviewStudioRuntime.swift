import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine

extension ReviewStudioView {
    private var isHeadlessOffscreenContext: Bool {
        if ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] == "1" {
            return true
        }
        return NSApp?.activationPolicy() == .prohibited
    }

    func loadSourceCropPreview(preferSynchronous: Bool = false) {
        let documents = store.documents
        let currentTheme = store.theme
        let preserveColors = store.darkModePreserveImageColors

        if let card = currentCard,
           let docID = card.documentID,
           let doc = documents.first(where: { $0.id == docID }),
           doc.format == .pdf {
            let pageIdx = Self.normalizedPageIndex(card.pageIndex, pageCount: doc.pageCount)
            let rect = card.highlightRect
            let cacheKey = ReviewSourceSnippetCache.cropCacheKey(
                docID: doc.id,
                pageIndex: pageIdx,
                highlightRect: rect,
                colorIndex: card.colorIndex,
                themePreset: currentTheme,
                preserveImageColors: preserveColors
            )
            sourceCropRequestKey = cacheKey
            if let cached = ReviewSourceSnippetCache.shared.cachedImage(for: cacheKey) {
                sourceCropImage = cached
            } else if preferSynchronous || isHeadlessOffscreenContext {
                sourceCropImage = ReviewSourceSnippetCache.shared.renderCrop(
                    filePath: doc.filePath,
                    pageIndex: pageIdx,
                    highlightRect: rect,
                    colorIndex: card.colorIndex,
                    themePreset: currentTheme,
                    preserveImageColors: preserveColors,
                    key: cacheKey
                )
            } else {
                sourceCropImage = nil
                ReviewSourceSnippetCache.shared.renderCropAsync(
                    filePath: doc.filePath,
                    pageIndex: pageIdx,
                    highlightRect: rect,
                    colorIndex: card.colorIndex,
                    themePreset: currentTheme,
                    preserveImageColors: preserveColors,
                    key: cacheKey
                ) { img in
                    Task { @MainActor in
                        if self.currentCard?.id == card.id &&
                           self.sourceCropRequestKey == cacheKey &&
                           self.store.theme == currentTheme &&
                           self.store.darkModePreserveImageColors == preserveColors {
                            self.sourceCropImage = img
                        }
                    }
                }
            }
        } else {
            sourceCropRequestKey = nil
            sourceCropImage = nil
        }

        // Prefetch upcoming source previews without blocking card navigation.
        let queue = activeQueueCards
        if let curID = currentCard?.id, let idx = queue.firstIndex(where: { $0.id == curID }) {
            for nextCard in queue.dropFirst(idx + 1).prefix(2) {
                guard let dID = nextCard.documentID,
                      let d = documents.first(where: { $0.id == dID }),
                      d.format == .pdf else { continue }
                let pIdx = Self.normalizedPageIndex(nextCard.pageIndex, pageCount: d.pageCount)
                let r = nextCard.highlightRect
                let key = ReviewSourceSnippetCache.cropCacheKey(
                    docID: d.id,
                    pageIndex: pIdx,
                    highlightRect: r,
                    colorIndex: nextCard.colorIndex,
                    themePreset: currentTheme,
                    preserveImageColors: preserveColors
                )
                ReviewSourceSnippetCache.shared.renderCropAsync(
                    filePath: d.filePath,
                    pageIndex: pIdx,
                    highlightRect: r,
                    colorIndex: nextCard.colorIndex,
                    themePreset: currentTheme,
                    preserveImageColors: preserveColors,
                    key: key
                ) { _ in }
            }
        }
    }

    func syncUndoBridge() {
        ReviewSessionUndoBridge.shared.syncSession(
            store: store,
            sessionToken: undoSessionToken,
            studySetID: standaloneDeckID ?? store.activeStudySet?.id,
            window: ownerWindowBox.window,
            canUndoCount: undoStack.count,
            performUndo: {
                performUndoLastReview()
            }
        )
    }

    /// Shared by the local key monitor and SwiftUI's cancel command. Dismiss one
    /// local presentation at a time, without turning Escape into a review action.
    @discardableResult
    func dismissReviewPresentedSurface() -> Bool {
        if isReviewFilterPopoverPresented { isReviewFilterPopoverPresented = false; return true }
        if isDeckSelectorPopoverPresented { isDeckSelectorPopoverPresented = false; return true }
        if isStatsPopoverPresented { isStatsPopoverPresented = false; return true }
        if isSettingsPopoverPresented { isSettingsPopoverPresented = false; return true }
        if isGeneratePopoverPresented { isGeneratePopoverPresented = false; return true }
        if isNewCardPopoverPresented { isNewCardPopoverPresented = false; return true }
        if isEditPopoverPresented { isEditPopoverPresented = false; return true }
        if renameDeckSourceName != nil { renameDeckSourceName = nil; return true }
        if isScratchPadPresented { isScratchPadPresented = false; return true }
        if isRightContextOpen { isRightContextOpen = false; return true }
        if isLeftSidebarOpen { isLeftSidebarOpen = false; return true }
        // Export owns a nested deck picker and handles its own Escape hierarchy.
        return false
    }

    func installKeyboardShortcuts() {
        removeKeyboardShortcuts()
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // A mounted snapshot or another window must never receive this session's keys.
            guard let hostWin = ownerWindowBox.window,
                  let eventWindow = event.window ?? NSApp.keyWindow,
                  eventWindow === hostWin else { return event }
            if let standaloneDeckID,
               store.activeRoute != .reviewDeck(deckID: standaloneDeckID) { return event }
            let responder = (event.window ?? NSApp.keyWindow)?.firstResponder
            let plainEscape = event.keyCode == 53
                && event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
            if plainEscape {
                // Escape first cancels an IME composition; only a subsequent Escape dismisses the panel.
                if let textView = responder as? NSTextView, textView.hasMarkedText() { return event }
                if dismissReviewPresentedSurface() { return nil }
            }
            if responder is NSText {
                return event
            }
            if isNewCardPopoverPresented || isEditPopoverPresented || isGeneratePopoverPresented || isDeckSelectorPopoverPresented || isSettingsPopoverPresented || isReviewFilterPopoverPresented || isStatsPopoverPresented || isExportSheetPresented || renameDeckSourceName != nil || isAddingInlineReviewComment || store.isOmniSearchPresented || store.isShortcutHUDPresented {
                return event
            }

            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            if isScratchPadPresented, let cardID = currentCard?.id, chars == "z",
               flags == .command || flags == [.command, .shift] {
                if flags.contains(.shift) {
                    reviewScratchSession.redoDrawing(for: cardID)
                } else {
                    reviewScratchSession.undoDrawing(for: cardID)
                }
                return nil
            }

            if flags == .command && chars == "z" {
                if !undoStack.isEmpty {
                    performUndoLastReview()
                    return nil
                }
                return event
            }

            guard activeTab == .dueStage || activeTab == .cramAllStage, let card = currentCard else {
                return event
            }

            if flags.isEmpty && event.keyCode == 49 {
                handlePrimarySpaceAction()
                return nil
            }

            if flags.isEmpty && event.keyCode == 48 {
                if !isBackRevealed && effectiveQuestionMode == .cloze && !unrevealedClozeTokens.isEmpty {
                    stepRevealNextClozeBlank()
                    return nil
                }
            }

            if flags.isEmpty && (event.keyCode == 36 || event.keyCode == 76) {
                if !isBackRevealed {
                    revealFullBackWithFlip()
                    return nil
                }
            }

            if flags.isEmpty, let digit = Int(chars), (1...4).contains(digit), let rating = ReviewRating(rawValue: digit) {
                guard !event.isARepeat else { return nil }
                if !isBackRevealed {
                    reviewSpeechSession.stop()
                    revealFullBackWithFlip()
                    return nil
                }
                gradeCurrentCard(card: card, rating: rating)
                return nil
            }

            if flags.isEmpty && chars == "c" {
                withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                    isRightContextOpen.toggle()
                    if isRightContextOpen {
                        loadSourceCropPreview()
                    }
                }
                return nil
            }

            if (flags.isEmpty && (chars == "o" || chars == "s")) || (flags == .command && chars == "l") {
                jumpToOriginPDF(for: card)
                return nil
            }

            if flags.isEmpty && chars == "f" {
                toggleStarCard(card.id)
                return nil
            }

            if flags.isEmpty && chars == "m" {
                jumpToOriginMindMapNode(for: card)
                return nil
            }

            if flags.isEmpty && chars == "e" {
                openCardEditor(for: card)
                return nil
            }

            if flags.isEmpty && chars == "b" {
                buryCurrentCardForTomorrow(card: card)
                return nil
            }

            if flags.isEmpty && (event.keyCode == 123 || chars == "[") {
                stepQueueCard(delta: -1)
                return nil
            }
            if flags.isEmpty && (event.keyCode == 124 || chars == "]") {
                stepQueueCard(delta: 1)
                return nil
            }

            return event
        }
    }

    struct RemoteReviewUICommand: Codable {
        var tab: String?
        var cardID: String?
        var deckName: String?
        var isBackRevealed: Bool?
        var rightDrawer: String?
        var leftSidebar: Bool?
        var dueOnly: Bool? = nil
        var rating: Int? = nil
        var documentID: String? = nil
        var tag: String? = nil
        var colorIndex: Int? = nil
        var starredOnly: Bool? = nil
        var sort: String? = nil
        var search: String? = nil
        var compact: Bool? = nil
        var multiSelect: Bool? = nil
        var selectedCardIDs: [String]? = nil
        var requestID: String? = nil
        var studySetID: String? = nil
    }

    private struct RemoteReviewUIAppliedState: Encodable {
        let requestID: String?
        let applied: Bool
        let studySetID: String?
        let tab: String
        let cardID: String?
        let deckName: String
        let isBackRevealed: Bool
        let rightDrawer: String
        let leftSidebar: Bool
        let dueOnly: Bool
        let rating: Int
        let documentID: String
        let tag: String
        let colorIndex: Int
        let starredOnly: Bool
        let sort: String
        let search: String
        let compact: Bool
        let multiSelect: Bool
        let selectedCardIDs: [String]
    }

    @discardableResult
    func applyRemoteReviewUIStateIfPending() -> Bool {
        guard let rawJSON = store.database.getSetting(forKey: "review.ui.command"),
              !rawJSON.isEmpty,
              let data = rawJSON.data(using: .utf8),
              let cmd = try? JSONDecoder().decode(RemoteReviewUICommand.self, from: data) else {
            return false
        }
        if let intendedStudySetID = cmd.studySetID,
           intendedStudySetID != effectiveStudySetScopeID {
            return false
        }
        let previousCardID = currentCardID
        if let dueOnly = cmd.dueOnly { filterDueOnly = dueOnly }
        if let rating = cmd.rating {
            if rating == 0 {
                selectedRatingFilter = nil
            } else if let value = ReviewRating(rawValue: rating) {
                selectedRatingFilter = value
            }
        }
        if let documentID = cmd.documentID {
            selectedDocumentFilter = documentID.isEmpty ? nil : documentID
        }
        if let tag = cmd.tag {
            selectedTagFilter = tag.isEmpty ? nil : tag
        }
        if let colorIndex = cmd.colorIndex {
            if colorIndex == -1 {
                selectedColorFilter = nil
            } else if (0..<16).contains(colorIndex) {
                selectedColorFilter = colorIndex
            }
        }
        if let starredOnly = cmd.starredOnly { filterStarredOnly = starredOnly }
        if let sort = cmd.sort, let order = ReviewQueueSortOrder(rawValue: sort) {
            if order == .randomShuffle { shuffleSeed &+= 1 }
            sortOrder = order
        }
        if let search = cmd.search { searchQuery = search }
        if let compact = cmd.compact { isBrowserCompact = compact }
        suppressNextCardReset = false

        if let deck = cmd.deckName,
           deck.isEmpty || standaloneDeckID == nil || allScopedCards.contains(where: { $0.deckName == deck }) {
            selectedDeckName = deck.isEmpty ? nil : deck
        }
        if let rawTab = cmd.tab?.lowercased() {
            switch rawTab {
            case "deckhome", "decks", "home":
                activeTab = .deckHome
            case "due", "duestage", "duequeue", "session", "review":
                isStudyingIncorrectOnly = false
                // An explicit due request remains due even when its queue is empty.
                activeTab = .dueStage
            case "cram", "cramall", "cramallstage", "practiceall", "practice":
                cramCompletedIDs.removeAll()
                isStudyingIncorrectOnly = false
                activeTab = .cramAllStage
            case "incorrect", "mistakes":
                cramCompletedIDs.removeAll()
                isStudyingIncorrectOnly = true
                activeTab = .cramAllStage
            case "browser", "cardbrowser", "list", "cards":
                activeTab = .cardBrowser
            case "stats", "heatmap", "statsheatmap", "analytics":
                activeTab = .statsHeatmap
            default:
                break
            }
        }
        if cmd.multiSelect == false {
            isBrowserMultiSelectEnabled = false
            browserSelectedCardIDs.removeAll()
        } else {
            if let multiSelect = cmd.multiSelect {
                isBrowserMultiSelectEnabled = multiSelect
            }
            let visibleIDs = Set(filteredCards.map(\.id))
            if let selectedCardIDs = cmd.selectedCardIDs {
                browserSelectedCardIDs = Set(selectedCardIDs).intersection(visibleIDs)
                isBrowserMultiSelectEnabled = true
            } else {
                browserSelectedCardIDs.formIntersection(visibleIDs)
            }
        }
        syncCurrentCardSelection()

        let effectiveCards = activeTab == .cardBrowser ? filteredCards : activeQueueCards
        if let cid = cmd.cardID, !cid.isEmpty {
            if let exact = effectiveCards.first(where: { $0.id == cid || $0.id.hasPrefix(cid) }) {
                currentCardID = exact.id
                browserSelectedCardID = exact.id
                resetCardRevealState()
            }
        }
        if effectiveCards.isEmpty {
            currentCardID = nil
            if activeTab == .cardBrowser {
                browserSelectedCardID = nil
            }
            resetCardRevealState()
        } else if let rev = cmd.isBackRevealed {
            if rev {
                suppressNextCardReset = currentCardID != previousCardID
                if let parsed = activeParsedCloze {
                    revealedClozeTokenIDs = Set(parsed.tokens.map(\.id))
                }
                isBackRevealed = true
                isImageMaskRevealed = true
            } else {
                resetCardRevealState()
            }
        }
        if let drawer = cmd.rightDrawer?.lowercased() {
            switch drawer {
            case "card", "source-card", "sourcecard", "excerpt":
                isRightContextOpen = true
                rightDrawerTab = .sourceCard
            case "closed", "none", "false", "off":
                isRightContextOpen = false
            case "context", "dual", "dualsplit", "both", "split", "on", "true":
                isRightContextOpen = true
                rightDrawerTab = .dualSplit
                loadSourceCropPreview()
            case "source", "pdf", "originalbookpdf", "book", "origin", "document":
                isRightContextOpen = true
                rightDrawerTab = .originalBookPDF
                loadSourceCropPreview()
            case "mindmap", "mindmapposition", "map", "tree":
                isRightContextOpen = true
                rightDrawerTab = .mindMapPosition
            default:
                break
            }
        }
        if let left = cmd.leftSidebar {
            isLeftSidebarOpen = left
        }
        let visibleBrowserCards = filteredCards
        let browserCard = visibleBrowserCards.first { $0.id == browserSelectedCardID }
            ?? visibleBrowserCards.first
        let visibleCard = activeTab == .cardBrowser ? browserCard : currentCard
        let appliedState = RemoteReviewUIAppliedState(
            requestID: cmd.requestID,
            applied: true,
            studySetID: effectiveStudySetScopeID,
            tab: activeTab.rawValue,
            cardID: visibleCard?.id,
            deckName: selectedDeckName ?? "",
            isBackRevealed: visibleCard != nil && isBackRevealed,
            rightDrawer: isRightContextOpen ? rightDrawerTab.rawValue : "closed",
            leftSidebar: isLeftSidebarOpen,
            dueOnly: filterDueOnly,
            rating: selectedRatingFilter?.rawValue ?? 0,
            documentID: selectedDocumentFilter ?? "",
            tag: selectedTagFilter ?? "",
            colorIndex: selectedColorFilter ?? -1,
            starredOnly: filterStarredOnly,
            sort: sortOrder.rawValue,
            search: searchQuery,
            compact: isBrowserCompact,
            multiSelect: isBrowserMultiSelectEnabled,
            selectedCardIDs: browserSelectedCardIDs.sorted()
        )
        if let appliedData = try? JSONEncoder().encode(appliedState),
           let appliedJSON = String(data: appliedData, encoding: .utf8) {
            do {
                try store.database.inTransaction {
                    store.database.setSetting(appliedJSON, forKey: "review.ui.applied")
                    // Keep acknowledgement and conditional consumption under one
                    // write transaction so a concurrent CLI cannot lose its request.
                    if store.database.getSetting(forKey: "review.ui.applied") == appliedJSON,
                       store.database.getSetting(forKey: "review.ui.command") == rawJSON {
                        store.database.setSetting("", forKey: "review.ui.command")
                    }
                }
            } catch {
                // The native state was applied, but leave delivery pending when
                // acknowledgement persistence fails; the CLI must not claim success.
                return true
            }
        }
        return true
    }

    func removeKeyboardShortcuts() {
        reviewSpeechSession.stop()
        if let monitor = keyEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyEventMonitor = nil
        }
    }
}
