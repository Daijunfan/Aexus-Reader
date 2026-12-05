import SwiftUI
import AppKit

// All workspace controls share the same optical grid, ink and motion tokens.
struct WorkspaceGlyph: View {
    let name: String
    var size: CGFloat = XmindTheme.Metrics.icon

    var body: some View {
        XmindIcon(name, size: size)
            .accessibilityHidden(true)
    }
}

typealias WorkspacePressStyle = XmindPressStyle

func workspaceToolHelp(_ title: String) -> String {
    let translation: String
    switch title {
    case "Home": translation = "主页"
    case "Exit Focus": translation = "退出聚焦 · Esc"
    case "File": translation = "文件"
    case "Templates": translation = "模板"
    case "Structure": translation = "结构"
    case "Topic": translation = "主题 · Return"
    case "Subtopic": translation = "子主题 · Tab"
    case "Relationship": translation = "联系 · ⇧⌘R"
    case "Boundary": translation = "外框 · ⇧⌘B"
    case "Summary": translation = "概要 · ⌘]"
    case "Callout": translation = "标注"
    case "Notes": translation = "笔记 · ⌥⌘N"
    case "Label": translation = "标签 · ⇧⌘L"
    case "Insert": translation = "插入"
    case "Icon", "Marker": translation = "图标与贴纸"
    case "Undo": translation = "撤销 · ⌘Z"
    case "Redo": translation = "重做 · ⇧⌘Z"
    case "More": translation = "更多"
    case "View": translation = "视图"
    case "Mind Map", "Map": translation = "思维导图 · ⌘1"
    case "Outliner", "Outline": translation = "大纲 · ⌘2"
    case "Tasks": translation = "任务 · ⌘3"
    case "Code", "Live Code": translation = "代码 · ⌘4"
    case "Copy Code": translation = "复制代码"
    case "Copy Image": translation = "复制图片 · ⌥⇧⌘C"
    case "Open .md": translation = "打开 Markdown / Mermaid"
    case "Export…": translation = "导出 · ⇧⌘E"
    case "Search": translation = "查找与替换 · ⌘F"
    case "Pitch": translation = "演说 · ⌥⌘P"
    case "Zen": translation = "禅模式 · ⌥⌘Z"
    case "Format": translation = "格式 · ⌥⌘F"
    case "Sheets": translation = "工作表"
    case "New Blank Sheet": translation = "新建空白工作表 · ⌘T"
    case "Focus Branch": translation = "仅显示分支 · ⌘;"
    case "Minimap": translation = "小地图"
    case "Fit Map": translation = "适应窗口 · ⌘0"
    case "Actual Size": translation = "实际大小 · ⇧⌘0"
    case "Zoom Out": translation = "缩小 · ⌘−"
    case "Zoom In": translation = "放大 · ⌘+"
    default: return title
    }
    return title + " · " + translation
}

@MainActor
private final class XmindPointingHandNSView: NSView {
    var isCursorEnabled: Bool = true {
        didSet {
            if oldValue != isCursorEnabled {
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    private var trackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isCursorEnabled, !isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0 else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        if isCursorEnabled {
            NSCursor.pointingHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }
}

@MainActor
private struct XmindPointingHandCursorHost: NSViewRepresentable {
    let enabled: Bool

    func makeNSView(context: Context) -> XmindPointingHandNSView {
        let view = XmindPointingHandNSView(frame: .zero)
        view.isCursorEnabled = enabled
        return view
    }

    func updateNSView(_ nsView: XmindPointingHandNSView, context: Context) {
        nsView.isCursorEnabled = enabled
    }
}

@MainActor
private struct XmindPointingHandModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.isEnabled) private var environmentIsEnabled
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    private var effectiveEnabled: Bool {
        enabled && environmentIsEnabled
    }

    func body(content: Content) -> some View {
        if snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited {
            content
        } else {
            content.background(
                XmindPointingHandCursorHost(enabled: effectiveEnabled)
                    .allowsHitTesting(false)
            )
        }
    }
}

extension View {
    @MainActor func xmindPointingHand(_ enabled: Bool = true) -> some View {
        modifier(XmindPointingHandModifier(enabled: enabled))
    }
}

@MainActor struct WorkspaceToolButton: View {
    var title: String
    var glyph: String
    var active = false
    var enabled = true
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var surface
    @State private var hovered = false

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                WorkspaceGlyph(name: glyph, size: 17)
                Text(title)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? surface.selection : surface.secondaryText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(minWidth: 42, minHeight: 38)
            .padding(.horizontal, XmindTheme.Spacing.xxs)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(active ? surface.selection : surface.primaryText)
            .background(active ? surface.selectionSurface : hovered ? surface.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: XmindTheme.Radius.toolbarItem, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: XmindTheme.Radius.toolbarItem, style: .continuous))
        }
        .buttonStyle(WorkspacePressStyle())
        .disabled(!enabled)
        .onHover { hovered = $0 && enabled }
        .xmindPointingHand(enabled)
        .onChange(of: enabled) { _, value in if !value { hovered = false } }
        .onDisappear { hovered = false }
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: quietMotion), value: hovered)
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: quietMotion), value: active)
        .help(workspaceToolHelp(title))
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

@MainActor struct WorkspaceCompactButton: View {
    var glyph: String
    var title: String
    var active = false
    var enabled = true
    var hitSize: CGFloat = XmindTheme.Metrics.minimumHitTarget
    var iconSize: CGFloat = XmindTheme.Metrics.opticalIcon
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var surface
    @State private var hovered = false

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        Button(action: action) {
            WorkspaceGlyph(name: glyph, size: iconSize)
                .frame(width: hitSize, height: hitSize)
                .foregroundStyle(active ? surface.selection : surface.secondaryText)
                .background(active ? surface.selectionSurface : hovered ? surface.hoverFill : .clear,
                            in: RoundedRectangle(cornerRadius: XmindTheme.Radius.toolbarItem, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: XmindTheme.Radius.toolbarItem, style: .continuous))
        }
        .buttonStyle(WorkspacePressStyle())
        .disabled(!enabled)
        .onHover { hovered = $0 && enabled }
        .xmindPointingHand(enabled)
        .onChange(of: enabled) { _, value in if !value { hovered = false } }
        .onDisappear { hovered = false }
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: quietMotion), value: hovered)
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: quietMotion), value: active)
        .help(workspaceToolHelp(title))
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Surface-aware pill label for embedded toolbar menus (replaces raw SwiftUI Menu chrome).
@MainActor struct WorkspaceMenuPillLabel: View {
    var title: String
    var glyph: String? = nil
    var active = false
    var height: CGFloat = 24
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var surface
    @State private var hovered = false

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        HStack(spacing: 4) {
            if let glyph {
                WorkspaceGlyph(name: glyph, size: 13)
                    .foregroundStyle(active ? surface.selection : surface.secondaryText)
            }
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? surface.selection : surface.primaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            XmindIcon(.chevronDown, size: 9)
                .foregroundStyle(active ? surface.selection : surface.secondaryText)
        }
        .padding(.horizontal, 8)
        .frame(height: height)
        .background(
            active ? surface.selectionSurface : (hovered ? surface.hoverFill : surface.controlFill),
            in: RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous)
                .strokeBorder(active ? surface.selection.opacity(0.45) : surface.separator,
                              lineWidth: XmindTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous))
        .onHover { hovered = $0 }
        .xmindPointingHand()
        .onDisappear { hovered = false }
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: quietMotion), value: hovered)
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: quietMotion), value: active)
    }
}

/// Surface-aware compact icon label for embedded toolbar overflow/action menus.
@MainActor struct WorkspaceCompactMenuLabel: View {
    var systemImage: String = "ellipsis.circle"
    var hitSize: CGFloat = 26
    var iconSize: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var surface
    @State private var hovered = false

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: iconSize, weight: .medium))
            .foregroundStyle(hovered ? surface.primaryText : surface.secondaryText)
            .frame(width: hitSize, height: hitSize)
            .background(
                hovered ? surface.hoverFill : .clear,
                in: RoundedRectangle(cornerRadius: XmindTheme.Radius.toolbarItem, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: XmindTheme.Radius.toolbarItem, style: .continuous))
            .onHover { hovered = $0 }
            .xmindPointingHand()
            .onDisappear { hovered = false }
            .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: quietMotion), value: hovered)
    }
}

/// Flat horizontal cluster inside the unified toolbar (no floating pill chrome).
@MainActor struct WorkspaceToolGroup<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 2) { content }
    }
}

struct WorkspacePanelRow: View {
    let title: String
    let symbol: String
    var selected = false
    var enabled = true
    var shortcut: String? = nil
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var surface
    @State private var hovered = false

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: XmindTheme.Spacing.sm) {
                XmindIcon(symbol, size: XmindTheme.Metrics.opticalIcon)
                    .frame(width: XmindTheme.Metrics.icon)
                    .accessibilityHidden(true)
                Text(title).font(XmindTheme.Typography.control).lineLimit(1)
                    .foregroundStyle(selected ? surface.selection : surface.primaryText)
                Spacer(minLength: XmindTheme.Spacing.xxs)
                if let shortcut {
                    Text(shortcut)
                        .font(XmindTheme.Typography.caption)
                        .foregroundStyle(surface.secondaryText)
                        .accessibilityHidden(true)
                }
                if selected {
                    XmindIcon(.check, size: 14)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, XmindTheme.Spacing.sm)
            .frame(height: XmindTheme.Metrics.minimumHitTarget)
            .foregroundStyle(selected ? surface.selection : surface.primaryText)
            .background(hovered ? surface.hoverFill : selected ? surface.selectionSurface : .clear,
                        in: RoundedRectangle(cornerRadius: XmindTheme.Radius.control))
            .contentShape(RoundedRectangle(cornerRadius: XmindTheme.Radius.control))
        }
        .buttonStyle(WorkspacePressStyle())
        .disabled(!enabled)
        .onHover { hovered = $0 && enabled }
        .xmindPointingHand(enabled)
        .onChange(of: enabled) { _, value in if !value { hovered = false } }
        .onDisappear { hovered = false }
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: quietMotion), value: hovered)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
