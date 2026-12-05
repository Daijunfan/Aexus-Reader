import Foundation
import MarginCore

public struct LibraryBackupReplacementReport: Codable, Sendable {
    public let archive: LibraryBackupReport
    public let databasePath: String
    public let previousDatabasePath: String
}

public extension MarginLibraryArchive {
    /// Replaces the contents behind the current open SQLite handle without moving its
    /// WAL or overwriting originals. Prior notebook files stay available to the sibling
    /// recovery database; restored attachments live in a separately owned directory.
    static func replaceCurrent(from package: URL, database: MarginDatabase, expectedPackageDigest: String? = nil) throws -> LibraryBackupReplacementReport {
        let root = MarginWholeLibraryBackup.storageRoot(for: database)
        let id = UUID().uuidString
        let retained = database.managedDocumentsDirectory.appendingPathComponent("RestoredLibraries", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
        let previous = root.appendingPathComponent("Aexus-before-restore-" + id + ".sqlite")
        let guardState = try MarginLibraryReplacement(database: database)
        var report = try restoreNew(from: package, to: retained, expectedPackageDigest: expectedPackageDigest)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: retained) } }
        let restored = retained.appendingPathComponent("library.sqlite")
        try MarginWholeLibraryBackup.rebaseForActiveRestore(databaseAt: restored, from: retained, to: root)
        try guardState.commit(verifiedDatabase: restored, previousDatabase: previous)
        committed = true
        for ext in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: restored.path + ext) }
        report.libraryPath = database.databasePath
        return .init(archive: report, databasePath: database.databasePath, previousDatabasePath: previous.path)
    }
}
