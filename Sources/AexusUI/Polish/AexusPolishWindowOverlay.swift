import SwiftUI
import AppKit
import AexusCore

// MARK: - Collapsed Toolbar State Propagation

/// A workspace reports its local toolbar state to the root chrome with this preference.
/// Environment values alone cannot propagate from a workspace to its parent's overlay.
public struct ReaderToolbarCollapsedPreferenceKey: PreferenceKey {
    public static let defaultValue: Bool = false

    public static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct ReaderToolbarCollapsedEnvironmentKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    var readerToolbarCollapsedToPill: Bool {
        get { self[ReaderToolbarCollapsedEnvironmentKey.self] }
        set { self[ReaderToolbarCollapsedEnvironmentKey.self] = newValue }
    }
}

// MARK: - Unified Root Window Polish Chrome Overlay (`Toast` + `Recall Mode Pill` + Env-Gated `120Hz Telemetry HUD`)

public struct AexusPolishChromeOverlay: View {
    @ObservedObject public var store: AexusWorkspaceStore
    @ObservedObject public var toastCenter: AexusToastCenter
    public var showTelemetryPill: Bool
    public var isToolbarCollapsedToPill: Bool

    @Environment(\.readerToolbarCollapsedToPill) private var envToolbarCollapsedToPill
    @Environment(\.readerWindowIsFullScreen) private var isWindowFullScreen

    @MainActor
    public init(
        store: AexusWorkspaceStore,
        toastCenter: AexusToastCenter? = nil,
        showTelemetryPill: Bool = false,
        isToolbarCollapsedToPill: Bool = false
    ) {
        self.store = store
        self.toastCenter = toastCenter ?? .shared
        self.showTelemetryPill = showTelemetryPill
        self.isToolbarCollapsedToPill = isToolbarCollapsedToPill
    }

    private var isPerfVisible: Bool {
        showTelemetryPill || ProcessInfo.processInfo.environment["AEXUS_READER_PERF_HUD"] == "1"
    }

    private var effectiveToolbarCollapsed: Bool {
        isToolbarCollapsedToPill || envToolbarCollapsedToPill
    }

    private var showsRecallPill: Bool {
        guard store.recallMaskEnabled else { return false }
        switch store.activeRoute {
        case .documentReader, .studySet:
            // Recall also masks map cards and outlines when no reader pane is visible.
            return true
        case .library, .reviewDeck:
            return false
        }
    }

    /// Both workspace toolbars reserve a 24pt native title rail outside full screen.
    private var expandedToolbarInset: CGFloat {
        max(0, AexusTokens.topToolbarHeight - (isWindowFullScreen ? 24 : 0))
    }

    private var recallPillTopInset: CGFloat {
        switch store.activeRoute {
        case .documentReader:
            return expandedToolbarInset + AexusTokens.docTabBarHeight + AexusTokens.Spacing.md
        case .studySet:
            let subbarInset: CGFloat
            switch store.activeStudySet?.viewMode ?? .splitDocAndMindMap {
            case .splitDocAndMindMap, .docOnly, .splitDocAndOutline:
                subbarInset = AexusTokens.docTabBarHeight
            case .mindMapOnly, .outlineOnly, .reviewMode:
                subbarInset = AexusTokens.mindMapSubToolbarHeight
            }

            if effectiveToolbarCollapsed {
                // The study split stage retains title-bar clearance in a window.
                let stageTopInset = isWindowFullScreen ? 0 : AexusTokens.topToolbarHeight
                let collapsedCapsuleClearance = AexusTokens.floatingToolCapsuleHeight + AexusTokens.Spacing.xs
                return max(stageTopInset + subbarInset, collapsedCapsuleClearance) + AexusTokens.Spacing.md
            }
            return expandedToolbarInset + subbarInset + AexusTokens.Spacing.md
        case .library, .reviewDeck:
            return 0
        }
    }

    public var body: some View {
        let palette = store.palette

        ZStack {
            // Reader and study share recall; library and independent review never show this pill.
            if showsRecallPill {
                VStack {
                    HStack {
                        Spacer()
                        AexusRecallModeFloatingPillView(store: store)
                            .padding(.top, recallPillTopInset)
                            .padding(.trailing, AexusTokens.Spacing.lg + 2)
                    }
                    Spacer()
                }
            }

            // Strictly gated behind explicit `AEXUS_READER_PERF_HUD=1` so zero debug badges pollute UI
            if isPerfVisible {
                VStack {
                    Spacer()
                    HStack {
                        AexusPerfHUDView(
                            palette: palette,
                            telemetry: .shared,
                            visibleNodeCount: store.visibleMindMapNodeCount,
                            pageCount: store.activeDocument?.pageCount ?? 0
                        )
                        .padding(.leading, AexusTokens.Spacing.lg + 2)
                        .padding(.bottom, AexusTokens.libraryTopBarHeight)
                        Spacer()
                    }
                }
            }

            // Sleek Dark Translucent Toast Capsule
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    AexusToastOverlayView(store: store, center: toastCenter)
                    Spacer()
                }
            }
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .allowsHitTesting(true)
    }
}

public extension View {
    /// Attaches unified 120Hz Toast stack and Recall Mode indicator to any workspace or root window.
    func marginPolishChrome(
        store: AexusWorkspaceStore,
        showTelemetryPill: Bool = false,
        isToolbarCollapsedToPill: Bool = false
    ) -> some View {
        overlayPreferenceValue(ReaderToolbarCollapsedPreferenceKey.self) { reportedCollapsed in
            AexusPolishChromeOverlay(
                store: store,
                showTelemetryPill: showTelemetryPill,
                isToolbarCollapsedToPill: isToolbarCollapsedToPill || reportedCollapsed
            )
        }
    }
}
