import SwiftUI
import MarginCore

/// Offscreen access to the same popover content used by the interactive reader.
@MainActor
public enum ReaderPopoverSnapshotFactory {
    public static let supportedIDs = [
        "reader-pen-expanded-panel",
        "reader-color-panel",
        "reader-pen-tools-panel",
        "reader-reading-options",
        "reader-reading-options-panel",
        "reader-pen-toolbar",
        "reader-pen-collapsed-panel",
        "reader-pen-collapsed",
        "reader-pen-options-overview-panel",
        "reader-pen-options-brush-panel",
        "reader-pen-options-rules-panel",
        "reader-pen-options-dock-panel",
        "reader-dock-panel",
        "reader-more-tools-panel",
        "reader-pen-width-panel",
        "reader-highlighter-width-panel",
        "reader-excerpt-overflow-panel",
        "reader-page-jump-panel",
        "reader-secondary-page-jump-panel"
    ]

    public static func makeView(id: String, store: MarginWorkspaceStore) -> AnyView? {
        let surface: ReaderPenBoxSnapshotSurface
        switch id {
        case "reader-pen-expanded-panel", "reader-color-panel":
            surface = .palette
        case "reader-pen-tools-panel":
            surface = .toolOptions
        case "reader-reading-options", "reader-reading-options-panel":
            surface = .readingOptions
        case "reader-pen-toolbar":
            surface = .expanded
        case "reader-pen-collapsed-panel", "reader-pen-collapsed":
            surface = .collapsed
        case "reader-pen-options-overview-panel":
            surface = .optionsOverview
        case "reader-pen-options-brush-panel":
            surface = .optionsBrush
        case "reader-pen-options-rules-panel":
            surface = .optionsRules
        case "reader-pen-options-dock-panel":
            surface = .optionsDock
        case "reader-dock-panel":
            surface = .dockMenu
        case "reader-more-tools-panel":
            surface = .moreTools
        case "reader-pen-width-panel":
            surface = .penWidth
        case "reader-highlighter-width-panel":
            surface = .highlighterWidth
        case "reader-excerpt-overflow-panel":
            return FloatingExcerptActionBar.snapshotOverflowView(store: store)
        case "reader-page-jump-panel":
            return ReaderCoreSplitView.snapshotPageJumpView(store: store, secondary: false)
        case "reader-secondary-page-jump-panel":
            return ReaderCoreSplitView.snapshotPageJumpView(store: store, secondary: true)
        default:
            return nil
        }
        return AnyView(AnnotationToolbarCapsule.snapshotView(
            surface,
            store: store,
            session: ReaderAnnotationSessionController.shared
        ))
    }
}
