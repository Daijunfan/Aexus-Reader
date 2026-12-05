import Foundation
import MarginCore

/// A small background cache for reader progress/jump headings. Only native source
/// outlines are cached; mutable custom/virtual TOC entries are merged on each request.
actor ReaderCoreTOCSourceCache {
    static let shared = ReaderCoreTOCSourceCache()

    private struct Entry {
        let revision: ReaderDocumentSourceRevision
        let items: [TOCItem]
        let count: Int
        var access: UInt64
    }
    private var entries: [String: Entry] = [:]
    private var sequence: UInt64 = 0
    private var retainedItems = 0

    func source(for document: MarginDocument) -> [TOCItem] {
        guard document.format == .pdf, !Task.isCancelled else { return [] }
        let key = document.id + "\u{0}" + document.filePath
        let revision = ReaderDocumentSourceRevision.read(filePath: document.filePath)
        guard revision != .missing else { return [] }
        if var cached = entries[key], cached.revision == revision {
            sequence &+= 1
            cached.access = sequence
            entries[key] = cached
            return cached.items
        }
        let loaded = DocumentTOCEngine.loadSourceTOC(for: document, includeHeuristicFallback: false)
        guard !Task.isCancelled,
              ReaderDocumentSourceRevision.read(filePath: document.filePath) == revision else { return [] }
        var remaining = 12_000
        func bounded(_ items: [TOCItem], depth: Int) -> [TOCItem] {
            guard depth < 32 else { return [] }
            var result: [TOCItem] = []
            for item in items {
                guard remaining > 0 else { break }
                remaining -= 1
                var value = item
                value.children = bounded(item.children, depth: depth + 1)
                result.append(value)
            }
            return result
        }
        let items = bounded(loaded, depth: 0)
        let count = 12_000 - remaining
        if let old = entries.removeValue(forKey: key) { retainedItems -= old.count }
        sequence &+= 1
        entries[key] = Entry(revision: revision, items: items, count: count, access: sequence)
        retainedItems += count
        while entries.count > 12 || retainedItems > 12_000 {
            guard let oldest = entries.min(by: { $0.value.access < $1.value.access })?.key,
                  let removed = entries.removeValue(forKey: oldest) else { break }
            retainedItems -= removed.count
        }
        return items
    }
}
