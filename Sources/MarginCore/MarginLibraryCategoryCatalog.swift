import Foundation

/// Library categories have their own lifetime: an empty category is still a category.
/// Item tags keep their existing on-disk representation for archive compatibility.
public struct LibraryCategory: Identifiable, Codable, Hashable, Sendable {
    public var name: String
    public var parentName: String?
    public var id: String { name }

    public init(name: String, parentName: String? = nil) {
        self.name = name
        self.parentName = parentName
    }
}

public struct LibraryCategoryOutlineEntry: Identifiable, Equatable, Sendable {
    public let category: LibraryCategory
    public let depth: Int
    public var id: String { category.id }
}

public enum LibraryCategoryError: LocalizedError {
    case invalidName
    case missing(String)
    case duplicate(String)
    case cycle
    case invalidCatalog
    case persistenceFailed

    public var errorDescription: String? {
        switch self {
        case .invalidName: return "分类名称不能为空，也不能包含换行或控制字符。"
        case .missing(let name): return "分类「\(name)」已不存在。"
        case .duplicate(let name): return "分类「\(name)」已存在，请使用其他名称。"
        case .cycle: return "不能将分类移动到自身或它的子分类中。"
        case .invalidCatalog: return "分类目录无法读取；原始记录已保留。"
        case .persistenceFailed: return "分类未能保存，请重试。"
        }
    }
}

/// Shared GUI/CLI implementation. Every mutation reads the latest catalog and item
/// records inside the same SQLite transaction; a failed item or catalog write rolls
/// back the entire operation. Category removal never deletes documents or study sets.
public enum MarginLibraryCategoryCatalog {
    public static let storageKey = "library.category-catalog.v1"

    private struct Catalog: Codable {
        let version: Int
        var categories: [LibraryCategory]
    }

    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .replacingOccurrences(of: " ", with: "_")
    }

    /// Supplying known tags lets the live library use its already loaded snapshot.
    public static func list(in database: MarginDatabase, discoveredTags: [String]? = nil) throws -> [LibraryCategory] {
        try database.withReadSnapshot {
            var categories = try stored(in: database)
            var names = Set(categories.map(\.name))
            let tags = discoveredTags ?? discoverTags(in: database)
            for raw in tags {
                let name = normalize(raw)
                guard !name.isEmpty, names.insert(name).inserted else { continue }
                categories.append(LibraryCategory(name: name))
            }
            return sorted(categories)
        }
    }

    /// Capture discovered/assigned names before removing the last item assignment.
    @discardableResult
    public static func register(_ names: [String], in database: MarginDatabase) throws -> [LibraryCategory] {
        try database.inTransaction {
            var categories = try list(in: database)
            var existing = Set(categories.map(\.name))
            for raw in names {
                let name = try validatedName(raw)
                if existing.insert(name).inserted { categories.append(LibraryCategory(name: name)) }
            }
            try persist(categories, in: database)
            return sorted(categories)
        }
    }

    static func mergeLibraryCategories(_ incoming: [LibraryCategory], keeping current: [LibraryCategory],
                                       into database: MarginDatabase) throws {
        var names = Set(current.map(\.name))
        let additions = incoming.filter { names.insert($0.name).inserted }
        if !additions.isEmpty { try persist(current + additions, in: database) }
    }

    @discardableResult
    public static func create(name rawName: String, parent rawParent: String? = nil, in database: MarginDatabase) throws -> LibraryCategory {
        try database.inTransaction {
            let name = try validatedName(rawName)
            let parent = try rawParent.map(validatedName)
            var categories = try list(in: database)
            guard !categories.contains(where: { $0.name == name }) else { throw LibraryCategoryError.duplicate(name) }
            if let parent, !categories.contains(where: { $0.name == parent }) { throw LibraryCategoryError.missing(parent) }
            let category = LibraryCategory(name: name, parentName: parent)
            categories.append(category)
            try persist(categories, in: database)
            return category
        }
    }

    @discardableResult
    public static func rename(_ rawName: String, to rawNewName: String, in database: MarginDatabase) throws -> LibraryCategory {
        try database.inTransaction {
            let name = try validatedName(rawName)
            let newName = try validatedName(rawNewName)
            var categories = try list(in: database)
            guard let index = categories.firstIndex(where: { $0.name == name }) else { throw LibraryCategoryError.missing(name) }
            if name == newName { return categories[index] }
            guard !categories.contains(where: { $0.name == newName }) else { throw LibraryCategoryError.duplicate(newName) }
            categories[index].name = newName
            for child in categories.indices where categories[child].parentName == name {
                categories[child].parentName = newName
            }
            try mutateAssignments(in: database) { tags in
                guard tags.contains(where: { normalize($0) == name }) else { return tags }
                return normalizedUnique(tags.map { normalize($0) == name ? newName : $0 })
            }
            try persist(categories, in: database)
            return categories[index]
        }
    }

    @discardableResult
    public static func move(_ rawName: String, toParent rawParent: String?, in database: MarginDatabase) throws -> LibraryCategory {
        try database.inTransaction {
            let name = try validatedName(rawName)
            let parent = try rawParent.map(validatedName)
            var categories = try list(in: database)
            guard let index = categories.firstIndex(where: { $0.name == name }) else { throw LibraryCategoryError.missing(name) }
            if let parent {
                guard categories.contains(where: { $0.name == parent }) else { throw LibraryCategoryError.missing(parent) }
                guard !descendantNames(of: name, in: categories).contains(parent) else { throw LibraryCategoryError.cycle }
            }
            categories[index].parentName = parent
            try persist(categories, in: database)
            return categories[index]
        }
    }

    /// By default children are promoted to the deleted category's parent. Recursive
    /// deletion removes the selected branch's category assignments, never its items.
    @discardableResult
    public static func delete(_ rawName: String, includingChildren: Bool = false, in database: MarginDatabase) throws -> Set<String> {
        try database.inTransaction {
            let name = try validatedName(rawName)
            var categories = try list(in: database)
            guard let category = categories.first(where: { $0.name == name }) else { throw LibraryCategoryError.missing(name) }
            let removed = includingChildren ? descendantNames(of: name, in: categories) : Set([name])
            categories.removeAll { removed.contains($0.name) }
            for index in categories.indices where categories[index].parentName == name {
                categories[index].parentName = category.parentName
            }
            try mutateAssignments(in: database) { tags in
                guard tags.contains(where: { removed.contains(normalize($0)) }) else { return tags }
                return normalizedUnique(tags.filter { !removed.contains(normalize($0)) })
            }
            try persist(categories, in: database)
            return removed
        }
    }

    public static func descendantNames(of rawName: String, in categories: [LibraryCategory]) -> Set<String> {
        let name = normalize(rawName)
        guard !name.isEmpty else { return [] }
        var result: Set<String> = [name]
        var pending = [name]
        let children = Dictionary(grouping: categories.compactMap { category -> LibraryCategory? in
            category.parentName == nil ? nil : category
        }, by: { $0.parentName! })
        while let next = pending.popLast() {
            for child in children[next, default: []] where result.insert(child.name).inserted {
                pending.append(child.name)
            }
        }
        return result
    }

    public static func outline(_ categories: [LibraryCategory]) -> [LibraryCategoryOutlineEntry] {
        let ordered = sorted(categories)
        let names = Set(ordered.map(\.name))
        let children = Dictionary(grouping: ordered, by: { $0.parentName ?? "" })
        let roots = ordered.filter { $0.parentName == nil || !names.contains($0.parentName!) }
        var visited: Set<String> = []
        var result: [LibraryCategoryOutlineEntry] = []
        var pending = roots.reversed().map { ($0, 0) }
        while let (category, depth) = pending.popLast() {
            guard visited.insert(category.name).inserted else { continue }
            result.append(LibraryCategoryOutlineEntry(category: category, depth: depth))
            for child in children[category.name, default: []].reversed() { pending.append((child, depth + 1)) }
        }
        return result
    }

    private static func stored(in database: MarginDatabase) throws -> [LibraryCategory] {
        guard let raw = database.getSetting(forKey: storageKey) else { return [] }
        guard let data = raw.data(using: .utf8), let catalog = try? JSONDecoder().decode(Catalog.self, from: data),
              catalog.version == 1 else { throw LibraryCategoryError.invalidCatalog }
        try validate(catalog.categories)
        return catalog.categories
    }

    private static func discoverTags(in database: MarginDatabase) -> [String] {
        let sets = database.listStudySets(includeTrashed: true)
        return database.listDocuments(includeTrashed: true).flatMap(\.tags)
            + sets.flatMap(\.tags)
            + sets.flatMap { database.listFlashcards(studySetID: $0.id).flatMap(\.tags) }
    }

    private static func validatedName(_ raw: String) throws -> String {
        let name = normalize(raw)
        guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else { throw LibraryCategoryError.invalidName }
        return name
    }

    private static func normalizedUnique(_ values: [String]) -> [String] {
        Array(Set(values.map(normalize).filter { !$0.isEmpty })).sorted()
    }

    private static func sorted(_ categories: [LibraryCategory]) -> [LibraryCategory] {
        categories.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func validate(_ categories: [LibraryCategory]) throws {
        var byName: [String: LibraryCategory] = [:]
        for category in categories {
            guard (try? validatedName(category.name)) == category.name,
                  byName.updateValue(category, forKey: category.name) == nil else { throw LibraryCategoryError.invalidCatalog }
        }
        for category in categories {
            var visited: Set<String> = [category.name]
            var parent = category.parentName
            while let next = parent {
                guard visited.insert(next).inserted, let record = byName[next] else { throw LibraryCategoryError.invalidCatalog }
                parent = record.parentName
            }
        }
    }

    private static func persist(_ categories: [LibraryCategory], in database: MarginDatabase) throws {
        try validate(categories)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Catalog(version: 1, categories: sorted(categories)))
        guard let value = String(data: data, encoding: .utf8) else { throw LibraryCategoryError.persistenceFailed }
        if database.getSetting(forKey: storageKey) != value {
            database.setSetting(value, forKey: storageKey)
            guard database.getSetting(forKey: storageKey) == value else { throw LibraryCategoryError.persistenceFailed }
        }
    }

    private static func mutateAssignments(in database: MarginDatabase, transform: ([String]) -> [String]) throws {
        for var document in database.listDocuments(includeTrashed: true) {
            let tags = transform(document.tags)
            if tags != document.tags { document.tags = tags; try database.upsertDocument(document) }
        }
        let sets = database.listStudySets(includeTrashed: true)
        for var studySet in sets {
            let tags = transform(studySet.tags)
            if tags != studySet.tags { studySet.tags = tags; try database.upsertStudySet(studySet) }
            for var card in database.listFlashcards(studySetID: studySet.id) {
                let cardTags = transform(card.tags)
                if cardTags != card.tags { card.tags = cardTags; try database.upsertFlashcard(card) }
            }
        }
        // Review refresh derives tags from these sources. Update them in the same
        // transaction, including the empty owner used by standalone documents,
        // so refreshing a question cannot revive a renamed or deleted category.
        let sourceOwners = Set(sets.map(\.id)).union([""])
        for ownerID in sourceOwners.sorted() {
            for var node in database.listNodes(studySetID: ownerID) {
                let tags = transform(node.tags)
                if tags != node.tags { node.tags = tags; try database.upsertNode(node) }
            }
            for var excerpt in database.listExcerpts(studySetID: ownerID) {
                let tags = transform(excerpt.tags)
                if tags != excerpt.tags { excerpt.tags = tags; try database.upsertExcerpt(excerpt) }
            }
        }
    }
}
