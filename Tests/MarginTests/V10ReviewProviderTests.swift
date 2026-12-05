import Foundation
import XCTest
@testable import MarginCore
@testable import ReviewEngine

/// Keep the registry mutations in one synchronous test; run without --parallel.
final class V10ReviewProviderTests: XCTestCase {
    private static let registryMutationLock = NSLock()

    func testProviderRoutesGUIAndCLISchedulesAndRestoresBuiltinFallback() {
        Self.registryMutationLock.lock()
        defer { Self.registryMutationLock.unlock() }

        let registry = MarginProviders.reviewSchedulers
        let algorithmKey = ReviewAlgorithm.fsrs.rawValue
        let previousAlgorithmProvider = registry.unregister(identifier: algorithmKey)
        let previousDefaultProvider = registry.unregister(identifier: "default")
        defer {
            registry.unregister(identifier: algorithmKey)
            registry.unregister(identifier: "default")
            if let previousDefaultProvider {
                registry.register(previousDefaultProvider, for: "default")
            }
            if let previousAlgorithmProvider {
                registry.register(previousAlgorithmProvider, for: algorithmKey)
            }
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let card = Flashcard(
            id: "v10-provider-card",
            studySetID: "v10-provider-study",
            frontTitle: "Scheduling integration",
            frontPrompt: "A shared scheduling provider",
            backContent: "GUI and CLI use the same dispatch",
            dueAt: now,
            createdAt: now
        )
        let retention = 0.83
        let scheduler = FSRSv5Scheduler(
            algorithm: .fsrs,
            fsrsParameters: FSRSv5Parameters(desiredRetention: retention)
        )
        let marker = MarkerReviewProvider(intervalSeconds: 12_345)
        registry.register(marker, for: "default")
        let markerDeadline = now.addingTimeInterval(marker.intervalSeconds)

        // This is the same schedule() path used by GUI applyReview().
        let scheduled = scheduler.schedule(
            card: card, rating: .good, durationMs: 875, now: now
        )
        XCTAssertEqual(scheduled.updatedCard.frontTitle, MarkerReviewProvider.title)
        XCTAssertEqual(scheduled.updatedCard.dueAt, markerDeadline)
        XCTAssertEqual(scheduled.updatedCard.stability, retention)
        XCTAssertEqual(scheduled.reviewLog.durationMs, 875)

        // GUI grade labels and CLI card-detail previews use this entry point.
        let previews = scheduler.previewAllRatings(for: card, now: now)
        XCTAssertEqual(previews.count, ReviewRating.allCases.count)
        for preview in previews {
            XCTAssertEqual(preview.updatedCard.frontTitle, MarkerReviewProvider.title)
            XCTAssertEqual(preview.updatedCard.dueAt, markerDeadline)
            XCTAssertEqual(preview.reviewLog.rating, preview.rating)
        }

        // The real CLI rate command uses this facade.
        let facade = ReviewEngineServices.scheduleReview(
            card: card,
            rating: .good,
            algorithm: .fsrs,
            now: now,
            desiredRetention: retention
        )
        XCTAssertEqual(facade.updatedCard, scheduled.updatedCard)
        XCTAssertEqual(facade.log.scheduledDays, scheduled.updatedCard.scheduledDays)
        XCTAssertEqual(facade.log.durationMs, 1500)

        // An algorithm-specific registration takes precedence over the default
        // marker. Its raw fallback must not recursively redispatch to itself.
        registry.register(BuiltinReviewSchedulerProvider(), for: algorithmKey)
        let raw = scheduler.scheduleBuiltin(
            card: card, rating: .good, durationMs: 875, now: now
        )
        let registeredBuiltin = scheduler.schedule(
            card: card, rating: .good, durationMs: 875, now: now
        )
        XCTAssertEqual(registeredBuiltin.updatedCard, raw.updatedCard)
        XCTAssertEqual(registeredBuiltin.intervalSeconds, raw.intervalSeconds)
        XCTAssertEqual(registeredBuiltin.reviewLog.durationMs, 875)
        XCTAssertNotEqual(registeredBuiltin.updatedCard.frontTitle, MarkerReviewProvider.title)

        registry.unregister(identifier: algorithmKey)
        registry.unregister(identifier: "default")
        let unregistered = scheduler.schedule(
            card: card, rating: .good, durationMs: 875, now: now
        )
        XCTAssertEqual(unregistered.updatedCard, raw.updatedCard)
        XCTAssertEqual(unregistered.scheduledDays, raw.scheduledDays)
        XCTAssertEqual(unregistered.reviewLog.durationMs, raw.reviewLog.durationMs)
    }
}

private struct MarkerReviewProvider: ReviewSchedulerProvider {
    static let title = "V10 provider marker"
    let intervalSeconds: TimeInterval

    func scheduleReview(
        card: Flashcard,
        rating: ReviewRating,
        algorithm: ReviewAlgorithm,
        now: Date,
        desiredRetention: Double
    ) -> (updatedCard: Flashcard, log: ReviewLog) {
        var updated = card
        updated.frontTitle = Self.title
        updated.dueAt = now.addingTimeInterval(intervalSeconds)
        updated.scheduledDays = intervalSeconds / 86_400
        updated.stability = desiredRetention
        updated.lastReviewedAt = now
        updated.reps += 1
        let log = ReviewLog(
            id: "v10-marker-log-\(rating.rawValue)",
            cardID: card.id,
            studySetID: card.studySetID,
            rating: rating,
            algorithm: algorithm,
            stateBefore: card.state,
            stabilityBefore: card.stability,
            stabilityAfter: updated.stability,
            difficultyBefore: card.difficulty,
            difficultyAfter: updated.difficulty,
            scheduledDays: updated.scheduledDays,
            durationMs: 9999,
            reviewedAt: now
        )
        return (updated, log)
    }
}
