import AppKit
import Combine
import Foundation
import ObjectiveC
import SwiftUI
#if canImport(Translation)
import Translation
#endif

// C ABI: 0 accepts a presentation/cleanup request; availability separately returns 0/1.
private enum BridgeStatus: Int32 {
    case accepted = 0
    case unsupported = 1
    case invalidInput = 2
    case hostUnavailable = 3
    case wrongThread = 4
    case duplicateRequest = 5
}

// These bounds match reader_translation.rs. Text is rejected rather than truncated.
private let maximumTextBytes: UInt = 64 * 1024
private let canonicalRequestBytes: UInt = 36

private func copiedUTF8(_ bytes: UnsafePointer<UInt8>?, count: UInt, maximum: UInt) -> String? {
    guard count > 0, count <= maximum, let bytes else { return nil }
    // The Rust caller owns a valid range for this synchronous call. String copies it.
    return String(bytes: UnsafeBufferPointer(start: bytes, count: Int(count)), encoding: .utf8)
}

@_cdecl("aexus_reader_translation_available")
public func aexusReaderTranslationAvailable() -> Int32 {
#if canImport(Translation)
    if #available(macOS 14.4, *) { return 1 }
#endif
    return 0
}

@_cdecl("aexus_reader_translation_present")
public func aexusReaderTranslationPresent(
    _ hostPointer: UnsafeMutableRawPointer?,
    _ requestBytes: UnsafePointer<UInt8>?,
    _ requestLength: UInt,
    _ textBytes: UnsafePointer<UInt8>?,
    _ textLength: UInt,
    _ x: Double,
    _ y: Double,
    _ width: Double,
    _ height: Double
) -> Int32 {
    guard Thread.isMainThread else { return BridgeStatus.wrongThread.rawValue }
#if canImport(Translation)
    if #available(macOS 14.4, *) {
        guard let hostPointer,
              let request = copiedUTF8(requestBytes, count: requestLength, maximum: canonicalRequestBytes),
              let requestID = UUID(uuidString: request),
              let text = copiedUTF8(textBytes, count: textLength, maximum: maximumTextBytes),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return BridgeStatus.invalidInput.rawValue }
        return MainActor.assumeIsolated {
            // Only Tauri's live main-thread WKWebView/NSView pointer may enter this ABI.
            guard let host = Unmanaged<AnyObject>.fromOpaque(hostPointer).takeUnretainedValue() as? NSView
            else { return BridgeStatus.hostUnavailable.rawValue }
            return TranslationSessionHost.present(
                in: host, requestID: requestID, text: text,
                x: x, y: y, width: width, height: height
            ).rawValue
        }
    }
#endif
    return BridgeStatus.unsupported.rawValue
}

@_cdecl("aexus_reader_translation_dismiss")
public func aexusReaderTranslationDismiss(
    _ hostPointer: UnsafeMutableRawPointer?,
    _ requestBytes: UnsafePointer<UInt8>?,
    _ requestLength: UInt
) -> Int32 {
    guard Thread.isMainThread else { return BridgeStatus.wrongThread.rawValue }
#if canImport(Translation)
    if #available(macOS 14.4, *) {
        guard let hostPointer,
              let request = copiedUTF8(requestBytes, count: requestLength, maximum: canonicalRequestBytes),
              let requestID = UUID(uuidString: request)
        else { return BridgeStatus.invalidInput.rawValue }
        return MainActor.assumeIsolated {
            guard let host = Unmanaged<AnyObject>.fromOpaque(hostPointer).takeUnretainedValue() as? NSView
            else { return BridgeStatus.hostUnavailable.rawValue }
            // A late cleanup for A must never dismiss the newer request B.
            if let session = TranslationSessionHost.current(in: host), session.requestID == requestID {
                session.invalidate()
            }
            return BridgeStatus.accepted.rawValue
        }
    }
#endif
    return BridgeStatus.accepted.rawValue
}

#if canImport(Translation)
@MainActor private var translationAssociationKey: UInt8 = 0

// Notification removal is thread-safe and does not perform any AppKit cleanup.
// This small owner also covers host destruction without an explicit close callback.
private final class NotificationObservation {
    private let token: NSObjectProtocol

    init(_ token: NSObjectProtocol) { self.token = token }

    deinit { NotificationCenter.default.removeObserver(token) }
}

@available(macOS 14.4, *)
@MainActor
private final class TranslationModel: ObservableObject {
    let text: String
    @Published var isPresented = false
    var appeared: (@MainActor () -> Void)?
    var disappeared: (@MainActor () -> Void)?
    var dismissed: (@MainActor () -> Void)?

    init(text: String) { self.text = text }
}

@available(macOS 14.4, *)
@MainActor
private struct TranslationAnchorView: View {
    @ObservedObject var model: TranslationModel

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .translationPresentation(isPresented: $model.isPresented, text: model.text)
            .onAppear { model.appeared?() }
            .onDisappear { model.disappeared?() }
            .onChange(of: model.isPresented) { _, presented in
                if !presented { model.dismissed?() }
            }
    }
}

@available(macOS 14.4, *)
@MainActor
private final class PassiveTranslationView: NSHostingView<TranslationAnchorView> {
    var attachmentChanged: (@MainActor () -> Void)?

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachmentChanged?()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        attachmentChanged?()
    }
}

@available(macOS 14.4, *)
@MainActor
private final class TranslationSessionHost: NSObject {
    let requestID: UUID
    private weak var host: NSView?
    private weak var window: NSWindow?
    private let model: TranslationModel
    private let hosting: PassiveTranslationView
    private var observations: [NotificationObservation] = []
    private var mounted = false
    private var appeared = false
    private var presentationStarted = false
    private var invalidated = false

    static func current(in host: NSView) -> TranslationSessionHost? {
        objc_getAssociatedObject(host, &translationAssociationKey) as? TranslationSessionHost
    }

    static func present(
        in host: NSView, requestID: UUID, text: String,
        x: Double, y: Double, width: Double, height: Double
    ) -> BridgeStatus {
        guard let window = visibleWindow(for: host) else { return .hostUnavailable }
        guard let frame = anchorFrame(in: host, x: x, y: y, width: width, height: height)
        else { return .invalidInput }
        if let previous = current(in: host) {
            guard previous.requestID != requestID else { return .duplicateRequest }
            previous.invalidate()
        }
        let session = TranslationSessionHost(host: host, window: window, requestID: requestID, text: text)
        objc_setAssociatedObject(host, &translationAssociationKey, session, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return session.mount(frame: frame) ? .accepted : .hostUnavailable
    }

    private static func visibleWindow(for host: NSView) -> NSWindow? {
        guard !host.isHiddenOrHasHiddenAncestor,
              let window = host.window, window.isVisible, !window.isMiniaturized
        else { return nil }
        return window
    }

    private static func anchorFrame(
        in host: NSView, x: Double, y: Double, width: Double, height: Double
    ) -> NSRect? {
        guard [x, y, width, height, x + width, y + height].allSatisfy(\.isFinite),
              width > 0, height > 0
        else { return nil }
        let bounds = host.bounds
        guard [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy(\.isFinite),
              bounds.width > 0, bounds.height > 0
        else { return nil }
        // The current WKWebView pageZoom is 1.0. The caller sends viewport logical points,
        // including reader CSS layout. A native pageZoom change requires a new mapping.
        // Do not multiply by Retina backingScaleFactor or reapply reader zoom.
        let requested = NSRect(x: x, y: y, width: width, height: height)
        let viewport = NSRect(origin: .zero, size: bounds.size)
        let clipped = requested.intersection(viewport)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return NSRect(
            x: bounds.minX + clipped.minX,
            y: host.isFlipped ? bounds.minY + clipped.minY : bounds.maxY - clipped.maxY,
            width: clipped.width,
            height: clipped.height
        )
    }

    private init(host: NSView, window: NSWindow, requestID: UUID, text: String) {
        let model = TranslationModel(text: text)
        self.host = host
        self.window = window
        self.requestID = requestID
        self.model = model
        self.hosting = PassiveTranslationView(rootView: TranslationAnchorView(model: model))
        super.init()
        model.appeared = { [weak self] in
            guard let self else { return }
            self.appeared = true
            self.presentIfReady()
        }
        model.disappeared = { [weak self] in self?.invalidate() }
        model.dismissed = { [weak self] in self?.invalidate() }
        hosting.attachmentChanged = { [weak self] in self?.validateAttachment() }
    }

    private func mount(frame: NSRect) -> Bool {
        guard let host, let window else { invalidate(); return false }
        hosting.frame = frame
        hosting.sizingOptions = []
        hosting.autoresizingMask = []
        observe(window: window)
        host.addSubview(hosting)
        // Initial attachment callbacks may have a temporarily nil window; only now enforce it.
        mounted = true
        guard validateAttachment() else { return false }
        presentIfReady()
        return !invalidated
    }

    @discardableResult
    private func validateAttachment() -> Bool {
        guard !invalidated else { return false }
        guard mounted else { return true }
        guard let host, let window,
              Self.current(in: host) === self,
              Self.visibleWindow(for: host) === window,
              hosting.superview === host, hosting.window === window
        else { invalidate(); return false }
        return true
    }

    private func presentIfReady() {
        guard mounted, appeared, !presentationStarted, validateAttachment() else { return }
        presentationStarted = true
        // onAppear is the single readiness signal; no dispatch retry or hidden fallback window.
        model.isPresented = true
    }

    private func observe(window: NSWindow) {
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            let token = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.invalidate() }
            }
            observations.append(NotificationObservation(token))
        }
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.validateAttachment() }
        }
        observations.append(NotificationObservation(token))
    }

    func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        mounted = false
        model.appeared = nil
        model.disappeared = nil
        model.dismissed = nil
        hosting.attachmentChanged = nil
        model.isPresented = false
        observations.removeAll()
        hosting.removeFromSuperview()
        if let host, Self.current(in: host) === self {
            objc_setAssociatedObject(host, &translationAssociationKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        host = nil
        window = nil
    }
}
#endif
