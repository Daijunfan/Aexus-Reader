import Foundation
import MarginCore

// MARK: - FSRS v5 & SM-2 Parameters

/// Empirically calibrated 19-weight parameter set for the Free Spaced Repetition Scheduler (FSRS v5).
public struct FSRSv5Parameters: Codable, Equatable, Hashable, Sendable {
    public static let defaultWeights: [Double] = [
        0.40255,  // w0: initial stability S0(Again)
        1.18385,  // w1: initial stability S0(Hard)
        3.17300,  // w2: initial stability S0(Good)
        15.69105, // w3: initial stability S0(Easy)
        7.19490,  // w4: initial difficulty D0 base
        0.53450,  // w5: initial difficulty exponent
        1.46040,  // w6: difficulty delta weight
        0.00460,  // w7: mean reversion weight toward D0(Easy)
        1.54575,  // w8: recall stability growth exponent
        0.11920,  // w9: stability saturation power
        1.01925,  // w10: retrievability gain factor
        1.93950,  // w11: post-lapse stability base
        0.11000,  // w12: post-lapse difficulty power
        0.29605,  // w13: post-lapse stability power
        2.26980,  // w14: post-lapse retrievability factor
        0.23150,  // w15: Hard recall penalty (< 1)
        2.98980,  // w16: Easy recall bonus (> 1)
        0.51655,  // w17: short-term stability weight
        0.66210   // w18: short-term grade offset
    ]

    public var weights: [Double]
    public var desiredRetention: Double
    public var maximumIntervalDays: Double
    public var enableFuzz: Bool

    public init(
        weights: [Double] = FSRSv5Parameters.defaultWeights,
        desiredRetention: Double = 0.90,
        maximumIntervalDays: Double = 36500.0,
        enableFuzz: Bool = false
    ) {
        if weights.count >= 19 {
            self.weights = Array(weights.prefix(19))
        } else if weights.count >= 17 {
            self.weights = Array(weights.prefix(17)) + [0.51655, 0.66210]
        } else {
            self.weights = Self.defaultWeights
        }
        self.desiredRetention = min(0.97, max(0.70, desiredRetention.isFinite ? desiredRetention : 0.90))
        self.maximumIntervalDays = max(1.0, maximumIntervalDays.isFinite ? maximumIntervalDays : 36500.0)
        self.enableFuzz = enableFuzz
    }
}

/// Classic SuperMemo SM-2 configuration parameters.
public struct SM2Parameters: Codable, Equatable, Hashable, Sendable {
    public var initialEaseFactor: Double
    public var minimumEaseFactor: Double
    public var graduatingIntervalDays: Double
    public var easyIntervalDays: Double
    public var maximumIntervalDays: Double

    public init(
        initialEaseFactor: Double = 2.5,
        minimumEaseFactor: Double = 1.3,
        graduatingIntervalDays: Double = 1.0,
        easyIntervalDays: Double = 4.0,
        maximumIntervalDays: Double = 36500.0
    ) {
        self.initialEaseFactor = max(1.3, initialEaseFactor)
        self.minimumEaseFactor = max(1.3, minimumEaseFactor)
        self.graduatingIntervalDays = max(1.0, graduatingIntervalDays)
        self.easyIntervalDays = max(1.0, easyIntervalDays)
        self.maximumIntervalDays = max(1.0, maximumIntervalDays)
    }
}

// MARK: - Schedule Outcome & Four-Grade Preview

/// Real-time preview and scheduling outcome for a single `ReviewRating` (`Again / Hard / Good / Easy`).
public struct ReviewSchedulePreview: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: Int { rating.rawValue }
    public let rating: ReviewRating
    public let algorithm: ReviewAlgorithm
    public let updatedCard: Flashcard
    public let reviewLog: ReviewLog
    public let intervalSeconds: TimeInterval
    public let scheduledDays: Double
    public let formattedInterval: String
    public let compactEnglishInterval: String
    public let retrievabilityBefore: Double
    public let predictedRetrievabilityAtDue: Double

    public init(
        rating: ReviewRating,
        algorithm: ReviewAlgorithm,
        updatedCard: Flashcard,
        reviewLog: ReviewLog,
        intervalSeconds: TimeInterval,
        scheduledDays: Double,
        formattedInterval: String,
        compactEnglishInterval: String,
        retrievabilityBefore: Double,
        predictedRetrievabilityAtDue: Double
    ) {
        self.rating = rating
        self.algorithm = algorithm
        self.updatedCard = updatedCard
        self.reviewLog = reviewLog
        self.intervalSeconds = intervalSeconds
        self.scheduledDays = scheduledDays
        self.formattedInterval = formattedInterval
        self.compactEnglishInterval = compactEnglishInterval
        self.retrievabilityBefore = retrievabilityBefore
        self.predictedRetrievabilityAtDue = predictedRetrievabilityAtDue
    }
}

/// A stale review undo leaves both the current card and review history unchanged.
public enum ReviewUndoError: Error, LocalizedError, Equatable, Sendable {
    case invalidSnapshot
    case cardUnavailable
    case cardChanged
    case logUnavailable
    case logChanged

    public var errorDescription: String? {
        switch self {
        case .invalidSnapshot:
            return "评分撤销快照不一致，卡片与复习记录未更改。"
        case .cardUnavailable:
            return "该卡片已不存在，无法撤销旧评分。"
        case .cardChanged:
            return "该卡片已更新或再次评分，无法撤销旧评分。"
        case .logUnavailable:
            return "该评分记录已不存在，无法重复撤销。"
        case .logChanged:
            return "该评分记录已更改，无法撤销旧评分。"
        }
    }
}

/// Reversible snapshot allowing instant `⌘Z` undo of any graded review step in both memory and SQLite.
public struct ReviewUndoSnapshot: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let previousCard: Flashcard
    public let updatedCard: Flashcard
    public let insertedLog: ReviewLog

    public init(
        id: String = UUID().uuidString,
        previousCard: Flashcard,
        updatedCard: Flashcard,
        insertedLog: ReviewLog
    ) {
        self.id = id
        self.previousCard = previousCard
        self.updatedCard = updatedCard
        self.insertedLog = insertedLog
    }
}

// MARK: - Unified FSRS v5 + SM-2 Spaced Repetition Scheduler

public typealias ReviewSchedulerEngine = FSRSv5Scheduler

public struct FSRSv5Scheduler: Equatable, Sendable {
    /// FSRS-5 power-law forgetting curve constants (`R(S, S) = 0.90`).
    private static let fsrsDecay: Double = -0.5
    private static let fsrsFactor: Double = 19.0 / 81.0 // pow(0.9, 1.0 / -0.5) - 1.0

    public static let settingsAlgorithmKey = "review_algorithm"
    public static let legacySettingsAlgorithmKey = "review.algorithm"
    public static let settingsDesiredRetentionKey = "review.fsrs.desiredRetention"

    public var algorithm: ReviewAlgorithm
    public var fsrsParameters: FSRSv5Parameters
    public var sm2Parameters: SM2Parameters

    public static let standard = FSRSv5Scheduler()

    public init(
        algorithm: ReviewAlgorithm = .fsrs,
        fsrsParameters: FSRSv5Parameters = FSRSv5Parameters(),
        sm2Parameters: SM2Parameters = SM2Parameters()
    ) {
        self.algorithm = algorithm
        self.fsrsParameters = fsrsParameters
        self.sm2Parameters = sm2Parameters
    }

    /// Loads persisted scheduler configuration from `MarginDatabase` (`app_kv`).
    public static func load(from database: MarginDatabase) -> FSRSv5Scheduler {
        let algoRaw = database.getSetting(forKey: settingsAlgorithmKey)
            ?? database.getSetting(forKey: legacySettingsAlgorithmKey)
        let algo = algoRaw.flatMap(ReviewAlgorithm.init(rawValue:)) ?? .fsrs
        let retentionRaw = database.getSetting(forKey: settingsDesiredRetentionKey).flatMap(Double.init)
        let params = FSRSv5Parameters(desiredRetention: retentionRaw ?? 0.90)
        return FSRSv5Scheduler(algorithm: algo, fsrsParameters: params)
    }

    /// Persists scheduler configuration to `MarginDatabase` (`app_kv`).
    public func saveSettings(to database: MarginDatabase) {
        database.setSetting(algorithm.rawValue, forKey: Self.settingsAlgorithmKey)
        database.setSetting(algorithm.rawValue, forKey: Self.legacySettingsAlgorithmKey)
        database.setSetting(String(format: "%.3f", fsrsParameters.desiredRetention), forKey: Self.settingsDesiredRetentionKey)
    }

    // MARK: - FSRS v5 Mathematical Core

    /// Power-law forgetting curve: `R(t, S) = (1 + (19/81) * t / S)^(-0.5)`.
    public func retrievability(stability: Double, elapsedDays: Double) -> Double {
        guard stability > 0 else { return 0.0 }
        let t = max(0.0, elapsedDays)
        if t == 0 { return 1.0 }
        let r = pow(1.0 + Self.fsrsFactor * (t / stability), Self.fsrsDecay)
        return min(1.0, max(0.0, r.isFinite ? r : 0.0))
    }

    /// Current memory retrievability `R in [0, 1]` of `card` at `now`.
    public func retrievability(of card: Flashcard, at now: Date = Date()) -> Double {
        let effectiveStability: Double = {
            if card.stability > 0 { return card.stability }
            if card.sm2Interval > 0 { return card.sm2Interval }
            return 0.0
        }()
        guard card.state != .new, effectiveStability > 0 else { return 0.0 }
        let refDate = card.lastReviewedAt ?? card.createdAt
        let elapsed = max(0.0, now.timeIntervalSince(refDate) / 86_400.0)
        return retrievability(stability: effectiveStability, elapsedDays: elapsed)
    }

    /// Initial stability `S_0(G)` on first review (`G in 1...4`).
    public func initialStability(for rating: ReviewRating) -> Double {
        let idx = max(0, min(3, rating.rawValue - 1))
        return max(0.01, fsrsParameters.weights[idx])
    }

    /// FSRS-5 initial difficulty `D_0(G) = clamp(w4 - exp(w5 * (G - 1)) + 1, 1, 10)`.
    public func initialDifficulty(for rating: ReviewRating) -> Double {
        let w = fsrsParameters.weights
        let g = Double(rating.rawValue)
        let raw = w[4] - exp(w[5] * (g - 1.0)) + 1.0
        return Self.clampDifficulty(raw)
    }

    /// FSRS-5 damped difficulty update with mean reversion toward `D_0(Easy)`.
    public func nextDifficulty(current d: Double, rating: ReviewRating) -> Double {
        let w = fsrsParameters.weights
        let g = Double(rating.rawValue)
        let clampedD = Self.clampDifficulty(d)
        let deltaD = -w[6] * (g - 3.0)
        let damped = clampedD + deltaD * ((10.0 - clampedD) / 9.0)
        let targetEasy = initialDifficulty(for: .easy)
        let reverted = w[7] * targetEasy + (1.0 - w[7]) * damped
        return Self.clampDifficulty(reverted)
    }

    /// FSRS-5 short-term / same-day stability `S'_short(S, G) = S * exp(w17 * (G - 3 + w18))`.
    public func nextShortTermStability(current s: Double, rating: ReviewRating) -> Double {
        let w = fsrsParameters.weights
        let g = Double(rating.rawValue)
        let baseS = max(0.01, s)
        let next = baseS * exp(w[17] * (g - 3.0 + w[18]))
        return max(0.01, next.isFinite ? next : baseS)
    }

    /// FSRS-5 recall stability `S'_r(D, S, R, G)` for `Hard`, `Good`, `Easy`.
    public func nextRecallStability(
        difficulty d: Double,
        stability s: Double,
        retrievability r: Double,
        rating: ReviewRating
    ) -> Double {
        let w = fsrsParameters.weights
        let baseS = max(0.01, s)
        let clampedD = Self.clampDifficulty(d)
        let clampedR = min(1.0, max(0.0, r))
        let hardPenalty = (rating == .hard) ? w[15] : 1.0
        let easyBonus = (rating == .easy) ? w[16] : 1.0

        let growth = exp(w[8])
            * (11.0 - clampedD)
            * pow(baseS, -w[9])
            * (exp(w[10] * (1.0 - clampedR)) - 1.0)
            * hardPenalty
            * easyBonus
        let next = baseS * (1.0 + max(0.0, growth))
        return max(0.01, next.isFinite ? next : baseS)
    }

    /// FSRS-5 post-lapse stability `S'_f(D, S, R)` when a `.review` card is rated `Again`.
    public func nextForgetStability(
        difficulty d: Double,
        stability s: Double,
        retrievability r: Double
    ) -> Double {
        let w = fsrsParameters.weights
        let baseS = max(0.01, s)
        let clampedD = Self.clampDifficulty(d)
        let clampedR = min(1.0, max(0.0, r))

        let raw = w[11]
            * pow(clampedD, -w[12])
            * (pow(baseS + 1.0, w[13]) - 1.0)
            * exp(w[14] * (1.0 - clampedR))
        let capped = min(baseS, max(0.01, raw))
        return capped.isFinite ? capped : max(0.01, baseS * 0.25)
    }

    /// Converts stability `S` into next interval in days for `desiredRetention`.
    public func nextIntervalDays(forStability s: Double, cardSeed: String = "") -> Double {
        guard s > 0 else { return 1.0 }
        let raw = (s / Self.fsrsFactor) * (pow(fsrsParameters.desiredRetention, 1.0 / Self.fsrsDecay) - 1.0)
        var days = min(fsrsParameters.maximumIntervalDays, max(1.0, raw.rounded()))
        if fsrsParameters.enableFuzz && days >= 4.0 {
            let hashVal = cardSeed.utf8.reduce(UInt64(5381)) { ($0 &<< 5) &+ $0 &+ UInt64($1) }
            let unit = Double(hashVal % 1000) / 1000.0
            let fuzzFactor = 0.95 + 0.10 * unit
            days = min(fsrsParameters.maximumIntervalDays, max(1.0, (days * fuzzFactor).rounded()))
        }
        return days
    }

    // MARK: - Scheduling Dispatch (FSRS v5 & Classic SM-2)

    /// Computes scheduling outcome for `card` rated with `rating` at `now` (pure, side-effect-free).
    public func schedule(
        card: Flashcard,
        rating: ReviewRating,
        algorithm overrideAlgorithm: ReviewAlgorithm? = nil,
        durationMs: Int = 1500,
        now: Date = Date()
    ) -> ReviewSchedulePreview {
        let activeAlgo = overrideAlgorithm ?? algorithm
        if let provider = MarginProviders.reviewSchedulers.provider(for: activeAlgo.rawValue)
            ?? MarginProviders.reviewSchedulers.provider(for: "default") {
            let result = provider.scheduleReview(
                card: card,
                rating: rating,
                algorithm: activeAlgo,
                now: now,
                desiredRetention: fsrsParameters.desiredRetention
            )
            var log = result.log
            log.durationMs = max(100, durationMs)
            let intervalSeconds = max(0, result.updatedCard.dueAt.timeIntervalSince(now))
            return ReviewSchedulePreview(
                rating: rating,
                algorithm: activeAlgo,
                updatedCard: result.updatedCard,
                reviewLog: log,
                intervalSeconds: intervalSeconds,
                scheduledDays: result.updatedCard.scheduledDays,
                formattedInterval: Self.formatIntervalChinese(seconds: intervalSeconds),
                compactEnglishInterval: Self.formatIntervalCompact(seconds: intervalSeconds),
                retrievabilityBefore: retrievability(of: card, at: now),
                predictedRetrievabilityAtDue: retrievability(
                    stability: result.updatedCard.stability,
                    elapsedDays: intervalSeconds / 86_400.0
                )
            )
        }
        return scheduleBuiltin(
            card: card, rating: rating, algorithm: activeAlgo,
            durationMs: durationMs, now: now
        )
    }

    /// Runs the canonical algorithms without consulting plugins.
    /// Providers use this entry point for a fallback without recursively invoking themselves.
    public func scheduleBuiltin(
        card: Flashcard,
        rating: ReviewRating,
        algorithm overrideAlgorithm: ReviewAlgorithm? = nil,
        durationMs: Int = 1500,
        now: Date = Date()
    ) -> ReviewSchedulePreview {
        let activeAlgo = overrideAlgorithm ?? algorithm
        switch activeAlgo {
        case .fsrs:
            return scheduleFSRS(card: card, rating: rating, durationMs: durationMs, now: now)
        case .sm2:
            return scheduleSM2(card: card, rating: rating, durationMs: durationMs, now: now)
        }
    }

    /// Returns all 4 grade previews (`Again`, `Hard`, `Good`, `Easy`) for instant button interval labels.
    public func previewAllRatings(
        for card: Flashcard,
        algorithm overrideAlgorithm: ReviewAlgorithm? = nil,
        now: Date = Date()
    ) -> [ReviewSchedulePreview] {
        ReviewRating.allCases.map { rating in
            schedule(card: card, rating: rating, algorithm: overrideAlgorithm, now: now)
        }
    }

    /// Atomically persists a review rating (`Flashcard` update + `ReviewLog` insert) to `MarginDatabase`.
    @discardableResult
    public func applyReview(
        card: Flashcard,
        rating: ReviewRating,
        algorithm overrideAlgorithm: ReviewAlgorithm? = nil,
        durationMs: Int = 1500,
        now: Date = Date(),
        in database: MarginDatabase
    ) throws -> (preview: ReviewSchedulePreview, undo: ReviewUndoSnapshot) {
        let preview = schedule(
            card: card,
            rating: rating,
            algorithm: overrideAlgorithm,
            durationMs: durationMs,
            now: now
        )
        try database.inTransaction {
            try database.upsertFlashcard(preview.updatedCard)
            try database.insertReviewLog(preview.reviewLog)
        }
        let undo = ReviewUndoSnapshot(
            previousCard: card,
            updatedCard: preview.updatedCard,
            insertedLog: preview.reviewLog
        )
        return (preview, undo)
    }

    /// Reverts a review only while its exact post-grade card and log still exist.
    /// Validation and restoration share one writer transaction, so a refreshed,
    /// deleted, or subsequently graded card cannot be overwritten by an old undo.
    public func undoReview(_ snapshot: ReviewUndoSnapshot, in database: MarginDatabase) throws {
        try database.inTransaction {
            let cardID = snapshot.updatedCard.id
            guard !cardID.isEmpty, !snapshot.insertedLog.id.isEmpty,
                  snapshot.previousCard.id == cardID,
                  snapshot.insertedLog.cardID == cardID,
                  snapshot.previousCard.studySetID == snapshot.updatedCard.studySetID,
                  snapshot.insertedLog.studySetID == snapshot.updatedCard.studySetID else {
                throw ReviewUndoError.invalidSnapshot
            }
            guard let currentCard = database.getFlashcard(id: cardID) else {
                throw ReviewUndoError.cardUnavailable
            }
            guard try Self.matchesPersistedReviewValue(currentCard, expected: snapshot.updatedCard) else {
                throw ReviewUndoError.cardChanged
            }
            guard let currentLog = database.listReviewLogs(studySetID: snapshot.insertedLog.studySetID)
                .first(where: { $0.id == snapshot.insertedLog.id }) else {
                throw ReviewUndoError.logUnavailable
            }
            guard try Self.matchesPersistedReviewValue(currentLog, expected: snapshot.insertedLog) else {
                throw ReviewUndoError.logChanged
            }

            let escapedLogID = snapshot.insertedLog.id.replacingOccurrences(of: "'", with: "''")
            try database.upsertFlashcard(snapshot.previousCard)
            try database.executeRaw("DELETE FROM review_logs WHERE id = '\(escapedLogID)';")
        }
    }

    /// Public snapshots may contain either the original schedule values or
    /// already decoded database values. Match exactly in either representation;
    /// the database's date conversion is reproduced without an epsilon that
    /// could accept a real scheduling change.
    private static func matchesPersistedReviewValue<Value: Codable & Equatable>(
        _ current: Value,
        expected: Value
    ) throws -> Bool {
        if current == expected { return true }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let encoded = try encoder.encode(expected)
        let persistedExpected = try decoder.decode(Value.self, from: encoded)
        return current == persistedExpected
    }

    // MARK: - Convenience Static Helpers for CLI & Facade

    public static func dueQueue(
        studySetID: String? = nil,
        deckName: String? = nil,
        limit: Int? = nil,
        at now: Date = Date(),
        in database: MarginDatabase
    ) -> [Flashcard] {
        var cards = database.listFlashcards(studySetID: studySetID, dueOnlyAt: now)
        if let deckName, !deckName.isEmpty {
            cards = cards.filter { $0.deckName == deckName }
        }
        // Prioritize learning/relearning -> overdue review -> new cards
        cards.sort { lhs, rhs in
            let lPriority = queuePriority(for: lhs.state)
            let rPriority = queuePriority(for: rhs.state)
            if lPriority != rPriority { return lPriority < rPriority }
            return lhs.dueAt < rhs.dueAt
        }
        if let limit, limit > 0, cards.count > limit {
            return Array(cards.prefix(limit))
        }
        return cards
    }

    private static func queuePriority(for state: FlashcardState) -> Int {
        switch state {
        case .relearning: return 0
        case .learning: return 1
        case .review: return 2
        case .new: return 3
        }
    }

    @discardableResult
    public static func rateCard(
        cardID: String,
        rating: ReviewRating,
        algorithm: ReviewAlgorithm? = nil,
        desiredRetention: Double? = nil,
        durationMs: Int = 1500,
        now: Date = Date(),
        in database: MarginDatabase
    ) throws -> ReviewSchedulePreview? {
        guard let card = database.getFlashcard(id: cardID) else { return nil }
        var engine = load(from: database)
        if let retention = desiredRetention {
            engine.fsrsParameters.desiredRetention = min(0.97, max(0.70, retention))
        }
        let (preview, _) = try engine.applyReview(
            card: card,
            rating: rating,
            algorithm: algorithm,
            durationMs: durationMs,
            now: now,
            in: database
        )
        return preview
    }

    /// Returns the highest-priority due flashcard together with its 4 real-time grade interval previews (`Again / Hard / Good / Easy`).
    public static func nextDueCard(
        studySetID: String? = nil,
        deckName: String? = nil,
        at now: Date = Date(),
        in database: MarginDatabase
    ) -> (card: Flashcard, previews: [ReviewSchedulePreview])? {
        guard let top = dueQueue(
            studySetID: studySetID,
            deckName: deckName,
            limit: 1,
            at: now,
            in: database
        ).first else {
            return nil
        }
        let engine = load(from: database)
        return (top, engine.previewAllRatings(for: top, now: now))
    }

    // MARK: - FSRS v5 State Machine

    private func scheduleFSRS(
        card: Flashcard,
        rating: ReviewRating,
        durationMs: Int,
        now: Date
    ) -> ReviewSchedulePreview {
        let stateBefore = card.state
        let stabilityBefore = card.stability > 0 ? card.stability : max(0.0, card.sm2Interval)
        let difficultyBefore = Self.clampDifficulty(card.difficulty)
        let elapsedDays: Double = {
            guard let last = card.lastReviewedAt else { return 0.0 }
            return max(0.0, now.timeIntervalSince(last) / 86_400.0)
        }()
        let rBefore: Double = (stateBefore == .new || stabilityBefore <= 0)
            ? 1.0
            : retrievability(stability: stabilityBefore, elapsedDays: elapsedDays)

        var updated = card
        updated.elapsedDays = elapsedDays
        updated.reps = card.reps + 1
        updated.lastReviewedAt = now

        let intervalSeconds: TimeInterval

        switch stateBefore {
        case .new:
            let s0 = initialStability(for: rating)
            let d0 = initialDifficulty(for: rating)
            updated.stability = s0
            updated.difficulty = d0

            switch rating {
            case .again:
                updated.state = .learning
                intervalSeconds = 60.0 // 1 min
                updated.scheduledDays = intervalSeconds / 86_400.0
            case .hard:
                updated.state = .learning
                intervalSeconds = 5.0 * 60.0 // 5 min
                updated.scheduledDays = intervalSeconds / 86_400.0
            case .good:
                updated.state = .learning
                intervalSeconds = 10.0 * 60.0 // 10 min
                updated.scheduledDays = intervalSeconds / 86_400.0
            case .easy:
                let easyDays = nextIntervalDays(forStability: s0, cardSeed: "\(card.id)-\(updated.reps)")
                updated.state = .review
                updated.scheduledDays = easyDays
                intervalSeconds = easyDays * 86_400.0
            }

        case .learning, .relearning:
            let baseS = stabilityBefore > 0 ? stabilityBefore : initialStability(for: rating)
            let newD = nextDifficulty(current: difficultyBefore, rating: rating)
            let newS = nextShortTermStability(current: baseS, rating: rating)
            updated.difficulty = newD
            updated.stability = newS

            switch rating {
            case .again:
                updated.state = (stateBefore == .relearning) ? .relearning : .learning
                intervalSeconds = 60.0 // 1 min
                updated.scheduledDays = intervalSeconds / 86_400.0
            case .hard:
                updated.state = stateBefore
                intervalSeconds = 6.0 * 60.0 // 6 min
                updated.scheduledDays = intervalSeconds / 86_400.0
            case .good:
                let goodDays = max(1.0, nextIntervalDays(forStability: newS, cardSeed: "\(card.id)-\(updated.reps)"))
                updated.state = .review
                updated.scheduledDays = goodDays
                intervalSeconds = goodDays * 86_400.0
            case .easy:
                let goodDays = max(1.0, nextIntervalDays(forStability: newS, cardSeed: "\(card.id)-\(updated.reps)"))
                let easyDays = min(fsrsParameters.maximumIntervalDays, max(goodDays + 1.0, (goodDays * 1.35).rounded()))
                updated.state = .review
                updated.scheduledDays = easyDays
                intervalSeconds = easyDays * 86_400.0
            }

        case .review:
            let baseS = max(0.1, stabilityBefore)
            let newD = nextDifficulty(current: difficultyBefore, rating: rating)
            updated.difficulty = newD

            if rating == .again {
                let forgetS = nextForgetStability(difficulty: difficultyBefore, stability: baseS, retrievability: rBefore)
                updated.stability = forgetS
                updated.lapses = card.lapses + 1
                updated.state = .relearning
                intervalSeconds = 10.0 * 60.0 // 10 min relearning step
                updated.scheduledDays = intervalSeconds / 86_400.0
            } else {
                let hardS: Double
                let goodS: Double
                let easyS: Double
                if elapsedDays < 1.0 {
                    hardS = nextShortTermStability(current: baseS, rating: .hard)
                    goodS = nextShortTermStability(current: baseS, rating: .good)
                    easyS = nextShortTermStability(current: baseS, rating: .easy)
                } else {
                    hardS = nextRecallStability(difficulty: difficultyBefore, stability: baseS, retrievability: rBefore, rating: .hard)
                    goodS = nextRecallStability(difficulty: difficultyBefore, stability: baseS, retrievability: rBefore, rating: .good)
                    easyS = nextRecallStability(difficulty: difficultyBefore, stability: baseS, retrievability: rBefore, rating: .easy)
                }

                // Enforce strict monotonic ordering across Hard < Good < Easy intervals
                let hardDays = max(1.0, nextIntervalDays(forStability: hardS, cardSeed: "\(card.id)-h-\(updated.reps)"))
                let goodDays = min(fsrsParameters.maximumIntervalDays, max(hardDays + 1.0, nextIntervalDays(forStability: goodS, cardSeed: "\(card.id)-g-\(updated.reps)")))
                let easyDays = min(fsrsParameters.maximumIntervalDays, max(goodDays + 1.0, nextIntervalDays(forStability: easyS, cardSeed: "\(card.id)-e-\(updated.reps)")))

                updated.state = .review
                switch rating {
                case .hard:
                    updated.stability = hardS
                    updated.scheduledDays = hardDays
                    intervalSeconds = hardDays * 86_400.0
                case .good:
                    updated.stability = goodS
                    updated.scheduledDays = goodDays
                    intervalSeconds = goodDays * 86_400.0
                case .easy:
                    updated.stability = easyS
                    updated.scheduledDays = easyDays
                    intervalSeconds = easyDays * 86_400.0
                case .again:
                    intervalSeconds = 600.0
                }
            }
        }

        updated.sm2Interval = updated.scheduledDays
        updated.sm2EaseFactor = Self.mapDifficultyToSM2Ease(updated.difficulty)
        updated.dueAt = now.addingTimeInterval(intervalSeconds)

        let log = ReviewLog(
            cardID: card.id,
            studySetID: card.studySetID,
            rating: rating,
            algorithm: .fsrs,
            stateBefore: stateBefore,
            stabilityBefore: stabilityBefore,
            stabilityAfter: updated.stability,
            difficultyBefore: difficultyBefore,
            difficultyAfter: updated.difficulty,
            scheduledDays: updated.scheduledDays,
            durationMs: max(100, durationMs),
            reviewedAt: now
        )

        let predDueDays = intervalSeconds / 86_400.0
        let rAtDue = retrievability(stability: updated.stability, elapsedDays: predDueDays)

        return ReviewSchedulePreview(
            rating: rating,
            algorithm: .fsrs,
            updatedCard: updated,
            reviewLog: log,
            intervalSeconds: intervalSeconds,
            scheduledDays: updated.scheduledDays,
            formattedInterval: Self.formatIntervalChinese(seconds: intervalSeconds),
            compactEnglishInterval: Self.formatIntervalCompact(seconds: intervalSeconds),
            retrievabilityBefore: rBefore,
            predictedRetrievabilityAtDue: rAtDue
        )
    }

    // MARK: - Classic SM-2 State Machine

    private func scheduleSM2(
        card: Flashcard,
        rating: ReviewRating,
        durationMs: Int,
        now: Date
    ) -> ReviewSchedulePreview {
        let stateBefore = card.state
        let prevEF = max(sm2Parameters.minimumEaseFactor, card.sm2EaseFactor > 0 ? card.sm2EaseFactor : sm2Parameters.initialEaseFactor)
        let prevInterval = max(0.0, card.sm2Interval > 0 ? card.sm2Interval : card.scheduledDays)
        let stabilityBefore = card.stability > 0 ? card.stability : prevInterval
        let difficultyBefore = Self.clampDifficulty(card.difficulty)
        let elapsedDays: Double = {
            guard let last = card.lastReviewedAt else { return 0.0 }
            return max(0.0, now.timeIntervalSince(last) / 86_400.0)
        }()
        let rBefore: Double = (stateBefore == .new || stabilityBefore <= 0)
            ? 1.0
            : retrievability(stability: max(0.1, stabilityBefore), elapsedDays: elapsedDays)

        // Classic SM-2 quality mapping: Again->1, Hard->3, Good->4, Easy->5
        let q: Double = {
            switch rating {
            case .again: return 1.0
            case .hard: return 3.0
            case .good: return 4.0
            case .easy: return 5.0
            }
        }()

        let nextEF = max(
            sm2Parameters.minimumEaseFactor,
            prevEF + (0.1 - (5.0 - q) * (0.08 + (5.0 - q) * 0.02))
        )

        var updated = card
        updated.elapsedDays = elapsedDays
        updated.reps = card.reps + 1
        updated.lastReviewedAt = now
        updated.sm2EaseFactor = nextEF

        let intervalSeconds: TimeInterval

        switch rating {
        case .again:
            updated.lapses = card.lapses + (stateBefore == .review ? 1 : 0)
            updated.state = (stateBefore == .review || stateBefore == .relearning) ? .relearning : .learning
            intervalSeconds = (stateBefore == .new) ? 60.0 : 10.0 * 60.0
            updated.sm2Interval = intervalSeconds / 86_400.0
            updated.scheduledDays = intervalSeconds / 86_400.0

        case .hard:
            if stateBefore == .new || stateBefore == .learning || prevInterval < 1.0 {
                updated.state = .learning
                intervalSeconds = 6.0 * 60.0
                updated.sm2Interval = intervalSeconds / 86_400.0
                updated.scheduledDays = intervalSeconds / 86_400.0
            } else {
                let hardDays = min(sm2Parameters.maximumIntervalDays, max(1.0, (prevInterval * 1.2).rounded()))
                updated.state = .review
                updated.sm2Interval = hardDays
                updated.scheduledDays = hardDays
                intervalSeconds = hardDays * 86_400.0
            }

        case .good:
            let goodDays: Double
            if stateBefore == .new || stateBefore == .learning || prevInterval < 1.0 {
                goodDays = sm2Parameters.graduatingIntervalDays
            } else if prevInterval < 2.0 {
                goodDays = 6.0
            } else {
                goodDays = min(sm2Parameters.maximumIntervalDays, max(prevInterval + 1.0, (prevInterval * nextEF).rounded()))
            }
            updated.state = .review
            updated.sm2Interval = goodDays
            updated.scheduledDays = goodDays
            intervalSeconds = goodDays * 86_400.0

        case .easy:
            let easyDays: Double
            if stateBefore == .new || stateBefore == .learning || prevInterval < 1.0 {
                easyDays = sm2Parameters.easyIntervalDays
            } else if prevInterval < 2.0 {
                easyDays = 8.0
            } else {
                easyDays = min(sm2Parameters.maximumIntervalDays, max(prevInterval + 2.0, (prevInterval * nextEF * 1.3).rounded()))
            }
            updated.state = .review
            updated.sm2Interval = easyDays
            updated.scheduledDays = easyDays
            intervalSeconds = easyDays * 86_400.0
        }

        updated.stability = max(0.2, updated.scheduledDays > 0 ? updated.scheduledDays : (intervalSeconds / 86_400.0) * 4.0)
        updated.difficulty = Self.mapSM2EaseToDifficulty(nextEF)
        updated.dueAt = now.addingTimeInterval(intervalSeconds)

        let log = ReviewLog(
            cardID: card.id,
            studySetID: card.studySetID,
            rating: rating,
            algorithm: .sm2,
            stateBefore: stateBefore,
            stabilityBefore: stabilityBefore,
            stabilityAfter: updated.stability,
            difficultyBefore: difficultyBefore,
            difficultyAfter: updated.difficulty,
            scheduledDays: updated.scheduledDays,
            durationMs: max(100, durationMs),
            reviewedAt: now
        )

        let rAtDue = retrievability(stability: updated.stability, elapsedDays: intervalSeconds / 86_400.0)

        return ReviewSchedulePreview(
            rating: rating,
            algorithm: .sm2,
            updatedCard: updated,
            reviewLog: log,
            intervalSeconds: intervalSeconds,
            scheduledDays: updated.scheduledDays,
            formattedInterval: Self.formatIntervalChinese(seconds: intervalSeconds),
            compactEnglishInterval: Self.formatIntervalCompact(seconds: intervalSeconds),
            retrievabilityBefore: rBefore,
            predictedRetrievabilityAtDue: rAtDue
        )
    }

    // MARK: - Formatting & Conversion Utilities

    public static func clampDifficulty(_ d: Double) -> Double {
        guard d.isFinite else { return 5.0 }
        return min(10.0, max(1.0, d))
    }

    public static func mapDifficultyToSM2Ease(_ difficulty: Double) -> Double {
        let normalized = (10.0 - clampDifficulty(difficulty)) / 9.0
        return max(1.3, 1.3 + normalized * 1.5)
    }

    public static func mapSM2EaseToDifficulty(_ ef: Double) -> Double {
        let clamped = min(2.8, max(1.3, ef))
        let normalized = (clamped - 1.3) / 1.5
        return clampDifficulty(10.0 - normalized * 9.0)
    }

    public static func formatIntervalChinese(seconds: TimeInterval) -> String {
        if seconds < 90 { return "1分钟" }
        let minutes = seconds / 60.0
        if minutes < 60 { return "\(Int(minutes.rounded()))分钟" }
        let hours = seconds / 3600.0
        if hours < 24 { return "\(Int(hours.rounded()))小时" }
        let days = seconds / 86_400.0
        if days < 30 { return "\(Int(days.rounded()))天" }
        if days < 365 {
            let months = days / 30.0
            return months >= 10 ? "\(Int(months.rounded()))个月" : String(format: "%.1f个月", months)
        }
        let years = days / 365.0
        return years >= 10 ? "\(Int(years.rounded()))年" : String(format: "%.1f年", years)
    }

    public static func formatIntervalCompact(seconds: TimeInterval) -> String {
        if seconds < 90 { return "1m" }
        let minutes = seconds / 60.0
        if minutes < 60 { return "\(Int(minutes.rounded()))m" }
        let hours = seconds / 3600.0
        if hours < 24 { return "\(Int(hours.rounded()))h" }
        let days = seconds / 86_400.0
        if days < 30 { return "\(Int(days.rounded()))d" }
        if days < 365 { return String(format: "%.1fmo", days / 30.0) }
        return String(format: "%.1fy", days / 365.0)
    }
}

// MARK: - Canonical MarginNote 4 Review Rating Labels & Cross-Suite Convenience Initializers

public extension ReviewRating {
    /// Canonical MarginNote 4 4-grade Chinese title (`重来 / 困难 / 一般 / 容易`).
    var mn4Title: String {
        switch self {
        case .again: return MarginMN4Strings.Review.rateAgain
        case .hard: return MarginMN4Strings.Review.rateHard
        case .good: return MarginMN4Strings.Review.rateGood
        case .easy: return MarginMN4Strings.Review.rateEasy
        }
    }

    var mn4ShortcutDigit: String {
        "\(rawValue)"
    }
}

public extension Flashcard {
    /// Convenience initializer supporting concise `front` / `back` / `nodeID` / `clozeIndex` construction.
    init(
        id: String = UUID().uuidString,
        studySetID: String,
        nodeID: String? = nil,
        front: String,
        back: String,
        clozeIndex: Int? = nil,
        deckName: String = "默认卡片组",
        colorIndex: Int = 0,
        dueAt: Date = Date(),
        stability: Double = 0.0,
        difficulty: Double = 5.0,
        reps: Int = 0,
        lapses: Int = 0,
        lastReviewedAt: Date? = nil
    ) {
        let normalizedCloze = ProgressiveClozeEngine.normalizeMarkup(front)
        let parsed = ProgressiveClozeEngine.parse(normalizedCloze)
        let isCloze = (clozeIndex != nil) || parsed.hasCloze
        let resolvedFrontTitle = isCloze ? ProgressiveClozeEngine.maskedPlainPreview(normalizedCloze) : front
        let resolvedState: FlashcardState = reps > 0 ? .review : .new
        let resolvedLastReviewed = lastReviewedAt ?? (reps > 0 ? dueAt.addingTimeInterval(-max(1.0, stability) * 86_400.0) : nil)
        self.init(
            id: id,
            studySetID: studySetID,
            deckName: deckName,
            sourceNodeID: nodeID,
            questionMode: isCloze ? .cloze : .frontBack,
            frontTitle: resolvedFrontTitle,
            frontPrompt: resolvedFrontTitle,
            backContent: back,
            clozeMarkup: isCloze ? normalizedCloze : "",
            colorIndex: colorIndex,
            stability: stability,
            difficulty: difficulty,
            elapsedDays: reps > 0 ? max(1.0, stability) : 0.0,
            scheduledDays: stability,
            reps: reps,
            lapses: lapses,
            state: resolvedState,
            sm2Interval: stability,
            dueAt: dueAt,
            lastReviewedAt: resolvedLastReviewed,
            createdAt: resolvedLastReviewed ?? dueAt
        )
    }
}

public extension ReviewLog {
    /// Convenience initializer supporting `flashcardID` / `grade` / `elapsedDays` shorthand.
    init(
        id: String = UUID().uuidString,
        flashcardID: String,
        studySetID: String,
        grade: ReviewRating,
        algorithm: ReviewAlgorithm = .fsrs,
        reviewedAt: Date = Date(),
        scheduledDays: Double = 1.0,
        elapsedDays: Double = 0.0,
        stabilityBefore: Double = 0.0,
        stabilityAfter: Double = 1.0,
        difficultyBefore: Double = 5.0,
        difficultyAfter: Double = 5.0,
        durationMs: Int = 1500
    ) {
        let inferredBeforeState: FlashcardState = stabilityBefore > 0 ? .review : .new
        let resolvedStabBefore = stabilityBefore > 0 ? stabilityBefore : max(0.0, elapsedDays)
        self.init(
            id: id,
            cardID: flashcardID,
            studySetID: studySetID,
            rating: grade,
            algorithm: algorithm,
            stateBefore: inferredBeforeState,
            stabilityBefore: resolvedStabBefore,
            stabilityAfter: stabilityAfter,
            difficultyBefore: difficultyBefore,
            difficultyAfter: difficultyAfter,
            scheduledDays: scheduledDays,
            durationMs: durationMs,
            reviewedAt: reviewedAt
        )
    }
}
