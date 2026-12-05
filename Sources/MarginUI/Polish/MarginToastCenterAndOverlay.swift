import SwiftUI
import AppKit
import MarginCore

// MARK: - Rich Action Toast Model & Center

public enum MarginToastKind: String, Sendable {
    case info
    case success
    case warning
    case error
    case undoable

    public var iconName: String {
        switch self {
        case .info: return "info.circle"
        case .success: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.circle"
        case .undoable: return "arrow.uturn.backward"
        }
    }

    public func tintColor(in palette: MarginThemePalette) -> Color {
        switch self {
        case .info, .undoable:
            return palette.accent.color
        case .success:
            return palette.statusSuccess.color
        case .warning:
            return palette.statusWarning.color
        case .error:
            return palette.statusDanger.color
        }
    }
}

public struct MarginToastItem: Identifiable, Equatable {
    public let id: UUID
    public let kind: MarginToastKind
    public let title: String
    public let subtitle: String?
    public let actionTitle: String?
    public let duration: TimeInterval
    private let actionHandlerBox: ActionBox?

    final class ActionBox: Equatable {
        let id = UUID()
        let handler: @MainActor () -> Void
        init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
        static func == (lhs: ActionBox, rhs: ActionBox) -> Bool { lhs.id == rhs.id }
    }

    public init(
        id: UUID = UUID(),
        kind: MarginToastKind = .info,
        title: String,
        subtitle: String? = nil,
        actionTitle: String? = nil,
        duration: TimeInterval = 2.4,
        onAction: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.actionTitle = actionTitle
        self.duration = duration
        self.actionHandlerBox = onAction.map(ActionBox.init)
    }

    @MainActor
    public func invokeAction() {
        actionHandlerBox?.handler()
    }
}

@MainActor
public final class MarginToastCenter: ObservableObject {
    public static let shared = MarginToastCenter()

    @Published public private(set) var activeToasts: [MarginToastItem] = []
    public var maxVisibleToasts: Int = 3
    private var dismissalTasks: [UUID: Task<Void, Never>] = [:]

    public init() {}

    public func present(
        _ title: String,
        subtitle: String? = nil,
        kind: MarginToastKind = .info,
        actionTitle: String? = nil,
        duration: TimeInterval = 2.4,
        onAction: (@MainActor () -> Void)? = nil
    ) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let existingIdx = activeToasts.firstIndex(where: { $0.title == trimmed && $0.subtitle == subtitle }) {
            let replaced = activeToasts.remove(at: existingIdx)
            dismissalTasks.removeValue(forKey: replaced.id)?.cancel()
        }

        let item = MarginToastItem(
            kind: kind,
            title: trimmed,
            subtitle: subtitle,
            actionTitle: actionTitle,
            duration: duration,
            onAction: onAction
        )
        withAnimation(MarginMotion.snappySpring) {
            activeToasts.append(item)
            let capacity = max(1, maxVisibleToasts)
            if activeToasts.count > capacity {
                let evictedCount = activeToasts.count - capacity
                for evicted in activeToasts.prefix(evictedCount) {
                    dismissalTasks.removeValue(forKey: evicted.id)?.cancel()
                }
                activeToasts.removeFirst(evictedCount)
            }
        }
        scheduleDismiss(for: item)
    }

    public func dismiss(id: UUID) {
        dismissalTasks.removeValue(forKey: id)?.cancel()
        withAnimation(MarginMotion.snappySpring) {
            activeToasts.removeAll { $0.id == id }
        }
    }

    public func dismissAll() {
        for task in dismissalTasks.values { task.cancel() }
        dismissalTasks.removeAll()
        withAnimation(MarginMotion.snappySpring) {
            activeToasts.removeAll()
        }
    }

    private func scheduleDismiss(for item: MarginToastItem) {
        let duration = item.duration.isFinite ? min(86_400, max(0.8, item.duration)) : 2.4
        let ns = UInt64(duration * 1_000_000_000)
        let id = item.id
        dismissalTasks[id] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: ns)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.dismiss(id: id)
        }
    }
}

// MARK: - Official MN4 1.55pt Monochrome Vector Toast Iconography

private struct MarginToastStatusVectorGlyph: View {
    let kind: MarginToastKind
    var size: CGFloat = 17.0
    var lineWidth: CGFloat = 1.58

    var body: some View {
        switch kind {
        case .info:
            MarginMN4Icon(.infoCircle, size: size, lineWidth: lineWidth)

        case .undoable:
            MN4ToolbarVectorIcon(.undoCurvedArrow, size: size, lineWidth: lineWidth)

        case .success:
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                let ring = CGRect(x: w * 0.11, y: h * 0.11, width: w * 0.78, height: h * 0.78)
                ctx.stroke(Path(ellipseIn: ring), with: .foreground, style: style)

                var check = Path()
                check.move(to: CGPoint(x: w * 0.30, y: h * 0.52))
                check.addLine(to: CGPoint(x: w * 0.45, y: h * 0.66))
                check.addLine(to: CGPoint(x: w * 0.71, y: h * 0.36))
                ctx.stroke(check, with: .foreground, style: style)
            }
            .frame(width: size, height: size)

        case .warning:
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

                var tri = Path()
                tri.move(to: CGPoint(x: w * 0.50, y: h * 0.14))
                tri.addLine(to: CGPoint(x: w * 0.88, y: h * 0.82))
                tri.addLine(to: CGPoint(x: w * 0.12, y: h * 0.82))
                tri.closeSubpath()
                ctx.stroke(tri, with: .foreground, style: style)

                var stem = Path()
                stem.move(to: CGPoint(x: w * 0.50, y: h * 0.38))
                stem.addLine(to: CGPoint(x: w * 0.50, y: h * 0.58))
                ctx.stroke(stem, with: .foreground, style: style)

                let dot = CGRect(x: w * 0.50 - 1.15, y: h * 0.70 - 1.15, width: 2.3, height: 2.3)
                ctx.fill(Path(ellipseIn: dot), with: .foreground)
            }
            .frame(width: size, height: size)

        case .error:
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                let ring = CGRect(x: w * 0.11, y: h * 0.11, width: w * 0.78, height: h * 0.78)
                ctx.stroke(Path(ellipseIn: ring), with: .foreground, style: style)

                var cross = Path()
                cross.move(to: CGPoint(x: w * 0.35, y: h * 0.35))
                cross.addLine(to: CGPoint(x: w * 0.65, y: h * 0.65))
                cross.move(to: CGPoint(x: w * 0.65, y: h * 0.35))
                cross.addLine(to: CGPoint(x: w * 0.35, y: h * 0.65))
                ctx.stroke(cross, with: .foreground, style: style)
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Sleek Native MarginNote 4 Dark Floating Toast Overlay

public struct MarginToastOverlayView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject public var center: MarginToastCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor
    public init(store: MarginWorkspaceStore, center: MarginToastCenter? = nil) {
        self.store = store
        self.center = center ?? .shared
    }

    public var body: some View {
        let palette = store.palette

        VStack(alignment: .trailing, spacing: MarginTokens.Spacing.sm) {
            ForEach(center.activeToasts) { item in
                MarginToastCapsuleRow(
                    item: item,
                    palette: palette,
                    onDismiss: {
                        center.dismiss(id: item.id)
                    }
                )
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .scale(scale: 0.96)).combined(with: .opacity),
                            removal: .scale(scale: 0.96).combined(with: .opacity)
                        )
                )
            }
        }
        .padding(.horizontal, 18)
        // Clear MindMap bottom `- 100% +` zoom pill & Reader bottom progress rail cleanly.
        .padding(.bottom, 64)
        .onReceive(store.$toastMessage) { message in
            guard let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            // Published delivers the current value and repeated assignments. The center
            // replaces an existing matching toast and refreshes its dismissal deadline.
            Task { @MainActor [weak center = center] in
                center?.present(message, kind: Self.inferKind(from: message))
            }
        }
    }

    private static func inferKind(from message: String) -> MarginToastKind {
        if message.contains("失败") || message.contains("错误") { return .error }
        if message.contains("警告") || message.contains("未找到") { return .warning }
        if message.contains("已撤销") { return .undoable }
        if message.contains("已导入") || message.contains("已合并") || message.contains("已导出") || message.contains("已添加") || message.contains("已建立") || message.contains("已保存") || message.contains("已重置") || message.contains("星标") {
            return .success
        }
        return .info
    }
}

private struct MarginToastCapsuleRow: View {
    let item: MarginToastItem
    let palette: MarginThemePalette
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isActionHovered: Bool = false
    @State private var isCloseHovered: Bool = false

    var body: some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            MarginToastStatusVectorGlyph(kind: item.kind, size: 15.5, lineWidth: 1.50)
                .foregroundStyle(item.kind.tintColor(in: palette))

            Text(item.title)
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(1)

            if let subtitle = item.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(1)
            }

            if let actionTitle = item.actionTitle, !actionTitle.isEmpty {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: MarginTokens.Stroke.hairline, height: 14)

                Button {
                    item.invokeAction()
                    onDismiss()
                } label: {
                    Text(actionTitle)
                        .font(MarginTokens.Typography.cardMeta)
                        .foregroundStyle(palette.accent.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(isActionHovered ? palette.selectionFill.color : palette.subtleSurface.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .strokeBorder(
                                    palette.cardBorder.color,
                                    lineWidth: MarginTokens.Stroke.hairline
                                )
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isActionHovered = hovering
                }
                .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isActionHovered)
                .marginPointingHand()
            }

            Button(action: onDismiss) {
                MarginMN4Icon(.closeCross, size: 11.5, lineWidth: 1.50)
                    .foregroundStyle(
                        isCloseHovered
                            ? palette.primaryText.color
                            : palette.secondaryText.color
                    )
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(isCloseHovered ? palette.hoverFill.color : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isCloseHovered = hovering
            }
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isCloseHovered)
            .marginPointingHand()
            .help("关闭提示")
        }
        .padding(.leading, MarginTokens.Spacing.lg)
        .padding(.trailing, MarginTokens.Spacing.sm)
        .padding(.vertical, 7)
        .background(
            Capsule()
                .fill(palette.cardElevatedBackground.color)
        )
        .overlay(
            Capsule()
                .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
        .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
    }
}
