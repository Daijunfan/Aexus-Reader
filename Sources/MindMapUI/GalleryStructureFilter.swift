import SwiftUI
import AppKit
import MindMapCore

/// AppKit menus flatten complex SwiftUI labels. A real control keeps the vector
/// affordance visible and reuses the shared, geometry-backed structure browser.
@MainActor
struct GalleryStructureFilter: View {
    @Binding var selection: Skeleton?
    let palette: ThemePalette
    @State private var presented = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh

    private var suppressMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.filter, size: 18)
                Text(selection?.title ?? (zh ? "全部结构" : "All structures"))
                    .lineLimit(1)
                    .truncationMode(.tail)
                MindMapIcon(.chevronDown, size: 12)
                    .rotationEffect(.degrees(presented ? 180 : 0))
            }
        }
        .buttonStyle(GalleryControlStyle(selected: presented || selection != nil, bordered: true))
        .help(selection?.title ?? (zh ? "按结构筛选" : "Filter by structure"))
        .accessibilityLabel(zh ? "按结构筛选模板" : "Filter templates by structure")
        .accessibilityValue(selection?.title ?? (zh ? "全部结构" : "All structures"))
        .accessibilityAddTraits(selection != nil ? .isSelected : [])
        .animation(MindMapMotion.animation(MindMapMotion.panel, reduceMotion: suppressMotion), value: presented)
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled { presented = false }
        }
        .onDisappear { presented = false }
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                InspectorStructureGallery(
                    selected: selection, palette: palette,
                    onSelect: { value in
                        selection = value
                        presented = false
                    },
                    onClose: { presented = false },
                    showsUndoHint: false
                )
                GalleryHairline()
                HStack {
                    Button {
                        selection = nil
                        presented = false
                    } label: {
                        Label { Text(zh ? "全部结构" : "All structures") } icon: {
                            MindMapIcon(selection == nil ? .check : .grid, size: 18)
                        }
                    }
                    .buttonStyle(GalleryControlStyle(selected: selection == nil))
                    .accessibilityAddTraits(selection == nil ? .isSelected : [])
                    .accessibilityHint(zh ? "移除结构筛选" : "Remove the structure filter")
                    Spacer(minLength: MindMapTheme.Spacing.md)
                    Text(zh ? "选择一个结构，或浏览全部模板。" : "Choose a layout, or browse them all.")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                }
                .padding(MindMapTheme.Spacing.md)
            }
            .background(MindMapTheme.panel)
            .tint(MindMapTheme.accent)
            .accentColor(MindMapTheme.accent)
            // The footer is outside InspectorStructureGallery's escape scope.
            .onExitCommand { presented = false }
            .transaction { transaction in
                if suppressMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
        }
        .transaction { transaction in
            if suppressMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }
}
