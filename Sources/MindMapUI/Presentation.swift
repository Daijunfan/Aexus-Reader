import SwiftUI
import AppKit
import Combine
import MindMapCore
import MindMapCanvas

/// Distraction-free Zen canvas and native mind-map Slide-Deck Pitch presentation.
@MainActor
public struct PresentationView: View {
    @ObservedObject private var store: MindStore
    private let zen: Bool
    private let initialPitchStep: Int
    private let close: () -> Void

    @State private var scene: PitchScene?
    @State private var sceneSource: PitchSceneKey?
    @State private var sceneTheme: PitchDeckTheme?
    @State private var sceneLocalizedChinese = false
    // Keep the host reference here; only the compact controls observe history.
    @State private var input = PresentationInputState()
    @State private var slide = 0
    @State private var navigationDirection = 1
    @State private var presenterView = false
    @State private var showNavigator = false

    // Slide-deck Pitch configuration
    @State private var deckTheme: PitchDeckTheme = .darkStudio
    @State private var aspectRatio: PitchAspectRatio = .ratio16x9
    @State private var slideLayoutOverrides: [UUID: PitchSlideLayout] = [:]
    @State private var focusMode: PitchFocus = .branch
    @State private var spotlight = true
    @State private var laserPointer = false
    @State private var blackout = false
    @State private var elapsed: TimeInterval = 0
    @State private var started: Date?
    @State private var navigatorQuery = ""
    @State private var sheetPickerPresented = false
    @State private var optionsPresented = false
    @State private var pitchChromeVisible = true
    @State private var pitchHoveringControls = false
    @State private var pitchHideTask: Task<Void, Never>?

    // Zen Mode state
    private enum ZenTimerMode: String, CaseIterable {
        case stopwatch, pomodoro
    }
    private static let pomodoroDuration: TimeInterval = 25 * 60
    @State private var zenToolbar = false
    @State private var zenTimerMode: ZenTimerMode = .stopwatch
    @State private var zenTimerVisible = true
    @State private var zenElapsed: TimeInterval = 0
    @State private var zenStarted: Date?
    @State private var zenChromeVisible = true
    @State private var zenHoveringChrome = false
    @State private var zenHideTask: Task<Void, Never>?
    @State private var zenDarkAppearance: Bool? = nil
    @State private var savedWindowAppearance: NSAppearance? = nil
    @State private var didOverrideWindowAppearance = false
    @State private var appearanceWindow: NSWindow? = nil
    @State private var zenFocusToken = 0

    @FocusState private var keyboardFocus: Bool
    @FocusState private var navigatorSearchFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.pitchMotionCapture) private var pitchMotionCapture
    @Environment(\.mindMapLocalizedChinese) private var zh

    private var interactivePresentation: Bool {
        snapshotRecorder == nil && NSApp?.activationPolicy() != .prohibited
    }

    private var motionEnabled: Bool {
        !reduceMotion && interactivePresentation && pitchMotionCapture == nil && scenePhase == .active
    }

    private var clockUpdatesEnabled: Bool {
        interactivePresentation && scenePhase == .active
    }

    private var sceneKey: PitchSceneKey {
        PitchSceneKey(store: ObjectIdentifier(store), sheet: store.sheet.id, revision: store.revision)
    }

    private var zenStats: (topics: Int, words: Int) {
        let all = store.sheet.allTopics
        let words = all.reduce(0) { total, topic in
            let titleWords = topic.displayTitle.split { $0.isWhitespace || $0.isNewline }.count
            let noteWords = topic.notes.split { $0.isWhitespace || $0.isNewline }.count
            return total + titleWords + noteWords
        }
        return (all.count, words)
    }

    public init(store: MindStore, zen: Bool, initialPitchStep: Int = 0,
                initialNavigator: Bool = false, initialNotes: Bool = false,
                close: @escaping () -> Void) {
        self.store = store
        self.zen = zen
        self.initialPitchStep = initialPitchStep
        self.close = close
        _showNavigator = State(initialValue: initialNavigator)
        _presenterView = State(initialValue: initialNotes)
    }

    public var body: some View {
        presentationRoot
            .onChange(of: showNavigator) { _, _ in restorePitchFocus() }
            .onChange(of: sheetPickerPresented) { _, _ in restorePitchFocus() }
            .onChange(of: optionsPresented) { _, _ in restorePitchFocus() }
            .onChange(of: blackout) { _, _ in restorePitchFocus() }
            .onChange(of: presenterView) { _, _ in restorePitchFocus() }
            .onChange(of: deckTheme) { _, _ in
                if !zen {
                    rebuild(preserveSelection: true)
                    restorePitchFocus()
                }
            }
            .onChange(of: zh) { _, _ in
                if !zen {
                    rebuild(preserveSelection: true)
                }
            }
            .onChange(of: aspectRatio) { _, _ in restorePitchFocus() }
            .onChange(of: sceneKey) { previous, next in
                guard !zen else { return }
                let sameSheet = previous.store == next.store && previous.sheet == next.sheet
                if !sameSheet {
                    navigatorQuery = ""
                    blackout = false
                    slideLayoutOverrides.removeAll()
                }
                rebuild(preserveSelection: sameSheet)
            }
            .onChange(of: store.selection) { _, _ in
                if !zen { synchronizeSlideWithSelection() }
            }
    }

    private var presentationRoot: some View {
        Group {
            if zen {
                zenBody
            } else {
                pitchBody
                    .focusable()
                    .focusEffectDisabled()
                    .focused($keyboardFocus)
                    .onKeyPress { press in
                        guard !navigatorSearchFocused, !sheetPickerPresented, !optionsPresented,
                              press.modifiers.isDisjoint(with: [.command, .control, .option]) else {
                            return .ignored
                        }
                        switch press.key {
                        case .rightArrow, .downArrow, .space, .return:
                            advance(1)
                        case .leftArrow, .upArrow:
                            advance(-1)
                        case .home:
                            go(to: 0)
                        case .end:
                            goToLastStep()
                        case .escape:
                            guard press.modifiers.isEmpty,
                                  let window = WorkspaceInputCommit.hostWindow(store: store) else {
                                return .ignored
                            }
                            return PresentationEscapeRouting.dismiss(in: window, store: store)
                                ? .handled : .ignored
                        default:
                            switch press.characters.lowercased() {
                            case "p": if press.phase == .down { presenterView.toggle(); revealPitchChrome() }
                            case "b": if press.phase == .down { blackout.toggle() }
                            case "n": if press.phase == .down { presenterView.toggle(); revealPitchChrome() }
                            case "g": if press.phase == .down { toggleNavigator() }
                            case "f": if press.phase == .down { focusMode = focusMode.next }
                            case "l": if press.phase == .down { laserPointer.toggle() }
                            default: return .ignored
                            }
                        }
                        return .handled
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(zen ? MindMapTheme.canvas : deckTheme.stageBackdrop)
        .tint(MindMapTheme.selection)
        .accentColor(MindMapTheme.selection)
        .foregroundStyle(MindMapTheme.primaryText)
        .background {
            PresentationInputHost(store: store, input: input)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            PresentationEscapeObserver(store: store, onDismiss: { dismissPresentationLayer() })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .transaction { transaction in
            if !motionEnabled {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .onAppear {
            if zen {
                zenChromeVisible = true
                if snapshotRecorder != nil {
                    zenTimerVisible = true
                } else {
                    scheduleZenAutoHide()
                }
            } else {
                if scene == nil {
                    rebuild(preserveSelection: false)
                    go(to: initialPitchStep, committingInput: false)
                    if interactivePresentation { started = Date() }
                }
                pitchChromeVisible = true
                schedulePitchAutoHide()
                keyboardFocus = !showNavigator
                navigatorSearchFocused = showNavigator
            }
        }
        .onDisappear {
            pauseTimer()
            pauseZenTimer()
            zenHideTask?.cancel()
            pitchHideTask?.cancel()
            restoreZenWindowAppearance()
        }
        .onChange(of: zen) { _, isZen in
            if isZen {
                pauseTimer()
                pitchHideTask?.cancel()
                keyboardFocus = false
                navigatorSearchFocused = false
                zenChromeVisible = true
                zenFocusToken += 1
                scheduleZenAutoHide()
            } else {
                pauseZenTimer()
                zenHideTask?.cancel()
                restoreZenWindowAppearance()
                rebuild(preserveSelection: false)
                if started == nil, interactivePresentation { started = Date() }
                blackout = false
                pitchChromeVisible = true
                schedulePitchAutoHide()
                keyboardFocus = !showNavigator
                navigatorSearchFocused = showNavigator
            }
        }
        .onChange(of: store.editingID) { _, editingID in
            if zen && editingID != nil && interactivePresentation && !zenHoveringChrome {
                zenHideTask?.cancel()
                withAnimation(motionEnabled ? MindMapMotion.fade : nil) {
                    zenChromeVisible = false
                }
            }
        }
    }

    // MARK: - Zen Mode (Full-Bleed Canvas + Auto-Hide Floating Top-Right Pill)

    private var zoomLabel: String {
        let zoom = CanvasZoom.clamped(store.zoom)
        return zoom < 0.01 ? String(format: "%.1f%%", zoom * 100)
            : "\(Int((zoom * 100).rounded()))%"
    }

    private var shouldShowZenChrome: Bool {
        !interactivePresentation || zenChromeVisible || zenHoveringChrome
    }

    private func revealZenChrome() {
        zenHideTask?.cancel()
        if !zenChromeVisible {
            withAnimation(motionEnabled ? MindMapMotion.fade : nil) {
                zenChromeVisible = true
            }
        }
        scheduleZenAutoHide()
    }

    private func scheduleZenAutoHide() {
        zenHideTask?.cancel()
        guard interactivePresentation, !zenHoveringChrome else { return }
        zenHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, !zenHoveringChrome else { return }
            withAnimation(motionEnabled ? MindMapMotion.fade : nil) {
                zenChromeVisible = false
            }
        }
    }

    private var zenBody: some View {
        let stats = zenStats
        return ZStack(alignment: .top) {
            ZenMap(store: store, focusToken: zenFocusToken)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .snapshotGeometry("zen.canvas")

            // Top edge hover sensor reveals the auto-hidden Zen pill smoothly.
            Color.clear
                .frame(height: 76)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .allowsHitTesting(!shouldShowZenChrome)
                .onHover { hovering in
                    if hovering { revealZenChrome() }
                }

            // Floating Top-Right Zen Pill (Timer + Live Stats + Appearance + Fullscreen + Exit)
            HStack(alignment: .center, spacing: MindMapTheme.Spacing.md) {
                Spacer(minLength: 0)

                HStack(spacing: MindMapTheme.Spacing.xs) {
                    // Live Topic & Word Counter
                    HStack(spacing: 5) {
                        MindMapIcon(.zen, size: 14)
                            .foregroundStyle(MindMapTheme.secondaryText)
                        Text(zh ? "\(stats.topics) 个主题 · \(stats.words) 字" : "\(stats.topics) topic\(stats.topics == 1 ? "" : "s") · \(stats.words) word\(stats.words == 1 ? "" : "s")")
                            .font(MindMapTheme.Typography.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.leading, MindMapTheme.Spacing.sm)
                    .padding(.trailing, MindMapTheme.Spacing.xxs)

                    PresentationControlDivider()

                    // Focus Timer (Stopwatch + 25:00 Pomodoro)
                    zenTimerControls
                        .snapshotGeometry("zen.clock")

                    PresentationControlDivider()

                    // Quick Appearance Toggle (Light / Dark)
                    PresentationIconButton(
                        "Toggle Light / Dark appearance",
                        icon: .palette,
                        selected: zenDarkAppearance != nil
                    ) {
                        toggleZenAppearance()
                    }

                    // Bottom editing dock toggle
                    PresentationIconButton(
                        zenToolbar ? "Hide quick toolbar" : "Show quick toolbar",
                        icon: zenToolbar ? .eyeOff : .eye,
                        selected: zenToolbar
                    ) {
                        zenToolbar.toggle()
                    }

                    // macOS Native Fullscreen Toggle
                    PresentationIconButton(
                        "Toggle Fullscreen",
                        icon: .fit
                    ) {
                        toggleWindowFullscreen()
                    }

                    PresentationControlDivider()

                    PresentationZenExitButton {
                        restoreZenWindowAppearance()
                        close()
                    }
                        .accessibilityIdentifier("zen.close")
                        .snapshotGeometry("zen.close")
                }
                .padding(.horizontal, MindMapTheme.Spacing.xs)
                .padding(.vertical, MindMapTheme.Spacing.xxs)
                .frame(height: 42)
                .modifier(PresentationSurface(pill: true))
                .onHover { hovering in
                    zenHoveringChrome = hovering
                    if hovering {
                        zenHideTask?.cancel()
                        zenChromeVisible = true
                    } else {
                        scheduleZenAutoHide()
                    }
                }
            }
            .padding(MindMapTheme.Spacing.lg)
            .opacity(shouldShowZenChrome ? 1 : 0)
            .allowsHitTesting(shouldShowZenChrome)
            .animation(motionEnabled ? MindMapMotion.fade : nil, value: shouldShowZenChrome)

            // Optional floating bottom editing dock
            VStack {
                Spacer()
                if zenToolbar && shouldShowZenChrome {
                    zenEditingControls
                        .snapshotGeometry("zen.controls")
                        .padding(.bottom, MindMapTheme.Spacing.xxl)
                        .transition(motionEnabled
                                    ? .move(edge: .bottom).combined(with: .opacity) : .opacity)
                        .onHover { hovering in
                            zenHoveringChrome = hovering
                            if hovering {
                                zenHideTask?.cancel()
                                zenChromeVisible = true
                            } else {
                                scheduleZenAutoHide()
                            }
                        }
                }
            }
            .animation(motionEnabled ? MindMapMotion.panel : nil, value: zenToolbar)
        }
    }

    private func toggleZenAppearance() {
        let currentlyDark = zenDarkAppearance ?? (colorScheme == .dark)
        let nextDark = !currentlyDark
        zenDarkAppearance = nextDark
        if let window = WorkspaceInputCommit.hostWindow(store: store) ?? NSApp.keyWindow {
            if !didOverrideWindowAppearance {
                savedWindowAppearance = window.appearance
                appearanceWindow = window
                didOverrideWindowAppearance = true
            }
            window.appearance = NSAppearance(named: nextDark ? .darkAqua : .aqua)
        }
        zenFocusToken += 1
    }

    private func restoreZenWindowAppearance() {
        guard didOverrideWindowAppearance else { return }
        if let window = appearanceWindow ?? WorkspaceInputCommit.hostWindow(store: store) ?? NSApp.keyWindow {
            window.appearance = savedWindowAppearance
        }
        didOverrideWindowAppearance = false
        savedWindowAppearance = nil
        appearanceWindow = nil
        zenDarkAppearance = nil
    }

    private func toggleWindowFullscreen() {
        let window = WorkspaceInputCommit.hostWindow(store: store) ?? NSApp.keyWindow
        window?.toggleFullScreen(nil)
    }

    private var zenEditingControls: some View {
        HStack(spacing: MindMapTheme.Spacing.xs) {
            PresentationZenDocumentControls(store: store, input: input)

            PresentationControlDivider()

            HStack(spacing: MindMapTheme.Spacing.xxs) {
                PresentationIconButton("Zoom out — ⌘−", icon: .minus) {
                    CanvasZoom.perform(.zoomOut, in: store)
                }
                .disabled(store.zoom <= (CanvasZoom.stops.first ?? CanvasZoom.minimumScale))

                Button {
                    CanvasZoom.perform(.actualSize, in: store)
                } label: {
                    Text(zoomLabel)
                        .font(MindMapTheme.Typography.control.weight(.medium).monospacedDigit())
                        .frame(minWidth: 52, minHeight: MindMapTheme.Metrics.minimumHitTarget)
                }
                .buttonStyle(PresentationControlStyle())
                .help(zh ? "实际大小 — ⇧⌘0" : "Actual size — ⇧⌘0")
                .accessibilityLabel(zh ? "实际大小" : "Actual size")
                .accessibilityValue(zoomLabel)

                PresentationIconButton(zh ? "放大 — ⌘+" : "Zoom in — ⌘+", icon: .plus) {
                    CanvasZoom.perform(.zoomIn, in: store)
                }
                .disabled(store.zoom >= CanvasZoom.maximumScale)
            }

            PresentationControlDivider()

            PresentationIconButton(zh ? "适应全图 — ⌘0" : "Fit whole map — ⌘0", icon: .fit) {
                CanvasZoom.perform(.fit, in: store)
            }
        }
        .padding(MindMapTheme.Spacing.sm)
        .modifier(PresentationSurface(pill: true))
    }

    private var zenTimerControls: some View {
        HStack(spacing: 4) {
            // Mode Switch: Stopwatch vs 25:00 Pomodoro
            Button {
                pauseZenTimer()
                zenElapsed = 0
                zenTimerMode = zenTimerMode == .stopwatch ? .pomodoro : .stopwatch
            } label: {
                HStack(spacing: 4) {
                    MindMapIcon(zenTimerMode == .pomodoro ? .pomodoro : .timer, size: 15)
                    Text(zenTimerMode == .pomodoro ? (zh ? "25分钟" : "25m") : (zh ? "计时" : "Timer"))
                        .font(MindMapTheme.Typography.caption.weight(.medium))
                }
                .padding(.horizontal, 7)
                .frame(height: 26)
            }
            .buttonStyle(PresentationControlStyle(selected: zenTimerMode == .pomodoro))
            .help(zenTimerMode == .pomodoro ? (zh ? "切换为正计时" : "Switch to Stopwatch") : (zh ? "切换为 25:00 番茄钟倒计时" : "Switch to 25:00 Pomodoro Countdown"))

            zenTimerDisplay

            PresentationIconButton(
                zenStarted == nil ? "Start focus timer" : "Pause focus timer",
                icon: zenStarted == nil ? .play : .pause
            ) {
                if zenStarted != nil {
                    pauseZenTimer()
                } else {
                    if zenTimerMode == .pomodoro && zenElapsed >= Self.pomodoroDuration {
                        zenElapsed = 0
                    }
                    zenStarted = Date()
                }
            }

            PresentationIconButton(zh ? "重置专注计时器" : "Reset focus timer", icon: .reset) {
                zenElapsed = 0
                if zenStarted != nil { zenStarted = Date() }
            }
        }
    }

    @ViewBuilder
    private var zenTimerDisplay: some View {
        if zenStarted != nil, clockUpdatesEnabled {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                zenTimerText(at: timeline.date)
            }
        } else {
            zenTimerText(at: Date())
        }
    }

    private func zenTimerText(at date: Date) -> some View {
        let totalElapsed = zenElapsed + (zenStarted.map { max(0, date.timeIntervalSince($0)) } ?? 0)
        let displayed: TimeInterval
        let isFinished: Bool
        if zenTimerMode == .pomodoro {
            displayed = max(0, Self.pomodoroDuration - totalElapsed)
            isFinished = displayed <= 0
        } else {
            displayed = totalElapsed
            isFinished = false
        }
        let value = formattedDuration(displayed)
        return Text(value)
            .font(MindMapTheme.Typography.control.weight(.semibold).monospacedDigit())
            .foregroundStyle(isFinished ? MindMapTheme.brandAccent : MindMapTheme.primaryText)
            .frame(minWidth: 44, alignment: .center)
            .accessibilityLabel(zenTimerMode == .pomodoro ? "Pomodoro countdown" : "Focus stopwatch")
            .accessibilityValue(value)
    }

    private func pauseZenTimer() {
        if let start = zenStarted {
            zenElapsed += max(0, Date().timeIntervalSince(start))
            zenStarted = nil
        }
    }

    // MARK: - Slide-Deck Pitch Mode & Presenter View

    private var shouldShowPitchChrome: Bool {
        !interactivePresentation
            || pitchChromeVisible
            || pitchHoveringControls
            || presenterView
            || showNavigator
            || sheetPickerPresented
            || optionsPresented
    }

    private func revealPitchChrome() {
        pitchHideTask?.cancel()
        if !pitchChromeVisible {
            withAnimation(motionEnabled ? MindMapMotion.panel : nil) {
                pitchChromeVisible = true
            }
        }
        schedulePitchAutoHide()
    }

    private func schedulePitchAutoHide() {
        pitchHideTask?.cancel()
        guard interactivePresentation, !pitchHoveringControls, !presenterView,
              !showNavigator, !sheetPickerPresented, !optionsPresented else { return }
        pitchHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, !pitchHoveringControls, !presenterView,
                  !showNavigator, !sheetPickerPresented, !optionsPresented else { return }
            withAnimation(motionEnabled ? MindMapMotion.panel : nil) {
                pitchChromeVisible = false
            }
        }
    }

    private func layoutOverride(for step: PitchStep) -> PitchSlideLayout {
        slideLayoutOverrides[step.id] ?? .auto
    }

    private func setLayoutOverride(_ layout: PitchSlideLayout, for step: PitchStep) {
        if layout == .auto {
            slideLayoutOverrides.removeValue(forKey: step.id)
        } else {
            slideLayoutOverrides[step.id] = layout
        }
    }

    private func framedSlideSize(in available: CGSize) -> CGSize {
        guard let ratio = aspectRatio.numericRatio else { return available }
        let pad: CGFloat = presenterView ? 16 : 28
        let maxW = max(1, available.width - pad * 2)
        let maxH = max(1, available.height - pad * 2)
        if maxW / maxH > ratio {
            return CGSize(width: maxH * ratio, height: maxH)
        } else {
            return CGSize(width: maxW, height: maxW / ratio)
        }
    }

    private var pitchBody: some View {
        GeometryReader { geometry in
            ZStack {
                deckTheme.stageBackdrop
                    .ignoresSafeArea()

                if let scene, !scene.steps.isEmpty {
                    let step = scene.steps.indices.contains(slide) ? scene.steps[slide] : scene.steps[0]

                    if let pitchMotionCapture {
                        // Preserve exact PitchMotionCapture path for automated motion QA
                        let stageArea = pitchStageArea(geometry.size)
                        let camera = PitchCamera.forStep(step, viewport: stageArea.size,
                                                         overview: slide == 0, focus: focusMode,
                                                         mapBounds: scene.bounds)
                        let activeTopics = spotlight ? step.visibleIDs : nil
                        let targetFrame = PitchMotionFrame(camera: camera, emphasis: PitchEmphasis(active: activeTopics, scene: scene))
                        CapturedPitchStage(capture: pitchMotionCapture, scene: scene,
                                           target: PitchCaptureTarget(source: sceneSource ?? sceneKey, stepID: step.id, frame: targetFrame),
                                           reduceMotion: reduceMotion)
                            .frame(width: stageArea.width, height: stageArea.height)
                            .clipped()
                            .snapshotGeometry("pitch.slide")
                            .position(x: stageArea.midX, y: stageArea.midY)
                    } else if presenterView {
                        presenterSplitStage(scene: scene, step: step, viewport: geometry.size)
                    } else {
                        audienceSlideStage(scene: scene, step: step, viewport: geometry.size)
                    }

                    // Pass-through pointer activity sensor reveals auto-hidden control bar on mouse movement
                    if interactivePresentation {
                        PresentationPointerActivityOverlay(enabled: true) {
                            revealPitchChrome()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }

                    // Auto-hiding bottom control bar
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        pitchBottomBar(scene: scene, step: step)
                            .snapshotGeometry("pitch.controls")
                            .onHover { hovering in
                                pitchHoveringControls = hovering
                                if hovering {
                                    pitchHideTask?.cancel()
                                    pitchChromeVisible = true
                                } else {
                                    schedulePitchAutoHide()
                                }
                            }
                    }
                    .padding(.horizontal, MindMapTheme.Spacing.lg)
                    .padding(.bottom, MindMapTheme.Spacing.lg)
                    .opacity(shouldShowPitchChrome ? 1 : 0)
                    .offset(y: shouldShowPitchChrome || !motionEnabled ? 0 : 8)
                    .allowsHitTesting(shouldShowPitchChrome)
                    .animation(motionEnabled ? MindMapMotion.panel : nil, value: shouldShowPitchChrome)

                    if showNavigator {
                        HStack {
                            navigator(scene: scene, width: navigatorWidth(for: geometry.size))
                                .snapshotGeometry("pitch.navigator")
                                .transition(.move(edge: .leading).combined(with: .opacity))
                            Spacer()
                        }
                        .padding(.top, MindMapTheme.Spacing.lg)
                        .padding(.bottom, 76)
                        .padding(.leading, MindMapTheme.Spacing.lg)
                    }
                } else {
                    ProgressView()
                        .controlSize(.large)
                }

                if blackout {
                    Color.black
                        .overlay(alignment: .bottom) {
                            Button {
                                blackout = false
                                keyboardFocus = true
                            } label: {
                                Text(zh ? "恢复演示 · 按 B 或 Esc" : "Resume presentation · B or Esc")
                                    .font(MindMapTheme.Typography.control.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .padding(14)
                            }
                            .buttonStyle(.plain)
                            .help(zh ? "恢复演说 (B 或 Esc)" : "Resume Pitch (B or Esc)")
                            .accessibilityIdentifier("pitch.blackout.resume")
                            .snapshotGeometry("pitch.blackout.resume")
                            .padding(.bottom, 12)
                        }
                        .accessibilityLabel(zh ? "演说已暂停（黑屏）" : "Presentation paused on black screen")
                        .snapshotGeometry("pitch.blackout")
                        .transition(.opacity)
                }
            }
            .clipped()
        }
        .overlay(alignment: .topTrailing) {
            if blackout || scene?.steps.isEmpty != false {
                pitchExitButton
                    .padding(.horizontal, MindMapTheme.Spacing.sm)
                    .frame(minHeight: 40)
                    .modifier(PresentationSurface(pill: true))
                    .padding(MindMapTheme.Spacing.lg)
                    .transition(.identity)
            }
        }
        .animation(motionEnabled ? MindMapMotion.panel : nil, value: presenterView)
        .animation(motionEnabled ? MindMapMotion.panel : nil, value: showNavigator)
        .animation(motionEnabled ? MindMapMotion.fade : nil, value: blackout)
        .environment(\.presentationChromeDark, deckTheme.isDark)
        .environment(\.colorScheme, deckTheme.isDark ? .dark : .light)
    }

    // MARK: - Audience Slide Stage (Click Anywhere to Advance + Magic-Move Transitions)

    private func audienceSlideStage(scene: PitchScene, step: PitchStep, viewport: CGSize) -> some View {
        let sideInset: CGFloat = showNavigator ? navigatorWidth(for: viewport) + 28 : 0
        let topClearance: CGFloat = aspectRatio == .fullFit ? 0 : 24
        let bottomClearance: CGFloat = aspectRatio == .fullFit ? 0 : 84
        let sidePad: CGFloat = aspectRatio == .fullFit ? 0 : 28
        let stageWidth = max(1, viewport.width - sideInset - sidePad * 2)
        let stageHeight = max(1, viewport.height - topClearance - bottomClearance)
        let slideSize: CGSize = {
            guard let ratio = aspectRatio.numericRatio else {
                return CGSize(width: max(1, viewport.width - sideInset), height: max(1, viewport.height))
            }
            if stageWidth / stageHeight > ratio {
                return CGSize(width: stageHeight * ratio, height: stageHeight)
            } else {
                return CGSize(width: stageWidth, height: stageWidth / ratio)
            }
        }()
        let corner: CGFloat = aspectRatio == .fullFit ? 0 : 12

        return ZStack {
            PitchDeckSlideView(
                scene: scene,
                step: step,
                slideIndex: slide,
                totalSlides: scene.steps.count,
                theme: deckTheme,
                layoutOverride: layoutOverride(for: step),
                focusMode: focusMode,
                spotlight: spotlight
            )
            .id("\(step.id.uuidString)-\(layoutOverride(for: step).rawValue)-\(deckTheme.rawValue)")
            .transition(
                motionEnabled
                    ? .asymmetric(
                        insertion: .opacity
                            .combined(with: .offset(x: CGFloat(navigationDirection) * 32))
                            .combined(with: .scale(scale: 0.985)),
                        removal: .opacity
                            .combined(with: .offset(x: CGFloat(-navigationDirection) * 24))
                    )
                    : .identity
            )
        }
        .frame(width: slideSize.width, height: slideSize.height)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay {
            if aspectRatio != .fullFit {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(deckTheme.cardBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: Color.black.opacity(aspectRatio == .fullFit ? 0 : 0.35), radius: 28, y: 12)
        .overlay {
            if laserPointer && !blackout && !optionsPresented && !sheetPickerPresented
                && store.workspaceMode == "pitch" && interactivePresentation && scenePhase == .active {
                PresentationLaserOverlay(enabled: true, reduceMotion: reduceMotion)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if slide < scene.steps.count - 1 {
                advance(1)
            }
        }
        .snapshotGeometry("pitch.slide")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, topClearance)
        .padding(.bottom, bottomClearance)
        .padding(.leading, sideInset)
        .animation(motionEnabled ? MindMapMotion.camera : nil, value: slide)
        .accessibilityLabel(step.title)
    }

    // MARK: - Dedicated Presenter View (Current Slide + Next Preview + Speaker Notes & Timer)

    private func presenterSplitStage(scene: PitchScene, step: PitchStep, viewport: CGSize) -> some View {
        let rightWidth = min(400, max(300, viewport.width * 0.32))
        let leftWidth = max(320, viewport.width - rightWidth - 48)
        let leftAvailable = CGSize(width: leftWidth, height: max(200, viewport.height - 96))
        let slideSize = framedSlideSize(in: leftAvailable)
        let nextStep: PitchStep? = scene.steps.indices.contains(slide + 1) ? scene.steps[slide + 1] : nil

        return HStack(spacing: MindMapTheme.Spacing.lg) {
            // Left: Primary Current Slide
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                HStack {
                    Text(zh ? "当前幻灯片" : "CURRENT SLIDE")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1.1)
                        .foregroundStyle(deckTheme.secondaryText)
                    Spacer()
                }
                .padding(.horizontal, 4)

                ZStack {
                    PitchDeckSlideView(
                        scene: scene,
                        step: step,
                        slideIndex: slide,
                        totalSlides: scene.steps.count,
                        theme: deckTheme,
                        layoutOverride: layoutOverride(for: step),
                        focusMode: focusMode,
                        spotlight: spotlight
                    )
                    .id("\(step.id.uuidString)-\(layoutOverride(for: step).rawValue)-\(deckTheme.rawValue)")
                    .transition(motionEnabled ? .opacity : .identity)
                }
                .frame(width: slideSize.width, height: slideSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(deckTheme.cardBorder, lineWidth: 1)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if slide < scene.steps.count - 1 { advance(1) }
                }
                .snapshotGeometry("pitch.slide")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Right Column: Top = Next Slide Preview, Bottom = Speaker Notes & Timer
            VStack(spacing: MindMapTheme.Spacing.md) {
                // Top-Right: Next Slide Preview
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                    Text(zh ? "下一张幻灯片" : "NEXT SLIDE")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1.1)
                        .foregroundStyle(deckTheme.secondaryText)

                    Group {
                        if let nextStep {
                            PitchDeckSlideView(
                                scene: scene,
                                step: nextStep,
                                slideIndex: slide + 1,
                                totalSlides: scene.steps.count,
                                theme: deckTheme,
                                layoutOverride: layoutOverride(for: nextStep),
                                focusMode: focusMode,
                                spotlight: spotlight,
                                compact: true
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { advance(1) }
                        } else {
                            VStack(spacing: 8) {
                                MindMapIcon(.checkCircle, size: 24)
                                    .foregroundStyle(deckTheme.secondaryText)
                                Text(zh ? "演示结束" : "End of Presentation")
                                    .font(MindMapTheme.Typography.control.weight(.medium))
                                    .foregroundStyle(deckTheme.secondaryText)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(deckTheme.slideBackground)
                        }
                    }
                    .frame(height: rightWidth * 9 / 16)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(deckTheme.cardBorder, lineWidth: 1)
                    }
                }

                // Bottom-Right: Speaker Notes & Presentation Timer
                let chromePalette = PresentationChromePalette.resolve(dark: deckTheme.isDark)
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                    HStack {
                        HStack(spacing: 6) {
                            MindMapIcon(.notes, size: 14)
                            Text(zh ? "演讲者备注" : "SPEAKER NOTES")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(1.1)
                        }
                        .foregroundStyle(chromePalette.secondaryText)
                        Spacer()
                        pitchTimerControls
                    }

                    Rectangle()
                        .fill(chromePalette.separator)
                        .frame(height: 1)

                    let trimmedNotes = step.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedNotes.isEmpty {
                        VStack(spacing: 6) {
                            Text(zh ? "此幻灯片暂无备注" : "No speaker notes for this slide")
                                .font(MindMapTheme.Typography.control)
                                .foregroundStyle(chromePalette.secondaryText)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            PresentationNotesContent(step.notes)
                        }
                        .id(PresenterNotesIdentity(store: ObjectIdentifier(store),
                                                  sheet: store.sheet.id, topic: step.id))
                    }
                }
                .padding(MindMapTheme.Spacing.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .modifier(PresentationSurface())
                .snapshotGeometry("pitch.notes")
            }
            .frame(width: rightWidth)
        }
        .padding(.horizontal, MindMapTheme.Spacing.lg)
        .padding(.top, MindMapTheme.Spacing.lg)
        .padding(.bottom, 82)
        .animation(motionEnabled ? MindMapMotion.camera : nil, value: slide)
    }

    // MARK: - Auto-Hiding Bottom Hover Control Bar

    private func pitchBottomBar(scene: PitchScene, step: PitchStep) -> some View {
        let currentLayout = layoutOverride(for: step)
        let chromePalette = PresentationChromePalette.resolve(dark: deckTheme.isDark)
        return HStack(spacing: MindMapTheme.Spacing.xs) {
            // Prev / Counter / Next
            PresentationIconButton(zh ? "上一张幻灯片 (←)" : "Previous slide (←)", icon: .chevronLeft) { advance(-1) }
                .disabled(slide == 0)
                .snapshotGeometry("pitch.previous")

            Text("\(slide + 1) / \(scene.steps.count)")
                .font(MindMapTheme.Typography.control.weight(.semibold).monospacedDigit())
                .foregroundStyle(chromePalette.primaryText)
                .frame(minWidth: 46)
                .fixedSize()
                .accessibilityLabel(zh ? "第 \(slide + 1) / \(scene.steps.count) 张幻灯片" : "Slide \(slide + 1) of \(scene.steps.count)")

            PresentationIconButton(zh ? "下一张幻灯片 (→ 或空格)" : "Next slide (→ or Space)", icon: .chevronRight) { advance(1) }
                .disabled(slide >= scene.steps.count - 1)
                .snapshotGeometry("pitch.next")

            PresentationControlDivider()

            // Layout Override Selector (Auto / List / Cards / Map)
            HStack(spacing: 2) {
                ForEach([PitchSlideLayout.auto, .bulletList, .cardGrid, .mapOverview]) { layout in
                    let layoutLabel = layout.localizedTitle(chinese: zh)
                    Button {
                        setLayoutOverride(layout, for: step)
                        restorePitchFocus()
                    } label: {
                        Text(layoutLabel)
                            .font(MindMapTheme.Typography.caption.weight(currentLayout == layout ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                    }
                    .buttonStyle(PresentationControlStyle(selected: currentLayout == layout))
                    .help(zh ? "幻灯片版式：\(layoutLabel)" : "Slide layout: \(layoutLabel)")
                }
            }

            PresentationControlDivider()

            // Pitch Theme Picker
            Menu {
                ForEach(PitchDeckTheme.allCases) { theme in
                    Button {
                        deckTheme = theme
                        restorePitchFocus()
                    } label: {
                        HStack {
                            Text(theme.localizedTitle(chinese: zh))
                            if deckTheme == theme { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    MindMapIcon(.palette, size: 15)
                    Text(deckTheme.localizedTitle(chinese: zh))
                        .font(MindMapTheme.Typography.caption.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(chromePalette.primaryText)
                .padding(.horizontal, 8)
                .frame(height: MindMapTheme.Metrics.minimumHitTarget)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(zh ? "演说主题" : "Pitch Theme")

            // Aspect Ratio Picker (16:9 / 4:3 / Full Fit)
            Menu {
                ForEach(PitchAspectRatio.allCases) { ratio in
                    Button {
                        aspectRatio = ratio
                        restorePitchFocus()
                    } label: {
                        HStack {
                            Text(ratio.localizedTitle(chinese: zh))
                            if aspectRatio == ratio { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                Text(aspectRatio.localizedTitle(chinese: zh))
                    .font(MindMapTheme.Typography.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(chromePalette.primaryText)
                    .padding(.horizontal, 8)
                    .frame(height: MindMapTheme.Metrics.minimumHitTarget)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(zh ? "幻灯片比例" : "Slide Aspect Ratio")

            PresentationControlDivider()

            // Dedicated Presenter View Toggle (P)
            PresentationIconButton(
                presenterView ? (zh ? "关闭演讲者视图 (P)" : "Hide Presenter View (P)") : (zh ? "演讲者视图 (P)" : "Presenter View (P)"),
                icon: .presenter,
                selected: presenterView
            ) {
                presenterView.toggle()
                restorePitchFocus()
            }
            .snapshotGeometry("pitch.notes-toggle")

            // Topic Navigator Toggle (G)
            PresentationIconButton(zh ? "幻灯片导航 (G)" : "Slide navigator (G)", icon: .list, selected: showNavigator) {
                toggleNavigator()
                restorePitchFocus()
            }
            .snapshotGeometry("pitch.navigator-toggle")

            // More Options Popover (Sheet picker, Laser, Blackout, Focus mode)
            PresentationIconButton(zh ? "演示选项" : "Presentation options", icon: .more, selected: optionsPresented) {
                guard input.commit(store: store) else { return }
                sheetPickerPresented = false
                optionsPresented.toggle()
            }
            .popover(isPresented: $optionsPresented) {
                pitchOptions
                    .environment(\.presentationChromeDark, deckTheme.isDark)
                    .environment(\.colorScheme, deckTheme.isDark ? .dark : .light)
                    .environment(\.mindMapLocalizedChinese, zh)
            }
            .snapshotGeometry("pitch.options-toggle")

            // macOS Fullscreen Toggle
            PresentationIconButton(zh ? "切换全屏" : "Toggle Fullscreen", icon: .fit) {
                toggleWindowFullscreen()
                restorePitchFocus()
            }

            PresentationControlDivider()

            pitchExitButton
        }
        .padding(.horizontal, MindMapTheme.Spacing.md)
        .padding(.vertical, 6)
        .modifier(PresentationSurface(pill: true))
        .overlay(alignment: .bottom) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(chromePalette.separator)
                    Capsule().fill(chromePalette.accent.opacity(0.85))
                        .frame(width: proxy.size.width * CGFloat(slide + 1) / CGFloat(max(1, scene.steps.count)))
                }
            }
            .frame(height: 2)
            .padding(.horizontal, MindMapTheme.Spacing.xxl)
            .padding(.bottom, 3)
            .animation(motionEnabled ? MindMapMotion.camera : nil, value: slide)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var pitchExitButton: some View {
        let chromePalette = PresentationChromePalette.resolve(dark: deckTheme.isDark)
        let exitLabel = zh ? "退出" : "Exit"
        let exitTitle = zh ? "退出演说" : "Exit Pitch"
        return Button(action: close) {
            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.close, size: 14)
                Text(exitLabel)
                    .font(MindMapTheme.Typography.control.weight(.medium))
            }
            .foregroundStyle(chromePalette.primaryText)
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .frame(height: MindMapTheme.Metrics.minimumHitTarget)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(NativeActionButtonStyle(identifier: "pitch.close", title: exitTitle))
        .help(zh ? "退出演说并返回编辑器 (Esc)" : "Exit Pitch and return to the editor (Esc)")
        .accessibilityLabel(exitTitle)
        .accessibilityIdentifier("pitch.close")
        .snapshotGeometry("pitch.close")
    }

    private struct PresenterNotesIdentity: Hashable {
        let store: ObjectIdentifier
        let sheet: UUID
        let topic: UUID
    }

    private func navigatorWidth(for viewport: CGSize) -> CGFloat {
        min(268, max(150, viewport.width * 0.29))
    }

    private func pitchStageArea(_ viewport: CGSize) -> CGRect {
        let side: CGFloat = showNavigator ? navigatorWidth(for: viewport) + 32 : 0
        let top: CGFloat = 24
        let bottom: CGFloat = 76
        return CGRect(x: side, y: top, width: max(1, viewport.width - side),
                      height: max(1, viewport.height - top - bottom))
    }

    private var pitchOptions: some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
            if store.workbook.sheets.count > 1 {
                Text(zh ? "演示画布" : "Presentation Sheet")
                    .font(MindMapTheme.Typography.section)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .padding(MindMapTheme.Spacing.sm)

                ForEach(Array(store.workbook.sheets.enumerated()), id: \.element.id) { index, sheet in
                    pitchOptionRow(PitchScene.localizedSheetTitle(sheet.title, chinese: zh), icon: .sheets, selected: index == store.sheetIndex) {
                        guard input.commit(store: store),
                              let destination = store.workbook.sheets.firstIndex(where: { $0.id == sheet.id })
                        else { return }
                        store.switchSheet(destination)
                        optionsPresented = false
                        keyboardFocus = true
                    }
                }

                Rectangle().fill(MindMapTheme.separator)
                    .frame(height: MindMapTheme.Stroke.hairline)
                    .padding(.vertical, MindMapTheme.Spacing.xs)
            }

            Text(zh ? "导图概览视角" : "Map Overview Camera")
                .font(MindMapTheme.Typography.section)
                .foregroundStyle(MindMapTheme.secondaryText)
                .padding(MindMapTheme.Spacing.sm)

            ForEach(PitchFocus.allCases) { mode in
                pitchOptionRow(mode.localizedTitle(chinese: zh), icon: mode == .branch ? .structure : mode == .topic ? .focus : .grid,
                               selected: focusMode == mode) {
                    focusMode = mode
                    optionsPresented = false
                    keyboardFocus = true
                }
            }

            Rectangle().fill(MindMapTheme.separator)
                .frame(height: MindMapTheme.Stroke.hairline)
                .padding(.vertical, MindMapTheme.Spacing.xs)

            pitchOptionRow(zh ? "聚光突出当前主题" : "Spotlight Active Topics", icon: .focus, selected: spotlight) {
                spotlight.toggle()
            }
            pitchOptionRow(zh ? "激光笔 (L)" : "Laser Pointer (L)", icon: .target, selected: laserPointer) {
                laserPointer.toggle()
            }
            pitchOptionRow(zh ? "黑屏暂停 (B)" : "Black Screen (B)", icon: .eyeOff) {
                optionsPresented = false
                blackout = true
                keyboardFocus = true
            }
        }
        .padding(MindMapTheme.Spacing.sm)
        .frame(width: 248)
        .background(PresentationChromePalette.resolve(dark: deckTheme.isDark).surface)
        .onExitCommand { _ = dismissPresentationLayer() }
        .snapshotGeometry("pitch.options")
    }

    private func pitchOptionRow(_ title: String, icon: MindMapIcon.Name, selected: Bool = false,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                MindMapIcon(icon, size: MindMapTheme.Metrics.opticalIcon)
                Text(title)
                    .font(MindMapTheme.Typography.control)
                    .lineLimit(1)
                Spacer(minLength: MindMapTheme.Spacing.sm)
                if selected {
                    MindMapIcon(.check, size: MindMapTheme.Metrics.opticalIcon)
                } else {
                    Color.clear.frame(width: MindMapTheme.Metrics.opticalIcon,
                                      height: MindMapTheme.Metrics.opticalIcon)
                }
            }
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .frame(minHeight: MindMapTheme.Metrics.minimumHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PresentationControlStyle(selected: selected))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func navigator(scene: PitchScene, width: CGFloat) -> some View {
        let query = navigatorQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = scene.steps.enumerated().filter {
            query.isEmpty || ($0.element.title.isEmpty ? "Untitled" : $0.element.title)
                .localizedCaseInsensitiveContains(query)
        }
        return VStack(spacing: 0) {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                Text(zh ? "幻灯片" : "Slides")
                    .font(MindMapTheme.Typography.section)
                    .foregroundStyle(MindMapTheme.secondaryText)
                Spacer(minLength: MindMapTheme.Spacing.sm)
                PresentationIconButton(zh ? "关闭幻灯片导航 (Esc)" : "Close slide navigator (Esc)", icon: .close) {
                    dismissNavigator()
                }
            }
            .padding(.leading, MindMapTheme.Spacing.md)
            .padding(.trailing, MindMapTheme.Spacing.xxs)
            .padding(.top, MindMapTheme.Spacing.xxs)

            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.search, size: MindMapTheme.Metrics.opticalIcon)
                    .foregroundStyle(navigatorSearchFocused ? MindMapTheme.selection : MindMapTheme.secondaryText)
                TextField(zh ? "查找幻灯片" : "Find a slide", text: $navigatorQuery)
                    .textFieldStyle(.plain)
                    .font(MindMapTheme.Typography.control)
                    .focused($navigatorSearchFocused)
                    .onSubmit {
                        if let first = matches.first { activateNavigatorStep(first.element.id) }
                    }
                    .onExitCommand { _ = dismissPresentationLayer() }
                    .accessibilityLabel(zh ? "查找演示幻灯片" : "Find a presentation slide")

                if !navigatorQuery.isEmpty {
                    PresentationIconButton(zh ? "清除搜索" : "Clear slide search", icon: .closeCircle) {
                        clearNavigatorSearch()
                    }
                }
            }
            .padding(.leading, MindMapTheme.Spacing.sm)
            .padding(.trailing, MindMapTheme.Spacing.xxs)
            .frame(minHeight: 36)
            .background(MindMapTheme.controlFill,
                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
                    .strokeBorder(navigatorSearchFocused ? MindMapTheme.selection : MindMapTheme.border,
                                  lineWidth: MindMapTheme.Stroke.border)
                    .allowsHitTesting(false)
            }
            .padding(MindMapTheme.Spacing.sm)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                        if matches.isEmpty {
                            VStack(spacing: MindMapTheme.Spacing.sm) {
                                MindMapIcon(.search, size: 28)
                                Text(zh ? "未找到匹配的幻灯片" : "No matching slides")
                                    .font(MindMapTheme.Typography.control.weight(.medium))
                                Text(zh ? "请尝试其他关键词或清除搜索。" : "Try another title or clear the search.")
                                    .font(MindMapTheme.Typography.caption)
                                    .multilineTextAlignment(.center)
                                Button {
                                    clearNavigatorSearch()
                                } label: {
                                    Text(zh ? "清除搜索" : "Clear Search")
                                        .padding(.horizontal, MindMapTheme.Spacing.md)
                                        .frame(minHeight: MindMapTheme.Metrics.minimumHitTarget)
                                }
                                .buttonStyle(PresentationControlStyle())
                            }
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, MindMapTheme.Spacing.md)
                            .padding(.vertical, MindMapTheme.Spacing.xxl)
                        }

                        ForEach(matches, id: \.element.id) { index, step in
                            Button {
                                activateNavigatorStep(step.id)
                            } label: {
                                HStack(spacing: MindMapTheme.Spacing.sm) {
                                    Text("\(index + 1)")
                                        .font(MindMapTheme.Typography.caption.monospacedDigit())
                                        .foregroundStyle(index == slide ? MindMapTheme.selection : MindMapTheme.secondaryText)
                                        .frame(width: 24, alignment: .trailing)
                                    Text(step.title.isEmpty ? (zh ? "未命名" : "Untitled") : step.title)
                                        .font(MindMapTheme.Typography.control.weight(index == slide ? .medium : .regular))
                                        .lineLimit(1)
                                        .padding(.leading, CGFloat(min(step.depth, 6)) * MindMapTheme.Spacing.sm)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, MindMapTheme.Spacing.sm)
                                .frame(minHeight: 36)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PresentationControlStyle(selected: index == slide))
                            .help(step.title.isEmpty ? "Untitled" : step.title)
                            .accessibilityAddTraits(index == slide ? .isSelected : [])
                            .id(index)
                        }
                    }
                    .padding(.horizontal, MindMapTheme.Spacing.sm)
                    .padding(.bottom, MindMapTheme.Spacing.sm)
                }
                .onAppear { proxy.scrollTo(slide, anchor: .center) }
                .onChange(of: slide) { _, next in
                    guard matches.contains(where: { $0.offset == next }) else { return }
                    withAnimation(motionEnabled ? MindMapMotion.panel : nil) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
                .onChange(of: navigatorQuery) { _, _ in
                    if let first = matches.first { proxy.scrollTo(first.offset, anchor: .top) }
                }
            }

            Text(query.isEmpty
                 ? (zh ? "共 \(scene.steps.count) 张幻灯片" : "\(scene.steps.count) slides")
                 : (zh ? "已匹配 \(matches.count) / \(scene.steps.count) 张" : "\(matches.count) of \(scene.steps.count) slides"))
                .font(MindMapTheme.Typography.caption.monospacedDigit())
                .foregroundStyle(MindMapTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(MindMapTheme.Spacing.md)
                .background(MindMapTheme.controlFill)
        }
        .frame(width: width)
        .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous))
        .modifier(PresentationSurface())
    }

    private func activateNavigatorStep(_ topicID: UUID) {
        guard preparePitchNavigation(),
              let index = scene?.index(of: topicID) else { return }
        selectPitchStep(at: index)
        navigatorQuery = ""
        hideNavigator()
    }

    private func clearNavigatorSearch() {
        guard input.commit(store: store) else { return }
        navigatorQuery = ""
        navigatorSearchFocused = true
    }

    private func toggleNavigator() {
        guard input.commit(store: store) else { return }
        if showNavigator { hideNavigator() }
        else { showNavigator = true }
    }

    private func restorePitchFocus() {
        guard !zen else { return }
        let popoverVisible = sheetPickerPresented || optionsPresented
        let shouldFocusSearch = !popoverVisible && showNavigator && !blackout
        let shouldFocusStage = !popoverVisible && (blackout || !showNavigator)
        navigatorSearchFocused = shouldFocusSearch
        keyboardFocus = shouldFocusStage
        Task { @MainActor in
            guard !zen else { return }
            let stillPopover = sheetPickerPresented || optionsPresented
            navigatorSearchFocused = !stillPopover && showNavigator && !blackout
            keyboardFocus = !stillPopover && (blackout || !showNavigator)
        }
    }

    @discardableResult
    private func dismissPresentationLayer() -> Bool {
        if !zen {
            if sheetPickerPresented {
                sheetPickerPresented = false
                return true
            }
            if optionsPresented {
                optionsPresented = false
                return true
            }
            if blackout {
                blackout = false
                return true
            }
            if showNavigator {
                guard input.commit(store: store) else { return false }
                hideNavigator()
                return true
            }
            if presenterView {
                presenterView = false
                return true
            }
        } else {
            restoreZenWindowAppearance()
        }
        close()
        return true
    }

    private func dismissNavigator() {
        guard input.commit(store: store) else { return }
        hideNavigator()
    }

    private func hideNavigator() {
        showNavigator = false
        navigatorSearchFocused = false
        keyboardFocus = true
    }

    private var pitchTimerControls: some View {
        let chromePalette = PresentationChromePalette.resolve(dark: deckTheme.isDark)
        return HStack(spacing: 4) {
            MindMapIcon(.timer, size: 14)
                .foregroundStyle(chromePalette.secondaryText)
            elapsedTimeLabel(elapsed: elapsed, started: started, title: "Presentation time")
                .foregroundStyle(chromePalette.primaryText)

            PresentationIconButton(
                started == nil ? "Resume presentation timer" : "Pause presentation timer",
                icon: started == nil ? .play : .pause
            ) {
                if started == nil { started = Date() } else { pauseTimer() }
                restorePitchFocus()
            }

            PresentationIconButton(zh ? "重置演说计时器" : "Reset presentation timer", icon: .reset) {
                elapsed = 0
                if started != nil { started = Date() }
                restorePitchFocus()
            }
        }
    }

    private func pauseTimer() {
        if let started {
            elapsed += max(0, Date().timeIntervalSince(started))
            self.started = nil
        }
    }

    @ViewBuilder
    private func elapsedTimeLabel(elapsed: TimeInterval, started: Date?, title: String) -> some View {
        if started != nil, clockUpdatesEnabled {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                elapsedTimeText(elapsed: elapsed, started: started, at: timeline.date, title: title)
            }
        } else {
            elapsedTimeText(elapsed: elapsed, started: started, at: Date(), title: title)
        }
    }

    private func elapsedTimeText(elapsed: TimeInterval, started: Date?,
                                 at date: Date, title: String) -> some View {
        let duration = elapsed + (started.map { max(0, date.timeIntervalSince($0)) } ?? 0)
        let value = formattedDuration(duration)
        return Text(value)
            .font(MindMapTheme.Typography.caption.weight(.semibold).monospacedDigit())
            .frame(minWidth: 40, alignment: .leading)
            .accessibilityLabel(title)
            .accessibilityValue(value)
    }

    private func formattedDuration(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func rebuild(preserveSelection: Bool) {
        let source = sceneKey
        if let scene, sceneSource == source, sceneTheme == deckTheme, sceneLocalizedChinese == zh {
            if !preserveSelection {
                let selected = store.selection.count == 1 ? store.selection.first : nil
                slide = selected.flatMap { id in scene.index(of: id) } ?? 0
            }
            return
        }
        let old = preserveSelection ? scene.flatMap { $0.steps.indices.contains(slide) ? $0.steps[slide].id : nil } : nil
        let selection = store.selection.count == 1 ? store.selection.first : nil
        let newScene = PitchScene(sheet: store.sheet, deckTheme: deckTheme, localizedChinese: zh)
        scene = newScene
        sceneSource = source
        sceneTheme = deckTheme
        sceneLocalizedChinese = zh
        slide = old.flatMap { id in newScene.index(of: id) }
            ?? selection.flatMap { id in newScene.index(of: id) }
            ?? 0
    }

    private func synchronizeSlideWithSelection() {
        guard let scene, store.selection.count == 1, let id = store.selection.first,
              let index = scene.index(of: id), index != slide else { return }
        navigationDirection = index >= slide ? 1 : -1
        slide = index
    }

    private func preparePitchNavigation(committingInput: Bool = true) -> Bool {
        if committingInput, !input.commit(store: store) { return false }
        rebuild(preserveSelection: true)
        synchronizeSlideWithSelection()
        return scene?.steps.isEmpty == false
    }

    private func advance(_ delta: Int) {
        guard preparePitchNavigation() else { return }
        navigationDirection = delta >= 0 ? 1 : -1
        selectPitchStep(at: slide + delta)
    }

    private func goToLastStep() {
        guard preparePitchNavigation(), let scene else { return }
        navigationDirection = 1
        selectPitchStep(at: scene.steps.count - 1)
    }

    private func go(to index: Int, committingInput: Bool = true) {
        guard preparePitchNavigation(committingInput: committingInput) else { return }
        navigationDirection = index >= slide ? 1 : -1
        selectPitchStep(at: index)
    }

    private func selectPitchStep(at index: Int) {
        guard let scene, !scene.steps.isEmpty else { return }
        slide = min(max(0, index), scene.steps.count - 1)
        let id = scene.steps[slide].id
        if store.selection.count != 1 || !store.selection.contains(id) {
            store.select(id)
        }
        navigatorSearchFocused = false
        keyboardFocus = true
    }
}

@MainActor
private struct ZenMap: NSViewRepresentable {
    @ObservedObject var store: MindStore
    let focusToken: Int

    func makeNSView(context: Context) -> ZenCanvasContainer {
        let container = ZenCanvasContainer(frame: .zero)
        container.canvas.workspaceRole = .zen
        container.canvas.store = store
        container.canvas.refresh()
        container.claimFocusIfNeeded(force: true)
        return container
    }

    func updateNSView(_ container: ZenCanvasContainer, context: Context) {
        if container.canvas.store !== store { container.canvas.store = store }
        container.canvas.refresh()
        if container.lastFocusToken != focusToken {
            container.lastFocusToken = focusToken
            container.claimFocusIfNeeded(force: true)
        }
    }

    @MainActor
    final class ZenCanvasContainer: NSView {
        let canvas = MapCanvas(frame: .zero)
        var lastFocusToken: Int = -1

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            canvas.frame = bounds
            canvas.autoresizingMask = [.width, .height]
            addSubview(canvas)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                claimFocusIfNeeded(force: true)
            }
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            claimFocusIfNeeded(force: true)
        }

        func claimFocusIfNeeded(force: Bool = false) {
            applyFocusIfNeeded(force: force)
            Task { @MainActor [weak self] in
                self?.applyFocusIfNeeded(force: force)
            }
        }

        private func applyFocusIfNeeded(force: Bool) {
            guard let window, !isHiddenOrHasHiddenAncestor,
                  window.attachedSheet == nil, NSApp?.modalWindow == nil else { return }
            if let current = window.firstResponder as? NSView,
               current === canvas || current.isDescendant(of: canvas) {
                return
            }
            if force || window.firstResponder === window || window.firstResponder is NSView {
                window.makeFirstResponder(canvas)
            }
        }
    }
}
