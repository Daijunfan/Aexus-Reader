import Foundation
import MarginCore
import ReviewEngine

/// Refreshes content on explicitly scoped existing card identities. The engine
/// owns source matching and transactional schedule/history preservation.
public enum MarginCLIReviewRefreshCommand {
    public static func run(
        cmd: MarginCLIParsedCommand, database: MarginDatabase, formatter: MarginCLIFormatter
    ) throws {
        try validateOptions(cmd)
        let studySetID: String?
        if let raw = cmd.flag("studyset", "studyset-id", "study-set", "s") {
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let study = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: raw, in: database),
                  !study.isTrashed else {
                throw MarginCLIError.notFound("Refresh study set '\(raw)' is unavailable.")
            }
            studySetID = study.id
        } else {
            studySetID = nil
        }
        let deckName = cmd.flag("deck")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let deckName, deckName.isEmpty {
            throw MarginCLIError.invalidInput("--deck requires a nonempty deck name.")
        }
        let rawIDs = (
            Array(cmd.positionals.dropFirst(2))
            + cmd.allFlags("card", "id")
            + cmd.csvFlags("cards", "selected-cards")
        ).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let explicitCards = cmd.positionals.count > 2
            || ["card", "id", "cards", "selected-cards"].contains { cmd.flags[$0] != nil }
        guard !explicitCards || !rawIDs.isEmpty else {
            throw MarginCLIError.invalidInput("An explicit refresh card selection cannot be empty.")
        }
        guard !rawIDs.contains(where: \.isEmpty) else {
            throw MarginCLIError.invalidInput("Refresh card IDs cannot be empty.")
        }
        let all = cmd.hasFlag("all")
        guard all || studySetID != nil || deckName != nil || !rawIDs.isEmpty else {
            throw MarginCLIError.usage("Usage: review refresh [--studyset <id>] [--deck <name>] [--card <id> | --cards id1,id2] | --all")
        }
        guard !all || (studySetID == nil && deckName == nil && rawIDs.isEmpty) else {
            throw MarginCLIError.usage("Use --all alone or explicit study/deck/card selectors.")
        }

        let candidates = database.listFlashcards(studySetID: studySetID).filter { card in
            if let deckName { return card.deckName == deckName }
            return true
        }
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var requestedIDs: Set<String> = []
        if rawIDs.isEmpty {
            requestedIDs = Set(candidates.map(\.id))
        } else {
            for raw in rawIDs {
                if let exact = byID[raw] {
                    requestedIDs.insert(exact.id)
                    continue
                }
                let matches = candidates.filter { $0.id.hasPrefix(raw) }
                guard matches.count == 1, let card = matches.first else {
                    throw MarginCLIError.notFound("Existing refresh card '\(raw)' is missing, ambiguous, or outside the selected scope.")
                }
                requestedIDs.insert(card.id)
            }
        }

        let summary: ExistingFlashcardRefreshSummary
        do {
            summary = try FlashcardDeckGenerator.refreshExistingCards(cardIDs: requestedIDs, in: database)
        } catch {
            throw MarginCLIError.executionFailed("Existing review-card refresh failed: \(error.localizedDescription)")
        }
        if summary.updatedCount > 0 {
            _ = MarginCLISyncBridge.notifyReload(db: database, cmd: cmd)
        }
        try formatter.emitObject(
            summary, quietId: summary.updatedCardIDs.joined(separator: "\n"),
            title: "Refreshed Existing Review Cards",
            fields: [
                ("Requested", "\(summary.requestedCount)"), ("Updated", "\(summary.updatedCount)"),
                ("Unchanged", "\(summary.unchangedCount)"), ("Skipped", "\(summary.skippedCount)"),
                ("Missing cards", "\(summary.missingCardCount)"),
                ("Unlinked cards", "\(summary.unlinkedCardCount)"),
                ("Unavailable sources", "\(summary.unavailableSourceCount)"),
                ("Unmatched split cloze", "\(summary.unmatchedSplitClozeCount)")
            ]
        )
    }

    private static func validateOptions(_ cmd: MarginCLIParsedCommand) throws {
        let values: Set<String> = ["db", "database", "sock", "socket", "format", "studyset", "studyset-id", "study-set", "s", "deck", "card", "id", "cards", "selected-cards"]
        let booleans: Set<String> = ["json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version", "all"]
        for key in Set(cmd.flags.keys).union(cmd.boolFlags) {
            guard values.contains(key) || booleans.contains(key)
                    || (key.hasPrefix("no-") && booleans.contains(String(key.dropFirst(3)))) else {
                throw MarginCLIError.usage("Unknown review refresh option --\(key).")
            }
        }
        for key in values {
            guard !cmd.boolFlags.contains(key) else {
                throw MarginCLIError.usage("--\(key) requires a value.")
            }
            if !["card", "id", "cards", "selected-cards"].contains(key), (cmd.flags[key]?.count ?? 0) > 1 {
                throw MarginCLIError.usage("Supply --\(key) only once.")
            }
        }
        let studySelectors = ["studyset", "studyset-id", "study-set", "s"]
            .reduce(0) { $0 + (cmd.flags[$1]?.count ?? 0) }
        guard studySelectors <= 1 else {
            throw MarginCLIError.usage("Supply one study-set selector.")
        }
    }
}
