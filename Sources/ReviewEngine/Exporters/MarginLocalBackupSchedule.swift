import CryptoKit
import Darwin
import Foundation
import MarginCore

public enum LibraryBackupFrequency: String, Codable, CaseIterable, Sendable {
    case manual, hourly, sixHours, twelveHours, daily, weekly

    var interval: TimeInterval? {
        switch self {
        case .manual: return nil
        case .hourly: return 3_600
        case .sixHours: return 21_600
        case .twelveHours: return 43_200
        case .daily: return 86_400
        case .weekly: return 604_800
        }
    }
}

public struct LibraryBackupScheduleStatus: Codable, Sendable {
    public var folder: String?
    public var frequency: LibraryBackupFrequency = .manual
    public var mode: LibraryBackupMode = .full
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    public var lastPackage: String?
    public var lastError: String?
}

public struct LibraryBackupRun: Codable, Sendable {
    public let outcome: String
    public let status: LibraryBackupScheduleStatus
    public let report: LibraryBackupReport?
}

public enum MarginLocalBackupSchedule {
    private static let fm = FileManager.default

    // The schedule belongs to this Mac and DB path. Restoring a library elsewhere
    // must not enable a job that writes to the exporting user's backup directory.
    private static func sidecar(_ db: MarginDatabase) -> URL {
        let file = URL(fileURLWithPath: db.databasePath).standardizedFileURL.resolvingSymlinksInPath()
        return file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".backup-schedule.json")
    }

    public static func status(for database: MarginDatabase) throws -> LibraryBackupScheduleStatus {
        let file = sidecar(database)
        guard fm.fileExists(atPath: file.path) else { return .init() }
        return try JSONDecoder().decode(LibraryBackupScheduleStatus.self, from: Data(contentsOf: file))
    }

    private static func save(_ status: LibraryBackupScheduleStatus, database: MarginDatabase) throws {
        try JSONEncoder().encode(status).write(to: sidecar(database), options: .atomic)
    }

    private static func locked<T>(_ db: MarginDatabase, busy: () throws -> T, perform: () throws -> T) throws -> T {
        let fd = Darwin.open(sidecar(db).appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return try busy() }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try perform()
    }

    public static func configure(database: MarginDatabase, folder: URL?, frequency: LibraryBackupFrequency,
                                 mode: LibraryBackupMode) throws -> LibraryBackupScheduleStatus {
        try configure(database: database, folder: folder, frequency: frequency, mode: mode, install: LocalLibraryBackupJob.update)
    }

    static func configure(database: MarginDatabase, folder: URL?, frequency: LibraryBackupFrequency, mode: LibraryBackupMode,
                          install: (MarginDatabase, Bool) throws -> Void) throws -> LibraryBackupScheduleStatus {
        try locked(database, busy: { throw MarginPackageError.corruptPackage("备份正在运行，请稍后再更改设置。") }) {
            let prior = try status(for: database)
            let directory = folder?.standardizedFileURL.resolvingSymlinksInPath()
            if frequency != .manual, directory == nil { throw MarginPackageError.corruptPackage("请先选择本地备份文件夹。") }
            if let directory {
                let roots = [database.managedDocumentsDirectory, database.mediaDirectoryURL]
                guard !roots.contains(where: { directory.pathComponents.starts(with: $0.standardizedFileURL.resolvingSymlinksInPath().pathComponents) }) else {
                    throw MarginPackageError.corruptPackage("请选择资料库管理目录以外的位置。")
                }
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            var next = prior
            next.frequency = frequency
            next.mode = mode
            next.folder = directory?.path
            if next.folder != prior.folder { next.lastSuccess = nil; next.lastPackage = nil; next.lastError = nil }
            try save(next, database: database)
            do {
                if frequency != .manual || prior.frequency != .manual { try install(database, frequency != .manual) }
            } catch {
                try save(prior, database: database)
                throw error
            }
            return next
        }
    }

    public static func run(database: MarginDatabase, force: Bool) throws -> LibraryBackupRun {
        try locked(database, busy: { .init(outcome: "busy", status: try status(for: database), report: nil) }) {
            var current = try status(for: database)
            let now = Date()
            if !force {
                guard let interval = current.frequency.interval else { return .init(outcome: "manual", status: current, report: nil) }
                if let last = current.lastSuccess, now.timeIntervalSince(last) < interval { return .init(outcome: "notDue", status: current, report: nil) }
            }
            guard let folder = current.folder else { throw MarginPackageError.corruptPackage("请先配置本地备份文件夹。") }
            current.lastAttempt = now
            do {
                var directory: ObjCBool = false
                guard fm.fileExists(atPath: folder, isDirectory: &directory), directory.boolValue else { throw CocoaError(.fileNoSuchFile) }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd_HHmmss"
                let name = "Aexus-" + formatter.string(from: now) + "-" + UUID().uuidString.prefix(8) + ".aexusbackup"
                let url = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name)
                let previous = current.lastPackage.map { URL(fileURLWithPath: $0) }
                let report = try MarginLibraryArchive.export(database: database, mode: current.mode, to: url, sharingBlocksWith: previous)
                current.lastSuccess = Date(); current.lastPackage = report.packagePath; current.lastError = nil
                try save(current, database: database)
                return .init(outcome: "saved", status: current, report: report)
            } catch {
                current.lastError = error.localizedDescription
                try save(current, database: database)
                throw error
            }
        }
    }
}

private enum LocalLibraryBackupJob {
    static func update(database: MarginDatabase, enabled: Bool) throws {
        let fm = FileManager.default
        let path = URL(fileURLWithPath: database.databasePath).standardizedFileURL.resolvingSymlinksInPath().path
        let id = "com.aexus.marginreader.backup." + SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let domain = "gui/" + String(getuid())
        let folder = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let file = folder.appendingPathComponent(id + ".plist")

        @discardableResult func launchctl(_ args: [String], required: Bool) throws -> Bool {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            task.arguments = args
            task.standardOutput = FileHandle.nullDevice
            let errors = Pipe()
            task.standardError = errors
            try task.run()
            let detail = errors.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            if required && task.terminationStatus != 0 {
                throw NSError(domain: "AexusBackupJob", code: Int(task.terminationStatus), userInfo: [
                    NSLocalizedDescriptionKey: String(decoding: detail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)])
            }
            return task.terminationStatus == 0
        }

        let loaded = try launchctl(["print", domain + "/" + id], required: false)
        if !enabled {
            if loaded { try launchctl(["bootout", domain + "/" + id], required: true) }
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            return
        }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/bin/aexus-margin")
        let binary = fm.isExecutableFile(atPath: bundled.path) ? bundled : URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        guard fm.isExecutableFile(atPath: binary.path) else { throw CocoaError(.fileNoSuchFile) }
        let plist: [String: Any] = ["Label": id, "ProgramArguments": [binary.path, "--db", path, "backup", "run-due", "--quiet"],
                                    "ProcessType": "Background", "StartInterval": 600, "LowPriorityIO": true,
                                    "EnvironmentVariables": ["AEXUS_MARGIN_CLI": "1"]]
        let bytes = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let previous = try? Data(contentsOf: file)
        if loaded, previous == bytes { return }
        if loaded { try launchctl(["bootout", domain + "/" + id], required: true) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try bytes.write(to: file, options: .atomic)
            try launchctl(["bootstrap", domain, file.path], required: true)
        } catch {
            if let previous { try previous.write(to: file, options: .atomic) }
            else { try? fm.removeItem(at: file) }
            if loaded { _ = try? launchctl(["bootstrap", domain, file.path], required: false) }
            throw error
        }
    }
}
