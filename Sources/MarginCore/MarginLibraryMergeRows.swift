import Foundation

extension MarginLibraryMergeGraph {
    public static func remap(databaseAt url: URL, identities: LibraryMergeIdentities) throws {
        try MarginWholeLibraryBackup.validatePreparedForMerge(databaseAt: url)
        let db = try MarginDatabase(path: url.path)
        try db.inTransaction {
            guard db.getSetting(forKey: LibraryBackupPaths.mergeReceiptKey) == (try LibraryBackupPaths.fileReceipt(url))
            else {
                throw WholeLibraryBackupError.invalid("数据库副本不再可用于合并")
            }
            if try !db.queryTextRows("SELECT id FROM notebook_versions LIMIT 1").isEmpty {
                guard
                    db.getSetting(forKey: "library.backup.history-merge-namespace-v1")
                        == identities.namespace.uuidString
                else {
                    throw WholeLibraryBackupError.invalid("历史版本尚未按同一身份映射处理")
                }
            }
            try db.executeRaw("PRAGMA defer_foreign_keys=ON")
            let writer = MergeRows(db: db, ids: identities)
            try writer.run()
            try db.removeSetting(forKey: LibraryBackupPaths.mergeReceiptKey)
        }
    }

    private struct MergeRows {
        let db: MarginDatabase
        let ids: LibraryMergeIdentities
        typealias Field = (column: String, entity: LibraryMergeEntity)

        /// Read bounded batches of rowids, finalizing each SQLite cursor before an
        /// UPDATE. Even changing an indexed primary key cannot revisit a moved row.
        func each(_ table: String, _ body: (String) throws -> Void) throws {
            guard let maxRow = try db.queryTextRows("SELECT MAX(rowid) FROM \(table)").first?.first,
                Int64(maxRow) != nil
            else { return }
            var last: String?
            while true {
                try Task.checkCancellation()
                let batch: [[String]]
                if let last {
                    batch = try db.queryTextRows(
                        "SELECT rowid FROM \(table) WHERE rowid>? AND rowid<=? ORDER BY rowid LIMIT 256",
                        [last, maxRow])
                } else {
                    batch = try db.queryTextRows(
                        "SELECT rowid FROM \(table) WHERE rowid<=? ORDER BY rowid LIMIT 256", [maxRow])
                }
                if batch.isEmpty { return }
                for row in batch { try body(row[0]) }
                last = batch.last?[0]
            }
        }

        func entities(_ table: String, _ entity: LibraryMergeEntity, _ foreign: [Field] = []) throws {
            let columns: [Field] = [("id", entity)] + foreign
            let names = columns.map(\.column).joined(separator: ",")
            let assignments = columns.map { "\($0.column)=CASE WHEN \($0.column) IS NULL THEN NULL ELSE ? END" }.joined(
                separator: ",")
            try each(table) { rowID in
                guard
                    let row = try db.queryTextRows(
                        "SELECT \(names),payload_json IS NULL,payload_json FROM \(table) WHERE rowid=?", [rowID]
                    ).first
                else {
                    throw WholeLibraryBackupError.conflict(table)
                }
                var values = columns.enumerated().map { ids.id(row[$0.offset], as: $0.element.entity) }
                guard !row[0].isEmpty, values[0] != row[0] else {
                    throw WholeLibraryBackupError.invalid("\(table) 的记录身份")
                }
                if row[columns.count] == "1" {
                    guard table == "pdf_extended_notes" else { throw WholeLibraryBackupError.invalid("\(table) 的记录为空") }
                    _ = try db.queryTextRows("UPDATE \(table) SET \(assignments) WHERE rowid=?", values + [rowID])
                } else {
                    var object = try MarginLibraryMergeGraph.json(Data(row[columns.count + 1].utf8))
                    guard object["id"] as? String == row[0] else {
                        throw WholeLibraryBackupError.invalid("\(table) 的标识不一致")
                    }
                    try MarginLibraryMergeGraph.entity(&object, kind: entity, ids: ids)
                    values.append(String(decoding: try MarginLibraryMergeGraph.encode(object), as: UTF8.self))
                    _ = try db.queryTextRows(
                        "UPDATE \(table) SET \(assignments),payload_json=? WHERE rowid=?", values + [rowID])
                }
            }
        }

        func columns(_ table: String, _ fields: [Field]) throws {
            let names = fields.map(\.column).joined(separator: ",")
            let assignments = fields.map { "\($0.column)=CASE WHEN \($0.column) IS NULL THEN NULL ELSE ? END" }.joined(
                separator: ",")
            try each(table) { rowID in
                guard let row = try db.queryTextRows("SELECT \(names) FROM \(table) WHERE rowid=?", [rowID]).first
                else {
                    throw WholeLibraryBackupError.conflict(table)
                }
                let mapped = fields.enumerated().map { ids.id(row[$0.offset], as: $0.element.entity) }
                _ = try db.queryTextRows("UPDATE \(table) SET \(assignments) WHERE rowid=?", mapped + [rowID])
            }
        }

        func maps() throws {
            try each("study_mind_maps") { rowID in
                guard
                    let row = try db.queryTextRows(
                        "SELECT study_set_id,payload_json FROM study_mind_maps WHERE rowid=?", [rowID]
                    ).first
                else {
                    throw WholeLibraryBackupError.conflict("脑图")
                }
                var book = try MarginLibraryMergeGraph.json(Data(row[1].utf8))
                try MarginLibraryMergeGraph.workbook(&book, ids)
                _ = try db.queryTextRows(
                    "UPDATE study_mind_maps SET study_set_id=?,payload_json=? WHERE rowid=?",
                    [
                        ids.id(row[0], as: .study),
                        String(decoding: try MarginLibraryMergeGraph.encode(book), as: UTF8.self), rowID,
                    ])
            }
        }

        func virtualPages() throws {
            try each("virtual_excerpt_pages") { rowID in
                guard
                    let row = try db.queryTextRows(
                        """
                        SELECT study_set_id,source_doc,destination_doc,filters_json FROM virtual_excerpt_pages WHERE rowid=?
                        """, [rowID]
                    ).first,
                    var filters = try JSONSerialization.jsonObject(with: Data(row[3].utf8)) as? [Object]
                else {
                    throw WholeLibraryBackupError.invalid("虚拟摘录筛选")
                }
                for i in filters.indices { MarginLibraryMergeGraph.filter(&filters[i], ids) }
                _ = try db.queryTextRows(
                    """
                    UPDATE virtual_excerpt_pages SET study_set_id=?,source_doc=?,destination_doc=?,filters_json=? WHERE rowid=?
                    """,
                    [
                        ids.id(row[0], as: .study), ids.id(row[1], as: .document), ids.id(row[2], as: .document),
                        String(decoding: try MarginLibraryMergeGraph.encode(filters), as: UTF8.self), rowID,
                    ])
            }
        }

        func searchIndex() throws {
            try each("margin_fts") { rowID in
                guard
                    let row = try db.queryTextRows(
                        "SELECT entity_kind,entity_id,study_set_id,document_id,page_index FROM margin_fts WHERE rowid=?",
                        [rowID]
                    ).first
                else {
                    throw WholeLibraryBackupError.conflict("搜索索引")
                }
                let document = ids.id(row[3], as: .document)
                let entity: String
                switch row[0] {
                case "documentPage": entity = document + "#p" + row[4]
                case "ocrText" where row[1] == row[3] + "#ocr" + row[4]: entity = document + "#ocr" + row[4]
                case "excerpt", "ocrText": entity = ids.id(row[1], as: .excerpt)
                case "mindMapNode": entity = ids.id(row[1], as: .node)
                case "flashcard": entity = ids.id(row[1], as: .flashcard)
                // A comment's ID is local to the copied study. Its authored contents remain searchable.
                case "comment": entity = row[1]
                default: throw WholeLibraryBackupError.invalid("未知搜索索引类型：\(row[0])")
                }
                _ = try db.queryTextRows(
                    "UPDATE margin_fts SET entity_id=?,study_set_id=?,document_id=? WHERE rowid=?",
                    [entity, ids.id(row[2], as: .study), document, rowID])
            }
        }

        func settings() throws {
            let scoped: [(String, LibraryMergeEntity)] = [
                ("virtual_toc.v1.", .document), ("custom_toc.", .document), ("reader.image.source.", .document),
                ("mn4.studySet.coverPaletteIndex.", .study), ("study.map.revision-floor.", .study),
                ("notebook.restore/document/", .document), ("notebook.restore/study/", .study),
                ("focused_branch_", .study), ("focused_node_", .study),
            ]
            try each("app_kv") { rowID in
                guard let row = try db.queryTextRows("SELECT key,value FROM app_kv WHERE rowid=?", [rowID]).first else {
                    return
                }
                let key = row[0]
                var revisedKey = key
                var value = row[1]
                if let (prefix, kind) = scoped.first(where: { key.hasPrefix($0.0) }) {
                    revisedKey = prefix + ids.id(String(key.dropFirst(prefix.count)), as: kind)
                    if prefix == "focused_branch_" || prefix == "focused_node_" { value = ids.id(value, as: .node) }
                } else if key.hasPrefix("bookmark_note."), let dot = key.lastIndex(of: "."),
                    Int(key[key.index(after: dot)...]) != nil
                {
                    let start = key.index(key.startIndex, offsetBy: "bookmark_note.".count)
                    if start < dot {
                        revisedKey = "bookmark_note." + ids.id(String(key[start..<dot]), as: .document) + key[dot...]
                    }
                } else if key == "review.starred.cardIDs" {
                    if let cardIDs = try? JSONDecoder().decode([String].self, from: Data(value.utf8)) {
                        value = String(
                            decoding: try MarginLibraryMergeGraph.encode(cardIDs.map { ids.id($0, as: .flashcard) }),
                            as: UTF8.self)
                    }
                } else if key == "active_studyset_id" {
                    value = ids.id(value, as: .study)
                } else {
                    return
                }
                _ = try db.queryTextRows("UPDATE app_kv SET key=?,value=? WHERE rowid=?", [revisedKey, value, rowID])
            }
        }

        func run() throws {
            try entities("folders", .folder, [("parent_id", .folder)])
            try entities("documents", .document, [("folder_id", .folder)])
            try columns("document_pages", [("document_id", .document)])
            try entities("study_sets", .study, [("folder_id", .folder)])
            try maps()
            try entities("excerpts", .excerpt, [("study_set_id", .study), ("document_id", .document)])
            try virtualPages()
            try columns(
                "virtual_excerpt_members",
                [
                    ("excerpt_id", .excerpt), ("group_id", .excerpt), ("study_set_id", .study),
                    ("document_id", .document), ("linked_node_id", .node),
                ])
            try entities("page_annotations", .annotation, [("study_set_id", .study), ("document_id", .document)])
            try entities("pdf_extended_notes", .paper, [("document_id", .document), ("study_set_id", .study)])
            try entities("mindmap_nodes", .node, [("study_set_id", .study), ("parent_id", .node)])
            try entities("mindmap_frames", .frame, [("study_set_id", .study)])
            try entities(
                "cross_links", .link, [("study_set_id", .study), ("source_node_id", .node), ("target_node_id", .node)])
            try entities("flashcards", .flashcard, [("study_set_id", .study)])
            try entities("review_logs", .reviewLog, [("card_id", .flashcard), ("study_set_id", .study)])
            try searchIndex()
            try settings()
        }
    }
}
