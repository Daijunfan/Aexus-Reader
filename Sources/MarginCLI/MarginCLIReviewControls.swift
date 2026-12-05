import Foundation
import MarginCore
import ReviewEngine

/// Correlates saved review requests with native-view application, keeping legacy
/// request keys while distinguishing queued work from confirmed UI state.
enum MarginCLIReviewControls {
    private struct AppliedState: Codable {
        var requestID: String
        var applied: Bool
        var studySetID: String?
        var tab: String?
        var cardID: String?
        var deckName: String?
        var isBackRevealed: Bool?
        var rightDrawer: String?
        var leftSidebar: Bool?
        var dueOnly: Bool?
        var rating: Int?
        var documentID: String?
        var tag: String?
        var colorIndex: Int?
        var starredOnly: Bool?
        var sort: String?
        var search: String?
        var compact: Bool?
        var multiSelect: Bool?
        var selectedCardIDs: [String]?
    }

    private struct Delivery: Codable {
        let persisted: Bool
        let liveWorkspaceNotified: Bool
        let applied: Bool
        let queued: Bool
        let message: String
    }

    private struct Payload: Codable {
        var requestID = UUID().uuidString
        var studySetID: String?
        var tab: String?
        var cardID: String?
        var deckName: String?
        var isBackRevealed: Bool?
        var rightDrawer: String?
        var leftSidebar: Bool?
        var dueOnly: Bool?
        var rating: Int?
        var documentID: String?
        var tag: String?
        var colorIndex: Int?
        var starredOnly: Bool?
        var sort: String?
        var search: String?
        var compact: Bool?
        var multiSelect: Bool?
        var selectedCardIDs: [String]?
        var delivery: Delivery?
        var appliedState: AppliedState?
    }

    static func run(cmd: MarginCLIParsedCommand, db: MarginDatabase, socketPath: String, fmt: MarginCLIFormatter) throws {
        try validateOptions(cmd)
        guard cmd.positionals.count <= 3 else { throw MarginCLIError.usage("Usage: review ui [tab] [review filter options].") }
        guard !(cmd.positional(2) != nil && cmd.flag("tab", "view") != nil) else {
            throw MarginCLIError.usage("Provide a review tab once, positional or --tab.")
        }
        let persistedOnly = try boolean(cmd, keys: ["persisted"]) ?? false
        var payload = Payload()
        payload.studySetID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        if let rawTab = cmd.flag("tab", "view") ?? cmd.positional(2) { payload.tab = try tab(rawTab) }
        if let rawCard = cmd.flag("card", "id") {
            let matches = db.listFlashcards().filter { $0.id == rawCard || $0.id.hasPrefix(rawCard) }
            guard let card = db.getFlashcard(id: rawCard) ?? (matches.count == 1 ? matches.first : nil) else {
                throw MarginCLIError.notFound("Review card '\(rawCard)' not found or ambiguous.")
            }
            if let studySetID = payload.studySetID, card.studySetID != studySetID {
                throw MarginCLIError.invalidInput("Review card does not belong to the requested study set.")
            }
            payload.cardID = card.id
            payload.studySetID = card.studySetID
        }
        payload.deckName = cmd.flag("deck").map(clearFilter)
        payload.compact = try boolean(cmd, keys: ["single-line"])
        payload.multiSelect = try boolean(cmd, keys: ["multi-select"])
        if let rawSelection = cmd.flag("selected-cards") {
            let rawIDs = ["", "none", "clear"].contains(rawSelection.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                ? [] : rawSelection.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard ["", "none", "clear"].contains(rawSelection.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) || !rawIDs.isEmpty else {
                throw MarginCLIError.invalidInput("--selected-cards requires existing IDs or an explicit empty selection.")
            }
            var selected: [Flashcard] = []
            let availableCards = db.listFlashcards(studySetID: payload.studySetID)
            let indexedCards = Dictionary(availableCards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for rawID in rawIDs {
                let exact = indexedCards[rawID]
                let candidates = exact == nil ? availableCards.filter { $0.id.hasPrefix(rawID) } : []
                guard let card = exact ?? (candidates.count == 1 ? candidates.first : nil) else {
                    throw MarginCLIError.notFound("Selected review card '\(rawID)' is missing, ambiguous, or outside the requested study set.")
                }
                if !selected.contains(where: { $0.id == card.id }) { selected.append(card) }
            }
            let owners = Set(selected.map(\.studySetID))
            guard owners.count <= 1 else {
                throw MarginCLIError.invalidInput("Selected review cards must belong to one study workspace.")
            }
            if payload.studySetID == nil { payload.studySetID = owners.first }
            guard payload.multiSelect != false || selected.isEmpty else {
                throw MarginCLIError.invalidInput("--multi-select=false cannot be combined with nonempty --selected-cards.")
            }
            payload.selectedCardIDs = selected.map(\.id)
        }
        if !persistedOnly, payload.studySetID == nil,
           let status = MarginIPCClient.send(IPCRequest(action: .status), socketPath: socketPath, timeoutMs: 220), status.ok,
           case .reviewDeck(let id)? = status.activeRoute {
            payload.studySetID = id
        }
        if let rawDrawer = cmd.flag("drawer", "context") { payload.rightDrawer = try drawer(rawDrawer) }
        payload.leftSidebar = try boolean(cmd, keys: ["queue-sidebar", "left"])
        let back = try boolean(cmd, keys: ["flip", "revealed", "back"])
        let front = try boolean(cmd, keys: ["front"])
        guard back == nil || front == nil else { throw MarginCLIError.usage("Choose --flip or --front, not both.") }
        payload.isBackRevealed = back ?? front.map { !$0 }
        payload.dueOnly = try boolean(cmd, keys: ["due-only"])
        payload.starredOnly = try boolean(cmd, keys: ["starred-only", "starred"])
        if let rawRating = cmd.flag("rating") { payload.rating = try rating(rawRating) }
        if let rawDocument = cmd.flag("doc", "document") {
            let requested = clearFilter(rawDocument)
            if requested.isEmpty { payload.documentID = "" }
            else {
                guard let document = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: requested, in: db), !document.isTrashed else {
                    throw MarginCLIError.notFound("Document '\(rawDocument)' not found.")
                }
                let scopedCards = db.listFlashcards(studySetID: payload.studySetID).filter { card in
                    guard let deck = payload.deckName, !deck.isEmpty else { return true }
                    return card.deckName == deck
                }
                guard scopedCards.contains(where: { $0.documentID == document.id }) else {
                    throw MarginCLIError.invalidInput("Document is not a source of any existing card in the requested review scope.")
                }
                payload.documentID = document.id
            }
        }
        payload.tag = cmd.flag("tag").map(clearFilter)
        if let rawColor = cmd.flag("color") {
            if clearFilter(rawColor).isEmpty { payload.colorIndex = -1 }
            else {
                guard let color = Int(rawColor), (-1...15).contains(color) else {
                    throw MarginCLIError.invalidInput("Invalid review color '\(rawColor)'; expected 0...15 or all (-1 clears).")
                }
                payload.colorIndex = color
            }
        }
        if let rawSort = cmd.flag("sort") {
            guard let sort = ReviewQueueSortOrder.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(rawSort) == .orderedSame }) else {
                throw MarginCLIError.invalidInput("Invalid review sort '\(rawSort)'; expected \(ReviewQueueSortOrder.allCases.map(\.rawValue).joined(separator: " | ")).")
            }
            payload.sort = sort.rawValue
        }
        payload.search = cmd.flag("search", "query")
        let hasChange = payload.tab != nil || payload.cardID != nil || payload.deckName != nil
            || payload.isBackRevealed != nil || payload.rightDrawer != nil || payload.leftSidebar != nil
            || payload.dueOnly != nil || payload.rating != nil || payload.documentID != nil || payload.tag != nil
            || payload.colorIndex != nil || payload.starredOnly != nil || payload.sort != nil || payload.search != nil
            || payload.compact != nil || payload.multiSelect != nil || payload.selectedCardIDs != nil
        guard hasChange else { throw MarginCLIError.usage("No review UI change supplied. Use 'aexus-margin help review'.") }
        let data = try JSONEncoder().encode(payload)
        guard let encoded = String(data: data, encoding: .utf8) else { throw MarginCLIError.executionFailed("Could not encode review controls.") }
        db.setSetting(encoded, forKey: "review.ui.command")
        guard db.getSetting(forKey: "review.ui.command") == encoded else { throw MarginCLIError.executionFailed("Could not persist review UI request.") }
        db.postDarwinChangedNotification()
        let response = persistedOnly ? nil : MarginIPCClient.send(IPCRequest(action: .reloadDatabase), socketPath: socketPath, timeoutMs: 300)
        let notified = response?.ok == true
        if notified {
            let deadline = Date().addingTimeInterval(0.6)
            repeat {
                if let raw = db.getSetting(forKey: "review.ui.applied"), let data = raw.data(using: .utf8),
                   let state = try? JSONDecoder().decode(AppliedState.self, from: data),
                   state.requestID == payload.requestID, state.applied {
                    payload.appliedState = state
                    break
                }
                Thread.sleep(forTimeInterval: 0.02)
            } while Date() < deadline
        }
        let applied = payload.appliedState != nil
        let message = applied ? "Native review controls applied; concrete resulting state is attached."
            : notified ? "Review request saved and workspace notified; native view application is not yet confirmed."
            : "Review request saved for its matching workspace; no live UI change is confirmed."
        payload.delivery = Delivery(persisted: true, liveWorkspaceNotified: notified, applied: applied, queued: !applied, message: message)
        try fmt.emitObject(payload, quietId: payload.requestID,
                           title: applied ? "Applied Review Workbench Controls" : "Saved Review Workbench Request",
                           fields: [("Message", message), ("Request", payload.requestID), ("Study Set", payload.studySetID ?? "next review workspace"),
                                    ("Tab", payload.tab ?? "unchanged"), ("Card", payload.cardID ?? "unchanged"),
                                    ("Drawer", payload.rightDrawer ?? "unchanged"), ("Sort", payload.sort ?? "unchanged"),
                                    ("Search", payload.search ?? "unchanged")])
    }

    private static func clearFilter(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["all", "any", "none", "clear"].contains(text.lowercased()) ? "" : text
    }

    private static func rating(_ raw: String) throws -> Int {
        switch raw.lowercased() {
        case "all", "any", "none", "clear", "0": return 0
        case "again", "1": return 1
        case "hard", "2": return 2
        case "good", "3": return 3
        case "easy", "4": return 4
        default: throw MarginCLIError.invalidInput("Invalid review rating '\(raw)'; expected again, hard, good, easy, or all.")
        }
    }

    private static func tab(_ raw: String) throws -> String {
        switch raw.lowercased() {
        case "deckhome", "decks", "home": return "decks"
        case "due", "duestage", "duequeue", "session", "review": return "dueQueue"
        case "cram", "cramall", "cramallstage", "practiceall", "practice": return "practiceAll"
        case "incorrect", "mistakes": return "incorrect"
        case "browser", "cardbrowser", "list", "cards": return "browser"
        case "stats", "heatmap", "statsheatmap", "analytics": return "analytics"
        default: throw MarginCLIError.invalidInput("Invalid review tab '\(raw)'; expected decks, dueQueue, practiceAll, incorrect, browser, or analytics.")
        }
    }

    private static func drawer(_ raw: String) throws -> String {
        if let canonical = ReviewRightDrawerTab.allCases.first(where: {
            $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame
        }) { return canonical.rawValue }
        switch raw.lowercased() {
        case "card", "source-card", "excerpt": return "card"
        case "closed", "none", "false", "off": return "none"
        case "context", "dual", "both", "split", "on", "true": return "context"
        case "mindmap", "map", "node", "brain": return "mindmap"
        case "source", "pdf", "book", "origin", "document": return "document"
        default: throw MarginCLIError.invalidInput("Invalid review drawer '\(raw)'; expected sourceCard, originalBookPDF, mindMapPosition, dualSplit, card, context, mindmap, document, or none.")
        }
    }

    private static func boolean(_ cmd: MarginCLIParsedCommand, keys: [String]) throws -> Bool? {
        var results: [Bool] = []
        for key in keys {
            let supplied = cmd.flags[key] != nil || cmd.boolFlags.contains(key)
                || cmd.flags["no-" + key] != nil || cmd.boolFlags.contains("no-" + key)
            guard supplied else { continue }
            guard (cmd.flags[key]?.count ?? 0) <= 1, (cmd.flags["no-" + key]?.count ?? 0) <= 1 else {
                throw MarginCLIError.usage("Pass --\(key) only once.")
            }
            guard let value = cmd.boolValue(key) else { throw MarginCLIError.invalidInput("--\(key) requires true or false.") }
            results.append(value)
        }
        guard results.count <= 1 else { throw MarginCLIError.usage("Pass one of \(keys.map { "--" + $0 }.joined(separator: ", ")) only once.") }
        return results.first
    }

    private static func validateOptions(_ cmd: MarginCLIParsedCommand) throws {
        let values: Set<String> = ["db", "database", "sock", "socket", "format", "tab", "view", "card", "id", "deck", "drawer", "context", "rating", "doc", "document", "tag", "color", "sort", "search", "query", "studyset", "studyset-id", "selected-cards"]
        let booleans: Set<String> = ["json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version", "persisted", "flip", "revealed", "back", "front", "queue-sidebar", "left", "due-only", "starred-only", "starred", "single-line", "multi-select"]
        let supplied = Set(cmd.flags.keys).union(cmd.boolFlags)
        let unknown = supplied.filter { key in
            if values.contains(key) || booleans.contains(key) { return false }
            return !(key.hasPrefix("no-") && booleans.contains(String(key.dropFirst(3))))
        }.sorted()
        guard unknown.isEmpty else { throw MarginCLIError.usage("Unsupported review UI option(s): \(unknown.map { "--" + $0 }.joined(separator: ", ")).") }
        for aliases in [["tab", "view"], ["card", "id"], ["drawer", "context"], ["doc", "document"], ["search", "query"], ["studyset", "studyset-id"]] {
            let count = aliases.reduce(0) { $0 + (cmd.flags[$1]?.count ?? 0) }
            guard count <= 1 else { throw MarginCLIError.usage("Pass one of \(aliases.map { "--" + $0 }.joined(separator: ", ")) only once.") }
        }
        for key in values.subtracting(["db", "database", "sock", "socket", "format"]) {
            guard !cmd.boolFlags.contains(key), (cmd.flags[key]?.count ?? 0) <= 1 else { throw MarginCLIError.usage("--\(key) requires one value.") }
        }
    }
}
