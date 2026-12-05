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

// MARK: - 1:1 MarginNote 4 Review Card Decks Home & Immersive Flip Workbench (`ReviewStudioView`)

@MainActor
public struct ReviewStudioView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    private let snapshotSurface: ReviewSnapshotSurface?
    let standaloneDeckID: String?

    // Top Navigation & Scope State
    @State var activeTab: ReviewWorkbenchTab = .deckHome
    @State private var didInitializeTabForContext: Bool = false
    @State private var lastObservedActiveStudySetID: String? = nil
    @State var scopeCurrentStudySetOnly: Bool = false
    @State var selectedDeckName: String? = nil
    @State var selectedBranchRootNodeID: String? = nil
    @State var selectedModeFilter: FlashcardQuestionMode? = nil
    @State var selectedColorFilter: Int? = nil
    @State var selectedTagFilter: String? = nil
    @State var filterDueOnly = false
    @State var selectedRatingFilter: ReviewRating? = nil
    @State var selectedDocumentFilter: String? = nil
    @State var isReviewFilterPopoverPresented = false
    @State var sortOrder: ReviewQueueSortOrder = .dueDateAscending
    @State var shuffleSeed: UInt64 = 1
    @State var searchQuery: String = ""
    @State var deckSearchQuery: String = ""
    @State var isLeftSidebarOpen: Bool = false
    @State var isRightContextOpen: Bool = false
    @State var isStatsPopoverPresented: Bool = false
    @State var rightDrawerTab: ReviewRightDrawerTab = .sourceCard
    @State var pdfPreviewPageOffset: Int = 0
    @State var pdfPreviewZoomScale: CGFloat = 0.0 // 0 = auto fit

    // Card Stage & Progressive Cloze State
    @State var currentCardID: String? = nil
    @State var browserSelectedCardID: String? = nil
    @State var isBrowserCompact = false
    @State var isBrowserMultiSelectEnabled = false
    @State var browserSelectedCardIDs: Set<String> = []
    @State var browserActionError: String? = nil
    @State var cardQuestionModeOverride: FlashcardQuestionMode? = nil
    @State var clozeRevealMode: ClozeRevealMode = .hideAllRevealOne
    @State var activeSingleClozeGroup: Int = 1
    @State var revealedClozeTokenIDs: Set<Int> = []
    @State var isBackRevealed: Bool = false
    @State var isImageMaskRevealed: Bool = false
    @State var cardFlipSession: ReviewCard3DFlipSession? = nil
    @State var cachedFlipFaces: ReviewCardFlipFaceCacheEntry? = nil
    @State var flipFacePrewarmTask: Task<Void, Never>? = nil
    @State var lastCardStageSize: CGSize = CGSize(width: 860, height: 560)
    @State var cardPresentedAt: Date = Date()
    @State var cramCompletedIDs: Set<String> = []
    @State var sessionIncorrectCardIDs: Set<String> = []
    @State var isStudyingIncorrectOnly: Bool = false
    @State var starredCardIDs: Set<String> = []
    @State var filterStarredOnly: Bool = false
    @State var suppressNextCardReset: Bool = false
    @State var hoveredRating: ReviewRating? = nil
    @State var hoveredToolbarKey: String? = nil
    @State var hoveredClozeTokenID: Int? = nil

    // Inline Review Comment (`在这里添加复习过程的批注.`)
    @State var isAddingInlineReviewComment: Bool = false
    @State var inlineReviewCommentDraft: String = ""
    @State var sessionReviewComments: [String: [String]] = [:]

    // Scheduler, Undo & Session Telemetry
    @State var desiredRetention: Double = 0.90
    @State var retentionChangeGeneration: UInt64 = 0
    @State var undoStack: [ReviewUndoSnapshot] = []
    @State var reviewSessionUndoMetrics: [String: ReviewSessionMetricsSnapshot] = [:]
    @StateObject var reviewSpeechSession = ReviewSpeechSession()
    @StateObject var reviewScratchSession = ReviewScratchSession()
    @State var sessionReviewedCount: Int = 0
    @State var sessionInitialCardCount: Int = 0
    @State var isScratchPadPresented: Bool = false
    @State var reviewWindowIsFullScreen: Bool = false
    @State var sessionCorrectStreak: Int = 0

    // Modals / Popovers (Generate Deck, Create Card, Edit Card, Rename Deck, Export Anki)
    @State var isGeneratePopoverPresented: Bool = false
    @State var genTargetStudySetID: String = ""
    @State var genDeckName: String = ""
    @State var genBranchNodeID: String = ""
    @State var genPreferredMode: FlashcardQuestionMode = .titleToContent
    @State var genOnlyClozeOrEmphasis: Bool = false
    @State var genSplitMultiCloze: Bool = false
    @State var genColorFilter: Set<Int> = []

    @State var isNewCardPopoverPresented: Bool = false
    @State var newCardStudySetID: String = ""
    @State var newCardDeckName: String = ""
    @State var newCardMode: FlashcardQuestionMode = .cloze
    @State var newCardTitle: String = ""
    @State var newCardPrompt: String = ""
    @State var newCardBack: String = ""
    @State var newCardCloze: String = ""
    @State var newCardClozeWord: String = ""
    @State var newCardColorIndex: Int = 7

    @State var isEditPopoverPresented: Bool = false
    @State var editTitle: String = ""
    @State var editPrompt: String = ""
    @State var editBack: String = ""
    @State var editCloze: String = ""
    @State var editClozeTargetWord: String = ""
    @State var editDeckName: String = ""
    @State var editMode: FlashcardQuestionMode = .titleToContent
    @State var editColorIndex: Int = 0
    @State var editTagsText: String = ""

    @State var renameDeckSourceName: String? = nil
    @State var renameDeckDraft: String = ""
    @State var isExportSheetPresented: Bool = false
    @State var isDeckSelectorPopoverPresented: Bool = false
    @State var isSettingsPopoverPresented: Bool = false
    @State var isRefreshingReviewQuestions = false

    // Source PDF Crop Preview, Window Scope & Key Monitor
    @State var sourceCropImage: NSImage? = nil
    @State var sourceCropRequestKey: String? = nil
    @State var reviewCardResources = ReviewCardResources.empty
    @State var reviewCardResourceTask: Task<Void, Never>?
    @State var reviewCardResourceRequestID: UUID?
    @State var keyEventMonitor: Any? = nil
    @State var undoSessionToken: UUID = UUID()
    @State var ownerWindowBox: ReviewWeakWindowBox = ReviewWeakWindowBox()

    public init(
        store: MarginWorkspaceStore,
        snapshotSurface: ReviewSnapshotSurface? = nil,
        deckID: String? = nil
    ) {
        self.store = store
        self.snapshotSurface = snapshotSurface
        self.standaloneDeckID = deckID

        let now = Date()
        let untrashedSets = store.studySets.filter { !$0.isTrashed }
        let untrashedIDs = Set(untrashedSets.map(\.id))

        var initScopeOnly = false
        var initTab: ReviewWorkbenchTab = deckID == nil ? .deckHome : .dueStage
        var initGenSSID = ""
        var initGenDeck = ""
        var initSelectedDeck: String? = nil
        var initIncorrectOnly = false
        var initRightOpen = false
        var initRightTab: ReviewRightDrawerTab = .sourceCard
        var initLeftOpen = false
        var initBackRevealed = false
        var initImageMaskRevealed = false
        var initSuppressReset = false
        var initRevealedClozeIDs: Set<Int> = []

        let requestedStudySet = deckID.flatMap { id in untrashedSets.first(where: { $0.id == id }) }
            ?? (deckID == nil ? store.activeStudySet : nil)
        if let ss = requestedStudySet {
            initScopeOnly = true
            initGenSSID = ss.id
            initGenDeck = ss.title
            let ssCards = store.allFlashcards.filter { $0.studySetID == ss.id }
            // An empty due queue never silently starts non-persistent practice.
            initTab = ssCards.isEmpty && deckID == nil ? .deckHome : .dueStage
        } else if let firstSS = untrashedSets.first {
            initGenSSID = firstSS.id
            initGenDeck = firstSS.title
        }

        let scopedPool: [Flashcard] = {
            if let ssID = deckID ?? (initScopeOnly ? store.activeStudySet?.id : nil) {
                return store.allFlashcards.filter { $0.studySetID == ssID }
            }
            return store.allFlashcards.filter { untrashedIDs.contains($0.studySetID) }
        }()

        var explicitCardID: String? = nil
        if let rawJSON = store.database.getSetting(forKey: "review.ui.command"),
           !rawJSON.isEmpty,
           let data = rawJSON.data(using: .utf8),
           let cmd = try? JSONDecoder().decode(RemoteReviewUICommand.self, from: data),
           cmd.studySetID == nil || cmd.studySetID == (deckID ?? store.activeStudySet?.id) {
            // Snapshot hosts render without onAppear; hydrate the same filter state
            // that the live workspace consumes from the typed CLI command.
            _filterDueOnly = State(initialValue: cmd.dueOnly ?? false)
            _selectedRatingFilter = State(initialValue: cmd.rating.flatMap { ReviewRating(rawValue: $0) })
            _selectedDocumentFilter = State(initialValue: cmd.documentID.flatMap {
                let value = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            })
            _selectedTagFilter = State(initialValue: cmd.tag.flatMap {
                let value = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            })
            _selectedColorFilter = State(initialValue: cmd.colorIndex.flatMap {
                (0...15).contains($0) ? $0 : nil
            })
            _filterStarredOnly = State(initialValue: cmd.starredOnly ?? false)
            _sortOrder = State(initialValue: cmd.sort.flatMap { ReviewQueueSortOrder(rawValue: $0) } ?? .dueDateAscending)
            _searchQuery = State(initialValue: cmd.search ?? "")
            _isBrowserCompact = State(initialValue: cmd.compact ?? false)
            _isBrowserMultiSelectEnabled = State(initialValue: cmd.multiSelect ?? (cmd.selectedCardIDs != nil))
            let initialSelectedIDs = cmd.multiSelect == false ? Set<String>() : Set(cmd.selectedCardIDs ?? [])
            _browserSelectedCardIDs = State(initialValue: initialSelectedIDs.intersection(Set(scopedPool.map(\.id))))
            if let deck = cmd.deckName,
               deck.isEmpty || deckID == nil || scopedPool.contains(where: { $0.deckName == deck }) {
                initSelectedDeck = deck.isEmpty ? nil : deck
            }
            if let rawTab = cmd.tab?.lowercased() {
                switch rawTab {
                case "deckhome", "decks", "home":
                    initTab = .deckHome
                case "due", "duestage", "duequeue", "session", "review":
                    initIncorrectOnly = false
                    // An explicit due request must preserve an empty due queue.
                    initTab = .dueStage
                case "cram", "cramall", "cramallstage", "practiceall", "practice":
                    initIncorrectOnly = false
                    initTab = .cramAllStage
                case "incorrect", "mistakes":
                    initIncorrectOnly = true
                    initTab = .cramAllStage
                case "browser", "cardbrowser", "list", "cards":
                    initTab = .cardBrowser
                case "stats", "heatmap", "statsheatmap", "analytics":
                    initTab = .statsHeatmap
                default:
                    break
                }
            }
            if let cid = cmd.cardID, !cid.isEmpty {
                explicitCardID = cid
            }
            if let rev = cmd.isBackRevealed {
                initBackRevealed = rev
                initImageMaskRevealed = rev
                initSuppressReset = rev
            }
            if let drawer = cmd.rightDrawer?.lowercased() {
                switch drawer {
                case "closed", "none", "false", "off":
                    initRightOpen = false
                case "context", "dual", "dualsplit", "both", "split", "on", "true":
                    initRightOpen = true
                    initRightTab = .dualSplit
                case "card", "source-card", "sourcecard", "excerpt":
                    initRightOpen = true
                    initRightTab = .sourceCard
                case "source", "pdf", "book", "origin", "document", "originalbookpdf":
                    initRightOpen = true
                    initRightTab = .originalBookPDF
                case "mindmap", "map", "tree", "mindmapposition":
                    initRightOpen = true
                    initRightTab = .mindMapPosition
                default:
                    break
                }
            }
            if let left = cmd.leftSidebar {
                initLeftOpen = left
            }
        }

        let deckFiltered = scopedPool.filter { card in
            if let d = initSelectedDeck, card.deckName != d { return false }
            return true
        }
        let orderedQueue: [Flashcard] = {
            if initTab == .cramAllStage {
                return deckFiltered.sorted { $0.dueAt < $1.dueAt }
            }
            return deckFiltered
                .filter { $0.dueAt <= now }
                .sorted {
                    $0.dueAt == $1.dueAt ? $0.id < $1.id : $0.dueAt < $1.dueAt
                }
        }()

        let chosenCard: Flashcard? = {
            if let cid = explicitCardID,
               let exact = scopedPool.first(where: { $0.id == cid || $0.id.hasPrefix(cid) }) {
                return exact
            }
            return orderedQueue.first
        }()

        if initBackRevealed, let card = chosenCard {
            let markup: String = {
                if !card.clozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return card.clozeMarkup
                }
                if ProgressiveClozeEngine.parse(card.frontPrompt).hasCloze { return card.frontPrompt }
                if ProgressiveClozeEngine.parse(card.backContent).hasCloze { return card.backContent }
                return ""
            }()
            if !markup.isEmpty {
                let parsed = ProgressiveClozeEngine.parse(markup)
                if parsed.hasCloze {
                    initRevealedClozeIDs = Set(parsed.tokens.map(\.id))
                }
            }
        }

        let loadedStarred: Set<String> = {
            guard let raw = store.database.getSetting(forKey: "review.starred.cardIDs"),
                  let data = raw.data(using: .utf8),
                  let arr = try? JSONDecoder().decode([String].self, from: data) else {
                return []
            }
            return Set(arr)
        }()

        _activeTab = State(initialValue: initTab)
        _didInitializeTabForContext = State(initialValue: true)
        _lastObservedActiveStudySetID = State(initialValue: deckID ?? store.activeStudySet?.id)
        _sessionInitialCardCount = State(initialValue: orderedQueue.count)
        _scopeCurrentStudySetOnly = State(initialValue: initScopeOnly)
        _selectedDeckName = State(initialValue: initSelectedDeck)
        _isStudyingIncorrectOnly = State(initialValue: initIncorrectOnly)
        _isRightContextOpen = State(initialValue: initRightOpen)
        _rightDrawerTab = State(initialValue: initRightTab)
        _isLeftSidebarOpen = State(initialValue: initLeftOpen)
        _currentCardID = State(initialValue: chosenCard?.id)
        _isBackRevealed = State(initialValue: initBackRevealed)
        _isImageMaskRevealed = State(initialValue: initImageMaskRevealed)
        _suppressNextCardReset = State(initialValue: initSuppressReset)
        _revealedClozeTokenIDs = State(initialValue: initRevealedClozeIDs)
        _starredCardIDs = State(initialValue: loadedStarred)
        _genTargetStudySetID = State(initialValue: initGenSSID)
        _genDeckName = State(initialValue: initGenDeck)
        _newCardStudySetID = State(initialValue: initGenSSID)
        _newCardDeckName = State(initialValue: initGenDeck)

        // All bindings now contain their initial values. Reuse the live queue
        // derivation so an offscreen host cannot select or reveal a filtered-out card.
        let initialVisibleCards = initTab == .cardBrowser ? filteredCards : activeQueueCards
        let initialVisibleCard = explicitCardID.flatMap { id in
            initialVisibleCards.first { $0.id == id || $0.id.hasPrefix(id) }
        } ?? initialVisibleCards.first
        _currentCardID = State(initialValue: initialVisibleCard?.id)
        _browserSelectedCardID = State(initialValue: initTab == .cardBrowser ? initialVisibleCard?.id : nil)
        _sessionInitialCardCount = State(initialValue: activeQueueCards.count)
        _browserSelectedCardIDs = State(initialValue: browserSelectedCardIDs.intersection(Set(filteredCards.map(\.id))))
        _isBackRevealed = State(initialValue: initBackRevealed && initialVisibleCard != nil)
        _isImageMaskRevealed = State(initialValue: initImageMaskRevealed && initialVisibleCard != nil)
        let visibleClozeMarkup: String = {
            guard let card = initialVisibleCard else { return "" }
            if !card.clozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return card.clozeMarkup
            }
            if ProgressiveClozeEngine.parse(card.frontPrompt).hasCloze { return card.frontPrompt }
            if ProgressiveClozeEngine.parse(card.backContent).hasCloze { return card.backContent }
            return ""
        }()
        _revealedClozeTokenIDs = State(initialValue: initBackRevealed
            ? Set(ProgressiveClozeEngine.parse(visibleClozeMarkup).tokens.map(\.id)) : [])
    }

    /// Registers `ReviewStudioView` into `ReviewEngineBridgeRegistry` so `ReviewStudioHostView` automatically renders it.
    @MainActor
    public static func registerIntoFacade() {
        ReviewEngineBridgeRegistry.shared.makeReviewStudioView = { workspaceStore in
            AnyView(ReviewStudioView(store: workspaceStore))
        }
    }

    var palette: MarginThemePalette { store.palette }

    var isSnapshotHost: Bool { snapshotSurface != nil }

    func reviewAnimation(_ animation: Animation) -> Animation? {
        MarginTokens.Motion.resolve(animation, reduceMotion: reduceMotion)
    }

    var brandTint: Color {
        palette.accent.color
    }

    var onAccentText: Color {
        palette.onAccentForeground.color
    }

    var scheduler: FSRSv5Scheduler {
        FSRSv5Scheduler(
            algorithm: store.reviewAlgorithm,
            fsrsParameters: FSRSv5Parameters(desiredRetention: desiredRetention)
        )
    }

    // MARK: - Scoped Data & Computed Collections

    var activeUntrashedStudySets: [StudySet] {
        store.studySets.filter { !$0.isTrashed }
    }

    private var untrashedStudySetIDs: Set<String> {
        Set(activeUntrashedStudySets.map(\.id))
    }

    var effectiveStudySetScopeID: String? {
        if let standaloneDeckID { return standaloneDeckID }
        guard scopeCurrentStudySetOnly else { return nil }
        return store.activeStudySet?.id
    }

    var allScopedCards: [Flashcard] {
        let base: [Flashcard]
        if let ssID = effectiveStudySetScopeID {
            base = store.allFlashcards.filter { $0.studySetID == ssID }
        } else {
            let eligibleStudySetIDs = untrashedStudySetIDs
            base = store.allFlashcards.filter { eligibleStudySetIDs.contains($0.studySetID) }
        }
        guard let branchID = selectedBranchRootNodeID else { return base }
        let branchNodeIDs = collectBranchNodeIDs(rootID: branchID, studySetID: effectiveStudySetScopeID)
        guard !branchNodeIDs.isEmpty else { return base }
        return base.filter { card in
            guard let nid = card.sourceNodeID else { return false }
            return branchNodeIDs.contains(nid)
        }
    }

    var filteredCards: [Flashcard] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let now = Date()
        let ratings = selectedRatingFilter == nil ? [:] : latestReviewRatingsByCard
        let cards = allScopedCards.filter { card in
            if let deck = selectedDeckName, card.deckName != deck { return false }
            if let mode = selectedModeFilter, card.questionMode != mode { return false }
            if let color = selectedColorFilter, card.colorIndex != color { return false }
            if let tag = selectedTagFilter, !card.tags.contains(tag) { return false }
            if filterStarredOnly && !starredCardIDs.contains(card.id) { return false }
            if filterDueOnly && card.dueAt > now { return false }
            if let rating = selectedRatingFilter, ratings[card.id] != rating { return false }
            if let documentID = selectedDocumentFilter, card.documentID != documentID { return false }
            if !q.isEmpty {
                let hay = "\(card.frontTitle) \(card.frontPrompt) \(card.backContent) \(card.deckName) \(card.tags.joined(separator: " "))".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
        return applySortOrder(cards)
    }

    var dueQueueCards: [Flashcard] {
        let now = Date()
        // Filtering must not silently replace the user's selected sort order.
        return filteredCards.filter { $0.dueAt <= now }
    }

    private var cramQueueCards: [Flashcard] {
        let basePool = isStudyingIncorrectOnly
            ? filteredCards.filter { sessionIncorrectCardIDs.contains($0.id) }
            : filteredCards
        let remaining = basePool.filter { !cramCompletedIDs.contains($0.id) }
        return remaining
    }

    var activeQueueCards: [Flashcard] {
        switch activeTab {
        case .cramAllStage:
            return cramQueueCards
        default:
            return dueQueueCards
        }
    }

    var currentCard: Flashcard? {
        if activeTab == .cardBrowser {
            let cards = filteredCards
            if let cardID = browserSelectedCardID,
               let selected = cards.first(where: { $0.id == cardID }) {
                return selected
            }
            return cards.first
        }
        let queue = activeQueueCards
        if let cid = currentCardID, let exact = queue.first(where: { $0.id == cid }) {
            return exact
        }
        return queue.first
    }

    var effectiveQuestionMode: FlashcardQuestionMode {
        if let overrideMode = cardQuestionModeOverride {
            return overrideMode
        }
        if activeParsedCloze != nil {
            return .cloze
        }
        return currentCard?.questionMode ?? .titleToContent
    }

    private var activeClozeSourceMarkup: String {
        guard let card = currentCard else { return "" }
        if !card.clozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return card.clozeMarkup
        }
        let parsedPrompt = ProgressiveClozeEngine.parse(card.frontPrompt)
        if parsedPrompt.hasCloze { return card.frontPrompt }
        let parsedBack = ProgressiveClozeEngine.parse(card.backContent)
        if parsedBack.hasCloze { return card.backContent }
        return ""
    }

    var activeParsedCloze: ParsedProgressiveCloze? {
        let markup = activeClozeSourceMarkup
        guard !markup.isEmpty else { return nil }
        let parsed = ProgressiveClozeEngine.parse(markup)
        return parsed.hasCloze ? parsed : nil
    }

    var unrevealedClozeTokens: [ProgressiveClozeToken] {
        guard let parsed = activeParsedCloze else { return [] }
        return parsed.tokens.filter { token in
            if clozeRevealMode == .hideOneRevealAll && token.groupIndex != activeSingleClozeGroup {
                return false
            }
            return !revealedClozeTokenIDs.contains(token.id)
        }
    }

    var analyticsReport: ReviewStatsReport {
        let cards = allScopedCards.filter { selectedDeckName == nil || $0.deckName == selectedDeckName }
        let cardIDs = Set(cards.map(\.id))
        let logs = store.allReviewLogs.filter { cardIDs.contains($0.cardID) }
        return ReviewAnalyticsEngine.computeStats(cards: cards, logs: logs, scheduler: scheduler)
    }

    var deckCoverItems: [MarginDeckCoverItem] {
        let now = Date()
        let ssMap = Dictionary(uniqueKeysWithValues: activeUntrashedStudySets.map { ($0.id, $0) })
        let grouped = Dictionary(grouping: allScopedCards) { "\($0.studySetID)\u{001F}\($0.deckName)" }
        let q = deckSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var items: [MarginDeckCoverItem] = grouped.keys.sorted().compactMap { key in
            guard let cards = grouped[key], let firstCard = cards.first else { return nil }
            let name = firstCard.deckName
            let primarySSID = cards.first?.studySetID
            let ssTitle = primarySSID.flatMap { ssMap[$0]?.title } ?? "跨学习集卡组"
            if !q.isEmpty {
                let hay = "\(name) \(ssTitle) \(cards.prefix(6).map(\.frontTitle).joined(separator: " "))".lowercased()
                if !hay.contains(q) { return nil }
            }
            let due = cards.filter { $0.dueAt <= now }.count
            let newCnt = cards.filter { $0.state == .new }.count
            let learnCnt = cards.filter { $0.state == .learning || $0.state == .relearning }.count
            let revCnt = cards.filter { $0.state == .review }.count
            let colorCounts = Dictionary(grouping: cards, by: \.colorIndex).mapValues(\.count)
            let domColor = colorCounts.max(by: { $0.value < $1.value })?.key ?? 7
            let samples = Array(cards.map(\.frontTitle).filter { !$0.isEmpty }.prefix(2))
            let latest = cards.compactMap { $0.lastReviewedAt ?? $0.createdAt }.max() ?? now
            return MarginDeckCoverItem(
                id: "deck::\(firstCard.studySetID)::\(name)",
                deckName: name,
                studySetID: primarySSID,
                studySetTitle: ssTitle,
                dominantColorIndex: domColor,
                totalCount: cards.count,
                dueCount: due,
                newCount: newCnt,
                learningCount: learnCnt,
                masteredCount: revCnt,
                sampleQuestionTitles: samples,
                lastUpdatedAt: latest,
                isSmartAllDueDeck: false
            )
        }

        items.sort { lhs, rhs in
            if (lhs.dueCount > 0) != (rhs.dueCount > 0) {
                return lhs.dueCount > rhs.dueCount
            }
            if lhs.dueCount != rhs.dueCount {
                return lhs.dueCount > rhs.dueCount
            }
            return lhs.deckName.localizedStandardCompare(rhs.deckName) == .orderedAscending
        }

        if items.count >= 2 && q.isEmpty && effectiveStudySetScopeID != nil {
            let totalDue = allScopedCards.filter { $0.dueAt <= now }.count
            let totalNew = allScopedCards.filter { $0.state == .new }.count
            let totalLearn = allScopedCards.filter { $0.state == .learning || $0.state == .relearning }.count
            let totalRev = allScopedCards.filter { $0.state == .review }.count
            let smartAll = MarginDeckCoverItem(
                id: "__smart_all_due__",
                deckName: "全部待复习卡片",
                studySetID: effectiveStudySetScopeID,
                studySetTitle: "汇总 \(items.count) 个复习卡片组",
                dominantColorIndex: 7,
                totalCount: allScopedCards.count,
                dueCount: totalDue,
                newCount: totalNew,
                learningCount: totalLearn,
                masteredCount: totalRev,
                sampleQuestionTitles: Array(allScopedCards.filter { $0.dueAt <= now }.prefix(2).map(\.frontTitle)),
                lastUpdatedAt: now,
                isSmartAllDueDeck: true
            )
            items.insert(smartAll, at: 0)
        }

        return items
    }

    var availableDeckNames: [String] {
        Array(Set(allScopedCards.map(\.deckName))).sorted()
    }

    var availableTags: [String] {
        Array(Set(allScopedCards.flatMap(\.tags))).sorted()
    }

    private static func statePriority(_ s: FlashcardState) -> Int {
        switch s {
        case .relearning: return 0
        case .learning: return 1
        case .review: return 2
        case .new: return 3
        }
    }

    private func applySortOrder(_ cards: [Flashcard]) -> [Flashcard] {
        switch sortOrder {
        case .addedDateDescending:
            return cards.sorted {
                $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
            }
        case .dueDateAscending:
            return cards.sorted {
                $0.dueAt == $1.dueAt ? $0.id < $1.id : $0.dueAt < $1.dueAt
            }
        case .randomShuffle:
            return cards.sorted { a, b in
                let ha = Self.stableShuffleHash(a.id, seed: shuffleSeed)
                let hb = Self.stableShuffleHash(b.id, seed: shuffleSeed)
                return ha == hb ? a.id < b.id : ha < hb
            }
        case .sourcePageOrder:
            let documents = Dictionary(uniqueKeysWithValues: store.documents.map { ($0.id, $0.title) })
            return cards.sorted { a, b in
                if a.documentID != b.documentID {
                    guard let aID = a.documentID else { return false }
                    guard let bID = b.documentID else { return true }
                    let comparison = (documents[aID] ?? aID).localizedStandardCompare(documents[bID] ?? bID)
                    return comparison == .orderedSame ? aID < bID : comparison == .orderedAscending
                }
                let pa = a.pageIndex.map { max(0, $0) } ?? Int.max
                let pb = b.pageIndex.map { max(0, $0) } ?? Int.max
                if pa != pb { return pa < pb }
                return a.createdAt == b.createdAt ? a.id < b.id : a.createdAt < b.createdAt
            }
        case .difficultyDescending:
            return cards.sorted { a, b in
                let ad = a.difficulty.isFinite ? a.difficulty : 0
                let bd = b.difficulty.isFinite ? b.difficulty : 0
                if ad != bd { return ad > bd }
                return a.dueAt == b.dueAt ? a.id < b.id : a.dueAt < b.dueAt
            }
        case .titleAlphabetical:
            return cards.sorted { a, b in
                let aText = a.frontTitle.isEmpty ? a.frontPrompt : a.frontTitle
                let bText = b.frontTitle.isEmpty ? b.frontPrompt : b.frontTitle
                let comparison = aText.localizedStandardCompare(bText)
                return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
            }
        }
    }

    private static func stableShuffleHash(_ id: String, seed: UInt64) -> UInt64 {
        var h: UInt64 = 14695981039346656037 ^ seed
        for byte in id.utf8 {
            h ^= UInt64(byte)
            h &*= 1099511628211
        }
        return h
    }

    // MARK: - Root Body

    @ViewBuilder
    public var body: some View {
        if let snapshotSurface {
            reviewSnapshotContent(snapshotSurface)
        } else {
            rootContent
        }
    }

    private var rootContent: some View {
        VStack(spacing: 0) {
            if isIndependentReviewWorkspace {
                independentReviewToolbar
            } else {
                reviewTopToolbar
            }

            switch activeTab {
            case .deckHome:
                deckHomeStage
            case .dueStage, .cramAllStage:
                immersiveReviewStage
            case .cardBrowser:
                cardBrowserStage
            case .statsHeatmap:
                ReviewHeatmapAndStatsView(
                    report: analyticsReport,
                    palette: palette,
                    onSelectDeckForReview: { deckName in
                        selectedDeckName = deckName
                        isStudyingIncorrectOnly = false
                        activeTab = .dueStage
                        syncCurrentCardSelection()
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.windowBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .preference(
            key: ReviewSessionPresentationPreferenceKey.self,
            value: activeTab == .dueStage || activeTab == .cramAllStage
        )
        .onExitCommand { dismissReviewPresentedSurface() }
        .sheet(isPresented: $isExportSheetPresented) {
            reviewExportConfiguration
        }
        .sheet(isPresented: Binding(
            get: { renameDeckSourceName != nil },
            set: { if !$0 { renameDeckSourceName = nil } }
        )) {
            renameDeckSheet
                .onExitCommand { renameDeckSourceName = nil }
                .presentationBackground(palette.cardElevatedBackground.color)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .background(
            ReviewWindowObserverAnchor(box: ownerWindowBox) { window in
                reviewWindowIsFullScreen = window?.styleMask.contains(.fullScreen) == true
                syncUndoBridge()
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .task(id: store.contentMutationRevision) {
            await refreshReviewRetention()
        }
        .onChange(of: reviewResourceRequestKey, initial: true) { _, _ in
            refreshReviewCardResources()
        }
        .onChange(of: currentFlipFaceCacheKey, initial: true) { _, _ in
            scheduleFlipFacePrewarm()
        }
        .onReceive(store.$uiPresentationRequest) { request in
            guard let request else { return }
            applyReviewPresentationRequest(request)
        }
        .onAppear {
            handleReviewAppearance()
        }
        .onChange(of: store.contentMutationRevision) { _, _ in
            _ = applyRemoteReviewUIStateIfPending()
        }
        .onChange(of: undoStack.count) { _, _ in
            syncUndoBridge()
        }
        .onDisappear {
            reviewCardResourceTask?.cancel()
            reviewCardResourceTask = nil
            reviewCardResourceRequestID = nil
            flipFacePrewarmTask?.cancel()
            flipFacePrewarmTask = nil
            cachedFlipFaces = nil
            removeKeyboardShortcuts()
            ReviewSessionUndoBridge.shared.unregisterSession(store: store, sessionToken: undoSessionToken)
            reviewSpeechSession.stop()
            reviewScratchSession.removeAll()
        }
        .onChange(of: store.activeStudySet?.id) { _, newID in
            handleReviewStudySetChange(newID)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard let window = note.object as? NSWindow, window === ownerWindowBox.window else { return }
            reviewWindowIsFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard let window = note.object as? NSWindow, window === ownerWindowBox.window else { return }
            reviewWindowIsFullScreen = false
        }
        .onChange(of: browserSelectedCardID) { _, _ in
            guard activeTab == .cardBrowser else { return }
            reviewSpeechSession.stop()
            pdfPreviewPageOffset = 0
            loadSourceCropPreview()
        }
        .onChange(of: currentCardID) { _, _ in
            if suppressNextCardReset {
                suppressNextCardReset = false
            } else {
                resetCardRevealState(preserveNarration: true)
            }
            pdfPreviewPageOffset = 0
            isAddingInlineReviewComment = false
            inlineReviewCommentDraft = ""
            loadSourceCropPreview()
            resumeReviewNarrationAfterCardChange()
        }
        .onChange(of: activeTab) { _, newTab in
            reviewSpeechSession.stop()
            isReviewFilterPopoverPresented = false
            if newTab == .cardBrowser { loadSourceCropPreview() }
            if newTab != .dueStage && newTab != .cramAllStage {
                isScratchPadPresented = false
            }
        }
        .onChange(of: selectedDeckName) { _, _ in
            syncCurrentCardSelection()
        }
        .onChange(of: activeQueueCards.map(\.id)) { _, _ in
            // Filters can change the displayed card without a direct row selection.
            // Keep its reveal state and source preview tied to the actual queue ID.
            syncCurrentCardSelection()
        }
        .onChange(of: store.theme) { _, _ in
            loadSourceCropPreview()
        }
        .onChange(of: store.darkModePreserveImageColors) { _, _ in
            loadSourceCropPreview()
        }
    }

    var isEmbeddedInStudyWorkspace: Bool {
        !isIndependentReviewWorkspace && store.activeStudySet != nil
    }

    /// Changes only the existing production presentation bindings.
    /// Snapshot surfaces bypass rootContent and never install this subscriber.
    private func applyReviewPresentationRequest(_ request: MarginUIPresentationRequest) {
        if let standaloneDeckID {
            guard store.activeRoute == .reviewDeck(deckID: standaloneDeckID),
                  request.studySetID == nil || request.studySetID == standaloneDeckID else { return }
        } else if let requestedID = request.studySetID, requestedID != effectiveStudySetScopeID {
            return
        }
        switch request.surface {
        case .reviewSettings:
            if request.isPresented {
                isStatsPopoverPresented = false
                isDeckSelectorPopoverPresented = false
            }
            isSettingsPopoverPresented = request.isPresented
        case .reviewStatistics:
            if request.isPresented {
                isSettingsPopoverPresented = false
                isDeckSelectorPopoverPresented = false
            }
            if !isIndependentReviewWorkspace && request.isPresented && (activeTab == .dueStage || activeTab == .cramAllStage) {
                activeTab = .deckHome
            }
            isStatsPopoverPresented = request.isPresented
        case .reviewExport:
            if request.isPresented {
                isSettingsPopoverPresented = false
                isStatsPopoverPresented = false
                isDeckSelectorPopoverPresented = false
            }
            isExportSheetPresented = request.isPresented
        default:
            return
        }
        Task { @MainActor in
            if store.uiPresentationRequest?.id == request.id { store.uiPresentationRequest = nil }
        }
    }

    private func handleReviewAppearance() {
        ExportCoordinator.installBridgeHandlers()

        if !didInitializeTabForContext {
            didInitializeTabForContext = true
            lastObservedActiveStudySetID = store.activeStudySet?.id
            if let ss = store.activeStudySet {
                scopeCurrentStudySetOnly = true
                genTargetStudySetID = ss.id
                genDeckName = ss.title
                newCardStudySetID = ss.id
                newCardDeckName = ss.title
                let ssCards = store.allFlashcards.filter { $0.studySetID == ss.id }
                activeTab = ssCards.isEmpty ? .deckHome : .dueStage
            } else {
                scopeCurrentStudySetOnly = false
                activeTab = .deckHome
                if let firstSS = activeUntrashedStudySets.first {
                    genTargetStudySetID = firstSS.id
                    genDeckName = firstSS.title
                    newCardStudySetID = firstSS.id
                    newCardDeckName = firstSS.title
                }
            }
        }
        let prevCardID = currentCardID
        syncCurrentCardSelection()
        let hadPendingCmd = applyRemoteReviewUIStateIfPending()
        suppressNextCardReset = hadPendingCmd && prevCardID != currentCardID && isBackRevealed
        syncUndoBridge()
        installKeyboardShortcuts()
        // A request may precede mounting this review context. Reconcile after
        // initialization so statistics uses its real toolbar anchor.
        if let request = store.uiPresentationRequest {
            applyReviewPresentationRequest(request)
        }
    }

    private func handleReviewStudySetChange(_ newID: String?) {
        // Root identity remounts independent review when the route's deck changes.
        guard standaloneDeckID == nil, newID != lastObservedActiveStudySetID else { return }
        lastObservedActiveStudySetID = newID
        undoStack.removeAll()
        reviewSessionUndoMetrics.removeAll()
        sessionReviewComments.removeAll()
        reviewScratchSession.removeAll()
        isScratchPadPresented = false
        cramCompletedIDs.removeAll()
        sessionIncorrectCardIDs.removeAll()
        isStudyingIncorrectOnly = false
        let selectedStudySet: StudySet?
        if let studySetID = newID {
            selectedStudySet = store.studySets.first { (studySet: StudySet) -> Bool in
                studySet.id == studySetID
            }
        } else {
            selectedStudySet = nil
        }
        if let ss = selectedStudySet {
            scopeCurrentStudySetOnly = true
            selectedDeckName = nil
            selectedBranchRootNodeID = nil
            genTargetStudySetID = ss.id
            genDeckName = ss.title
            newCardStudySetID = ss.id
            newCardDeckName = ss.title
            let hasCards: Bool = store.allFlashcards.contains { (card: Flashcard) -> Bool in
                card.studySetID == ss.id
            }
            activeTab = hasCards ? .dueStage : .deckHome
        } else {
            scopeCurrentStudySetOnly = false
            selectedBranchRootNodeID = nil
            activeTab = .deckHome
        }
        syncCurrentCardSelection()
        syncUndoBridge()
    }

    /// Read one typed preference away from the main actor; state changes stay local.
    @MainActor
    private func refreshReviewRetention() async {
        let revision = store.contentMutationRevision
        let editGeneration = retentionChangeGeneration
        let database = store.database
        let value = await Task.detached(priority: .utility) { () -> Double? in
            guard let record = try? MarginPreferenceCatalog.get(
                "review.desired-retention", in: database
            ), case .number(let retention) = record.value else {
                return nil
            }
            return retention
        }.value

        guard !Task.isCancelled,
              store.contentMutationRevision == revision,
              retentionChangeGeneration == editGeneration,
              let value,
              desiredRetention != value else { return }
        desiredRetention = value
    }

}
