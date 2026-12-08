import SwiftUI
import AppKit
import MindMapCore
import MindMapCanvas

/// Native format inspector. Every model change is an undoable MindStore transaction.
@MainActor
public struct InspectorView: View {
    @ObservedObject private var store: MindStore
    private let floating: Bool
    @State private var section: Section
    @State private var leadingThemeID: String?
    @State private var structureBrowser = false
    @State private var browserBranchScope = false
    @State private var structureQuery = ""
    @State private var confirmsStructureReset = false
    @State private var structureResetSheetID: UUID?
    @State private var detailsExpanded = false
    @AppStorage("aexus.adaptiveDarkCanvas") private var adaptiveDarkCanvas = true
    @FocusState private var structureSearchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var localizedChinese

    private var l10n: InspectorL10n { InspectorL10n(zh: localizedChinese) }

    private enum Section: String, CaseIterable, Identifiable, Hashable {
        case topic = "Style", map = "Map", theme = "Theme"
        var id: String { rawValue }
    }

    private struct ScrollContext: Hashable {
        let sheetID: UUID
        let section: Section
        let structureBrowser: Bool
    }

    private var navigationAnimation: Animation? {
        MindMapMotion.animation(MindMapMotion.panel,
                              reduceMotion: reduceMotion || snapshotRecorder != nil ||
                                  NSApp?.activationPolicy() == .prohibited)
    }

    private var hairline: some View {
        Rectangle().fill(surface.separator)
            .frame(height: MindMapTheme.hairline(for: displayScale))
            .accessibilityHidden(true)
    }

    /// Native buttons can keep a text field focused while replacing its section.
    /// Finish that field before removing it; an IME candidate keeps its editor.
    private func commitInspectorInput() -> Bool {
        let sheetID = store.sheet.id
        let selection = store.selection
        do {
            try WorkspaceInputCommit.commit(store: store)
            // Finishing input can drain the run loop and change the document target.
            return store.sheet.id == sheetID && store.selection == selection
        } catch {
            return false
        }
    }

    private func selectSection(_ next: Section) {
        guard commitInspectorInput() else { return }
        if (next == .map || next == .theme) && (section != next || structureBrowser) {
            leadingThemeID = identifiedPalette?.id
        }
        withAnimation(navigationAnimation) {
            section = next
            structureSearchFocused = false
            structureBrowser = false
        }
    }

    private func showStructures(branches: Bool) {
        guard commitInspectorInput() else { return }
        withAnimation(navigationAnimation) {
            browserBranchScope = branches
            structureQuery = ""
            structureBrowser = true
        }
    }

    private func dismissInspectorTransient() -> Bool {
        guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else {
            return false
        }
        if structureBrowser {
            withAnimation(navigationAnimation) {
                structureSearchFocused = false
                structureBrowser = false
            }
            return true
        }
        if section == .theme {
            selectSection(.map)
            return true
        }
        return false
    }

    public init(store: MindStore, snapshotSection: String = "style", floating: Bool = false) {
        self.store = store
        self.floating = floating
        let scene = snapshotSection.lowercased()
        let startsOnMap = scene == "style" && store.selection.isEmpty
        _section = State(initialValue: scene == "theme" ? .theme : scene == "map" || scene == "skeleton" || startsOnMap ? .map : .topic)
        _leadingThemeID = State(initialValue: ThemePalette.named(store.sheet.theme)?.id)
        _structureBrowser = State(initialValue: scene == "skeleton")
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            hairline
            ScrollView {
                // Outgoing and incoming sections share the same top edge while
                // fading; a vertical stack would briefly place them end to end.
                ZStack(alignment: .topLeading) {
                    if structureBrowser {
                        inlineStructures.transition(.opacity)
                    } else {
                        switch section {
                        case .topic:
                            VStack(alignment: .leading, spacing: 0) { topicContent }
                                .transition(.opacity)
                        case .map: mapContent.transition(.opacity)
                        case .theme: themeContent.transition(.opacity)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.bottom, floating ? 24 : 28)
            }
            .scrollIndicators(.automatic)
            .overlay(alignment: .bottom) {
                if floating {
                    LinearGradient(
                        colors: [
                            surface.panel.opacity(0),
                            surface.panel.opacity(0.92)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 18)
                    .allowsHitTesting(false)
                }
            }
            // A new panel starts at its heading; editing within it retains its
            // scroll position, including repeated theme and shape selections.
            .id(ScrollContext(sheetID: store.sheet.id, section: section,
                              structureBrowser: structureBrowser))
        }
        .frame(minWidth: floating ? 200 : 248, idealWidth: floating ? MindMapTheme.Layout.floatingInspectorWidth : 280, maxWidth: 360, maxHeight: .infinity, alignment: .topLeading)
        .background(floating ? Color.clear : surface.panel)
        .background {
            InspectorTransientObserver(store: store, onDismiss: dismissInspectorTransient)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .foregroundStyle(surface.primaryText)
        .tint(surface.selection)
        .accentColor(surface.selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localizedChinese ? "格式检查器" : "Format Inspector")
        .onChange(of: store.selection) { _, selection in
            // A browser opened for a branch must never silently become a map edit.
            withAnimation(navigationAnimation) {
                structureBrowser = false
                browserBranchScope = false
                structureSearchFocused = false
                section = (selection.isEmpty && store.selectedAnnotation == nil) ? .map : .topic
            }
        }
        .onChange(of: store.selectedAnnotation) { _, annotation in
            guard annotation != nil else { return }
            withAnimation(navigationAnimation) {
                structureBrowser = false
                browserBranchScope = false
                structureSearchFocused = false
                section = .topic
            }
        }
        .onChange(of: store.sheet.id) { _, _ in
            leadingThemeID = identifiedPalette?.id
            structureBrowser = false
            browserBranchScope = false
            structureQuery = ""
            structureSearchFocused = false
            confirmsStructureReset = false
            structureResetSheetID = nil
        }
    }

    private var header: some View {
        HStack(spacing: 3) {
            inspectorTab(id: "style", title: l10n.tabStyle, selected: section == .topic && !structureBrowser,
                         enabled: !store.selection.isEmpty || store.selectedAnnotation != nil) {
                selectSection(.topic)
            }
            inspectorTab(id: "map", title: l10n.tabMap, selected: (section == .map || section == .theme) && !structureBrowser) {
                selectSection(.map)
            }
            inspectorTab(id: "skeleton", title: l10n.tabSkeleton, selected: structureBrowser) {
                showStructures(branches: section == .topic && !store.selection.subtracting([store.sheet.root.id]).isEmpty)
            }
        }
        .padding(3)
        .background(surface.controlFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(surface.panel)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(l10n.inspectorSection)
        .snapshotGeometry("inspector.tabs")
    }

    private func inspectorTab(id: String, title: String, selected: Bool, enabled: Bool = true,
                              action: @escaping () -> Void) -> some View {
        let identifier = "inspector.tab." + id
        let selectedFill: Color = surface != nil ? surface.activeTab : Color(nsColor: .controlBackgroundColor)
        return Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? surface.primaryText : surface.secondaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(selected ? selectedFill : .clear,
                            in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                        .strokeBorder(selected ? surface.separator : .clear,
                                      lineWidth: MindMapTheme.hairline(for: displayScale))
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(NativeActionButtonStyle(identifier: identifier, title: title,
                                            kind: .control, selected: selected))
        .mindMapPointingHand(enabled)
        .disabled(!enabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(title)
        .help(enabled ? title : l10n.selectTopicToEditStyle)
        .snapshotGeometry(identifier)
    }

    @ViewBuilder private var topicContent: some View {
        if let annotation = store.selectedAnnotation {
            annotationInspectorContent(annotation)
        } else if let topic = representativeTopic {
            let selectedStyles = store.selection.count <= 1 ? [topic.style] :
                store.sheet.allTopics.filter { store.selection.contains($0.id) }.map(\.style)
            let shapes = Set(selectedStyles.map { displayShape($0.shape) })
            let lines = Set(selectedStyles.map { normalizedBranchShape($0.lineStyle) })
            let automatic = automaticColors(for: topic)
            VStack(alignment: .leading, spacing: 3) {
                Text(store.selection.count > 1 ? l10n.topicsSelected(store.selection.count) : topic.id == store.sheet.root.id ? l10n.centralTopic : l10n.topic)
                    .font(.system(size: 10))
                    .foregroundStyle(MindMapTheme.secondaryText)
                Text(topic.displayTitle.isEmpty ? l10n.untitledTopic : topic.displayTitle)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            hairline

            inspectorGroup(l10n.quickStyle, icon: "sparkles") {
                HStack(spacing: 5) {
                    quickStyleChip(.veryImportant, bg: MindMapTheme.quickStyleVeryImportantFill, fg: MindMapTheme.onAccent, active: topic.style.quickStyle == QuickStylePreset.veryImportant.rawValue)
                    quickStyleChip(.important, bg: MindMapTheme.quickStyleImportantFill, fg: MindMapTheme.quickStyleImportantText, active: topic.style.quickStyle == QuickStylePreset.important.rawValue)
                    quickStyleChip(.crossOut, bg: surface.controlFill, fg: surface.secondaryText, strikethrough: true, active: topic.style.quickStyle == QuickStylePreset.crossOut.rawValue)
                    quickStyleChip(.default, bg: surface.controlFill, fg: surface.primaryText, active: topic.style.quickStyle == nil)
                }
            }

            inspectorGroup(l10n.shape, icon: "square.on.circle") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4),
                          spacing: 5) {
                    ForEach(ShapeChoice.allCases) { shape in
                        shapeButton(shape, selected: shapes.count == 1 && shapes.contains(shape.rawValue))
                    }
                }
                .snapshotGeometry("inspector.shape.grid")
                if shapes.count > 1 {
                    Text(l10n.mixedShapes).font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                }
                topicColorRow(l10n.fill, geometryKey: "fill", key: \.fill, styles: selectedStyles, automatic: automatic.fill)
                HStack {
                    Text(l10n.opacity).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer()
                    styleMenu(l10n.fillOpacity, key: \.fillOpacity, styles: selectedStyles,
                              options: [(l10n.auto, nil as Double?)] + opacityValues.map { ("\(Int(($0 * 100).rounded()))%", Optional($0)) },
                              fallback: nil)
                        .frame(width: 94)
                }
                topicColorRow(l10n.border, geometryKey: "border", key: \.border, styles: selectedStyles, automatic: automatic.border)
                HStack(spacing: 6) {
                    Text(l10n.width).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer(minLength: 4)
                    styleMenu(l10n.borderWidth, key: \.borderWidth, styles: selectedStyles,
                              options: [(l10n.auto, nil as Double?)] + borderWidths.map { (String(format: "%g pt", $0), Optional($0)) },
                              fallback: nil)
                        .frame(width: 94)
                }
                HStack(spacing: 6) {
                    Text(l10n.pattern).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer(minLength: 4)
                    styleMenu(l10n.borderPattern, key: \.borderDash, styles: selectedStyles,
                              options: [(l10n.auto, nil as String?)] + ["solid", "dashed", "dotted"].map { (l10n.linePattern($0), Optional($0)) },
                              fallback: nil)
                        .frame(width: 94)
                }
                if store.selection.count == 1 {
                    fixedWidthRow(for: topic)
                }
            }

            inspectorGroup(l10n.text, icon: "textformat") {
                HStack(spacing: MindMapTheme.Spacing.xs) {
                    styleMenu(l10n.fontFamily, key: \.fontName, styles: selectedStyles,
                              options: [(l10n.systemFont, nil as String?)] + fontChoices.map { ($0, Optional($0)) },
                              fallback: nil)
                        .frame(maxWidth: .infinity)
                    styleMenu(l10n.fontSize, key: \.fontSize, styles: selectedStyles,
                              options: [(l10n.auto, nil as Double?)] + fontSizes.map { (String(format: "%g", $0), Optional($0)) },
                              fallback: nil)
                        .frame(width: 76)
                }
                HStack(spacing: MindMapTheme.Spacing.xs) {
                    Text(l10n.weight).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer(minLength: 4)
                    styleMenu(l10n.fontWeight, key: \.fontWeight, styles: selectedStyles,
                              options: [(l10n.auto, nil as String?)] + ["light", "regular", "medium", "semibold", "bold", "heavy"].map { (l10n.fontWeightTitle($0), Optional($0)) },
                              fallback: nil)
                        .frame(width: 112)
                }
                VStack(spacing: MindMapTheme.Spacing.sm) {
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        textTraitButton(l10n.bold, icon: .bold, key: \.bold, selected: selectedStyles.allSatisfy { $0.bold == true })
                        textTraitButton(l10n.italic, icon: .italic, key: \.italic, selected: selectedStyles.allSatisfy { $0.italic == true })
                        textTraitButton(l10n.underline, icon: .underline, key: \.underline, selected: selectedStyles.allSatisfy { $0.underline == true })
                        textTraitButton(l10n.strikethrough, icon: .strike, key: \.strikethrough, selected: selectedStyles.allSatisfy { $0.strikethrough == true })
                    }
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        Text(l10n.align).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer(minLength: MindMapTheme.Spacing.xxs)
                        ForEach(["left", "center", "right"], id: \.self) { alignment in
                            let selected = selectedStyles.allSatisfy { displayAlignment($0.textAlignment) == alignment }
                            let glyph: MindMapIcon.Name = alignment == "center" ? .alignCenter : alignment == "left" ? .alignLeft : .alignRight
                            let alignHelp: String = {
                                guard localizedChinese else { return "Align " + alignment }
                                switch alignment {
                                case "left": return "左对齐"
                                case "center": return "居中对齐"
                                default: return "右对齐"
                                }
                            }()
                            Button {
                                updateTopics { $0.style.textAlignment = alignment }
                            } label: {
                                MindMapIcon(glyph, size: MindMapTheme.Metrics.opticalIcon)
                                    .frame(width: 30, height: 28)
                            }
                            .buttonStyle(InspectorTileStyle(selected: selected))
                            .help(alignHelp)
                            .accessibilityLabel(alignHelp)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        Text(l10n.textCase).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer(minLength: MindMapTheme.Spacing.xxs)
                        ForEach([
                            ("Aa", nil as String?, localizedChinese ? "常规大小写" : "Normal case"),
                            ("AA", Optional("uppercase"), localizedChinese ? "全部大写" : "Uppercase"),
                            ("aa", Optional("lowercase"), localizedChinese ? "全部小写" : "Lowercase")
                        ], id: \.0) { label, value, helpText in
                            let selected = selectedStyles.allSatisfy { $0.textCase == value }
                            Button {
                                updateTopics { $0.style.textCase = value }
                            } label: {
                                Text(label)
                                    .font(.system(size: 11, weight: .medium))
                                    .frame(width: 30, height: 26)
                            }
                            .buttonStyle(InspectorTileStyle(selected: selected))
                            .help(helpText)
                        }
                    }
                }
                .snapshotGeometry("inspector.text.format")
                topicColorRow(l10n.textColor, geometryKey: "text-color", key: \.textColor, styles: selectedStyles,
                              automatic: automatic.text)
            }

            inspectorGroup(l10n.branch, icon: "point.topleft.down.to.point.bottomright.curvepath") {
                HStack(spacing: MindMapTheme.Spacing.xs) {
                    ForEach(InspectorBranchChoice.allCases) { choice in
                        Button {
                            updateTopics { $0.style.lineStyle = choice.rawValue }
                        } label: {
                            VStack(spacing: MindMapTheme.Spacing.xxs) {
                                InspectorBranchGlyph(choice: choice)
                                    .frame(width: 36, height: 18)
                                Text(l10n.branchChoice(choice)).font(MindMapTheme.Typography.toolbar)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                        }
                        .buttonStyle(InspectorTileStyle(selected: lines.count == 1 && lines.contains(choice.rawValue)))
                        .help(choice.title + " branch")
                        .accessibilityLabel(choice.title + " branch")
                        .accessibilityAddTraits(lines.count == 1 && lines.contains(choice.rawValue) ? .isSelected : [])
                    }
                }
                topicColorRow(l10n.branchColor, geometryKey: "branch-color", key: \.branchColor, styles: selectedStyles, automatic: automatic.border)
                HStack {
                    Text(l10n.pattern).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer()
                    styleMenu(l10n.branchPattern, key: \.branchDash, styles: selectedStyles,
                              options: [(l10n.linePattern("solid"), nil as String?), (l10n.linePattern("dashed"), Optional("dashed")), (l10n.linePattern("dotted"), Optional("dotted"))],
                              fallback: nil)
                        .frame(width: 100)
                }
                HStack {
                    Text(l10n.width).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer()
                    styleMenu(l10n.branchLineWidth, key: \.lineWidth, styles: selectedStyles,
                              options: lineWidths.map { (String(format: "%g pt", $0), $0) }, fallback: 2)
                        .frame(width: 100)
                }
                switchRow(l10n.taperedBranch, isOn: styleFlagBinding(\.tapered, styles: selectedStyles),
                          mixed: Set(selectedStyles.map(\.tapered)).count > 1)
                switchRow(l10n.handDrawnBranch, isOn: styleFlagBinding(\.handDrawn, styles: selectedStyles),
                          mixed: Set(selectedStyles.map(\.handDrawn)).count > 1)
            }

            inspectorDisclosureGroup(l10n.details, expanded: $detailsExpanded) {
                if store.selection.count == 1 {
                    detailField(l10n.detailTitle, value: topicTextBinding(\.title), prompt: l10n.detailTitlePrompt)
                    detailField(l10n.detailLabels, value: stringListBinding(\.labels), prompt: l10n.commaSeparatedPrompt)
                    detailField(l10n.detailMarkers, value: stringListBinding(\.markers), prompt: l10n.commaSeparatedPrompt)
                    detailField(l10n.detailLink, value: optionalTextBinding(\.link), prompt: "https://…")
                    detailField(l10n.detailEquation, value: optionalTextBinding(\.equation), prompt: l10n.detailEquation)
                    detailField(l10n.detailCallout, value: optionalTextBinding(\.callout), prompt: l10n.detailCalloutPrompt)
                    detailField(l10n.detailNotes, value: topicTextBinding(\.notes), prompt: l10n.detailNotesPrompt, multiline: true)
                } else {
                    Text(l10n.multiTopicDetailsHint)
                        .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                }
            }
            if store.selection.count == 1 {
                inspectorGroup(l10n.task, icon: "checkmark.circle") {
                    switchRow(l10n.trackTask, isOn: taskTrackingBinding())
                    if topic.task != nil {
                        let progress = taskProgressBinding()
                        HStack {
                            Text(l10n.progress).foregroundStyle(MindMapTheme.secondaryText)
                            Spacer()
                            Text("\(progress.wrappedValue)%")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(MindMapTheme.selection)
                        }
                        Slider(value: Binding(
                            get: { Double(progress.wrappedValue) },
                            set: { progress.wrappedValue = Int($0.rounded()) }
                        ), in: 0...100, step: 5)
                            .tint(MindMapTheme.selection)
                        if topic.children.contains(where: { $0.derivedTaskProgress != nil }) {
                            Text(l10n.subtaskProgressHint)
                                .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        detailField(l10n.assignee, value: taskBinding(\.assignee, fallback: ""), prompt: l10n.name)
                        taskDatePickerRow(l10n.start, key: \.start)
                        taskDatePickerRow(l10n.due, key: \.due)
                    }
                }
            }
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        store.copyStyle()
                    } label: {
                        HStack(spacing: 4) {
                            MindMapIcon(.copyStyle, size: 13)
                            Text(l10n.copyStyle)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                    }
                    .buttonStyle(InspectorTileStyle(selected: false))
                    .help(l10n.copyStyle + " (⌥⌘C)")

                    Button {
                        store.pasteStyle()
                    } label: {
                        HStack(spacing: 4) {
                            MindMapIcon(.pasteStyle, size: 13)
                            Text(l10n.pasteStyle)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                    }
                    .buttonStyle(InspectorTileStyle(selected: false))
                    .disabled(store.copiedStyle == nil)
                    .help(l10n.pasteStyle + " (⌥⌘V)")
                }
                Button {
                    store.updateSameLevelStyle()
                } label: {
                    Text(l10n.updateSameLevel)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                }
                .buttonStyle(InspectorTileStyle(selected: false))
                Button {
                    store.resetStyle()
                } label: {
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        MindMapIcon(.reset, size: 14)
                        Text(l10n.resetStyle)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                }
                .buttonStyle(InspectorTileStyle(selected: false))
            }
            .padding(12)
        } else {
            VStack(spacing: MindMapTheme.Spacing.md) {
                MindMapIcon(.focus, size: MindMapTheme.Metrics.icon)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .frame(width: 48, height: 48)
                    .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover))
                Text(l10n.selectATopic).font(MindMapTheme.Typography.heading)
                Text(l10n.selectATopicHint)
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(MindMapTheme.Spacing.xxxl)
        }
    }

    private func normalizedBranchShape(_ raw: String) -> String {
        switch raw.lowercased() {
        case "straight": return "straight"
        case "elbow": return "elbow"
        default: return "curve"
        }
    }

    private func quickStyleChip(_ preset: QuickStylePreset, bg: Color, fg: Color,
                                strikethrough: Bool = false, active: Bool) -> some View {
        Button {
            store.applyQuickStyle(preset)
        } label: {
            Text(l10n.quickStyleTitle(preset))
                .font(.system(size: 10.5, weight: .semibold))
                .strikethrough(strikethrough)
                .foregroundStyle(fg)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(active ? MindMapTheme.selection : MindMapTheme.border,
                                      lineWidth: active ? 1.5 : 0.5)
                }
        }
        .buttonStyle(MindMapPressStyle())
        .help(l10n.quickStyleTitle(preset))
    }

    private func fixedWidthRow(for topic: Topic) -> some View {
        let isEnabled = topic.style.fixedWidth != nil
        let currentWidth = Int((topic.style.fixedWidth ?? 220).rounded())
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle(l10n.fixedWidth, isOn: Binding(
                    get: { isEnabled },
                    set: { enabled in
                        store.setTopicFixedWidth(enabled ? 220 : nil, on: topic.id)
                    }
                ))
                .toggleStyle(InspectorSwitchStyle(mixed: false))
                if isEnabled {
                    Button(l10n.auto) {
                        store.setTopicFixedWidth(nil, on: topic.id)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(MindMapTheme.selection)
                }
            }
            if isEnabled {
                HStack {
                    Text("\(currentWidth) pt")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(MindMapTheme.secondaryText)
                    Spacer()
                    Stepper("", value: Binding(
                        get: { currentWidth },
                        set: { store.setTopicFixedWidth(Double($0), on: topic.id) }
                    ), in: 60...800, step: 10)
                    .labelsHidden()
                }
            }
        }
    }

    private func taskDatePickerRow(_ label: String, key: WritableKeyPath<TaskInfo, String?>) -> some View {
        let rawBinding = optionalTaskTextBinding(key)
        let hasDate = !rawBinding.wrappedValue.isEmpty
        let parsedDate = InspectorTaskDates.date(rawBinding.wrappedValue) ?? Date()
        return HStack(spacing: 6) {
            Toggle(label, isOn: Binding(
                get: { hasDate },
                set: { enabled in
                    rawBinding.wrappedValue = enabled ? InspectorTaskDates.string(from: Date()) : ""
                }
            ))
            .toggleStyle(InspectorSwitchStyle(mixed: false))
            .frame(width: 72, alignment: .leading)
            Spacer(minLength: 2)
            if hasDate {
                DatePicker("", selection: Binding(
                    get: { parsedDate },
                    set: { rawBinding.wrappedValue = InspectorTaskDates.string(from: $0) }
                ), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
                .controlSize(.small)
            } else {
                Text(l10n.none)
                    .font(.system(size: 11))
                    .foregroundStyle(MindMapTheme.secondaryText)
            }
        }
    }

    @ViewBuilder
    private func annotationInspectorContent(_ annotation: SelectedAnnotation) -> some View {
        switch annotation {
        case .boundary(let id):
            if let boundary = store.sheet.boundaries.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(l10n.annotation).font(.system(size: 10)).foregroundStyle(MindMapTheme.secondaryText)
                    Text(l10n.boundaryStyle).font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                hairline

                inspectorGroup(l10n.boundary, icon: "boundary") {
                    detailField(l10n.detailTitle, value: Binding(
                        get: { store.sheet.boundaries.first(where: { $0.id == id })?.title ?? "" },
                        set: { store.updateBoundaryTitle(id, title: $0) }
                    ), prompt: l10n.boundaryTitlePrompt)
                    HStack {
                        Text(l10n.shape).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach(["rounded", "rectangle", "wave", "scallop", "tension"], id: \.self) { shape in
                                Button(l10n.boundaryShapeTitle(shape)) {
                                    store.updateBoundaryStyle(id, shape: Optional(shape))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: l10n.boundaryShapeTitle(boundary.resolvedShape))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 112)
                    }
                    colorRow(l10n.fill, geometryKey: "fill", value: Binding(
                        get: { store.sheet.boundaries.first(where: { $0.id == id })?.fillColor },
                        set: { store.updateBoundaryStyle(id, fillColor: Optional($0)) }
                    ), defaultColor: Color(inspectorHex: activePalette.boundaryColor)?.opacity(0.14) ?? MindMapTheme.selectionSurface)
                    colorRow(l10n.border, geometryKey: "border", value: Binding(
                        get: { store.sheet.boundaries.first(where: { $0.id == id })?.borderColor },
                        set: { store.updateBoundaryStyle(id, borderColor: Optional($0)) }
                    ), defaultColor: Color(inspectorHex: activePalette.boundaryColor) ?? MindMapTheme.selection)
                    HStack {
                        Text(l10n.width).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach([1.0, 1.5, 2.0, 3.0, 4.0], id: \.self) { w in
                                Button(String(format: "%g pt", w)) {
                                    store.updateBoundaryStyle(id, borderWidth: Optional(w))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: String(format: "%g pt", boundary.borderWidth ?? 1.5))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 94)
                    }
                    HStack {
                        Text(l10n.pattern).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach(["solid", "dashed", "dotted"], id: \.self) { pat in
                                Button(l10n.linePattern(pat)) {
                                    store.updateBoundaryStyle(id, lineStyle: Optional(pat))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: l10n.linePattern(boundary.lineStyle ?? "dashed"))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 94)
                    }
                }
                Button(role: .destructive) {
                    store.deleteBoundary(id)
                } label: {
                    Text(l10n.deleteBoundary).frame(maxWidth: .infinity).frame(height: 28)
                }
                .buttonStyle(InspectorTileStyle(selected: false))
                .padding(12)
            }
        case .relationship(let id):
            if let rel = store.sheet.relationships.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(l10n.annotation).font(.system(size: 10)).foregroundStyle(MindMapTheme.secondaryText)
                    Text(l10n.relationshipStyle).font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                hairline

                inspectorGroup(l10n.relationship, icon: "relationship") {
                    detailField(l10n.label, value: Binding(
                        get: { store.sheet.relationships.first(where: { $0.id == id })?.title ?? "" },
                        set: { store.updateRelationshipTitle(id, title: $0) }
                    ), prompt: l10n.relationshipLabelPrompt)
                    HStack {
                        Text(l10n.shape).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach(["curve", "straight"], id: \.self) { shape in
                                Button(l10n.lineShapeTitle(shape)) {
                                    store.updateRelationshipStyle(id, lineShape: Optional(shape))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: l10n.lineShapeTitle(rel.lineShape ?? "curve"))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 104)
                    }
                    HStack {
                        Text(l10n.pattern).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach(["solid", "dashed", "dotted"], id: \.self) { pat in
                                Button(l10n.linePattern(pat)) {
                                    store.updateRelationshipStyle(id, lineStyle: Optional(pat))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: l10n.linePattern(rel.lineStyle ?? "dashed"))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 104)
                    }
                    HStack {
                        Text(l10n.width).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach([1.0, 1.5, 2.0, 3.0, 4.0], id: \.self) { w in
                                Button(String(format: "%g pt", w)) {
                                    store.updateRelationshipStyle(id, lineWidth: Optional(w))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: String(format: "%g pt", rel.lineWidth ?? 2.0))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 104)
                    }
                    colorRow(l10n.color, geometryKey: "color", value: Binding(
                        get: { store.sheet.relationships.first(where: { $0.id == id })?.lineColor },
                        set: { store.updateRelationshipStyle(id, lineColor: Optional($0)) }
                    ), defaultColor: Color(inspectorHex: activePalette.relationshipColor) ?? MindMapTheme.brandAccent)
                    HStack {
                        Text(l10n.startArrow).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach(["none", "arrow", "dot", "diamond"], id: \.self) { arrow in
                                Button(l10n.arrowTitle(arrow)) {
                                    store.updateRelationshipStyle(id, startArrow: Optional(arrow))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: l10n.arrowTitle(rel.startArrow ?? "none"))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 104)
                    }
                    HStack {
                        Text(l10n.endArrow).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach(["arrow", "none", "dot", "diamond"], id: \.self) { arrow in
                                Button(l10n.arrowTitle(arrow)) {
                                    store.updateRelationshipStyle(id, endArrow: Optional(arrow))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: l10n.arrowTitle(rel.endArrow ?? "arrow"))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 104)
                    }
                    Button {
                        store.resetRelationshipControlPoints(id)
                    } label: {
                        Text(l10n.resetControlPoints).frame(maxWidth: .infinity).frame(height: 26)
                    }
                    .buttonStyle(InspectorTileStyle(selected: false))
                }
                Button(role: .destructive) {
                    store.deleteRelationship(id)
                } label: {
                    Text(l10n.deleteRelationship).frame(maxWidth: .infinity).frame(height: 28)
                }
                .buttonStyle(InspectorTileStyle(selected: false))
                .padding(12)
            }
        case .summary(let id):
            if let summary = store.sheet.summaries.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(l10n.annotation).font(.system(size: 10)).foregroundStyle(MindMapTheme.secondaryText)
                    Text(l10n.summaryStyle).font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                hairline

                inspectorGroup(l10n.summary, icon: "summary") {
                    detailField(l10n.text, value: Binding(
                        get: { store.sheet.summaries.first(where: { $0.id == id })?.title ?? "" },
                        set: { store.updateSummary(id, title: $0) }
                    ), prompt: l10n.summaryTextPrompt)
                    HStack {
                        Text(l10n.brace).foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Menu {
                            ForEach(["curly", "square", "round", "angled"], id: \.self) { brace in
                                Button(l10n.braceShapeTitle(brace)) {
                                    store.updateSummary(id, braceShape: Optional(brace))
                                }
                            }
                        } label: {
                            InspectorMenuLabel(title: l10n.braceShapeTitle(summary.resolvedBraceShape))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .frame(width: 104)
                    }
                    colorRow(l10n.color, geometryKey: "color", value: Binding(
                        get: { store.sheet.summaries.first(where: { $0.id == id })?.lineColor },
                        set: { store.updateSummary(id, lineColor: Optional($0)) }
                    ), defaultColor: Color(inspectorHex: activePalette.summaryColor) ?? MindMapTheme.secondaryText)
                }
                Button(role: .destructive) {
                    store.deleteSummary(id)
                } label: {
                    Text(l10n.deleteSummary).frame(maxWidth: .infinity).frame(height: 28)
                }
                .buttonStyle(InspectorTileStyle(selected: false))
                .padding(12)
            }
        case .callout(let topicID):
            if let topic = store.sheet.find(topicID) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(l10n.annotation).font(.system(size: 10)).foregroundStyle(MindMapTheme.secondaryText)
                    Text(l10n.calloutStyle).font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                hairline

                inspectorGroup(l10n.detailCallout, icon: "callout") {
                    detailField(l10n.text, value: Binding(
                        get: { store.sheet.find(topicID)?.callout ?? "" },
                        set: { store.updateCallout($0, on: topicID) }
                    ), prompt: l10n.detailCalloutPrompt)
                    colorRow(l10n.fill, geometryKey: "fill", value: Binding(
                        get: { store.sheet.find(topicID)?.calloutStyle?.fill },
                        set: { hex in
                            var style = topic.calloutStyle ?? TopicStyle()
                            style.fill = hex
                            store.updateCalloutStyle(style, on: topicID)
                        }
                    ), defaultColor: Color(inspectorHex: activePalette.calloutFill) ?? Color.yellow.opacity(0.2))
                    colorRow(l10n.border, geometryKey: "border", value: Binding(
                        get: { store.sheet.find(topicID)?.calloutStyle?.border },
                        set: { hex in
                            var style = topic.calloutStyle ?? TopicStyle()
                            style.border = hex
                            store.updateCalloutStyle(style, on: topicID)
                        }
                    ), defaultColor: Color(inspectorHex: activePalette.calloutText) ?? MindMapTheme.border)
                    Button {
                        store.updateCalloutOffset(nil, on: topicID)
                    } label: {
                        Text(l10n.resetPosition).frame(maxWidth: .infinity).frame(height: 26)
                    }
                    .buttonStyle(InspectorTileStyle(selected: false))
                }
                Button(role: .destructive) {
                    store.updateCallout(nil, on: topicID)
                } label: {
                    Text(l10n.deleteCallout).frame(maxWidth: .infinity).frame(height: 28)
                }
                .buttonStyle(InspectorTileStyle(selected: false))
                .padding(12)
            }
        }
    }

    private var mapContent: some View {
        VStack(spacing: 0) {
            inspectorGroup(l10n.colorTheme, icon: "paintpalette", trailing: {
                Text(currentThemeName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(surface.secondaryText)
                    .lineLimit(1)
                    .snapshotGeometry("inspector.theme.current")
            }) {
                if (surface?.isDark ?? (colorScheme == .dark)) && adaptiveDarkCanvas {
                    Text(l10n.adaptiveDarkThemeNote)
                        .font(.system(size: 10.5))
                        .foregroundStyle(surface.secondaryText)
                        .lineLimit(1)
                }
                paletteGrid
            }
            inspectorGroup(l10n.backgroundAndTheme, icon: "paintbrush") {
                colorRow(l10n.background, geometryKey: "background", value: mapBinding(\.background),
                         defaultColor: effectiveCanvasDefaultColor)
                switchRow(l10n.adaptiveDarkCanvas, isOn: Binding(
                    get: { adaptiveDarkCanvas },
                    set: { value in
                        adaptiveDarkCanvas = value
                        UserDefaults.standard.set(value, forKey: "aexus.adaptiveDarkCanvas")
                        NotificationCenter.default.post(name: Notification.Name("AexusAdaptiveDarkCanvasChanged"), object: value)
                    }
                ))
                switchRow(l10n.rainbowBranches, isOn: mapBinding(\.rainbow))
                HStack {
                    Text(l10n.globalFont).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer()
                    Menu {
                        Button(l10n.systemDefault) {
                            guard commitInspectorInput() else { return }
                            store.modifySheet { $0.globalFont = nil }
                        }
                        Divider()
                        ForEach(fontChoices, id: \.self) { fontName in
                            Button(fontName) {
                                guard commitInspectorInput() else { return }
                                store.modifySheet { $0.globalFont = fontName }
                            }
                        }
                    } label: {
                        InspectorMenuLabel(title: store.sheet.globalFont ?? l10n.systemFont)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .frame(width: 132)
                }
            }
            inspectorGroup(l10n.mapLayoutAndOptions, icon: "rectangle.3.group") {
                switchRow(l10n.autoBalance, isOn: mapBinding(\.autoBalance))
                switchRow(l10n.compactMap, isOn: mapBinding(\.compact))
                switchRow(l10n.freePositioning, isOn: mapBinding(\.freePosition))
                switchRow(l10n.allowTopicOverlap, isOn: sheetBinding(\.allowOverlap))
                switchRow(l10n.taperedLines, isOn: sheetBinding(\.taperedDefault))
                switchRow(l10n.showMarkerLegend, isOn: sheetBinding(\.showLegend))
                HStack {
                    Text(l10n.numbering).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer()
                    let currentNumbering = store.sheet.options.numbering ? (store.sheet.numberingStyle ?? "1.1") : l10n.none
                    Menu {
                        ForEach(["None", "1.1", "A.a", "I.i"], id: \.self) { style in
                            Button(style == "None" ? l10n.none : style) {
                                guard commitInspectorInput() else { return }
                                store.modifySheet { s in
                                    if style == "None" {
                                        s.options.numbering = false
                                        s.numberingStyle = nil
                                    } else {
                                        s.options.numbering = true
                                        s.numberingStyle = style
                                    }
                                }
                            }
                        }
                    } label: {
                        InspectorMenuLabel(title: currentNumbering)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .frame(width: 96)
                }
                Button {
                    store.focusID = nil
                    store.fitRequest += 1
                } label: {
                    HStack(spacing: 6) {
                        MindMapIcon(.fit, size: 15)
                        Text(l10n.fitMapToWindow)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                }
                .buttonStyle(InspectorTileStyle(selected: false))
            }
            inspectorGroup(l10n.sheet, icon: "doc") {
                detailField(l10n.name, value: sheetBinding(\.title), prompt: l10n.sheetNamePrompt)
                HStack {
                    Text(l10n.topics).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer()
                    Text(store.sheet.allTopics.count.formatted()).monospacedDigit()
                }
                HStack {
                    Text(l10n.relationships).foregroundStyle(MindMapTheme.secondaryText)
                    Spacer()
                    Text(store.sheet.relationships.count.formatted()).monospacedDigit()
                }
                branchOverrideControls
            }
        }
    }

    private var paletteGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: MindMapTheme.Spacing.sm), count: 2),
                  spacing: MindMapTheme.Spacing.sm) {
            ForEach(themePalettes, id: \.id) { palette in
                themeCard(palette)
            }
        }
        .snapshotGeometry("inspector.theme.grid")
    }

    @ViewBuilder private var branchOverrideControls: some View {
        let sourceSheetID = store.sheet.id
        let rootID = store.sheet.root.id
        let overrides = store.sheet.allTopics.filter { $0.id != rootID && $0.skeleton != nil }.count
        if overrides > 0 {
            HStack(spacing: 6) {
                Text(l10n.branchOverrides(overrides))
                    .font(.system(size: 11))
                    .foregroundStyle(MindMapTheme.secondaryText)
                Spacer(minLength: 0)
                Button(l10n.resetEllipsis) {
                    structureResetSheetID = sourceSheetID
                    confirmsStructureReset = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .confirmationDialog(l10n.removeBranchOverridesTitle, isPresented: $confirmsStructureReset,
                                titleVisibility: .visible) {
                Button(l10n.useMapStructureEverywhere, role: .destructive) {
                    resetAllBranchStructures(from: sourceSheetID)
                }
                Button(l10n.cancel, role: .cancel) {
                    if structureResetSheetID == sourceSheetID { structureResetSheetID = nil }
                }
            } message: {
                Text(l10n.removeBranchOverridesMessage)
            }
        }
    }

    // Preserve the historical "theme" snapshot scene while keeping every
    // palette directly available in the normal Map inspector.
    private var themeContent: some View { mapContent }

    private func themeCard(_ palette: ThemePalette) -> some View {
        let selected = identifiedPalette?.id == palette.id
        let displayName = l10n.themeName(palette)
        return Button {
            guard commitInspectorInput() else { return }
            store.setTheme(palette)
        } label: {
            VStack(spacing: 4) {
                InspectorPaletteThumbnail(palette: palette)
                    .frame(height: MindMapTheme.ThemeThumbnail.displayHeight)
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            MindMapIcon(.check, size: 10)
                                .foregroundStyle(Color.white)
                                .frame(width: MindMapTheme.ThemeThumbnail.checkmarkBadgeSize,
                                       height: MindMapTheme.ThemeThumbnail.checkmarkBadgeSize)
                                .background(surface.selection, in: Circle())
                                .shadow(color: Color.black.opacity(0.22), radius: 2, y: 1)
                                .padding(4)
                                .accessibilityHidden(true)
                        }
                    }
                Text(displayName)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? surface.selection : surface.primaryText.opacity(0.86))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 1)
            }
            .padding(4)
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.ThemeThumbnail.cornerRadius, style: .continuous))
        }
        .buttonStyle(ThemeCardButtonStyle(selected: selected))
        .mindMapPointingHand()
        .accessibilityLabel(l10n.themeAccessibilityLabel(displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(displayName)
        .snapshotGeometry("inspector.theme.card." + palette.id)
    }

    private func inspectorGroup<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        inspectorGroup(title, icon: icon, trailing: { EmptyView() }, content: content)
    }

    private func inspectorGroup<Trailing: View, Content: View>(
        _ title: String,
        icon: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(surface.primaryText)
                Spacer(minLength: 4)
                trailing()
            }
            VStack(alignment: .leading, spacing: 6, content: content)
                .font(.system(size: 12))
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { hairline.padding(.horizontal, 12) }
    }

    private func inspectorDisclosureGroup<Content: View>(_ title: String, expanded: Binding<Bool>,
                                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: expanded.wrappedValue ? MindMapTheme.Spacing.md : 0) {
            Button {
                if expanded.wrappedValue, !commitInspectorInput() { return }
                withAnimation(navigationAnimation) { expanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: MindMapTheme.Spacing.sm) {
                    Text(title).font(MindMapTheme.Typography.section)
                    Spacer()
                    MindMapIcon(expanded.wrappedValue ? .chevronUp : .chevronDown, size: 12)
                        .foregroundStyle(MindMapTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: MindMapTheme.Metrics.minimumHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(MindMapPressStyle())
            .accessibilityLabel(title)
            .accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
            if expanded.wrappedValue {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm, content: content)
                    .font(MindMapTheme.Typography.control)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, MindMapTheme.Spacing.lg)
        .padding(.vertical, MindMapTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { hairline }
    }

    private enum ShapeChoice: String, CaseIterable, Identifiable {
        case rounded, rectangle, ellipse, diamond, pill, parallelogram, hexagon, cloud, bracket, callout, underline, none
        var id: String { rawValue }
        var title: String {
            switch self {
            case .rounded: "Rounded"
            case .rectangle: "Rectangle"
            case .ellipse: "Ellipse"
            case .diamond: "Diamond"
            case .pill: "Pill"
            case .parallelogram: "Slant"
            case .hexagon: "Hexagon"
            case .cloud: "Cloud"
            case .bracket: "Bracket"
            case .callout: "Callout"
            case .underline: "Underline"
            case .none: "No border"
            }
        }
    }

    private func shapeButton(_ shape: ShapeChoice, selected: Bool) -> some View {
        let label = l10n.shapeTitle(shape.rawValue, fallback: shape.title)
        return Button {
            updateTopics { $0.style.shape = shape.rawValue }
        } label: {
            InspectorShapeGlyph(shape: shape.rawValue)
                .frame(width: 35, height: 22)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(InspectorTileStyle(selected: selected, cornerRadius: 5))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .snapshotGeometry("inspector.shape.card." + shape.rawValue)
    }

    private func textTraitButton(_ title: String, icon: MindMapIcon.Name, key: WritableKeyPath<TopicStyle, Bool?>, selected: Bool) -> some View {
        Button {
            updateTopics { $0.style[keyPath: key] = !selected }
        } label: {
            MindMapIcon(icon, size: MindMapTheme.Metrics.opticalIcon)
                .frame(maxWidth: .infinity)
                .frame(height: MindMapTheme.Metrics.minimumHitTarget)
        }
        .buttonStyle(InspectorTileStyle(selected: selected))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func styleMenu<Value: Hashable>(_ title: String, key: WritableKeyPath<TopicStyle, Value>,
                                           styles: [TopicStyle], options: [(String, Value)],
                                           fallback: Value) -> some View {
        let binding = styleBinding(key, fallback: fallback)
        let values = Set(styles.map { $0[keyPath: key] })
        let mixed = values.count > 1
        let selected = values.first ?? fallback
        let label = mixed ? l10n.mixed : (options.first { $0.1 == selected }?.0 ?? l10n.customTheme)
        return Menu {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                Button {
                    binding.wrappedValue = option.1
                } label: {
                    if !mixed && option.1 == selected {
                        Label(option.0, systemImage: "checkmark")
                    } else {
                        Text(option.0)
                    }
                }
            }
        } label: {
            InspectorMenuLabel(title: label)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(label)
        .help(title)
    }

    private struct ColorControlIdentity: Hashable {
        let title: String
        let sheet: UUID
        let topics: Set<UUID>
    }

    private func topicColorRow(_ title: String, geometryKey: String? = nil, key: WritableKeyPath<TopicStyle, String?>,
                               styles: [TopicStyle], automatic: Color) -> some View {
        let colors: [String?] = styles.map { style in
            guard let raw = style[keyPath: key] else { return nil }
            return Color(inspectorHex: raw)?.inspectorHex
                ?? raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
        return colorRow(title, geometryKey: geometryKey, value: styleBinding(key, fallback: nil), defaultColor: automatic,
                        mixed: Set(colors).count > 1, canReset: colors.contains { $0 != nil })
    }

    private func colorRow(_ title: String, geometryKey: String? = nil, value: Binding<String?>, defaultColor: Color,
                          mixed: Bool = false, canReset: Bool? = nil) -> some View {
        let key = geometryKey ?? title.lowercased().replacingOccurrences(of: " ", with: "-")
        return InspectorColorField(store: store, title: title, value: value, automatic: defaultColor, palette: activePalette,
                            mixed: mixed, canReset: canReset ?? (value.wrappedValue != nil))
            .id(ColorControlIdentity(title: key, sheet: store.sheet.id, topics: store.selection))
            .snapshotGeometry("inspector.color." + key)
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>, mixed: Bool = false) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(InspectorSwitchStyle(mixed: mixed))
            .accessibilityLabel(title)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func styleFlagBinding(_ key: WritableKeyPath<TopicStyle, Bool>, styles: [TopicStyle]) -> Binding<Bool> {
        let base = styleBinding(key, fallback: false)
        let enabled = !styles.isEmpty && styles.allSatisfy { $0[keyPath: key] }
        return Binding(get: { enabled }, set: { base.wrappedValue = $0 })
    }

    private func taskTrackingBinding() -> Binding<Bool> {
        let base = singleTopicBinding(\.task, fallback: nil)
        return Binding(get: { base.wrappedValue != nil }, set: { enabled in
            if enabled {
                if base.wrappedValue == nil { base.wrappedValue = TaskInfo() }
            } else {
                base.wrappedValue = nil
            }
        })
    }

    private var taskProgressMenu: some View {
        let progress = taskProgressBinding()
        // Resolve a parent rollup once, rather than traversing its subtree for every row.
        let current = progress.wrappedValue
        return Menu {
            ForEach(progressValues, id: \.self) { value in
                Button {
                    progress.wrappedValue = value
                } label: {
                    if current == value {
                        Label("\(value)%", systemImage: "checkmark")
                    } else {
                        Text("\(value)%")
                    }
                }
            }
        } label: {
            InspectorMenuLabel(title: "\(current)%")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(localizedChinese ? "任务进度" : "Task progress")
        .accessibilityValue("\(current)%")
    }

    private func taskProgressBinding() -> Binding<Int> {
        let id = representativeID
        let sheetID = store.sheet.id
        return Binding(get: {
            guard let id,
                  let sheet = store.workbook.sheets.first(where: { $0.id == sheetID }) else { return 0 }
            return sheet.find(id)?.derivedTaskProgress ?? 0
        }, set: { progress in
            guard let id else { return }
            store.transact { book in
                guard let index = book.sheets.firstIndex(where: { $0.id == sheetID }) else { return }
                book.sheets[index].setTaskProgress(progress, for: id)
            }
        })
    }

    private var inlineStructures: some View {
        let sheet = store.sheet
        let selectedBranches = store.selection.subtracting([sheet.root.id])
        let branchScope = browserBranchScope && !selectedBranches.isEmpty
        let overrides = branchScope
            ? Set(sheet.allTopics.filter { selectedBranches.contains($0.id) }.map(\.skeleton))
            : Set<Skeleton?>()
        let mixed = overrides.count > 1
        let selected: Skeleton? = branchScope
            ? (overrides.count == 1 ? overrides.first.flatMap { $0 } : nil)
            : sheet.root.skeleton ?? sheet.skeleton
        let query = structureQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = [Skeleton.mindmap, .clockwise, .counterclockwise, .left, .right]
        let ordered = first + Skeleton.allCases.filter { !first.contains($0) }
        let matching = ordered.filter { skeleton in
            query.isEmpty || [skeleton.title, skeleton.family, skeleton.rawValue, skeleton.explanation]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            HStack(spacing: 6) {
                Text(branchScope ? l10n.branchStructure : l10n.mapStructure)
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 0)
                Text(l10n.layoutsCount(matching.count))
                    .font(.system(size: 10))
                    .foregroundStyle(MindMapTheme.secondaryText)
            }
            if !selectedBranches.isEmpty {
                HStack(spacing: MindMapTheme.Spacing.xs) {
                    Button { browserBranchScope = false } label: {
                        Text(l10n.wholeMap).frame(maxWidth: .infinity)
                            .frame(height: MindMapTheme.Metrics.minimumHitTarget)
                    }
                    .buttonStyle(InspectorTileStyle(selected: !branchScope))
                    .accessibilityAddTraits(!branchScope ? .isSelected : [])
                    Button { browserBranchScope = true } label: {
                        Text(l10n.selectedBranches).frame(maxWidth: .infinity)
                            .frame(height: MindMapTheme.Metrics.minimumHitTarget)
                    }
                    .buttonStyle(InspectorTileStyle(selected: branchScope))
                    .accessibilityAddTraits(branchScope ? .isSelected : [])
                }
                .font(MindMapTheme.Typography.toolbar)
                .snapshotGeometry("inspector.structure.scope")
            }
            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.search, size: MindMapTheme.Metrics.opticalIcon)
                    .foregroundStyle(MindMapTheme.secondaryText)
                TextField(l10n.searchStructures, text: $structureQuery)
                    .font(MindMapTheme.Typography.control)
                    .textFieldStyle(.plain)
                    .focused($structureSearchFocused)
                    .accessibilityLabel(l10n.searchStructures)
                if !structureQuery.isEmpty {
                    Button { structureQuery = "" } label: {
                        MindMapIcon(.close, size: 12)
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .frame(width: MindMapTheme.Metrics.minimumHitTarget, height: MindMapTheme.Metrics.minimumHitTarget)
                    }
                    .buttonStyle(MindMapPressStyle())
                    .accessibilityLabel(l10n.clearStructureSearch)
                }
            }
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .frame(height: MindMapTheme.Metrics.minimumHitTarget)
            .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
                    .strokeBorder(structureSearchFocused ? MindMapTheme.selection : MindMapTheme.border,
                                  lineWidth: MindMapTheme.Stroke.border)
            }
            .onExitCommand {
                guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else {
                    return
                }
                if !structureQuery.isEmpty { structureQuery = "" }
                else {
                    structureSearchFocused = false
                    withAnimation(navigationAnimation) { structureBrowser = false }
                }
            }
            if branchScope {
                Button {
                    setSelectedBranchStructure(nil)
                } label: {
                    HStack(spacing: MindMapTheme.Spacing.sm) {
                        MindMapIcon(.subtopic, size: MindMapTheme.Metrics.opticalIcon)
                        Text(l10n.inheritFromParent)
                        Spacer(minLength: MindMapTheme.Spacing.xxs)
                        if selected == nil && !mixed { MindMapIcon(.check, size: 14) }
                    }
                    .font(MindMapTheme.Typography.caption.weight(.medium))
                    .padding(MindMapTheme.Spacing.sm)
                }
                .buttonStyle(InspectorTileStyle(selected: selected == nil && !mixed))
                .accessibilityAddTraits(selected == nil && !mixed ? .isSelected : [])
            }
            if matching.isEmpty {
                Text(l10n.noMatchingStructures)
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, MindMapTheme.Spacing.xl)
            }
            ForEach(["Mind Maps", "Hierarchy", "Timelines", "Cause & Effect", "Tables"], id: \.self) { group in
                let structures = matching.filter { $0.family == group }
                if !structures.isEmpty {
                    VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                        Text(l10n.structureFamily(group)).font(MindMapTheme.Typography.section)
                            .foregroundStyle(MindMapTheme.secondaryText)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: MindMapTheme.Spacing.sm), count: 2),
                                  spacing: MindMapTheme.Spacing.sm) {
                            ForEach(structures, id: \.self) { skeleton in
                                structureCard(skeleton, selected: !mixed && selected == skeleton, branchScope: branchScope)
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .snapshotGeometry("inspector.structure.grid")
    }

    private func structureCard(_ skeleton: Skeleton, selected: Bool, branchScope: Bool) -> some View {
        let label = l10n.skeletonTitle(skeleton)
        return Button {
            if branchScope { setSelectedBranchStructure(skeleton) }
            else { setSheetStructure(skeleton) }
        } label: {
            VStack(spacing: 4) {
                InspectorStructureThumbnail(
                    skeleton: skeleton,
                    palette: activePalette,
                    monochrome: true,
                    monochromeInk: surface.primaryText,
                    accentRootColor: surface.selection
                )
                .frame(height: 60)
                .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.ThemeThumbnail.innerRadius, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if selected {
                        MindMapIcon(.check, size: 10)
                            .foregroundStyle(Color.white)
                            .frame(width: MindMapTheme.ThemeThumbnail.checkmarkBadgeSize,
                                   height: MindMapTheme.ThemeThumbnail.checkmarkBadgeSize)
                            .background(surface.selection, in: Circle())
                            .shadow(color: Color.black.opacity(0.22), radius: 2, y: 1)
                            .padding(4)
                            .accessibilityHidden(true)
                    }
                }
                Text(label)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? surface.selection : surface.primaryText.opacity(0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 1)
            }
            .padding(4)
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.ThemeThumbnail.cornerRadius, style: .continuous))
        }
        .buttonStyle(ThemeCardButtonStyle(selected: selected))
        .mindMapPointingHand()
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .snapshotGeometry("inspector.structure.card." + skeleton.rawValue)
    }

    private var selectedAnnotationIdentity: String {
        guard let annotation = store.selectedAnnotation else { return "" }
        switch annotation {
        case .boundary(let id): return "boundary:\(id.uuidString)"
        case .relationship(let id): return "relationship:\(id.uuidString)"
        case .summary(let id): return "summary:\(id.uuidString)"
        case .callout(let id): return "callout:\(id.uuidString)"
        }
    }

    private func detailField(_ label: String, value: Binding<String>, prompt: String, multiline: Bool = false,
                             validation: ((String) -> String?)? = nil) -> some View {
        InspectorCommitField(store: store, label: label, value: value, prompt: prompt, multiline: multiline,
                             validation: validation)
            .id(label + "|" + (representativeID?.uuidString ?? "") + "|" + selectedAnnotationIdentity + "|" + store.sheet.id.uuidString)
            .snapshotGeometry("inspector.field." + label.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    private static let cachedSystemFonts: [String] = {
        let preferred = ["PingFang SC", "SF Pro Text", "Helvetica Neue", "Avenir Next", "Hiragino Sans", "Georgia", "Menlo", "Times New Roman", "Arial"]
        let available = NSFontManager.shared.availableFontFamilies.sorted()
        var seen = Set<String>()
        var result: [String] = []
        for name in preferred where available.contains(name) && seen.insert(name).inserted {
            result.append(name)
        }
        for name in available where seen.insert(name).inserted {
            result.append(name)
        }
        return result
    }()

    private var fontChoices: [String] {
        var names = Self.cachedSystemFonts
        if let name = representativeTopic?.style.fontName, !name.isEmpty, !names.contains(name) {
            names.insert(name, at: 0)
        }
        return names
    }
    private var fontSizes: [Double] {
        var sizes: [Double] = [8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 48, 64, 72]
        if let value = representativeTopic?.style.fontSize, value.isFinite, value > 0, !sizes.contains(value) { sizes.append(value); sizes.sort() }
        return sizes
    }
    private var opacityValues: [Double] {
        var values = (0...10).map { Double($0) / 10 }
        if let value = representativeTopic?.style.fillOpacity, value.isFinite,
           (0...1).contains(value), !values.contains(value) { values.append(value); values.sort() }
        return values
    }
    private var borderWidths: [Double] {
        var values: [Double] = [0, 0.5, 1, 1.5, 2, 3, 4, 5, 6, 8, 10, 12]
        if let value = representativeTopic?.style.borderWidth, value.isFinite,
           (0...12).contains(value), !values.contains(value) { values.append(value); values.sort() }
        return values
    }

    private var lineWidths: [Double] {
        var widths: [Double] = [0.5, 1, 1.5, 2, 3, 4, 5, 6, 8, 10, 12]
        if let value = representativeTopic?.style.lineWidth, value.isFinite, !widths.contains(value) { widths.append(value); widths.sort() }
        return widths
    }
    private var progressValues: [Int] {
        var values = Array(stride(from: 0, through: 100, by: 10))
        if let current = representativeTopic?.derivedTaskProgress {
            if !values.contains(current) { values.append(current); values.sort() }
        }
        return values
    }

    // MindStore.selectedID sorts UUID strings; avoid repeating that work for
    // every control when thousands of topics are selected. The root is the
    // preferred representative for whole-map selections.
    private var representativeID: UUID? {
        let sheet = store.sheet
        return store.selection.contains(sheet.root.id) ? sheet.root.id : store.selection.first
    }
    private var representativeTopic: Topic? {
        representativeID.flatMap { store.sheet.find($0) }
    }

    private var activePalette: ThemePalette { ThemePalette.lookup(store.sheet.theme) }
    // Rendering may fall back for an imported/custom name; selection must not.
    private var identifiedPalette: ThemePalette? { ThemePalette.named(store.sheet.theme) }
    private var currentThemeName: String {
        if let palette = identifiedPalette {
            return l10n.themeName(palette)
        }
        return l10n.customTheme
    }

    private var themePalettes: [ThemePalette] {
        let palettes = ThemePalette.all
        guard let leadingThemeID,
              let leading = palettes.first(where: { $0.id == leadingThemeID }) else { return palettes }
        // Reveal the current theme on entry, then keep card positions stable as
        // the user browses. Frost and other late presets stay easy to locate.
        return [leading] + palettes.filter { $0.id != leadingThemeID }
    }

    // Match CanvasNode's depth and branch assignment for attached and floating trees.
    private func automaticContext(for id: UUID) -> (depth: Int, branch: Int)? {
        let sheet = store.sheet
        if id == sheet.root.id { return (depth: 0, branch: 0) }
        var stack: [(topic: Topic, depth: Int, branch: Int)] = [(sheet.root, 0, 0)]
        for (index, topic) in sheet.floating.enumerated() { stack.append((topic, 0, index + 1)) }
        while let current = stack.popLast() {
            if current.topic.id == id { return (current.depth, current.branch) }
            for (index, child) in current.topic.children.enumerated().reversed() {
                stack.append((child, current.depth + 1, current.depth == 0 ? index : current.branch))
            }
        }
        return nil
    }

    /// Display aliases mirror the canvas without rewriting imported document data.
    private func displayShape(_ value: String) -> String {
        let shape: String
        switch value.lowercased() {
        case "plain", "text": shape = "none"
        case "line": shape = "underline"
        default: shape = value.lowercased()
        }
        // The renderer applies text-only paint rules before choosing a node path.
        if shape.contains("underline") { return "underline" }
        if shape.contains("none") { return "none" }
        if shape == "bracket" { return "bracket" }
        if shape.contains("ellipse") || shape.contains("oval") || shape.contains("circle") { return "ellipse" }
        if shape.contains("diamond") || shape.contains("rhombus") { return "diamond" }
        if ["parallelogram", "hexagon", "cloud", "callout"].contains(shape) { return shape }
        if shape.contains("rect") && !shape.contains("round") { return "rectangle" }
        if shape.contains("pill") || shape.contains("capsule") { return "pill" }
        return "rounded"
    }

    private func displayAlignment(_ value: String?) -> String {
        switch value?.lowercased() {
        case "left": return "left"
        case "right": return "right"
        default: return "center"
        }
    }

    private struct AutomaticColors {
        let fill: Color
        let border: Color
        let text: Color
    }

    /// Imported render defaults follow the formats accepted by MapCanvas.
    /// The editable color field normalizes short RGBA before writing it.
    private func rendererColor(_ value: String?) -> NSColor? {
        guard var raw = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if raw.hasPrefix("#") { raw.removeFirst() }
        guard raw.count == 3 || raw.count == 6 || raw.count == 8,
              let color = Color(inspectorHex: raw) else { return nil }
        return NSColor(color)
    }

    private var isAdaptiveDarkCanvasActive: Bool {
        guard colorScheme == .dark && adaptiveDarkCanvas else { return false }
        guard store.sheet.options.background == nil else { return false }
        let basePaper = rendererColor(activePalette.canvas) ?? .white
        let lum = basePaper.usingColorSpace(.deviceRGB).map {
            $0.redComponent * 0.2126 + $0.greenComponent * 0.7152 + $0.blueComponent * 0.0722
        } ?? 1.0
        return lum >= 0.4
    }

    private var effectiveCanvasDefaultColor: Color {
        if isAdaptiveDarkCanvasActive {
            return Color(nsColor: CanvasHostSurface.darkAdaptivePaper.nsColor)
        }
        return Color(inspectorHex: activePalette.canvas) ?? .white
    }

    /// Resolve the three automatic swatches from a single topic-context traversal.
    /// Intrinsic color alpha stays visible; fill opacity is a separate style value.
    private func automaticColors(for topic: Topic) -> AutomaticColors {
        let sheet = store.sheet
        let palette = activePalette
        let root = topic.id == sheet.root.id
        let context = automaticContext(for: topic.id) ?? (depth: root ? 0 : 2, branch: 0)
        let shape = displayShape(topic.style.shape)
        let plain = shape == "underline" || shape == "none" || shape == "bracket"
        let adaptiveDark = isAdaptiveDarkCanvasActive
        let paper = adaptiveDark
            ? CanvasHostSurface.darkAdaptivePaper.nsColor
            : (rendererColor(sheet.options.background) ?? rendererColor(palette.canvas) ?? .white)
        let rootFill = rendererColor(palette.root) ?? .systemIndigo
        let rootInk = rendererColor(palette.rootText) ?? .white
        let topicInk = adaptiveDark
            ? CanvasHostSurface.darkAdaptiveInk.nsColor
            : (rendererColor(palette.topicText) ?? .labelColor)
        let branches = palette.branches.compactMap { rendererColor($0) }
        let branchIndex = sheet.options.rainbow ? max(0, context.branch) : 0
        let branch: NSColor = branches.isEmpty ? .systemIndigo : branches[branchIndex % branches.count]
        let dark = paper.usingColorSpace(.deviceRGB).map {
            $0.redComponent * 0.2126 + $0.greenComponent * 0.7152 + $0.blueComponent * 0.0722 < 0.4
        } ?? false
        // Explicit border overrides never affect the branch-derived fill.
        let defaultFill: NSColor = root ? rootFill
            : context.depth == 1 ? branch.withAlphaComponent(dark ? 0.20 : 0.17) : paper
        // Composite translucent automatic branch tints over paper so the Fill well
        // displays the exact rendered fill color on canvas instead of a checkerboard.
        let renderedDefaultFill = compositeOverPaper(defaultFill, paper: paper)
        let baseFill = rendererColor(topic.style.fill) ?? defaultFill
        let opacity = CGFloat(max(0, min(1, topic.style.fillOpacity ?? 1)))
        let actualFill = baseFill.withAlphaComponent(baseFill.alphaComponent * opacity)
        let preferredInk = root && !plain ? rootInk : topicInk
        let text = contrastingAutomaticInk(
            preferredInk, on: plain ? paper : actualFill, paper: paper,
            adjust: topic.style.fill != nil || topic.style.fillOpacity != nil || sheet.options.background != nil
        )
        return AutomaticColors(
            fill: plain ? .clear : Color(nsColor: renderedDefaultFill),
            // Show the automatic source color, like an explicit Border swatch.
            // The renderer applies its hierarchy-dependent outline attenuation.
            border: Color(nsColor: root ? baseFill : branch),
            text: Color(nsColor: text)
        )
    }

    private func compositeOverPaper(_ foreground: NSColor, paper: NSColor) -> NSColor {
        guard let fg = foreground.usingColorSpace(.sRGB),
              let bg = paper.usingColorSpace(.sRGB) else { return foreground }
        let a = fg.alphaComponent
        guard a < 0.999 else { return fg }
        let inv = 1.0 - a
        return NSColor(
            srgbRed: fg.redComponent * a + bg.redComponent * inv,
            green: fg.greenComponent * a + bg.greenComponent * inv,
            blue: fg.blueComponent * a + bg.blueComponent * inv,
            alpha: 1.0
        )
    }

    private func contrastingAutomaticInk(_ preferred: NSColor, on fill: NSColor,
                                         paper: NSColor, adjust: Bool) -> NSColor {
        guard adjust, let fill = fill.usingColorSpace(.sRGB),
              let paper = paper.usingColorSpace(.sRGB),
              let text = preferred.usingColorSpace(.sRGB) else { return preferred }
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        func luminance(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGFloat {
            0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        let alpha = fill.alphaComponent
        let background = luminance(fill.redComponent * alpha + paper.redComponent * (1 - alpha),
                                   fill.greenComponent * alpha + paper.greenComponent * (1 - alpha),
                                   fill.blueComponent * alpha + paper.blueComponent * (1 - alpha))
        func contrast(_ ink: CGFloat) -> CGFloat {
            (max(background, ink) + 0.05) / (min(background, ink) + 0.05)
        }
        let foreground = luminance(text.redComponent, text.greenComponent, text.blueComponent)
        if contrast(foreground) >= 4.5 { return preferred }
        let dark = rendererColor("#172033") ?? .black
        let darkContrast = contrast(luminance(23.0 / 255, 32.0 / 255, 51.0 / 255))
        let whiteContrast = contrast(1)
        if max(darkContrast, whiteContrast) >= 4.5 {
            return darkContrast >= whiteContrast ? dark : .white
        }
        // Measure the same ink that is painted. Mid-gray fills may require
        // true black when neither the branded dark nor white reaches 4.5:1.
        return contrast(0) >= whiteContrast ? .black : .white
    }


    private func setSheetStructure(_ skeleton: Skeleton) {
        guard commitInspectorInput() else { return }
        InspectorStructureActions.setMap(skeleton, in: store)
    }

    private func setSelectedBranchStructure(_ skeleton: Skeleton?) {
        guard commitInspectorInput() else { return }
        InspectorStructureActions.setBranches(skeleton, in: store)
    }

    private func resetAllBranchStructures(from sourceSheetID: UUID) {
        // Reject stale callbacks without dismissing a newer sheet's confirmation.
        guard structureResetSheetID == sourceSheetID, store.sheet.id == sourceSheetID else { return }
        defer {
            confirmsStructureReset = false
            structureResetSheetID = nil
        }
        InspectorStructureActions.resetBranches(in: store)
    }

    // One traversal and one transaction keep a multi-selection edit atomic.
    private func updateTopics(_ change: (inout Topic) -> Void) {
        updateTopics(store.selection, in: store.sheet.id, change)
    }

    private func updateTopics(_ selected: Set<UUID>, in sheetID: UUID, _ change: (inout Topic) -> Void) {
        guard !selected.isEmpty else { return }
        store.transact { book in
            guard let index = book.sheets.firstIndex(where: { $0.id == sheetID }) else { return }
            if selected.count == 1, let id = selected.first {
                book.sheets[index].update(id, change)
                return
            }
            func visit(_ topic: inout Topic) {
                if selected.contains(topic.id) { change(&topic) }
                for child in topic.children.indices { visit(&topic.children[child]) }
            }
            visit(&book.sheets[index].root)
            for floating in book.sheets[index].floating.indices {
                visit(&book.sheets[index].floating[floating])
            }
        }
    }

    private func styleBinding<Value>(_ key: WritableKeyPath<TopicStyle, Value>, fallback: Value) -> Binding<Value> {
        let sheetID = store.sheet.id
        let selected = store.selection
        let representative = representativeID
        // Native color panels can deliver a final change after the selection moves.
        // Read and write the captured document targets, as content fields already do.
        return Binding(get: {
            guard let representative,
                  let sheet = store.workbook.sheets.first(where: { $0.id == sheetID }),
                  let topic = sheet.find(representative) else { return fallback }
            return topic.style[keyPath: key]
        }, set: { value in
            updateTopics(selected, in: sheetID) { $0.style[keyPath: key] = value }
        })
    }

    private func sheetBinding<Value>(_ key: WritableKeyPath<Sheet, Value>) -> Binding<Value> {
        let sheetID = store.sheet.id
        let fallback = store.sheet[keyPath: key]
        return Binding(get: { store.workbook.sheets.first(where: { $0.id == sheetID })?[keyPath: key] ?? fallback },
                       set: { value in
                           guard commitInspectorInput() else { return }
                           store.transact { book in
                               if let index = book.sheets.firstIndex(where: { $0.id == sheetID }) {
                                   book.sheets[index][keyPath: key] = value
                               }
                           }
                       })
    }

    private func mapBinding<Value>(_ key: WritableKeyPath<MapOptions, Value>) -> Binding<Value> {
        let base = sheetBinding(\.options)
        return Binding(get: { base.wrappedValue[keyPath: key] }, set: { value in
            guard commitInspectorInput() else { return }
            var options = base.wrappedValue
            options[keyPath: key] = value
            base.wrappedValue = options
        })
    }

    /// Capture the originating topic and sheet so committing a focused field after
    /// a selection change cannot accidentally update the newly selected topic.
    private func singleTopicBinding<Value>(_ key: WritableKeyPath<Topic, Value>, fallback: Value) -> Binding<Value> {
        let id = representativeID
        let sheetID = store.sheet.id
        return Binding(get: {
            guard let id, let sheet = store.workbook.sheets.first(where: { $0.id == sheetID }), let topic = sheet.find(id) else { return fallback }
            return topic[keyPath: key]
        }, set: { value in
            guard let id else { return }
            store.transact { book in
                guard let index = book.sheets.firstIndex(where: { $0.id == sheetID }) else { return }
                book.sheets[index].update(id) { $0[keyPath: key] = value }
            }
        })
    }

    private func topicTextBinding(_ key: WritableKeyPath<Topic, String>) -> Binding<String> {
        singleTopicBinding(key, fallback: "")
    }

    private func optionalTextBinding(_ key: WritableKeyPath<Topic, String?>) -> Binding<String> {
        let base = singleTopicBinding(key, fallback: nil)
        return Binding(get: { base.wrappedValue ?? "" }, set: { base.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func stringListBinding(_ key: WritableKeyPath<Topic, [String]>) -> Binding<String> {
        let base = singleTopicBinding(key, fallback: [])
        let isMarkerList = key == \Topic.markers
        return Binding(get: { base.wrappedValue.joined(separator: ", ") }, set: { value in
            let separators = CharacterSet(charactersIn: ",，;；").union(.newlines)
            var seen = Set<String>()
            base.wrappedValue = value.components(separatedBy: separators).compactMap { part in
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                // Known aliases share their rendered identity; custom imported
                // markers remain intact instead of being silently discarded.
                let entry = isMarkerList ? MarkerCatalog.canonical(trimmed) : trimmed
                guard seen.insert(entry).inserted else { return nil }
                return entry
            }
        })
    }

    private func taskBinding<Value>(_ key: WritableKeyPath<TaskInfo, Value>, fallback: Value) -> Binding<Value> {
        let base = singleTopicBinding(\.task, fallback: nil)
        return Binding(get: { base.wrappedValue?[keyPath: key] ?? fallback }, set: { value in
            guard var task = base.wrappedValue else { return }
            task[keyPath: key] = value
            base.wrappedValue = task
        })
    }

    private func optionalTaskTextBinding(_ key: WritableKeyPath<TaskInfo, String?>) -> Binding<String> {
        let base = taskBinding(key, fallback: nil)
        return Binding(get: { base.wrappedValue ?? "" }, set: { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            base.wrappedValue = trimmed.isEmpty ? nil : trimmed
        })
    }
}

/// Match the task board's calendar-date interpretation. An imported ISO timestamp
/// keeps its written date; unchanged imported strings are never normalized away.
@MainActor
private enum InspectorTaskDates {
    private static let format: DateFormatter = {
        let value = DateFormatter()
        value.calendar = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = .current
        value.dateFormat = "yyyy-MM-dd"
        value.isLenient = false
        return value
    }()

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(raw.prefix(10))
        let bytes = Array(prefix.utf8)
        guard bytes.count == 10,
              bytes.enumerated().allSatisfy({ index, byte in
                  index == 4 || index == 7 ? byte == 45 : (48...57).contains(byte)
              }),
              raw.count == 10 || raw.dropFirst(10).first == "T" || raw.dropFirst(10).first == " ",
              let parsed = format.date(from: prefix),
              format.string(from: parsed) == prefix else { return nil }
        return parsed
    }

    static func string(from date: Date) -> String {
        format.string(from: date)
    }
}

/// Geometry is drawn in points; previews remain sharp on Retina displays and
/// do not depend on symbol availability or the current appearance.
private struct InspectorShapeGlyph: View {
    let shape: String
    var body: some View {
        Canvas { context, size in
            let r = CGRect(x: 4, y: 3, width: size.width - 8, height: size.height - 6)
            let stroke = StrokeStyle(lineWidth: MindMapTheme.Stroke.icon, lineCap: .round, lineJoin: .round)
            var path = Path()
            switch shape {
            case "rectangle": path.addRect(r)
            case "ellipse": path.addEllipse(in: r)
            case "diamond":
                path.move(to: CGPoint(x: r.midX, y: r.minY))
                path.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                path.addLine(to: CGPoint(x: r.midX, y: r.maxY))
                path.addLine(to: CGPoint(x: r.minX, y: r.midY))
                path.closeSubpath()
            case "pill": path.addRoundedRect(in: r, cornerSize: CGSize(width: r.height / 2, height: r.height / 2))
            case "parallelogram":
                let cut = r.height * 0.28
                path.addLines([CGPoint(x: r.minX + cut, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                               CGPoint(x: r.maxX - cut, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
                path.closeSubpath()
            case "hexagon":
                let cut = r.height * 0.28
                path.addLines([CGPoint(x: r.minX + cut, y: r.minY), CGPoint(x: r.maxX - cut, y: r.minY),
                               CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX - cut, y: r.maxY),
                               CGPoint(x: r.minX + cut, y: r.maxY), CGPoint(x: r.minX, y: r.midY)])
                path.closeSubpath()
            case "cloud":
                path.move(to: CGPoint(x: r.minX + r.width * 0.15, y: r.maxY - 1))
                path.addQuadCurve(to: CGPoint(x: r.minX + r.width * 0.13, y: r.midY - 1), control: CGPoint(x: r.minX - 3, y: r.maxY - 1))
                path.addQuadCurve(to: CGPoint(x: r.midX, y: r.minY + 2), control: CGPoint(x: r.minX + r.width * 0.22, y: r.minY - 4))
                path.addQuadCurve(to: CGPoint(x: r.maxX - r.width * 0.16, y: r.midY - 1), control: CGPoint(x: r.maxX - r.width * 0.28, y: r.minY - 4))
                path.addQuadCurve(to: CGPoint(x: r.maxX - r.width * 0.14, y: r.maxY - 1), control: CGPoint(x: r.maxX + 3, y: r.maxY - 2))
                path.closeSubpath()
            case "bracket":
                path.addLines([CGPoint(x: r.minX + 5, y: r.minY), CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX + 5, y: r.maxY)])
                path.move(to: CGPoint(x: r.maxX - 5, y: r.minY))
                path.addLines([CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.maxX - 5, y: r.maxY)])
            case "callout":
                let bottom = r.maxY - 4
                path.addLines([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                               CGPoint(x: r.maxX, y: bottom), CGPoint(x: r.midX, y: bottom),
                               CGPoint(x: r.midX - 5, y: r.maxY), CGPoint(x: r.midX - 5, y: bottom),
                               CGPoint(x: r.minX, y: bottom)])
                path.closeSubpath()
            case "underline":
                path.move(to: CGPoint(x: r.minX, y: r.maxY))
                path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            case "none": break
            default: path.addRoundedRect(in: r, cornerSize: CGSize(width: 4, height: 4))
            }
            context.stroke(path, with: .foreground, style: stroke)
            if shape == "underline" || shape == "none" {
                var glyph = Path()
                glyph.move(to: CGPoint(x: r.midX - 6, y: r.midY - 2))
                glyph.addLine(to: CGPoint(x: r.midX + 6, y: r.midY - 2))
                glyph.move(to: CGPoint(x: r.midX - 3, y: r.midY + 2))
                glyph.addLine(to: CGPoint(x: r.midX + 3, y: r.midY + 2))
                context.stroke(glyph, with: .foreground, style: stroke)
            }
        }
        .accessibilityHidden(true)
    }
}

private enum InspectorBranchChoice: String, CaseIterable, Identifiable {
    case curve, straight, elbow
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

private struct InspectorBranchGlyph: View {
    let choice: InspectorBranchChoice
    var body: some View {
        Canvas { context, size in
            let start = CGPoint(x: 3, y: size.height - 4)
            let end = CGPoint(x: size.width - 3, y: 4)
            var p = Path()
            p.move(to: start)
            switch choice {
            case .curve:
                p.addCurve(to: end, control1: CGPoint(x: size.width * 0.65, y: start.y), control2: CGPoint(x: size.width * 0.35, y: end.y))
            case .straight: p.addLine(to: end)
            case .elbow:
                p.addLine(to: CGPoint(x: size.width / 2, y: start.y))
                p.addLine(to: CGPoint(x: size.width / 2, y: end.y))
                p.addLine(to: end)
            }
            context.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: MindMapTheme.Stroke.icon, lineCap: .round, lineJoin: .round))
            for point in [start, end] {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 1.7, y: point.y - 1.7, width: 3.4, height: 3.4)), with: .foreground)
            }
        }
        .accessibilityHidden(true)
    }
}

// Shared inspector controls and color editing live in InspectorControls.swift
// and InspectorColorField.swift. Captured bindings remain owned by this view.

/// Shared by the scope controls and the isolated native inspector QA harness.
/// Both operations are one undoable store transaction; branch selection never
/// changes the sheet-level skeleton, even if the central topic is also selected.
@MainActor
enum InspectorStructureActions {
    static func setMap(_ skeleton: Skeleton, in store: MindStore) {
        guard store.sheet.skeleton != skeleton || store.sheet.root.skeleton != nil else { return }
        store.setMapSkeleton(skeleton)
    }

    static func setBranches(_ skeleton: Skeleton?, in store: MindStore) {
        let selected = store.selection.subtracting([store.sheet.root.id])
        guard !selected.isEmpty else { return }
        if selected.count == 1, let id = selected.first {
            guard let topic = store.sheet.find(id), topic.skeleton != skeleton else { return }
            store.setBranchSkeleton(skeleton)
            return
        }
        guard store.sheet.allTopics.contains(where: { selected.contains($0.id) && $0.skeleton != skeleton }) else { return }
        // Traverse once for multi-selection instead of N independent tree searches.
        store.modifySheet { sheet in
            func visit(_ topic: inout Topic) {
                if selected.contains(topic.id) { topic.skeleton = skeleton }
                for index in topic.children.indices { visit(&topic.children[index]) }
            }
            for index in sheet.root.children.indices { visit(&sheet.root.children[index]) }
            for index in sheet.floating.indices { visit(&sheet.floating[index]) }
        }
        store.fitRequest += 1
    }

    static func resetBranches(in store: MindStore) {
        let rootID = store.sheet.root.id
        guard store.sheet.allTopics.contains(where: { $0.id != rootID && $0.skeleton != nil }) else { return }
        store.modifySheet { sheet in
            func reset(_ topic: inout Topic) {
                topic.skeleton = nil
                for index in topic.children.indices { reset(&topic.children[index]) }
            }
            for index in sheet.root.children.indices { reset(&sheet.root.children[index]) }
            for index in sheet.floating.indices { reset(&sheet.floating[index]) }
        }
        store.fitRequest += 1
    }
}

/// Dedicated gallery card style for Color Theme previews: crisp hairline frame when unselected,
/// smooth hover border highlight, and a tight 2pt accent selection ring when active.
@MainActor
private struct ThemeCardButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        ThemeCardButtonBody(label: configuration.label, selected: selected, pressed: configuration.isPressed)
    }
}

@MainActor
private struct ThemeCardButtonBody<Label: View>: View {
    let label: Label
    let selected: Bool
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface

    private var quietMotion: Bool {
        !enabled || reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        let isHovered = enabled && hovered
        let isPressed = enabled && pressed
        let shape = RoundedRectangle(cornerRadius: MindMapTheme.ThemeThumbnail.cornerRadius, style: .continuous)
        let strokeColor: Color = selected
            ? surface.selection
            : (isHovered ? surface.primaryText.opacity(0.28) : surface.separator)
        let strokeWidth: CGFloat = selected
            ? MindMapTheme.ThemeThumbnail.selectionRingWidth
            : MindMapTheme.hairline(for: displayScale)

        return label
            .background {
                shape.fill(isPressed ? surface.pressedFill : (isHovered && !selected ? surface.hoverFill : surface.controlFill.opacity(0.45)))
            }
            .overlay {
                shape.strokeBorder(strokeColor, lineWidth: strokeWidth)
                    .allowsHitTesting(false)
            }
            .shadow(color: isHovered && !selected ? Color.black.opacity(0.08) : .clear, radius: 5, y: 1.5)
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(isPressed && !quietMotion ? 0.98 : 1)
            .onHover { hovered = $0 && enabled }
            .onChange(of: enabled) { _, active in
                if !active { hovered = false }
            }
            .onDisappear { hovered = false }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: isHovered)
            .animation(MindMapMotion.animation(isPressed ? MindMapMotion.press : MindMapMotion.reflow,
                                            reduceMotion: quietMotion), value: isPressed)
            .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: quietMotion), value: selected)
            .transaction { transaction in
                if quietMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

/// Centralized localization table for `InspectorView`.
/// Standalone `aexus-mind` (`zh == false`) renders English; embedded AexusReader Study Mode (`zh == true`) renders Chinese.
private struct InspectorL10n {
    let zh: Bool

    private func t(_ en: String, _ cn: String) -> String { zh ? cn : en }

    // Tabs
    var tabStyle: String { t("Style", "样式") }
    var tabMap: String { t("Map", "导图") }
    var tabSkeleton: String { t("Skeleton", "结构") }
    var inspectorSection: String { t("Inspector section", "格式检查器") }
    var selectTopicToEditStyle: String { t("Select a topic to edit its style", "选择一个主题以编辑样式") }

    // Map tab
    var colorTheme: String { t("Color Theme", "配色主题") }
    var adaptiveDarkThemeNote: String { t("Auto-adapts light themes in Dark Mode", "暗色模式下自动适配浅色主题") }
    var backgroundAndTheme: String { t("Background & Theme", "背景与主题") }
    var background: String { t("Background", "背景颜色") }
    var adaptiveDarkCanvas: String { t("Adaptive dark canvas", "自适应深色画布") }
    var rainbowBranches: String { t("Rainbow branches", "彩虹分支") }
    var globalFont: String { t("Global Font", "全局字体") }
    var systemDefault: String { t("System Default", "系统默认") }
    var systemFont: String { t("System", "系统默认") }
    var mapLayoutAndOptions: String { t("Map Layout & Options", "导图布局与选项") }
    var autoBalance: String { t("Auto balance", "自动平衡") }
    var compactMap: String { t("Compact map", "紧凑导图") }
    var freePositioning: String { t("Free positioning", "自由布局") }
    var allowTopicOverlap: String { t("Allow topic overlap", "允许主题重叠") }
    var taperedLines: String { t("Tapered lines", "渐细连线") }
    var showMarkerLegend: String { t("Show marker legend", "显示图标图例") }
    var numbering: String { t("Numbering", "编号") }
    var none: String { t("None", "无") }
    var fitMapToWindow: String { t("Fit Map to Window", "适应窗口") }
    var sheet: String { t("Sheet", "画布") }
    var name: String { t("Name", "名称") }
    var sheetNamePrompt: String { t("Sheet name", "画布名称") }
    var topics: String { t("Topics", "主题数") }
    var relationships: String { t("Relationships", "联系数") }
    func branchOverrides(_ count: Int) -> String {
        zh ? "\(count) 处分支结构覆盖" : "\(count) branch overrides"
    }
    var resetEllipsis: String { t("Reset…", "重置…") }
    var removeBranchOverridesTitle: String { t("Remove all branch structure overrides?", "移除所有分支结构覆盖？") }
    var useMapStructureEverywhere: String { t("Use map structure everywhere", "全部恢复为导图结构") }
    var cancel: String { t("Cancel", "取消") }
    var removeBranchOverridesMessage: String {
        t("All branches will inherit the map's layout. You can undo this change.",
          "所有分支将继承导图默认布局，此操作可撤销。")
    }

    // Style tab
    var centralTopic: String { t("Central Topic", "中心主题") }
    var topic: String { t("Topic", "主题") }
    func topicsSelected(_ count: Int) -> String {
        zh ? "已选中 \(count) 个主题" : "\(count) Topics Selected"
    }
    var untitledTopic: String { t("Untitled Topic", "未命名主题") }
    var quickStyle: String { t("Quick Style", "快捷样式") }
    func quickStyleTitle(_ preset: QuickStylePreset) -> String {
        switch preset {
        case .veryImportant: return t("Urgent", "紧急")
        case .important: return t("Important", "重要")
        case .crossOut: return t("Cross", "删除线")
        case .default: return t("Default", "默认")
        }
    }
    var shape: String { t("Shape", "形状") }
    var mixedShapes: String { t("Mixed shapes", "多种形状") }
    var fill: String { t("Fill", "填充") }
    var opacity: String { t("Opacity", "不透明度") }
    var fillOpacity: String { t("Fill opacity", "填充不透明度") }
    var auto: String { t("Auto", "自动") }
    var border: String { t("Border", "边框") }
    var width: String { t("Width", "线宽") }
    var borderWidth: String { t("Border width", "边框线宽") }
    var pattern: String { t("Pattern", "线型") }
    var borderPattern: String { t("Border pattern", "边框线型") }
    func linePattern(_ raw: String) -> String {
        switch raw.lowercased() {
        case "solid": return t("Solid", "实线")
        case "dashed": return t("Dashed", "虚线")
        case "dotted": return t("Dotted", "点线")
        default: return raw.capitalized
        }
    }
    var fixedWidth: String { t("Fixed width", "固定宽度") }
    var text: String { t("Text", "文字") }
    var fontFamily: String { t("Font family", "字体") }
    var fontSize: String { t("Font size", "字号") }
    var weight: String { t("Weight", "字重") }
    var fontWeight: String { t("Font weight", "字重") }
    func fontWeightTitle(_ raw: String) -> String {
        switch raw.lowercased() {
        case "light": return t("Light", "细体")
        case "regular": return t("Regular", "常规")
        case "medium": return t("Medium", "中等")
        case "semibold": return t("Semibold", "半粗")
        case "bold": return t("Bold", "粗体")
        case "heavy": return t("Heavy", "特粗")
        default: return raw.capitalized
        }
    }
    var bold: String { t("Bold", "加粗") }
    var italic: String { t("Italic", "斜体") }
    var underline: String { t("Underline", "下划线") }
    var strikethrough: String { t("Strikethrough", "删除线") }
    var align: String { t("Align", "对齐") }
    var textCase: String { t("Case", "大小写") }
    var textColor: String { t("Text Color", "文字颜色") }
    var branch: String { t("Branch", "分支") }
    func branchChoice(_ choice: InspectorBranchChoice) -> String {
        switch choice {
        case .curve: return t("Curve", "曲线")
        case .elbow: return t("Elbow", "折线")
        case .straight: return t("Straight", "直线")
        }
    }
    var branchColor: String { t("Branch Color", "分支颜色") }
    var branchPattern: String { t("Branch pattern", "分支线型") }
    var branchLineWidth: String { t("Branch line width", "分支线宽") }
    var taperedBranch: String { t("Tapered branch", "渐细分支") }
    var handDrawnBranch: String { t("Hand-drawn branch", "手绘风格") }
    var details: String { t("Details", "详情") }
    var task: String { t("Task", "任务") }
    var trackTask: String { t("Track task", "启用任务") }
    var progress: String { t("Progress", "进度") }
    var subtaskProgressHint: String {
        t("Changing progress also updates this topic's subtasks.", "修改进度将同步更新子任务。")
    }
    var assignee: String { t("Assignee", "负责人") }
    var start: String { t("Start", "开始") }
    var due: String { t("Due", "截止") }
    var copyStyle: String { t("Copy Style", "复制样式") }
    var pasteStyle: String { t("Paste Style", "粘贴样式") }
    var updateSameLevel: String { t("Update Same Level", "更新同级样式") }
    var resetStyle: String { t("Reset Style", "重置样式") }
    var selectATopic: String { t("Select a topic", "请选择一个主题") }
    var selectATopicHint: String {
        t("Choose a topic on the map to edit its format.", "在导图上点选主题以编辑其样式。")
    }

    // Skeleton tab
    var mapStructure: String { t("Map Structure", "导图结构") }
    var branchStructure: String { t("Branch Structure", "分支结构") }
    func layoutsCount(_ count: Int) -> String {
        zh ? "\(count) 种布局" : "\(count) layouts"
    }
    var wholeMap: String { t("Whole map", "全图") }
    var selectedBranches: String { t("Selected branches", "当前分支") }
    var searchStructures: String { t("Search structures", "搜索结构") }
    var clearStructureSearch: String { t("Clear structure search", "清除搜索") }
    var inheritFromParent: String { t("Inherit from parent", "继承父级结构") }
    var noMatchingStructures: String { t("No matching structures", "无匹配的结构") }
    func structureFamily(_ family: String) -> String {
        switch family {
        case "Mind Maps": return t("Mind Maps", "思维导图")
        case "Hierarchy": return t("Hierarchy", "层级结构")
        case "Timelines": return t("Timelines", "时间轴")
        case "Cause & Effect": return t("Cause & Effect", "因果鱼骨")
        case "Tables": return t("Tables", "矩阵表格")
        default: return family
        }
    }
    func skeletonTitle(_ skeleton: Skeleton) -> String {
        if zh {
            switch skeleton {
            case .mindmap: return "思维导图"
            case .clockwise: return "顺时针导图"
            case .counterclockwise: return "逆时针导图"
            case .left: return "向左导图"
            case .right: return "向右导图"
            case .logic: return "向右逻辑图"
            case .logicLeft: return "向左逻辑图"
            case .bracket: return "向右括号图"
            case .bracketLeft: return "向左括号图"
            case .organization: return "向下组织架构"
            case .organizationUp: return "向上组织架构"
            case .tree: return "向右树状图"
            case .treeLeft: return "向左树状图"
            case .timelineHorizontal: return "水平时间轴"
            case .timelineHorizontalUp: return "向上时间轴"
            case .timelineHorizontalDown: return "向下时间轴"
            case .timelineVertical: return "垂直时间轴"
            case .fishboneLeft: return "向左鱼骨图"
            case .fishboneRight: return "向右鱼骨图"
            case .matrix: return "行矩阵图"
            case .matrixColumn: return "列矩阵图"
            case .treeTable: return "水平树形表格"
            case .treeTableVertical: return "垂直树形表格"
            }
        }
        switch skeleton {
        case .mindmap: return "Balanced"
        case .clockwise: return "Clockwise"
        case .counterclockwise: return "Counterclockwise"
        case .left: return "Left"
        case .right: return "Right"
        case .logic: return "Logic · Right"
        case .logicLeft: return "Logic · Left"
        case .bracket: return "Brace · Right"
        case .bracketLeft: return "Brace · Left"
        case .organization: return "Org · Down"
        case .organizationUp: return "Org · Up"
        case .tree: return "Tree · Right"
        case .treeLeft: return "Tree · Left"
        case .timelineHorizontal: return "Horizontal"
        case .timelineHorizontalUp: return "Horizontal · Up"
        case .timelineHorizontalDown: return "Horizontal · Down"
        case .timelineVertical: return "Vertical"
        case .fishboneLeft: return "Fishbone · Left"
        case .fishboneRight: return "Fishbone · Right"
        case .matrix: return "Matrix · Rows"
        case .matrixColumn: return "Matrix · Columns"
        case .treeTable: return "Tree Table · Horiz."
        case .treeTableVertical: return "Tree Table · Vert."
        }
    }

    // Details & Shapes & Menus
    var mixed: String { t("Mixed", "混合") }
    var detailTitle: String { t("Title", "标题") }
    var detailTitlePrompt: String { t("Topic title", "主题标题") }
    var detailLabels: String { t("Labels", "标签") }
    var detailMarkers: String { t("Markers", "图标") }
    var commaSeparatedPrompt: String { t("Separate with commas", "用逗号分隔") }
    var detailLink: String { t("Link", "链接") }
    var detailEquation: String { t("Equation", "公式") }
    var detailCallout: String { t("Callout", "标注") }
    var detailCalloutPrompt: String { t("Callout text", "标注文本") }
    var detailNotes: String { t("Notes", "笔记") }
    var detailNotesPrompt: String { t("Add notes…", "添加笔记…") }
    var multiTopicDetailsHint: String {
        t("Select a single topic to edit its content. Formatting controls apply to all selected topics.",
          "选中单个主题以编辑内容，样式控件将应用到全部已选主题。")
    }
    func shapeTitle(_ raw: String, fallback: String) -> String {
        guard zh else { return fallback }
        switch raw {
        case "rounded": return "圆角矩形"
        case "rectangle": return "矩形"
        case "ellipse": return "椭圆"
        case "diamond": return "菱形"
        case "pill": return "胶囊"
        case "parallelogram": return "平行四边形"
        case "hexagon": return "六边形"
        case "cloud": return "云朵"
        case "bracket": return "大括号"
        case "callout": return "标注"
        case "underline": return "下划线"
        case "none": return "无边框"
        default: return fallback
        }
    }

    // Annotation inspector
    var annotation: String { t("Annotation", "批注") }
    var boundary: String { t("Boundary", "外框") }
    var boundaryStyle: String { t("Boundary Style", "外框样式") }
    var boundaryTitlePrompt: String { t("Boundary title", "外框标题") }
    var deleteBoundary: String { t("Delete Boundary", "删除外框") }
    func boundaryShapeTitle(_ raw: String) -> String {
        switch raw.lowercased() {
        case "rounded": return t("Rounded", "圆角")
        case "rectangle": return t("Rectangle", "矩形")
        case "wave": return t("Wave", "波浪")
        case "scallop": return t("Scallop", "扇贝")
        case "tension": return t("Tension", "张力")
        default: return raw.capitalized
        }
    }
    var relationship: String { t("Relationship", "联系") }
    var relationshipStyle: String { t("Relationship Style", "联系样式") }
    var label: String { t("Label", "标签") }
    var relationshipLabelPrompt: String { t("Relationship label", "联系标签") }
    var color: String { t("Color", "颜色") }
    var startArrow: String { t("Start Arrow", "起点箭头") }
    var endArrow: String { t("End Arrow", "终点箭头") }
    var resetControlPoints: String { t("Reset Control Points", "重置控制点") }
    var deleteRelationship: String { t("Delete Relationship", "删除联系") }
    func lineShapeTitle(_ raw: String) -> String {
        switch raw.lowercased() {
        case "curve": return t("Curve", "曲线")
        case "straight": return t("Straight", "直线")
        default: return raw.capitalized
        }
    }
    func arrowTitle(_ raw: String) -> String {
        switch raw.lowercased() {
        case "none": return t("None", "无")
        case "arrow": return t("Arrow", "箭头")
        case "dot": return t("Dot", "圆点")
        case "diamond": return t("Diamond", "菱形")
        default: return raw.capitalized
        }
    }
    var summary: String { t("Summary", "概要") }
    var summaryStyle: String { t("Summary Style", "概要样式") }
    var summaryTextPrompt: String { t("Summary text", "概要文本") }
    var brace: String { t("Brace", "括号") }
    var deleteSummary: String { t("Delete Summary", "删除概要") }
    func braceShapeTitle(_ raw: String) -> String {
        switch raw.lowercased() {
        case "curly": return t("Curly", "花括号")
        case "square": return t("Square", "方括号")
        case "round": return t("Round", "圆括号")
        case "angled": return t("Angled", "折角括号")
        default: return raw.capitalized
        }
    }
    var calloutStyle: String { t("Callout Style", "标注样式") }
    var resetPosition: String { t("Reset Position", "重置位置") }
    var deleteCallout: String { t("Delete Callout", "删除标注") }

    // Theme names (all 15 palettes + Custom)
    var customTheme: String { t("Custom", "自定义") }
    func themeName(_ palette: ThemePalette) -> String {
        guard zh else { return palette.name }
        switch palette.id {
        case "aurora": return "极光"
        case "classic": return "经典"
        case "midnight": return "午夜"
        case "paper": return "纸墨"
        case "ocean": return "蔚蓝"
        case "forest": return "森语"
        case "lavender": return "薰衣草"
        case "monochrome": return "黑白"
        case "sunset": return "日落"
        case "morandi": return "莫兰迪"
        case "academic": return "学术"
        case "candy": return "糖果"
        case "frost": return "晨霜"
        case "neon": return "霓虹夜"
        case "graphite": return "石墨"
        default: return palette.name
        }
    }
    func themeAccessibilityLabel(_ name: String) -> String {
        zh ? "\(name) 配色主题" : "\(name) theme"
    }
}
