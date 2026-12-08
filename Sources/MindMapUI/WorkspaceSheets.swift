import SwiftUI
import AppKit

/// Sheet-local interaction state keeps pointer feedback out of the workspace's
/// document tree. The parent owns selection, renaming and every document change.
@MainActor
struct WorkspaceSheetTab: View {
    let id: UUID
    let title: String
    let selected: Bool
    let isRenaming: Bool
    @Binding var renameDraft: String
    let canMoveLeft: Bool
    let canMoveRight: Bool
    let canDelete: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void
    let onDuplicate: () -> Void
    let onNewSheetFromBranch: (() -> Void)?
    let onMoveLeft: () -> Void
    let onMoveRight: () -> Void
    let onDelete: () -> Void
    let onDrop: ([String]) -> Bool
    let maxTabWidth: CGFloat

    @State private var hovered = false
    @State private var isDropTarget = false
    @FocusState private var renameFocused: Bool
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh

    init(
        id: UUID,
        title: String,
        selected: Bool,
        isRenaming: Bool,
        renameDraft: Binding<String>,
        canMoveLeft: Bool,
        canMoveRight: Bool,
        canDelete: Bool,
        maxTabWidth: CGFloat = 240,
        onSelect: @escaping () -> Void,
        onRename: @escaping () -> Void,
        onCommitRename: @escaping () -> Void,
        onCancelRename: @escaping () -> Void,
        onDuplicate: @escaping () -> Void,
        onNewSheetFromBranch: (() -> Void)? = nil,
        onMoveLeft: @escaping () -> Void,
        onMoveRight: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onDrop: @escaping ([String]) -> Bool
    ) {
        self.id = id
        self.title = title
        self.selected = selected
        self.isRenaming = isRenaming
        self._renameDraft = renameDraft
        self.canMoveLeft = canMoveLeft
        self.canMoveRight = canMoveRight
        self.canDelete = canDelete
        self.maxTabWidth = maxTabWidth
        self.onSelect = onSelect
        self.onRename = onRename
        self.onCommitRename = onCommitRename
        self.onCancelRename = onCancelRename
        self.onDuplicate = onDuplicate
        self.onNewSheetFromBranch = onNewSheetFromBranch
        self.onMoveLeft = onMoveLeft
        self.onMoveRight = onMoveRight
        self.onDelete = onDelete
        self.onDrop = onDrop
    }

    private var displayTitle: String {
        title.isEmpty ? (zh ? "未命名工作表" : "Untitled Sheet") : title
    }

    private var tabShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
    }

    private var backgroundColor: Color {
        if isDropTarget { return surface.selectionSurface }
        if selected || isRenaming { return surface.activeTab }
        return hovered ? surface.hoverFill : .clear
    }

    private var borderColor: Color {
        if isDropTarget || isRenaming { return surface.selection }
        return selected ? surface.activeTabBorder : .clear
    }

    private var hoverAnimation: Animation? {
        let quiet = reduceMotion || snapshotRecorder != nil ||
            NSApp?.activationPolicy() == .prohibited
        return MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quiet)
    }

    var body: some View {
        Group {
            if isRenaming {
                renameField
            } else {
                selectionButton
            }
        }
        .background(backgroundColor, in: tabShape)
        .overlay {
            tabShape
                .strokeBorder(borderColor, lineWidth: isDropTarget || isRenaming
                    ? MindMapTheme.Stroke.border : MindMapTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onHover { hovered = $0 && !isRenaming }
        .animation(hoverAnimation, value: hovered)
        .animation(hoverAnimation, value: selected)
        .animation(hoverAnimation, value: isDropTarget)
        .onChange(of: isRenaming) { _, renaming in
            hovered = false
            isDropTarget = false
            if !renaming { renameFocused = false }
        }
        .onChange(of: renameFocused) { wasFocused, focused in
            if wasFocused && !focused && isRenaming {
                onCommitRename()
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(id)
        .snapshotGeometry("footer.sheet." + id.uuidString)
    }

    private var selectionButton: some View {
        HStack(spacing: 0) {
            Button(action: onSelect) {
                Text(displayTitle)
                    .font(MindMapTheme.Typography.control.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, MindMapTheme.Spacing.md)
                    .padding(.trailing, MindMapTheme.Spacing.xxs)
                    .frame(minWidth: 54, maxWidth: max(154, maxTabWidth - 26), alignment: .leading)
                    .frame(height: 30)
                    .foregroundStyle(selected ? surface.primaryText : surface.secondaryText)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MindMapPressStyle())
            .mindMapPointingHand()
            .contextMenu { sheetActions }
            .simultaneousGesture(TapGesture(count: 2).onEnded { onRename() })
            .draggable(id.uuidString)
            .dropDestination(
                for: String.self,
                action: { values, _ in
                    defer { isDropTarget = false }
                    return onDrop(values)
                },
                isTargeted: { isDropTarget = $0 }
            )
            .accessibilityLabel(displayTitle)
            .accessibilityHint(zh ? "双击重命名，拖拽可调整顺序。" : "Double-click to rename. Drag to reorder.")
            .help(displayTitle)

            // Keep the menu outside the selection button so opening it never
            // switches sheets or competes with the double-click rename gesture.
            Menu { sheetActions } label: {
                // Neutral secondary chevron — never tinted red/coral.
                MindMapIcon(.chevronDown, size: 10)
                    .foregroundStyle(surface.secondaryText)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .tint(surface.secondaryText)
            .frame(width: 24, height: 30)
            .contentShape(Rectangle())
            .mindMapPointingHand()
            .padding(.trailing, 2)
            .accessibilityLabel(zh ? "\(displayTitle) 的操作" : "Actions for " + displayTitle)
            .accessibilityIdentifier("footer.sheet.menu." + id.uuidString)
            .snapshotGeometry("footer.sheet.menu." + id.uuidString)
            .help(zh ? "工作表操作" : "Sheet actions")
        }
        .frame(minWidth: 80, maxWidth: maxTabWidth)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var sheetActions: some View {
        Button(zh ? "重命名" : "Rename", action: onRename)
        Button(zh ? "复制副本" : "Duplicate", action: onDuplicate)
        if let onNewSheetFromBranch {
            Button(zh ? "从选中分支新建工作表" : "New Sheet from Selected Branch", action: onNewSheetFromBranch)
        }
        Divider()
        Button(zh ? "向左移动" : "Move Left", action: onMoveLeft).disabled(!canMoveLeft)
        Button(zh ? "向右移动" : "Move Right", action: onMoveRight).disabled(!canMoveRight)
        Divider()
        Button(zh ? "删除" : "Delete", role: .destructive, action: onDelete).disabled(!canDelete)
    }

    private var renameField: some View {
        TextField(zh ? "工作表名称" : "Sheet name", text: $renameDraft)
            .textFieldStyle(.plain)
            .font(MindMapTheme.Typography.control.weight(.semibold))
            .foregroundStyle(surface.primaryText)
            .lineLimit(1)
            .focused($renameFocused)
            .padding(.horizontal, MindMapTheme.Spacing.md)
            .frame(minWidth: 80, maxWidth: maxTabWidth)
            .frame(height: 30)
            .onAppear { renameFocused = true }
            .onSubmit { onCommitRename() }
            .onExitCommand {
                // Candidate cancellation belongs to the native input method.
                // The parent also validates composition before committing a draft.
                let host = WorkspaceInputCommit.explicitWindowContext?.window
                guard WorkspaceInputCommit.activeTextEditor(in: host)?.hasMarkedText() != true else {
                    return
                }
                onCancelRename()
            }
            .accessibilityLabel(zh ? "工作表名称" : "Sheet name")
            .accessibilityHint(zh ? "按回车确认重命名，按 Esc 取消。" : "Press Return to rename, or Escape to cancel.")
            .help(zh ? "重命名工作表" : "Rename sheet")
    }
}
