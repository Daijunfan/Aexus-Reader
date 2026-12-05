import SwiftUI
import AppKit
import XmindCore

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

    private var suppressMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: XmindTheme.Spacing.xs) {
                XmindIcon(.filter, size: 18)
                Text(selection?.title ?? "All structures")
                    .lineLimit(1)
                    .truncationMode(.tail)
                XmindIcon(.chevronDown, size: 12)
                    .rotationEffect(.degrees(presented ? 180 : 0))
            }
        }
        .buttonStyle(GalleryControlStyle(selected: presented || selection != nil, bordered: true))
        .help(selection?.title ?? "Filter by structure")
        .accessibilityLabel("Filter templates by structure")
        .accessibilityValue(selection?.title ?? "All structures")
        .accessibilityAddTraits(selection != nil ? .isSelected : [])
        .animation(XmindMotion.animation(XmindMotion.panel, reduceMotion: suppressMotion), value: presented)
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
                        Label { Text("All structures") } icon: {
                            XmindIcon(selection == nil ? .check : .grid, size: 18)
                        }
                    }
                    .buttonStyle(GalleryControlStyle(selected: selection == nil))
                    .accessibilityAddTraits(selection == nil ? .isSelected : [])
                    .accessibilityHint("Remove the structure filter")
                    Spacer(minLength: XmindTheme.Spacing.md)
                    Text("Choose a layout, or browse them all.")
                        .font(XmindTheme.Typography.caption)
                        .foregroundStyle(XmindTheme.secondaryText)
                }
                .padding(XmindTheme.Spacing.md)
            }
            .background(XmindTheme.panel)
            .tint(XmindTheme.accent)
            .accentColor(XmindTheme.accent)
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
