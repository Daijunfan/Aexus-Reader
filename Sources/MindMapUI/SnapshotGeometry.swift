import SwiftUI

/// Opt-in, in-process geometry instrumentation for never-shown snapshot hosts.
/// A nested hosting view records local geometry through a scoped recorder. Its
/// ownership prevents late disappearance callbacks from erasing the active tab.
@MainActor public final class SnapshotGeometryRecorder {
    public private(set) var frames: [String: CGRect] = [:]
    private var owners: [String: ObjectIdentifier] = [:]
    private weak var parent: SnapshotGeometryRecorder?
    private let transform: ((CGRect) -> CGRect)?
    private var enabled = true

    public init() { transform = nil }

    public init(parent: SnapshotGeometryRecorder, transform: @escaping (CGRect) -> CGRect) {
        self.parent = parent
        self.transform = transform
    }

    public func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        if value { refreshTransform() }
        else {
            for name in frames.keys { parent?.remove(name, owner: ObjectIdentifier(self)) }
        }
    }

    /// Re-publish after a native host moves or resizes without a local SwiftUI
    /// frame change, using the current conversion to the outer snapshot host.
    public func refreshTransform() {
        guard enabled, let parent else { return }
        for (name, frame) in frames {
            parent.record(name, frame: transform?(frame) ?? frame, owner: ObjectIdentifier(self))
        }
    }

    public func remove(_ name: String) {
        frames.removeValue(forKey: name)
        owners.removeValue(forKey: name)
        parent?.remove(name, owner: ObjectIdentifier(self))
    }

    public func record(_ name: String, frame: CGRect) {
        record(name, frame: frame, owner: ObjectIdentifier(self))
    }

    private func record(_ name: String, frame: CGRect, owner: ObjectIdentifier) {
        guard !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0,
              frame.minX.isFinite, frame.minY.isFinite,
              frame.maxX.isFinite, frame.maxY.isFinite else { return }
        frames[name] = frame
        owners[name] = owner
        if enabled {
            parent?.record(name, frame: transform?(frame) ?? frame, owner: ObjectIdentifier(self))
        }
    }

    private func remove(_ name: String, owner: ObjectIdentifier) {
        guard owners[name] == owner else { return }
        frames.removeValue(forKey: name)
        owners.removeValue(forKey: name)
        parent?.remove(name, owner: ObjectIdentifier(self))
    }
}
private struct SnapshotRecorderKey: EnvironmentKey {
    static let defaultValue: SnapshotGeometryRecorder? = nil
}
public extension EnvironmentValues {
    var snapshotGeometryRecorder: SnapshotGeometryRecorder? {
        get { self[SnapshotRecorderKey.self] }
        set { self[SnapshotRecorderKey.self] = newValue }
    }
}
private struct SnapshotFrameModifier: ViewModifier {
    @Environment(\.snapshotGeometryRecorder) private var recorder
    let name: String
    func body(content: Content) -> some View {
        if let recorder {
            content.background {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .global)
                    let _ = recorder.record(name, frame: frame)
                    Color.clear
                        .onAppear { recorder.record(name, frame: frame) }
                        .onDisappear { recorder.remove(name) }
                        .onChange(of: frame) { _, value in recorder.record(name, frame: value) }
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        } else { content }
    }
}
public extension View {
    func snapshotGeometry(_ name: String) -> some View {
        modifier(SnapshotFrameModifier(name: name))
    }
}
