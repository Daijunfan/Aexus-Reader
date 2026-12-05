import Foundation
import MarginCore

public struct LibraryBackupHistoryEntry: Codable, Sendable {
    public let packagePath: String
    public let report: LibraryBackupReport?
    public let error: String?

    public let status: String

    init(packagePath: String, report: LibraryBackupReport?, error: String?) {
        self.packagePath = packagePath
        self.report = report
        self.error = error
        status = report == nil ? "unreadable" : "indexed"
    }
}

public extension MarginLocalBackupSchedule {
    static func history(in folder: URL) throws -> [LibraryBackupHistoryEntry] {
        let candidates = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                                      options: [.skipsHiddenFiles])
        var entries: [LibraryBackupHistoryEntry] = []
        for file in candidates where file.pathExtension.lowercased() == "aexusbackup" {
            try Task.checkCancellation()
            do {
                let metadata = try MarginLibraryArchive.summary(at: file)
                entries.append(.init(packagePath: metadata.packagePath, report: metadata, error: nil))
            } catch {
                if error is CancellationError { throw error }
                entries.append(.init(packagePath: file.path, report: nil, error: error.localizedDescription))
            }
        }
        return entries.sorted {
            let lhs = $0.report?.createdAt ?? .distantPast, rhs = $1.report?.createdAt ?? .distantPast
            return lhs == rhs ? $0.packagePath < $1.packagePath : lhs > rhs
        }
    }
}
