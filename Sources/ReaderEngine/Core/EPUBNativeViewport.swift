import AppKit
import Foundation
import MarginCore

struct EPUBTypographySettings: Equatable {
    let family: String
    let fontSize: CGFloat
    let lineHeight: CGFloat
    let paragraphSpacing: CGFloat
    let margin: CGFloat
    let justified: Bool

    @MainActor init(store: MarginWorkspaceStore) {
        family = store.readerEPUBFontFamily
        fontSize = CGFloat(Self.clamp(store.readerEPUBFontSize, to: 10...40, fallback: 16))
        lineHeight = CGFloat(Self.clamp(store.readerEPUBLineSpacing, to: 1...2.4, fallback: 1.5))
        paragraphSpacing = CGFloat(Self.clamp(store.readerEPUBParagraphSpacing, to: 0...2, fallback: 0.6))
        margin = CGFloat(Self.clamp(store.readerEPUBMargin, to: 16...100, fallback: 52))
        justified = store.readerEPUBJustified
    }

    var cacheKey: String { "\(family)|\(fontSize)|\(lineHeight)|\(paragraphSpacing)|\(margin)|\(justified)" }

    func font(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        switch family {
        case "serif":
            if let descriptor = base.fontDescriptor.withDesign(.serif), let font = NSFont(descriptor: descriptor, size: size) { return font }
            return NSFont(name: "Georgia", size: size) ?? base
        case "sans":
            return NSFont(name: weight == .regular ? "Helvetica Neue" : "Helvetica Neue Bold", size: size) ?? base
        case "rounded":
            if let descriptor = base.fontDescriptor.withDesign(.rounded), let font = NSFont(descriptor: descriptor, size: size) { return font }
            return base
        case "monospaced": return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        default: return base
        }
    }

    static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}

/// Geometry is derived from the real text view, not chapter length estimates.
struct EPUBViewportPagination: Equatable {
    let maximumOffset: CGFloat
    let stride: CGFloat
    let pageCount: Int

    init(contentHeight: CGFloat, viewportHeight: CGFloat) {
        let height = viewportHeight.isFinite ? max(1, viewportHeight) : 1
        let content = contentHeight.isFinite ? max(height, contentHeight) : height
        maximumOffset = max(0, content - height)
        stride = max(1, height - min(32, height * 0.08))
        pageCount = max(1, Int(ceil(maximumOffset / stride)) + 1)
    }

    func pageIndex(at offset: CGFloat) -> Int {
        guard offset.isFinite, maximumOffset > 0 else { return 0 }
        if offset >= maximumOffset - 0.5 { return pageCount - 1 }
        return min(pageCount - 1, max(0, Int(floor(max(0, offset) / stride + 0.001))))
    }

    func offset(for pageIndex: Int) -> CGFloat {
        min(maximumOffset, CGFloat(min(max(0, pageIndex), pageCount - 1)) * stride)
    }

    func fraction(at offset: CGFloat) -> Double {
        guard offset.isFinite, maximumOffset > 0 else { return 0 }
        return Double(min(1, max(0, offset / maximumOffset)))
    }
}

@MainActor
final class EPUBNativeViewportObserver {
    struct Anchor {
        let characterOffset: Int
        let lineOffset: CGFloat
        let fraction: Double
    }

    weak var scrollView: NSScrollView?
    var onMetrics: ((EPUBViewportMetrics) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var scheduled = false
    private var suspended = false
    private var lastMetrics: EPUBViewportMetrics?
    private var pendingAnchor: Anchor?
    private var pendingFraction: Double?

    func attach(to scrollView: NSScrollView) {
        detach()
        self.scrollView = scrollView
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        scrollView.documentView?.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        let notifications: [(Notification.Name, NSView?)] = [
            (NSView.boundsDidChangeNotification, scrollView.contentView),
            (NSView.frameDidChangeNotification, scrollView.contentView),
            (NSView.frameDidChangeNotification, scrollView.documentView)
        ]
        for (name, object) in notifications {
            guard let object else { continue }
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.schedule() }
            })
        }
    }

    func detach() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        scrollView = nil
        onMetrics = nil
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func beginUpdate(reset: Bool) {
        suspended = true
        if reset {
            lastMetrics = nil
            pendingAnchor = nil
            pendingFraction = nil
        }
    }

    func endUpdate() {
        suspended = false
        schedule()
    }

    func schedule() {
        guard !scheduled, !suspended else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard !self.suspended, let scrollView = self.scrollView,
                  scrollView.contentView.bounds.width > 1, scrollView.contentView.bounds.height > 1 else { return }
            if let fraction = self.pendingFraction {
                self.pendingFraction = nil
                self.seek(fraction: fraction)
            } else if let anchor = self.pendingAnchor {
                self.pendingAnchor = nil
                self.restore(characterOffset: anchor.characterOffset, fraction: anchor.fraction, lineOffset: anchor.lineOffset)
            }
            guard let metrics = self.measure(), metrics != self.lastMetrics else { return }
            self.lastMetrics = metrics
            self.onMetrics?(metrics)
        }
    }

    func restoreWhenReady(characterOffset: Int, fraction: Double, lineOffset: CGFloat = 0) {
        pendingFraction = nil
        pendingAnchor = Anchor(characterOffset: characterOffset, lineOffset: lineOffset, fraction: fraction)
        schedule()
    }

    func seekWhenReady(fraction: Double) {
        pendingAnchor = nil
        pendingFraction = fraction
        schedule()
    }

    func cancelPendingRestoration() {
        pendingAnchor = nil
        pendingFraction = nil
    }

    // TextKit tracks a trailing hard break separately from its character range.
    // Both must be laid before the existing native frame gives a final page count.
    private func ensurePaginationLayout(_ manager: NSLayoutManager, in container: NSTextContainer) {
        var firstUnlaid = 0
        manager.getFirstUnlaidCharacterIndex(&firstUnlaid, glyphIndex: nil)
        if let length = manager.textStorage?.length, firstUnlaid == length,
           !manager.hasNonContiguousLayout, manager.extraLineFragmentTextContainer === container { return }
        manager.ensureLayout(for: container)
    }

    func captureAnchor(measuringPagination: Bool = false) -> Anchor? {
        guard let scrollView, let textView = scrollView.documentView as? NSTextView,
              let manager = textView.layoutManager, let container = textView.textContainer else { return nil }
        // A top anchor is invariant under reflow. Published page counts still need
        // the complete extent, even at y=0.
        if !measuringPagination, scrollView.contentView.bounds.minY <= 0.5 {
            return Anchor(characterOffset: 0, lineOffset: 0, fraction: 0)
        }
        ensurePaginationLayout(manager, in: container)
        let viewport = scrollView.contentView.bounds
        let pagination = EPUBViewportPagination(contentHeight: textView.frame.height, viewportHeight: viewport.height)
        let length = textView.textStorage?.length ?? textView.string.utf16.count
        guard length > 0, viewport.minY > 0.5 else {
            return Anchor(characterOffset: 0, lineOffset: 0, fraction: 0)
        }
        let point = NSPoint(x: 0, y: max(0, viewport.minY - textView.textContainerOrigin.y))
        let character = min(length - 1, manager.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil))
        let glyph = manager.glyphIndexForCharacter(at: character)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return Anchor(characterOffset: character,
                      lineOffset: viewport.minY - line.minY - textView.textContainerOrigin.y,
                      fraction: pagination.fraction(at: viewport.minY))
    }

    func restore(characterOffset: Int, fraction: Double, lineOffset: CGFloat = 0) {
        guard let scrollView, let textView = scrollView.documentView as? NSTextView,
              let manager = textView.layoutManager, let container = textView.textContainer else { return }
        if characterOffset == 0, fraction < 0.001 {
            seek(fraction: 0)
            return
        }
        ensurePaginationLayout(manager, in: container)
        let maximum = max(0, textView.frame.height - scrollView.contentView.bounds.height)
        var y: CGFloat = maximum * CGFloat(fraction.isFinite ? min(1, max(0, fraction)) : 0)
        if characterOffset > 0, characterOffset < (textView.textStorage?.length ?? textView.string.utf16.count), fraction < 0.999 {
            let glyph = manager.glyphIndexForCharacter(at: characterOffset)
            y = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + textView.textContainerOrigin.y + lineOffset
        }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(maximum, max(0, y))))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func seek(fraction: Double) {
        guard let scrollView, let textView = scrollView.documentView as? NSTextView else { return }
        let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
        if clamped > 0, let manager = textView.layoutManager, let container = textView.textContainer {
            ensurePaginationLayout(manager, in: container)
        }
        let maximum = max(0, textView.frame.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: maximum * CGFloat(clamped)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func measure() -> EPUBViewportMetrics? {
        guard let scrollView, let textView = scrollView.documentView as? NSTextView,
              scrollView.contentView.bounds.height > 1, scrollView.contentView.bounds.width > 1 else { return nil }
        let anchor = captureAnchor(measuringPagination: true)
        let viewport = scrollView.contentView.bounds
        let pagination = EPUBViewportPagination(contentHeight: textView.frame.height, viewportHeight: viewport.height)
        let text = textView.textStorage.map { $0.mutableString as NSString } ?? (textView.string as NSString)
        let start = min(text.length, max(0, anchor?.characterOffset ?? 0))
        let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: min(180, text.length - start)))
        return EPUBViewportMetrics(characterOffset: start, characterCount: text.length,
            pageIndex: pagination.pageIndex(at: viewport.minY), pageCount: pagination.pageCount,
            fraction: pagination.fraction(at: viewport.minY),
            scrollOffsetY: Double(viewport.minY),
            scrollableHeight: Double(max(0, textView.frame.height - viewport.height)),
            viewportHeight: Double(viewport.height), visibleTextPreview: text.substring(with: range))
    }
}

@MainActor
final class EPUBReadingPositionPersistence {
    private var pending: (MarginDatabase, String, EPUBSavedReadingPosition)?
    private var task: Task<Void, Never>?

    func save(_ position: EPUBSavedReadingPosition, documentID: String, database: MarginDatabase) {
        pending = (database, documentID, position)
        task?.cancel()
        task = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        task?.cancel()
        task = nil
        guard let (database, documentID, position) = pending else { return }
        pending = nil
        if let data = try? JSONEncoder().encode(position), let json = String(data: data, encoding: .utf8) {
            database.setSetting(json, forKey: EPUBSavedReadingPosition.storageKey(documentID: documentID))
        }
    }
}
