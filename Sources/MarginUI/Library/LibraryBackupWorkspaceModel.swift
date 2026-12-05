import Foundation
import MarginCore
import ReviewEngine

@MainActor
final class LibraryBackupWorkspaceModel: ObservableObject {
    enum Section: String, CaseIterable { case create = "手动备份", restore = "检查与恢复", schedule = "本机计划" }
    enum RestoreAction { case newLibrary, merge, replace }
    enum Receipt {
        case created, inspected, restored, merged, replaced, scheduled
        var section: Section {
            switch self { case .created: return .create; case .scheduled: return .schedule; default: return .restore }
        }
        var title: String {
            switch self {
            case .created: return "备份已创建"; case .inspected: return "备份检查完成"
            case .restored: return "新文库已恢复"; case .merged: return "已合并到当前资料库"
            case .replaced: return "当前资料库已替换"; case .scheduled: return "本机计划备份已完成"
            }
        }
    }
    struct Imported {
        let documentIDs: [String:String]
        let studyIDs: [String:String]
        var documents: Set<String> { Set(documentIDs.values) }
        var studies: Set<String> { Set(studyIDs.values) }
        let folders: Int
        let versions: Int
    }
    typealias Configure = @Sendable (MarginDatabase, URL?, LibraryBackupFrequency, LibraryBackupMode) throws -> LibraryBackupScheduleStatus
    private let store: MarginWorkspaceStore
    private let configure: Configure
    private let launchLibrary: @MainActor (MarginLibraryInstanceLaunch) async throws -> Void
    private var queuedInspection: URL?
    private var historyRequest = 0

    @Published var section: Section = .create
    @Published var mode: LibraryBackupMode = .full
    @Published var exportPath = ""
    @Published var packagePath = "" {
        didSet {
            if packagePath != oldValue {
                inspected = nil; confirmation = nil
                if resultSection == .restore { clearReceipt() }
            }
        }
    }
    @Published var restorePath = "" { didSet { if restorePath != oldValue && confirmation == .newLibrary { confirmation = nil } } }
    @Published var scheduleFolder = ""
    @Published var frequency: LibraryBackupFrequency = .manual
    @Published var scheduleMode: LibraryBackupMode = .full
    @Published private(set) var savedSchedule: LibraryBackupScheduleStatus?
    @Published private(set) var inspected: LibraryBackupReport?
    @Published private(set) var result: LibraryBackupReport?
    @Published private(set) var receipt: Receipt?
    var resultSection: Section? { receipt?.section }
    var resultTitle: String { receipt?.title ?? "" }
    @Published private(set) var completedBackupAction = 0
    @Published private(set) var progress = ""
    @Published private(set) var error = ""
    @Published private(set) var confirmation: RestoreAction?
    var confirmingRestore: Bool { confirmation == .newLibrary }
    var confirmingReplacement: Bool { confirmation == .replace }
    @Published private(set) var previousDatabasePath: String?
    @Published private(set) var replacedDatabasePath: String?
    @Published private(set) var imported: Imported?
    @Published private(set) var history: [LibraryBackupHistoryEntry] = []
    @Published private(set) var historyError = ""
    @Published private(set) var readingHistory = false
    @Published private(set) var statusMessage = ""

    init(store: MarginWorkspaceStore,
         launchLibrary: @escaping @MainActor (MarginLibraryInstanceLaunch) async throws -> Void = { try await $0.open() },
         configure: @escaping Configure = { database, folder, frequency, mode in
        try MarginLocalBackupSchedule.configure(database: database, folder: folder, frequency: frequency, mode: mode)
    }) {
        self.store = store
        self.configure = configure
        self.launchLibrary = launchLibrary
    }

    var busy: Bool { !progress.isEmpty }
    var databasePath: String { store.database.databasePath }
    var hasScheduleEdits: Bool {
        scheduleFolder != (savedSchedule?.folder ?? "") || frequency != (savedSchedule?.frequency ?? .manual)
            || scheduleMode != (savedSchedule?.mode ?? .full)
    }
    var includesOriginals: Bool {
        get { scheduleMode == .full || scheduleMode == .studyDocuments }
        set { scheduleMode = newValue ? .full : .notesAndHistory }
    }
    var canRunNow: Bool { !busy && !hasScheduleEdits && savedSchedule?.folder != nil }

    func readSchedule() async {
        let db = store.database
        do {
            let value = try await Task.detached(priority: .utility) { try MarginLocalBackupSchedule.status(for: db) }.value
            if !busy && !hasScheduleEdits { apply(value) }
            else if !busy { savedSchedule = value }
            if savedSchedule?.folder == value.folder { await readHistory(in: value.folder) }
        } catch { self.error = error.localizedDescription }
    }

    func receiveFinderPackage(_ url: URL) {
        if busy { queuedInspection = url; return }
        section = .restore
        packagePath = url.path
        restorePath = ""
        inspect()
    }

    private func readHistory(in path: String?) async {
        historyRequest &+= 1
        let token = historyRequest
        guard let path else { history = []; historyError = ""; readingHistory = false; return }
        readingHistory = true
        defer { if historyRequest == token { readingHistory = false } }
        do {
            let entries = try await Task.detached(priority: .utility) {
                try MarginLocalBackupSchedule.history(in: URL(fileURLWithPath: path, isDirectory: true))
            }.value
            if token == historyRequest, savedSchedule?.folder == path { history = entries; historyError = "" }
        } catch {
            if token == historyRequest { history = []; historyError = error.localizedDescription }
        }
    }

    private func clearReceipt() {
        result = nil; receipt = nil; replacedDatabasePath = nil; previousDatabasePath = nil; imported = nil
    }

    private func record(_ report: LibraryBackupReport, as kind: Receipt) {
        clearReceipt()
        result = report; receipt = kind
        if kind != .inspected { completedBackupAction += 1 }
    }

    func create() {
        guard !busy, let destination = location(exportPath, label: "备份包") else { return }
        let db = store.database, mode = mode
        work("正在创建备份", flush: true, operation: {
            try MarginLibraryArchive.export(database: db, mode: mode, to: destination)
        }) { report in
            self.record(report, as: .created)
        }
    }

    func inspect() {
        guard !busy, let package = location(packagePath, label: "备份包") else { return }
        let input = packagePath
        confirmation = nil
        inspected = nil
        if resultSection == .restore { clearReceipt() }
        work("正在检查备份", operation: { try MarginLibraryArchive.inspect(at: package) }) { report in
            guard self.packagePath == input else { return }
            self.inspected = report; self.record(report, as: .inspected)
        }
    }

    func requestRestore() {
        guard !busy, inspected != nil, location(restorePath, label: "新文库") != nil else { return }
        error = ""; confirmation = .newLibrary
    }

    func cancelRestore() { confirmation = nil }

    func requestReplacement() {
        guard !busy, inspected != nil else { return }
        error = ""; confirmation = .replace
    }

    func requestMerge() {
        guard !busy, inspected != nil else { return }
        error = ""; confirmation = .merge
    }

    func restoreNew() {
        guard !busy, confirmingRestore, let inspected, let package = location(packagePath, label: "备份包"),
              let target = location(restorePath, label: "新文库") else { return }
        confirmation = nil
        work("正在恢复新文库", operation: {
            try MarginLibraryArchive.restoreNew(from: package, to: target, expectedPackageDigest: inspected.packageDigest)
        }) { report in
            self.record(report, as: .restored)
        }
    }

    func replaceCurrent() {
        guard !busy, confirmingReplacement, let inspected, let package = location(packagePath, label: "备份包") else { return }
        confirmation = nil
        let db = store.database
        work("正在替换当前资料库", flush: true, operation: {
            try MarginLibraryArchive.replaceCurrent(from: package, database: db, expectedPackageDigest: inspected.packageDigest)
        }) { replaced in
            self.store.reloadAll()
            self.record(replaced.archive, as: .replaced)
            self.previousDatabasePath = replaced.previousDatabasePath; self.replacedDatabasePath = replaced.databasePath
        }
    }

    func mergeCurrent() {
        guard !busy, confirmation == .merge, let inspected, let package = location(packagePath, label: "备份包") else { return }
        confirmation = nil
        let db = store.database
        work("正在合并到当前资料库", flush: true, operation: {
            try MarginLibraryArchive.merge(from: package, into: db, expectedPackageDigest: inspected.packageDigest)
        }) { merged in
            self.store.reloadAll()
            let copied = Imported(documentIDs: merged.documentIDs, studyIDs: merged.studyIDs,
                                  folders: merged.folderIDs.count, versions: merged.versionIDs.count)
            self.record(merged.archive, as: .merged)
            self.imported = copied
            self.store.selectedDocumentIDs = copied.documents
            self.store.selectedStudySetIDs = copied.studies
        }
    }

    func showImportedItems() {
        guard let imported else { return }
        store.openLibrary(section: imported.studies.isEmpty ? .documents : .studySets)
        store.selectedFolderID = nil; store.selectedTag = nil; store.showingTrash = false
        store.selectedDocumentIDs = imported.documents; store.selectedStudySetIDs = imported.studies
    }

    func openRestoredLibrary() {
        guard receipt == .restored, let path = result?.libraryPath else { return }
        openDatabase(at: path)
    }

    func openPreviousLibrary() {
        guard receipt == .replaced, let path = previousDatabasePath else { return }
        openDatabase(at: path)
    }

    private func openDatabase(at path: String) {
        guard !busy else { return }
        do {
            let plan = try MarginLibraryInstanceLaunch(databaseURL: URL(fileURLWithPath: path))
            let current = try MarginLibraryInstanceLaunch(databaseURL: URL(fileURLWithPath: store.database.databasePath))
            guard plan.databaseURL != current.databaseURL else {
                throw MarginPackageError.corruptPackage("所选位置已是当前打开的文库。")
            }
            progress = "正在打开独立文库"; error = ""; statusMessage = ""
            Task {
                do { try await launchLibrary(plan); statusMessage = "已在独立应用实例中打开文库" }
                catch { self.error = error.localizedDescription }
                finishWork()
            }
        } catch { self.error = error.localizedDescription }
    }

    func saveSchedule() {
        guard !busy else { return }
        let folder: URL?
        if scheduleFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { folder = nil }
        else {
            guard let path = location(scheduleFolder, label: "备份文件夹") else { return }
            folder = path
        }
        let db = store.database, f = frequency, m = scheduleMode, write = configure
        work("正在保存本机计划", operation: { try write(db, folder, f, m) }) { value in
            self.apply(value); self.statusMessage = "本机备份计划已保存"
            Task { await self.readHistory(in: value.folder) }
        }
    }

    func runNow() {
        guard canRunNow else { return }
        let db = store.database
        work("正在备份到计划文件夹", flush: true, operation: { try MarginLocalBackupSchedule.run(database: db, force: true) }) { run in
            self.apply(run.status)
            if let report = run.report {
                self.record(report, as: .scheduled)
            }
            else { self.statusMessage = run.outcome == "busy" ? "另一个备份正在运行" : "本次未创建备份" }
            Task { await self.readHistory(in: run.status.folder) }
        }
    }

    private func apply(_ status: LibraryBackupScheduleStatus) {
        savedSchedule = status
        scheduleFolder = status.folder ?? ""
        frequency = status.frequency
        scheduleMode = status.mode
    }

    private func location(_ raw: String, label: String) -> URL? {
        let path = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { error = "请选择\(label)位置，或输入绝对路径。"; return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    private func work<T: Sendable>(_ activity: String, flush: Bool = false, operation: @escaping @Sendable () throws -> T,
                                   completion: @escaping @MainActor (T) -> Void) {
        guard !busy else { return }
        progress = activity; error = ""; statusMessage = ""
        Task {
            do {
                if flush {
                    if let owner = store.activeRoute.notebookVersionOwner { try store.flushNotebookVersionEditors(for: owner) }
                    try await store.flushPendingReaderProgress()
                    try await store.flushPendingPreferences()
                }
                let value = try await Task.detached(priority: .userInitiated, operation: operation).value
                completion(value)
            } catch {
                self.error = error.localizedDescription
                if section == .schedule {
                    let db = store.database
                    if let status = try? await Task.detached(priority: .utility, operation: { try MarginLocalBackupSchedule.status(for: db) }).value {
                        savedSchedule = status
                    }
                }
            }
            finishWork()
        }
    }

    private func finishWork() {
        progress = ""
        if let url = queuedInspection { queuedInspection = nil; receiveFinderPackage(url) }
    }
}
