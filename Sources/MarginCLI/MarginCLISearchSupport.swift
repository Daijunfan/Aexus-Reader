import Foundation
import MarginCore

/// Shared by top-level, document and library search. Structured query failures
/// are reported before database work, and name lookup never depends on an index.
public enum MarginCLISearchSupport {
    public struct DocumentNameHit: Codable {
        public let documentID: String
        public let title: String
        public let fileName: String
        public let pageIndex: Int
        public let pageCount: Int
        public let tags: [String]
        public let matchedFields: [String]
    }

    public static func limit(_ cmd: MarginCLIParsedCommand) throws -> Int {
        let rawValues = ["limit", "n"].flatMap { cmd.flags[$0] ?? [] }
        guard !cmd.boolFlags.contains("limit"), !cmd.boolFlags.contains("n"),
              rawValues.count <= 1 else {
            throw MarginCLIError.invalidInput("Supply one --limit value between 1 and 500.")
        }
        guard let raw = rawValues.first else { return 50 }
        guard let value = Int(raw), (1...500).contains(value) else {
            throw MarginCLIError.invalidInput("--limit must be an integer between 1 and 500.")
        }
        return value
    }

    public static func validatedSearch(
        query: String, database: MarginDatabase, studySetID: String?,
        documentID: String?, kinds: [SearchHitKind]?, limit: Int
    ) throws -> [SearchHit] {
        let plan: MarginSearchQueryPlan
        do {
            plan = try MarginSearchQueryPlan(query: query)
        } catch {
            throw MarginCLIError.invalidInput("Invalid search query: \(error.localizedDescription)")
        }
        let indexed: [SearchHit]
        do {
            indexed = try database.searchFTSValidated(
                plan: plan, studySetID: studySetID, documentID: documentID,
                kinds: kinds, limit: limit
            )
        } catch {
            throw MarginCLIError.executionFailed("Search failed: \(error.localizedDescription)")
        }
        guard indexed.count < limit, plan.allowsLiteralSupplement,
              kinds?.contains(.documentPage) ?? true else { return indexed }
        let mountedIDs = studySetID.map { Set(database.getStudySet(id: $0)?.documentIDs ?? []) }
        var results = indexed
        let indexedDocumentIDs = Set(indexed.compactMap(\.documentID))
        for document in database.listDocuments(includeTrashed: false) {
            if let documentID, document.id != documentID { continue }
            if let mountedIDs, !mountedIDs.contains(document.id) { continue }
            if indexedDocumentIDs.contains(document.id) { continue }
            let titleMatches = plan.matchesLiteralSupplement(in: document.title)
            let categoriesMatch = document.tags.contains { plan.matchesLiteralSupplement(in: $0) }
            guard titleMatches || categoriesMatch else { continue }
            let page = min(max(0, document.currentPage), max(0, document.pageCount - 1))
            results.append(SearchHit(
                kind: .documentPage, entityID: "\(document.id)#p\(page)",
                studySetID: studySetID, documentID: document.id, pageIndex: page,
                title: document.title,
                snippet: "\(titleMatches ? "Title" : "Category") match: \(document.title)",
                tags: document.tags, score: 0.9
            ))
            if results.count == limit { break }
        }
        return results
    }

    public static func emitDocumentNames(
        query: String, cmd: MarginCLIParsedCommand, database: MarginDatabase,
        studySetID: String?, documentID: String?, limit: Int,
        formatter: MarginCLIFormatter
    ) throws {
        guard !cmd.hasFlag("ocr-only"),
              !cmd.boolFlags.contains("kind"), !cmd.boolFlags.contains("kinds"),
              !cmd.boolFlags.contains("scope"), cmd.csvFlags("kind", "kinds").isEmpty,
              ["all", "doc", "document", "names", "name"].contains(
                (cmd.flag("scope") ?? "all").lowercased()
              ) else {
            throw MarginCLIError.invalidInput("--names searches document titles and file names; use --doc or --studyset to narrow its scope.")
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let mountedIDs: Set<String>?
        if let studySetID {
            guard let study = database.getStudySet(id: studySetID), !study.isTrashed else {
                throw MarginCLIError.notFound("The selected study set is unavailable or in the trash.")
            }
            mountedIDs = Set(study.documentIDs)
        } else {
            mountedIDs = nil
        }
        let documents = database.listDocuments(includeTrashed: false).filter { document in
            if let documentID, document.id != documentID { return false }
            if let mountedIDs, !mountedIDs.contains(document.id) { return false }
            return true
        }.sorted { lhs, rhs in
            let left = lhs.lastOpenedAt ?? lhs.updatedAt
            let right = rhs.lastOpenedAt ?? rhs.updatedAt
            if left != right { return left > right }
            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id < rhs.id
        }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var hits: [DocumentNameHit] = []
        for document in documents {
            let name = URL(fileURLWithPath: document.originalFilePath ?? document.filePath).lastPathComponent
            var fields: [String] = []
            if !term.isEmpty, document.title.range(of: term, options: options) != nil { fields.append("title") }
            if !term.isEmpty, name.range(of: term, options: options) != nil { fields.append("fileName") }
            guard term.isEmpty || !fields.isEmpty else { continue }
            hits.append(DocumentNameHit(
                documentID: document.id, title: document.title, fileName: name,
                pageIndex: min(max(0, document.currentPage), max(0, document.pageCount - 1)),
                pageCount: document.pageCount, tags: document.tags, matchedFields: fields
            ))
            if hits.count == limit { break }
        }
        try formatter.emitList(
            hits, quietIds: hits.map(\.documentID),
            headers: ["DOCUMENT ID", "TITLE", "FILE NAME", "RESUME PAGE", "MATCHED FIELDS"],
            rows: hits.map { [$0.documentID, $0.title, $0.fileName, "P.\($0.pageIndex + 1)", $0.matchedFields.joined(separator: ", ")] },
            emptyMessage: "No document names match '\(term)'.",
            footer: "Found \(hits.count) document(s) by literal title/file-name matching; no content index was queried."
        )
    }
}
