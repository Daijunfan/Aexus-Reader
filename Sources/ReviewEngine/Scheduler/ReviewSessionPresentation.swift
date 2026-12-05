import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine

// MARK: - Review Session Presentation

public struct ReviewSessionPresentationPreferenceKey: PreferenceKey {
    public static let defaultValue: Bool = false

    public static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

// MARK: - Public Global Review Undo Routing Bridge (`ReviewSessionUndoBridge`)

@MainActor
public final class ReviewSessionUndoBridge: ObservableObject {
    public static let shared = ReviewSessionUndoBridge()

    private struct SessionEntry {
        let sessionToken: UUID
        let storeID: ObjectIdentifier
        let studySetID: String?
        weak var window: NSWindow?
        let canUndoCount: Int
        let performUndo: () -> Void
    }

    @Published public private(set) var revision: UInt64 = 0
    private var entries: [UUID: SessionEntry] = [:]

    private init() {}

    private func matchingEntry(for store: MarginWorkspaceStore, window: NSWindow?) -> SessionEntry? {
        let activeSSID: String?
        switch store.activeRoute {
        case .reviewDeck(let deckID):
            activeSSID = deckID
        case .library(section: .review):
            activeSSID = nil
        case .studySet:
            // Retain old embedded hosts only for compatibility during migration.
            guard let activeSS = store.activeStudySet, activeSS.viewMode == .reviewMode else { return nil }
            activeSSID = activeSS.id
        default:
            return nil
        }
        let targetStoreID = ObjectIdentifier(store)
        let effectiveWindow = window ?? NSApp?.keyWindow

        return entries.values.first { entry in
            guard entry.storeID == targetStoreID && entry.studySetID == activeSSID else {
                return false
            }
            if let targetWin = effectiveWindow {
                guard let hostWin = entry.window else { return false }
                return hostWin === targetWin
            }
            return entry.window == nil
        }
    }

    public func hasActiveReviewSession(for store: MarginWorkspaceStore, window: NSWindow? = nil) -> Bool {
        matchingEntry(for: store, window: window) != nil
    }

    public func canUndoReview(for store: MarginWorkspaceStore, window: NSWindow? = nil) -> Bool {
        guard let entry = matchingEntry(for: store, window: window) else { return false }
        return entry.canUndoCount > 0
    }

    @discardableResult
    public func performUndoReview(for store: MarginWorkspaceStore, window: NSWindow? = nil) -> Bool {
        guard let entry = matchingEntry(for: store, window: window), entry.canUndoCount > 0 else {
            return false
        }
        entry.performUndo()
        return true
    }

    func syncSession(
        store: MarginWorkspaceStore,
        sessionToken: UUID,
        studySetID: String?,
        window: NSWindow?,
        canUndoCount: Int,
        performUndo: @escaping () -> Void
    ) {
        entries[sessionToken] = SessionEntry(
            sessionToken: sessionToken,
            storeID: ObjectIdentifier(store),
            studySetID: studySetID,
            window: window,
            canUndoCount: canUndoCount,
            performUndo: performUndo
        )
        revision &+= 1
    }

    func unregisterSession(store: MarginWorkspaceStore, sessionToken: UUID) {
        if entries.removeValue(forKey: sessionToken) != nil {
            revision &+= 1
        }
    }
}

final class ReviewWeakWindowBox {
    weak var window: NSWindow?
}

struct ReviewWindowObserverAnchor: NSViewRepresentable {
    let box: ReviewWeakWindowBox
    let onWindowChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = WindowProbeView()
        v.onMoveToWindow = { win in
            box.window = win
            onWindowChange(win)
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if box.window !== nsView.window {
            box.window = nsView.window
            onWindowChange(nsView.window)
        }
    }

    private final class WindowProbeView: NSView {
        var onMoveToWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onMoveToWindow?(window)
        }
    }
}
