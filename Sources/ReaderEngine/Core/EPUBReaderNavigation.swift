import Foundation
import Combine

/// A native TextKit viewport, independent of the spine index used by stored excerpts.
public struct EPUBViewportMetrics: Equatable, Sendable {
    public let characterOffset: Int
    public let characterCount: Int
    public let pageIndex: Int
    public let pageCount: Int
    public let fraction: Double
    public let scrollOffsetY: Double
    public let scrollableHeight: Double
    public let viewportHeight: Double
    public let visibleTextPreview: String?

    public init(characterOffset: Int, characterCount: Int, pageIndex: Int, pageCount: Int, fraction: Double,
                scrollOffsetY: Double = 0, scrollableHeight: Double = 0, viewportHeight: Double = 0,
                visibleTextPreview: String? = nil) {
        self.scrollOffsetY = scrollOffsetY.isFinite ? max(0, scrollOffsetY) : 0
        self.scrollableHeight = scrollableHeight.isFinite ? max(0, scrollableHeight) : 0
        self.viewportHeight = viewportHeight.isFinite ? max(0, viewportHeight) : 0
        self.visibleTextPreview = visibleTextPreview
        self.characterCount = max(0, characterCount)
        self.characterOffset = min(max(0, characterOffset), self.characterCount)
        self.pageCount = max(1, pageCount)
        self.pageIndex = min(max(0, pageIndex), self.pageCount - 1)
        self.fraction = fraction.isFinite ? min(1, max(0, fraction)) : 0
    }
}

/// The chapter remains a stable source address; viewport pages reflow with the font and window.
public struct EPUBReadingLocation: Equatable, Sendable {
    public let documentID: String
    public let sectionIndex: Int
    public let sectionCount: Int
    public let sectionTitle: String
    public let viewportPageIndex: Int
    public let viewportPageCount: Int
    public let sectionProgress: Double
    public let bookProgress: Double
    public let characterOffset: Int
    public let characterCount: Int

    public init(documentID: String, sectionIndex: Int, sectionCount: Int, sectionTitle: String,
                metrics: EPUBViewportMetrics, precedingWeight: Int = 0, sectionWeight: Int = 1, totalWeight: Int = 0) {
        self.documentID = documentID
        self.sectionCount = max(1, sectionCount)
        self.sectionIndex = min(max(0, sectionIndex), self.sectionCount - 1)
        self.sectionTitle = sectionTitle
        self.viewportPageIndex = metrics.pageIndex
        self.viewportPageCount = metrics.pageCount
        self.sectionProgress = metrics.fraction
        self.characterOffset = metrics.characterOffset
        self.characterCount = metrics.characterCount
        let weighted = totalWeight > 0
            ? (Double(max(0, precedingWeight)) + metrics.fraction * Double(max(1, sectionWeight))) / Double(totalWeight)
            : (Double(self.sectionIndex) + metrics.fraction) / Double(self.sectionCount)
        self.bookProgress = min(1, max(0, weighted))
    }
}

public struct EPUBSectionProgress: Equatable, Sendable {
    public let sectionIndex: Int
    public let title: String
    let precedingWeight: Int
    public let weight: Int
    let totalWeight: Int
    public var startFraction: Double { Double(precedingWeight) / Double(totalWeight) }
    public var endFraction: Double { Double(precedingWeight + weight) / Double(totalWeight) }
}

public struct EPUBNavigationRequest: Identifiable, Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case seek(sectionIndex: Int, fraction: Double)
        case step(Int)
    }
    public let id: UUID
    public let documentID: String
    public let action: Action
}

/// Connects the native scroll view, reader rail and commands without changing stored chapter IDs.
/// Publications are coalesced to native viewport changes, never a per-frame database update.
@MainActor
public final class EPUBReaderNavigationCenter: ObservableObject {
    public static let shared = EPUBReaderNavigationCenter()
    @Published public private(set) var locations: [String: EPUBReadingLocation] = [:]
    @Published public private(set) var request: EPUBNavigationRequest?
    @Published public private(set) var sections: [String: [EPUBSectionProgress]] = [:]
    @Published public private(set) var historyRevision: UInt64 = 0
    private var backLocations: [String: [EPUBReadingLocation]] = [:]
    private var forwardLocations: [String: [EPUBReadingLocation]] = [:]
    private var sourceRevisions: [String: String] = [:]

    public init() {}

    public func location(for documentID: String) -> EPUBReadingLocation? { locations[documentID] }

    public func register(documentID: String, sections bookSections: [EPUBSection], sourceRevision: String? = nil) {
        if let sourceRevision {
            if let previous = sourceRevisions[documentID], previous != sourceRevision {
                locations.removeValue(forKey: documentID)
                backLocations.removeValue(forKey: documentID)
                forwardLocations.removeValue(forKey: documentID)
                historyRevision &+= 1
            }
            sourceRevisions[documentID] = sourceRevision
        }
        let weights = bookSections.map { section in
            max(1, section.plainText.utf16.count + section.blocks.reduce(0) { value, block in
                if case .image = block.kind { return value + 700 }
                return value
            })
        }
        let total = max(1, weights.reduce(0, +))
        var preceding = 0
        let metadata = bookSections.enumerated().map { index, section in
            let start = preceding
            preceding += weights[index]
            return EPUBSectionProgress(sectionIndex: index, title: section.title,
                precedingWeight: start, weight: weights[index], totalWeight: total)
        }
        if sections[documentID] != metadata { sections[documentID] = metadata }
    }

    public func destination(documentID: String, bookProgress: Double) -> (sectionIndex: Int, fraction: Double)? {
        guard let entries = sections[documentID], !entries.isEmpty else { return nil }
        let progress = bookProgress.isFinite ? min(1, max(0, bookProgress)) : 0
        var lower = 0
        var upper = entries.count - 1
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if progress < entries[middle].endFraction {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        let section = entries[lower]
        let extent = max(Double.leastNonzeroMagnitude, section.endFraction - section.startFraction)
        return (section.sectionIndex, min(1, max(0, (progress - section.startFraction) / extent)))
    }

    public func seek(documentID: String, bookProgress: Double) {
        guard let target = destination(documentID: documentID, bookProgress: bookProgress) else { return }
        seek(documentID: documentID, sectionIndex: target.sectionIndex, fraction: target.fraction)
    }

    public func sectionProgressRange(documentID: String, sectionIndex: Int) -> ClosedRange<Double>? {
        guard let entries = sections[documentID], entries.indices.contains(sectionIndex) else { return nil }
        let entry = entries[sectionIndex]
        return entry.startFraction...entry.endFraction
    }

    public func publish(_ location: EPUBReadingLocation) {
        guard locations[location.documentID] != location else { return }
        locations[location.documentID] = location
        if locations.count > 24, let oldestUnused = locations.keys.first(where: { $0 != location.documentID }) {
            locations.removeValue(forKey: oldestUnused)
            sections.removeValue(forKey: oldestUnused)
            sourceRevisions.removeValue(forKey: oldestUnused)
            backLocations.removeValue(forKey: oldestUnused)
            forwardLocations.removeValue(forKey: oldestUnused)
        }
    }

    public func seek(documentID: String, sectionIndex: Int, fraction: Double) {
        let fraction = fraction.isFinite ? min(1, max(0, fraction)) : 0
        if let current = locations[documentID],
           current.sectionIndex != sectionIndex || abs(current.sectionProgress - fraction) > 0.002 {
            appendBack(current)
            forwardLocations[documentID] = []
        }
        request = EPUBNavigationRequest(id: UUID(), documentID: documentID,
                                        action: .seek(sectionIndex: max(0, sectionIndex), fraction: fraction))
    }

    public func acknowledge(requestID: UUID) {
        if request?.id == requestID { request = nil }
    }

    public func step(documentID: String, direction: Int) {
        guard direction != 0 else { return }
        request = EPUBNavigationRequest(id: UUID(), documentID: documentID, action: .step(direction < 0 ? -1 : 1))
    }

    public func canGoBack(documentID: String) -> Bool { !(backLocations[documentID] ?? []).isEmpty }
    public func canGoForward(documentID: String) -> Bool { !(forwardLocations[documentID] ?? []).isEmpty }

    public func goBack(documentID: String) {
        guard let destination = backLocations[documentID]?.popLast() else { return }
        if let current = locations[documentID] { forwardLocations[documentID, default: []].append(current) }
        historyRevision &+= 1
        request = EPUBNavigationRequest(id: UUID(), documentID: documentID,
                                        action: .seek(sectionIndex: destination.sectionIndex, fraction: destination.sectionProgress))
    }

    public func goForward(documentID: String) {
        guard let destination = forwardLocations[documentID]?.popLast() else { return }
        if let current = locations[documentID] { appendBack(current) }
        historyRevision &+= 1
        request = EPUBNavigationRequest(id: UUID(), documentID: documentID,
                                        action: .seek(sectionIndex: destination.sectionIndex, fraction: destination.sectionProgress))
    }

    public func clear(documentID: String) {
        locations.removeValue(forKey: documentID)
        sections.removeValue(forKey: documentID)
        sourceRevisions.removeValue(forKey: documentID)
        backLocations.removeValue(forKey: documentID)
        forwardLocations.removeValue(forKey: documentID)
        if request?.documentID == documentID { request = nil }
        historyRevision &+= 1
    }

    private func appendBack(_ location: EPUBReadingLocation) {
        var history = backLocations[location.documentID] ?? []
        if let last = history.last,
           last.sectionIndex == location.sectionIndex && abs(last.sectionProgress - location.sectionProgress) < 0.002 { return }
        history.append(location)
        if history.count > 100 { history.removeFirst(history.count - 100) }
        backLocations[location.documentID] = history
        historyRevision &+= 1
    }
}

/// UTF-16 source anchors survive font, theme and window changes. A source revision prevents
/// a replaced book at the same path from reopening at an unrelated passage.
struct EPUBSavedReadingPosition: Codable, Equatable, Sendable {
    let sourceByteCount: Int
    let sourceModifiedAt: Date?
    var sourceInode: UInt64? = nil
    var sourceDevice: UInt64? = nil
    let sectionIndex: Int
    let characterOffset: Int
    let fraction: Double

    static func storageKey(documentID: String) -> String { "reader.epub.position.\(documentID)" }

    func matches(_ version: NativeReaderSourceVersion?) -> Bool {
        guard let version else { return false }
        return sourceByteCount == version.byteCount && sourceModifiedAt == version.modifiedAt
            && sourceInode == version.inode && sourceDevice == version.device
    }
}
