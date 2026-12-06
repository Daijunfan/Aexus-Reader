import Foundation
import MarginCore

/// Shared, finite geometry for native scrubbing, keyboard navigation and jump entry.
enum ReaderPageNavigationModel {
    static func clampedFraction(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    static func pageIndex(fraction: Double, pageCount: Int) -> Int {
        guard pageCount > 1 else { return 0 }
        let last = pageCount - 1
        let value = clampedFraction(fraction)
        if value <= 0 { return 0 }
        if value >= 1 { return last }
        let rounded = (value * Double(last)).rounded()
        // Int.max cannot be represented exactly as Double. Clamp before conversion.
        if rounded >= Double(last) { return last }
        return max(0, Int(rounded))
    }

    static func fraction(pageIndex: Int, pageCount: Int) -> Double {
        guard pageCount > 1 else { return 0 }
        return clampedFraction(Double(max(0, pageIndex)) / Double(pageCount - 1))
    }

    /// Formats a 1-based page badge string, showing a spread range (e.g. `1-2 / 3`)
    /// in two-page mode and a single page (`3 / 3` or `1 / 1`) when a page stands alone.
    static func pageRangeText(
        pageIndex: Int,
        pageCount: Int,
        isTwoPage: Bool,
        displaysAsBook: Bool = false
    ) -> String {
        let total = max(1, pageCount)
        let clamped = min(total - 1, max(0, pageIndex))
        guard isTwoPage, total > 1 else {
            return "\(clamped + 1) / \(total)"
        }
        let spreadStart: Int
        let spreadEnd: Int
        if displaysAsBook {
            if clamped == 0 {
                spreadStart = 0
                spreadEnd = 0
            } else {
                spreadStart = ((clamped - 1) / 2) * 2 + 1
                spreadEnd = min(total - 1, spreadStart + 1)
            }
        } else {
            spreadStart = (clamped / 2) * 2
            spreadEnd = min(total - 1, spreadStart + 1)
        }
        if spreadEnd > spreadStart {
            return "\(spreadStart + 1)-\(spreadEnd + 1) / \(total)"
        }
        return "\(spreadStart + 1) / \(total)"
    }

    static func flattenedTOC(_ items: [TOCItem]) -> [TOCItem] {
        var result: [TOCItem] = []
        var pending = Array(items.reversed())
        var visited = Set<String>()
        while let item = pending.popLast(), result.count < 10_000 {
            guard visited.insert(item.id).inserted else { continue }
            result.append(item)
            pending.append(contentsOf: item.children.reversed())
        }
        return result
    }

    static func chapterTitle(pageIndex: Int, toc: [TOCItem]) -> String? {
        flattenedTOC(toc)
            .filter { $0.pageIndex <= pageIndex && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .max { lhs, rhs in
                lhs.pageIndex == rhs.pageIndex ? lhs.level < rhs.level : lhs.pageIndex < rhs.pageIndex
            }?.title
    }

    enum Input: Equatable {
        case page(Int)
        case progress(Double)
    }

    /// Percentages are useful for reflowing books; ordinary integers keep existing
    /// one-based page/chapter semantics and clamp consistently with CLI navigation.
    static func input(_ text: String, pageCount: Int) -> Input? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "％", with: "%")
        if value.hasSuffix("%") {
            let number = value.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            guard let percent = Double(number), percent.isFinite, (0...100).contains(percent) else { return nil }
            return .progress(percent / 100)
        }
        guard let oneBased = Int(value) else { return nil }
        return .page(min(max(1, pageCount), max(1, oneBased)) - 1)
    }
}
