import SwiftUI
import Foundation
import MarginCore

@MainActor
public final class ReviewEngineBridgeRegistry {
    public static let shared = ReviewEngineBridgeRegistry()
    public var makeReviewStudioView: ((MarginWorkspaceStore) -> AnyView)?
    public var customExportHandler: ((ExportFormatKind, String, URL, MarginDatabase) throws -> URL)?
    public var customImportPkgHandler: ((URL, MarginDatabase) throws -> StudySet)?

    private init() {
        self.customExportHandler = { format, studySetID, destinationURL, database in
            try ExportCoordinator.export(
                format: format,
                studySetID: studySetID,
                destinationURL: destinationURL,
                database: database
            )
        }
        self.customImportPkgHandler = { sourceURL, database in
            try ExportCoordinator.importPackage(from: sourceURL, database: database)
        }
    }
}

public struct ReviewStudioHostView: View {
    @ObservedObject public var store: MarginWorkspaceStore

    public init(store: MarginWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        if let custom = ReviewEngineBridgeRegistry.shared.makeReviewStudioView {
            custom(store)
        } else {
            ReviewStudioView(store: store)
        }
    }
}

public enum ReviewEngineServices {
    public static let defaultFSRSWeights: [Double] = FSRSv5Parameters.defaultWeights

    public static func scheduleReview(
        card: Flashcard,
        rating: ReviewRating,
        algorithm: ReviewAlgorithm = .fsrs,
        now: Date = Date(),
        desiredRetention: Double = 0.90
    ) -> (updatedCard: Flashcard, log: ReviewLog) {
        let scheduler = FSRSv5Scheduler(
            algorithm: algorithm,
            fsrsParameters: FSRSv5Parameters(desiredRetention: desiredRetention)
        )
        let preview = scheduler.schedule(card: card, rating: rating, algorithm: algorithm, now: now)
        var updated = preview.updatedCard
        var log = preview.reviewLog
        let exactDays = max(1.0 / 1440.0, updated.dueAt.timeIntervalSince(now) / 86400.0)
        if updated.scheduledDays <= 0 {
            updated.scheduledDays = exactDays
            log.scheduledDays = exactDays
        }
        return (updated, log)
    }

    public static func previewIntervals(card: Flashcard, algorithm: ReviewAlgorithm = .fsrs) -> [ReviewRating: Double] {
        let now = Date()
        var dict: [ReviewRating: Double] = [:]
        for rating in ReviewRating.allCases {
            let (updated, _) = scheduleReview(card: card, rating: rating, algorithm: algorithm, now: now)
            dict[rating] = updated.scheduledDays
        }
        return dict
    }

    @discardableResult
    public static func generateFlashcards(
        studySetID: String,
        deckName: String? = nil,
        rootBranchNodeID: String? = nil,
        preferredMode: FlashcardQuestionMode = .titleToContent,
        includeUnlinkedExcerpts: Bool = true,
        onlyEmphasisOrCloze: Bool = false,
        database: MarginDatabase
    ) throws -> [Flashcard] {
        let options = DeckGenerationOptions(
            studySetID: studySetID,
            deckName: deckName,
            rootBranchNodeID: rootBranchNodeID,
            includeNodes: true,
            includeUnlinkedExcerpts: includeUnlinkedExcerpts,
            preferredModeForPlainCards: preferredMode,
            onlyEmphasisOrCloze: onlyEmphasisOrCloze
        )
        let summary = try FlashcardDeckGenerator.generateDeck(options: options, in: database)
        return summary.generatedCards
    }
}

/// Adapts the existing FSRS v5 / SM-2 implementation without changing scheduling rules.
/// Register a replacement under ReviewAlgorithm.rawValue, or "default" for both algorithms.
public struct BuiltinReviewSchedulerProvider: ReviewSchedulerProvider {
    public init() {}

    public func scheduleReview(
        card: Flashcard,
        rating: ReviewRating,
        algorithm: ReviewAlgorithm,
        now: Date,
        desiredRetention: Double
    ) -> (updatedCard: Flashcard, log: ReviewLog) {
        let scheduler = FSRSv5Scheduler(
            algorithm: algorithm,
            fsrsParameters: FSRSv5Parameters(desiredRetention: desiredRetention)
        )
        let preview = scheduler.scheduleBuiltin(card: card, rating: rating, algorithm: algorithm, now: now)
        return (preview.updatedCard, preview.reviewLog)
    }
}
