import SwiftUI
import AppKit
import MarginCore
import MindMapEngine

// MARK: - Reading appearance and study layout
// The MN4 manual's reading-settings animation uses a plain five-part theme row.
// Its iPad geometry is not used as a macOS measurement. This native popover keeps
// the existing reader and study actions, with secondary controls under More Settings.

@MainActor
public struct ThemeAppearancePopoverView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isMoreSettingsExpanded = false
    @State private var pendingSmartCrop: SmartCropUpdate? = nil

    private struct SmartCropUpdate: Equatable, Sendable {
        let token: UUID
        let documentID: String
        let enabled: Bool
    }

    public init(store: MarginWorkspaceStore, initiallyExpanded: Bool = false) {
        self.store = store
        self._isMoreSettingsExpanded = State(initialValue: initiallyExpanded)
    }

    private var palette: MarginThemePalette { store.palette }
    private var hasDocument: Bool { store.activeDocument?.isTrashed == false }
    private var isPDFDocument: Bool { hasDocument && store.activeDocument?.format == .pdf }
    private var isEPUBDocument: Bool { hasDocument && store.activeDocument?.format == .epub }
    private var supportsTwoPageReading: Bool { isPDFDocument || isEPUBDocument }
    private var supportsPagedReading: Bool {
        guard let document = store.activeDocument, !document.isTrashed else { return false }
        switch document.format {
        case .pdf, .epub, .markdown: return true
        case .image, .media: return false
        }
    }

    private static let zoomRange: ClosedRange<Double> = {
        let definition = try? MarginPreferenceCatalog.definition(for: "reader.zoom")
        return (definition?.minimum ?? 0.25)...(definition?.maximum ?? 5.0)
    }()

    private var isStudyWorkspace: Bool {
        guard case let .studySet(studySetID) = store.activeRoute else { return false }
        return store.activeStudySet?.id == studySetID && store.activeStudySet?.isTrashed == false
    }

    // Canonical 5-theme order shared across Reader, Library, Study, and Review.
    private let themeOrder: [ThemePreset] = ThemePreset.canonicalPickerOrder

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            brightnessControls
                .disabled(!hasDocument)
            readingModeSection
                .disabled(!supportsPagedReading)
            themeSection
            if isEPUBDocument {
                epubTypographySection
            }

            Button {
                withAnimation(reduceMotion ? nil : WorkspaceMotion.panelSpring) {
                    isMoreSettingsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Text(isMoreSettingsExpanded ? "收起设置" : "更多设置")
                        .font(MarginTokens.Typography.toolbarItem())
                    MarginMN4Icon(.chevronDown, size: 10, lineWidth: 1.4)
                        .rotationEffect(.degrees(isMoreSettingsExpanded ? 180 : 0))
                }
                .foregroundStyle(palette.secondaryText.color)
                .frame(maxWidth: .infinity, minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(MarginTactileButtonStyle(palette: palette, cornerRadius: MarginTokens.Radius.control))
            .accessibilityIdentifier("study.appearance.more")
            .accessibilityValue(isMoreSettingsExpanded ? "已展开" : "已收起")
            .help(isMoreSettingsExpanded ? "收起更多设置" : "展开更多设置")

            if isMoreSettingsExpanded {
                WorkspaceHairline(.horizontal, palette: palette)
                let expandedContent = VStack(alignment: .leading, spacing: 10) {
                    if isEPUBDocument {
                        epubParagraphSection
                    } else {
                        zoomControls
                            .disabled(!hasDocument)
                    }
                    WorkspaceHairline(.horizontal, palette: palette)
                    readerVisibilityOptions
                    WorkspaceHairline(.horizontal, palette: palette)
                    readingOptions
                    if isStudyWorkspace {
                        WorkspaceHairline(.horizontal, palette: palette)
                        studyLayoutSection
                    }
                    WorkspaceHairline(.horizontal, palette: palette)
                    colorSection
                }
                .padding(.trailing, 2)
                .padding(.bottom, 4)

                ScrollView(.vertical, showsIndicators: true) {
                    expandedContent
                }
                .frame(maxHeight: isEPUBDocument ? 220 : 280)
                .transition(.opacity)
            }
        }
        .padding(14)
        .frame(width: 352)
        .frame(maxHeight: 540)
        .mn4PopoverChrome(palette: palette)
        // Preserve these identifiers for existing document/study snapshot consumers.
        .accessibilityIdentifier("study.appearance")
        .accessibilityLabel(isStudyWorkspace ? "学习集阅读设置" : "文档阅读设置")
    }

    private var brightnessControls: some View {
        HStack(spacing: 10) {
            Text("文档亮度")
                .font(MarginTokens.Typography.toolbarItem())
                .foregroundStyle(palette.primaryText.color)
                .fixedSize()

            Slider(value: $store.readerBrightness, in: 0.25...1.0)
                .tint(palette.accent.color)
                .accessibilityLabel("文档亮度")
                .accessibilityValue("\(Int(round(store.readerBrightness * 100)))%")
                .accessibilityIdentifier("study.appearance.brightness")
                .help("调整文档阅读区域的亮度")

            Button {
                store.readerBrightness = 1.0
            } label: {
                Text("\(Int(round(store.readerBrightness * 100)))%")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(width: 40, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
            .accessibilityLabel("恢复文档原始亮度")
            .accessibilityIdentifier("study.appearance.brightness.reset")
            .help("恢复原始亮度")
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 10) {
            Text("缩放")
                .font(MarginTokens.Typography.toolbarItem())
                .foregroundStyle(palette.primaryText.color)

            Spacer(minLength: 8)

            Button {
                store.readerZoomScale = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, round((store.readerZoomScale - 0.15) * 100) / 100))
            } label: {
                MarginMN4Icon(.minus, size: 15, lineWidth: 1.5)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: 0, height: 28))
            .disabled(store.readerZoomScale <= Self.zoomRange.lowerBound)
            .accessibilityLabel("缩小文档")
            .accessibilityIdentifier("study.appearance.zoom.out")
            .help("缩小文档")

            Button {
                store.readerZoomScale = 1.0
            } label: {
                Text("\(Int(round(store.readerZoomScale * 100)))%")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.primaryText.color)
                    .frame(minWidth: 46, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
            .accessibilityLabel("恢复文档缩放为 100%")
            .accessibilityValue("\(Int(round(store.readerZoomScale * 100)))%")
            .accessibilityIdentifier("study.appearance.zoom.reset")
            .help("重置为 100%")

            Button {
                store.readerZoomScale = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, round((store.readerZoomScale + 0.15) * 100) / 100))
            } label: {
                MarginMN4Icon(.plus, size: 15, lineWidth: 1.5)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: 0, height: 28))
            .disabled(store.readerZoomScale >= Self.zoomRange.upperBound)
            .accessibilityLabel("放大文档")
            .accessibilityIdentifier("study.appearance.zoom.in")
            .help("放大文档")
        }
    }

    private var readingModeSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("翻页模式")
            // Official BookDirHorizonN / BookDirVerticalN are the two directions.
            // A spread is an option of paginated reading, not a third direction.
            MN4AppearanceSegmentedPicker(
                items: [
                    MN4SegmentedItem(
                        id: ReaderDisplayMode.singlePage,
                        title: "翻页阅读",
                        tooltip: isPDFDocument ? "横向逐页阅读" : "按阅读区域逐屏翻页"
                    ),
                    MN4SegmentedItem(
                        id: ReaderDisplayMode.continuous,
                        title: "竖向阅读",
                        tooltip: "竖向连续滚动阅读"
                    )
                ],
                selection: (!supportsPagedReading || store.readerDisplayMode == .continuous) ? .continuous : .singlePage,
                palette: palette
            ) { mode in
                guard supportsPagedReading else { return }
                // Selecting the already-active direction keeps the PDF spread option.
                if mode == .singlePage, store.readerDisplayMode == .twoPage, supportsTwoPageReading {
                    return
                }
                store.readerDisplayMode = mode
            }
            .accessibilityIdentifier("study.appearance.readingMode")

            if supportsTwoPageReading {
                let isVerticalPDF = isPDFDocument && store.readerDisplayMode == .continuous
                MN4CleanSwitchRow(
                    "双页模式",
                    isOn: Binding(
                        get: {
                            isVerticalPDF
                                ? store.readerTwoPageContinuous
                                : (store.readerDisplayMode == .twoPage)
                        },
                        set: { enabled in
                            guard supportsTwoPageReading else { return }
                            if isVerticalPDF {
                                store.readerTwoPageContinuous = enabled
                            } else {
                                store.readerDisplayMode = enabled ? .twoPage : .singlePage
                            }
                        }
                    ),
                    palette: palette
                )
                .disabled(!isPDFDocument && store.readerDisplayMode == .continuous)
                .accessibilityIdentifier("study.appearance.twoPage")
                .help(isVerticalPDF
                      ? "竖向连续滚动时并排显示相邻两页"
                      : "同时显示相邻的两页")
            } else if hasDocument && !supportsPagedReading {
                Text("图片可缩放与拖动查看")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
            }
        }
    }

    private var themeSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("主题")
            MN4AppearanceSegmentedPicker(
                items: themeOrder.map { preset in
                    let title = preset.canonicalShortTitle
                    return MN4SegmentedItem(id: preset, title: title, tooltip: title)
                },
                selection: store.theme,
                palette: palette
            ) { preset in
                // The store persists and publishes the change for every reader surface.
                // Avoid a global palette animation while document tiles update.
                store.theme = preset
            }
            .accessibilityIdentifier("study.appearance.theme")
        }
    }

    private var epubTypographySection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                sectionTitle("字体")
                Spacer(minLength: 8)
                MN4CustomPopoverPicker(
                    selection: $store.readerEPUBFontFamily,
                    options: Self.epubFontChoices.map {
                        MN4PopoverPickerOption(value: $0.id, title: $0.title)
                    },
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 148,
                    buttonHeight: 26
                )
                .frame(width: 120)
                .accessibilityIdentifier("study.appearance.epub.fontFamily")
                .accessibilityLabel("EPUB 字体")
            }
            epubMetricRow(
                "字号", value: $store.readerEPUBFontSize,
                range: 10...40, step: 1,
                valueLabel: "\(Int(store.readerEPUBFontSize))",
                identifier: "fontSize"
            )
            epubMetricRow(
                "行距", value: $store.readerEPUBLineSpacing,
                range: 1...2.4, step: 0.05,
                valueLabel: String(format: "%.2f", store.readerEPUBLineSpacing),
                identifier: "lineSpacing"
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.appearance.epub.typography")
    }

    private struct EPUBFontChoice: Identifiable {
        let id: String
        let title: String
    }

    private static let epubFontChoices: [EPUBFontChoice] = [
        EPUBFontChoice(id: "system", title: "系统字体"),
        EPUBFontChoice(id: "serif", title: "衬线字体"),
        EPUBFontChoice(id: "sans", title: "无衬线字体"),
        EPUBFontChoice(id: "rounded", title: "圆体"),
        EPUBFontChoice(id: "monospaced", title: "等宽字体")
    ]

    private var epubParagraphSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            epubMetricRow(
                "页边距", value: $store.readerEPUBMargin,
                range: 16...100, step: 2,
                valueLabel: "\(Int(store.readerEPUBMargin))",
                identifier: "margin"
            )
            epubMetricRow(
                "段间距", value: $store.readerEPUBParagraphSpacing,
                range: 0...2, step: 0.1,
                valueLabel: String(format: "%.1f", store.readerEPUBParagraphSpacing),
                identifier: "paragraphSpacing"
            )
            MN4CleanSwitchRow("两端对齐", isOn: $store.readerEPUBJustified, palette: palette)
                .accessibilityIdentifier("study.appearance.epub.justified")
            Button("恢复默认排版") {
                store.readerEPUBFontFamily = "system"
                store.readerEPUBFontSize = 16
                store.readerEPUBLineSpacing = 1.5
                store.readerEPUBParagraphSpacing = 0.6
                store.readerEPUBMargin = 52
                store.readerEPUBJustified = true
            }
            .font(MarginTokens.Typography.toolbarItem())
            .buttonStyle(.plain)
            .foregroundStyle(palette.accent.color)
            .frame(maxWidth: .infinity, minHeight: 26)
            .workspacePointingHand()
            .accessibilityIdentifier("study.appearance.epub.reset")
        }
    }

    private func epubMetricRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        valueLabel: String,
        identifier: String
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(MarginTokens.Typography.toolbarItem())
                .foregroundStyle(palette.primaryText.color)
                .frame(width: 48, alignment: .leading)
            // Round inside the binding setter rather than passing `step:` to macOS Slider
            // so macOS renders a clean continuous track without cluttered vertical tick marks.
            Slider(
                value: Binding(
                    get: { value.wrappedValue },
                    set: { newValue in
                        let stepped = (newValue / step).rounded() * step
                        value.wrappedValue = min(range.upperBound, max(range.lowerBound, stepped))
                    }
                ),
                in: range
            )
                .tint(palette.accent.color)
                .accessibilityLabel("EPUB \(title)")
                .accessibilityValue(valueLabel)
                .accessibilityIdentifier("study.appearance.epub.\(identifier)")
            Text(valueLabel)
                .font(MarginTokens.Typography.microNumeric)
                .foregroundStyle(palette.secondaryText.color)
                .frame(width: 36, alignment: .trailing)
        }
        .frame(minHeight: 26)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(MarginTokens.Typography.toolbarItem())
            .foregroundStyle(palette.primaryText.color)
    }

    private var readerVisibilityOptions: some View {
        VStack(alignment: .leading, spacing: 4) {
            MN4CleanSwitchRow(
                "显示滚动条",
                subtitle: "阅读进度与前后视图跳转",
                isOn: $store.readerShowsProgress,
                palette: palette
            )
            .disabled(!hasDocument || store.isReaderImmersive)
            .accessibilityIdentifier("study.appearance.showsProgress")

            MN4CleanSwitchRow(
                "显示标注",
                subtitle: "摘录与手写标注",
                isOn: $store.readerShowsAnnotations,
                palette: palette
            )
            .disabled(!hasDocument)
            .accessibilityIdentifier("study.appearance.showsAnnotations")

            MN4CleanSwitchRow(
                "显示书页查找器",
                subtitle: "目录、缩略图、书签、手写与卡片",
                isOn: $store.isLeftDrawerOpen,
                palette: palette
            )
            .disabled(!hasDocument || store.isReaderImmersive)
            .accessibilityIdentifier("study.appearance.showsNavigator")

            MN4CleanSwitchRow(
                "显示研究侧栏",
                isOn: $store.isResearchDrawerOpen,
                palette: palette
            )
            .disabled(!hasDocument || store.isReaderImmersive)
            .accessibilityIdentifier("study.appearance.showsResearch")

            MN4CleanSwitchRow(
                "沉浸阅读",
                subtitle: "收起工具栏与侧栏，专注文档",
                isOn: $store.isReaderImmersive,
                palette: palette
            )
            .disabled(!hasDocument)
            .accessibilityIdentifier("study.appearance.immersive")
        }
    }

    private var readingOptions: some View {
        VStack(alignment: .leading, spacing: 4) {
            MN4CleanSwitchRow(
                MarginMN4Strings.Theme.darkImageColorCorrection,
                isOn: $store.darkModePreserveImageColors,
                palette: palette
            )

            MN4CleanSwitchRow(
                "回忆模式",
                subtitle: "遮挡荧光标记与重点挖空",
                isOn: $store.recallMaskEnabled,
                palette: palette
            )

            if let activeDoc = store.activeDocument, activeDoc.format == .pdf {
                MN4CleanSwitchRow(
                    MarginMN4Strings.Theme.smartCropMargins,
                    isOn: Binding(
                        get: {
                            if let pendingSmartCrop, pendingSmartCrop.documentID == activeDoc.id {
                                return pendingSmartCrop.enabled
                            }
                            return activeDoc.smartCropEnabled
                        },
                        set: { enabled in
                            setSmartCropEnabled(enabled, documentID: activeDoc.id)
                        }
                    ),
                    palette: palette
                )
                .disabled(pendingSmartCrop != nil)
            }

            if isStudyWorkspace {
                MN4CleanSwitchRow(
                    "自动添加新摘录到脑图",
                    isOn: Binding(
                        get: { store.activeStudySet?.autoAddToMindMap ?? true },
                        set: { value in
                            guard isStudyWorkspace else { return }
                            store.updateActiveStudySet { $0.autoAddToMindMap = value }
                        }
                    ),
                    palette: palette
                )
                MN4CleanSwitchRow(
                    "自动识别截图中的文字",
                    isOn: Binding(
                        get: { store.activeStudySet?.autoOCR ?? false },
                        set: { value in
                            guard isStudyWorkspace else { return }
                            store.updateActiveStudySet { $0.autoOCR = value }
                        }
                    ),
                    palette: palette
                )
                MN4CleanSwitchRow(
                    "新摘录作为选中卡片的子节点",
                    isOn: Binding(
                        get: { store.activeStudySet?.autoInsertAsChild ?? true },
                        set: { value in
                            guard isStudyWorkspace else { return }
                            store.updateActiveStudySet { $0.autoInsertAsChild = value }
                        }
                    ),
                    palette: palette
                )
            }
        }
    }

    private func setSmartCropEnabled(_ enabled: Bool, documentID: String) {
        guard pendingSmartCrop == nil else { return }
        guard let document = store.activeDocument,
              document.id == documentID,
              !document.isTrashed,
              document.format == .pdf else {
            store.showToast("当前 PDF 文档已不可用")
            return
        }
        guard document.smartCropEnabled != enabled else { return }

        let update = SmartCropUpdate(token: UUID(), documentID: documentID, enabled: enabled)
        pendingSmartCrop = update
        Task { @MainActor in
            // Keep the originating document even if the active tab changes while saving.
            _ = await store.updateDocumentSmartCrop(
                documentID: update.documentID,
                enabled: update.enabled
            )
            if pendingSmartCrop?.token == update.token {
                pendingSmartCrop = nil
            }
        }
    }

    private var studyLayoutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("分屏与脑图")
                Spacer(minLength: 8)
                Button(MarginMN4Strings.MindMap.fitToScreen) {
                    guard isStudyWorkspace else { return }
                    store.triggerMindMapFitAll()
                }
                .font(MarginTokens.Typography.caption)
                .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: 6, height: 26))
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                spacing: 6
            ) {
                splitQuickChip(.leftMapRightDoc, title: "左脑图 · 右文档", icon: .splitLeftMapRightDoc, defaultRatio: 0.54)
                splitQuickChip(.leftDocRightMap, title: "左文档 · 右脑图", icon: .splitLeftDocRightMap, defaultRatio: 0.46)
                splitQuickChip(.topDocBottomMap, title: "上文档 · 下脑图", icon: .splitTopDocBottomMap, defaultRatio: 0.50)
                splitQuickChip(.topMapBottomDoc, title: "上脑图 · 下文档", icon: .splitTopMapBottomDoc, defaultRatio: 0.50)
            }

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 6
            ) {
                ForEach(MindMapLayoutStyle.allCases, id: \.self) { style in
                    let isCurrent = store.activeStudySet?.layoutStyle == style
                    Button {
                        applyMindMapLayout(style)
                    } label: {
                        HStack(spacing: 4) {
                            MarginMN4Icon(style.mn4IconKind, size: 15, lineWidth: 1.5)
                            Text(mn4LayoutTitle(for: style))
                                .font(MarginTokens.Typography.caption.weight(isCurrent ? .medium : .regular))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(WorkspaceToolbarButtonStyle(
                        isSelected: isCurrent,
                        palette: palette,
                        horizontalPadding: 4,
                        height: 28
                    ))
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                }
            }
        }
    }

    private var colorSection: some View {
        let activeSwatch = MarginTokens.swatch(store.activeColorIndex)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                sectionTitle(isStudyWorkspace ? "摘录与分支颜色" : "摘录颜色")
                Spacer(minLength: 8)
                Text(activeSwatch.name)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
            }

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8),
                spacing: 8
            ) {
                ForEach(MarginTokens.highlightPalette) { swatch in
                    let selected = store.activeColorIndex == swatch.index
                    Button {
                        store.activeColorIndex = swatch.index
                        if isStudyWorkspace, !store.selectedNodeIDs.isEmpty {
                            store.batchColorNodes(store.selectedNodeIDs, colorIndex: swatch.index)
                        }
                    } label: {
                        MarginMN4SwatchDot(
                            colorIndex: swatch.index,
                            size: 22,
                            isSelected: selected,
                            onDarkSurface: palette.isDark
                        )
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .workspacePointingHand()
                    .accessibilityLabel(swatch.name)
                    .accessibilityValue(selected ? "已选择" : "未选择")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(swatch.name)
                }
            }
        }
    }

    private func splitQuickChip(
        _ orientation: SplitOrientation,
        title: String,
        icon: MarginMN4IconKind,
        defaultRatio: Double
    ) -> some View {
        let viewMode = store.activeStudySet?.viewMode
        let isSelected = store.activeStudySet?.splitOrientation == orientation
            && (viewMode == .splitDocAndMindMap || viewMode == .splitDocAndOutline)
        return Button {
            guard isStudyWorkspace else { return }
            mn4ApplySplitOrientation(orientation, defaultRatio: defaultRatio, in: store)
        } label: {
            HStack(spacing: 4) {
                MarginMN4Icon(icon, size: 15, lineWidth: 1.5)
                Text(title)
                    .font(MarginTokens.Typography.caption.weight(isSelected ? .medium : .regular))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: isSelected,
            palette: palette,
            horizontalPadding: 4,
            height: 28
        ))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func mn4LayoutTitle(for style: MindMapLayoutStyle) -> String {
        switch style {
        case .treeRight: return MarginMN4Strings.MindMap.layoutClassicTree
        case .framework: return MarginMN4Strings.MindMap.layoutFramework
        case .treeDown: return MarginMN4Strings.MindMap.layoutBalancedDown
        case .radial: return MarginMN4Strings.MindMap.layoutRadial
        case .freeform: return MarginMN4Strings.MindMap.layoutFreeform
        }
    }

    private func applyMindMapLayout(_ style: MindMapLayoutStyle) {
        guard isStudyWorkspace else { return }
        store.applyCanvasLayoutStyle(style)
        store.mindMapCenterTrigger = UUID()
    }
}

// Equal-width native-style segments keep the five theme labels on a single row.
// Colors come only from the active semantic palette, including Sepia and Green.
@MainActor
private struct MN4AppearanceSegmentedPicker<ID: Hashable>: View {
    let items: [MN4SegmentedItem<ID>]
    let selection: ID
    let palette: MarginThemePalette
    let onSelect: (ID) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: ID? = nil

    init(
        items: [MN4SegmentedItem<ID>],
        selection: ID,
        palette: MarginThemePalette,
        onSelect: @escaping (ID) -> Void
    ) {
        self.items = items
        self.selection = selection
        self.palette = palette
        self.onSelect = onSelect
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isSelected = item.id == selection
                let isHovered = hoveredID == item.id

                Button {
                    onSelect(item.id)
                } label: {
                    Text(item.title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                    .fill(palette.segmentedActiveThumb.color)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                            .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                                    }
                            } else if isHovered {
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                    .fill(palette.hoverFill.color)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredID = isEnabled && hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
                }
                .animation(reduceMotion ? nil : WorkspaceMotion.microHover, value: isHovered)
                .workspacePointingHand()
                .accessibilityLabel(item.title)
                .accessibilityValue(isSelected ? "已选择" : "未选择")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .help(item.tooltip)

                if index < items.count - 1 {
                    let nextIsSelected = items[index + 1].id == selection
                    Rectangle()
                        .fill((isSelected || nextIsSelected) ? Color.clear : palette.divider.color)
                        .frame(width: MarginTokens.Stroke.hairline, height: 13)
                }
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                .fill(palette.segmentedTrack.color)
        )
        .opacity(isEnabled ? 1.0 : 0.38)
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { hoveredID = nil }
        }
        .accessibilityElement(children: .contain)
    }
}
