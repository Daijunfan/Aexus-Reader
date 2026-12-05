import Foundation
import PDFKit
import MarginCore
import MarginUI
import ReaderEngine
import MindMapEngine
import ReviewEngine

// MARK: - CLI Commands: `review`, `search`, `export`, `ui`, `bench`

public enum MarginCLICommandsReviewExportUI {
    public static func runReview(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String? = nil,
        fmt: MarginCLIFormatter
    ) throws {
        let resolvedSock = socketPath
            ?? cmd.globals.sockPath.map(MarginCLIPaths.expand)
            ?? MarginCLIPaths.defaultSocketPath(env: cmd.env)
        let sub = cmd.positional(1)?.lowercased() ?? "due"
        switch sub {
        case "decks", "deck-list", "list-decks":
            let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let includeEmpty = cmd.hasFlag("include-empty")
            let now = Date()
            let scheduler = FSRSv5Scheduler.load(from: db)
            let allStudySets = db.listStudySets(includeTrashed: false)
            let studySetTitleMap = Dictionary(allStudySets.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            let cards = db.listFlashcards(studySetID: ssID)
            let logs = db.listReviewLogs(studySetID: ssID)
            let logsByCardID = Dictionary(grouping: logs, by: \.cardID)

            struct ReviewDeckSummaryItem: Codable {
                let studySetID: String
                let studySetTitle: String
                let deckName: String
                let totalCards: Int
                let dueNow: Int
                let newCount: Int
                let learningCount: Int
                let reviewCount: Int
                let relearningCount: Int
                let averageStability: Double
                let averageRetrievability: Double
                let retentionRate: Double
            }

            struct DeckKey: Hashable {
                let studySetID: String
                let deckName: String
            }

            let grouped = Dictionary(grouping: cards) { DeckKey(studySetID: $0.studySetID, deckName: $0.deckName) }
            var items: [ReviewDeckSummaryItem] = []

            for (key, deckCards) in grouped {
                var dueNow = 0
                var newC = 0
                var learnC = 0
                var revC = 0
                var relearnC = 0
                var stabSum = 0.0
                var stabCount = 0
                var retSum = 0.0

                var passLogs = 0
                var totalDeckLogs = 0
                for c in deckCards {
                    if c.dueAt <= now || c.state == .new { dueNow += 1 }
                    switch c.state {
                    case .new: newC += 1
                    case .learning: learnC += 1
                    case .review: revC += 1
                    case .relearning: relearnC += 1
                    }
                    if c.stability > 0 {
                        stabSum += c.stability
                        stabCount += 1
                    }
                    retSum += (c.state == .new ? 1.0 : scheduler.retrievability(of: c, at: now))
                    if let cLogs = logsByCardID[c.id] {
                        totalDeckLogs += cLogs.count
                        passLogs += cLogs.filter { $0.rating != .again }.count
                    }
                }
                let avgStab = stabCount > 0 ? (stabSum / Double(stabCount)) : 0.0
                let avgRet = deckCards.isEmpty ? 1.0 : (retSum / Double(deckCards.count))
                let retention = totalDeckLogs > 0 ? (Double(passLogs) / Double(totalDeckLogs)) : 1.0
                items.append(
                    ReviewDeckSummaryItem(
                        studySetID: key.studySetID,
                        studySetTitle: studySetTitleMap[key.studySetID] ?? key.studySetID,
                        deckName: key.deckName,
                        totalCards: deckCards.count,
                        dueNow: dueNow,
                        newCount: newC,
                        learningCount: learnC,
                        reviewCount: revC,
                        relearningCount: relearnC,
                        averageStability: avgStab,
                        averageRetrievability: avgRet,
                        retentionRate: retention
                    )
                )
            }

            if includeEmpty {
                let targetSets = ssID.map { id in allStudySets.filter { $0.id == id } } ?? allStudySets
                let coveredSetIDs = Set(items.map(\.studySetID))
                for ss in targetSets where !coveredSetIDs.contains(ss.id) {
                    items.append(
                        ReviewDeckSummaryItem(
                            studySetID: ss.id,
                            studySetTitle: ss.title,
                            deckName: ss.title,
                            totalCards: 0,
                            dueNow: 0,
                            newCount: 0,
                            learningCount: 0,
                            reviewCount: 0,
                            relearningCount: 0,
                            averageStability: 0.0,
                            averageRetrievability: 1.0,
                            retentionRate: 1.0
                        )
                    )
                }
            }

            items.sort {
                if $0.dueNow != $1.dueNow { return $0.dueNow > $1.dueNow }
                if $0.totalCards != $1.totalCards { return $0.totalCards > $1.totalCards }
                return $0.deckName < $1.deckName
            }

            let rows = items.map { item in
                [
                    item.deckName,
                    item.studySetTitle,
                    "\(item.totalCards)",
                    "\(item.dueNow)",
                    "N:\(item.newCount) L:\(item.learningCount + item.relearningCount) R:\(item.reviewCount)",
                    String(format: "%.1f%%", item.retentionRate * 100.0)
                ]
            }
            try fmt.emitList(
                items,
                quietIds: items.map(\.deckName),
                headers: ["DECK", "STUDYSET", "TOTAL", "DUE NOW", "BREAKDOWN", "RETENTION"],
                rows: rows,
                emptyMessage: "No flashcard decks found. Run 'aexus-margin review generate-from-study --studyset <id>' first.",
                footer: "Decks: \(items.count) (\(items.map(\.dueNow).reduce(0, +)) due across \(items.map(\.totalCards).reduce(0, +)) total card(s))."
            )

        case "refresh", "refresh-existing", "refresh-questions":
            try MarginCLIReviewRefreshCommand.run(cmd: cmd, database: db, formatter: fmt)

        case "generate-from-study", "generate", "gen", "sync":
            let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
            let deckName = cmd.flag("deck")
            let rawBranch = cmd.flag("branch", "root")
            let resolvedBranchID: String? = try {
                guard let rawBranch, !rawBranch.isEmpty else { return nil }
                guard let node = MarginCLICommandsMindMapAndOutline.resolveNode(idOrPrefix: rawBranch, studySetID: ssID, in: db) else {
                    throw MarginCLIError.notFound("Branch node '\(rawBranch)' not found in StudySet '\(ssID)'.")
                }
                return node.id
            }()
            let preferredMode: FlashcardQuestionMode = try {
                guard let rawMode = cmd.flag("mode") else { return .titleToContent }
                guard let parsed = parseQuestionMode(rawMode) else {
                    throw MarginCLIError.invalidInput("Invalid question mode '\(rawMode)'. Expected: cloze | titleToContent | excerptToComment | frontBack.")
                }
                return parsed
            }()
            let colorFilter: Set<Int> = {
                if let c = cmd.intFlag("color", "c") {
                    return [max(0, min(15, c))]
                }
                return []
            }()
            let tagFilter = Set(cmd.csvFlags("tag", "tags"))
            let onlyCloze = cmd.hasFlag("from-cloze") || (preferredMode == .cloze && cmd.flag("mode") != nil)

            let genOptions = DeckGenerationOptions(
                studySetID: ssID,
                deckName: deckName,
                rootBranchNodeID: resolvedBranchID,
                includeNodes: true,
                includeUnlinkedExcerpts: resolvedBranchID == nil,
                preferredModeForPlainCards: preferredMode,
                splitMultiClozeIntoSeparateCards: cmd.hasFlag("split-cloze"),
                filterColorIndices: colorFilter,
                filterTags: tagFilter,
                onlyEmphasisOrCloze: onlyCloze
            )
            let summary = try FlashcardDeckGenerator.generateDeck(options: genOptions, in: db)
            notifyLiveWorkspace(db: db, socketPath: resolvedSock)
            let generated = summary.generatedCards
            let totalCards = db.listFlashcards(studySetID: ssID).count
            let rows = generated.map { c in
                [c.id, c.questionMode.rawValue, c.frontTitle, c.deckName]
            }
            try fmt.emitList(
                generated,
                quietIds: generated.map(\.id),
                headers: ["CARD ID", "MODE", "FRONT TITLE", "DECK"],
                rows: rows,
                emptyMessage: "No flashcards generated (StudySet total: \(totalCards) card(s)).",
                footer: "Deck '\(summary.deckName)': \(summary.createdCount) created, \(summary.updatedCount) updated (StudySet total: \(totalCards))."
            )

        case "due", "queue", "list":
            let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let allFlag = cmd.hasFlag("all")
            let deckFilter = cmd.flag("deck")
            let stateFilter = cmd.flag("state")
            let colorFilter = cmd.intFlag("color", "c")
            let tagFilter = Set(cmd.csvFlags("tag", "tags"))
            let limit = cmd.intFlag("limit", "n")
            var working: [Flashcard]
            if allFlag {
                working = db.listFlashcards(studySetID: ssID, dueOnlyAt: nil)
                if let deckFilter, !deckFilter.isEmpty {
                    working = working.filter { $0.deckName == deckFilter }
                }
            } else {
                working = FSRSv5Scheduler.dueQueue(
                    studySetID: ssID,
                    deckName: deckFilter,
                    limit: nil,
                    in: db
                )
            }
            if let stateFilter, !stateFilter.isEmpty {
                guard let targetState = parseFlashcardState(stateFilter) else {
                    throw MarginCLIError.invalidInput("Invalid --state '\(stateFilter)'. Expected: new | learning | review | relearning.")
                }
                working = working.filter { $0.state == targetState }
            }
            if let colorFilter {
                working = working.filter { $0.colorIndex == max(0, min(15, colorFilter)) }
            }
            if !tagFilter.isEmpty {
                working = working.filter { !tagFilter.isDisjoint(with: $0.tags) }
            }
            if let limit, limit > 0, working.count > limit {
                working = Array(working.prefix(limit))
            }
            let cards = working

            let scheduler = FSRSv5Scheduler.load(from: db)
            let rows = cards.map { c in
                let goodLabel = scheduler.schedule(card: c, rating: .good).compactEnglishInterval
                return [
                    c.id,
                    c.state.displayTitle,
                    c.questionMode.rawValue,
                    c.frontTitle,
                    String(format: "S=%.1f D=%.1f", c.stability, c.difficulty),
                    goodLabel
                ]
            }
            try fmt.emitList(
                cards,
                quietIds: cards.map(\.id),
                headers: ["CARD ID", "STATE", "MODE", "FRONT", "FSRS", "GOOD IVL"],
                rows: rows,
                emptyMessage: "No flashcards currently due for review.",
                footer: "Due queue: \(cards.count) card(s)."
            )

        case "next", "peek", "current":
            let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let deckFilter = cmd.flag("deck")
            let includeAll = cmd.hasFlag("all") || cmd.hasFlag("include-all")
            let strictDue = cmd.hasFlag("strict") || cmd.hasFlag("require-due")
            let now = Date()

            let persistedScheduler = FSRSv5Scheduler.load(from: db)
            let activeAlgo: ReviewAlgorithm = try {
                guard let rawAlgo = cmd.flag("algorithm", "algo", "scheduler") else {
                    return persistedScheduler.algorithm
                }
                switch rawAlgo.lowercased() {
                case "sm2", "sm-2": return .sm2
                case "fsrs", "fsrsv5", "fsrs-v5": return .fsrs
                default:
                    throw MarginCLIError.invalidInput("Invalid algorithm '\(rawAlgo)'. Expected: fsrs | sm2.")
                }
            }()

            let dueCards = FSRSv5Scheduler.dueQueue(studySetID: ssID, deckName: deckFilter, limit: nil, at: now, in: db)
            var nextCard: Flashcard? = dueCards.first
            if nextCard == nil && includeAll {
                var allCards = db.listFlashcards(studySetID: ssID, dueOnlyAt: nil)
                if let deckFilter, !deckFilter.isEmpty {
                    allCards = allCards.filter { $0.deckName == deckFilter }
                }
                nextCard = allCards.first
            }

            if nextCard == nil && strictDue {
                throw MarginCLIError.notFound("No flashcards currently due for review.")
            }

            struct GradeIntervalSummary: Codable {
                let rating: Int
                let label: String
                let scheduledDays: Double
                let intervalSeconds: Double
                let formattedInterval: String
                let compactInterval: String
            }

            struct FourGradeIntervalsPayload: Codable {
                let again: GradeIntervalSummary
                let hard: GradeIntervalSummary
                let good: GradeIntervalSummary
                let easy: GradeIntervalSummary
            }

            struct ReviewNextCardPayload: Codable {
                let hasDueCard: Bool
                let remainingDueCount: Int
                let algorithm: String
                let id: String?
                let studySetID: String?
                let studySetTitle: String?
                let deckName: String?
                let state: FlashcardState?
                let questionMode: FlashcardQuestionMode?
                let frontTitle: String?
                let frontPrompt: String?
                let backContent: String?
                let clozeMarkup: String?
                let maskedClozePreview: String?
                let sourceNodeID: String?
                let sourceExcerptID: String?
                let documentID: String?
                let documentTitle: String?
                let pageIndex: Int?
                let highlightRect: CodableRect?
                let colorIndex: Int?
                let tags: [String]
                let stability: Double?
                let difficulty: Double?
                let retrievability: Double?
                let intervals: FourGradeIntervalsPayload?
                let card: Flashcard?
            }

            guard let card = nextCard else {
                let emptyPayload = ReviewNextCardPayload(
                    hasDueCard: false,
                    remainingDueCount: 0,
                    algorithm: activeAlgo.rawValue,
                    id: nil,
                    studySetID: ssID,
                    studySetTitle: ssID.flatMap { db.getStudySet(id: $0)?.title },
                    deckName: deckFilter,
                    state: nil,
                    questionMode: nil,
                    frontTitle: nil,
                    frontPrompt: nil,
                    backContent: nil,
                    clozeMarkup: nil,
                    maskedClozePreview: nil,
                    sourceNodeID: nil,
                    sourceExcerptID: nil,
                    documentID: nil,
                    documentTitle: nil,
                    pageIndex: nil,
                    highlightRect: nil,
                    colorIndex: nil,
                    tags: [],
                    stability: nil,
                    difficulty: nil,
                    retrievability: nil,
                    intervals: nil,
                    card: nil
                )
                try fmt.emitObject(
                    emptyPayload,
                    quietId: "",
                    title: "Next Review Flashcard",
                    fields: [
                        ("Queue Status", "All caught up (0 due now)"),
                        ("Algorithm", activeAlgo.rawValue.uppercased())
                    ]
                )
                return
            }

            let previews = persistedScheduler.previewAllRatings(for: card, algorithm: activeAlgo, now: now)
            func makeSummary(_ p: ReviewSchedulePreview, fallbackLabel: String) -> GradeIntervalSummary {
                GradeIntervalSummary(
                    rating: p.rating.rawValue,
                    label: fallbackLabel,
                    scheduledDays: p.scheduledDays,
                    intervalSeconds: p.intervalSeconds,
                    formattedInterval: p.formattedInterval,
                    compactInterval: p.compactEnglishInterval
                )
            }
            let intervals = FourGradeIntervalsPayload(
                again: makeSummary(previews[0], fallbackLabel: MarginMN4Strings.Review.rateAgain),
                hard: makeSummary(previews[1], fallbackLabel: MarginMN4Strings.Review.rateHard),
                good: makeSummary(previews[2], fallbackLabel: MarginMN4Strings.Review.rateGood),
                easy: makeSummary(previews[3], fallbackLabel: MarginMN4Strings.Review.rateEasy)
            )
            let ssTitle = db.getStudySet(id: card.studySetID)?.title
            let docTitle = card.documentID.flatMap { db.getDocument(id: $0)?.title }
            let maskedCloze = card.clozeMarkup.isEmpty ? nil : ProgressiveClozeEngine.maskedPlainPreview(card.clozeMarkup)
            let currentR = card.state == .new ? 1.0 : persistedScheduler.retrievability(of: card, at: now)

            let payload = ReviewNextCardPayload(
                hasDueCard: !dueCards.isEmpty,
                remainingDueCount: dueCards.count,
                algorithm: activeAlgo.rawValue,
                id: card.id,
                studySetID: card.studySetID,
                studySetTitle: ssTitle,
                deckName: card.deckName,
                state: card.state,
                questionMode: card.questionMode,
                frontTitle: card.frontTitle,
                frontPrompt: card.frontPrompt,
                backContent: card.backContent,
                clozeMarkup: card.clozeMarkup,
                maskedClozePreview: maskedCloze,
                sourceNodeID: card.sourceNodeID,
                sourceExcerptID: card.sourceExcerptID,
                documentID: card.documentID,
                documentTitle: docTitle,
                pageIndex: card.pageIndex,
                highlightRect: card.highlightRect,
                colorIndex: card.colorIndex,
                tags: card.tags,
                stability: card.stability,
                difficulty: card.difficulty,
                retrievability: currentR,
                intervals: intervals,
                card: card
            )
            try fmt.emitObject(
                payload,
                quietId: card.id,
                title: "Next Review Flashcard (\(dueCards.count) due)",
                fields: [
                    ("Card ID", card.id),
                    ("Deck", "\(card.deckName) (\(ssTitle ?? card.studySetID))"),
                    ("State / Mode", "\(card.state.displayTitle) · \(card.questionMode.rawValue)"),
                    ("Front", maskedCloze ?? card.frontPrompt),
                    ("Source", docTitle.map { "\($0)\(card.pageIndex.map { " P.\($0 + 1)" } ?? "")" } ?? "—"),
                    (
                        "4-Grade Intervals",
                        "1:\(intervals.again.compactInterval) | 2:\(intervals.hard.compactInterval) | 3:\(intervals.good.compactInterval) | 4:\(intervals.easy.compactInterval)"
                    )
                ]
            )

        case "rate", "answer", "grade":
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let useNextQueue = cmd.hasFlag("next") || cmd.positional(2)?.lowercased() == "next"
            let card: Flashcard = try {
                if useNextQueue {
                    let due = FSRSv5Scheduler.dueQueue(studySetID: explicitSS, deckName: cmd.flag("deck"), limit: 1, in: db)
                    guard let head = due.first else {
                        throw MarginCLIError.notFound("No flashcards currently due for review.")
                    }
                    return head
                }
                let id = try cmd.requireID(at: 2, flags: ["card", "id"], label: "card-id")
                guard let resolved = resolveFlashcard(idOrPrefix: id, studySetID: explicitSS, in: db) else {
                    throw MarginCLIError.notFound("Flashcard '\(id)' not found.")
                }
                return resolved
            }()
            let ratingRaw = (cmd.flag("rating", "grade", "r") ?? cmd.positional(3) ?? "good").lowercased()
            let rating: ReviewRating = try {
                switch ratingRaw {
                case "1", "again", "fail", "重复", "重来": return .again
                case "2", "hard", "困难", "难": return .hard
                case "3", "good", "良好", "一般", "中": return .good
                case "4", "easy", "简单", "容易", "易": return .easy
                default:
                    throw MarginCLIError.invalidInput("Invalid rating '\(ratingRaw)'. Use again(1) | hard(2) | good(3) | easy(4).")
                }
            }()
            let persistedScheduler = FSRSv5Scheduler.load(from: db)
            let algo: ReviewAlgorithm = try {
                guard let rawAlgo = cmd.flag("algorithm", "algo", "scheduler") else {
                    return persistedScheduler.algorithm
                }
                switch rawAlgo.lowercased() {
                case "sm2", "sm-2": return .sm2
                case "fsrs", "fsrsv5", "fsrs-v5": return .fsrs
                default:
                    throw MarginCLIError.invalidInput("Invalid algorithm '\(rawAlgo)'. Expected: fsrs | sm2.")
                }
            }()
            let durationMs = cmd.intFlag("duration-ms") ?? 1500
            let retention = cmd.doubleFlag("retention") ?? persistedScheduler.fsrsParameters.desiredRetention

            var (updated, log) = ReviewEngineServices.scheduleReview(
                card: card,
                rating: rating,
                algorithm: algo,
                desiredRetention: retention
            )
            log.durationMs = durationMs
            try db.inTransaction {
                try db.upsertFlashcard(updated)
                try db.insertReviewLog(log)
            }
            notifyLiveWorkspace(db: db, socketPath: resolvedSock)

            struct RateOutput: Codable {
                let card: Flashcard
                let log: ReviewLog
            }
            try fmt.emitObject(
                RateOutput(card: updated, log: log),
                quietId: updated.id,
                title: "Rated Flashcard (\(rating.displayTitle) · \(algo.rawValue.uppercased()))",
                fields: [
                    ("Card ID", updated.id),
                    ("Front", updated.frontTitle),
                    ("State", "\(log.stateBefore.displayTitle) → \(updated.state.displayTitle)"),
                    ("Stability", String(format: "%.2f → %.2f days", log.stabilityBefore, updated.stability)),
                    ("Difficulty", String(format: "%.2f → %.2f", log.difficultyBefore, updated.difficulty)),
                    ("Next Due", ISO8601DateFormatter().string(from: updated.dueAt) + String(format: " (in %.2f days)", updated.scheduledDays))
                ]
            )

        case "get", "info", "show":
            let id = try cmd.requireID(at: 2, flags: ["card", "id"], label: "card-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard let card = resolveFlashcard(idOrPrefix: id, studySetID: explicitSS, in: db) else {
                throw MarginCLIError.notFound("Flashcard '\(id)' not found.")
            }
            let scheduler = FSRSv5Scheduler.load(from: db)
            let previews = scheduler.previewAllRatings(for: card)
            let cardLogs = db.listReviewLogs(studySetID: card.studySetID).filter { $0.cardID == card.id }

            struct FlashcardDetailPayload: Codable {
                let card: Flashcard
                let retrievability: Double
                let againInterval: String
                let hardInterval: String
                let goodInterval: String
                let easyInterval: String
                let reviewLogs: [ReviewLog]
            }
            let r = card.state == .new ? 1.0 : scheduler.retrievability(of: card)
            let detail = FlashcardDetailPayload(
                card: card,
                retrievability: r,
                againInterval: previews[0].compactEnglishInterval,
                hardInterval: previews[1].compactEnglishInterval,
                goodInterval: previews[2].compactEnglishInterval,
                easyInterval: previews[3].compactEnglishInterval,
                reviewLogs: cardLogs
            )
            try fmt.emitObject(
                detail,
                quietId: card.id,
                title: "Flashcard Inspector",
                fields: [
                    ("Card ID", card.id),
                    ("Deck", card.deckName),
                    ("Mode / State", "\(card.questionMode.rawValue) · \(card.state.displayTitle)"),
                    ("Front", card.frontPrompt),
                    ("Back", card.backContent),
                    ("Intervals", "1:\(detail.againInterval) | 2:\(detail.hardInterval) | 3:\(detail.goodInterval) | 4:\(detail.easyInterval)"),
                    ("Reviews Logged", "\(cardLogs.count)")
                ]
            )

        case "logs", "history":
            let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let cardFilter = cmd.flag("card", "id")
            let limit = max(1, min(1000, cmd.intFlag("limit", "n") ?? 50))
            var logs = db.listReviewLogs(studySetID: ssID)
            if let cardFilter, !cardFilter.isEmpty {
                if let resolved = resolveFlashcard(idOrPrefix: cardFilter, studySetID: ssID, in: db) {
                    logs = logs.filter { $0.cardID == resolved.id }
                } else {
                    logs = logs.filter { $0.cardID.hasPrefix(cardFilter) }
                }
            }
            logs.sort { $0.reviewedAt > $1.reviewedAt }
            if logs.count > limit {
                logs = Array(logs.prefix(limit))
            }
            let iso = ISO8601DateFormatter()
            let rows = logs.map { l in
                [
                    l.id,
                    l.cardID,
                    l.rating.displayTitle,
                    String(format: "%@ (S:%.1f→%.1f)", l.stateBefore.displayTitle, l.stabilityBefore, l.stabilityAfter),
                    String(format: "%.1fd", l.scheduledDays),
                    iso.string(from: l.reviewedAt)
                ]
            }
            try fmt.emitList(
                logs,
                quietIds: logs.map(\.id),
                headers: ["LOG ID", "CARD ID", "RATING", "TRANSITION", "IVL", "REVIEWED AT"],
                rows: rows,
                emptyMessage: "No review logs recorded yet.",
                footer: "Showing \(logs.count) review log(s)."
            )

        case "reset-deck", "reset":
            let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let deckFilter = cmd.flag("deck")
            let cardFlag = cmd.flag("card", "id") ?? cmd.positional(2)
            let now = Date()
            var targets: [Flashcard] = []
            if let cardFlag, !cardFlag.isEmpty {
                guard let resolved = resolveFlashcard(idOrPrefix: cardFlag, studySetID: ssID, in: db) else {
                    throw MarginCLIError.notFound("Flashcard '\(cardFlag)' not found.")
                }
                targets = [resolved]
            } else {
                guard let requiredSS = ssID else {
                    throw MarginCLIError.usage("Usage: aexus-margin review reset-deck --studyset <id> [--deck <name>] | --card <card-id>")
                }
                targets = db.listFlashcards(studySetID: requiredSS)
                if let deckFilter, !deckFilter.isEmpty {
                    targets = targets.filter { $0.deckName == deckFilter }
                }
            }
            try db.inTransaction {
                for var c in targets {
                    c.state = .new
                    c.stability = 0
                    c.difficulty = 5.0
                    c.elapsedDays = 0
                    c.scheduledDays = 0
                    c.sm2EaseFactor = 2.5
                    c.sm2Interval = 0
                    c.reps = 0
                    c.lapses = 0
                    c.dueAt = now
                    c.lastReviewedAt = nil
                    try db.upsertFlashcard(c)
                }
            }
            notifyLiveWorkspace(db: db, socketPath: resolvedSock)
            struct ResetDeckResult: Codable {
                let resetCount: Int
                let studySetID: String?
                let deckName: String?
            }
            let res = ResetDeckResult(resetCount: targets.count, studySetID: ssID, deckName: deckFilter)
            try fmt.emitObject(
                res,
                quietId: "\(targets.count)",
                title: "Reset Flashcard Scheduling State",
                fields: [
                    ("Cards Reset", "\(targets.count)"),
                    ("StudySet", ssID ?? "—"),
                    ("Deck", deckFilter ?? "all")
                ]
            )

        case "delete", "rm":
            let id = try cmd.requireID(at: 2, flags: ["card", "id"], label: "card-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard let card = resolveFlashcard(idOrPrefix: id, studySetID: explicitSS, in: db) else {
                throw MarginCLIError.notFound("Flashcard '\(id)' not found.")
            }
            try db.deleteFlashcard(id: card.id)
            notifyLiveWorkspace(db: db, socketPath: resolvedSock)
            struct DeleteFlashcardResult: Codable {
                let deleted: Bool
                let cardID: String
                let frontTitle: String
            }
            let res = DeleteFlashcardResult(deleted: true, cardID: card.id, frontTitle: card.frontTitle)
            try fmt.emitObject(
                res,
                quietId: card.id,
                title: "Deleted Flashcard",
                fields: [("Card ID", card.id), ("Front", card.frontTitle)]
            )

        case "cloze-list", "clozes":
            let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let rawDoc = cmd.flag("doc", "document", "d")
            let docID: String? = try rawDoc.map { tok in
                guard let d = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: tok, in: db) else {
                    throw MarginCLIError.notFound("Document '\(tok)' not found.")
                }
                return d.id
            }
            var excerpts: [Excerpt] = []
            if let ssID {
                excerpts = db.listExcerpts(studySetID: ssID, documentID: docID)
            } else {
                excerpts = db.listExcerpts(studySetID: "", documentID: docID)
                for s in db.listStudySets(includeTrashed: false) {
                    excerpts.append(contentsOf: db.listExcerpts(studySetID: s.id, documentID: docID))
                }
            }
            let liveDocIDs = Set(db.listDocuments(includeTrashed: false).map(\.id))
            let clozeExcerpts = excerpts.filter {
                liveDocIDs.contains($0.documentID)
                    && (!$0.clozeSpans.isEmpty || $0.effectiveClozeMarkup.localizedCaseInsensitiveContains("{{c"))
            }
            let rows = clozeExcerpts.map { ex in
                [ex.id, ex.studySetID.isEmpty ? "doc-local" : ex.studySetID, "P.\(ex.pageIndex + 1)", "\(ex.clozeSpans.count)", String(ex.effectiveClozeMarkup.prefix(80))]
            }
            try fmt.emitList(
                clozeExcerpts,
                quietIds: clozeExcerpts.map(\.id),
                headers: ["EXCERPT ID", "SCOPE", "PAGE", "SPANS", "CLOZE MARKUP"],
                rows: rows,
                emptyMessage: "No cloze excerpts found.",
                footer: "Cloze excerpts: \(clozeExcerpts.count)."
            )

        case "stats":
            let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let deckFilter = cmd.flag("deck")
            let scheduler = FSRSv5Scheduler.load(from: db)
            let report = ReviewAnalyticsEngine.computeStats(
                studySetID: ssID,
                deckName: deckFilter,
                in: db,
                scheduler: scheduler
            )

            struct ReviewStatsPayload: Codable {
                let studySetID: String?
                let deckName: String?
                let totalCards: Int
                let dueNow: Int
                let newCards: Int
                let learningCards: Int
                let reviewCards: Int
                let relearningCards: Int
                let reviewedToday: Int
                let totalReviewsLogged: Int
                let retentionRate: Double
                let todayRetentionRate: Double
                let averageRetrievability: Double
                let averageStability: Double
                let averageDifficulty: Double
                let currentStreakDays: Int
                let longestStreakDays: Int
                let activeDaysLast365: Int
                let forecast14Days: [ReviewForecastDay]
                let stabilityDistribution: [StabilityBucket]
                let deckBreakdowns: [DeckSummaryMetric]
            }
            let stats = ReviewStatsPayload(
                studySetID: ssID,
                deckName: deckFilter,
                totalCards: report.totalCards,
                dueNow: report.dueNowCount,
                newCards: report.newCount,
                learningCards: report.learningCount + report.relearningCount,
                reviewCards: report.reviewCount,
                relearningCards: report.relearningCount,
                reviewedToday: report.reviewedTodayCount,
                totalReviewsLogged: report.totalReviewsAllTime,
                retentionRate: report.overallRetentionRate,
                todayRetentionRate: report.todayRetentionRate,
                averageRetrievability: report.averageRetrievability,
                averageStability: report.averageStabilityDays,
                averageDifficulty: report.averageDifficulty,
                currentStreakDays: report.currentStreakDays,
                longestStreakDays: report.longestStreakDays,
                activeDaysLast365: report.activeDaysLast365,
                forecast14Days: report.forecast14Days,
                stabilityDistribution: report.stabilityDistribution,
                deckBreakdowns: report.deckBreakdowns
            )
            try fmt.emitObject(
                stats,
                quietId: "\(report.dueNowCount)",
                title: "Spaced Repetition Statistics",
                fields: [
                    ("Total Cards", "\(stats.totalCards) (Due now: \(stats.dueNow))"),
                    ("Breakdown", "New: \(report.newCount) · Learning: \(report.learningCount) · Relearning: \(report.relearningCount) · Review: \(report.reviewCount)"),
                    ("Reviews Logged", "\(report.totalReviewsAllTime) (Today: \(report.reviewedTodayCount))"),
                    ("Retention Rate", String(format: "%.1f%% (Retrievability: %.1f%%)", report.overallRetentionRate * 100.0, report.averageRetrievability * 100.0)),
                    ("Avg Stability", String(format: "%.2f days", report.averageStabilityDays)),
                    ("Avg Difficulty", String(format: "%.2f / 10", report.averageDifficulty)),
                    ("Streak", "\(report.currentStreakDays) day(s) (Longest: \(report.longestStreakDays))")
                ]
            )

        case "heatmap":
            let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let days = max(7, min(366, cmd.intFlag("days") ?? 365))
            let scheduler = FSRSv5Scheduler.load(from: db)
            let report = ReviewAnalyticsEngine.computeStats(
                studySetID: ssID,
                deckName: cmd.flag("deck"),
                in: db,
                scheduler: scheduler
            )
            let byDateKey = Dictionary(report.heatmap365.map { ($0.dateKey, $0) }, uniquingKeysWith: { first, _ in first })
            let cal = Calendar(identifier: .gregorian)
            let todayStart = cal.startOfDay(for: Date())
            let dayFmt = DateFormatter()
            dayFmt.calendar = cal
            dayFmt.dateFormat = "yyyy-MM-dd"

            struct HeatmapDayEntry: Codable {
                let date: String
                let count: Int
                let againCount: Int
                let hardCount: Int
                let goodCount: Int
                let easyCount: Int
                let intensityLevel: Int
            }
            var series: [HeatmapDayEntry] = []
            for offset in stride(from: days - 1, through: 0, by: -1) {
                if let d = cal.date(byAdding: .day, value: -offset, to: todayStart) {
                    let k = dayFmt.string(from: d)
                    if let hit = byDateKey[k] {
                        series.append(
                            HeatmapDayEntry(
                                date: k,
                                count: hit.count,
                                againCount: hit.againCount,
                                hardCount: hit.hardCount,
                                goodCount: hit.goodCount,
                                easyCount: hit.easyCount,
                                intensityLevel: hit.intensityLevel
                            )
                        )
                    } else {
                        series.append(
                            HeatmapDayEntry(
                                date: k,
                                count: 0,
                                againCount: 0,
                                hardCount: 0,
                                goodCount: 0,
                                easyCount: 0,
                                intensityLevel: 0
                            )
                        )
                    }
                }
            }

            var gridLines: [String] = []
            let blocks = ["░", "▒", "▓", "█"]
            var rowBuf: [String] = Array(repeating: "", count: 7)
            for (idx, item) in series.enumerated() {
                let glyph: String = {
                    if item.count == 0 { return fmt.style("·", .gray) }
                    if item.intensityLevel <= 1 { return fmt.style(blocks[1], .green) }
                    if item.intensityLevel <= 2 { return fmt.style(blocks[2], .brightGreen) }
                    return fmt.style(blocks[3], .brightGreen, .bold)
                }()
                rowBuf[idx % 7] += glyph
            }
            gridLines.append(contentsOf: rowBuf.map { "  \($0)" })
            let activeDays = series.filter { $0.count > 0 }.count
            let totalReviews = series.map(\.count).reduce(0, +)

            struct HeatmapResponse: Codable {
                let days: Int
                let activeDays: Int
                let totalReviews: Int
                let currentStreakDays: Int
                let longestStreakDays: Int
                let daily: [HeatmapDayEntry]
            }
            let payload = HeatmapResponse(
                days: days,
                activeDays: activeDays,
                totalReviews: totalReviews,
                currentStreakDays: report.currentStreakDays,
                longestStreakDays: report.longestStreakDays,
                daily: series
            )
            try fmt.emitObject(
                payload,
                quietId: "\(totalReviews)",
                title: "\(days)-Day Review Heatmap",
                fields: [
                    ("Window", "\(series.first?.date ?? "") → \(series.last?.date ?? "")"),
                    ("Active Days", "\(activeDays) / \(days)"),
                    ("Total Reviews", "\(totalReviews)"),
                    ("Streak", "\(report.currentStreakDays) day(s) (Longest: \(report.longestStreakDays))")
                ],
                sections: [("Calendar Grid", gridLines.joined(separator: "\n"))]
            )

        case "open", "start", "session":
            let rawID = try cmd.requireID(at: 2, flags: ["studyset", "deck-id", "id"], label: "deck-id")
            try MarginCLIWorkspaceRoutes.openReviewDeck(
                studySetID: rawID, db: db, socketPath: resolvedSock, fmt: fmt
            )

        case "ui", "view", "stage":
            try MarginCLIReviewControls.run(cmd: cmd, db: db, socketPath: resolvedSock, fmt: fmt)

        default:
            throw MarginCLIError.usage("Unknown 'review' subcommand '\(sub)'. Expected: decks | open | generate-from-study | due | next | rate | get | logs | stats | heatmap | reset-deck | delete | ui")
        }
    }

    public static func runSearch(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased()
        let positionalQuery = cmd.positionals.dropFirst(sub == "query" || sub == "q" ? 2 : 1)
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let queryText = positionalQuery.isEmpty ? cmd.flag("q", "query", "text") : positionalQuery
        let q = queryText ?? ""
        guard cmd.hasFlag("names") || !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.usage("Usage: aexus-margin search query <query-text> [--studyset <id>] [--doc <id>] [--names | --scope all|doc|ocr|excerpt|node|card] [--limit 50]")
        }
        let ssID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        let docID = try MarginCLICommandsDocAndExcerpt.optionalDocumentID(cmd: cmd, db: db)
        let limit = try MarginCLISearchSupport.limit(cmd)
        guard !cmd.boolFlags.contains("scope"), !cmd.boolFlags.contains("kind") else {
            throw MarginCLIError.invalidInput("--scope and --kind require an explicit search scope.")
        }
        let scopeRaw = (cmd.flag("scope", "kind") ?? "all").lowercased()
        if cmd.hasFlag("names") {
            try MarginCLISearchSupport.emitDocumentNames(
                query: q, cmd: cmd, database: db, studySetID: ssID,
                documentID: docID, limit: limit, formatter: fmt
            )
            return
        }
        guard ["all", "doc", "document", "ocr", "excerpt", "node", "mindmap", "card", "flashcard", "review"].contains(scopeRaw) else {
            throw MarginCLIError.invalidInput("Unknown search scope '\(scopeRaw)'.")
        }
        let kinds: [SearchHitKind]? = {
            switch scopeRaw {
            case "doc", "document": return [.documentPage]
            case "ocr": return [.ocrText]
            case "excerpt": return [.excerpt]
            case "node", "mindmap": return [.mindMapNode, .comment]
            case "card", "flashcard", "review": return [.flashcard]
            default: return nil
            }
        }()

        let startNs = DispatchTime.now().uptimeNanoseconds
        let hits = try MarginCLISearchSupport.validatedSearch(query: q, database: db, studySetID: ssID, documentID: docID, kinds: kinds, limit: limit)
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0

        let rows = hits.map { h in
            [
                h.kind.rawValue,
                h.entityID,
                h.pageIndex.map { "P.\($0 + 1)" } ?? "—",
                h.title,
                h.snippet
            ]
        }
        try fmt.emitList(
            hits,
            quietIds: hits.map(\.entityID),
            headers: ["KIND", "ENTITY ID", "PAGE", "TITLE", "MATCH SNIPPET"],
            rows: rows,
            emptyMessage: "No FTS5 matches found for '\(q)'.",
            footer: String(format: "Found %d match(es) in %.2f ms.", hits.count, elapsedMs)
        )
    }

    public static func runExport(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        mediaDir: URL,
        socketPath: String? = nil,
        fmt: MarginCLIFormatter
    ) throws {
        let resolvedSock = socketPath
            ?? cmd.globals.sockPath.map(MarginCLIPaths.expand)
            ?? MarginCLIPaths.defaultSocketPath(env: cmd.env)
        let primary = cmd.positional(0)?.lowercased() ?? "export"
        let sub: String
        let importArgIndex: Int
        if primary == "import" {
            let candidate = cmd.positional(1)?.lowercased()
            if candidate == "opml" || candidate == "import-opml" {
                sub = "import-opml"
                importArgIndex = 2
            } else if candidate == "md" || candidate == "markdown" || candidate == "import-md" {
                sub = "import-md"
                importArgIndex = 2
            } else if candidate == "mn4" || candidate == "import-mn4" {
                sub = "import-mn4"
                importArgIndex = 2
            } else if candidate == "opkg" || candidate == "import-opkg" {
                sub = "import-opkg"
                importArgIndex = 2
            } else if candidate == "anki" || candidate == "apkg" || candidate == "import-anki" || candidate == "import-apkg" {
                sub = "import-anki"
                importArgIndex = 2
            } else if candidate == "pkg" || candidate == "import-pkg" {
                sub = "import-pkg"
                importArgIndex = 2
            } else {
                sub = "import-pkg"
                importArgIndex = 1
            }
        } else {
            guard let rawSub = cmd.positional(1)?.lowercased() else {
                throw MarginCLIError.usage("Usage: aexus-margin export <markdown|obsidian|anki|opkg|opml|pdf|png|svg|pkg|import-opkg|import-anki|import-pkg|import-mn4|import-opml|verify> ...")
            }
            sub = rawSub
            importArgIndex = 2
        }

        if sub == "verify" || sub == "verify-pkg" || sub == "check" {
            let rawIn = cmd.positional(2) ?? cmd.flag("in", "input", "file", "path")
            guard let inPath = rawIn, !inPath.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin export verify <package.opkg | deck.apkg | backup.marginpkg> [--json]")
            }
            let inputURL = URL(fileURLWithPath: MarginCLIPaths.expand(inPath))
            let report = try MarginCLIExportVerifier.verifyArchive(at: inputURL)
            try fmt.emitObject(
                report,
                quietId: report.packageType,
                title: "Verified \(report.packageType.uppercased()) Archive",
                fields: [
                    ("Type", report.packageType),
                    ("Path", report.path),
                    ("Size", "\(report.sizeBytes) bytes"),
                    ("StudySet / Deck", report.studySetTitle ?? report.deckName ?? "—"),
                    ("Nodes / Excerpts", "\(report.nodeCount) nodes · \(report.excerptCount) excerpts"),
                    ("Cards", "\(report.cardCount) (\(report.clozeCardCount) cloze, \(report.revlogCount) revlogs, \(report.mediaFileCount) media)")
                ]
            )
            return
        }

        if sub == "import-opml" || sub == "import-md" {
            let rawIn = cmd.positional(importArgIndex) ?? cmd.flag("in", "input", "file", "path")
            guard let inPath = rawIn, !inPath.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin export \(sub) <path> [--title <str>]")
            }
            let inputURL = URL(fileURLWithPath: MarginCLIPaths.expand(inPath))
            guard FileManager.default.fileExists(atPath: inputURL.path) else {
                throw MarginCLIError.notFound("Input file not found at '\(inputURL.path)'.")
            }
            var importedSS = try ExportCoordinator.importPackage(from: inputURL, database: db)
            if let customTitle = cmd.flag("title"), !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                importedSS.title = customTitle
                try db.upsertStudySet(importedSS)
            }
            if let folderID = cmd.flag("folder", "folder-id"), !folderID.isEmpty {
                importedSS.folderID = folderID
                try db.upsertStudySet(importedSS)
            }
            notifyLiveWorkspace(db: db, socketPath: resolvedSock)
            let nodeCount = db.listNodes(studySetID: importedSS.id).count
            struct ImportOPMLResult: Codable {
                let studySetID: String
                let title: String
                let nodeCount: Int
            }
            let res = ImportOPMLResult(studySetID: importedSS.id, title: importedSS.title, nodeCount: nodeCount)
            try fmt.emitObject(
                res,
                quietId: importedSS.id,
                title: sub == "import-md" ? "Imported Markdown Outline" : "Imported OPML 2.0 Outline",
                fields: [("StudySet ID", res.studySetID), ("Title", res.title), ("Nodes", "\(res.nodeCount)")]
            )
            return
        }

        if sub == "import-anki" || sub == "import-apkg" {
            let rawIn = cmd.positional(importArgIndex) ?? cmd.flag("in", "input", "file", "path")
            guard let inPath = rawIn, !inPath.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin export import-anki <deck.apkg> [--folder <id>] [--title <str>]")
            }
            let inputURL = URL(fileURLWithPath: MarginCLIPaths.expand(inPath))
            guard FileManager.default.fileExists(atPath: inputURL.path) else {
                throw MarginCLIError.notFound("Anki package not found at '\(inputURL.path)'.")
            }
            let (summary, importedSS) = try AnkiApkgExporter.importPackage(
                from: inputURL,
                into: db,
                targetFolderID: cmd.flag("folder", "folder-id"),
                customTitle: cmd.flag("title")
            )
            notifyLiveWorkspace(db: db, socketPath: resolvedSock)
            try fmt.emitObject(
                summary,
                quietId: importedSS.id,
                title: "Imported Anki (.apkg) Deck",
                fields: [
                    ("StudySet ID", summary.studySetID),
                    ("Title", summary.studySetTitle),
                    ("Deck", summary.deckName),
                    ("Nodes / Cards", "\(summary.importedNodeCount) nodes · \(summary.importedCardCount) cards"),
                    ("Logs / Media", "\(summary.importedRevlogCount) revlogs · \(summary.importedMediaCount) media")
                ]
            )
            return
        }

        if sub == "import-pkg" || sub == "import-opkg" || sub == "import" || sub == "import-mn4" {
            let rawIn = cmd.positional(importArgIndex) ?? cmd.flag("in", "input", "file", "path")
            guard let inPath = rawIn, !inPath.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin export import-pkg <path.marginpkg | path.opkg | path.apkg | path.marginnotes>")
            }
            let inputURL = URL(fileURLWithPath: MarginCLIPaths.expand(inPath))
            guard FileManager.default.fileExists(atPath: inputURL.path) else {
                throw MarginCLIError.notFound("Package not found at '\(inputURL.path)'.")
            }
            let targetFolderID = cmd.flag("folder", "folder-id")
            let customTitle = cmd.flag("title")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let ext = inputURL.pathExtension.lowercased()
            let isExplicitMN4 = (sub == "import-mn4") || (ext == "marginnotes")
            if !isExplicitMN4, try MarginDocumentNotebookArchive.isDocumentPackage(inputURL) {
                let document = try MarginDocumentNotebookArchive.importPackage(from: inputURL, database: db,
                                                                               folderID: targetFolderID, title: customTitle)
                notifyLiveWorkspace(db: db, socketPath: resolvedSock)
                struct DocumentResult: Encodable {
                    let documentID: String
                    let title: String
                    let excerptCount: Int
                    let annotationCount: Int
                    let versionCount: Int
                }
                let versions = try NotebookVersionStore(database: db).list(owner: .init(kind: .document, id: document.id))
                let result = DocumentResult(documentID: document.id, title: document.title,
                                            excerptCount: db.listDocumentExcerpts(documentID: document.id).count,
                                            annotationCount: db.listDocumentAnnotations(documentID: document.id).count,
                                            versionCount: versions.count)
                try fmt.emitObject(result, quietId: document.id, title: "Imported Document Notebook",
                                   fields: [("Document", document.id), ("Title", document.title), ("Versions", String(versions.count))])
                return
            }
            var importedSS: StudySet
            let report: MarginPackageImportReport
            if isExplicitMN4 {
                let (mnReport, mnSet) = try MarginPackageArchive.importMarginNotesWithReport(
                    from: inputURL,
                    database: db,
                    mediaRoot: mediaDir,
                    targetFolderID: targetFolderID
                )
                importedSS = mnSet
                if let customTitle, !customTitle.isEmpty {
                    importedSS.title = customTitle
                    try db.upsertStudySet(importedSS)
                }
                report = mnReport
            } else {
                var pkgSet = try ExportCoordinator.importPackage(from: inputURL, database: db)
                var needsSave = false
                if let targetFolderID, !targetFolderID.isEmpty, pkgSet.folderID != targetFolderID {
                    pkgSet.folderID = targetFolderID
                    needsSave = true
                }
                if let customTitle, !customTitle.isEmpty, pkgSet.title != customTitle {
                    pkgSet.title = customTitle
                    needsSave = true
                }
                if needsSave {
                    try db.upsertStudySet(pkgSet)
                }
                importedSS = pkgSet
                report = MarginPackageArchive.makeImportReport(for: pkgSet, in: db)
            }
            notifyLiveWorkspace(db: db, socketPath: resolvedSock)

            let docCount = report.documentCount
            let nodeCount = report.nodeCount
            let exCount = report.excerptCount
            let cardCount = report.flashcardCount
            struct ImportPackageResult: Codable {
                let studySetID: String
                let title: String
                let documentCount: Int
                let nodeCount: Int
                let excerptCount: Int
                let flashcardCount: Int
            }
            let res = ImportPackageResult(
                studySetID: importedSS.id,
                title: importedSS.title,
                documentCount: docCount,
                nodeCount: nodeCount,
                excerptCount: exCount,
                flashcardCount: cardCount
            )
            let importBannerTitle: String = {
                if isExplicitMN4 { return "Imported MarginNote 4 (.marginnotes) Notebook" }
                if sub == "import-opkg" || ext == "opkg" { return "Imported Open Study & Flashcard Package (.opkg)" }
                if ext == "apkg" { return "Imported Anki (.apkg) Deck" }
                return "Imported .marginpkg StudySet"
            }()
            try fmt.emitObject(
                res,
                quietId: importedSS.id,
                title: importBannerTitle,
                fields: [
                    ("StudySet ID", res.studySetID),
                    ("Title", res.title),
                    ("Documents", "\(res.documentCount)"),
                    ("Nodes / Excerpts", "\(res.nodeCount) nodes · \(res.excerptCount) excerpts"),
                    ("Flashcards", "\(res.flashcardCount)")
                ]
            )
            return
        }

        guard let rawOut = cmd.flag("out", "output", "o") ?? cmd.positional(2) else {
            throw MarginCLIError.usage("Missing --out <path> for 'export \(sub)'.")
        }
        let outURL = URL(fileURLWithPath: MarginCLIPaths.expand(rawOut))
        try FileManager.default.createDirectory(
            at: outURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let exportFormat: ExportFormatKind
        let formatLabel: String
        var isObsidianExport = false
        var isOPKGExport = false
        switch sub {
        case "markdown", "md":
            exportFormat = .markdown
            formatLabel = "markdown"
        case "obsidian", "obsidian-md":
            exportFormat = .markdown
            formatLabel = "obsidian"
            isObsidianExport = true
        case "anki", "apkg":
            exportFormat = .anki
            formatLabel = "anki"
        case "opkg", "openpkg":
            exportFormat = .marginPkg
            formatLabel = "opkg"
            isOPKGExport = true
        case "opml":
            exportFormat = .opml
            formatLabel = "opml"
        case "pdf", "annotated-pdf":
            exportFormat = .annotatedPDF
            formatLabel = "pdf"
        case "png":
            exportFormat = .png
            formatLabel = "png"
        case "svg":
            exportFormat = .svg
            formatLabel = "svg"
        case "pkg", "marginpkg", "json":
            exportFormat = .marginPkg
            formatLabel = "marginpkg"
        default:
            throw MarginCLIError.usage("Unknown export format '\(sub)'. Expected: markdown | obsidian | anki | opkg | opml | pdf | png | svg | pkg | import-opkg | import-anki | import-pkg | import-mn4 | import-opml | verify")
        }

        let explicitDoc: MarginDocument? = try {
            guard let rawDoc = cmd.flag("doc", "d") else { return nil }
            guard let resolved = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: rawDoc, in: db) else {
                throw MarginCLIError.notFound("Document '\(rawDoc)' not found.")
            }
            return resolved
        }()

        func resolveExportStudySetID() throws -> String {
            if cmd.globals.readStdin, cmd.flag("studyset", "studyset-id", "s") == nil {
                let raw = try cmd.requireID(flags: ["studyset", "studySetID", "studyset-id", "s"], label: "studyset-id")
                guard let studySet = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: raw, in: db) else {
                    throw MarginCLIError.notFound("StudySet '\(raw)' not found.")
                }
                return studySet.id
            }
            return try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
        }

        let targetID: String
        if exportFormat == .annotatedPDF || (exportFormat == .marginPkg && !isOPKGExport) {
            if let rawSS = cmd.flag("studyset", "studyset-id", "s") {
                guard let ss = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: rawSS, in: db) else {
                    throw MarginCLIError.notFound("StudySet '\(rawSS)' not found.")
                }
                targetID = ss.id
            } else if let explicitDoc {
                targetID = explicitDoc.id
            } else {
                targetID = try resolveExportStudySetID()
            }
        } else {
            targetID = try resolveExportStudySetID()
        }

        let scopedStudySetID: String? = db.getStudySet(id: targetID) != nil ? targetID : nil
        let nativeImageScope = try (exportFormat == .png || exportFormat == .svg)
            && scopedStudySetID.map { try db.studyMindMapRevision(id: $0) != nil } == true
        let graph = MarginCLIStudyGraph(database: db)
        let explicitRootNodeID: String? = try {
            guard let rawRoot = cmd.flag("root", "branch"), !rawRoot.isEmpty else {
                if cmd.hasFlag("root", "branch") { throw MarginCLIError.usage("--root requires a topic ID or a unique name.") }
                return nil
            }
            if nativeImageScope { return rawRoot }
            guard let resolved = try graph.resolveNode(
                idOrPrefix: rawRoot,
                studySetID: scopedStudySetID
            ) else {
                throw MarginCLIError.notFound("Root/branch node '\(rawRoot)' not found in StudySet.")
            }
            return resolved.id
        }()

        let resolvedTheme: ThemePreset = try {
            if let rawTheme = cmd.flag("theme") {
                guard let parsed = parseThemePreset(rawTheme) else {
                    throw MarginCLIError.invalidInput("Invalid theme '\(rawTheme)'.")
                }
                return parsed
            }
            if let saved = db.getSetting(forKey: "theme_preset"), let parsed = ThemePreset(rawValue: saved) {
                return parsed
            }
            return .lightWhite
        }()

        let selectedNodeIDsOpt: Set<String>? = try {
            let rawList = cmd.csvFlags("selected", "nodes")
            guard !rawList.isEmpty else {
                if cmd.hasFlag("selected", "nodes") { throw MarginCLIError.usage("--selected requires at least one topic.") }
                return nil
            }
            if nativeImageScope { return Set(rawList) }
            var resolvedIDs = Set<String>()
            for rawItem in rawList {
                guard let resolved = try graph.resolveNode(
                    idOrPrefix: rawItem,
                    studySetID: scopedStudySetID
                ) else {
                    throw MarginCLIError.notFound("Selected node '\(rawItem)' not found in StudySet.")
                }
                resolvedIDs.insert(resolved.id)
            }
            return resolvedIDs
        }()

        var reqOptions = ExportRequestOptions(
            documentID: explicitDoc?.id,
            rootNodeID: explicitRootNodeID,
            selectedNodeIDs: selectedNodeIDsOpt,
            themePreset: resolvedTheme
        )
        if isObsidianExport {
            reqOptions.markdownOptions.includeFrontmatter = true
            reqOptions.markdownOptions.renderClozeAsHighlight = true
            reqOptions.markdownOptions.useObsidianWikilinks = true
        }
        if let deckName = cmd.flag("deck")?.trimmingCharacters(in: .whitespacesAndNewlines), !deckName.isEmpty {
            reqOptions.ankiOptions.deckName = deckName
        }
        if let filterDeck = cmd.flag("filter-deck", "source-deck")?.trimmingCharacters(in: .whitespacesAndNewlines), !filterDeck.isEmpty {
            reqOptions.ankiOptions.filterDeckName = filterDeck
        }
        if let snapshots = cmd.boolValue("include-snapshots") { reqOptions.markdownOptions.includeSnapshots = snapshots }
        if let includeProgress = cmd.boolValue("include-scheduling-progress") {
            reqOptions.ankiOptions.includeSchedulingProgress = includeProgress
        }
        if let includeHistory = cmd.boolValue("include-review-history") {
            reqOptions.ankiOptions.includeReviewHistory = includeHistory
        }
        if let includeMedia = cmd.boolValue("include-media-images") {
            reqOptions.ankiOptions.includeMediaImages = includeMedia
        }
        if let scale = cmd.doubleFlag("scale") {
            reqOptions.imageOptions.scaleFactor = CGFloat(scale)
        }
        if let dotGrid = cmd.boolValue("dot-grid") {
            reqOptions.imageOptions.showDotGrid = dotGrid
        }
        if let includeMargin = cmd.boolValue("margin-column") {
            reqOptions.pdfOptions.includeMarginColumn = includeMargin
        }
        if let marginWidth = cmd.doubleFlag("margin-width") {
            reqOptions.pdfOptions.marginColumnWidth = CGFloat(marginWidth)
        }
        if cmd.boolFlags.contains("pdf-mode") || cmd.allFlags("pdf-mode").count > 1 {
            throw MarginCLIError.usage("--pdf-mode requires one value: flattened, editable, or source.")
        }
        if let rawMode = cmd.flag("pdf-mode") {
            guard exportFormat == .annotatedPDF else {
                throw MarginCLIError.usage("--pdf-mode applies to PDF export only.")
            }
            guard let mode = AnnotatedPDFExportOptions.OutputMode(rawValue: rawMode.lowercased()) else {
                throw MarginCLIError.invalidInput("Invalid PDF mode '\(rawMode)'; expected flattened, editable, or source.")
            }
            reqOptions.pdfOptions.outputMode = mode
        }
        let pageFlags = ["pages", "page-range", "pdf-range"]
        guard !pageFlags.contains(where: { cmd.boolFlags.contains($0) }),
              cmd.allFlags("pages", "page-range", "pdf-range").count <= 1 else {
            throw MarginCLIError.usage("Pass one page range with --pages, --page-range, or --pdf-range.")
        }
        if let rawPages = cmd.flag("pages", "page-range", "pdf-range") {
            let pagesExpr = rawPages.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pagesExpr.isEmpty else { throw MarginCLIError.invalidInput("A PDF page range cannot be empty.") }
            if pagesExpr.lowercased() == "annotated" {
                reqOptions.pdfOptions.pageSelection = .annotatedPagesOnly
            } else if pagesExpr.lowercased() == "all" {
                reqOptions.pdfOptions.pageSelection = .allPages
            } else {
                reqOptions.pdfOptions.pageSelection = .pageRangeExpression(pagesExpr)
            }
        }
        if let history = cmd.boolValue("include-history") { reqOptions.packageOptions.includeVersionHistory = history }
        if let include = cmd.boolValue("include-docs") { reqOptions.packageOptions.includeSourceDocuments = include }

        let report: ExportExecutionReport
        do {
            if isOPKGExport {
                report = try ExportCoordinator.exportOPKG(
                    studySetID: targetID,
                    destinationURL: outURL,
                    database: db,
                    options: reqOptions
                )
            } else {
                report = try ExportCoordinator.exportWithReport(
                    format: exportFormat,
                    studySetID: targetID,
                    destinationURL: outURL,
                    database: db,
                    options: reqOptions
                )
            }
        } catch StudyXmindError.unresolvedTopic(let topic) {
            throw MarginCLIError.notFound("Xmind topic '\(topic)' was not found or is ambiguous.")
        } catch StudyXmindError.emptyScope {
            throw MarginCLIError.invalidInput("The selected scope contains no Xmind topics.")
        } catch let ankiErr as AnkiExportError {
            if case .invalidPackageVerification(let msg) = ankiErr,
               msg.lowercased().contains("no flashcards") {
                try? FileManager.default.removeItem(atPath: outURL.path)
                throw MarginCLIError.notFound("No cards available to export to Anki package: \(msg)")
            }
            throw ankiErr
        }

        if (exportFormat == .anki || isOPKGExport) && report.itemCount == 0 {
            try? FileManager.default.removeItem(atPath: report.outputPath)
            if report.outputPath != outURL.path {
                try? FileManager.default.removeItem(atPath: outURL.path)
            }
            throw MarginCLIError.notFound("No cards available to export to \(isOPKGExport ? "OPKG" : "Anki") package")
        }

        var finalPath = report.outputPath
        if finalPath != outURL.path && FileManager.default.fileExists(atPath: finalPath) {
            var isDir: ObjCBool = false
            let outExists = FileManager.default.fileExists(atPath: outURL.path, isDirectory: &isDir)
            if !outExists || !isDir.boolValue {
                if outExists {
                    try? FileManager.default.removeItem(atPath: outURL.path)
                }
                try FileManager.default.moveItem(atPath: finalPath, toPath: outURL.path)
                finalPath = outURL.path
            }
        }

        try emitExportSummary(
            format: formatLabel,
            path: finalPath,
            detail: report.detailMessage,
            itemCount: report.itemCount,
            studySetID: report.studySetID,
            studySetTitle: report.studySetTitle,
            fmt: fmt
        )
    }

    public static func runUI(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "status"
        if MarginCLIReaderCommand.uiAliases[sub] != nil {
            try MarginCLIReaderCommand.runUIAlias(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)
            return
        }
        switch sub {
        case "presentations":
            guard cmd.positionals.count == 2 else {
                throw MarginCLIError.usage("Usage: ui presentations")
            }
            let surfaces = MarginUIPresentationSurface.allCases.map(\.rawValue)
            try fmt.emitList(
                surfaces,
                quietIds: surfaces,
                headers: ["SURFACE"],
                rows: surfaces.map { [$0] },
                footer: "Known surfaces: \(surfaces.count). Use ui present|dismiss <surface> with a running GUI and valid target context."
            )

        case "present", "dismiss":
            guard cmd.positionals.count == 3, let rawSurface = cmd.positional(2) else {
                throw MarginCLIError.usage("Usage: ui \(sub) <surface> [--doc ID --studyset ID --node ID --folder ID]. Use 'ui presentations' to list surfaces.")
            }
            guard let surface = MarginUIPresentationSurface(rawValue: rawSurface.lowercased()) else {
                throw MarginCLIError.invalidInput("Unknown presentation surface '\(rawSurface)'. Use 'ui presentations' to list surfaces.")
            }
            var contextIDs: [String: String] = [:]
            for flag in ["doc", "studyset", "node", "folder"] {
                guard let rawID = cmd.flag(flag) else {
                    if cmd.hasFlag(flag) {
                        throw MarginCLIError.usage("--\(flag) requires an ID.")
                    }
                    continue
                }
                let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty else {
                    throw MarginCLIError.invalidInput("--\(flag) requires a nonempty ID.")
                }
                contextIDs[flag] = id
            }
            // Target ownership and active-workspace validation belong to the GUI handler.
            let request = IPCRequest(
                action: .setPresentation,
                studySetID: contextIDs["studyset"],
                documentID: contextIDs["doc"],
                nodeID: contextIDs["node"],
                presentation: surface,
                isPresented: sub == "present",
                folderID: contextIDs["folder"]
            )
            guard let response = MarginIPCClient.send(request, socketPath: socketPath) else {
                throw MarginCLIError.executionFailed("No GUI acknowledgement for '\(sub) \(surface.rawValue)' at \(socketPath); presentation state is unconfirmed.")
            }
            // A successful IPC reply acknowledges the request, not rendered visibility.
            try emitIPCResponse(response, socketPath: socketPath, fmt: fmt)

        case "status", "ping", "route", "reader-tabs", "tabs",
             "library", "close-studyset", "home",
             "open-doc", "open-document", "document-reader", "reader", "document",
             "open-studyset", "study-set", "studyset", "study", "open",
             "open-review", "open-review-deck", "review-deck", "review",
             "select-reader-doc", "select-reader-document", "close-reader-doc", "close-reader-document":
            try MarginCLIWorkspaceRoutes.run(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "reload":
            db.postDarwinChangedNotification()
            let req = IPCRequest(action: .reloadDatabase)
            let resp = MarginIPCClient.send(req, socketPath: socketPath) ?? IPCResponse(
                id: req.id,
                ok: true,
                message: "Broadcast Darwin reload notification (GUI offline)",
                pid: 0
            )
            try emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)

        case "jump-pdf", "jump", "goto":
            let posTarget = cmd.positional(2)
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            if let explicitSS, let ss = db.getStudySet(id: explicitSS), ss.isTrashed {
                throw MarginCLIError.notFound("StudySet '\(explicitSS)' not found.")
            }
            let explicitDoc: MarginDocument? = try {
                guard let rawDoc = cmd.flag("doc", "document", "d"), !rawDoc.isEmpty else { return nil }
                guard let d = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: rawDoc, in: db), !d.isTrashed else {
                    throw MarginCLIError.notFound("Document '\(rawDoc)' not found.")
                }
                if let explicitSS, let ss = db.getStudySet(id: explicitSS), !ss.documentIDs.contains(d.id) {
                    throw MarginCLIError.notFound("Document '\(rawDoc)' is not mounted in StudySet '\(ss.title)'.")
                }
                return d
            }()
            let linkedExcerpt: Excerpt? = try {
                if let rawEx = cmd.flag("excerpt"), !rawEx.isEmpty {
                    guard let ex = MarginCLICommandsDocAndExcerpt.resolveExcerpt(idOrPrefix: rawEx, studySetID: explicitSS, in: db) else {
                        throw MarginCLIError.notFound("Excerpt '\(rawEx)' not found.")
                    }
                    return ex
                }
                if let posTarget, explicitDoc == nil, cmd.flag("node") == nil {
                    return MarginCLICommandsDocAndExcerpt.resolveExcerpt(idOrPrefix: posTarget, studySetID: explicitSS, in: db)
                }
                return nil
            }()
            let linkedNode: MindMapNode? = try {
                if let rawNode = cmd.flag("node"), !rawNode.isEmpty {
                    guard let n = MarginCLICommandsMindMapAndOutline.resolveNode(idOrPrefix: rawNode, studySetID: explicitSS, in: db) else {
                        throw MarginCLIError.notFound("Node '\(rawNode)' not found.")
                    }
                    return n
                }
                if let posTarget, explicitDoc == nil, linkedExcerpt == nil {
                    return MarginCLICommandsMindMapAndOutline.resolveNode(idOrPrefix: posTarget, studySetID: explicitSS, in: db)
                }
                return nil
            }()
            let posDirectDoc: MarginDocument? = {
                guard let posTarget, explicitDoc == nil, linkedExcerpt == nil, linkedNode == nil else { return nil }
                guard let d = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: posTarget, in: db), !d.isTrashed else { return nil }
                if let explicitSS, let ss = db.getStudySet(id: explicitSS), !ss.documentIDs.contains(d.id) {
                    return nil
                }
                return d
            }()
            if let posTarget, explicitDoc == nil, linkedExcerpt == nil, linkedNode == nil, posDirectDoc == nil {
                throw MarginCLIError.notFound("Target '\(posTarget)' not found.")
            }

            let hasAnyTargetAnchor = (explicitSS != nil) || (explicitDoc != nil) || (linkedExcerpt != nil) || (linkedNode != nil) || (posDirectDoc != nil)
            let preflightLiveStatus: IPCResponse? = hasAnyTargetAnchor
                ? nil
                : MarginIPCClient.send(IPCRequest(action: .status), socketPath: socketPath)

            var effectiveSSID: String? = explicitSS
                ?? linkedNode?.studySetID
                ?? (linkedExcerpt?.studySetID).flatMap { $0.isEmpty ? nil : $0 }
            if effectiveSSID == nil && !hasAnyTargetAnchor,
               let liveStatus = preflightLiveStatus, liveStatus.ok,
               case .studySet(let studySetID)? = liveStatus.activeRoute {
                effectiveSSID = studySetID
            }

            let resolvedDoc: MarginDocument? = try {
                if let explicitDoc { return explicitDoc }
                if let posDirectDoc { return posDirectDoc }
                if let exDoc = linkedExcerpt?.documentID, let d = db.getDocument(id: exDoc), !d.isTrashed {
                    if let explicitSS, let ss = db.getStudySet(id: explicitSS), !ss.documentIDs.contains(d.id) {
                        throw MarginCLIError.notFound("Document '\(d.id)' is not mounted in StudySet '\(ss.title)'.")
                    }
                    return d
                }
                if let nDoc = linkedNode?.documentID, let d = db.getDocument(id: nDoc), !d.isTrashed {
                    if let explicitSS, let ss = db.getStudySet(id: explicitSS), !ss.documentIDs.contains(d.id) {
                        throw MarginCLIError.notFound("Document '\(d.id)' is not mounted in StudySet '\(ss.title)'.")
                    }
                    return d
                }
                if let nExID = linkedNode?.excerptID,
                   let ex = db.getExcerpt(id: nExID),
                   let d = db.getDocument(id: ex.documentID),
                   !d.isTrashed {
                    if let explicitSS, let ss = db.getStudySet(id: explicitSS), !ss.documentIDs.contains(d.id) {
                        throw MarginCLIError.notFound("Document '\(d.id)' is not mounted in StudySet '\(ss.title)'.")
                    }
                    return d
                }
                if let effectiveSSID {
                    if let ss = db.getStudySet(id: effectiveSSID) {
                        guard !ss.isTrashed else {
                            throw MarginCLIError.notFound("StudySet '\(effectiveSSID)' not found.")
                        }
                        guard !ss.documentIDs.isEmpty else {
                            throw MarginCLIError.notFound("StudySet has no mounted documents")
                        }
                        if let liveDocID = preflightLiveStatus?.activeDocumentID,
                           ss.documentIDs.contains(liveDocID),
                           let d = db.getDocument(id: liveDocID),
                           !d.isTrashed {
                            return d
                        }
                        if let act = ss.activeDocumentID,
                           ss.documentIDs.contains(act),
                           let d = db.getDocument(id: act),
                           !d.isTrashed {
                            return d
                        }
                        for mountedID in ss.documentIDs {
                            if let d = db.getDocument(id: mountedID), !d.isTrashed {
                                return d
                            }
                        }
                        throw MarginCLIError.notFound("StudySet has no mounted documents")
                    } else if let liveDocID = preflightLiveStatus?.activeDocumentID,
                              let d = db.getDocument(id: liveDocID),
                              !d.isTrashed {
                        return d
                    } else {
                        throw MarginCLIError.notFound("StudySet has no mounted documents")
                    }
                }
                if let liveDocID = preflightLiveStatus?.activeDocumentID,
                   let d = db.getDocument(id: liveDocID),
                   !d.isTrashed {
                    return d
                }
                return nil
            }()
            guard let doc = resolvedDoc else {
                throw MarginCLIError.notFound("Target document not found for 'ui \(sub)' (StudySet has no mounted document, or pass --doc <id>).")
            }
            let defaultPage = linkedExcerpt?.pageIndex ?? linkedNode?.pageIndex ?? doc.currentPage
            let requestedPage = try MarginCLIWorkspaceRoutes.pageIndex(cmd) ?? defaultPage
            let pageIdx = max(0, min(max(0, doc.pageCount - 1), requestedPage))
            let rect = try cmd.codableRectFlag("rect", "bounds") ?? linkedExcerpt?.rects.first ?? linkedNode?.highlightRect
            // A document target alone always stays in the independent reader.
            let ssID = effectiveSSID

            let req = IPCRequest(
                action: .jumpPDF,
                studySetID: ssID,
                documentID: doc.id,
                nodeID: linkedNode?.id,
                excerptID: linkedExcerpt?.id ?? linkedNode?.excerptID,
                pageIndex: pageIdx,
                highlightRect: rect
            )
            try MarginCLIWorkspaceRoutes.navigate(req, socketPath: socketPath, fmt: fmt)

        case "focus-node", "focus":
            let rawNodeID = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard let node = MarginCLICommandsMindMapAndOutline.resolveNode(idOrPrefix: rawNodeID, studySetID: explicitSS, in: db) else {
                throw MarginCLIError.notFound("MindMap node '\(rawNodeID)' not found.")
            }
            if let ownerSS = db.getStudySet(id: node.studySetID), ownerSS.isTrashed {
                throw MarginCLIError.notFound("StudySet '\(node.studySetID)' not found.")
            }
            let req = IPCRequest(
                action: .focusNode,
                studySetID: node.studySetID,
                documentID: node.documentID,
                nodeID: node.id,
                excerptID: node.excerptID,
                pageIndex: node.pageIndex,
                highlightRect: node.highlightRect
            )
            try MarginCLIWorkspaceRoutes.navigate(req, socketPath: socketPath, fmt: fmt)

        case "mode", "view-mode":
            let rawMode = cmd.positional(2) ?? cmd.flag("mode", "view-mode") ?? ""
            guard let vm = parseViewMode(rawMode) else {
                throw MarginCLIError.invalidInput("Unknown view mode '\(rawMode)'. Valid: \(StudyViewMode.allCases.map(\.rawValue).joined(separator: " | "))")
            }
            let explicitStudySetID: String? = try {
                guard let rawSS = cmd.flag("studyset", "studyset-id", "s"), !rawSS.isEmpty else { return nil }
                guard let resolved = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: rawSS, in: db), !resolved.isTrashed else {
                    throw MarginCLIError.notFound("StudySet '\(rawSS)' not found.")
                }
                return resolved.id
            }()
            if vm == .reviewMode {
                try MarginCLIWorkspaceRoutes.openReviewDeck(
                    studySetID: explicitStudySetID, db: db, socketPath: socketPath, fmt: fmt
                )
                return
            }
            let req = IPCRequest(action: .setViewMode, studySetID: explicitStudySetID, viewMode: vm)
            if let live = MarginIPCClient.send(req, socketPath: socketPath) {
                try emitIPCResponse(live, socketPath: socketPath, fmt: fmt)
            } else {
                guard let explicitStudySetID,
                      var ss = db.getStudySet(id: explicitStudySetID), !ss.isTrashed else {
                    throw MarginCLIError.ipcUnavailable("GUI offline; pass --studyset <id> to persist a specific study layout.")
                }
                ss.viewMode = vm
                try db.upsertStudySet(ss)
                db.postDarwinChangedNotification()
                let offline = IPCResponse(
                    id: req.id,
                    ok: true,
                    message: "Updated study view mode to '\(vm.rawValue)' (GUI offline)",
                    activeStudySetID: ss.id,
                    activeStudySetTitle: ss.title,
                    pid: 0
                )
                try emitIPCResponse(offline, socketPath: socketPath, fmt: fmt)
            }

        case "set-theme", "theme":
            let rawTheme = cmd.positional(2) ?? cmd.flag("theme", "preset") ?? ""
            guard let preset = parseThemePreset(rawTheme) else {
                throw MarginCLIError.usage("Invalid theme '\(rawTheme)'. Valid: \(ThemePreset.allCases.map(\.rawValue).joined(separator: " | "))")
            }
            let req = IPCRequest(action: .setTheme, theme: preset)
            if let live = MarginIPCClient.send(req, socketPath: socketPath) {
                try emitIPCResponse(live, socketPath: socketPath, fmt: fmt)
            } else {
                db.setSetting(preset.rawValue, forKey: "theme_preset")
                db.postDarwinChangedNotification()
                let offline = IPCResponse(
                    id: req.id,
                    ok: true,
                    message: "Persisted theme '\(preset.rawValue)' (\(preset.displayTitle))",
                    activeTheme: preset.rawValue,
                    pid: 0
                )
                try emitIPCResponse(offline, socketPath: socketPath, fmt: fmt)
            }

        case "split":
            let rawMode = cmd.flag("mode", "view-mode") ?? cmd.positional(2)
            let rawOri = cmd.flag("orientation", "ori", "dir")
            let ratio = cmd.doubleFlag("ratio")

            var viewMode: StudyViewMode? = nil
            var splitOri: SplitOrientation? = nil

            if let m = rawMode {
                if let vm = parseViewMode(m) {
                    viewMode = vm
                } else if let so = parseSplitOrientation(m) {
                    splitOri = so
                } else {
                    throw MarginCLIError.invalidInput("Unknown split/view mode '\(m)'.")
                }
            }
            if let o = rawOri {
                guard let so = parseSplitOrientation(o) else {
                    throw MarginCLIError.invalidInput("Invalid orientation '\(o)'. Valid: \(SplitOrientation.allCases.map(\.rawValue).joined(separator: " | "))")
                }
                splitOri = so
            }
            guard viewMode != .reviewMode else {
                throw MarginCLIError.usage("Review is an independent route. Use ui open-review <deck-id>.")
            }
            let clampedRatio: Double? = try {
                guard let ratio else { return nil }
                guard ratio.isFinite else {
                    throw MarginCLIError.invalidInput("Invalid --ratio value.")
                }
                return min(0.85, max(0.15, ratio))
            }()
            guard viewMode != nil || splitOri != nil || clampedRatio != nil else {
                throw MarginCLIError.usage("Usage: aexus-margin ui split [--studyset <id>] [--mode <viewMode>] [--orientation <ori>] [--ratio 0.5]")
            }

            let explicitStudySetID: String? = try {
                guard let rawSS = cmd.flag("studyset", "studyset-id", "s"), !rawSS.isEmpty else { return nil }
                guard let resolved = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: rawSS, in: db), !resolved.isTrashed else {
                    throw MarginCLIError.notFound("StudySet '\(rawSS)' not found.")
                }
                return resolved.id
            }()

            let req = IPCRequest(
                action: .setSplitOrientation,
                studySetID: explicitStudySetID,
                viewMode: viewMode,
                splitOrientation: splitOri,
                splitRatio: clampedRatio
            )
            if let live = MarginIPCClient.send(req, socketPath: socketPath) {
                try emitIPCResponse(live, socketPath: socketPath, fmt: fmt)
            } else {
                guard let explicitStudySetID,
                      var ss = db.getStudySet(id: explicitStudySetID), !ss.isTrashed else {
                    throw MarginCLIError.ipcUnavailable("GUI offline; pass --studyset <id> to persist a specific study layout.")
                }
                if let viewMode { ss.viewMode = viewMode }
                if let splitOri { ss.splitOrientation = splitOri }
                if let clampedRatio { ss.splitRatio = clampedRatio }
                try db.upsertStudySet(ss)
                db.postDarwinChangedNotification()
                let offline = IPCResponse(
                    id: req.id,
                    ok: true,
                    message: "Updated workspace split configuration (mode: \(viewMode?.rawValue ?? "unchanged"), orientation: \(splitOri?.rawValue ?? "unchanged"))",
                    activeStudySetID: ss.id,
                    activeStudySetTitle: ss.title,
                    pid: 0
                )
                try emitIPCResponse(offline, socketPath: socketPath, fmt: fmt)
            }

        case "screenshot", "capture":
            try MarginCLILiveAppCommand.runScreenshot(cmd: cmd, socketPath: socketPath, fmt: fmt)

        case "list-controls", "controls":
            try MarginCLILiveAppCommand.runListControls(cmd: cmd, socketPath: socketPath, fmt: fmt)

        case "click":
            try MarginCLILiveAppCommand.runClick(cmd: cmd, socketPath: socketPath, fmt: fmt)

        case "inspect", "telemetry":
            try MarginCLILiveAppCommand.runInspect(socketPath: socketPath, fmt: fmt)

        case "cursor":
            try MarginCLILiveAppCommand.runCursor(socketPath: socketPath, fmt: fmt)

        case "viewport":
            try MarginCLILiveAppCommand.runViewport(socketPath: socketPath, fmt: fmt)

        case "scroll":
            try MarginCLILiveAppCommand.runScroll(cmd: cmd, socketPath: socketPath, fmt: fmt)

        case "highlight", "excerpt-create":
            try MarginCLILiveAppCommand.runLiveHighlight(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "recolor", "excerpt-recolor":
            try MarginCLILiveAppCommand.runLiveRecolor(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "delete-highlight", "excerpt-delete":
            try MarginCLILiveAppCommand.runLiveDeleteHighlight(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "undo":
            try MarginCLIUndoCommand.runUndo(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt, forceLive: true)

        case "redo":
            try MarginCLIUndoCommand.runRedo(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt, forceLive: true)

        case "undo-status":
            try MarginCLIUndoCommand.runUndoStatus(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt, forceLive: true)

        case "verify-linkage", "linkage":
            try MarginCLILiveAppCommand.runVerifyLinkage(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "search", "find", "omni-search":
            let joinedPos = cmd.positionals.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawQuery = (!joinedPos.isEmpty ? joinedPos : nil) ?? cmd.flag("query", "q", "text")
            guard let query = rawQuery, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin ui search <query> [--json]")
            }
            try MarginCLIWorkspaceRoutes.navigate(
                IPCRequest(action: .search, searchQuery: query), socketPath: socketPath, fmt: fmt
            )

        default:
            throw MarginCLIError.usage("Unknown 'ui' subcommand '\(sub)'. Expected: status | route | library | open-studyset | open-doc | open-review | reader-tabs | select-reader-doc | close-reader-doc | goto | jump-pdf | focus-node | mode | set-theme | split | search | reload | presentations | present | dismiss")
        }
    }

    /// Dispatcher calls this before opening SQLite; all rendering uses a temporary clone.
    public static func runRenderBench(
        cmd: MarginCLIParsedCommand,
        sourceDatabasePath: String,
        mediaDir: URL,
        fmt: MarginCLIFormatter
    ) throws {
        guard cmd.positional(1)?.lowercased() == "render", cmd.positionals.count == 2 else {
            throw MarginCLIError.usage("Usage: bench render --db PATH --studyset ID [--samples N] [--warmup N] [--width PT] [--height PT] [--zoom SCALE]")
        }
        guard let explicitDatabase = cmd.flag("db", "database"),
              !explicitDatabase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.usage("bench render requires --db PATH (or --database PATH) to an explicit, quiescent seeded fixture.")
        }
        guard let rawStudySetID = cmd.flag("studyset"),
              !rawStudySetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.usage("bench render requires --studyset ID with a complete study-set ID.")
        }
        let studySetID = rawStudySetID.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceDatabasePath, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw MarginCLIError.notFound("Fixture database file not found: \(sourceDatabasePath)")
        }

        func integerOption(_ name: String, default fallback: Int, allowed: ClosedRange<Int>) throws -> Int {
            guard let raw = cmd.flag(name) else {
                guard !cmd.hasFlag(name) else {
                    throw MarginCLIError.usage("--\(name) requires an integer.")
                }
                return fallback
            }
            guard let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                  allowed.contains(value) else {
                throw MarginCLIError.invalidInput("--\(name) must be an integer in \(allowed.lowerBound)...\(allowed.upperBound).")
            }
            return value
        }
        func positiveOption(_ name: String, default fallback: Double) throws -> Double {
            guard let raw = cmd.flag(name) else {
                guard !cmd.hasFlag(name) else {
                    throw MarginCLIError.usage("--\(name) requires a number.")
                }
                return fallback
            }
            guard let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                  value.isFinite, value > 0 else {
                throw MarginCLIError.invalidInput("--\(name) must be a finite positive number.")
            }
            return value
        }
        let samples = try integerOption("samples", default: 60, allowed: 1...10_000)
        let warmupFrames = try integerOption("warmup", default: 8, allowed: 1...1_000)
        let width = try positiveOption("width", default: 1320)
        let height = try positiveOption("height", default: 840)
        let zoom = try positiveOption("zoom", default: 0.75)
        guard Thread.isMainThread else {
            throw MarginCLIError.executionFailed("bench render must be dispatched on the main thread.")
        }

        let report: MindMapOffscreenBenchmarkReport = try MainActor.assumeIsolated {
            try HeadlessUISnapshotEngine.withIsolatedSnapshotStore(
                sourceDatabasePath: sourceDatabasePath,
                sourceMediaDirectoryURL: mediaDir,
                isDemo: false
            ) { store, _ in
                guard let studySet = store.studySets.first(where: { $0.id == studySetID && !$0.isTrashed }) else {
                    throw MarginCLIError.notFound("StudySet '\(studySetID)' not found in the cloned fixture.")
                }
                store.openStudySet(studySet)
                guard store.activeStudySet?.id == studySetID, !store.nodes.isEmpty else {
                    throw MarginCLIError.invalidInput("StudySet '\(studySetID)' must load a nonempty node graph.")
                }
                return try MindMapOffscreenBenchmark.run(
                    store: store,
                    samples: samples,
                    viewport: CGSize(width: CGFloat(width), height: CGFloat(height)),
                    warmupFrames: warmupFrames,
                    zoomScale: CGFloat(zoom), motion: cmd.hasFlag("motion")
                )
            }
        }

        let cpuSamples: String
        if let p50 = report.cpuP50Ms, let p95 = report.cpuP95Ms, let maximum = report.cpuMaxMs {
            cpuSamples = String(format: "p50 = %.3f ms · p95 = %.3f ms · max = %.3f ms", p50, p95, maximum)
        } else {
            cpuSamples = "unavailable"
        }
        try fmt.emitObject(
            report,
            quietId: "measured",
            title: "Offscreen Canvas Drawing Benchmark",
            fields: [
                ("Source Fixture", sourceDatabasePath),
                ("StudySet ID", studySetID),
                ("Nodes", "\(report.totalNodeCount) total · \(report.visibleNodeCount) in viewport"),
                ("Viewport", String(format: "%.1f×%.1f pt @ %.2fx backing scale", report.viewportWidth, report.viewportHeight, report.backingScale)),
                ("Zoom", String(format: "%.3f", report.zoomScale)),
                ("Samples", "\(report.sampleCount) measured · \(report.warmupFrames) warmup · 1 local-cache cold draw"),
                ("Drawing Wall Time", String(format: "p50 = %.3f ms · p95 = %.3f ms · max = %.3f ms", report.p50Ms, report.p95Ms, report.maxMs)),
                ("Drawing p99", String(format: "%.3f ms", report.p99Ms)),
                ("Motion Input", report.motionEnabled ? "Pixel pan + Command-wheel zoom" : "Stationary viewport"),
                ("Cold Draw Wall Time", String(format: "%.3f ms", report.coldDrawMs)),
                ("Warmup Wall Total", String(format: "%.3f ms", report.warmupTotalMs)),
                ("Drawing Thread CPU", cpuSamples),
                ("Cold Draw Thread CPU", report.coldDrawCPUMs.map { String(format: "%.3f ms", $0) } ?? "unavailable"),
                ("Warmup Thread CPU Total", report.warmupTotalCPUMs.map { String(format: "%.3f ms", $0) } ?? "unavailable"),
                ("Cache Warmup Complete", "\(report.cacheWarmupComplete)"),
                ("Card Cache", "\(report.cachedCardCount) cards · \(report.cardByteCost) B"),
                ("Thumbnail Cache", "\(report.thumbnailByteCost) B"),
                ("Rasterizations", "\(report.warmupRasterizationCount) warmup · \(report.measuredRasterizationCount) measured"),
                ("RSS Before", report.rssBeforeBytes.map { "\($0) B" } ?? "unavailable"),
                ("RSS After Warmup", report.rssAfterWarmupBytes.map { "\($0) B" } ?? "unavailable"),
                ("RSS After Samples", report.rssAfterSamplesBytes.map { "\($0) B" } ?? "unavailable"),
                ("RSS Sampled Peak", report.rssSampledPeakBytes.map { "\($0) B" } ?? "unavailable"),
                ("Physical 120Hz", "Unverified; no window-compositor or physical-refresh measurement.")
            ],
            sections: [
                ("Measurement Scope", report.scope),
                ("Input Requirement", "Use a quiescent seeded fixture so the copied SQLite/WAL/SHM files form a consistent input.")
            ]
        )
    }

    public static func runBench(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        mediaDir: URL,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "run"
        switch sub {
        case "seed-stress", "seed":
            let pageCount = max(10, cmd.intFlag("pages") ?? 500)
            let nodeCount = max(10, cmd.intFlag("nodes") ?? 2000)
            let title = cmd.flag("title") ?? "Stress Benchmark (\(pageCount)p · \(nodeCount)n)"
            let outPDFPath = cmd.flag("out-pdf").map(MarginCLIPaths.expand)
                ?? mediaDir.appendingPathComponent("stress_\(pageCount)p.pdf").path
            let pdfURL = URL(fileURLWithPath: outPDFPath)

            let t0 = DispatchTime.now().uptimeNanoseconds
            try MarginCLIStressGenerator.generateAcademicPDF(pageCount: pageCount, outputURL: pdfURL)
            let pdfMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0

            let docID = UUID().uuidString
            let meta = try MarginCLIDocInspector.inspectDocument(
                at: pdfURL,
                docID: docID,
                mediaDir: mediaDir,
                extractPageTextsLimit: pageCount
            )
            let doc = MarginDocument(
                id: docID,
                title: title,
                filePath: pdfURL.path,
                coverImagePath: meta.coverImagePath,
                format: .pdf,
                pageCount: pageCount,
                fileSize: meta.fileSize,
                tags: ["benchmark", "stress"]
            )
            let ss = StudySet(
                title: title,
                documentIDs: [doc.id],
                activeDocumentID: doc.id,
                layoutStyle: .treeRight,
                tags: ["benchmark", "120hz"]
            )

            let t1 = DispatchTime.now().uptimeNanoseconds
            var nodes: [MindMapNode] = []
            nodes.reserveCapacity(nodeCount)
            let root = MindMapNode(
                studySetID: ss.id,
                parentID: nil,
                title: title,
                bodyText: "Root of \(nodeCount)-node stress graph",
                documentID: doc.id,
                pageIndex: 0,
                colorIndex: 7,
                sortOrder: 0
            )
            nodes.append(root)

            let branchCount = min(20, max(4, nodeCount / 80))
            var branchIDs: [String] = []
            for b in 0..<branchCount {
                let bNode = MindMapNode(
                    studySetID: ss.id,
                    parentID: root.id,
                    title: "Chapter \(b + 1) · Domain Cluster",
                    bodyText: "定理与核心概念集群 #\(b + 1)",
                    documentID: doc.id,
                    pageIndex: min(pageCount - 1, b * (pageCount / branchCount)),
                    tags: ["ch\(b + 1)"],
                    colorIndex: b % 16,
                    sortOrder: b
                )
                nodes.append(bNode)
                branchIDs.append(bNode.id)
            }

            while nodes.count < nodeCount {
                let idx = nodes.count
                let branchIdx = idx % branchIDs.count
                let parentID = (idx < branchCount * 6) ? branchIDs[branchIdx] : nodes[max(1, idx - branchCount)].id
                let pIdx = idx % pageCount
                let hasCloze = (idx % 5 == 0)
                let body = hasCloze
                    ? "Key theorem #\(idx): {{c1::O(log N + K)}} R-Tree viewport culling on page \(pIdx + 1)."
                    : "Excerpt synthesis #\(idx) from Chapter \(branchIdx + 1) page \(pIdx + 1) with formula S'_r."
                var comments: [CommentBlock] = []
                if idx % 7 == 0 {
                    comments.append(CommentBlock(kind: .latex, content: "\\frac{\\partial R}{\\partial t} = -0.5 \\cdot \\frac{19}{81 S}"))
                }
                nodes.append(
                    MindMapNode(
                        studySetID: ss.id,
                        parentID: parentID,
                        title: "Concept Card #\(idx)",
                        bodyText: body,
                        documentID: doc.id,
                        pageIndex: pIdx,
                        highlightRect: CodableRect(x: 48, y: Double(340 + (idx % 6) * 48), width: 420, height: 28),
                        comments: comments,
                        tags: idx % 4 == 0 ? ["core", "formula"] : ["ch\(branchIdx + 1)"],
                        colorIndex: idx % 16,
                        sortOrder: idx
                    )
                )
            }

            let laidOutNodes = MindMapEngineServices.computeLayout(style: .treeRight, nodes: nodes)

            var frames: [MindMapFrame] = []
            for b in 0..<min(8, branchIDs.count) {
                let bID = branchIDs[b]
                let group = laidOutNodes.filter { $0.id == bID || $0.parentID == bID }
                if let first = group.first {
                    let rect = group.dropFirst().reduce(first.frameRect) { $0.union($1.frameRect) }.insetBy(dx: -20, dy: -24)
                    frames.append(MindMapFrame(studySetID: ss.id, title: "Cluster Frame #\(b + 1)", nodeIDs: group.map(\.id), rect: CodableRect(rect), colorIndex: b % 16))
                }
            }

            var links: [CrossLink] = []
            for k in 0..<min(24, laidOutNodes.count / 20) {
                let sIdx = min(laidOutNodes.count - 1, k * 15 + 2)
                let tIdx = min(laidOutNodes.count - 1, k * 15 + 9)
                if sIdx != tIdx {
                    links.append(CrossLink(studySetID: ss.id, sourceNodeID: laidOutNodes[sIdx].id, targetNodeID: laidOutNodes[tIdx].id, label: "Cross-Ref #\(k + 1)", colorIndex: k % 16))
                }
            }

            try db.inTransaction {
                try db.upsertDocument(doc)
                for (pIdx, text) in meta.pageTexts {
                    try db.upsertDocumentPageText(documentID: doc.id, documentTitle: doc.title, pageIndex: pIdx, rawText: text)
                }
                try db.upsertStudySet(ss)
                for n in laidOutNodes { try db.upsertNode(n) }
                for f in frames { try db.upsertFrame(f) }
                for l in links { try db.upsertCrossLink(l) }
            }
            let cards = try ReviewEngineServices.generateFlashcards(studySetID: ss.id, deckName: ss.title, database: db)
            let dbMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000_000.0

            struct SeedStressResult: Codable {
                let documentID: String
                let pdfPath: String
                let pageCount: Int
                let studySetID: String
                let nodeCount: Int
                let frameCount: Int
                let crossLinkCount: Int
                let flashcardCount: Int
                let pdfGenerationMs: Double
                let sqliteCommitMs: Double
                let timingScopes: [String: String]
            }
            let res = SeedStressResult(
                documentID: doc.id,
                pdfPath: pdfURL.path,
                pageCount: pageCount,
                studySetID: ss.id,
                nodeCount: laidOutNodes.count,
                frameCount: frames.count,
                crossLinkCount: links.count,
                flashcardCount: cards.count,
                pdfGenerationMs: pdfMs,
                sqliteCommitMs: dbMs,
                timingScopes: [
                    "pdfGenerationMs": "One PDF generation call; document inspection and text extraction are excluded.",
                    "sqliteCommitMs": "Legacy field name: node generation, layout, frame/link generation, database writes, and flashcard generation combined. This is not isolated SQLite commit latency."
                ]
            )
            try fmt.emitObject(
                res,
                quietId: ss.id,
                title: "Seeded High-Load Stress Dataset",
                fields: [
                    ("StudySet ID", res.studySetID),
                    ("Document ID", "\(res.documentID) (\(res.pageCount) pages)"),
                    ("PDF File", res.pdfPath),
                    ("Graph Size", "\(res.nodeCount) nodes · \(res.frameCount) frames · \(res.crossLinkCount) cross-links · \(res.flashcardCount) cards"),
                    ("PDF Gen Time", String(format: "%.1f ms", res.pdfGenerationMs)),
                    ("Dataset Build + Persist", String(format: "%.1f ms", res.sqliteCommitMs)),
                    ("Timing Scope", "Single runs; build/persist includes layout and flashcard generation, not isolated commit latency.")
                ]
            )

        case "run", "perf":
            let nodeCount = max(100, cmd.intFlag("nodes") ?? 2000)
            let queryRuns = max(5, cmd.intFlag("queries") ?? 30)

            var syntheticNodes: [MindMapNode] = []
            syntheticNodes.reserveCapacity(nodeCount)
            let rootID = UUID().uuidString
            syntheticNodes.append(MindMapNode(id: rootID, studySetID: "bench", parentID: nil, title: "Root"))
            for i in 1..<nodeCount {
                let pid = i <= 16 ? rootID : syntheticNodes[i / 4].id
                syntheticNodes.append(MindMapNode(studySetID: "bench", parentID: pid, title: "Node \(i)", sortOrder: i))
            }
            let tLayout0 = DispatchTime.now().uptimeNanoseconds
            let positioned = MindMapEngineServices.computeLayout(style: .treeRight, nodes: syntheticNodes)
            let layoutMs = Double(DispatchTime.now().uptimeNanoseconds - tLayout0) / 1_000_000.0

            let viewport = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let rtreeEntries = positioned.enumerated().map { idx, n in
                RTreeSpatialIndex<String>.Entry(id: n.id, rect: n.frameRect, zIndex: idx)
            }
            let rtree = RTreeSpatialIndex<String>(entries: rtreeEntries)
            let tCull0 = DispatchTime.now().uptimeNanoseconds
            var visibleCount = 0
            for _ in 0..<120 {
                var frameHits = 0
                rtree.forEach(intersecting: viewport) { _ in frameHits += 1 }
                visibleCount = frameHits
            }
            let cullPerFrameMs = (Double(DispatchTime.now().uptimeNanoseconds - tCull0) / 1_000_000.0) / 120.0

            var ftsSamplesMs: [Double] = []
            let terms = ["Theorem", "R-Tree", "FSRS", "Chapter", "精读"]
            for i in 0..<queryRuns {
                let q = terms[i % terms.count]
                let s0 = DispatchTime.now().uptimeNanoseconds
                _ = db.searchFTS(query: q, limit: 50)
                ftsSamplesMs.append(Double(DispatchTime.now().uptimeNanoseconds - s0) / 1_000_000.0)
            }
            ftsSamplesMs.sort()
            // queryRuns >= 5 guarantees real, nonempty samples. Use one documented
            // nearest-rank definition for both percentiles, including exact ranks.
            let ftsP50 = ftsSamplesMs[Int(ceil(Double(ftsSamplesMs.count) * 0.50)) - 1]
            let ftsP95 = ftsSamplesMs[Int(ceil(Double(ftsSamplesMs.count) * 0.95)) - 1]

            let sampleCard = Flashcard(studySetID: "bench", frontTitle: "Q", frontPrompt: "Q", backContent: "A")
            let tFSRS0 = DispatchTime.now().uptimeNanoseconds
            for i in 0..<1000 {
                let rating = ReviewRating(rawValue: (i % 4) + 1) ?? .good
                _ = ReviewEngineServices.scheduleReview(card: sampleCard, rating: rating, algorithm: .fsrs)
            }
            let fsrs1000Ms = Double(DispatchTime.now().uptimeNanoseconds - tFSRS0) / 1_000_000.0

            let passesComponentThresholds = cullPerFrameMs < 8.33 && ftsP50 < 10.0
            struct BenchRunReport: Codable {
                let targetFrameBudgetMs: Double
                let nodeCount: Int
                let layoutTreeRightMs: Double
                let viewportCullPerFrameMs: Double
                let visibleNodesIn1440x900: Int
                let ftsQueryP50Ms: Double
                let ftsQueryP95Ms: Double
                let fsrs1000CardsMs: Double
                // Deprecated compatibility field: false until full-frame 120Hz is verified.
                // Component thresholds are reported independently below.
                let passes120HzBudget: Bool
                let passesComponentThresholds: Bool
                let fullFrameRenderingMeasured: Bool
                let ftsQuerySampleCount: Int
                let percentileMethod: String
                let timingScopes: [String: String]
            }
            let report = BenchRunReport(
                targetFrameBudgetMs: 8.33,
                nodeCount: nodeCount,
                layoutTreeRightMs: layoutMs,
                viewportCullPerFrameMs: cullPerFrameMs,
                visibleNodesIn1440x900: visibleCount,
                ftsQueryP50Ms: ftsP50,
                ftsQueryP95Ms: ftsP95,
                fsrs1000CardsMs: fsrs1000Ms,
                passes120HzBudget: false,
                passesComponentThresholds: passesComponentThresholds,
                fullFrameRenderingMeasured: false,
                ftsQuerySampleCount: ftsSamplesMs.count,
                percentileMethod: "nearest-rank: ceil(p * sampleCount), using one-based ranks",
                timingScopes: [
                    "layoutTreeRightMs": "One computeLayout call over synthetic nodes; includes any internal service/cache behavior, not rendering.",
                    "viewportCullPerFrameMs": "Legacy field name: mean of 120 RTree queries at one fixed viewport. Excludes index construction, drawing, compositing, and display pacing; no per-query samples or p95 are collected.",
                    "ftsQueryP50Ms/ftsQueryP95Ms": "Sequential searchFTS calls across five fixed terms in the current database. No cache reset or warmup exclusion; cache hits, misses, and corpus size are not instrumented.",
                    "fsrs1000CardsMs": "Aggregate of 1,000 scheduling calls using the same starting card; no per-call samples or p95 are collected.",
                    "passes120HzBudget": "Deprecated: false means full-frame 120Hz is unverified, not a measured frame-budget failure. Component thresholds are reported separately.",
                    "unmeasured": "Full-frame latency/FPS, layout p95, isolated cache latency, PDF tile rendering, GPU/compositor work, and display pacing."
                ]
            )
            try fmt.emitObject(
                report,
                quietId: report.passesComponentThresholds ? "PASS" : "WARN",
                title: "Aexus MarginReader Component Benchmark Report",
                fields: [
                    ("120Hz Reference Budget", "8.33 ms; full-frame rendering not measured"),
                    ("Layout (\(nodeCount) nodes)", String(format: "%.3f ms (one service call)", report.layoutTreeRightMs)),
                    ("Viewport Query Mean", String(format: "%.4f ms (120 queries, %d visible)", report.viewportCullPerFrameMs, report.visibleNodesIn1440x900)),
                    ("FTS Search Calls", String(format: "p50 = %.3f ms · p95 = %.3f ms (%d samples)", report.ftsQueryP50Ms, report.ftsQueryP95Ms, report.ftsQuerySampleCount)),
                    ("Percentiles", report.percentileMethod),
                    ("Cache Scope", "Included service/cache behavior; cache hits, misses, and isolated latency are not measured."),
                    ("FSRS v5 (1,000 ratings)", String(format: "%.3f ms (aggregate)", report.fsrs1000CardsMs)),
                    ("Verdict", report.passesComponentThresholds ? "COMPONENT THRESHOLDS PASS; full-frame 120Hz not measured" : "COMPONENT THRESHOLDS WARN; full-frame 120Hz not measured")
                ]
            )

        default:
            throw MarginCLIError.usage("Unknown 'bench' subcommand '\(sub)'. Expected: seed-stress | run | render")
        }
    }

    private static func notifyLiveWorkspace(db: MarginDatabase, socketPath: String) {
        db.postDarwinChangedNotification()
        _ = MarginIPCClient.send(IPCRequest(action: .reloadDatabase), socketPath: socketPath, timeoutMs: 220)
    }

    private static func parseFlashcardState(_ raw: String) -> FlashcardState? {
        switch raw.lowercased() {
        case "0", "new", "新卡片": return .new
        case "1", "learning", "learn", "学习中": return .learning
        case "2", "review", "rev", "复习": return .review
        case "3", "relearning", "relearn", "重学中": return .relearning
        default: return nil
        }
    }

    private static func parseQuestionMode(_ raw: String) -> FlashcardQuestionMode? {
        if let exact = FlashcardQuestionMode(rawValue: raw) { return exact }
        switch raw.lowercased() {
        case "cloze", "fill": return .cloze
        case "titletocontent", "title-to-content", "title": return .titleToContent
        case "excerpttocomment", "excerpt-to-comment", "comment": return .excerptToComment
        case "frontback", "front-back", "basic", "qa": return .frontBack
        default: return nil
        }
    }

    private static func emitExportSummary(
        format: String,
        path: String,
        detail: String,
        itemCount: Int? = nil,
        studySetID: String? = nil,
        studySetTitle: String? = nil,
        fmt: MarginCLIFormatter
    ) throws {
        struct ExportSummary: Codable {
            let format: String
            let outputPath: String
            let sizeBytes: Int64
            let detail: String
            let itemCount: Int?
            let studySetID: String?
            let studySetTitle: String?
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let summary = ExportSummary(
            format: format,
            outputPath: path,
            sizeBytes: size,
            detail: detail,
            itemCount: itemCount,
            studySetID: studySetID,
            studySetTitle: studySetTitle
        )
        var fields: [(String, String)] = [
            ("Format", format),
            ("Detail", detail)
        ]
        if let itemCount {
            fields.append(("Items", "\(itemCount)"))
        }
        fields.append(("Size", "\(size) bytes"))
        fields.append(("Output", path))
        try fmt.emitObject(
            summary,
            quietId: path,
            title: "Exported \(format.uppercased())",
            fields: fields
        )
    }

    private static func throwForFailedIPC(_ resp: IPCResponse) throws {
        guard !resp.ok else { return }
        let lower = resp.message.lowercased()
        if lower.contains("not found") ||
           lower.contains("does not belong") ||
           lower.contains("not mounted") ||
           lower.contains("no mounted") ||
           lower.contains("no active document") ||
           lower.contains("no active studyset") {
            throw MarginCLIError.notFound(resp.message)
        }
        if lower.contains("missing ") || lower.contains("invalid ") || lower.contains("unknown ") {
            throw MarginCLIError.invalidInput(resp.message)
        }
        throw MarginCLIError.executionFailed(resp.message)
    }

    static func emitIPCResponse(_ resp: IPCResponse, socketPath: String, fmt: MarginCLIFormatter) throws {
        try throwForFailedIPC(resp)
        var readerFields: [(String, String)] = []
        if let readerState = resp.readerState {
            let data = try JSONEncoder().encode(readerState)
            if let state = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                readerFields = state.keys.sorted().map { ("Reader · " + $0, String(describing: state[$0]!)) }
            }
        }
        let routeLabel = resp.activeRoute.map { route -> String in
            switch route {
            case .library(let section): return "library (\(section.rawValue))"
            case .documentReader(let documentID): return "document-reader (\(documentID))"
            case .studySet(let studySetID): return "study-set (\(studySetID))"
            case .reviewDeck(let deckID): return "review-deck (\(deckID))"
            }
        } ?? "unknown"
        try fmt.emitObject(
            resp,
            quietId: resp.ok ? "ok" : "error",
            title: resp.pid > 0 ? "Live GUI IPC Response (PID \(resp.pid))" : "Workspace State (GUI Offline)",
            fields: [
                ("OK", "\(resp.ok)"),
                ("Message", resp.message),
                ("Socket", socketPath),
                ("Active Route", routeLabel),
                ("Library Section", resp.activeWorkspaceMode ?? "—"),
                ("MindMap Visible", resp.isMindMapVisible.map { "\($0)" } ?? "unknown"),
                ("Review Deck", resp.activeReviewDeckID ?? "—"),
                ("Reader Tabs", resp.openReaderDocumentIDs.map { $0.isEmpty ? "none" : $0.joined(separator: ", ") } ?? "unknown"),
                ("Active StudySet", resp.activeStudySetTitle.map { "\($0) (\(resp.activeStudySetID ?? ""))" } ?? (resp.activeStudySetID ?? "—")),
                ("Active Document", resp.activeDocumentID.map { "\($0) (P.\((resp.activePageIndex ?? 0) + 1))" } ?? "—"),
                ("Focused Node", resp.focusedNodeID ?? "—"),
                ("Active Theme", resp.activeTheme ?? "—")
            ] + readerFields
        )
    }

    private static func resolveFlashcard(idOrPrefix: String, studySetID: String? = nil, in db: MarginDatabase) -> Flashcard? {
        if let studySetID {
            if let exact = db.getFlashcard(id: idOrPrefix), exact.studySetID == studySetID {
                return exact
            }
            return db.listFlashcards(studySetID: studySetID).first {
                $0.id == idOrPrefix || $0.id.hasPrefix(idOrPrefix) || $0.frontTitle == idOrPrefix
            }
        }
        if let exact = db.getFlashcard(id: idOrPrefix) { return exact }
        return db.listFlashcards().first { $0.id.hasPrefix(idOrPrefix) || $0.frontTitle == idOrPrefix }
    }

    private static func parseThemePreset(_ raw: String) -> ThemePreset? {
        if let exact = ThemePreset(rawValue: raw) { return exact }
        switch raw.lowercased() {
        case "light", "lightwhite", "white", "paper", "default": return .lightWhite
        case "dark", "darkblack", "black", "night": return .darkBlack
        case "gray", "softgray", "grey": return .softGray
        case "sepia", "warmparchment", "parchment", "warm": return .warmParchment
        case "green", "eyecaregreen", "eyecare": return .eyeCareGreen
        default: return nil
        }
    }

    private static func parseViewMode(_ raw: String) -> StudyViewMode? {
        if let exact = StudyViewMode(rawValue: raw) { return exact }
        switch raw.lowercased() {
        case "split", "splitdocandmindmap", "both", "leftright", "rightleft", "topbottom": return .splitDocAndMindMap
        case "doc", "doconly", "reader", "readeronly": return .docOnly
        case "map", "mindmap", "mindmaponly": return .mindMapOnly
        case "docoutline", "splitdocandoutline": return .splitDocAndOutline
        case "outline", "outlineonly": return .outlineOnly
        case "review", "reviewmode", "flashcards", "flashcardreview", "srs": return .reviewMode
        default: return nil
        }
    }

    private static func parseSplitOrientation(_ raw: String) -> SplitOrientation? {
        if let exact = SplitOrientation(rawValue: raw) { return exact }
        switch raw.lowercased() {
        case "leftright", "leftdocrightmap", "lr", "horizontal": return .leftDocRightMap
        case "rightleft", "leftmaprightdoc", "rl": return .leftMapRightDoc
        case "topbottom", "topdocbottommap", "tb", "vertical": return .topDocBottomMap
        case "bottomtop", "topmapbottomdoc", "bt": return .topMapBottomDoc
        default: return nil
        }
    }
}
