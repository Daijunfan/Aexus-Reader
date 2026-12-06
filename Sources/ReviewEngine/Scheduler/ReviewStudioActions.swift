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
    // MARK: - 7. Core Actions, Deck Operations, Origin Jump & Leak-Free Keyboard Shortcuts


    /// A deck selected on the review library opens the independent route. Explicit
    /// practice and browser commands survive mounting through the existing IPC seed.
    func activateReviewDeck(_ item: MarginDeckCoverItem, tab: ReviewWorkbenchTab = .dueStage) {
        let deckName = item.isSmartAllDueDeck ? nil : item.deckName
        if store.isLibraryVisible, let studySetID = item.studySetID,
           let studySet = store.studySets.first(where: { $0.id == studySetID }), !studySet.isTrashed {
            let commandTab: String
            switch tab {
            case .deckHome: commandTab = "home"
            case .dueStage: commandTab = "due"
            case .cramAllStage: commandTab = "cram"
            case .cardBrowser: commandTab = "browser"
            case .statsHeatmap: commandTab = "stats"
            }
            let command = RemoteReviewUICommand(tab: commandTab, cardID: nil, deckName: deckName,
                                               isBackRevealed: false, rightDrawer: "closed", leftSidebar: false)
            if let data = try? JSONEncoder().encode(command), let json = String(data: data, encoding: .utf8) {
                store.database.setSetting(json, forKey: "review.ui.command")
            }
            store.openReviewDeck(deckID: studySetID)
            return
        }
        selectedDeckName = deckName
        isStudyingIncorrectOnly = false
        if tab == .cramAllStage { cramCompletedIDs.removeAll() }
        activeTab = tab
        sessionInitialCardCount = activeQueueCards.count
        syncCurrentCardSelection()
    }

    func prepareGeneratePopoverDefaults(preferredDeck: String?, preferredStudySetID: String? = nil) {
        let ss = preferredStudySetID.flatMap { id in activeUntrashedStudySets.first(where: { $0.id == id }) }
            ?? store.activeStudySet
            ?? activeUntrashedStudySets.first
        if let ss {
            genTargetStudySetID = ss.id
            genDeckName = preferredDeck ?? ss.title
        }
        genBranchNodeID = selectedBranchRootNodeID ?? ""
    }

    func prepareNewCardDefaults(preferredDeck: String?) {
        let ss = store.activeStudySet ?? activeUntrashedStudySets.first
        newCardStudySetID = ss?.id ?? ""
        newCardDeckName = preferredDeck ?? ss?.title ?? "默认卡片组"
        newCardTitle = ""
        newCardPrompt = ""
        newCardBack = ""
        newCardCloze = ""
        newCardClozeWord = ""
    }

    func quickGenerateDeck(for ss: StudySet) {
        let opts = DeckGenerationOptions(
            studySetID: ss.id,
            deckName: ss.title,
            includeNodes: true,
            includeUnlinkedExcerpts: true,
            preferredModeForPlainCards: .titleToContent
        )
        do {
            let summary = try FlashcardDeckGenerator.generateDeck(options: opts, in: store.database)
            store.reloadAll()
            selectedDeckName = summary.deckName
            syncCurrentCardSelection()
            store.showToast("已将「\(ss.title)」\(summary.totalDeckCards) 张卡片加入复习")
        } catch {
            store.showToast("生成复习卡片失败：\(error.localizedDescription)")
        }
    }

    func createManualFlashcard() {
        let targetSSID: String = {
            if !newCardStudySetID.isEmpty { return newCardStudySetID }
            if let act = store.activeStudySet?.id { return act }
            if let first = activeUntrashedStudySets.first?.id { return first }
            let created = store.createStudySet(title: newCardDeckName.isEmpty ? "默认学习集" : newCardDeckName, documentIDs: [], openImmediately: false)
            return created.id
        }()

        let deck = newCardDeckName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "默认卡片组" : newCardDeckName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCloze = ProgressiveClozeEngine.normalizeMarkup(newCardMode == .cloze ? newCardCloze : "")
        let parsed = ProgressiveClozeEngine.parse(normalizedCloze)
        let cleanPrompt = newCardPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = newCardTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? MarginTokens.smartTruncatePreservingSyntax(parsed.hasCloze ? parsed.plainText : (cleanPrompt.isEmpty ? newCardBack : cleanPrompt), limit: 32)
            : newCardTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPrompt = parsed.hasCloze
            ? ProgressiveClozeEngine.maskedPlainPreview(normalizedCloze)
            : (cleanPrompt.isEmpty ? resolvedTitle : cleanPrompt)
        let resolvedBack = newCardBack.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? parsed.plainText
            : newCardBack

        let card = Flashcard(
            studySetID: targetSSID,
            deckName: deck,
            questionMode: parsed.hasCloze ? .cloze : newCardMode,
            frontTitle: resolvedTitle.isEmpty ? "新复习闪卡" : resolvedTitle,
            frontPrompt: resolvedPrompt,
            backContent: resolvedBack,
            clozeMarkup: parsed.hasCloze ? normalizedCloze : "",
            colorIndex: newCardColorIndex,
            dueAt: Date(),
            createdAt: Date()
        )
        do {
            try store.database.upsertFlashcard(card)
            store.reloadAll()
            selectedDeckName = deck
            currentCardID = card.id
            isNewCardPopoverPresented = false
            store.showToast("已创建复习卡片并加入「\(deck)」")
        } catch {
            store.showToast("创建复习卡片失败：\(error.localizedDescription)")
        }
    }

    func saveInlineReviewComment(for card: Flashcard) {
        let text = inlineReviewCommentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sessionReviewComments[card.id, default: []].append(text)
        inlineReviewCommentDraft = ""
        isAddingInlineReviewComment = false
        store.showToast("已添加本次复习临时批注")
    }

    @discardableResult
    func renameDeck(from oldName: String, to rawNewName: String) -> Bool {
        let clean = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        guard clean != oldName else { return true }
        let targets = allScopedCards.filter { $0.deckName == oldName }
        do {
            try store.database.inTransaction {
                for var card in targets {
                    card.deckName = clean
                    try store.database.upsertFlashcard(card)
                }
            }
            discardReviewUndo(for: Set(targets.map(\.id)))
            if selectedDeckName == oldName { selectedDeckName = clean }
            store.reloadAll()
            store.showToast("已重命名复习卡片组为「\(clean)」")
            return true
        } catch {
            store.showToast("重命名复习卡片组失败：\(error.localizedDescription)")
            return false
        }
    }

    func resetDeckProgress(deckName: String) {
        let now = Date()
        let targets = allScopedCards.filter { $0.deckName == deckName }
        do {
            try store.database.inTransaction {
                for var card in targets {
                    card.dueAt = now
                    card.state = .new
                    card.reps = 0
                    card.lapses = 0
                    card.stability = 0
                    card.difficulty = 5
                    card.elapsedDays = 0
                    card.scheduledDays = 0
                    card.sm2EaseFactor = scheduler.sm2Parameters.initialEaseFactor
                    card.sm2Interval = 0
                    card.lastReviewedAt = nil
                    try store.database.upsertFlashcard(card)
                }
            }
            let targetIDs = Set(targets.map(\.id))
            discardReviewUndo(for: targetIDs)
            cramCompletedIDs.subtract(targetIDs)
            sessionIncorrectCardIDs.subtract(targetIDs)
            store.reloadAll()
            syncCurrentCardSelection()
            store.showToast("已重置「\(deckName)」复习进度")
        } catch {
            store.showToast("重置复习进度失败：\(error.localizedDescription)")
        }
    }

    func deleteDeck(deckName: String) {
        let targets = allScopedCards.filter { $0.deckName == deckName }
        do {
            try store.database.inTransaction {
                for card in targets {
                    try store.database.deleteFlashcard(id: card.id)
                }
            }
            let targetIDs = Set(targets.map(\.id))
            discardReviewUndo(for: targetIDs)
            starredCardIDs.subtract(targetIDs)
            persistStarredCards()
            cramCompletedIDs.subtract(targetIDs)
            sessionIncorrectCardIDs.subtract(targetIDs)
            if selectedDeckName == deckName { selectedDeckName = nil }
            store.reloadAll()
            syncCurrentCardSelection()
            store.showToast("已移除复习卡片组「\(deckName)」，原笔记保留")
        } catch {
            store.showToast("移除复习卡片组失败：\(error.localizedDescription)")
        }
    }

    /// Editing or removing a card must not leave an undo step that resurrects an
    /// obsolete version of that card.
    func discardReviewUndo(for cardIDs: Set<String>) {
        let discardedIDs = Set(undoStack.filter { cardIDs.contains($0.previousCard.id) }.map(\.id))
        undoStack.removeAll { discardedIDs.contains($0.id) }
        for id in discardedIDs {
            reviewSessionUndoMetrics.removeValue(forKey: id)
        }
    }

    func persistStarredCards() {
        if let data = try? JSONEncoder().encode(Array(starredCardIDs).sorted()),
           let json = String(data: data, encoding: .utf8) {
            store.database.setSetting(json, forKey: "review.starred.cardIDs")
        }
    }

    func collectBranchNodeIDs(rootID: String, studySetID: String?) -> Set<String> {
        let all = studySetID.map { store.database.listNodes(studySetID: $0) } ?? store.nodes
        let childrenMap = Dictionary(grouping: all, by: { $0.parentID ?? "" })
        var visited = Set<String>([rootID])
        var queue = [rootID]
        var cursor = 0
        while cursor < queue.count {
            let cur = queue[cursor]
            cursor += 1
            for child in childrenMap[cur] ?? [] where visited.insert(child.id).inserted {
                queue.append(child.id)
            }
        }
        return visited
    }

    func resolveMediaImageURL(_ rawPath: String) -> URL? {
        if rawPath.hasPrefix("/") && FileManager.default.fileExists(atPath: rawPath) {
            return URL(fileURLWithPath: rawPath)
        }
        let candidate = store.database.mediaDirectoryURL.appendingPathComponent(rawPath)
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    func splitWordsPreservingPunctuation(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var chunks: [String] = []
        var buf = ""
        for ch in text {
            buf.append(ch)
            let isCJK = ch.unicodeScalars.first.map { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
                    || (0x3400...0x4DBF).contains(scalar.value)
                    || (0x3000...0x303F).contains(scalar.value)
                    || (0xFF00...0xFFEF).contains(scalar.value)
            } ?? false
            // Never split mid-ASCII/Latin word; break only at whitespace, punctuation, or CJK boundaries
            // (paired with horizontalSpacing: 0 on ClozeWrappingFlowLayout so adjacent tokens join seamlessly).
            if ch.isWhitespace || "，。；：、！？,.!?;:)）]」".contains(ch) || isCJK {
                chunks.append(buf)
                buf = ""
            }
        }
        if !buf.isEmpty { chunks.append(buf) }
        return chunks
    }

    func shortQuestionModeTitle(_ mode: FlashcardQuestionMode) -> String {
        switch mode {
        case .cloze: return "挖空填空"
        case .titleToContent: return "标题问答"
        case .excerptToComment: return "摘录批注"
        case .frontBack: return "正反闪卡"
        }
    }

    func stateBadgeColor(_ state: FlashcardState) -> Color {
        switch state {
        case .new: return palette.statusInfo.color
        case .learning: return palette.statusWarning.color
        case .review: return palette.statusSuccess.color
        case .relearning: return palette.statusDanger.color
        }
    }

    func dueRelativeLabel(_ dueAt: Date) -> String {
        let diff = dueAt.timeIntervalSinceNow
        if diff <= 0 { return "已到期" }
        return FSRSv5Scheduler.formatIntervalChinese(seconds: diff) + "后"
    }

    func syncCurrentCardSelection() {
        let queue = activeQueueCards
        if let cid = currentCardID, queue.contains(where: { $0.id == cid }) {
            return
        }
        selectReviewQueueCard(queue.first?.id)
    }

    private func selectReviewQueueCard(_ cardID: String?, animated: Bool = false) {
        let selectionIsUnchanged = currentCardID == cardID
        let applySelection = {
            currentCardID = cardID
            resetCardRevealState(preserveNarration: true)
        }
        if animated && !selectionIsUnchanged {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.cardChoreography, reduceMotion: reduceMotion)) {
                applySelection()
            }
        } else {
            applySelection()
        }
        loadSourceCropPreview()
        // A one-card queue has no ID change for SwiftUI to observe.
        if selectionIsUnchanged { resumeReviewNarrationAfterCardChange() }
    }

    func resetCardRevealState(preserveNarration: Bool = false) {
        if preserveNarration {
            reviewSpeechSession.interrupt()
        } else {
            reviewSpeechSession.stop()
        }
        cardQuestionModeOverride = nil
        revealedClozeTokenIDs.removeAll()
        isBackRevealed = false
        isImageMaskRevealed = false
        cardFlipSession = nil
        hoveredRating = nil
        cardPresentedAt = Date()
        if let firstGroup = activeParsedCloze?.orderedGroupIndices.min() {
            activeSingleClozeGroup = firstGroup
        } else {
            activeSingleClozeGroup = 1
        }
    }

    func toggleStarCard(_ cardID: String) {
        let nowStarred: Bool
        if starredCardIDs.contains(cardID) {
            starredCardIDs.remove(cardID)
            nowStarred = false
        } else {
            starredCardIDs.insert(cardID)
            nowStarred = true
        }
        if let data = try? JSONEncoder().encode(Array(starredCardIDs).sorted()),
           let json = String(data: data, encoding: .utf8) {
            store.database.setSetting(json, forKey: "review.starred.cardIDs")
        }
        store.showToast(nowStarred ? "已加入星标重点卡片" : "已取消星标重点")
    }

    func stepRevealNextClozeBlank() {
        guard let nextToken = unrevealedClozeTokens.min(by: { lhs, rhs in
            if lhs.groupIndex != rhs.groupIndex { return lhs.groupIndex < rhs.groupIndex }
            return lhs.id < rhs.id
        }) else {
            revealFullBackWithFlip()
            return
        }
        toggleClozeTokenReveal(
            tokenID: nextToken.id,
            groupIndex: nextToken.groupIndex,
            answer: nextToken.answer,
            currentlyRevealed: false,
            directSingleTap: true
        )
    }

    func toggleClozeTokenReveal(
        tokenID: Int,
        groupIndex: Int,
        answer: String,
        currentlyRevealed: Bool,
        directSingleTap: Bool = false
    ) {
        let siblingIDs: [Int] = {
            guard let parsed = activeParsedCloze else { return [tokenID] }
            let groupedIDs = parsed.tokens
                .filter { $0.groupIndex == groupIndex }
                .map(\.id)
            return groupedIDs.isEmpty ? [tokenID] : groupedIDs
        }()
        withAnimation(reviewAnimation(MarginTokens.Motion.snappySpring)) {
            if currentlyRevealed {
                siblingIDs.forEach { revealedClozeTokenIDs.remove($0) }
                isBackRevealed = false
            } else {
                siblingIDs.forEach { revealedClozeTokenIDs.insert($0) }
                if unrevealedClozeTokens.isEmpty {
                    isBackRevealed = true
                }
            }
        }
    }

    var progressiveClozeProgress: (revealedGroups: Int, totalGroups: Int)? {
        guard !isBackRevealed,
              effectiveQuestionMode == .cloze,
              clozeRevealMode == .hideAllRevealOne,
              let parsed = activeParsedCloze,
              parsed.orderedGroupIndices.count > 1 else {
            return nil
        }
        let unrevealedGroups = Set(unrevealedClozeTokens.map(\.groupIndex))
        guard unrevealedGroups.count > 1 else { return nil }
        let total = parsed.orderedGroupIndices.count
        let revealed = max(0, total - unrevealedGroups.count)
        return (revealedGroups: revealed, totalGroups: total)
    }

    func handlePrimaryRevealAction() {
        if progressiveClozeProgress != nil {
            reviewSpeechSession.stop()
            stepRevealNextClozeBlank()
        } else {
            revealFullBackWithFlip()
        }
    }

    func handlePrimarySpaceAction() {
        if isBackRevealed {
            toggleReviewCardFace()
        } else {
            handlePrimaryRevealAction()
        }
    }

    func toggleReviewCardFace() {
        guard let card = currentCard else { return }
        reviewSpeechSession.stop()
        if isBackRevealed {
            flipReviewCardFace(card: card, toBack: false)
        } else {
            flipReviewCardFace(card: card, toBack: true)
        }
    }

    func revealFullBackWithFlip() {
        guard let card = currentCard else { return }
        flipReviewCardFace(card: card, toBack: true)
    }

    var currentFlipFaceCacheKey: ReviewCardFlipFaceCacheKey? {
        guard !isSnapshotHost,
              !reduceMotion,
              !isEditPopoverPresented,
              activeTab == .dueStage || activeTab == .cramAllStage,
              let card = currentCard,
              lastCardStageSize.width >= 120,
              lastCardStageSize.height >= 120 else {
            return nil
        }
        return ReviewCardFlipFaceCacheKey(
            cardID: card.id,
            contentRevision: store.contentMutationRevision,
            themeRawValue: store.theme.rawValue,
            isDark: palette.isDark,
            sizeWidth: Int(lastCardStageSize.width.rounded()),
            sizeHeight: Int(lastCardStageSize.height.rounded()),
            isStarred: starredCardIDs.contains(card.id),
            resourceCardID: reviewCardResources.cardID,
            hasResourceImage: reviewCardResources.cardID == card.id && reviewCardResources.image != nil,
            questionMode: effectiveQuestionMode,
            clozeRevealMode: clozeRevealMode,
            activeSingleClozeGroup: activeSingleClozeGroup,
            sessionCommentCount: sessionReviewComments[card.id]?.count ?? 0
        )
    }

    @MainActor
    func scheduleFlipFacePrewarm() {
        flipFacePrewarmTask?.cancel()
        flipFacePrewarmTask = nil
        guard let key = currentFlipFaceCacheKey else {
            cachedFlipFaces = nil
            return
        }
        if cachedFlipFaces?.key == key {
            return
        }
        cachedFlipFaces = nil
        flipFacePrewarmTask = Task { @MainActor in
            // Let card appearance / handoff frame 0 settle before pre-warming 2× Retina flip faces.
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled,
                  currentFlipFaceCacheKey == key,
                  cardFlipSession == nil,
                  let card = currentCard,
                  card.id == key.cardID else {
                return
            }
            let size = lastCardStageSize
            let isDark = palette.isDark
            let scale = min(2.0, max(1.0, ownerWindowBox.window?.backingScaleFactor ?? 2.0))

            guard let frontImage = ReviewCard3DFlipSnapshotter.renderFace(
                flashcardFlipSnapshotFace(card: card, showingBack: false, size: size),
                size: size,
                isDark: isDark,
                scale: scale
            ) else {
                return
            }

            await Task.yield()
            guard !Task.isCancelled,
                  currentFlipFaceCacheKey == key,
                  cardFlipSession == nil else {
                return
            }

            guard let backImage = ReviewCard3DFlipSnapshotter.renderFace(
                flashcardFlipSnapshotFace(card: card, showingBack: true, size: size),
                size: size,
                isDark: isDark,
                scale: scale
            ) else {
                return
            }

            guard !Task.isCancelled, currentFlipFaceCacheKey == key else { return }
            cachedFlipFaces = ReviewCardFlipFaceCacheEntry(
                key: key,
                frontImage: frontImage,
                backImage: backImage
            )
            flipFacePrewarmTask = nil
        }
    }

    private func flipReviewCardFace(card: Flashcard, toBack: Bool) {
        flipFacePrewarmTask?.cancel()
        flipFacePrewarmTask = nil

        let shouldAnimate3D = !reduceMotion
            && !isSnapshotHost
            && lastCardStageSize.width >= 120
            && lastCardStageSize.height >= 120

        let flipImages: (front: CGImage, back: CGImage)? = {
            guard shouldAnimate3D,
                  let key = currentFlipFaceCacheKey,
                  let cached = cachedFlipFaces,
                  cached.key == key else {
                return nil
            }
            return (cached.frontImage, cached.backImage)
        }()

        if toBack {
            if let parsed = activeParsedCloze {
                revealedClozeTokenIDs = Set(parsed.tokens.map(\.id))
            }
            withAnimation(reviewAnimation(MarginTokens.Motion.quickFade)) {
                isBackRevealed = true
                isImageMaskRevealed = true
            }
        } else {
            withAnimation(reviewAnimation(MarginTokens.Motion.quickFade)) {
                revealedClozeTokenIDs.removeAll()
                isBackRevealed = false
                isImageMaskRevealed = false
                isAddingInlineReviewComment = false
                hoveredRating = nil
            }
        }

        if let flipImages {
            cardFlipSession = ReviewCard3DFlipSession(
                frontImage: flipImages.front,
                backImage: flipImages.back,
                toBack: toBack,
                cornerRadius: MarginTokens.Radius.control,
                isDark: palette.isDark
            )
        } else {
            cardFlipSession = nil
            if shouldAnimate3D {
                scheduleFlipFacePrewarm()
            }
        }
    }

    func buryCurrentCardForTomorrow(card: Flashcard) {
        var updated = card
        updated.dueAt = Date().addingTimeInterval(86_400.0)
        do {
            try store.database.upsertFlashcard(updated)
            discardReviewUndo(for: [card.id])
            cramCompletedIDs.insert(card.id)
            store.reloadAll()
            let nextQueue = activeQueueCards.filter { $0.id != card.id }
            selectReviewQueueCard(nextQueue.first?.id ?? activeQueueCards.first?.id, animated: true)
            store.showToast("已推迟该卡片至明日复习")
        } catch {
            store.showToast("推迟复习失败：\(error.localizedDescription)")
        }
    }

    func stepQueueCard(delta: Int) {
        let queue = activeQueueCards
        guard !queue.isEmpty else { return }
        let curIdx = queue.firstIndex(where: { $0.id == currentCard?.id }) ?? 0
        let nextIdx = ((curIdx + delta) % queue.count + queue.count) % queue.count
        selectReviewQueueCard(queue[nextIdx].id, animated: true)
    }

    func gradeCurrentCard(card: Flashcard, rating: ReviewRating) {
        guard currentCard?.id == card.id, isBackRevealed,
              activeTab == .dueStage || activeTab == .cramAllStage else { return }
        if activeTab == .cramAllStage {
            recordSessionGrade(cardID: card.id, rating: rating)
            if rating != .again {
                cramCompletedIDs.insert(card.id)
            }
            let nextQueue = activeQueueCards.filter { $0.id != card.id }
            selectReviewQueueCard(nextQueue.first?.id ?? activeQueueCards.first?.id, animated: true)
            return
        }

        let metrics = ReviewSessionMetricsSnapshot(
            reviewedCount: sessionReviewedCount,
            correctStreak: sessionCorrectStreak,
            wasIncorrect: sessionIncorrectCardIDs.contains(card.id),
            wasCompleted: cramCompletedIDs.contains(card.id)
        )
        let durationMs = max(250, min(120_000, Int(Date().timeIntervalSince(cardPresentedAt) * 1000.0)))
        do {
            let (_, undo) = try scheduler.applyReview(
                card: card,
                rating: rating,
                durationMs: durationMs,
                in: store.database
            )
            reviewSessionUndoMetrics[undo.id] = metrics
            undoStack.append(undo)
            recordSessionGrade(cardID: card.id, rating: rating)
            store.reloadAll()
            let nextQueue = activeQueueCards.filter { $0.id != card.id }
            selectReviewQueueCard(nextQueue.first?.id ?? activeQueueCards.first?.id, animated: true)
        } catch {
            store.showToast("保存复习记录失败：\(error.localizedDescription)")
        }
    }

    private func recordSessionGrade(cardID: String, rating: ReviewRating) {
        sessionReviewedCount += 1
        sessionCorrectStreak = rating == .again ? 0 : sessionCorrectStreak + 1
        if rating == .again || rating == .hard {
            sessionIncorrectCardIDs.insert(cardID)
        } else if rating == .easy {
            sessionIncorrectCardIDs.remove(cardID)
        }
    }

    func performUndoLastReview() {
        guard let last = undoStack.last else { return }
        do {
            try scheduler.undoReview(last, in: store.database)
            _ = undoStack.popLast()
            if let metrics = reviewSessionUndoMetrics.removeValue(forKey: last.id) {
                sessionReviewedCount = metrics.reviewedCount
                sessionCorrectStreak = metrics.correctStreak
                if metrics.wasIncorrect {
                    sessionIncorrectCardIDs.insert(last.previousCard.id)
                } else {
                    sessionIncorrectCardIDs.remove(last.previousCard.id)
                }
                if metrics.wasCompleted {
                    cramCompletedIDs.insert(last.previousCard.id)
                } else {
                    cramCompletedIDs.remove(last.previousCard.id)
                }
            } else {
                sessionReviewedCount = max(0, sessionReviewedCount - 1)
                cramCompletedIDs.remove(last.previousCard.id)
            }
            store.reloadAll()
            selectReviewQueueCard(last.previousCard.id, animated: true)
            store.showToast("已撤销上一次评分")
        } catch {
            store.showToast("撤销失败：\(error.localizedDescription)")
        }
    }

    func jumpToOriginPDF(for card: Flashcard) {
        if isIndependentReviewWorkspace {
            openReviewSourceDocument(for: card)
            return
        }
        if store.activeStudySet?.id != card.studySetID,
           let ss = store.database.getStudySet(id: card.studySetID),
           !ss.isTrashed {
            store.openStudySet(ss)
        }
        if let nid = card.sourceNodeID, store.nodes.contains(where: { $0.id == nid }) {
            store.jumpToPDFSource(ofNodeID: nid)
            return
        }
        if let eid = card.sourceExcerptID, let ex = store.database.getExcerpt(id: eid) {
            if store.activeStudySet?.viewMode == .reviewMode || store.activeStudySet?.viewMode == .mindMapOnly {
                store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
            }
            store.jumpToPDFSource(ofExcerpt: ex)
            return
        }
        if let docID = card.documentID {
            let targetDoc = store.database.getDocument(id: docID)
            if store.activeStudySet == nil, let doc = targetDoc {
                store.openDocument(doc)
            } else {
                store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                store.selectMountedDocument(docID)
            }
            let page = Self.normalizedPageIndex(card.pageIndex, pageCount: targetDoc?.pageCount)
            store.updateDocumentProgress(documentID: docID, pageIndex: page)
            store.latestPulseJump = PulseJumpRequest(
                studySetID: card.studySetID,
                documentID: docID,
                pageIndex: page,
                highlightRect: card.highlightRect,
                excerptID: card.sourceExcerptID,
                nodeID: card.sourceNodeID
            )
        }
    }

    func jumpToOriginMindMapNode(for card: Flashcard) {
        guard let nid = card.sourceNodeID else { return }
        if store.activeRoute != .studySet(studySetID: card.studySetID),
           let ss = store.database.getStudySet(id: card.studySetID),
           !ss.isTrashed {
            store.openStudySet(ss)
        }
        store.jumpToMindMapNode(nid)
    }

    private func openReviewSourceDocument(for card: Flashcard) {
        let excerpt = card.sourceExcerptID.flatMap { store.database.getExcerpt(id: $0) }
        let node = card.sourceNodeID.flatMap { store.database.getNode(id: $0) }
        guard let documentID = card.documentID ?? excerpt?.documentID ?? node?.documentID,
              let document = store.documents.first(where: { $0.id == documentID && !$0.isTrashed })
                ?? store.database.getDocument(id: documentID),
              !document.isTrashed else {
            store.showToast("原始文档已删除或不可用")
            return
        }
        store.openDocument(document)
        let page = Self.normalizedPageIndex(card.pageIndex ?? excerpt?.pageIndex ?? node?.pageIndex,
                                            pageCount: document.pageCount)
        store.updateDocumentProgress(documentID: document.id, pageIndex: page)
        store.latestPulseJump = PulseJumpRequest(
            studySetID: nil,
            documentID: document.id,
            pageIndex: page,
            highlightRect: card.highlightRect ?? excerpt?.rects.first ?? node?.highlightRect,
            excerptID: card.sourceExcerptID,
            nodeID: card.sourceNodeID,
            mediaRange: excerpt?.mediaRange
        )
    }

    func openCardEditor(for card: Flashcard) {
        editDeckName = card.deckName
        editMode = card.questionMode
        editTitle = card.frontTitle
        editPrompt = card.frontPrompt
        editBack = card.backContent
        editCloze = card.clozeMarkup
        editColorIndex = card.colorIndex
        editTagsText = card.tags.joined(separator: " ")
        isEditPopoverPresented = true
    }

    func speakCardAloud(_ card: Flashcard) {
        if reviewSpeechSession.isNarrationEnabled {
            reviewSpeechSession.stop()
            return
        }
        narrateReviewCard(card)
    }

    /// The current-card observer calls this after its final reveal-state reset.
    func resumeReviewNarrationAfterCardChange() {
        guard reviewSpeechSession.isNarrationEnabled else { return }
        guard activeTab == .dueStage || activeTab == .cramAllStage,
              let card = currentCard else {
            reviewSpeechSession.stop()
            return
        }
        guard currentCardID == card.id else { return }
        narrateReviewCard(card)
    }

    private func narrateReviewCard(_ card: Flashcard) {
        guard currentCard?.id == card.id else { return }
        reviewSpeechSession.configurePreferences(database: store.database)
        let text = reviewNarrationText(for: card)
        guard !text.front.isEmpty || !text.back.isEmpty else {
            if !reviewSpeechSession.isNarrationEnabled {
                store.showToast("当前卡片没有可朗读的文字")
            }
            reviewSpeechSession.interrupt()
            return
        }
        if isBackRevealed {
            reviewSpeechSession.speak(text.back)
            return
        }

        let route = store.activeRoute
        reviewSpeechSession.speak(text.front) {
            guard reviewSpeechSession.isNarrationEnabled,
                  store.activeRoute == route,
                  currentCard?.id == card.id else { return }
            if !isBackRevealed { revealFullBackWithFlip() }
            reviewSpeechSession.speak(text.back)
        }
    }

    private func reviewNarrationText(for card: Flashcard) -> (front: String, back: String) {
        let excerpt = card.sourceExcerptID.flatMap { excerptID in
            reviewExcerpts(for: card).first { $0.id == excerptID }
                ?? store.database.getExcerpt(id: excerptID)
        }
        let sourceText: String = {
            guard let excerpt else { return "" }
            let ocr = (excerpt.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return ocr.isEmpty ? excerpt.text : ocr
        }()
        let hasSourceImage = card.imagePath != nil || excerpt?.imagePath != nil
            || excerpt?.kind == .rectImage || excerpt?.kind == .lassoImage
        let imageIsVisible = isBackRevealed || isImageMaskRevealed
            || effectiveQuestionMode == .excerptToComment
        let imageText = hasSourceImage
            ? ProgressiveClozeEngine.parse(sourceText).plainText : ""
        let parsedCloze = activeParsedCloze
        let prompt: String
        if effectiveQuestionMode == .cloze, let parsedCloze {
            // Narrate exactly the visible cloze groups; a hidden answer or masked
            // image must not be revealed by the speech channel.
            let segments = ProgressiveClozeEngine.buildSegments(
                from: parsedCloze, mode: clozeRevealMode,
                activeTargetGroup: activeSingleClozeGroup,
                revealedTokenIDs: revealedClozeTokenIDs, revealAll: isBackRevealed
            )
            let clozeText = segments.map { segment -> String in
                switch segment {
                case .text(_, let value): return value
                case .blank(_, _, _, let answer, let hint, let isRevealed, _):
                    if isRevealed { return answer }
                    return hint?.isEmpty == false ? "（\(hint ?? "")）" : "（空白）"
                }
            }.joined()
            let title = card.frontTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            prompt = !title.isEmpty && !parsedCloze.plainText.hasPrefix(title.prefix(10))
                ? reviewSpeechParagraphs([title, clozeText]) : clozeText
        } else {
            switch effectiveQuestionMode {
            case .titleToContent:
                prompt = card.frontTitle.isEmpty ? card.frontPrompt : card.frontTitle
            case .excerptToComment, .frontBack, .cloze:
                prompt = card.frontPrompt.isEmpty ? card.frontTitle : card.frontPrompt
            }
        }
        let front = reviewSpeechParagraphs([prompt, imageIsVisible ? imageText : ""])
        let backContent = ProgressiveClozeEngine.parse(card.backContent).plainText
        var backParts = [parsedCloze?.plainText ?? "", backContent]
        if effectiveQuestionMode != .excerptToComment || reviewSpeechParagraphs(backParts).isEmpty {
            backParts.append(imageText)
        }
        if reviewSpeechParagraphs(backParts).isEmpty {
            backParts.append(ProgressiveClozeEngine.parse(sourceText).plainText)
        }
        return (front, reviewSpeechParagraphs(backParts))
    }

    private func reviewSpeechParagraphs(_ parts: [String]) -> String {
        var seen: Set<String> = []
        return parts.flatMap { $0.components(separatedBy: .newlines) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: "\n")
    }

    func completionStatBadge(label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(palette.primaryText.color)
            Text(label)
                .font(MarginTokens.Typography.microNumeric)
                .foregroundStyle(palette.mutedText.color)
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, MarginTokens.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .fill(palette.cardBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
    }

    static func normalizedPageIndex(_ raw: Int?, pageCount: Int?) -> Int {
        guard let p = raw, p >= 0 else { return 0 }
        let decoded = (p + 1) >= 0x10000 ? max(0, ((p + 1) & 0xFF) - 1) : p
        if let maxP = pageCount, maxP > 0 {
            return min(maxP - 1, max(0, decoded))
        }
        return max(0, decoded)
    }

}
