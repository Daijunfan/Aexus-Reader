import Foundation

/// Tracks commits through an independent SQLite connection while an archive is
/// checked and unpacked. The destination connection stays open for its readers.
public final class MarginLibraryReplacement {
    private let writer: MarginDatabase
    private let observedVersion: String

    public init(database: MarginDatabase) throws {
        writer = try MarginDatabase(path: database.databasePath)
        guard let observed = try writer.queryTextRows("PRAGMA main.data_version").first?.first else {
            throw WholeLibraryBackupError.database("无法读取当前资料库状态")
        }
        observedVersion = observed
    }

    /// The previous SQLite image is a sibling of the original database. Its original
    /// ManagedDocuments and Media directories remain in place after replacement.
    public func commit(verifiedDatabase: URL, previousDatabase: URL) throws {
        let active = URL(fileURLWithPath: writer.databasePath).standardizedFileURL.resolvingSymlinksInPath()
        let input = verifiedDatabase.standardizedFileURL.resolvingSymlinksInPath()
        let previous = previousDatabase.standardizedFileURL.resolvingSymlinksInPath()
        guard input != active, previous != active, previous != input,
              previous.deletingLastPathComponent().path == active.deletingLastPathComponent().path else {
            throw WholeLibraryBackupError.conflict("恢复和留档位置与当前资料库冲突")
        }
        try writer.withPreparedLibrary(at: input) { tables in
            try writer.copyCommittedLibrary(to: previous)
            var committed = false
            defer {
                if !committed { for ext in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: previous.path + ext) } }
            }
            try writer.inTransaction {
                guard try writer.queryTextRows("PRAGMA main.data_version").first?.first == observedVersion else {
                    throw WholeLibraryBackupError.conflict("准备恢复期间当前资料库已有新写入，请重新确认")
                }
                try writer.executeRaw("""
                    PRAGMA defer_foreign_keys=ON;
                    CREATE TEMP TABLE before_owners AS
                        SELECT 'study' AS kind,id FROM main.study_sets UNION SELECT 'document',id FROM main.documents;
                    CREATE TEMP TABLE before_papers AS SELECT id,document_id,study_set_id,page_index,revision FROM main.pdf_extended_notes;
                    CREATE UNIQUE INDEX temp.idx_before_papers ON before_papers(id);
                    CREATE TEMP TABLE before_maps AS SELECT id,MAX(rev) AS revision FROM (
                        SELECT study_set_id AS id,revision AS rev FROM main.study_mind_maps
                        UNION ALL SELECT substr(key,length('study.map.revision-floor.')+1),CAST(value AS INTEGER)
                                  FROM main.app_kv WHERE key GLOB 'study.map.revision-floor.*'
                    ) GROUP BY id;
                    CREATE UNIQUE INDEX temp.idx_before_maps ON before_maps(id);
                    """)
                for table in tables { try writer.executeRaw("DELETE FROM main." + table.quoted) }
                for table in tables { try table.copy(to: writer, includingRowID: true) }
                // Open editors may still hold optimistic revisions from before the switch.
                try writer.executeRaw("""
                    UPDATE main.pdf_extended_notes SET revision=MAX(revision, (SELECT b.revision FROM before_papers b WHERE b.id=pdf_extended_notes.id))+1
                        WHERE id IN (SELECT id FROM before_papers);
                    UPDATE main.pdf_extended_notes SET payload_json=json_set(payload_json,'$.revision', revision)
                        WHERE payload_json IS NOT NULL AND id IN (SELECT id FROM before_papers);
                    INSERT OR IGNORE INTO main.pdf_extended_notes(id,document_id,study_set_id,page_index,revision,payload_json)
                        SELECT id,document_id,study_set_id,page_index,revision+1,NULL FROM before_papers b
                        WHERE EXISTS(SELECT 1 FROM main.documents d WHERE d.id=b.document_id)
                          AND (b.study_set_id='' OR EXISTS(SELECT 1 FROM main.study_sets s WHERE s.id=b.study_set_id));
                    UPDATE main.study_mind_maps SET revision=MAX(revision,(SELECT b.revision FROM before_maps b WHERE b.id=study_mind_maps.study_set_id))+1
                        WHERE study_set_id IN (SELECT id FROM before_maps);
                    INSERT INTO main.app_kv(key,value)
                        SELECT 'study.map.revision-floor.'||id,CAST(revision+1 AS TEXT) FROM before_maps WHERE 1
                        ON CONFLICT(key) DO UPDATE SET value=CAST(MAX(CAST(value AS INTEGER),CAST(excluded.value AS INTEGER)) AS TEXT);
                    DELETE FROM main.app_kv WHERE key IN ('cli.undo_stack_v1','cli.redo_stack_v1','library.backup.rebased-file-v1')
                        OR key GLOB 'cli.undo_workbook.*' OR key GLOB 'cli.undo_extended_note.*';
                    INSERT OR REPLACE INTO main.app_kv(key,value)
                        SELECT 'notebook.restore/'||kind||'/'||id,hex(randomblob(16)) FROM
                            (SELECT kind,id FROM before_owners UNION SELECT 'study',id FROM main.study_sets UNION SELECT 'document',id FROM main.documents);
                    """)
                writer.markVersionCatalogChanged()
            }
            committed = true
        }
    }
}
