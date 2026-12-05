import Foundation
import MarginCore

public struct LibraryBackupMergeReport: Codable, Sendable {
    public let archive: LibraryBackupReport
    public let databasePath: String
    public let studyIDs: [String: String]
    public let documentIDs: [String: String]
    public let folderIDs: [String: String]
    public let versionIDs: [String: String]
}

public extension MarginLibraryArchive {
    /// Imports independent copies. All rewriting happens on a private, verified clone;
    /// the live library acquires its write lock only when the complete graph is ready.
    static func merge(from package: URL, into database: MarginDatabase,
                      expectedPackageDigest: String? = nil) throws -> LibraryBackupMergeReport {
        let root = MarginWholeLibraryBackup.storageRoot(for: database)
        let retained = database.managedDocumentsDirectory.appendingPathComponent("RestoredLibraries", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        var report = try restoreNew(from: package, to: retained, expectedPackageDigest: expectedPackageDigest)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: retained) } }
        let file = retained.appendingPathComponent("library.sqlite")
        try MarginWholeLibraryBackup.rebaseForActiveRestore(databaseAt: file, from: retained, to: root)
        let ids = LibraryMergeIdentities()
        func map(_ values: [String], _ kind: LibraryMergeEntity) -> [String: String] {
            Dictionary(uniqueKeysWithValues: values.map { ($0, ids.id($0, as: kind)) })
        }
        let references = try { () -> ([String:String], [String:String], [String:String], [String:String]) in
            let source = try MarginDatabase(path: file.path)
            let store = NotebookVersionStore(database: source)
            let studies = map(source.listStudySets(includeTrashed: true).map(\.id), .study)
            let docs = map(source.listDocuments(includeTrashed: true).map(\.id), .document)
            let folders = map(source.listFolders().map(\.id), .folder)
            let versions = map(try store.list().map(\.id), .version)
            try store.remapForLibraryMerge(identities: ids, activeRoot: root)
            return (studies, docs, folders, versions)
        }()
        try MarginLibraryMergeGraph.remap(databaseAt: file, identities: ids)
        try database.appendRemappedLibrary(from: file)
        committed = true
        for ext in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: file.path + ext) }
        report.libraryPath = database.databasePath
        return .init(archive: report, databasePath: database.databasePath, studyIDs: references.0, documentIDs: references.1,
                     folderIDs: references.2, versionIDs: references.3)
    }
}
