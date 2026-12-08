import SwiftUI
import AexusCore

public enum ReaderStudySetCoverColorPreference {
    public static let keyPrefix = "reader.studySet.coverPaletteIndex."

    public struct Swatch: Identifiable, Sendable {
        public let id: Int
        public let title: String

        public init(id: Int, title: String) {
            self.id = id
            self.title = title
        }
    }

    public static let presets: [Swatch] = [
        .init(id: 0, title: "经典天蓝"),
        .init(id: 1, title: "柔雾粉"),
        .init(id: 2, title: "鼠尾草绿"),
        .init(id: 3, title: "淡雅紫"),
        .init(id: 4, title: "暖杏金")
    ]

    public static func savedIndex(for studySetID: String, in database: AexusDatabase) -> Int? {
        guard let raw = database.getSetting(forKey: keyPrefix + studySetID)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let index = Int(raw) else { return nil }
        return max(0, min(presets.count - 1, index))
    }

    public static func defaultIndex(for studySetID: String) -> Int {
        let count = presets.count
        return ((ReaderLibraryTheme.stableColorSeed(for: studySetID) % count) + count) % count
    }

    /// Persistence accessor for actions and background loading, never for a View body.
    public static func resolvedIndex(for studySetID: String, in database: AexusDatabase) -> Int {
        savedIndex(for: studySetID, in: database) ?? defaultIndex(for: studySetID)
    }

    @MainActor
    public static func save(index: Int, for studySetID: String, in database: AexusDatabase) {
        let clamped = max(0, min(presets.count - 1, index))
        database.setSetting("\(clamped)", forKey: keyPrefix + studySetID)
        ReaderStudySetCoverPaletteCache.existing(for: database)?.setCachedIndex(clamped, for: studySetID)
    }

    @MainActor
    public static func remove(for studySetID: String, in database: AexusDatabase) {
        database.setSetting("", forKey: keyPrefix + studySetID)
        ReaderStudySetCoverPaletteCache.existing(for: database)?.setCachedIndex(nil, for: studySetID)
    }
}

/// Each database connection gets its own observable cache. Weak registry entries
/// allow closed workspaces and isolated snapshot databases to be released.
@MainActor
public final class ReaderStudySetCoverPaletteCache: ObservableObject {
    private final class WeakEntry {
        weak var value: ReaderStudySetCoverPaletteCache?

        init(_ value: ReaderStudySetCoverPaletteCache) {
            self.value = value
        }
    }

    private static var instances: [ObjectIdentifier: WeakEntry] = [:]

    public static func shared(for database: AexusDatabase) -> ReaderStudySetCoverPaletteCache {
        let key = ObjectIdentifier(database)
        if let value = instances[key]?.value { return value }
        instances = instances.filter { $0.value.value != nil }
        let value = ReaderStudySetCoverPaletteCache(database: database)
        instances[key] = WeakEntry(value)
        return value
    }

    static func existing(for database: AexusDatabase) -> ReaderStudySetCoverPaletteCache? {
        instances[ObjectIdentifier(database)]?.value
    }

    @Published private var indices: [String: Int] = [:]
    private let database: AexusDatabase
    private var generation: UInt64 = 0
    private var requestVersions: [String: UInt64] = [:]

    private init(database: AexusDatabase) {
        self.database = database
    }

    public func index(for studySetID: String) -> Int {
        indices[studySetID] ?? ReaderStudySetCoverColorPreference.defaultIndex(for: studySetID)
    }

    /// The caller ties this to contentMutationRevision, rather than render frequency.
    public func refresh(studySetIDs: [String]) async {
        let ids = Array(Set(studySetIDs)).sorted()
        guard !ids.isEmpty, !Task.isCancelled else { return }
        generation &+= 1
        let version = generation
        for id in ids { requestVersions[id] = version }
        let loadTask = Task.detached(priority: .utility) { [database] in
            var values: [String: Int] = [:]
            values.reserveCapacity(ids.count)
            for id in ids {
                guard !Task.isCancelled else { return values }
                values[id] = ReaderStudySetCoverColorPreference.resolvedIndex(for: id, in: database)
            }
            return values
        }
        let loaded = await withTaskCancellationHandler {
            await loadTask.value
        } onCancel: {
            loadTask.cancel()
        }
        guard !Task.isCancelled else { return }
        var updated = indices
        for (id, value) in loaded where requestVersions[id] == version {
            updated[id] = value
        }
        if updated != indices { indices = updated }
    }

    // Also used by the snapshot factory before hosting production views. This
    // never reads SQLite and prevents an older async load from undoing a local edit.
    func setCachedIndex(_ value: Int?, for studySetID: String) {
        generation &+= 1
        requestVersions[studySetID] = generation
        let resolved = value ?? ReaderStudySetCoverColorPreference.defaultIndex(for: studySetID)
        if indices[studySetID] != resolved { indices[studySetID] = resolved }
    }
}
