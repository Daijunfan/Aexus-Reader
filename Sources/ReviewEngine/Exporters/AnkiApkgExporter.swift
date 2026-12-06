import Foundation
import SQLite3
import CryptoKit
import MarginCore
import MindMapEngine
import XmindCore

// MARK: - Pure Native SQLite3 + PKZIP Anki `.apkg` Exporter (`AnkiApkgExporter`)
// Constructs a 100% Anki 2.1+ compatible `collection.anki2` SQLite database (`col`, `notes`,
// `cards`, `revlog`, `graves` + canonical indices), Basic & Cloze models with MarginNote-grade
// card CSS, deduplicated `media` blobs, and packages everything via `MarginZipArchive`.

private let ANKI_SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct AnkiExportOptions: Sendable, Equatable {
    public var deckName: String?
    public var filterDeckName: String?
    public var includeSchedulingProgress: Bool
    public var includeReviewHistory: Bool
    public var includeMediaImages: Bool
    public var includeSourceCitationFooter: Bool
    public var autoSynthesizeFromMindMapWhenNoFlashcards: Bool
    public var rootNodeID: String?
    public var selectedNodeIDs: Set<String>?

    public init(
        deckName: String? = nil,
        filterDeckName: String? = nil,
        includeSchedulingProgress: Bool = true,
        includeReviewHistory: Bool = true,
        includeMediaImages: Bool = true,
        includeSourceCitationFooter: Bool = true,
        autoSynthesizeFromMindMapWhenNoFlashcards: Bool = true,
        rootNodeID: String? = nil,
        selectedNodeIDs: Set<String>? = nil
    ) {
        self.deckName = deckName
        self.filterDeckName = filterDeckName
        self.includeSchedulingProgress = includeSchedulingProgress
        self.includeReviewHistory = includeReviewHistory
        self.includeMediaImages = includeMediaImages
        self.includeSourceCitationFooter = includeSourceCitationFooter
        self.autoSynthesizeFromMindMapWhenNoFlashcards = autoSynthesizeFromMindMapWhenNoFlashcards
        self.rootNodeID = rootNodeID
        self.selectedNodeIDs = selectedNodeIDs
    }
}

public struct AnkiExportSummary: Codable, Sendable, Equatable {
    public let outputPath: String
    public let deckName: String
    public let noteCount: Int
    public let cardCount: Int
    public let clozeCardCount: Int
    public let basicCardCount: Int
    public let mediaFileCount: Int
    public let revlogCount: Int
    public let byteSize: Int64

    public init(
        outputPath: String,
        deckName: String,
        noteCount: Int,
        cardCount: Int,
        clozeCardCount: Int,
        basicCardCount: Int,
        mediaFileCount: Int,
        revlogCount: Int,
        byteSize: Int64
    ) {
        self.outputPath = outputPath
        self.deckName = deckName
        self.noteCount = noteCount
        self.cardCount = cardCount
        self.clozeCardCount = clozeCardCount
        self.basicCardCount = basicCardCount
        self.mediaFileCount = mediaFileCount
        self.revlogCount = revlogCount
        self.byteSize = byteSize
    }
}

public struct AnkiImportSummary: Codable, Sendable, Equatable {
    public let studySetID: String
    public let studySetTitle: String
    public let deckName: String
    public let importedNodeCount: Int
    public let importedCardCount: Int
    public let importedRevlogCount: Int
    public let importedMediaCount: Int

    public init(
        studySetID: String,
        studySetTitle: String,
        deckName: String,
        importedNodeCount: Int,
        importedCardCount: Int,
        importedRevlogCount: Int,
        importedMediaCount: Int
    ) {
        self.studySetID = studySetID
        self.studySetTitle = studySetTitle
        self.deckName = deckName
        self.importedNodeCount = importedNodeCount
        self.importedCardCount = importedCardCount
        self.importedRevlogCount = importedRevlogCount
        self.importedMediaCount = importedMediaCount
    }
}

public enum AnkiExportError: LocalizedError, Sendable {
    case sqliteFailure(String)
    case serializationFailure(String)
    case invalidPackageVerification(String)

    public var errorDescription: String? {
        switch self {
        case .sqliteFailure(let msg): return "Anki SQLite builder error: \(msg)"
        case .serializationFailure(let msg): return "Anki JSON metadata error: \(msg)"
        case .invalidPackageVerification(let msg): return "Anki .apkg verification failed: \(msg)"
        }
    }
}

public enum AnkiApkgExporter {
    public static let basicModelID: Int64 = 1_709_880_101_001
    public static let clozeModelID: Int64 = 1_709_880_101_002
    public static let customDeckID: Int64 = 1_709_880_202_001

    @discardableResult
    public static func exportPackage(
        studySet: StudySet,
        documents: [MarginDocument],
        nodes: [MindMapNode],
        excerpts: [Excerpt],
        flashcards: [Flashcard],
        reviewLogs: [ReviewLog] = [],
        excerptRepresentatives: [String: String] = [:],
        to destinationURL: URL,
        options: AnkiExportOptions = .init()
    ) throws -> AnkiExportSummary {
        let explicitDeckOption = (options.deckName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let explicitFilterOption = (options.filterDeckName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let effectiveDeckName = explicitDeckOption
            ?? explicitFilterOption
            ?? "AexusMarginReader::\(studySet.title)"

        let docMap = Dictionary(documents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nodeMap = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let excerptMap = Dictionary(excerpts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let effectiveScopedNodeIDs: Set<String>? = {
            var result: Set<String>? = nil
            if let rootID = options.rootNodeID {
                if nodeMap[rootID] != nil {
                    var childrenMap: [String: [String]] = [:]
                    for n in nodes {
                        if let pid = n.parentID, pid != n.id {
                            childrenMap[pid, default: []].append(n.id)
                        }
                        if let oid = n.childMindMapOwnerID, oid != n.id {
                            childrenMap[oid, default: []].append(n.id)
                        }
                    }
                    var reachable: Set<String> = [rootID]
                    var stack = [rootID]
                    while let cur = stack.popLast() {
                        for k in childrenMap[cur] ?? [] where reachable.insert(k).inserted {
                            stack.append(k)
                        }
                    }
                    result = reachable
                } else {
                    result = Set<String>()
                }
            }
            if let sel = options.selectedNodeIDs {
                result = result.map { $0.intersection(sel) } ?? sel
            }
            return result
        }()

        let scopedFlashcards: [Flashcard] = flashcards.filter { card in
            guard let scoped = effectiveScopedNodeIDs else { return true }
            if let nid = card.sourceNodeID, scoped.contains(nid) {
                return true
            }
            if let eid = card.sourceExcerptID,
               let linkedNID = excerptMap[eid]?.linkedNodeID,
               scoped.contains(linkedNID) {
                return true
            }
            return false
        }

        // Renaming the exported deck must not silently filter its source cards.
        let requestedDeckFilter = explicitFilterOption

        var candidateCards: [Flashcard] = scopedFlashcards.filter { card in
            if let requestedDeckFilter, card.deckName != requestedDeckFilter {
                return false
            }
            return true
        }

        if let requestedDeckFilter, !flashcards.isEmpty, candidateCards.isEmpty {
            throw AnkiExportError.invalidPackageVerification("No flashcards found matching deck '\(requestedDeckFilter)' in StudySet '\(studySet.title)'.")
        }

        if candidateCards.isEmpty &&
           requestedDeckFilter == nil &&
           (flashcards.isEmpty || effectiveScopedNodeIDs != nil) &&
           options.autoSynthesizeFromMindMapWhenNoFlashcards {
            candidateCards = synthesizeFlashcards(
                studySet: studySet,
                nodes: nodes,
                excerpts: excerpts,
                selectedNodeIDs: effectiveScopedNodeIDs,
                deckName: effectiveDeckName, excerptRepresentatives: excerptRepresentatives
            )
        }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("anki_export_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let sqliteURL = tempDir.appendingPathComponent("collection.anki2")

        var mediaIndexMap: [String: String] = [:]
        var mediaPathToArchiveName: [String: String] = [:]
        var mediaEntries: [MarginZipEntry] = []

        func registerMediaFile(_ rawPath: String?) -> String? {
            guard options.includeMediaImages, let rawPath, !rawPath.isEmpty else { return nil }
            let expanded = (rawPath as NSString).expandingTildeInPath
            if let existing = mediaPathToArchiveName[expanded] {
                return existing
            }
            guard fm.fileExists(atPath: expanded),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: expanded)),
                  !data.isEmpty else {
                return nil
            }
            let slotIndex = mediaEntries.count
            let ext = URL(fileURLWithPath: expanded).pathExtension.isEmpty ? "png" : URL(fileURLWithPath: expanded).pathExtension.lowercased()
            let ankiMediaFilename = "margin_\(slotIndex)_\(abs(expanded.hashValue) % 100_000).\(ext)"
            let slotKey = String(slotIndex)
            mediaIndexMap[slotKey] = ankiMediaFilename
            mediaPathToArchiveName[expanded] = ankiMediaFilename
            mediaEntries.append(MarginZipEntry(path: slotKey, data: data))
            return ankiMediaFilename
        }

        let nowSec = Int64(Date().timeIntervalSince1970)
        let nowMs = nowSec * 1000
        let collectionCreationDayStartSec = (nowSec / 86_400) * 86_400

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(sqliteURL.path, &db, openFlags, nil) == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let db { sqlite3_close(db) }
            throw AnkiExportError.sqliteFailure(msg)
        }

        var noteCount = 0
        var totalCardCount = 0
        var clozeCount = 0
        var basicCount = 0
        var writtenRevlogs = 0

        do {
            try execSQL(db, """
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            PRAGMA temp_store = MEMORY;
            PRAGMA encoding = "UTF-8";

            CREATE TABLE col (
                id integer primary key,
                crt integer not null,
                mod integer not null,
                scm integer not null,
                ver integer not null,
                dty integer not null,
                usn integer not null,
                ls integer not null,
                conf text not null,
                models text not null,
                decks text not null,
                dconf text not null,
                tags text not null
            );

            CREATE TABLE notes (
                id integer primary key,
                guid text not null,
                mid integer not null,
                mod integer not null,
                usn integer not null,
                tags text not null,
                flds text not null,
                sfld integer not null,
                csum integer not null,
                flags integer not null,
                data text not null
            );

            CREATE TABLE cards (
                id integer primary key,
                nid integer not null,
                did integer not null,
                ord integer not null,
                mod integer not null,
                usn integer not null,
                type integer not null,
                queue integer not null,
                due integer not null,
                ivl integer not null,
                factor integer not null,
                reps integer not null,
                lapses integer not null,
                left integer not null,
                odue integer not null,
                odid integer not null,
                flags integer not null,
                data text not null
            );

            CREATE TABLE revlog (
                id integer primary key,
                cid integer not null,
                usn integer not null,
                ease integer not null,
                ivl integer not null,
                lastIvl integer not null,
                factor integer not null,
                time integer not null,
                type integer not null
            );

            CREATE TABLE graves (
                usn integer not null,
                oid integer not null,
                type integer not null
            );
            """)

            let confJSON = try serializeJSONString(buildConfObject(activeDeckID: customDeckID, basicModelID: basicModelID))
            let modelsJSON = try serializeJSONString(buildModelsObject(nowSec: nowSec, deckID: customDeckID))
            let decksJSON = try serializeJSONString(buildDecksObject(deckID: customDeckID, deckName: effectiveDeckName, nowSec: nowSec))
            let dconfJSON = try serializeJSONString(buildDeckConfObject(nowSec: nowSec))

            var colStmt: OpaquePointer?
            let colSQL = "INSERT INTO col VALUES (1, ?, ?, ?, 11, 0, -1, 0, ?, ?, ?, ?, '{}');"
            guard sqlite3_prepare_v2(db, colSQL, -1, &colStmt, nil) == SQLITE_OK else {
                throw AnkiExportError.sqliteFailure(lastErr(db))
            }
            sqlite3_bind_int64(colStmt, 1, collectionCreationDayStartSec)
            sqlite3_bind_int64(colStmt, 2, nowMs)
            sqlite3_bind_int64(colStmt, 3, nowMs)
            bindUTF8(colStmt, 4, confJSON)
            bindUTF8(colStmt, 5, modelsJSON)
            bindUTF8(colStmt, 6, decksJSON)
            bindUTF8(colStmt, 7, dconfJSON)
            guard sqlite3_step(colStmt) == SQLITE_DONE else {
                sqlite3_finalize(colStmt)
                throw AnkiExportError.sqliteFailure(lastErr(db))
            }
            sqlite3_finalize(colStmt)

            try execSQL(db, "BEGIN TRANSACTION;")

            var noteStmt: OpaquePointer?
            let noteSQL = "INSERT INTO notes VALUES (?, ?, ?, ?, -1, ?, ?, ?, ?, 0, '');"
            guard sqlite3_prepare_v2(db, noteSQL, -1, &noteStmt, nil) == SQLITE_OK else {
                throw AnkiExportError.sqliteFailure(lastErr(db))
            }
            defer { sqlite3_finalize(noteStmt) }

            var cardStmt: OpaquePointer?
            let cardSQL = "INSERT INTO cards VALUES (?, ?, ?, ?, ?, -1, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0, 0, '');"
            guard sqlite3_prepare_v2(db, cardSQL, -1, &cardStmt, nil) == SQLITE_OK else {
                throw AnkiExportError.sqliteFailure(lastErr(db))
            }
            defer { sqlite3_finalize(cardStmt) }

            var nextNoteID = nowMs
            var nextCardID = nowMs
            var cardIDMapping: [String: Int64] = [:]

            for fc in candidateCards {
                nextNoteID += 1
                let nid = nextNoteID

                let linkedNode = fc.sourceNodeID.flatMap { nodeMap[$0] }
                let linkedExcerpt = (fc.sourceExcerptID ?? linkedNode?.excerptID).flatMap { excerptMap[$0] }
                let docID = fc.documentID ?? linkedNode?.documentID ?? linkedExcerpt?.documentID
                let pageIndex = fc.pageIndex ?? linkedNode?.pageIndex ?? linkedExcerpt?.pageIndex
                let swatchHeaderHex = Self.swatchHeaderHex(for: fc.colorIndex)

                var mediaHTMLFragments: [String] = []
                let primaryImgPath = fc.imagePath ?? linkedNode?.imagePath ?? linkedExcerpt?.imagePath
                let mergedImagePaths = (linkedNode?.mergedExcerptIDs ?? []).compactMap { excerptMap[$0]?.imagePath }
                let commentImagePaths = (linkedNode?.comments ?? [])
                    .filter { $0.kind == .image || $0.kind == .drawing }
                    .compactMap(\.imagePath)
                let imagePaths = [primaryImgPath].compactMap { $0 } + mergedImagePaths + commentImagePaths
                var includedMediaNames = Set<String>()
                for imagePath in imagePaths {
                    guard let archivedName = registerMediaFile(imagePath),
                          includedMediaNames.insert(archivedName).inserted else { continue }
                    mediaHTMLFragments.append(#"<div class="mn-media"><img src="\#(archivedName)"></div>"#)
                }

                let citationHTML: String = {
                    guard options.includeSourceCitationFooter, let pageIndex else { return "" }
                    let docTitle = docID.flatMap { docMap[$0]?.title } ?? studySet.title
                    return #"<div class="mn-source">📖 \#(escapeHTML(docTitle)) · p. \#(pageIndex + 1)</div>"#
                }()

                let clozeSource: String = {
                    if !fc.clozeMarkup.isEmpty {
                        return ProgressiveClozeEngine.normalizeMarkup(fc.clozeMarkup)
                    }
                    let normalizedPrompt = ProgressiveClozeEngine.normalizeMarkup(fc.frontPrompt)
                    if normalizedPrompt.contains("{{c") {
                        return normalizedPrompt
                    }
                    if fc.questionMode == .cloze {
                        let normalizedBack = ProgressiveClozeEngine.normalizeMarkup(fc.backContent)
                        if normalizedBack.contains("{{c") {
                            return normalizedBack
                        }
                    }
                    return ""
                }()
                let clozeOrdinals = extractClozeOrdinals(from: clozeSource)
                let isCloze = !clozeOrdinals.isEmpty

                let mid = isCloze ? clozeModelID : basicModelID
                let flds: String
                let sortFieldText: String

                if isCloze {
                    let headerPrefix = fc.frontTitle.isEmpty ? "" : #"<div class="mn-title" style="border-left-color:\#(swatchHeaderHex);">\#(convertNewlinesAndMathToHTML(fc.frontTitle))</div>"#
                    let clozeHTML = headerPrefix + #"<div class="mn-cloze-body">\#(convertNewlinesAndMathToHTML(clozeSource))</div>"# + mediaHTMLFragments.joined()
                    let extraBody = appendingExcerptComments(
                        to: fc.backContent, primaryExcerptID: linkedExcerpt?.id,
                        mergedExcerptIDs: linkedNode?.mergedExcerptIDs ?? [], excerptMap: excerptMap
                    )
                    let extraHTML = convertNewlinesAndMathToHTML(extraBody) + citationHTML
                    flds = "\(clozeHTML)\u{001F}\(extraHTML)"
                    sortFieldText = stripHTML(clozeHTML)
                } else {
                    let titleText = fc.frontTitle.isEmpty ? fc.frontPrompt : fc.frontTitle
                    let promptSub = (!fc.frontPrompt.isEmpty && fc.frontPrompt != titleText)
                        ? #"<div class="mn-prompt">\#(convertNewlinesAndMathToHTML(fc.frontPrompt))</div>"#
                        : ""
                    let frontHTML = #"<div class="mn-title" style="border-left-color:\#(swatchHeaderHex);">\#(convertNewlinesAndMathToHTML(titleText))</div>"# + promptSub
                    let rawBackBody = fc.backContent.isEmpty ? (linkedNode?.bodyText ?? linkedExcerpt?.text ?? "") : fc.backContent
                    let backBody = appendingExcerptComments(
                        to: rawBackBody, primaryExcerptID: linkedExcerpt?.id,
                        mergedExcerptIDs: linkedNode?.mergedExcerptIDs ?? [], excerptMap: excerptMap
                    )
                    let backHTML = #"<div class="mn-answer">\#(convertNewlinesAndMathToHTML(backBody))</div>"# + mediaHTMLFragments.joined() + citationHTML
                    flds = "\(frontHTML)\u{001F}\(backHTML)"
                    sortFieldText = stripHTML(frontHTML)
                }

                let sanitizedTags = fc.tags
                    .map { $0.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "#", with: "") }
                    .filter { !$0.isEmpty }
                let ankiTagStr = sanitizedTags.isEmpty ? "" : " \(sanitizedTags.joined(separator: " ")) "
                let guid = makeAnkiGUID(from: fc.id)
                let csum = computeFieldChecksum(sortFieldText)

                sqlite3_reset(noteStmt)
                sqlite3_clear_bindings(noteStmt)
                sqlite3_bind_int64(noteStmt, 1, nid)
                bindUTF8(noteStmt, 2, guid)
                sqlite3_bind_int64(noteStmt, 3, mid)
                sqlite3_bind_int64(noteStmt, 4, nowSec)
                bindUTF8(noteStmt, 5, ankiTagStr)
                bindUTF8(noteStmt, 6, flds)
                bindUTF8(noteStmt, 7, sortFieldText)
                sqlite3_bind_int64(noteStmt, 8, csum)
                guard sqlite3_step(noteStmt) == SQLITE_DONE else {
                    throw AnkiExportError.sqliteFailure(lastErr(db))
                }
                noteCount += 1

                let ordinals: [Int] = isCloze ? clozeOrdinals.map { max(0, $0 - 1) } : [0]
                for (ordOffset, ord) in ordinals.enumerated() {
                    nextCardID += 1
                    let cid = nextCardID
                    if ordOffset == 0 {
                        cardIDMapping[fc.id] = cid
                    }

                    let (cardType, cardQueue, cardDue, cardIvl, cardFactor, cardReps, cardLapses) = mapSchedulingToAnki(
                        card: fc,
                        ordinalPosition: totalCardCount + 1,
                        collectionCreationSec: collectionCreationDayStartSec,
                        preserveProgress: options.includeSchedulingProgress
                    )

                    sqlite3_reset(cardStmt)
                    sqlite3_clear_bindings(cardStmt)
                    sqlite3_bind_int64(cardStmt, 1, cid)
                    sqlite3_bind_int64(cardStmt, 2, nid)
                    sqlite3_bind_int64(cardStmt, 3, customDeckID)
                    sqlite3_bind_int(cardStmt, 4, Int32(ord))
                    sqlite3_bind_int64(cardStmt, 5, nowSec)
                    sqlite3_bind_int(cardStmt, 6, Int32(cardType))
                    sqlite3_bind_int(cardStmt, 7, Int32(cardQueue))
                    sqlite3_bind_int64(cardStmt, 8, cardDue)
                    sqlite3_bind_int(cardStmt, 9, Int32(cardIvl))
                    sqlite3_bind_int(cardStmt, 10, Int32(cardFactor))
                    sqlite3_bind_int(cardStmt, 11, Int32(cardReps))
                    sqlite3_bind_int(cardStmt, 12, Int32(cardLapses))
                    guard sqlite3_step(cardStmt) == SQLITE_DONE else {
                        throw AnkiExportError.sqliteFailure(lastErr(db))
                    }

                    totalCardCount += 1
                    if isCloze { clozeCount += 1 } else { basicCount += 1 }
                }
            }

            if options.includeReviewHistory && !reviewLogs.isEmpty {
                var revStmt: OpaquePointer?
                let revSQL = "INSERT INTO revlog VALUES (?, ?, -1, ?, ?, ?, ?, ?, ?);"
                guard sqlite3_prepare_v2(db, revSQL, -1, &revStmt, nil) == SQLITE_OK else {
                    throw AnkiExportError.sqliteFailure(lastErr(db))
                }
                defer { sqlite3_finalize(revStmt) }

                var usedRevIDs = Set<Int64>()
                for log in reviewLogs {
                    guard let cid = cardIDMapping[log.cardID] else { continue }
                    var revID = Int64(log.reviewedAt.timeIntervalSince1970 * 1000.0)
                    while usedRevIDs.contains(revID) {
                        revID += 1
                    }
                    usedRevIDs.insert(revID)

                    let ease = max(1, min(4, log.rating.rawValue))
                    let ivl = max(1, Int32(round(log.scheduledDays)))
                    let lastIvl = max(0, Int32(round(log.stabilityBefore)))
                    let factor = Int32(max(1300, round((11.0 - log.difficultyAfter) * 250.0)))
                    let duration = max(100, min(60_000, log.durationMs))
                    let revType = min(3, max(0, log.stateBefore.rawValue))

                    sqlite3_reset(revStmt)
                    sqlite3_clear_bindings(revStmt)
                    sqlite3_bind_int64(revStmt, 1, revID)
                    sqlite3_bind_int64(revStmt, 2, cid)
                    sqlite3_bind_int(revStmt, 3, Int32(ease))
                    sqlite3_bind_int(revStmt, 4, ivl)
                    sqlite3_bind_int(revStmt, 5, lastIvl)
                    sqlite3_bind_int(revStmt, 6, factor)
                    sqlite3_bind_int(revStmt, 7, Int32(duration))
                    sqlite3_bind_int(revStmt, 8, Int32(revType))
                    if sqlite3_step(revStmt) == SQLITE_DONE {
                        writtenRevlogs += 1
                    }
                }
            }

            try execSQL(db, """
            CREATE INDEX ix_notes_usn ON notes (usn);
            CREATE INDEX ix_cards_usn ON cards (usn);
            CREATE INDEX ix_revlog_usn ON revlog (usn);
            CREATE INDEX ix_cards_nid ON cards (nid);
            CREATE INDEX ix_cards_sched ON cards (did, queue, due);
            CREATE INDEX ix_revlog_cid ON revlog (cid);
            CREATE INDEX ix_notes_csum ON notes (csum);
            COMMIT;
            """)
        } catch {
            sqlite3_close(db)
            throw error
        }

        sqlite3_close(db)

        let collectionBytes = try Data(contentsOf: sqliteURL)
        let mediaJSONBytes = mediaIndexMap.isEmpty
            ? Data("{}".utf8)
            : try JSONSerialization.data(withJSONObject: mediaIndexMap, options: [.sortedKeys])

        var zipEntries: [MarginZipEntry] = [
            MarginZipEntry(path: "collection.anki2", data: collectionBytes),
            MarginZipEntry(path: "media", data: mediaJSONBytes)
        ]
        zipEntries.append(contentsOf: mediaEntries)

        try MarginZipArchive.writeArchive(entries: zipEntries, to: destinationURL, compress: true)
        let attrs = try? fm.attributesOfItem(atPath: destinationURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return AnkiExportSummary(
            outputPath: destinationURL.path,
            deckName: effectiveDeckName,
            noteCount: noteCount,
            cardCount: totalCardCount,
            clozeCardCount: clozeCount,
            basicCardCount: basicCount,
            mediaFileCount: mediaEntries.count,
            revlogCount: writtenRevlogs,
            byteSize: size
        )
    }

    /// Builds in-memory Anki `.apkg` ZIP entries (`collection.anki2`, `media`, `0..N`) for `.opkg` dual packaging.
    internal static func buildPackageEntries(
        studySet: StudySet,
        documents: [MarginDocument],
        nodes: [MindMapNode],
        excerpts: [Excerpt],
        flashcards: [Flashcard],
        reviewLogs: [ReviewLog] = [],
        excerptRepresentatives: [String: String] = [:],
        options: AnkiExportOptions = .init()
    ) throws -> (entries: [MarginZipEntry], summary: AnkiExportSummary) {
        let fm = FileManager.default
        let tmpApkg = fm.temporaryDirectory.appendingPathComponent("opkg_anki_\(UUID().uuidString).apkg")
        defer { try? fm.removeItem(at: tmpApkg) }
        let summary = try exportPackage(
            studySet: studySet,
            documents: documents,
            nodes: nodes,
            excerpts: excerpts,
            flashcards: flashcards,
            reviewLogs: reviewLogs, excerptRepresentatives: excerptRepresentatives,
            to: tmpApkg,
            options: options
        )
        let raw = try Data(contentsOf: tmpApkg)
        let map = try MarginZipArchive.unarchive(data: raw)
        let sortedKeys = map.keys.sorted { lhs, rhs in
            if lhs == "collection.anki2" { return true }
            if rhs == "collection.anki2" { return false }
            if lhs == "media" { return true }
            if rhs == "media" { return false }
            return lhs < rhs
        }
        let entries = sortedKeys.compactMap { k -> MarginZipEntry? in
            guard let d = map[k] else { return nil }
            return MarginZipEntry(path: k, data: d)
        }
        return (entries, summary)
    }

    public static func verifyPackage(at url: URL) throws -> AnkiExportSummary {
        let raw = try Data(contentsOf: url)
        let unpacked = try MarginZipArchive.unarchive(data: raw)
        let colDataOpt = unpacked["collection.anki2"] ?? unpacked["collection.anki21"]
        guard let colData = colDataOpt, !colData.isEmpty else {
            throw AnkiExportError.invalidPackageVerification("Missing collection.anki2 in .apkg/.opkg")
        }
        guard let mediaData = unpacked["media"],
              let mediaObj = try? JSONSerialization.jsonObject(with: mediaData) as? [String: String] else {
            throw AnkiExportError.invalidPackageVerification("Invalid or missing media JSON in .apkg/.opkg")
        }

        let tmpSQL = FileManager.default.temporaryDirectory.appendingPathComponent("verify_\(UUID().uuidString).anki2")
        try colData.write(to: tmpSQL)
        defer { try? FileManager.default.removeItem(at: tmpSQL) }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tmpSQL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw AnkiExportError.invalidPackageVerification("Cannot open collection.anki2 with SQLite3")
        }
        defer { sqlite3_close(db) }

        func scalarCount(_ sql: String) -> Int {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int(stmt, 0))
        }

        let colRows = scalarCount("SELECT COUNT(*) FROM col;")
        guard colRows == 1 else {
            throw AnkiExportError.invalidPackageVerification("Expected 1 row in col, found \(colRows)")
        }

        let notesCount = scalarCount("SELECT COUNT(*) FROM notes;")
        let cardsCount = scalarCount("SELECT COUNT(*) FROM cards;")
        let clozeCards = scalarCount("SELECT COUNT(*) FROM cards c JOIN notes n ON c.nid = n.id WHERE n.mid = \(clozeModelID) OR n.flds LIKE '%{{c%::%';")
        let revCount = scalarCount("SELECT COUNT(*) FROM revlog;")

        let resolvedDeckName: String = {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "SELECT decks FROM col LIMIT 1;", -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW,
                  let ptr = sqlite3_column_text(stmt, 0) else {
                return "Default"
            }
            let decksJSON = String(cString: ptr)
            guard let data = decksJSON.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "Default"
            }
            var fallbackName: String?
            for (deckID, rawObj) in dict.sorted(by: { $0.key < $1.key }) {
                guard let obj = rawObj as? [String: Any],
                      let name = obj["name"] as? String,
                      !name.isEmpty else { continue }
                if deckID != "1" && name != "Default" {
                    return name
                }
                if fallbackName == nil {
                    fallbackName = name
                }
            }
            return fallbackName ?? "Default"
        }()

        return AnkiExportSummary(
            outputPath: url.path,
            deckName: resolvedDeckName,
            noteCount: notesCount,
            cardCount: cardsCount,
            clozeCardCount: clozeCards,
            basicCardCount: max(0, cardsCount - clozeCards),
            mediaFileCount: mediaObj.count,
            revlogCount: revCount,
            byteSize: Int64(raw.count)
        )
    }

    // MARK: - Native Anki `.apkg` / Pure `.opkg` Importer (`collection.anki2` / `collection.anki21`)

    @discardableResult
    public static func importPackage(
        from url: URL,
        into database: MarginDatabase,
        targetFolderID: String? = nil,
        customTitle: String? = nil
    ) throws -> (summary: AnkiImportSummary, studySet: StudySet) {
        let raw = try Data(contentsOf: url)
        let unpacked = try MarginZipArchive.unarchive(data: raw)
        guard let colData = unpacked["collection.anki21"] ?? unpacked["collection.anki2"], !colData.isEmpty else {
            throw AnkiExportError.invalidPackageVerification("Missing collection.anki2 / collection.anki21 in \(url.lastPathComponent)")
        }

        let fm = FileManager.default
        let mediaDir = database.mediaDirectoryURL
        try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        var importedMediaByName: [String: String] = [:]
        if let mediaData = unpacked["media"],
           let mediaMap = try? JSONSerialization.jsonObject(with: mediaData) as? [String: String] {
            for (slotKey, origFilename) in mediaMap {
                guard let blob = unpacked[slotKey], !blob.isEmpty else { continue }
                let safeOrig = URL(fileURLWithPath: origFilename).lastPathComponent
                    .replacingOccurrences(of: " ", with: "_")
                let destFile = mediaDir.appendingPathComponent("anki_\(UUID().uuidString.prefix(8))_\(safeOrig.isEmpty ? "img.png" : safeOrig)")
                try blob.write(to: destFile, options: .atomic)
                importedMediaByName[origFilename] = destFile.path
            }
        }

        let tmpSQL = fm.temporaryDirectory.appendingPathComponent("anki_import_\(UUID().uuidString).anki2")
        try colData.write(to: tmpSQL, options: .atomic)
        defer { try? fm.removeItem(at: tmpSQL) }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tmpSQL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw AnkiExportError.sqliteFailure("Cannot open Anki SQLite database for import")
        }
        defer { sqlite3_close(db) }

        func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
            guard let ptr = sqlite3_column_text(stmt, idx) else { return "" }
            return String(cString: ptr)
        }

        var collectionCreationSec: Int64 = Int64(Date().timeIntervalSince1970)
        var parsedDeckName: String?
        var clozeModelIDs: Set<Int64> = [clozeModelID]

        var colStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT crt, models, decks FROM col LIMIT 1;", -1, &colStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(colStmt) }
            if sqlite3_step(colStmt) == SQLITE_ROW {
                collectionCreationSec = sqlite3_column_int64(colStmt, 0)
                let modelsStr = colText(colStmt, 1)
                if let mData = modelsStr.data(using: .utf8),
                   let mDict = try? JSONSerialization.jsonObject(with: mData) as? [String: Any] {
                    for (k, v) in mDict {
                        if let mObj = v as? [String: Any],
                           let mType = mObj["type"] as? Int,
                           mType == 1,
                           let mid = Int64(k) {
                            clozeModelIDs.insert(mid)
                        }
                    }
                }
                let decksStr = colText(colStmt, 2)
                if let dData = decksStr.data(using: .utf8),
                   let dDict = try? JSONSerialization.jsonObject(with: dData) as? [String: Any] {
                    for (_, v) in dDict {
                        if let dObj = v as? [String: Any],
                           let name = dObj["name"] as? String,
                           !name.isEmpty,
                           name != "Default" {
                            parsedDeckName = name
                            break
                        }
                    }
                }
            }
        }

        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let rawDeck = parsedDeckName ?? fallbackTitle
        let cleanTitle: String = {
            if let customTitle, !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let sepRange = rawDeck.range(of: "::", options: .backwards) {
                let leaf = String(rawDeck[sepRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !leaf.isEmpty { return leaf }
            }
            return rawDeck.isEmpty ? "Imported Deck" : rawDeck
        }()

        let studySetID = UUID().uuidString
        let studySet = StudySet(
            id: studySetID,
            title: cleanTitle,
            layoutStyle: .treeRight,
            folderID: targetFolderID,
            tags: ["anki-import"]
        )

        struct ImportedAnkiNote {
            let nid: Int64
            let mid: Int64
            let tags: [String]
            let fields: [String]
        }
        var notesByID: [Int64: ImportedAnkiNote] = [:]
        var orderedNoteIDs: [Int64] = []

        var noteStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, mid, tags, flds FROM notes ORDER BY id ASC;", -1, &noteStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(noteStmt) }
            while sqlite3_step(noteStmt) == SQLITE_ROW {
                let nid = sqlite3_column_int64(noteStmt, 0)
                let mid = sqlite3_column_int64(noteStmt, 1)
                let rawTags = colText(noteStmt, 2)
                let rawFlds = colText(noteStmt, 3)
                let tags = rawTags
                    .split(whereSeparator: { $0.isWhitespace })
                    .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
                    .filter { !$0.isEmpty }
                let fields = rawFlds.components(separatedBy: "\u{001F}")
                notesByID[nid] = ImportedAnkiNote(nid: nid, mid: mid, tags: tags, fields: fields)
                orderedNoteIDs.append(nid)
            }
        }

        let rootNodeID = UUID().uuidString
        var rawNodes: [MindMapNode] = [
            MindMapNode(
                id: rootNodeID,
                studySetID: studySetID,
                parentID: nil,
                title: cleanTitle,
                bodyText: "导入自 \(url.lastPathComponent)",
                colorIndex: 2,
                sortOrder: 0
            )
        ]

        var nodeIDByAnkiNID: [Int64: String] = [:]
        var noteMetaByNID: [Int64: (title: String, prompt: String, back: String, cloze: String, imgPath: String?, colorIdx: Int, tags: [String], isCloze: Bool)] = [:]

        for (idx, nid) in orderedNoteIDs.enumerated() {
            guard let note = notesByID[nid] else { continue }
            let f0 = note.fields.first ?? ""
            let f1 = note.fields.count > 1 ? note.fields[1] : ""
            let imgPath = extractFirstImageSrc(from: f0 + "\n" + f1).flatMap { importedMediaByName[$0] }
            let colorIdx = matchSwatchIndexFromHTML(f0) ?? (idx % 6)
            let stripped0 = htmlToPlainWithMath(f0)
            let stripped1 = stripImportedCitationFooter(htmlToPlainWithMath(f1))
            let isCloze = clozeModelIDs.contains(note.mid) || stripped0.contains("{{c") || stripped0.contains("{{C")

            let extractedTitle = extractDivText(className: "mn-title", from: f0)
            let extractedClozeBody = extractDivText(className: "mn-cloze-body", from: f0)
            let resolvedCloze: String = {
                guard isCloze else { return "" }
                let candidate = !(extractedClozeBody ?? "").isEmpty ? extractedClozeBody! : stripped0
                return ProgressiveClozeEngine.normalizeMarkup(candidate)
            }()
            let resolvedTitle: String = {
                if let t = extractedTitle, !t.isEmpty { return t }
                if isCloze {
                    let preview = ProgressiveClozeEngine.maskedPlainPreview(resolvedCloze)
                    let firstLine = preview.components(separatedBy: .newlines).first ?? preview
                    return firstLine.count > 48 ? String(firstLine.prefix(48)) + "…" : (firstLine.isEmpty ? "重点填空 #\(idx + 1)" : firstLine)
                }
                let firstLine = stripped0.components(separatedBy: .newlines).first ?? stripped0
                return firstLine.isEmpty ? "卡片 #\(idx + 1)" : firstLine
            }()
            let resolvedBack: String = {
                if isCloze {
                    let plainCloze = ProgressiveClozeEngine.parse(resolvedCloze).plainText
                    if !stripped1.isEmpty && stripped1 != plainCloze {
                        return plainCloze.isEmpty ? stripped1 : "\(plainCloze)\n\n\(stripped1)"
                    }
                    return plainCloze
                }
                return stripped1
            }()
            let resolvedPrompt: String = isCloze
                ? ProgressiveClozeEngine.maskedPlainPreview(resolvedCloze)
                : (stripped0.isEmpty ? resolvedTitle : stripped0)

            let mNodeID = UUID().uuidString
            nodeIDByAnkiNID[nid] = mNodeID
            noteMetaByNID[nid] = (resolvedTitle, resolvedPrompt, resolvedBack, resolvedCloze, imgPath, colorIdx, note.tags, isCloze)

            rawNodes.append(
                MindMapNode(
                    id: mNodeID,
                    studySetID: studySetID,
                    parentID: rootNodeID,
                    title: resolvedTitle,
                    bodyText: isCloze ? resolvedCloze : resolvedBack,
                    imagePath: imgPath,
                    tags: note.tags,
                    colorIndex: colorIdx,
                    sortOrder: idx + 1
                )
            )
        }

        let positionedNodes = MindMapEngineServices.computeLayout(style: .treeRight, nodes: rawNodes)

        var importedCards: [Flashcard] = []
        var cardIDByAnkiCID: [Int64: String] = [:]
        var cardStateByAnkiCID: [Int64: Flashcard] = [:]

        var cardStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "SELECT id, nid, ord, type, queue, due, ivl, factor, reps, lapses FROM cards ORDER BY id ASC;",
            -1,
            &cardStmt,
            nil
        ) == SQLITE_OK {
            defer { sqlite3_finalize(cardStmt) }
            let now = Date()
            while sqlite3_step(cardStmt) == SQLITE_ROW {
                let cid = sqlite3_column_int64(cardStmt, 0)
                let nid = sqlite3_column_int64(cardStmt, 1)
                let ord = Int(sqlite3_column_int(cardStmt, 2))
                let cType = Int(sqlite3_column_int(cardStmt, 3))
                let dueVal = sqlite3_column_int64(cardStmt, 5)
                let ivlVal = Int(sqlite3_column_int(cardStmt, 6))
                let factorVal = Int(sqlite3_column_int(cardStmt, 7))
                let repsVal = max(0, Int(sqlite3_column_int(cardStmt, 8)))
                let lapsesVal = max(0, Int(sqlite3_column_int(cardStmt, 9)))

                guard let meta = noteMetaByNID[nid] else { continue }
                let mappedState: FlashcardState = {
                    switch cType {
                    case 1: return .learning
                    case 2: return .review
                    case 3: return .relearning
                    default: return .new
                    }
                }()
                let mappedDueAt: Date = {
                    switch mappedState {
                    case .new:
                        return now
                    case .learning, .relearning:
                        if dueVal > 100_000_000 {
                            return Date(timeIntervalSince1970: TimeInterval(dueVal))
                        }
                        return now
                    case .review:
                        let sec = collectionCreationSec + dueVal * 86_400
                        return Date(timeIntervalSince1970: TimeInterval(sec))
                    }
                }()
                let schedDays = mappedState == .review ? Double(max(1, ivlVal)) : (ivlVal > 0 ? Double(ivlVal) : 0.0)
                let ease = factorVal >= 1300 ? (Double(factorVal) / 1000.0) : 2.5
                let stability = schedDays > 0 ? schedDays : 0.0
                let difficulty = min(10.0, max(1.0, 11.0 - (ease * 4.0)))

                let scopedCloze: String = {
                    guard meta.isCloze else { return "" }
                    return meta.cloze
                }()
                let scopedPrompt: String = {
                    guard meta.isCloze else { return meta.prompt }
                    let targetIdx = ord + 1
                    let parsed = ProgressiveClozeEngine.parse(meta.cloze)
                    if parsed.orderedGroupIndices.contains(targetIdx) {
                        return ProgressiveClozeEngine.maskedPlainPreview(meta.cloze, activeTargetGroup: targetIdx)
                    }
                    return meta.prompt
                }()

                let newCardID = UUID().uuidString
                let fc = Flashcard(
                    id: newCardID,
                    studySetID: studySetID,
                    deckName: rawDeck.isEmpty ? cleanTitle : rawDeck,
                    sourceNodeID: nodeIDByAnkiNID[nid],
                    questionMode: meta.isCloze ? .cloze : .titleToContent,
                    frontTitle: meta.title,
                    frontPrompt: scopedPrompt,
                    backContent: meta.back,
                    clozeMarkup: scopedCloze,
                    imagePath: meta.imgPath,
                    tags: meta.tags,
                    colorIndex: meta.colorIdx,
                    stability: stability,
                    difficulty: mappedState == .new ? 5.0 : difficulty,
                    elapsedDays: 0,
                    scheduledDays: schedDays,
                    reps: repsVal,
                    lapses: lapsesVal,
                    state: mappedState,
                    sm2EaseFactor: ease,
                    sm2Interval: schedDays,
                    dueAt: mappedDueAt,
                    lastReviewedAt: repsVal > 0 ? now : nil
                )
                importedCards.append(fc)
                cardIDByAnkiCID[cid] = newCardID
                cardStateByAnkiCID[cid] = fc
            }
        }

        var importedLogs: [ReviewLog] = []
        var revStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "SELECT id, cid, ease, ivl, lastIvl, factor, time, type FROM revlog ORDER BY id ASC;",
            -1,
            &revStmt,
            nil
        ) == SQLITE_OK {
            defer { sqlite3_finalize(revStmt) }
            while sqlite3_step(revStmt) == SQLITE_ROW {
                let revIDMs = sqlite3_column_int64(revStmt, 0)
                let cid = sqlite3_column_int64(revStmt, 1)
                guard let mappedCardID = cardIDByAnkiCID[cid],
                      let mappedCard = cardStateByAnkiCID[cid] else { continue }
                let easeRaw = Int(sqlite3_column_int(revStmt, 2))
                let ivlRaw = Int(sqlite3_column_int(revStmt, 3))
                let lastIvlRaw = Int(sqlite3_column_int(revStmt, 4))
                let durationMs = max(100, Int(sqlite3_column_int(revStmt, 6)))
                let typeRaw = Int(sqlite3_column_int(revStmt, 7))

                let rating = ReviewRating(rawValue: max(1, min(4, easeRaw))) ?? .good
                let stateBefore = FlashcardState(rawValue: max(0, min(3, typeRaw))) ?? .review
                let schedDays = ivlRaw >= 0 ? Double(ivlRaw) : (Double(-ivlRaw) / 86_400.0)
                let stabBefore = lastIvlRaw > 0 ? Double(lastIvlRaw) : 0.0
                let reviewedDate = Date(timeIntervalSince1970: TimeInterval(revIDMs) / 1000.0)

                importedLogs.append(
                    ReviewLog(
                        cardID: mappedCardID,
                        studySetID: studySetID,
                        rating: rating,
                        algorithm: .fsrs,
                        stateBefore: stateBefore,
                        stabilityBefore: stabBefore,
                        stabilityAfter: max(0.1, schedDays),
                        difficultyBefore: mappedCard.difficulty,
                        difficultyAfter: mappedCard.difficulty,
                        scheduledDays: max(0.0, schedDays),
                        durationMs: durationMs,
                        reviewedAt: reviewedDate
                    )
                )
            }
        }

        try database.inTransaction {
            try database.upsertStudySet(studySet)
            for node in positionedNodes {
                try database.upsertNode(node)
            }
            for card in importedCards {
                try database.upsertFlashcard(card)
            }
            for log in importedLogs {
                try database.insertReviewLog(log)
            }
        }

        let summary = AnkiImportSummary(
            studySetID: studySet.id,
            studySetTitle: studySet.title,
            deckName: rawDeck.isEmpty ? cleanTitle : rawDeck,
            importedNodeCount: positionedNodes.count,
            importedCardCount: importedCards.count,
            importedRevlogCount: importedLogs.count,
            importedMediaCount: importedMediaByName.count
        )
        return (summary, studySet)
    }

    public static func synthesizeFlashcards(
        studySet: StudySet,
        nodes: [MindMapNode],
        excerpts: [Excerpt],
        selectedNodeIDs: Set<String>?,
        deckName: String,
        excerptRepresentatives: [String: String] = [:]
    ) -> [Flashcard] {
        let excerptMap = Dictionary(excerpts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var cards: [Flashcard] = []
        var coveredExcerptIDs = Set<String>()

        let targetNodes: [MindMapNode] = {
            if let sel = selectedNodeIDs {
                return nodes.filter { sel.contains($0.id) }
            }
            return nodes
        }()

        for n in nodes {
            if let eid = n.excerptID { coveredExcerptIDs.insert(eid) }
            for mid in n.mergedExcerptIDs { coveredExcerptIDs.insert(mid) }
        }

        for node in targetNodes {
            if let eid = node.excerptID { coveredExcerptIDs.insert(eid) }
            for mid in node.mergedExcerptIDs { coveredExcerptIDs.insert(mid) }

            let cleanTitle = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedNodeBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedTitleCloze = ProgressiveClozeEngine.normalizeMarkup(cleanTitle)
            let titleHasCloze = normalizedTitleCloze.contains("{{c")

            // Skip default structural placeholder root card with no excerpt, comments, image, or cloze
            if node.parentID == nil &&
               node.childMindMapOwnerID == nil &&
               node.excerptID == nil &&
               node.mergedExcerptIDs.isEmpty &&
               node.comments.isEmpty &&
               node.imagePath == nil &&
               !titleHasCloze &&
               (trimmedNodeBody.isEmpty || trimmedNodeBody == "核心知识框架根节点") {
                continue
            }

            let ex = node.excerptID.flatMap { excerptMap[$0] }
            let exMarkup = ex?.effectiveClozeMarkup ?? ""
            let mergedExcerptTexts = node.mergedExcerptIDs.compactMap { excerptMap[$0]?.effectiveClozeMarkup }
            let bodyCandidates: [String] = {
                if node.mergedExcerptIDs.isEmpty && exMarkup.contains("{{") && !node.bodyText.contains("{{") {
                    return [exMarkup]
                }
                return [node.bodyText, exMarkup] + mergedExcerptTexts
            }()
            let rawCloze = mergeBodyCandidatesPreferringCloze(
                candidates: bodyCandidates
            )
            let normalizedBodyCloze = ProgressiveClozeEngine.normalizeMarkup(rawCloze)
            let bodyHasCloze = normalizedBodyCloze.contains("{{c")
            let hasCloze = bodyHasCloze || titleHasCloze

            let commentSummary = node.comments
                .map { ClozeMarkupProjection.strip($0.content) }
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n")

            let plainBodyForBack = ClozeMarkupProjection.strip(
                hasCloze ? ProgressiveClozeEngine.parse(normalizedBodyCloze).plainText : rawCloze
            )

            let effectiveBody: String = {
                var parts: [String] = []
                let b = plainBodyForBack.trimmingCharacters(in: .whitespacesAndNewlines)
                if !b.isEmpty { parts.append(b) }
                if !commentSummary.isEmpty { parts.append(commentSummary) }
                return appendingExcerptComments(
                    to: parts.joined(separator: "\n\n"), primaryExcerptID: node.excerptID,
                    mergedExcerptIDs: node.mergedExcerptIDs, excerptMap: excerptMap
                )
            }()

            guard !cleanTitle.isEmpty || !effectiveBody.isEmpty else { continue }

            let mode: FlashcardQuestionMode = hasCloze ? .cloze : .titleToContent
            let clozeText: String = {
                guard hasCloze else { return "" }
                if titleHasCloze && bodyHasCloze {
                    if FlashcardDeckGenerator.isTitleRedundantWithBody(title: cleanTitle, body: rawCloze) {
                        return normalizedBodyCloze
                    }
                    return ProgressiveClozeEngine.normalizeMarkup("\(cleanTitle)\n\(rawCloze)")
                }
                return bodyHasCloze ? normalizedBodyCloze : normalizedTitleCloze
            }()
            let resolvedFrontTitle: String = {
                if cleanTitle.isEmpty { return "核心要点" }
                return titleHasCloze
                    ? ClozeMarkupProjection.masked(normalizedTitleCloze)
                    : ClozeMarkupProjection.strip(cleanTitle)
            }()

            cards.append(Flashcard(
                id: "synth-node-\(node.id)",
                studySetID: studySet.id,
                deckName: deckName,
                sourceNodeID: node.id,
                sourceExcerptID: node.excerptID,
                documentID: node.documentID ?? ex?.documentID,
                pageIndex: node.pageIndex ?? ex?.pageIndex,
                highlightRect: node.highlightRect,
                questionMode: mode,
                frontTitle: resolvedFrontTitle,
                frontPrompt: cleanTitle.isEmpty ? String(effectiveBody.prefix(80)) : resolvedFrontTitle,
                backContent: effectiveBody,
                clozeMarkup: clozeText,
                imagePath: node.imagePath ?? ex?.imagePath,
                tags: node.tags,
                colorIndex: node.colorIndex
            ))
        }

        if selectedNodeIDs == nil {
            let coveredSources = Set(coveredExcerptIDs.map { excerptRepresentatives[$0] ?? $0 })
            for ex in excerpts where !coveredSources.contains(ex.id) && (excerptRepresentatives[ex.id] ?? ex.id) == ex.id {
                let markup = ex.effectiveClozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines)
                let fallbackText = (ex.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let content = markup.isEmpty ? fallbackText : markup
                guard !content.isEmpty || ex.imagePath != nil else { continue }
                let normalizedContent = ProgressiveClozeEngine.normalizeMarkup(content)
                let hasCloze = normalizedContent.contains("{{c")
                let plainContent = ClozeMarkupProjection.strip(
                    hasCloze ? ProgressiveClozeEngine.parse(normalizedContent).plainText : content
                )
                cards.append(Flashcard(
                    id: "synth-ex-\(ex.id)",
                    studySetID: studySet.id,
                    deckName: deckName,
                    sourceExcerptID: ex.id,
                    documentID: ex.documentID,
                    pageIndex: ex.pageIndex,
                    questionMode: hasCloze ? .cloze : .frontBack,
                    frontTitle: hasCloze ? "重点填空" : String(plainContent.prefix(48)),
                    frontPrompt: hasCloze ? ClozeMarkupProjection.masked(normalizedContent) : String(plainContent.prefix(64)),
                    backContent: appendingExcerptComments(
                        to: plainContent, primaryExcerptID: ex.id,
                        mergedExcerptIDs: [], excerptMap: excerptMap
                    ),
                    clozeMarkup: hasCloze ? normalizedContent : "",
                    imagePath: ex.imagePath,
                    tags: ex.tags,
                    colorIndex: ex.colorIndex
                ))
            }

            if cards.isEmpty, let fallbackNode = nodes.first(where: { $0.parentID == nil && $0.childMindMapOwnerID == nil }) ?? nodes.first {
                let cleanNodeTitle = ClozeMarkupProjection.strip(fallbackNode.title).trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanSetTitle = ClozeMarkupProjection.strip(studySet.title).trimmingCharacters(in: .whitespacesAndNewlines)
                let fallbackTitle = !cleanNodeTitle.isEmpty
                    ? cleanNodeTitle
                    : (!cleanSetTitle.isEmpty ? cleanSetTitle : "学习集概览")
                let cleanNodeBody = ClozeMarkupProjection.strip(fallbackNode.bodyText).trimmingCharacters(in: .whitespacesAndNewlines)
                let fallbackBack = !cleanNodeBody.isEmpty
                    ? cleanNodeBody
                    : "学习集「\(fallbackTitle)」知识框架概览"
                cards.append(Flashcard(
                    id: "synth-root-\(fallbackNode.id)",
                    studySetID: studySet.id,
                    deckName: deckName,
                    sourceNodeID: fallbackNode.id,
                    sourceExcerptID: fallbackNode.excerptID,
                    documentID: fallbackNode.documentID,
                    pageIndex: fallbackNode.pageIndex,
                    highlightRect: fallbackNode.highlightRect,
                    questionMode: .titleToContent,
                    frontTitle: fallbackTitle,
                    frontPrompt: fallbackTitle,
                    backContent: fallbackBack,
                    clozeMarkup: "",
                    imagePath: fallbackNode.imagePath,
                    tags: fallbackNode.tags,
                    colorIndex: fallbackNode.colorIndex
                ))
            }
        }

        return cards
    }

    private static func appendingExcerptComments(
        to body: String,
        primaryExcerptID: String?,
        mergedExcerptIDs: [String],
        excerptMap: [String: Excerpt]
    ) -> String {
        let normalizedBody = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var parts = [body]
        var seenComments = Set<String>()
        let excerptIDs = [primaryExcerptID].compactMap { $0 } + mergedExcerptIDs
        for excerptID in excerptIDs {
            let comment = (excerptMap[excerptID]?.commentText ?? "")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !comment.isEmpty, seenComments.insert(comment).inserted,
                  !normalizedBody.contains(comment) else { continue }
            parts.append(comment)
        }
        guard parts.count > 1 else { return body }
        return parts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    private static func mergeBodyCandidatesPreferringCloze(candidates: [String]) -> String {
        struct CandidateEntry {
            var raw: String
            var plainKey: String
            var clozeCount: Int
        }
        var entries: [CandidateEntry] = []
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parsed = ProgressiveClozeEngine.parse(trimmed)
            let key = parsed.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            let count = parsed.tokens.count

            if let exactIdx = entries.firstIndex(where: { $0.plainKey == key }) {
                if count > entries[exactIdx].clozeCount ||
                   (count == entries[exactIdx].clozeCount && trimmed.count > entries[exactIdx].raw.count) {
                    entries[exactIdx] = CandidateEntry(raw: trimmed, plainKey: key, clozeCount: count)
                }
                continue
            }
            if entries.contains(where: { $0.plainKey.contains(key) && $0.clozeCount >= count }) {
                continue
            }
            if let subsetIdx = entries.firstIndex(where: { key.contains($0.plainKey) && count >= $0.clozeCount }) {
                entries[subsetIdx] = CandidateEntry(raw: trimmed, plainKey: key, clozeCount: count)
                continue
            }
            entries.append(CandidateEntry(raw: trimmed, plainKey: key, clozeCount: count))
        }
        return entries.map(\.raw).joined(separator: "\n\n")
    }

    private static let cardCSS: String = """
    .card {
      font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
      font-size: 17px;
      line-height: 1.62;
      color: #1A1D21;
      background-color: #FFFFFF;
      text-align: left;
      padding: 18px 20px;
    }
    .nightMode.card {
      color: #ECEFF4;
      background-color: #181A20;
    }
    .mn-title {
      font-size: 19px;
      font-weight: 600;
      border-left: 5px solid #2563EB;
      padding-left: 12px;
      margin-bottom: 12px;
    }
    .mn-prompt {
      color: #525866;
      margin-bottom: 10px;
    }
    .mn-answer, .mn-cloze-body {
      margin-top: 8px;
    }
    .cloze {
      font-weight: 700;
      color: #2563EB;
      background: rgba(37, 99, 235, 0.10);
      padding: 1px 5px;
      border-radius: 4px;
    }
    .nightMode .cloze {
      color: #60A5FA;
      background: rgba(96, 165, 250, 0.18);
    }
    .mn-media img {
      max-width: 100%;
      border-radius: 6px;
      margin-top: 10px;
      box-shadow: 0 2px 8px rgba(0,0,0,0.08);
    }
    .mn-source {
      margin-top: 16px;
      padding-top: 8px;
      border-top: 1px solid rgba(128,128,128,0.2);
      font-size: 12px;
      color: #8A92A0;
    }
    """

    private static func buildConfObject(activeDeckID: Int64, basicModelID: Int64) -> [String: Any] {
        [
            "activeDecks": [activeDeckID],
            "addToCur": true,
            "collapseTime": 1200,
            "curDeck": activeDeckID,
            "curModel": String(basicModelID),
            "dueCounts": true,
            "estTimes": true,
            "newBury": true,
            "newSpread": 0,
            "nextPos": 1,
            "sortBackwards": false,
            "sortType": "noteFld",
            "timeLim": 0
        ]
    }

    private static func buildDecksObject(deckID: Int64, deckName: String, nowSec: Int64) -> [String: Any] {
        let defaultDeck: [String: Any] = [
            "id": 1,
            "name": "Default",
            "mod": nowSec,
            "usn": -1,
            "lrnToday": [0, 0],
            "revToday": [0, 0],
            "newToday": [0, 0],
            "timeToday": [0, 0],
            "collapsed": false,
            "browserCollapsed": false,
            "desc": "",
            "dyn": 0,
            "conf": 1,
            "extendNew": 10,
            "extendRev": 50
        ]
        let customDeck: [String: Any] = [
            "id": deckID,
            "name": deckName,
            "mod": nowSec,
            "usn": -1,
            "lrnToday": [0, 0],
            "revToday": [0, 0],
            "newToday": [0, 0],
            "timeToday": [0, 0],
            "collapsed": false,
            "browserCollapsed": false,
            "desc": "Exported from Aexus MarginReader",
            "dyn": 0,
            "conf": 1,
            "extendNew": 20,
            "extendRev": 100
        ]
        return [
            "1": defaultDeck,
            String(deckID): customDeck
        ]
    }

    private static func buildDeckConfObject(nowSec: Int64) -> [String: Any] {
        [
            "1": [
                "id": 1,
                "name": "Default",
                "mod": nowSec,
                "usn": -1,
                "maxTaken": 60,
                "autoplay": true,
                "timer": 0,
                "replayq": true,
                "dyn": false,
                "new": [
                    "bury": true,
                    "delays": [1, 10],
                    "initialFactor": 2500,
                    "ints": [1, 4, 7],
                    "order": 1,
                    "perDay": 30,
                    "separate": true
                ],
                "rev": [
                    "bury": true,
                    "ease4": 1.3,
                    "fuzz": 0.05,
                    "ivlFct": 1.0,
                    "maxIvl": 36500,
                    "minSpace": 1,
                    "perDay": 200
                ],
                "lapse": [
                    "delays": [10],
                    "leechAction": 0,
                    "leechFails": 8,
                    "minInt": 1,
                    "mult": 0.0
                ]
            ]
        ]
    }

    private static func buildModelsObject(nowSec: Int64, deckID: Int64) -> [String: Any] {
        func makeField(_ name: String, ord: Int) -> [String: Any] {
            [
                "name": name,
                "ord": ord,
                "sticky": false,
                "rtl": false,
                "font": "Arial",
                "size": 20,
                "media": [] as [Any]
            ]
        }

        let basicModel: [String: Any] = [
            "id": basicModelID,
            "name": "Aexus MarginReader Basic",
            "type": 0,
            "mod": nowSec,
            "usn": -1,
            "sortf": 0,
            "did": deckID,
            "tmpls": [
                [
                    "name": "Card 1",
                    "ord": 0,
                    "qfmt": "{{Front}}",
                    "afmt": "{{FrontSide}}<hr id=answer>{{Back}}",
                    "bqfmt": "",
                    "bafmt": "",
                    "did": NSNull(),
                    "bfont": "Arial",
                    "bsize": 12
                ]
            ],
            "flds": [
                makeField("Front", ord: 0),
                makeField("Back", ord: 1)
            ],
            "css": cardCSS,
            "latexPre": "\\documentclass[12pt]{article}\n\\special{papersize=3in,5in}\n\\usepackage[utf8]{inputenc}\n\\usepackage{amssymb,amsmath}\n\\pagestyle{empty}\n\\setlength{\\parindent}{0in}\n\\begin{document}\n",
            "latexPost": "\\end{document}",
            "latexsvg": false,
            "req": [[0, "any", [0]]],
            "tags": [] as [Any],
            "vers": [] as [Any]
        ]

        let clozeModel: [String: Any] = [
            "id": clozeModelID,
            "name": "Aexus MarginReader Cloze",
            "type": 1,
            "mod": nowSec,
            "usn": -1,
            "sortf": 0,
            "did": deckID,
            "tmpls": [
                [
                    "name": "Cloze",
                    "ord": 0,
                    "qfmt": "{{cloze:Text}}",
                    "afmt": "{{cloze:Text}}<br>{{Extra}}",
                    "bqfmt": "",
                    "bafmt": "",
                    "did": NSNull(),
                    "bfont": "Arial",
                    "bsize": 12
                ]
            ],
            "flds": [
                makeField("Text", ord: 0),
                makeField("Extra", ord: 1)
            ],
            "css": cardCSS,
            "latexPre": "\\documentclass[12pt]{article}\n\\special{papersize=3in,5in}\n\\usepackage[utf8]{inputenc}\n\\usepackage{amssymb,amsmath}\n\\pagestyle{empty}\n\\setlength{\\parindent}{0in}\n\\begin{document}\n",
            "latexPost": "\\end{document}",
            "latexsvg": false,
            "req": [[0, "all", [0]]],
            "tags": [] as [Any],
            "vers": [] as [Any]
        ]

        return [
            String(basicModelID): basicModel,
            String(clozeModelID): clozeModel
        ]
    }

    private static func mapSchedulingToAnki(
        card: Flashcard,
        ordinalPosition: Int,
        collectionCreationSec: Int64,
        preserveProgress: Bool
    ) -> (type: Int, queue: Int, due: Int64, ivl: Int, factor: Int, reps: Int, lapses: Int) {
        guard preserveProgress, card.state != .new, card.reps > 0 else {
            return (0, 0, Int64(ordinalPosition), 0, 2500, 0, 0)
        }

        let factor = max(1300, Int(round(card.sm2EaseFactor * 1000.0)))
        switch card.state {
        case .new:
            return (0, 0, Int64(ordinalPosition), 0, factor, 0, 0)
        case .learning:
            let dueEpoch = max(collectionCreationSec, Int64(card.dueAt.timeIntervalSince1970))
            return (1, 1, dueEpoch, 0, factor, card.reps, card.lapses)
        case .review:
            let dueDays = max(0, Int64((Int64(card.dueAt.timeIntervalSince1970) - collectionCreationSec) / 86_400))
            let ivlDays = max(1, Int(round(card.scheduledDays > 0 ? card.scheduledDays : max(1.0, card.stability))))
            return (2, 2, dueDays, ivlDays, factor, card.reps, card.lapses)
        case .relearning:
            let dueEpoch = max(collectionCreationSec, Int64(card.dueAt.timeIntervalSince1970))
            let ivlDays = max(1, Int(round(max(1.0, card.scheduledDays))))
            return (3, 1, dueEpoch, ivlDays, factor, card.reps, card.lapses)
        }
    }

    private static let clozeOrdinalRegex = try! NSRegularExpression(pattern: #"\{\{[cC](\d+)::"#)
    private static let blockDollarMathRegex = try! NSRegularExpression(pattern: #"\$\$([\s\S]+?)\$\$"#)
    private static let inlineDollarMathRegex = try! NSRegularExpression(pattern: #"(?<!\$)\$([^\$\n]+?)\$(?!\$)"#)
    private static let htmlTagStripRegex = try! NSRegularExpression(pattern: "<[^>]+>")
    private static let blockBracketMathRegex = try! NSRegularExpression(pattern: #"\\\[([\s\S]+?)\\\]"#)
    private static let inlineParenMathRegex = try! NSRegularExpression(pattern: #"\\\(([\s\S]+?)\\\)"#)
    private static let imgSrcRegex = try! NSRegularExpression(pattern: #"<img[^>]+src=["']([^"']+)["']"#, options: [.caseInsensitive])
    private static let swatchBorderColorRegex = try! NSRegularExpression(pattern: #"border-left-color:\s*(#[0-9A-Fa-f]{6})"#, options: [.caseInsensitive])
    private static let ankiGUIDAlphabet: [UInt8] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!#$%&()*+,-./:;<=>?@[]^_`{|}~".utf8)
    private static let swatchIndexByHex: [String: Int] = Dictionary(
        MarginTokens.highlightPalette.map { ($0.cardHeader.hexString.uppercased(), $0.index) },
        uniquingKeysWith: { first, _ in first }
    )

    private static let swatchHeaderHexByIndex: [String] = MarginTokens.highlightPalette.map(\.cardHeader.hexString)
    private static func swatchHeaderHex(for colorIndex: Int) -> String {
        let palette = swatchHeaderHexByIndex
        guard !palette.isEmpty else { return MarginTokens.swatch(colorIndex).cardHeader.hexString }
        let idx = ((colorIndex % palette.count) + palette.count) % palette.count
        return palette[idx]
    }

    private static func extractClozeOrdinals(from text: String) -> [Int] {
        guard text.contains("{{") else { return [] }
        let bytes = Array(text.utf8)
        let count = bytes.count
        var set = Set<Int>()
        var i = 0
        while i + 5 < count {
            if bytes[i] == 0x7B && bytes[i + 1] == 0x7B && (bytes[i + 2] == 0x63 || bytes[i + 2] == 0x43) {
                var j = i + 3
                var num = 0
                var hasDigits = false
                while j < count && bytes[j] >= 0x30 && bytes[j] <= 0x39 {
                    hasDigits = true
                    if num < 100_000 { num = num * 10 + Int(bytes[j] - 0x30) }
                    j += 1
                }
                if hasDigits && num >= 1 && j + 1 < count && bytes[j] == 0x3A && bytes[j + 1] == 0x3A {
                    set.insert(num)
                    i = j + 2
                    continue
                }
            }
            i += 1
        }
        return set.sorted()
    }

    private static func computeFieldChecksum(_ strippedFirstField: String) -> Int64 {
        var str = strippedFirstField
        let digest = str.withUTF8 { buf in
            Insecure.SHA1.hash(data: UnsafeRawBufferPointer(buf))
        }
        var acc: UInt32 = 0
        for (i, byte) in digest.enumerated() where i < 4 {
            acc = (acc << 8) | UInt32(byte)
        }
        return Int64(acc)
    }

    private static func makeAnkiGUID(from id: String) -> String {
        var copy = id
        let digest = Array(copy.withUTF8 { buf in
            Insecure.SHA1.hash(data: UnsafeRawBufferPointer(buf))
        })
        var bytes: [UInt8] = []
        bytes.reserveCapacity(10)
        let count = ankiGUIDAlphabet.count
        for i in 0..<10 {
            bytes.append(ankiGUIDAlphabet[Int(digest[i]) % count])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func convertNewlinesAndMathToHTML(_ raw: String) -> String {
        var escaped = escapeHTML(raw)
        if escaped.utf8.contains(0x24) {
            if escaped.contains("$$") {
                let ns = escaped as NSString
                escaped = blockDollarMathRegex.stringByReplacingMatches(in: escaped, range: NSRange(location: 0, length: ns.length), withTemplate: #"\\[$1\\]"#)
            }
            if escaped.utf8.contains(0x24) {
                let ns2 = escaped as NSString
                escaped = inlineDollarMathRegex.stringByReplacingMatches(in: escaped, range: NSRange(location: 0, length: ns2.length), withTemplate: #"\\($1\\)"#)
            }
        }
        return escaped.utf8.contains(0x0A) ? escaped.replacingOccurrences(of: "\n", with: "<br>") : escaped
    }

    private static func escapeHTML(_ raw: String) -> String {
        var needsEscape = false
        for b in raw.utf8 {
            if b == 0x26 || b == 0x3C || b == 0x3E || b == 0x22 {
                needsEscape = true
                break
            }
        }
        guard needsEscape else { return raw }
        var out: [UInt8] = []
        out.reserveCapacity(raw.utf8.count + 16)
        for b in raw.utf8 {
            switch b {
            case 0x26: out.append(contentsOf: [0x26, 0x61, 0x6D, 0x70, 0x3B]) // &amp;
            case 0x3C: out.append(contentsOf: [0x26, 0x6C, 0x74, 0x3B])       // &lt;
            case 0x3E: out.append(contentsOf: [0x26, 0x67, 0x74, 0x3B])       // &gt;
            case 0x22: out.append(contentsOf: [0x26, 0x71, 0x75, 0x6F, 0x74, 0x3B]) // &quot;
            default: out.append(b)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func stripHTML(_ html: String) -> String {
        let stripped: String
        if html.utf8.contains(0x3C) {
            let utf8 = html.utf8
            var out: [UInt8] = []
            out.reserveCapacity(utf8.count)
            var i = utf8.startIndex
            let end = utf8.endIndex
            while i < end {
                if utf8[i] == 0x3C {
                    var close = utf8.index(after: i)
                    while close < end && utf8[close] != 0x3E {
                        utf8.formIndex(after: &close)
                    }
                    if close < end && close > utf8.index(after: i) {
                        i = utf8.index(after: close)
                        continue
                    }
                }
                out.append(utf8[i])
                utf8.formIndex(after: &i)
            }
            stripped = String(decoding: out, as: UTF8.self)
        } else {
            stripped = html
        }
        guard stripped.utf8.contains(0x26) else { return stripped.trimmingCharacters(in: .whitespacesAndNewlines) }
        return stripped
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func htmlToPlainWithMath(_ html: String) -> String {
        var working = html
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</div>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        if working.contains(#"\["#) {
            let ns = working as NSString
            working = blockBracketMathRegex.stringByReplacingMatches(in: working, range: NSRange(location: 0, length: ns.length), withTemplate: "$$$$$1$$$$")
        }
        if working.contains(#"\("#) {
            let ns = working as NSString
            working = inlineParenMathRegex.stringByReplacingMatches(in: working, range: NSRange(location: 0, length: ns.length), withTemplate: "$$$1$$")
        }
        return stripHTML(working)
    }

    private static func stripImportedCitationFooter(_ plain: String) -> String {
        let lines = plain.components(separatedBy: .newlines)
        let filtered = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("📖 ") }
        return filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractFirstImageSrc(from html: String) -> String? {
        guard html.range(of: "<img", options: .caseInsensitive) != nil else { return nil }
        let ns = html as NSString
        guard let m = imgSrcRegex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func extractDivText(className: String, from html: String) -> String? {
        guard html.contains(className) else { return nil }
        let pattern = #"<div[^>]*class=["'][^"']*\#(NSRegularExpression.escapedPattern(for: className))[^"']*["'][^>]*>([\s\S]*?)</div>"#
        guard let regex = MarginRegexCache.compiled(pattern, options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        guard let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        let inner = ns.substring(with: m.range(at: 1))
        let plain = htmlToPlainWithMath(inner)
        return plain.isEmpty ? nil : plain
    }

    private static func matchSwatchIndexFromHTML(_ html: String) -> Int? {
        guard html.range(of: "border-left-color", options: .caseInsensitive) != nil else { return nil }
        let ns = html as NSString
        guard let m = swatchBorderColorRegex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        let hex = ns.substring(with: m.range(at: 1)).uppercased()
        return swatchIndexByHex[hex]
    }

    private static func serializeJSONString(_ obj: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        guard let str = String(data: data, encoding: .utf8) else {
            throw AnkiExportError.serializationFailure("UTF-8 conversion failed")
        }
        return str
    }

    private static func execSQL(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite exec error"
            sqlite3_free(errMsg)
            throw AnkiExportError.sqliteFailure(msg)
        }
    }

    private static func bindUTF8(_ stmt: OpaquePointer?, _ idx: Int32, _ text: String) {
        text.withCString { cStr in
            _ = sqlite3_bind_text(stmt, idx, cStr, -1, ANKI_SQLITE_TRANSIENT)
        }
    }

    private static func lastErr(_ db: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(db))
    }
}
