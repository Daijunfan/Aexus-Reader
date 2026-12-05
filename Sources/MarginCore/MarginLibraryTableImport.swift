import Foundation

/// Both open-library restore operations attach a verified, private SQLite clone.
struct LibraryImportTable {
    let name: String
    let quoted: String
    let columns: String

    private static func quote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    static func describe(in db: MarginDatabase) throws -> [Self] {
        func tables(_ schema: String) throws -> Set<String> {
            Set(try db.queryTextRows("PRAGMA " + schema + ".table_list").compactMap { row in
                guard row.count > 2, row[0] == schema, !row[1].hasPrefix("sqlite_"), row[2] == "table" || row[2] == "virtual" else { return nil }
                return row[1]
            })
        }
        let target = try tables("main")
        guard try tables("restored") == target else { throw WholeLibraryBackupError.invalid("备份与当前资料库的表结构不兼容") }
        return try target.sorted().map { table in
            let name = quote(table)
            let local = try db.queryTextRows("PRAGMA main.table_info(" + name + ")")
            guard !local.isEmpty, try db.queryTextRows("PRAGMA restored.table_info(" + name + ")") == local else {
                throw WholeLibraryBackupError.invalid("数据列不兼容：" + table)
            }
            return Self(name: table, quoted: name, columns: local.map { quote($0[1]) }.joined(separator: ","))
        }
    }

    func copy(to db: MarginDatabase, includingRowID: Bool = false, deduplicating: Bool = false) throws {
        let fields = includingRowID && name == "margin_fts" ? "rowid," + columns : columns
        let insert = deduplicating ? "INSERT OR IGNORE" : "INSERT"
        try db.executeRaw(insert + " INTO main." + quoted + "(" + fields + ") SELECT " + fields + " FROM restored." + quoted)
    }
}

extension MarginDatabase {
    func withPreparedLibrary<T>(at file: URL, _ body: ([LibraryImportTable]) throws -> T) throws -> T {
        _ = try queryTextRows("ATTACH DATABASE ? AS restored", [file.path])
        defer { try? executeRaw("DETACH DATABASE restored") }
        return try body(LibraryImportTable.describe(in: self))
    }

    /// Every owner/record in the prepared DB has a fresh identity. Constraints abort
    /// the entire merge on an unexpected collision; immutable content may be shared.
    public func appendRemappedLibrary(from file: URL) throws {
        let writer = try MarginDatabase(path: databasePath)
        let incoming = try MarginDatabase(path: file.path)
        let incomingCategories = try MarginLibraryCategoryCatalog.list(in: incoming)
        try writer.withPreparedLibrary(at: file) { tables in
            try writer.inTransaction {
                try writer.executeRaw("PRAGMA defer_foreign_keys=ON")
                guard try writer.queryTextRows("""
                    SELECT a.hash FROM main.notebook_version_objects a JOIN restored.notebook_version_objects b USING(hash)
                    WHERE a.bytes != b.bytes LIMIT 1
                    """).isEmpty else { throw WholeLibraryBackupError.invalid("相同版本摘要指向不同的内容") }
                let currentCategories = try MarginLibraryCategoryCatalog.list(in: writer)
                try MarginLibraryCategoryCatalog.mergeLibraryCategories(incomingCategories, keeping: currentCategories, into: writer)
                for table in tables {
                    switch table.name {
                    case "app_kv":
                        // Keep local preferences, scheduling state and the active undo owner's journals.
                        try writer.executeRaw("""
                            INSERT OR IGNORE INTO main.app_kv(key,value) SELECT key,value FROM restored.app_kv
                            WHERE key NOT IN ('cli.undo_stack_v1','cli.redo_stack_v1','library.category-catalog.v1')
                            AND key NOT GLOB 'cli.undo_workbook.*' AND key NOT GLOB 'cli.undo_extended_note.*'
                            AND key NOT GLOB 'library.backup.*' AND key NOT GLOB 'notebook.restore/*'
                            """)
                    case "notebook_version_file_cache": continue
                    case "notebook_version_objects": try table.copy(to: writer, deduplicating: true)
                    default: try table.copy(to: writer)
                    }
                }
                writer.markVersionCatalogChanged()
            }
        }
    }
}
