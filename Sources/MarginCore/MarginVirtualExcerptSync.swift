import Foundation
import PDFKit
import XmindCore

public struct VirtualExcerptSyncArchive: Codable, Equatable, Sendable {
    public struct Filter: Codable, Equatable, Sendable {
        public var rects: [CodableRect]
        public var excerptIDs: Set<String>
    }
    public struct Page: Codable, Equatable, Sendable {
        public var sourceDocumentID: String
        public var sourcePageIndex: Int
        public var destinationDocumentID: String
        public var destinationPageIndex: Int
        public var occurrenceID: UUID
        public var studySetID: String
        public var filters: [Filter]
    }
    public struct Member: Codable, Equatable, Sendable {
        public var excerptID: String
        public var groupID: String
        public var studySetID: String
        public var documentID: String
        public var pageIndex: Int
        public var isOrigin: Bool
        public var linkedNodeID: String?
    }
    public var pages: [Page]
    public var members: [Member]
}

private struct ExcerptSite: Hashable {
    let document: String
    let page: Int
}

private extension VirtualExcerptSyncArchive.Page {
    var sourceSite: ExcerptSite { .init(document: sourceDocumentID, page: sourcePageIndex) }
    var destinationSite: ExcerptSite { .init(document: destinationDocumentID, page: destinationPageIndex) }
}
private extension VirtualExcerptSyncArchive.Member {
    var site: ExcerptSite { .init(document: documentID, page: pageIndex) }
}

extension MarginDatabase {
    private typealias Page = VirtualExcerptSyncArchive.Page
    private typealias Member = VirtualExcerptSyncArchive.Member
    private typealias Filter = VirtualExcerptSyncArchive.Filter

    private func excerptPages(_ predicate: String, _ values: [String]) throws -> [Page] {
        let query = "SELECT source_doc,source_page,destination_doc,destination_page,occurrence_id,study_set_id,filters_json FROM virtual_excerpt_pages WHERE \(predicate)"
        return try virtualExcerptSQL(query, values).map { row in
            guard let sourcePage = Int(row[1]), let destPage = Int(row[3]), let occurrence = UUID(uuidString: row[4]) else {
                throw MarginDatabaseError.encodingFailed
            }
            return Page(sourceDocumentID: row[0], sourcePageIndex: sourcePage, destinationDocumentID: row[2],
                        destinationPageIndex: destPage, occurrenceID: occurrence, studySetID: row[5],
                        filters: try JSONDecoder().decode([Filter].self, from: Data(row[6].utf8)))
        }
    }

    private func excerptMembers(_ predicate: String, _ values: [String]) throws -> [Member] {
        let query = "SELECT excerpt_id,group_id,study_set_id,document_id,page_index,is_origin,linked_node_id FROM virtual_excerpt_members WHERE \(predicate)"
        return try virtualExcerptSQL(query, values).map { row in
            guard let page = Int(row[4]) else { throw MarginDatabaseError.encodingFailed }
            return Member(excerptID: row[0], groupID: row[1], studySetID: row[2], documentID: row[3], pageIndex: page,
                          isOrigin: row[5] == "1", linkedNodeID: row[6].isEmpty ? nil : row[6])
        }
    }

    private func saveExcerptMember(_ member: Member) throws {
        _ = try virtualExcerptSQL("""
            INSERT OR REPLACE INTO virtual_excerpt_members(excerpt_id,group_id,study_set_id,document_id,page_index,is_origin,linked_node_id)
            VALUES (?,?,?,?,?,?,?)
            """, [member.excerptID, member.groupID, member.studySetID, member.documentID, String(member.pageIndex),
                  member.isOrigin ? "1" : "0", member.linkedNodeID ?? ""])
    }

    private func saveExcerptPage(_ page: Page) throws {
        let filters = String(decoding: try JSONEncoder().encode(page.filters), as: UTF8.self)
        _ = try virtualExcerptSQL("""
            INSERT OR REPLACE INTO virtual_excerpt_pages(study_set_id,source_doc,source_page,destination_doc,destination_page,occurrence_id,filters_json)
            VALUES (?,?,?,?,?,?,?)
            """, [page.studySetID, page.sourceDocumentID, String(page.sourcePageIndex), page.destinationDocumentID,
                  String(page.destinationPageIndex), page.occurrenceID.uuidString, filters])
    }

    private func edges(at site: ExcerptSite, scope: String) throws -> [Page] {
        let key = [site.document, String(site.page), scope]
        return try excerptPages("source_doc=? AND source_page=? AND study_set_id=?", key)
            + excerptPages("destination_doc=? AND destination_page=? AND study_set_id=?", key)
    }

    private func normalizedExcerptRects(_ excerpt: Excerpt, media: CGRect?) -> [CGRect] {
        guard excerpt.rects.contains(where: { !$0.isNormalized }) else { return excerpt.rects.map(\.cgRect) }
        let bounds = media ?? getDocument(id: excerpt.documentID).flatMap { document in
            PDFDocument(url: URL(fileURLWithPath: document.filePath))?.page(at: excerpt.pageIndex)?.bounds(for: .mediaBox)
        }
        return excerpt.rects.compactMap { rect in
            if rect.isNormalized { return rect.cgRect }
            guard let bounds, bounds.width > 0, bounds.height > 0 else { return nil }
            return CGRect(x: (rect.x - bounds.minX) / bounds.width, y: (rect.y - bounds.minY) / bounds.height,
                          width: rect.width / bounds.width, height: rect.height / bounds.height)
        }
    }

    /// All readers use ordinary excerpt rows, and all writers enter here in one SQLite write transaction.
    func synchronizeVirtualExcerpt(_ input: Excerpt, media: CGRect? = nil) throws {
        let start = ExcerptSite(document: input.documentID, page: input.pageIndex)
        var current = try excerptMembers("excerpt_id=?", [input.id]).first
        if let previous = current, previous.site != start || previous.studySetID != input.studySetID {
            _ = try retireVirtualMember(previous, changingOwner: true)
            current = nil
        }
        let initialEdges = try edges(at: start, scope: input.studySetID)
        guard current != nil || !initialEdges.isEmpty else { try writeExcerptRow(input); return }
        let group = current?.groupID ?? input.id
        let known = current == nil ? [] : try excerptMembers("group_id=? AND study_set_id=?", [group, input.studySetID])
        var bySite: [ExcerptSite: Member] = Dictionary(known.map { ($0.site, $0) }, uniquingKeysWith: { first, _ in first })
        if current == nil {
            bySite[start] = Member(excerptID: input.id, groupID: group, studySetID: input.studySetID,
                                   documentID: start.document, pageIndex: start.page, isOrigin: true, linkedNodeID: input.linkedNodeID)
        }
        var sites = Array(bySite.keys)
        var visited = Set(sites)
        var normalized: [CGRect]?
        var i = 0
        while i < sites.count {
            let site = sites[i]
            i += 1
            let connections = site == start ? initialEdges : try edges(at: site, scope: input.studySetID)
            for binding in connections {
                let next = binding.sourceSite == site ? binding.destinationSite : binding.sourceSite
                guard !visited.contains(next) else { continue }
                let accepts = binding.filters.allSatisfy { filter in
                    if filter.excerptIDs.contains(group) || filter.excerptIDs.contains(input.id) { return true }
                    let coordinates = normalized ?? normalizedExcerptRects(input, media: media)
                    normalized = coordinates
                    return filter.rects.contains { region in coordinates.contains(where: { region.cgRect.intersects($0) }) }
                }
                if accepts { visited.insert(next); sites.append(next) }
            }
        }
        if current == nil && sites.count == 1 { try writeExcerptRow(input); return }
        for site in sites {
            let existing = bySite[site]
            var member = existing ?? Member(excerptID: UUID().uuidString, groupID: group, studySetID: input.studySetID,
                                            documentID: site.document, pageIndex: site.page, isOrigin: false, linkedNodeID: nil)
            if member.isOrigin, member.excerptID == input.id || input.linkedNodeID != nil { member.linkedNodeID = input.linkedNodeID }
            if existing != member || (current == nil && site == start) { try saveExcerptMember(member) }
            var row = input
            row.id = member.excerptID
            row.documentID = member.documentID
            row.pageIndex = member.pageIndex
            row.linkedNodeID = member.isOrigin ? member.linkedNodeID : nil
            let previous = getExcerpt(id: row.id)
            if site != start { row.attachedNotebookAnchor = previous?.attachedNotebookAnchor }
            if previous != row { try writeExcerptRow(row) }
        }
    }

    /// Includes only active rows for deletion. Keep small identity records so undo recreates exactly the same aliases.
    func liveVirtualExcerptIDs(for id: String) throws -> [String] {
        guard let member = try excerptMembers("excerpt_id=?", [id]).first else { return [id] }
        return try virtualExcerptSQL("""
            SELECT m.excerpt_id FROM virtual_excerpt_members m JOIN excerpts e ON e.id=m.excerpt_id
            WHERE m.group_id=? AND m.study_set_id=? ORDER BY m.is_origin,m.excerpt_id
            """, [member.groupID, member.studySetID]).map { $0[0] }
    }

    public func virtualExcerptGroupIDs(for ids: Set<String>) throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        return try withReadSnapshot {
            var result = ids
            let values = Array(ids)
            for offset in stride(from: 0, to: values.count, by: 300) {
                let batch = Array(values[offset..<min(offset + 300, values.count)])
                let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
                let rows = try virtualExcerptSQL("""
                    SELECT DISTINCT m.excerpt_id,m.group_id FROM virtual_excerpt_members m JOIN excerpts e ON e.id=m.excerpt_id
                    WHERE m.group_id IN (SELECT group_id FROM virtual_excerpt_members WHERE excerpt_id IN (\(marks))) OR m.group_id IN (\(marks))
                    """, batch + batch)
                for row in rows { result.insert(row[0]); result.insert(row[1]) }
            }
            return result
        }
    }

    public func virtualExcerptGroups(studySetID: String) throws -> [String: String] {
        let rows = try virtualExcerptSQL("SELECT m.excerpt_id,m.group_id FROM virtual_excerpt_members m JOIN excerpts e ON e.id=m.excerpt_id WHERE m.study_set_id=?", [studySetID])
        return Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0[1]) })
    }

    public func virtualExcerptOrigin(for excerptID: String) throws -> Excerpt? {
        let rows = try virtualExcerptSQL("""
            SELECT origin.excerpt_id FROM virtual_excerpt_members selected JOIN virtual_excerpt_members origin INDEXED BY idx_virtual_excerpt_group
            ON origin.group_id=selected.group_id AND origin.study_set_id=selected.study_set_id
            JOIN excerpts e ON e.id=origin.excerpt_id WHERE selected.excerpt_id=? AND origin.is_origin=1
            """, [excerptID])
        return rows.first.flatMap { getExcerpt(id: $0[0]) }
    }

    public func virtualExcerptMirrorIDs(studySetID: String) throws -> Set<String> {
        Set(try virtualExcerptSQL("SELECT m.excerpt_id FROM virtual_excerpt_members m JOIN excerpts e ON e.id=m.excerpt_id WHERE m.study_set_id=? AND m.is_origin=0", [studySetID]).map { $0[0] })
    }

    @discardableResult
    public func registerVirtualExcerptPage(sourceDocumentID: String, sourcePageIndex: Int, destinationDocumentID: String,
                                          destinationPageIndex: Int, occurrenceID: UUID, studySetID: String,
                                          rects: [CodableRect] = [], excerptIDs: [String] = []) throws -> [String:String] {
        try inTransaction {
            guard let src = getDocument(id: sourceDocumentID), src.format == .pdf, !src.isTrashed,
                  let dst = getDocument(id: destinationDocumentID), dst.format == .pdf, !dst.isTrashed,
                  (0..<src.pageCount).contains(sourcePageIndex), (0..<dst.pageCount).contains(destinationPageIndex),
                  let occurrences = dst.virtualPDF?.pages, occurrences.indices.contains(destinationPageIndex),
                  occurrences[destinationPageIndex].id == occurrenceID,
                  sourceDocumentID != destinationDocumentID || sourcePageIndex != destinationPageIndex else {
                throw MarginVirtualPDFError.invalidOrder
            }
            if !studySetID.isEmpty {
                guard let study = getStudySet(id: studySetID), !study.isTrashed,
                      study.documentIDs.contains(sourceDocumentID), study.documentIDs.contains(destinationDocumentID) else {
                    throw MarginVirtualPDFError.invalidOrder
                }
            }
            guard rects.allSatisfy({ $0.isNormalized && $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0 }) else {
                throw MarginVirtualPDFError.invalidOrder
            }
            return try registerVirtualExcerptPage(source: src, sourcePageIndex: sourcePageIndex, destination: dst,
                                                 destinationPageIndex: destinationPageIndex, occurrenceID: occurrenceID, studySetID: studySetID,
                                                 rects: rects, groups: Set(excerptIDs), media: nil)
        }
    }

    /// The publisher has already validated these two PDF documents, scope and occurrence in its write transaction.
    func registerVirtualExcerptPage(source src: MarginDocument, sourcePageIndex: Int, destination dst: MarginDocument,
                                   destinationPageIndex: Int, occurrenceID: UUID, studySetID: String,
                                   rects: [CodableRect], groups: Set<String>, media: CGRect?) throws -> [String:String] {
        var ids = groups
        for id in groups {
            if let member = try excerptMembers("excerpt_id=? AND study_set_id=?", [id, studySetID]).first { ids.insert(member.groupID) }
        }
        let binding = Page(sourceDocumentID: src.id, sourcePageIndex: sourcePageIndex, destinationDocumentID: dst.id,
                           destinationPageIndex: destinationPageIndex, occurrenceID: occurrenceID, studySetID: studySetID,
                           filters: (rects.isEmpty && ids.isEmpty) ? [] : [.init(rects: rects, excerptIDs: ids)])
        try saveExcerptPage(binding)
        let sources = try virtualExcerptSQL("SELECT id FROM excerpts WHERE document_id=? AND page_index=? AND study_set_id=? ORDER BY created_at,id", [src.id, String(sourcePageIndex), studySetID])
        let destinations = try virtualExcerptSQL("SELECT id FROM excerpts WHERE document_id=? AND page_index=? AND study_set_id=?", [dst.id, String(destinationPageIndex), studySetID])
        var processed = Set<String>()
        for id in (sources + destinations).map({ $0[0] }) {
            let group = try excerptMembers("excerpt_id=?", [id]).first?.groupID ?? id
            if processed.insert(group).inserted, let excerpt = getExcerpt(id: id) { try synchronizeVirtualExcerpt(excerpt, media: media) }
        }
        let mappings = try virtualExcerptSQL("""
            SELECT s.excerpt_id,d.excerpt_id FROM virtual_excerpt_members s JOIN virtual_excerpt_members d ON s.group_id=d.group_id AND s.study_set_id=d.study_set_id
            JOIN excerpts a ON a.id=s.excerpt_id JOIN excerpts b ON b.id=d.excerpt_id
            WHERE s.document_id=? AND s.page_index=? AND d.document_id=? AND d.page_index=? AND s.study_set_id=?
            """, [src.id, String(sourcePageIndex), dst.id, String(destinationPageIndex), studySetID])
        return Dictionary(uniqueKeysWithValues: mappings.map { ($0[0], $0[1]) })
    }

    public func virtualExcerptSyncArchive(studySetID: String) throws -> VirtualExcerptSyncArchive {
        try withReadSnapshot {
            .init(pages: try excerptPages("study_set_id=? ORDER BY destination_doc,destination_page", [studySetID]),
                  members: try excerptMembers("study_set_id=? AND EXISTS (SELECT 1 FROM excerpts WHERE id=excerpt_id) ORDER BY group_id,excerpt_id", [studySetID]))
        }
    }

    func notebookVersionLinks(_ owner: NotebookVersionOwner) throws -> VirtualExcerptSyncArchive {
        if owner.kind == .study { return try virtualExcerptSyncArchive(studySetID: owner.id) }
        return try .init(pages: excerptPages("destination_doc=? AND study_set_id=''", [owner.id]),
                         members: excerptMembers("document_id=? AND study_set_id=''", [owner.id]))
    }

    /// A single document version intentionally omits members belonging to other
    /// notebooks. Its canonical origin may already exist in one of those notebooks.
    func restoreNotebookVersionLinks(_ archive: VirtualExcerptSyncArchive, owner: NotebookVersionOwner) throws {
        if owner.kind == .study { try restoreVirtualExcerptSyncArchive(archive, studySetID: owner.id); return }
        for (_, members) in Dictionary(grouping: archive.members, by: \.groupID) {
            guard let first = members.first else { continue }
            let externalOrigins = try excerptMembers("group_id=? AND study_set_id='' AND document_id<>? AND is_origin=1", [first.groupID, owner.id])
            guard externalOrigins.count + members.filter(\.isOrigin).count == 1,
                  Set(members.map(\.site)).count == members.count else { throw NotebookVersionStateError.invalid("关联摘录来源") }
            for member in members {
                guard member.studySetID.isEmpty, member.documentID == owner.id, let row = getExcerpt(id: member.excerptID),
                      row.documentID == owner.id, row.pageIndex == member.pageIndex, row.studySetID.isEmpty else {
                    throw NotebookVersionStateError.invalid("关联摘录成员")
                }
                try saveExcerptMember(member)
            }
        }
        for page in archive.pages {
            guard page.destinationDocumentID == owner.id, page.studySetID.isEmpty else { throw NotebookVersionStateError.invalid("关联页归属") }
            try saveExcerptPage(page)
        }
    }

    public func restoreVirtualExcerptSyncArchive(_ archive: VirtualExcerptSyncArchive, studySetID: String, excerptIDMap: [String:String] = [:]) throws {
        try inTransaction {
            let owners = Set(archive.pages.map(\.studySetID)).union(archive.members.map(\.studySetID))
            guard owners.count <= 1, archive.members.isEmpty || !excerptIDMap.isEmpty || owners.contains(studySetID),
                  Set(archive.members.map(\.excerptID)).count == archive.members.count else {
                throw MarginDatabaseError.encodingFailed
            }
            var groups: [String:String] = [:]
            for (group, members) in Dictionary(grouping: archive.members, by: \.groupID) {
                let origins = members.filter(\.isOrigin)
                guard origins.count == 1, Set(members.map(\.site)).count == members.count,
                      let mapped = excerptIDMap.isEmpty ? group : (excerptIDMap[group] ?? excerptIDMap[origins[0].excerptID]) else {
                    throw MarginDatabaseError.encodingFailed
                }
                groups[group] = mapped
            }
            for var member in archive.members {
                guard let id = excerptIDMap.isEmpty ? member.excerptID : excerptIDMap[member.excerptID],
                      let row = getExcerpt(id: id), row.studySetID == studySetID, row.documentID == member.documentID,
                      row.pageIndex == member.pageIndex else { throw MarginDatabaseError.encodingFailed }
                member.excerptID = id
                guard let group = groups[member.groupID] else { throw MarginDatabaseError.encodingFailed }
                member.groupID = group
                member.studySetID = studySetID
                member.linkedNodeID = member.isOrigin ? row.linkedNodeID : nil
                try saveExcerptMember(member)
                if !member.isOrigin, row.linkedNodeID != nil {
                    var alias = row
                    alias.linkedNodeID = nil
                    try writeExcerptRow(alias)
                }
            }
            for var page in archive.pages {
                guard let destination = getDocument(id: page.destinationDocumentID), destination.format == .pdf,
                      let occurrence = destination.virtualPDF?.pages, occurrence.indices.contains(page.destinationPageIndex),
                      occurrence[page.destinationPageIndex].id == page.occurrenceID,
                      let source = getDocument(id: page.sourceDocumentID), source.format == .pdf, (0..<source.pageCount).contains(page.sourcePageIndex) else {
                    throw MarginVirtualPDFError.invalidOrder
                }
                page.studySetID = studySetID
                for i in page.filters.indices {
                    page.filters[i].excerptIDs = Set(page.filters[i].excerptIDs.map { groups[$0] ?? excerptIDMap[$0] ?? $0 })
                }
                try saveExcerptPage(page)
            }
        }
    }

    private func retireVirtualMember(_ member: Member, changingOwner: Bool, excluding: Set<String> = [],
                                     prefer site: ExcerptSite? = nil) throws -> Excerpt? {
        _ = try virtualExcerptSQL("DELETE FROM virtual_excerpt_members WHERE excerpt_id=?", [member.excerptID])
        guard member.isOrigin else { return nil }
        let remaining = try excerptMembers("group_id=? AND study_set_id=? ORDER BY excerpt_id", [member.groupID, member.studySetID])
            .filter { !excluding.contains($0.excerptID) && getExcerpt(id: $0.excerptID) != nil }
        guard var next = remaining.first(where: { $0.site == site }) ?? remaining.first,
              var source = getExcerpt(id: next.excerptID) else { return nil }
        if changingOwner {
            _ = try virtualExcerptSQL("UPDATE virtual_excerpt_members SET group_id=? WHERE group_id=? AND study_set_id=?",
                                      [next.excerptID, member.groupID, member.studySetID])
            next.groupID = next.excerptID
        } else {
            next.linkedNodeID = member.linkedNodeID
            source.linkedNodeID = member.linkedNodeID
            try writeExcerptRow(source)
        }
        next.isOrigin = true
        try saveExcerptMember(next)
        return source
    }

    private func rehomeVirtualSources(_ changes: [String:Excerpt], studySetID: String) throws {
        guard !changes.isEmpty && !studySetID.isEmpty else { return }
        for var node in listNodes(studySetID: studySetID) {
            let primary = node.excerptID.flatMap { changes[$0] }
            let merged = node.mergedExcerptIDs.map { changes[$0]?.id ?? $0 }
            guard primary != nil || merged != node.mergedExcerptIDs else { continue }
            if let primary {
                node.excerptID = primary.id
                node.documentID = primary.documentID
                node.pageIndex = primary.pageIndex
                node.highlightRect = primary.rects.first
            }
            node.mergedExcerptIDs = merged
            try upsertNode(node)
        }
        for var card in listFlashcards(studySetID: studySetID) {
            guard let source = card.sourceExcerptID.flatMap({ changes[$0] }) else { continue }
            card.sourceExcerptID = source.id
            card.documentID = source.documentID
            card.pageIndex = source.pageIndex
            card.highlightRect = source.rects.first
            try upsertFlashcard(card)
        }
        guard let stored = try studyMindMap(id: studySetID) else { return }
        var book = try StudyXmindMigration.decodeWorkbook(stored.payload)
        var seen = StudyXmindMigration.captureIDs(in: book)
        let oldSeen = seen
        var edited = false
        func rehome(_ topic: inout Topic) {
            let ids = StudyXmindMigration.excerptIDs(for: topic)
            let mapped = ids.map { changes[$0]?.id ?? $0 }
            if mapped != ids {
                StudyXmindMigration.link(&topic, to: mapped)
                seen.formUnion(mapped)
                edited = true
            }
            for i in topic.children.indices { rehome(&topic.children[i]) }
        }
        for i in book.sheets.indices {
            rehome(&book.sheets[i].root)
            for j in book.sheets[i].floating.indices { rehome(&book.sheets[i].floating[j]) }
        }
        for (id, source) in changes where oldSeen.contains(id) { seen.insert(source.id) }
        if edited || oldSeen != seen {
            StudyXmindMigration.recordCaptures(seen, in: &book)
            try StudyXmindMigration.saveCommandWorkbook(book, studyID: studySetID, expectedRevision: stored.revision, database: self)
        }
    }

    /// Adjust logical bindings before changing rows' ordinal page indexes. Each duplicate occurrence keeps its own identity.
    func reorganizeVirtualExcerptPages(documentID: String, positions: [Int:Int]?) throws {
        let bindings = try excerptPages("source_doc=? OR destination_doc=?", [documentID,documentID])
        let members = try excerptMembers("document_id=?", [documentID])
        if bindings.isEmpty && members.isEmpty { return }
        var incoming: [String:[ExcerptSite:Page]] = [:]
        for binding in bindings { incoming[binding.studySetID, default: [:]][binding.destinationSite] = binding }
        func retained(_ site: ExcerptSite) -> Bool { site.document != documentID || positions?[site.page] != nil }
        for var binding in bindings {
            _ = try virtualExcerptSQL("DELETE FROM virtual_excerpt_pages WHERE study_set_id=? AND destination_doc=? AND occurrence_id=?",
                                      [binding.studySetID,binding.destinationDocumentID,binding.occurrenceID.uuidString])
            guard retained(binding.destinationSite) else { continue }
            var visited = Set<ExcerptSite>()
            while !retained(binding.sourceSite), visited.insert(binding.sourceSite).inserted,
                  let upstream = incoming[binding.studySetID]?[binding.sourceSite] {
                binding.sourceDocumentID = upstream.sourceDocumentID
                binding.sourcePageIndex = upstream.sourcePageIndex
                binding.filters = upstream.filters + binding.filters
            }
            guard retained(binding.sourceSite) else { continue }
            if binding.sourceDocumentID == documentID, let page = positions?[binding.sourcePageIndex] { binding.sourcePageIndex = page }
            if binding.destinationDocumentID == documentID, let page = positions?[binding.destinationPageIndex] { binding.destinationPageIndex = page }
            try saveExcerptPage(binding)
        }
        let removed = Set(members.filter { positions?[$0.pageIndex] == nil }.map(\.excerptID))
        var promoted: [String:[String:Excerpt]] = [:]
        for var member in members {
            if let index = positions?[member.pageIndex] {
                if index != member.pageIndex { member.pageIndex = index; try saveExcerptMember(member) }
            } else {
                let previous = incoming[member.studySetID]?[member.site]?.sourceSite
                if let source = try retireVirtualMember(member, changingOwner: false, excluding: removed, prefer: previous) {
                    promoted[member.studySetID, default: [:]][member.excerptID] = source
                } else if positions != nil, member.isOrigin, getExcerpt(id: member.excerptID) != nil {
                    // Removing every occurrence would erase the only remaining copy of this user's capture.
                    throw MarginVirtualPDFError.pageHasNotes(member.pageIndex)
                }
            }
        }
        for (study, changes) in promoted { try rehomeVirtualSources(changes, studySetID: study) }
        if positions != nil {
            for id in removed where getExcerpt(id: id) != nil { try deleteExcerptRow(id: id) }
        }
    }
}
