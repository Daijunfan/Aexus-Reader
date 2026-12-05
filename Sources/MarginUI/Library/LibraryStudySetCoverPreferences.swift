import SwiftUI
import MarginCore

public enum MN4StudySetCoverColorPreference {
    public static let keyPrefix = "mn4.studySet.coverPaletteIndex."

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

    public static func savedIndex(for studySetID: String, in database: MarginDatabase) -> Int? {
        guard let raw = database.getSetting(forKey: keyPrefix + studySetID)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let index = Int(raw) else { return nil }
        return max(0, min(presets.count - 1, index))
    }

    public static func defaultIndex(for studySetID: String) -> Int {
        let count = presets.count
        return ((MN4LibraryTheme.stableColorSeed(for: studySetID) % count) + count) % count
    }

    /// Persistence accessor for actions and background loading, never for a View body.
    public static func resolvedIndex(for studySetID: String, in database: MarginDatabase) -> Int {
        savedIndex(for: studySetID, in: database) ?? defaultIndex(for: studySetID)
    }

    @MainActor
    public static func save(index: Int, for studySetID: String, in database: MarginDatabase) {
        let clamped = max(0, min(presets.count - 1, index))
        database.setSetting("\(clamped)", forKey: keyPrefix + studySetID)
        MN4StudySetCoverPaletteCache.existing(for: database)?.setCachedIndex(clamped, for: studySetID)
    }

    @MainActor
    public static func remove(for studySetID: String, in database: MarginDatabase) {
        database.setSetting("", forKey: keyPrefix + studySetID)
        MN4StudySetCoverPaletteCache.existing(for: database)?.setCachedIndex(nil, for: studySetID)
    }
}

/// Each database connection gets its own observable cache. Weak registry entries
/// allow closed workspaces and isolated snapshot databases to be released.
@MainActor
public final class MN4StudySetCoverPaletteCache: ObservableObject {
    private final class WeakEntry {
        weak var value: MN4StudySetCoverPaletteCache?

        init(_ value: MN4StudySetCoverPaletteCache) {
            self.value = value
        }
    }

    private static var instances: [ObjectIdentifier: WeakEntry] = [:]

    public static func shared(for database: MarginDatabase) -> MN4StudySetCoverPaletteCache {
        let key = ObjectIdentifier(database)
        if let value = instances[key]?.value { return value }
        instances = instances.filter { $0.value.value != nil }
        let value = MN4StudySetCoverPaletteCache(database: database)
        instances[key] = WeakEntry(value)
        return value
    }

    static func existing(for database: MarginDatabase) -> MN4StudySetCoverPaletteCache? {
        instances[ObjectIdentifier(database)]?.value
    }

    @Published private var indices: [String: Int] = [:]
    private let database: MarginDatabase
    private var generation: UInt64 = 0
    private var requestVersions: [String: UInt64] = [:]

    private init(database: MarginDatabase) {
        self.database = database
    }

    public func index(for studySetID: String) -> Int {
        indices[studySetID] ?? MN4StudySetCoverColorPreference.defaultIndex(for: studySetID)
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
                values[id] = MN4StudySetCoverColorPreference.resolvedIndex(for: id, in: database)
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
        let resolved = value ?? MN4StudySetCoverColorPreference.defaultIndex(for: studySetID)
        if indices[studySetID] != resolved { indices[studySetID] = resolved }
    }
}
