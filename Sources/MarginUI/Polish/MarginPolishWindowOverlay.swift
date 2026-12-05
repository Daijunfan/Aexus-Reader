import SwiftUI
import AppKit
import MarginCore

// MARK: - Collapsed Toolbar State Propagation

/// A workspace reports its local toolbar state to the root chrome with this preference.
/// Environment values alone cannot propagate from a workspace to its parent's overlay.
public struct MN4ToolbarCollapsedPreferenceKey: PreferenceKey {
    public static let defaultValue: Bool = false

    public static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct MN4ToolbarCollapsedEnvironmentKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    var mn4ToolbarCollapsedToPill: Bool {
        get { self[MN4ToolbarCollapsedEnvironmentKey.self] }
        set { self[MN4ToolbarCollapsedEnvironmentKey.self] = newValue }
    }
}

// MARK: - Unified Root Window Polish Chrome Overlay (`Toast` + `Recall Mode Pill` + Env-Gated `120Hz Telemetry HUD`)

public struct MarginPolishChromeOverlay: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject public var toastCenter: MarginToastCenter
    public var showTelemetryPill: Bool
    public var isToolbarCollapsedToPill: Bool

    @Environment(\.mn4ToolbarCollapsedToPill) private var envToolbarCollapsedToPill
    @Environment(\.mn4WindowIsFullScreen) private var isWindowFullScreen

    @MainActor
    public init(
        store: MarginWorkspaceStore,
        toastCenter: MarginToastCenter? = nil,
        showTelemetryPill: Bool = false,
        isToolbarCollapsedToPill: Bool = false
    ) {
        self.store = store
        self.toastCenter = toastCenter ?? .shared
        self.showTelemetryPill = showTelemetryPill
        self.isToolbarCollapsedToPill = isToolbarCollapsedToPill
    }

    private var isPerfVisible: Bool {
        showTelemetryPill || ProcessInfo.processInfo.environment["AEXUS_MARGIN_PERF_HUD"] == "1"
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
        max(0, MarginTokens.topToolbarHeight - (isWindowFullScreen ? 24 : 0))
    }

    private var recallPillTopInset: CGFloat {
        switch store.activeRoute {
        case .documentReader:
            return expandedToolbarInset + MarginTokens.docTabBarHeight + MarginTokens.Spacing.md
        case .studySet:
            let subbarInset: CGFloat
            switch store.activeStudySet?.viewMode ?? .splitDocAndMindMap {
            case .splitDocAndMindMap, .docOnly, .splitDocAndOutline:
                subbarInset = MarginTokens.docTabBarHeight
            case .mindMapOnly, .outlineOnly, .reviewMode:
                subbarInset = MarginTokens.mindMapSubToolbarHeight
            }

            if effectiveToolbarCollapsed {
                // The study split stage retains title-bar clearance in a window.
                let stageTopInset = isWindowFullScreen ? 0 : MarginTokens.topToolbarHeight
                let collapsedCapsuleClearance = MarginTokens.floatingToolCapsuleHeight + MarginTokens.Spacing.xs
                return max(stageTopInset + subbarInset, collapsedCapsuleClearance) + MarginTokens.Spacing.md
            }
            return expandedToolbarInset + subbarInset + MarginTokens.Spacing.md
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
                        MarginRecallModeFloatingPillView(store: store)
                            .padding(.top, recallPillTopInset)
                            .padding(.trailing, MarginTokens.Spacing.lg + 2)
                    }
                    Spacer()
                }
            }

            // Strictly gated behind explicit `AEXUS_MARGIN_PERF_HUD=1` so zero debug badges pollute MN4 UI
            if isPerfVisible {
                VStack {
                    Spacer()
                    HStack {
                        MarginPerfHUDView(
                            palette: palette,
                            telemetry: .shared,
                            visibleNodeCount: store.visibleMindMapNodeCount,
                            pageCount: store.activeDocument?.pageCount ?? 0
                        )
                        .padding(.leading, MarginTokens.Spacing.lg + 2)
                        .padding(.bottom, MarginTokens.libraryTopBarHeight)
                        Spacer()
                    }
                }
            }

            // Sleek MN4 Dark Translucent Toast Capsule
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    MarginToastOverlayView(store: store, center: toastCenter)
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
        store: MarginWorkspaceStore,
        showTelemetryPill: Bool = false,
        isToolbarCollapsedToPill: Bool = false
    ) -> some View {
        overlayPreferenceValue(MN4ToolbarCollapsedPreferenceKey.self) { reportedCollapsed in
            MarginPolishChromeOverlay(
                store: store,
                showTelemetryPill: showTelemetryPill,
                isToolbarCollapsedToPill: isToolbarCollapsedToPill || reportedCollapsed
            )
        }
    }
}
