import SwiftUI
import AppKit

// All workspace controls share the same optical grid, ink and motion tokens.
struct WorkspaceGlyph: View {
    let name: String
    var size: CGFloat = MindMapTheme.Metrics.icon

    var body: some View {
        MindMapIcon(name, size: size)
            .accessibilityHidden(true)
    }
}

typealias WorkspacePressStyle = MindMapPressStyle

private struct XmindEmbeddedWorkspaceKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var xmindEmbeddedWorkspace: Bool {
        get { self[XmindEmbeddedWorkspaceKey.self] }
        set { self[XmindEmbeddedWorkspaceKey.self] = newValue }
    }
}

func workspaceLocalizedTitle(_ title: String, localizedChinese: Bool) -> String {
    guard localizedChinese else { return title }
    switch title {
    case "Home": return "主页"
    case "Exit Focus": return "退出聚焦"
    case "File": return "文件"
    case "Templates": return "模板"
    case "Structure": return "结构"
    case "Topic": return "同级主题"
    case "Subtopic": return "子主题"
    case "Relationship": return "联系"
    case "Boundary": return "外框"
    case "Summary": return "概要"
    case "Callout": return "标注"
    case "Notes": return "笔记"
    case "Label": return "标签"
    case "Insert": return "插入"
    case "Icon", "Marker": return "图标与贴纸"
    case "Undo": return "撤销"
    case "Redo": return "重做"
    case "More": return "更多"
    case "View": return "视图"
    case "Mind Map", "Map": return "思维导图"
    case "Outliner", "Outline": return "大纲"
    case "Tasks": return "任务"
    case "Code", "Live Code": return "代码"
    case "Add Task": return "添加任务"
    case "Indent": return "增加缩进"
    case "Outdent": return "减少缩进"
    case "Expand": return "展开全部"
    case "Collapse": return "折叠全部"
    case "Fit": return "适应画布"
    case "Center": return "居中画布"
    case "Copy Code": return "复制代码"
    case "Copy Image": return "复制图片"
    case "Open .md", "Open .mmd": return "打开代码文件"
    case "Export…": return "导出"
    case "Search": return "查找与替换"
    case "Pitch": return "演说"
    case "Zen": return "禅模式"
    case "Format": return "格式"
    case "Sheets": return "工作表"
    case "New Blank Sheet": return "新建空白工作表"
    case "Focus Branch": return "仅显示分支"
    case "Minimap": return "小地图"
    case "Fit Map": return "适应窗口"
    case "Actual Size": return "实际大小"
    case "Zoom Out": return "缩小"
    case "Zoom In": return "放大"
    default: return title
    }
}

func workspaceToolHelp(_ title: String, localizedChinese: Bool = false, embedded: Bool = false) -> String {
    let zhHelp: String?
    switch title {
    case "Home": zhHelp = "主页"
    case "Exit Focus": zhHelp = "退出聚焦 · Esc"
    case "File": zhHelp = "文件"
    case "Templates": zhHelp = "模板"
    case "Structure": zhHelp = "结构"
    case "Topic": zhHelp = "添加同级主题（同层新建） · Return"
    case "Subtopic": zhHelp = "添加子主题（下级分支） · Tab"
    case "Relationship": zhHelp = "联系 · ⇧⌘R"
    case "Boundary": zhHelp = "外框 · ⇧⌘B"
    case "Summary": zhHelp = "概要 · ⌘]"
    case "Callout": zhHelp = "标注"
    case "Notes": zhHelp = "笔记 · ⌥⌘N"
    case "Label": zhHelp = "标签 · ⇧⌘L"
    case "Insert": zhHelp = "插入"
    case "Icon", "Marker": zhHelp = "图标与贴纸"
    case "Undo": zhHelp = "撤销 · ⌘Z"
    case "Redo": zhHelp = "重做 · ⇧⌘Z"
    case "More": zhHelp = "更多"
    case "View": zhHelp = "视图"
    case "Mind Map", "Map": zhHelp = embedded ? "思维导图" : "思维导图 · ⌘1"
    case "Outliner", "Outline": zhHelp = embedded ? "大纲" : "大纲 · ⌘2"
    case "Tasks": zhHelp = embedded ? "任务" : "任务 · ⌘3"
    case "Code", "Live Code": zhHelp = embedded ? "实时代码" : "代码 · ⌘4"
    case "Add Task": zhHelp = "添加任务"
    case "Indent": zhHelp = "增加缩进 · Tab"
    case "Outdent": zhHelp = "减少缩进 · ⇧Tab"
    case "Expand": zhHelp = "展开全部"
    case "Collapse": zhHelp = "折叠全部"
    case "Fit": zhHelp = "适应窗口 · ⌘0"
    case "Center": zhHelp = "居中画布"
    case "Copy Code": zhHelp = "复制代码"
    case "Copy Image": zhHelp = "复制图片 · ⌥⇧⌘C"
    case "Open .md", "Open .mmd": zhHelp = "打开 Markdown / Mermaid"
    case "Export…": zhHelp = "导出 · ⇧⌘E"
    case "Search": zhHelp = "查找与替换 · ⌘F"
    case "Pitch": zhHelp = "演说 · ⌥⌘P"
    case "Zen": zhHelp = "禅模式 · ⌥⌘Z"
    case "Format": zhHelp = embedded ? "格式 · ⌥⌘I" : "格式 · ⌥⌘F"
    case "Sheets": zhHelp = "工作表"
    case "New Blank Sheet": zhHelp = "新建空白工作表 · ⌘T"
    case "Focus Branch": zhHelp = "仅显示分支 · ⌘;"
    case "Minimap": zhHelp = "小地图"
    case "Fit Map": zhHelp = "适应窗口 · ⌘0"
    case "Actual Size": zhHelp = "实际大小 · ⇧⌘0"
    case "Zoom Out": zhHelp = "缩小 · ⌘−"
    case "Zoom In": zhHelp = "放大 · ⌘+"
    default: zhHelp = nil
    }
    if localizedChinese {
        return zhHelp ?? title
    }
    switch title {
    case "Topic": return "Add Sibling Topic · Return"
    case "Subtopic": return "Add Child Subtopic · Tab"
    default: return title
    }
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
    @MainActor func mindMapPointingHand(_ enabled: Bool = true) -> some View {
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
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Environment(\.xmindEmbeddedWorkspace) private var embedded
    @State private var hovered = false

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        let displayTitle = workspaceLocalizedTitle(title, localizedChinese: zh)
        Button(action: action) {
            VStack(spacing: 2) {
                WorkspaceGlyph(name: glyph, size: 17)
                Text(displayTitle)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? surface.selection : surface.secondaryText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(minWidth: 42, minHeight: 38)
            .padding(.horizontal, MindMapTheme.Spacing.xxs)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(active ? surface.selection : surface.primaryText)
            .background(active ? surface.selectionSurface : hovered ? surface.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.toolbarItem, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.toolbarItem, style: .continuous))
        }
        .buttonStyle(WorkspacePressStyle())
        .disabled(!enabled)
        .onHover { hovered = $0 && enabled }
        .mindMapPointingHand(enabled)
        .onChange(of: enabled) { _, value in if !value { hovered = false } }
        .onDisappear { hovered = false }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: hovered)
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: active)
        .help(workspaceToolHelp(title, localizedChinese: zh, embedded: embedded))
        .accessibilityLabel(displayTitle)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

@MainActor struct WorkspaceCompactButton: View {
    var glyph: String
    var title: String
    var label: String? = nil
    var active = false
    var enabled = true
    var hitSize: CGFloat = MindMapTheme.Metrics.minimumHitTarget
    var iconSize: CGFloat = MindMapTheme.Metrics.opticalIcon
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Environment(\.xmindEmbeddedWorkspace) private var embedded
    @State private var hovered = false

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        let displayTitle = workspaceLocalizedTitle(title, localizedChinese: zh)
        Button(action: action) {
            Group {
                if let label {
                    HStack(spacing: 4) {
                        WorkspaceGlyph(name: glyph, size: iconSize)
                            .foregroundStyle(active ? surface.selection : surface.secondaryText)
                        Text(label)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? surface.selection : surface.primaryText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 7)
                    .frame(height: hitSize)
                } else {
                    WorkspaceGlyph(name: glyph, size: iconSize)
                        .frame(width: hitSize, height: hitSize)
                        .foregroundStyle(active ? surface.selection : surface.secondaryText)
                }
            }
            .background(active ? surface.selectionSurface : hovered ? surface.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.toolbarItem, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.toolbarItem, style: .continuous))
        }
        .buttonStyle(WorkspacePressStyle())
        .disabled(!enabled)
        .onHover { hovered = $0 && enabled }
        .mindMapPointingHand(enabled)
        .onChange(of: enabled) { _, value in if !value { hovered = false } }
        .onDisappear { hovered = false }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: hovered)
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: active)
        .help(workspaceToolHelp(title, localizedChinese: zh, embedded: embedded))
        .accessibilityLabel(displayTitle)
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
    @Environment(\.mindMapSurfacePalette) private var surface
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
            MindMapIcon(.chevronDown, size: 9)
                .foregroundStyle(active ? surface.selection : surface.secondaryText)
        }
        .padding(.horizontal, 8)
        .frame(height: height)
        .background(
            active ? surface.selectionSurface : (hovered ? surface.hoverFill : surface.controlFill),
            in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                .strokeBorder(active ? surface.selection.opacity(0.45) : surface.separator,
                              lineWidth: MindMapTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
        .onHover { hovered = $0 }
        .mindMapPointingHand()
        .onDisappear { hovered = false }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: hovered)
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: active)
    }
}

/// Surface-aware compact icon label for embedded toolbar overflow/action menus.
@MainActor struct WorkspaceCompactMenuLabel: View {
    var systemImage: String = "ellipsis.circle"
    var hitSize: CGFloat = 26
    var iconSize: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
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
                in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.toolbarItem, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.toolbarItem, style: .continuous))
            .onHover { hovered = $0 }
            .mindMapPointingHand()
            .onDisappear { hovered = false }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: hovered)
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
    @Environment(\.mindMapSurfacePalette) private var surface
    @State private var hovered = false

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                MindMapIcon(symbol, size: MindMapTheme.Metrics.opticalIcon)
                    .frame(width: MindMapTheme.Metrics.icon)
                    .accessibilityHidden(true)
                Text(title).font(MindMapTheme.Typography.control).lineLimit(1)
                    .foregroundStyle(selected ? surface.selection : surface.primaryText)
                Spacer(minLength: MindMapTheme.Spacing.xxs)
                if let shortcut {
                    Text(shortcut)
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(surface.secondaryText)
                        .accessibilityHidden(true)
                }
                if selected {
                    MindMapIcon(.check, size: 14)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .frame(height: MindMapTheme.Metrics.minimumHitTarget)
            .foregroundStyle(selected ? surface.selection : surface.primaryText)
            .background(hovered ? surface.hoverFill : selected ? surface.selectionSurface : .clear,
                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
        }
        .buttonStyle(WorkspacePressStyle())
        .disabled(!enabled)
        .onHover { hovered = $0 && enabled }
        .mindMapPointingHand(enabled)
        .onChange(of: enabled) { _, value in if !value { hovered = false } }
        .onDisappear { hovered = false }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: hovered)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
