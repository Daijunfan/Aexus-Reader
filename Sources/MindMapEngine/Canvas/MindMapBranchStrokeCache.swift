import Foundation
import CoreGraphics

/// Retains immutable world-space stroke outlines; camera motion only fills them.
/// The geometry and width match the vector renderer, independent of zoom/theme.
@MainActor
final class MindMapBranchStrokeCache {
    private final class Entry {
        let key: String
        let connector: MindMapRoutedConnector
        let path: CGPath
        let cost: Int
        weak var previous: Entry?
        var next: Entry?
        init(key: String, connector: MindMapRoutedConnector, path: CGPath, cost: Int) {
            self.key = key; self.connector = connector; self.path = path; self.cost = cost
        }
    }
    private var entries: [String: Entry] = [:]
    private var newest: Entry?
    private var oldest: Entry?
    private(set) var byteCost = 0
    private(set) var generationCount: UInt64 = 0
    var count: Int { entries.count }
    let maxByteCost: Int
    let maxCount: Int

    init(maxByteCost: Int = 8 * 1_048_576, maxCount: Int = 2_048) {
        self.maxByteCost = max(0, maxByteCost)
        self.maxCount = max(0, maxCount)
    }

    func removeAll() {
        entries.removeAll(keepingCapacity: true)
        newest = nil; oldest = nil; byteCost = 0
    }

    func path(for connector: MindMapRoutedConnector, highlighted: Bool) -> CGPath {
        let key = connector.id + (highlighted ? ":highlighted" : ":normal")
        if let hit = entries[key], hit.connector == connector {
            touch(hit)
            return hit.path
        }
        if let stale = entries[key] { remove(stale) }
        let centerline = CGMutablePath()
        centerline.move(to: connector.start)
        centerline.addCurve(to: connector.end, control1: connector.control1, control2: connector.control2)
        let width = max(1.8, connector.lineWidth) + (highlighted ? 0.65 : 0)
        let outline = centerline.copy(strokingWithWidth: width, lineCap: .round,
                                      lineJoin: .round, miterLimit: 10)
        generationCount &+= 1
        // Conservative retained path accounting: three points plus element/header.
        var elements = 0
        outline.applyWithBlock { _ in elements += 1 }
        let cost = 512 + elements * 64 + key.utf8.count * 2
        guard maxCount > 0, cost <= maxByteCost else { return outline }
        while entries.count >= maxCount || byteCost > maxByteCost - cost {
            guard let victim = oldest else { break }
            remove(victim)
        }
        let entry = Entry(key: key, connector: connector, path: outline, cost: cost)
        entries[key] = entry; byteCost += cost
        append(entry)
        return outline
    }

    private func append(_ entry: Entry) {
        entry.previous = newest
        newest?.next = entry
        newest = entry
        if oldest == nil { oldest = entry }
    }

    private func detach(_ entry: Entry) {
        let previous = entry.previous
        let next = entry.next
        previous?.next = next
        next?.previous = previous
        if oldest === entry { oldest = next }
        if newest === entry { newest = previous }
        entry.previous = nil; entry.next = nil
    }

    private func touch(_ entry: Entry) {
        if newest === entry { return }
        detach(entry); append(entry)
    }

    private func remove(_ entry: Entry) {
        detach(entry)
        entries.removeValue(forKey: entry.key)
        byteCost -= entry.cost
    }
}
