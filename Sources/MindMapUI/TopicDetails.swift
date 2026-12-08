import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MindMapCore

/// Rich topic content editor; commits a single undoable transaction.
@MainActor public struct TopicDetailsView:View {
    @ObservedObject var store:MindStore
    @StateObject private var equationPreview:TopicEquationPreview
    @StateObject private var notesPreview:TopicNotesPreview
    @StateObject private var hostWindow = DetailHostWindowReference()
    private let onClose:(()->Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mindMapLocalizedChinese) private var zh

    private func localizedTabTitle(_ value: String) -> String {
        guard zh else { return value }
        switch value {
        case "Notes": return "备注"
        case "Markers": return "图标"
        case "Links": return "链接"
        case "Task": return "任务"
        case "Media": return "媒体"
        case "Boundaries": return "外框"
        default: return value
        }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mindMapSurfacePalette) private var surface
    @Namespace private var tabSelection
    @State private var id:UUID?
    @State private var sourceSheetID:UUID?
    @State private var originalTopic:Topic?
    @State private var originalBoundaries:[Boundary]=[]
    @State private var boundaryDrafts:[Boundary]=[]
    @State private var title=""
    @State private var notes=""
    @State private var labels=""
    @State private var markers:[String]=[]
    @State private var customMarker=""
    @State private var link=""
    @State private var backlink=false
    @State private var linkTarget:UUID?
    @State private var equation=""
    @State private var callout=""
    @State private var image:Data?
    @State private var imagePreview:NSImage?
    @State private var imageWasEdited=false
    @State private var errorText:String?
    @State private var task:TaskInfo?
    @State private var taskProgressWasEdited=false
    @State private var taskWasRemoved=false
    @State private var tab:String

    public init(store: MindStore, initialTab: String = "Notes", onClose: (() -> Void)? = nil) {
        self.store = store
        self.onClose = onClose
        _equationPreview = StateObject(wrappedValue:TopicEquationPreview(source:store.selectedTopic?.equation ?? ""))
        _notesPreview = StateObject(wrappedValue:TopicNotesPreview(source:store.selectedTopic?.notes ?? ""))
        _tab = State(initialValue: ["Notes","Markers","Links","Task","Media","Boundaries"].contains(initialTab) ? initialTab : "Notes")
        // Seed the state before the first frame (including offscreen snapshots).
        if let topic = store.selectedTopic {
            _id = State(initialValue:topic.id)
            _sourceSheetID = State(initialValue:store.sheet.id)
            _originalTopic = State(initialValue:topic)
            let boundaries=store.sheet.boundaries.filter{$0.topics.contains(topic.id)}
            _originalBoundaries=State(initialValue:boundaries)
            _boundaryDrafts=State(initialValue:boundaries)
            _title = State(initialValue:topic.title)
            _notes = State(initialValue:topic.notes)
            _labels = State(initialValue:topic.labels.joined(separator:", "))
            _markers = State(initialValue:topic.markers)
            _link = State(initialValue:topic.link ?? "")
            _equation = State(initialValue:topic.equation ?? "")
            _callout = State(initialValue:topic.callout ?? "")
            _image = State(initialValue:topic.image)
            _imagePreview = State(initialValue:topic.image.flatMap { NSImage(data:$0) })
            if let existing=topic.task {
                _task=State(initialValue:existing)
            } else if initialTab=="Task" {
                var draft=TaskInfo()
                draft.progress=topic.derivedTaskProgress ?? 0
                _task=State(initialValue:draft)
            }
            if let value = topic.link {
                _linkTarget = State(initialValue:Self.topicLinkID(value,in:store.workbook))
            }
        }
    }

    private var motionDisabled: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }
    private var panelAnimation: Animation? {
        MindMapMotion.animation(MindMapMotion.panel, reduceMotion: motionDisabled)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            detailHeader.snapshotGeometry("details.header")
            DetailHairline()
            detailTabs
                .snapshotGeometry("details.tabs")
                .padding(.horizontal, MindMapTheme.Spacing.xl)
                .padding(.vertical, MindMapTheme.Spacing.sm)
            ZStack(alignment: .topLeading) {
                detailContent
                    .id(tab)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, MindMapTheme.Spacing.xl)
            .padding(.bottom, MindMapTheme.Spacing.lg)
            .animation(panelAnimation, value: tab)
            DetailHairline()
            detailFooter.snapshotGeometry("details.footer")
        }
        .frame(width: 700)
        // Respect the parent proposal in compact windows while keeping the native
        // sheet's preferred size. A fixed height can clip Apply below the window.
        .frame(minHeight: 440, idealHeight: 560, maxHeight: 560)
        .font(MindMapTheme.Typography.control)
        .foregroundStyle(surface.primaryText)
        .tint(surface.selection)
        .accentColor(surface.selection)
        .background(surface.chrome)
        .background { DetailHostWindowReader(reference: hostWindow) }
        .snapshotGeometry("details")
        .transaction { transaction in
            if motionDisabled {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .alert(zh ? "主题详情" : "Topic Details", isPresented: Binding(
            get: { NSApp?.activationPolicy() != .prohibited && errorText != nil },
            set: { if !$0 && NSApp?.activationPolicy() != .prohibited { errorText = nil } }
        )) {
            Button(zh ? "好" : "OK", role: .cancel) { errorText = nil }
        } message: { Text(errorText ?? "") }
        .onChange(of: equation) { _, value in equationPreview.update(value) }
        .onChange(of: notes) { _, value in
            notesPreview.update(value, immediately: snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited)
        }
    }

    private var detailHeader: some View {
        HStack(spacing: MindMapTheme.Spacing.md) {
            MindMapIcon(.topic, size: MindMapTheme.Metrics.opticalIcon)
                .foregroundStyle(MindMapTheme.secondaryText)
                .frame(width: 28, height: 28)
                .background(MindMapTheme.controlFill,
                            in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                Text(zh ? "主题详情" : "Topic Details").font(MindMapTheme.Typography.control.weight(.semibold))
                Text(title.isEmpty ? (zh ? "已选主题" : "Selected topic") : title)
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: MindMapTheme.Spacing.md)
            Button { close() } label: {
                MindMapIcon(.close, size: MindMapTheme.Metrics.opticalIcon)
            }
            .buttonStyle(DetailActionStyle(compact: true))
            .help(zh ? "关闭 (Esc)" : "Close (Esc)")
            .accessibilityLabel(zh ? "关闭主题详情" : "Close topic details")
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, MindMapTheme.Spacing.xl)
        .padding(.vertical, MindMapTheme.Spacing.md)
    }

    private func selectTab(_ value: String) {
        // Finish the current native field before replacing its view subtree.
        // Marked IME text keeps its editor and draft in place until composed.
        guard value != tab, commitDetailInput() else { return }
        tab = value
    }

    private var detailTabs: some View {
        HStack(spacing: MindMapTheme.Spacing.xxs) {
            ForEach(["Notes", "Markers", "Links", "Task", "Media", "Boundaries"], id: \.self) { value in
                let selected = tab == value
                Button { selectTab(value) } label: {
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        MindMapIcon(tabIcon(value), size: 16)
                        Text(localizedTabTitle(value)).font(MindMapTheme.Typography.section)
                    }
                    .foregroundStyle(selected ? Color.white : MindMapTheme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: MindMapTheme.Metrics.minimumHitTarget)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                                .fill(MindMapTheme.controlAccent)
                                .matchedGeometryEffect(id: "selected-detail-tab", in: tabSelection)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                }
                .buttonStyle(MindMapPressStyle())
                .accessibilityLabel(localizedTabTitle(value))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(MindMapTheme.Spacing.xxs)
        .background(MindMapTheme.controlFill,
                    in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.card, style: .continuous))
        .animation(panelAnimation, value: tab)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(zh ? "主题详情分区" : "Topic detail sections")
    }

    private func tabIcon(_ value: String) -> MindMapIcon.Name {
        switch value {
        case "Markers": return .marker
        case "Links": return .link
        case "Task": return .tasks
        case "Media": return .image
        case "Boundaries": return .boundary
        default: return .notes
        }
    }

    @ViewBuilder private var detailContent: some View {
        switch tab {
        case "Markers": markerPanel
        case "Links": linkPanel
        case "Task": taskPanel
        case "Media": mediaPanel
        case "Boundaries": boundaryPanel
        default: notesPanel
        }
    }

    private var detailFooter: some View {
        HStack(spacing: MindMapTheme.Spacing.sm) {
            if !sourceTopicExists || invalidTaskDates {
                MindMapIcon(.warning, size: 16).foregroundStyle(Color(nsColor: .systemOrange))
            }
            Text(!sourceTopicExists ? (zh ? "此主题已不在当前工作簿中。" : "This topic is no longer in the workbook.") :
                 invalidTaskDates ? (zh ? "请检查任务中的开始和截止日期。" : "Check the start and due dates in Task.") :
                 tab == "Boundaries" ? (zh ? "更改将应用到这些外框。" : "Changes apply to these boundaries.") : (zh ? "更改将应用到此主题。" : "Changes apply to this topic."))
                .font(MindMapTheme.Typography.caption)
                .foregroundStyle(MindMapTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: MindMapTheme.Spacing.sm)
            Button(zh ? "取消" : "Cancel") { close() }.buttonStyle(DetailActionStyle())
            Button(zh ? "应用" : "Apply") { commit() }
                .buttonStyle(DetailActionStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!sourceTopicExists || invalidTaskDates)
                .snapshotGeometry("details.apply")
        }
        .padding(.horizontal, MindMapTheme.Spacing.xl)
        .padding(.vertical, MindMapTheme.Spacing.md)
        .background(MindMapTheme.panel)
    }
    private func sectionCaption(_ title: String, icon: MindMapIcon.Name) -> some View {
        HStack(spacing: MindMapTheme.Spacing.xs) {
            MindMapIcon(icon, size: 16)
            Text(title).font(MindMapTheme.Typography.section)
        }
        .foregroundStyle(MindMapTheme.secondaryText)
    }

    private var notesPanel: some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            TextField(zh ? "主题标题" : "Topic title", text: $title)
                .modifier(DetailFieldChrome())
                .accessibilityLabel(zh ? "主题标题" : "Topic title")
            HStack(alignment: .top, spacing: MindMapTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                    sectionCaption(zh ? "Markdown 备注" : "Markdown notes", icon: .notes)
                    TextEditor(text: $notes)
                        .font(.system(size: 12, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(MindMapTheme.Spacing.sm)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .modifier(DetailCardChrome())
                        .accessibilityLabel(zh ? "Markdown 备注" : "Markdown notes")
                        .snapshotGeometry("details.notes.editor")
                }
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                    sectionCaption(zh ? "实时预览" : "Live preview", icon: .eye)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
                            if notesPreview.blocks.isEmpty {
                                Text(zh ? "格式化后的备注将显示在此处。" : "Your formatted notes appear here.")
                                    .font(MindMapTheme.Typography.control)
                                    .foregroundStyle(MindMapTheme.secondaryText)
                            } else {
                                ForEach(notesPreview.blocks) { block in notesBlock(block) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(MindMapTheme.Spacing.md)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(DetailCardChrome())
                    .snapshotGeometry("details.notes.preview")
                }
            }
            HStack(alignment: .top, spacing: MindMapTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                    Text(zh ? "标签" : "Labels").font(MindMapTheme.Typography.section).foregroundStyle(MindMapTheme.secondaryText)
                    TextField(zh ? "用逗号、分号或换行分隔" : "Commas, semicolons or line breaks", text: $labels)
                        .modifier(DetailFieldChrome()).accessibilityLabel(zh ? "标签" : "Labels")
                        .help(zh ? "可用中英文逗号、分号或换行分隔多个标签。" : "Separate labels with English or Chinese commas, semicolons, or line breaks.")
                }
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                    Text(zh ? "标注" : "Callout").font(MindMapTheme.Typography.section).foregroundStyle(MindMapTheme.secondaryText)
                    TextField(zh ? "添加标注" : "Add a callout", text: $callout)
                        .modifier(DetailFieldChrome()).accessibilityLabel(zh ? "标注" : "Callout")
                }
            }
        }
    }
    private func notesBlock(_ block: TopicNotesPreview.Block) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: MindMapTheme.Spacing.xs) {
            if block.listDepth > 0 {
                Text(block.marker ?? "").font(MindMapTheme.Typography.control)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .frame(minWidth: MindMapTheme.Metrics.opticalIcon, alignment: .trailing)
            }
            if let table = block.table {
                DetailMarkdownTableView(table: table)
            } else if block.thematicBreak {
                Rectangle().fill(MindMapTheme.separator)
                    .frame(height: MindMapTheme.hairline(for: displayScale))
                    .padding(.vertical, MindMapTheme.Spacing.xs)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if block.code {
                Text(block.text).font(.system(size: 12, design: .monospaced)).lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .padding(MindMapTheme.Spacing.sm)
                    .background(MindMapTheme.controlFill,
                                in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                            .strokeBorder(MindMapTheme.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            } else {
                Text(block.text)
                    .font(block.heading.map { level in
                        level == 1 ? MindMapTheme.Typography.heading : MindMapTheme.Typography.control.weight(.semibold)
                    } ?? MindMapTheme.Typography.control)
                    .lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(block.quoteDepth > 0 ? MindMapTheme.secondaryText : MindMapTheme.primaryText)
        .tint(MindMapTheme.controlAccent)
        .textSelection(.enabled)
        .padding(.leading, block.quoteDepth > 0 ? MindMapTheme.Spacing.md : 0)
        .overlay(alignment: .leading) {
            if block.quoteDepth > 0 {
                Rectangle().fill(MindMapTheme.border).frame(width: MindMapTheme.Stroke.border)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, CGFloat(max(0, min(8, block.listDepth - 1))) * MindMapTheme.Spacing.md +
                 CGFloat(max(0, min(8, block.quoteDepth - 1))) * MindMapTheme.Spacing.sm)
    }
    private struct SelectedMarker: Identifiable {
        struct ID: Hashable {
            let value: String
            let occurrence: Int
        }
        let id: ID
        var value: String { id.value }
    }

    /// Preserve distinct imported occurrences without shifting unrelated chip identities.
    private var selectedMarkers: [SelectedMarker] {
        var occurrences: [String: Int] = [:]
        return markers.map { value in
            let occurrence = occurrences[value, default: 0]
            occurrences[value] = occurrence + 1
            return SelectedMarker(id: .init(value: value, occurrence: occurrence))
        }
    }

    private var markerPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.lg) {
                HStack(alignment: .top, spacing: MindMapTheme.Spacing.md) {
                    VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                        Text(zh ? "添加图标" : "Add a Marker").font(MindMapTheme.Typography.control.weight(.semibold))
                        Text(zh ? "选择同组中的图标可替换当前图标。" : "Choose a marker in the same group to replace it.")
                            .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                    }
                    Spacer(minLength: MindMapTheme.Spacing.sm)
                    if !markers.isEmpty {
                        Button(zh ? "全部清除" : "Clear All") { markers.removeAll() }
                            .buttonStyle(DetailActionStyle())
                            .snapshotGeometry("marker.clear")
                            .transition(.opacity)
                    }
                }
                MarkerPickerView(selection: $markers)
                    .padding(MindMapTheme.Spacing.md)
                    .modifier(DetailCardChrome())
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                    HStack(spacing: MindMapTheme.Spacing.sm) {
                        sectionCaption(zh ? "已选图标" : "Selected", icon: .marker)
                        Text("\(markers.count)").font(MindMapTheme.Typography.caption)
                            .foregroundStyle(MindMapTheme.secondaryText).monospacedDigit()
                        Spacer()
                        TextField(zh ? "自定义图标标识符" : "Custom marker identifier", text: $customMarker)
                            .modifier(DetailFieldChrome())
                            .frame(width: 208)
                            .onSubmit(addCustomMarker)
                            .accessibilityLabel(zh ? "自定义图标标识符" : "Custom marker identifier")
                            .snapshotGeometry("marker.custom")
                        Button(zh ? "添加" : "Add", action: addCustomMarker)
                            .buttonStyle(DetailActionStyle())
                            .disabled(customMarker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if markers.isEmpty {
                        Text(zh ? "此主题暂无图标" : "No markers on this topic")
                            .font(MindMapTheme.Typography.caption)
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, MindMapTheme.Spacing.sm)
                            .transition(.opacity)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: MindMapTheme.Spacing.xs) {
                                ForEach(selectedMarkers) { item in
                                    selectedMarkerChip(item)
                                        .transition(.opacity.combined(with: .scale(scale: motionDisabled ? 1 : 0.96)))
                                }
                            }
                            .padding(.vertical, MindMapTheme.Spacing.xxs)
                            .animation(MindMapMotion.animation(MindMapMotion.reflow, reduceMotion: motionDisabled), value: markers)
                        }
                        .frame(height: 48)
                        .snapshotGeometry("marker.selected")
                        .transition(.opacity)
                    }
                }
            }
            .padding(.vertical, MindMapTheme.Spacing.xxs)
            .animation(panelAnimation, value: markers.isEmpty)
        }
        .scrollIndicators(.automatic)
    }

    private func selectedMarkerChip(_ marker: SelectedMarker) -> some View {
        let value = marker.value
        return HStack(spacing: MindMapTheme.Spacing.xs) {
            MarkerGlyph(value, size: MindMapTheme.Metrics.marker)
            Text(MarkerCatalog.name(for: value))
                .font(MindMapTheme.Typography.caption).lineLimit(1)
            Button { removeSelectedMarker(marker) } label: {
                MindMapIcon(.close, size: 14)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .frame(width: MindMapTheme.Metrics.minimumHitTarget, height: MindMapTheme.Metrics.minimumHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MindMapPressStyle())
            .help((zh ? "移除 " : "Remove ") + MarkerCatalog.name(for: value))
            .accessibilityLabel((zh ? "移除 " : "Remove ") + MarkerCatalog.name(for: value))
        }
        .padding(.leading, MindMapTheme.Spacing.sm)
        .background(MindMapTheme.panel,
                    in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                .strokeBorder(MindMapTheme.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
    private func removeSelectedMarker(_ marker: SelectedMarker) {
        // Imported duplicate IDs are separate chips; remove only this occurrence.
        var occurrence = 0
        for index in markers.indices where markers[index] == marker.value {
            if occurrence == marker.id.occurrence {
                markers.remove(at: index)
                return
            }
            occurrence += 1
        }
    }
    private func addCustomMarker() {
        let value=customMarker.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if !MarkerCatalog.contains(value,in:markers) { markers=MarkerCatalog.toggled(value,in:markers) }
        customMarker=""
    }
    private var linkPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.lg) {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
                    sectionCaption(zh ? "网页或文件链接" : "Web or file link", icon: .link)
                    HStack(spacing: MindMapTheme.Spacing.sm) {
                        TextField(zh ? "https://… 或 file:///…" : "https://… or file:///…", text: Binding(get: { link }, set: { value in
                            link = value
                            let target = topicLinkID(value)
                            if target != linkTarget { backlink = false }
                            linkTarget = target
                        }))
                        .modifier(DetailFieldChrome())
                        .accessibilityLabel(zh ? "网页或文件链接" : "Web or file link")
                        Button(zh ? "选择文件…" : "Choose File…") {
                            guard NSApp?.activationPolicy() != .prohibited else {
                                reportError(zh ? "隐藏渲染期间无法选择链接文件。" : "Choosing a link file is unavailable during hidden rendering.")
                                return
                            }
                            guard commitDetailInput() else { return }
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = false
                            panel.canChooseFiles = true
                            panel.allowsMultipleSelection = false
                            if panel.runModal() == .OK, let url = panel.url {
                                link = url.absoluteString; linkTarget = nil; backlink = false
                            }
                        }
                        .buttonStyle(DetailActionStyle())
                    }
                    if !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !canResolveLink {
                        Label {
                            Text(zh ? "请输入网址、文件路径、电子邮箱，或当前工作簿中的已有主题。" : "Use a web address, file, email, or an existing topic in this workbook.")
                        } icon: { MindMapIcon(.info, size: 16) }
                        .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(MindMapTheme.Spacing.lg)
                .modifier(DetailCardChrome())
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
                    sectionCaption(zh ? "链接到其他主题" : "Link to another topic", icon: .relationship)
                    Picker(zh ? "目标主题" : "Destination", selection: Binding(get: { linkTarget }, set: { value in
                        linkTarget = value
                        backlink = false
                        if let value { link = "xmind:#" + value.uuidString }
                        else if link.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("xmind:#") { link = "" }
                    })) {
                        Text(zh ? "无" : "None").tag(UUID?.none)
                        if let linkTarget, linkedSheetIndex == nil {
                            Text(zh ? "不可用的主题" : "Unavailable topic").tag(Optional(linkTarget))
                        }
                        ForEach(store.workbook.sheets) { sheet in
                            Section(sheet.title) {
                                ForEach(sheet.allTopics.filter { $0.id != id }) { topic in
                                    Text(topic.title.isEmpty ? (zh ? "未命名主题" : "Untitled Topic") : topic.title).tag(Optional(topic.id))
                                }
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: MindMapTheme.Metrics.minimumHitTarget)
                    Toggle(zh ? "同时在目标主题上创建反向链接" : "Create a return link on the destination topic", isOn: $backlink)
                        .toggleStyle(.mindMapCheckbox)
                        .disabled(linkTarget == nil || linkedSheetIndex == nil || linkTarget == id)
                    Text(zh ? "支持跨工作表互联主题。反向链接将替换目标主题当前的链接。" : "Connect topics across sheets. A return link replaces the destination topic’s current link.")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(MindMapTheme.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(DetailCardChrome())
                HStack(spacing: MindMapTheme.Spacing.sm) {
                    Button(linkTarget == nil ? (zh ? "打开链接" : "Open Link") : (zh ? "应用并跳转" : "Apply & Follow")) { follow() }
                        .buttonStyle(DetailActionStyle())
                        .disabled(!canFollowLink)
                    Button(zh ? "移除链接" : "Remove link") { link = ""; linkTarget = nil; backlink = false }
                        .buttonStyle(DetailActionStyle())
                        .disabled(link.isEmpty)
                    if linkTarget != nil {
                        Text(zh ? "跳转前会自动应用当前更改。" : "Following applies your changes.")
                            .font(MindMapTheme.Typography.caption)
                            .foregroundStyle(MindMapTheme.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, MindMapTheme.Spacing.xxs)
        }
    }
    private enum BoundaryLineChoice: String, CaseIterable, Identifiable {
        case solid, dashed, dotted
        var id: String { rawValue }
        var dash: [CGFloat] {
            switch self {
            case .solid: return []
            case .dashed: return [6, 4]
            case .dotted: return [1, 4]
            }
        }
    }

    private var boundaryPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.lg) {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                    Text(zh ? "外框样式" : "Boundary Style").font(MindMapTheme.Typography.control.weight(.semibold))
                    Text(zh ? "编辑包含当前主题的外框。" : "Edit the boundaries containing this topic.")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                }
                if boundaryDrafts.isEmpty {
                    VStack(spacing: MindMapTheme.Spacing.md) {
                        MindMapIcon(.boundary, size: MindMapTheme.Metrics.opticalIcon)
                            .foregroundStyle(MindMapTheme.controlAccent)
                            .frame(width: 40, height: 40)
                            .background(MindMapTheme.controlSelectionFill,
                                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous))
                        Text(zh ? "此主题暂无外框" : "No boundary on this topic").font(MindMapTheme.Typography.heading)
                        Text(zh ? "选中外框内的主题即可编辑其标题和线条样式。" : "Select a topic inside a boundary to edit its title and line style.")
                            .font(MindMapTheme.Typography.control)
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(MindMapTheme.Spacing.xxl)
                    .modifier(DetailCardChrome())
                } else {
                    ForEach(boundaryDrafts) { boundary in
                        boundaryCard(boundary)
                    }
                }
            }
            .padding(.vertical, MindMapTheme.Spacing.xxs)
        }
        .scrollIndicators(.automatic)
        .snapshotGeometry("details.boundaries")
    }

    private func boundaryCard(_ boundary: Boundary) -> some View {
        let available = boundaryExists(boundary.id)
        return VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                Text(zh ? "标题" : "Title").font(MindMapTheme.Typography.section)
                    .foregroundStyle(MindMapTheme.secondaryText)
                TextField(zh ? "外框标题" : "Boundary title", text: boundaryTitleBinding(boundary))
                    .modifier(DetailFieldChrome())
                    .accessibilityLabel(zh ? "外框标题" : "Boundary title")
            }
            HStack {
                Text(zh ? "线条样式" : "Line Style").font(MindMapTheme.Typography.section)
                    .foregroundStyle(MindMapTheme.secondaryText)
                Spacer()
                if selectedBoundaryLineStyle(boundary) == nil {
                    Text(zh ? "自定义" : "Custom").font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                }
            }
            HStack(spacing: MindMapTheme.Spacing.sm) {
                ForEach(BoundaryLineChoice.allCases) { choice in
                    boundaryLineButton(choice, for: boundary)
                }
            }
            if !available {
                Text(zh ? "此外框已不在导图中。" : "This boundary is no longer in the map.")
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
            }
        }
        .padding(MindMapTheme.Spacing.lg)
        .modifier(DetailCardChrome())
        .disabled(!available)
        .accessibilityElement(children: .contain)
    }

    private func boundaryLineButton(_ choice: BoundaryLineChoice, for boundary: Boundary) -> some View {
        let selected = selectedBoundaryLineStyle(boundary) == choice
        return Button {
            guard let index = boundaryDrafts.firstIndex(where: { $0.id == boundary.id }),
                  selectedBoundaryLineStyle(boundaryDrafts[index]) != choice else { return }
            if let original = originalBoundaries.first(where: { $0.id == boundary.id }),
               selectedBoundaryLineStyle(original) == choice {
                boundaryDrafts[index].lineStyle = original.lineStyle
            } else {
                boundaryDrafts[index].lineStyle = choice.rawValue
            }
        } label: {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                Canvas { context, size in
                    var line = Path()
                    line.move(to: CGPoint(x: 2, y: size.height / 2))
                    line.addLine(to: CGPoint(x: size.width - 2, y: size.height / 2))
                    context.stroke(line, with: .foreground,
                                   style: StrokeStyle(lineWidth: MindMapTheme.Stroke.icon,
                                                      lineCap: .round, dash: choice.dash))
                }
                .frame(width: 32, height: 12)
                .accessibilityHidden(true)
                let lineLabel: String = {
                    guard zh else { return choice.rawValue.capitalized }
                    switch choice {
                    case .solid: return "实线"
                    case .dashed: return "虚线"
                    case .dotted: return "点线"
                    }
                }()
                Text(lineLabel)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(DetailActionStyle(selected: selected))
        .accessibilityLabel(zh ? "\(choice == .solid ? "实线" : choice == .dashed ? "虚线" : "点线")外框" : choice.rawValue.capitalized + " boundary line")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func selectedBoundaryLineStyle(_ boundary: Boundary) -> BoundaryLineChoice? {
        // Display the legacy default without rewriting nil or unknown imported values.
        let raw = boundary.lineStyle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "dashed"
        return BoundaryLineChoice(rawValue: raw)
    }

    private func boundaryTitleBinding(_ boundary: Boundary) -> Binding<String> {
        Binding(get: {
            boundaryDrafts.first(where: { $0.id == boundary.id })?.title ?? boundary.title
        }, set: { value in
            guard let index = boundaryDrafts.firstIndex(where: { $0.id == boundary.id }) else { return }
            boundaryDrafts[index].title = value
        })
    }

    private func boundaryExists(_ boundaryID: UUID) -> Bool {
        guard let sourceSheetID,
              let sheet = store.workbook.sheets.first(where: { $0.id == sourceSheetID }) else { return false }
        return sheet.boundaries.contains { $0.id == boundaryID }
    }

    private func applyBoundaryDrafts(to sheet: inout Sheet) {
        for draft in boundaryDrafts {
            guard let original = originalBoundaries.first(where: { $0.id == draft.id }),
                  let index = sheet.boundaries.firstIndex(where: { $0.id == draft.id }) else { continue }
            if draft.title != original.title { sheet.boundaries[index].title = draft.title }
            if draft.lineStyle != original.lineStyle { sheet.boundaries[index].lineStyle = draft.lineStyle }
        }
    }

    private static let taskDateFormat:DateFormatter = {
        let format=DateFormatter()
        format.calendar=Calendar(identifier:.gregorian)
        format.locale=Locale(identifier:"en_US_POSIX")
        format.dateFormat="yyyy-MM-dd"
        return format
    }()
    private func date(_ raw:String?) -> Date? {
        guard let raw else{return nil}
        return Self.taskDateFormat.date(from:String(raw.prefix(10)))
    }
    private func taskCandidate(from liveTask:TaskInfo?)->TaskInfo? {
        if taskWasRemoved {return nil}
        guard task != originalTopic?.task else{return liveTask}
        guard let draft=task else{return nil}
        guard var candidate=liveTask else{return draft}
        // A newly opened draft has empty metadata, even when another client
        // creates the real task before Apply. Only actual field edits win.
        let baseline=originalTopic?.task ?? TaskInfo()
        if draft.start != baseline.start {candidate.start=draft.start}
        if draft.due != baseline.due {candidate.due=draft.due}
        if draft.assignee != baseline.assignee {candidate.assignee=draft.assignee}
        return candidate
    }
    private func hasInvalidTaskDates(_ candidate:TaskInfo?)->Bool {
        guard let start=date(candidate?.start),let due=date(candidate?.due) else{return false}
        return due < start
    }
    private func hasInvalidTaskDateChanges(_ candidate:TaskInfo?,comparedTo liveTask:TaskInfo?)->Bool {
        guard hasInvalidTaskDates(candidate) else{return false}
        // An imported or concurrently edited range must not lock unrelated notes,
        // media, or task metadata. Validate only the dates this Apply changes.
        return candidate?.start != liveTask?.start || candidate?.due != liveTask?.due
    }
    private var invalidTaskDates:Bool {
        guard let sourceTopic else{return false}
        return hasInvalidTaskDateChanges(taskCandidate(from:sourceTopic.task),comparedTo:sourceTopic.task)
    }
    private func updateTask(_ change:(inout TaskInfo)->Void) {
        var value=task ?? TaskInfo()
        change(&value)
        task=value
    }
    private func updateTaskProgress(_ progress:Int) {
        taskProgressWasEdited=true
        updateTask{$0.progress=max(0,min(100,progress))}
    }
    private var displayedTaskProgress: Int {
        // A pristine draft follows child-task updates made elsewhere. An
        // explicit percentage edit remains authoritative for the whole branch.
        let progress = taskProgressWasEdited
            ? (task?.progress ?? 0)
            : (sourceTopic?.derivedTaskProgress ?? task?.progress ?? 0)
        return max(0, min(100, progress))
    }
    private func addTask() {
        var value=TaskInfo()
        value.progress=sourceTopic?.derivedTaskProgress ?? 0
        task=value
        taskProgressWasEdited=false
        taskWasRemoved=false
    }
    private var taskPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.lg) {
                HStack(spacing: MindMapTheme.Spacing.md) {
                    VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                        Text(zh ? "任务详情" : "Task Details").font(MindMapTheme.Typography.control.weight(.semibold))
                        Text(zh ? "跟踪此主题的进度、日期与负责人。" : "Track progress, dates, and the owner of this topic.")
                            .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                    }
                    Spacer()
                    if task != nil {
                        Button(zh ? "移除任务" : "Remove Task", role: .destructive) {
                            task = nil; taskProgressWasEdited = false; taskWasRemoved = true
                        }
                        .buttonStyle(DetailActionStyle())
                        .transition(.opacity)
                    }
                }
                if task != nil {
                    let progress = displayedTaskProgress
                    VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
                        HStack(spacing: MindMapTheme.Spacing.md) {
                            taskProgressBadge(progress)
                            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                                Text(zh ? "进度" : "Progress").font(MindMapTheme.Typography.section)
                                ProgressView(value: Double(progress), total: 100)
                                    .tint(MindMapTheme.controlAccent)
                                    .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: progress)
                            }
                            Text("\(progress)%").font(MindMapTheme.Typography.heading).monospacedDigit()
                                .frame(minWidth: 44, alignment: .trailing)
                        }
                        Slider(value: Binding(get: { Double(progress) },
                                              set: { updateTaskProgress(Int($0.rounded())) }), in: 0...100)
                            .accessibilityLabel(zh ? "进度" : "Progress")
                        HStack(spacing: MindMapTheme.Spacing.xs) {
                            ForEach([0, 25, 50, 75, 100], id: \.self) { value in
                                Button("\(value)%") { updateTaskProgress(value) }
                                    .buttonStyle(DetailActionStyle(selected: progress == value))
                            }
                        }
                        DetailHairline()
                        TextField(zh ? "负责人" : "Assignee", text: Binding(get: { task?.assignee ?? "" },
                                                            set: { value in updateTask { $0.assignee = value } }))
                            .modifier(DetailFieldChrome())
                            .accessibilityLabel(zh ? "负责人" : "Assignee")
                        taskDateRow(zh ? "开始日期" : "Start Date", keyPath: \.start)
                        taskDateRow(zh ? "截止日期" : "Due Date", keyPath: \.due)
                        if invalidTaskDates {
                            Label {
                                Text(zh ? "截止日期不能早于开始日期。" : "Due date must not precede the start date.")
                            } icon: { MindMapIcon(.warning, size: 16) }
                            .font(MindMapTheme.Typography.caption).foregroundStyle(Color(nsColor: .systemOrange))
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(MindMapTheme.Spacing.lg)
                    .modifier(DetailCardChrome())
                    .transition(.opacity)
                } else {
                    VStack(spacing: MindMapTheme.Spacing.md) {
                        MindMapIcon(.tasks, size: MindMapTheme.Metrics.opticalIcon)
                            .foregroundStyle(MindMapTheme.controlAccent)
                            .frame(width: 40, height: 40)
                            .background(MindMapTheme.controlSelectionFill,
                                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous))
                        Text(zh ? "尚未分配任务" : "No task assigned").font(MindMapTheme.Typography.heading)
                        Text(zh ? "为此主题添加任务后，可在任务看板中统一跟踪。" : "Add a task to this topic to track it in the task board.")
                            .font(MindMapTheme.Typography.control).foregroundStyle(MindMapTheme.secondaryText)
                        Button(zh ? "添加任务" : "Add Task", action: addTask).buttonStyle(DetailActionStyle(prominent: true))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(MindMapTheme.Spacing.xxl)
                    .modifier(DetailCardChrome())
                    .transition(.opacity)
                }
            }
            .padding(.vertical, MindMapTheme.Spacing.xxs)
            .animation(panelAnimation, value: task != nil)
        }
    }

    private func taskProgressBadge(_ progress: Int) -> some View {
        Group {
            if progress >= 100 {
                MarkerGlyph("task-done", size: MindMapTheme.Metrics.marker)
                    .transition(.opacity)
            } else {
                ZStack {
                    Circle().strokeBorder(MindMapTheme.border, lineWidth: MindMapTheme.Stroke.icon)
                    Circle().trim(from: 0, to: CGFloat(max(0, progress)) / 100)
                        .stroke(MindMapTheme.controlAccent,
                                style: StrokeStyle(lineWidth: MindMapTheme.Stroke.icon, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1)
                }
                .frame(width: MindMapTheme.Metrics.marker, height: MindMapTheme.Metrics.marker)
                .transition(.opacity)
            }
        }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: progress)
        .accessibilityHidden(true)
    }

    private func taskDateRow(_ label: String, keyPath: WritableKeyPath<TaskInfo, String?>) -> some View {
        HStack(spacing: MindMapTheme.Spacing.md) {
            Toggle(label, isOn: Binding(get: { task?[keyPath: keyPath] != nil }, set: { enabled in
                updateTask { $0[keyPath: keyPath] = enabled ? Self.taskDateFormat.string(from: Date()) : nil }
            }))
            .toggleStyle(.checkbox)
            Spacer()
            if task?[keyPath: keyPath] != nil {
                DatePicker(label, selection: Binding(get: { date(task?[keyPath: keyPath]) ?? Date() }, set: { value in
                    updateTask { $0[keyPath: keyPath] = Self.taskDateFormat.string(from: value) }
                }), displayedComponents: .date)
                .labelsHidden()
                .transition(.opacity)
            } else {
                Text(zh ? "未设置" : "Not set").foregroundStyle(MindMapTheme.secondaryText).font(MindMapTheme.Typography.caption)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, MindMapTheme.Spacing.md)
        .frame(minHeight: MindMapTheme.Metrics.minimumHitTarget)
        .background(MindMapTheme.controlFill,
                    in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
        .animation(panelAnimation, value: task?[keyPath: keyPath] != nil)
    }
    private var mediaPanel: some View {
        HStack(alignment: .top, spacing: MindMapTheme.Spacing.md) {
            imageCard.frame(width: 236)
            equationCard.frame(maxWidth: .infinity)
        }
        .padding(.vertical, MindMapTheme.Spacing.xxs)
    }

    private var imageCard: some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            sectionCaption(zh ? "本地图片" : "Local image", icon: .image)
            ZStack {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .fill(MindMapTheme.controlFill)
                if let imagePreview {
                    // Capture the display geometry with its image identity. An
                    // outgoing image retains its aspect ratio during replacement.
                    let displaySize = draftImageDisplaySize ?? TopicMedia.defaultImageSize
                    GeometryReader { bounds in
                        let size = fittedImagePreviewSize(displaySize, in: bounds.size)
                        Image(nsImage: imagePreview).resizable()
                            .frame(width: size.width, height: size.height)
                            .position(x: bounds.size.width / 2, y: bounds.size.height / 2)
                    }
                    .id(ObjectIdentifier(imagePreview))
                    .transition(.opacity)
                    .accessibilityLabel(zh ? "主题图片预览" : "Topic image preview")
                } else {
                    VStack(spacing: MindMapTheme.Spacing.sm) {
                        MindMapIcon(image == nil ? .image : .warning, size: 28)
                        Text(image == nil ? (zh ? "添加图片" : "Add an image") : (zh ? "无法预览" : "Preview unavailable"))
                            .font(MindMapTheme.Typography.caption)
                    }
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .transition(.opacity)
                }
            }
            .frame(height: 160)
            .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .snapshotGeometry("details.image.preview")
            HStack(spacing: MindMapTheme.Spacing.sm) {
                Button(zh ? "选择图片…" : "Choose Image…", action: chooseImage).buttonStyle(DetailActionStyle())
                Button(zh ? "移除" : "Remove", action: removeImage).buttonStyle(DetailActionStyle())
                    .disabled(image == nil).help(zh ? "移除图片" : "Remove Image").accessibilityLabel(zh ? "移除图片" : "Remove Image")
            }
            if let image {
                HStack(spacing: MindMapTheme.Spacing.xs) {
                    if let size = draftImageDisplaySize {
                        Text(String(format: "%g × %g pt", Double(size.width), Double(size.height)))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(image.count), countStyle: .file))
                }
                .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
            }
            if image != nil && imagePreview == nil {
                Label {
                    Text(zh ? "无法预览此图片，请选择其他图片替换。" : "This image cannot be previewed. Choose another image to replace it.")
                } icon: { MindMapIcon(.info, size: 16) }
                .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(MindMapTheme.Spacing.lg)
        .frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
        .modifier(DetailCardChrome())
        .animation(panelAnimation, value: imagePreview.map { ObjectIdentifier($0) })
        .animation(panelAnimation, value: image == nil)
    }
    private var equationCard: some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                sectionCaption(zh ? "数学公式" : "Equation", icon: .equation)
                Spacer()
                Text(zh ? "实时预览" : "Live preview").font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
            }
            TextField(zh ? "输入 LaTeX 公式" : "Enter formula text", text: $equation)
                .font(.system(size: 12, design: .monospaced))
                .modifier(DetailFieldChrome())
                .accessibilityLabel(zh ? "数学公式" : "Equation")
                .snapshotGeometry("details.equation.input")
            equationPreviewPanel
            if let notice = equationPreviewNotice {
                Label {
                    Text(notice)
                } icon: { MindMapIcon(.info, size: 16) }
                .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .help(equationPreview.rendering?.layout.unsupportedCommands.joined(separator: ", ") ?? "")
            } else {
                Text(zh ? "支持分数、根号、幂次与希腊字母等常用语法。" : "Fractions, roots, powers and Greek letters are supported.")
                    .font(MindMapTheme.Typography.caption).foregroundStyle(MindMapTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(MindMapTheme.Spacing.lg)
        .frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
        .modifier(DetailCardChrome())
    }

    private var equationPreviewPanel: some View {
        Group {
            if let rendering = equationPreview.rendering, !rendering.layout.isEmpty {
                GeometryReader { viewport in
                    ScrollView([.horizontal, .vertical]) {
                        Canvas { context, bounds in
                            context.translateBy(x: (bounds.width - rendering.layout.size.width) / 2,
                                                y: (bounds.height - rendering.layout.size.height) / 2)
                            context.fill(rendering.path, with: .foreground)
                        }
                        .frame(width: max(viewport.size.width, rendering.layout.size.width + MindMapTheme.Spacing.xxl),
                               height: max(viewport.size.height, rendering.layout.size.height + MindMapTheme.Spacing.xxl))
                    }
                    .scrollIndicators(.automatic)
                }
            } else {
                VStack(spacing: MindMapTheme.Spacing.sm) {
                    MindMapIcon(.equation, size: 24)
                    Text(equation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?
                         (zh ? "公式预览将显示在此处" : "Your equation appears here") : (zh ? "此公式暂无可见符号" : "No visible symbols in this equation"))
                        .font(MindMapTheme.Typography.caption)
                        .multilineTextAlignment(.center)
                }
                .padding(MindMapTheme.Spacing.md)
                .foregroundStyle(MindMapTheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 160)
        .background(MindMapTheme.controlFill,
                    in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                .strokeBorder(MindMapTheme.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zh ? "公式预览" : "Equation preview")
        .accessibilityValue(equation.isEmpty ? (zh ? "空" : "Empty") : equation)
        .snapshotGeometry("details.equation.preview")
    }
    private var equationPreviewNotice:String? {
        guard let commands=equationPreview.rendering?.layout.unsupportedCommands,!commands.isEmpty else{return nil}
        if commands.contains("input-truncated") {return zh ? "预览已截断，完整公式内容已保留。" : "The preview is shortened. Your full equation is preserved."}
        if commands.contains("nesting-limit") {return zh ? "深层嵌套表达式将以纯文本显示。" : "Deeply nested expressions are shown as text."}
        return (zh ? "以文本显示：" : "Shown as text: ")+commands.prefix(3).joined(separator:", ")+(commands.count>3 ? " …" : "")
    }
    private func chooseImage() {
        guard NSApp?.activationPolicy() != .prohibited else {
            reportError(zh ? "隐藏渲染期间无法选择图片。" : "Choosing an image is unavailable during hidden rendering.")
            return
        }
        guard commitDetailInput() else { return }
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.image]
        panel.canChooseFiles=true
        panel.canChooseDirectories=false
        panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            let data=try Data(contentsOf:url,options:.mappedIfSafe)
            guard let preview=NSImage(data:data),preview.isValid else {
                reportError(zh ? "所选文件无法作为图片读取，请选择其他图片。" : "The selected file could not be read as an image. Choose another image.")
                return
            }
            image=data
            imagePreview=preview
            // Returning to the original bytes restores the original geometry,
            // including remove/reselect and equivalent files at another path.
            imageWasEdited = data != originalTopic?.image
        } catch {
            reportError((zh ? "无法加载图片：" : "The image could not be loaded: ")+error.localizedDescription)
        }
    }
    private func removeImage() {
        image=nil
        imagePreview=nil
        imageWasEdited=true
    }
    private var draftImageDisplaySize:CGSize? {
        guard var draft=originalTopic,image != nil else{return nil}
        draft.image=image
        if imageWasEdited {
            draft.resetImageDisplaySize()
            draft.setImageIntrinsicSize(imagePreview?.size)
        } else if draft.imageIntrinsicSize==nil {
            // Decode occurred once when the editor opened. This fills only the
            // preview fallback, leaving unedited document metadata untouched.
            draft.setImageIntrinsicSize(imagePreview?.size)
        }
        return draft.imageDisplaySize
    }
    private func fittedImagePreviewSize(_ size:CGSize,in bounds:CGSize)->CGSize {
        let scale=min(1,max(0,bounds.width-16)/size.width,max(0,bounds.height-16)/size.height)
        return CGSize(width:size.width*scale,height:size.height*scale)
    }
    private var sourceTopic:Topic? {
        guard let id,let sourceSheetID,
              let sheet=store.workbook.sheets.first(where:{$0.id==sourceSheetID}) else{return nil}
        return sheet.find(id)
    }
    private var sourceTopicExists:Bool {sourceTopic != nil}
    private static func topicLinkID(_ value:String,in workbook:Workbook)->UUID? {
        let value=value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard value.lowercased().hasPrefix("xmind:#") else{return nil}
        let raw=String(value.dropFirst(7))
        let identifier=raw.removingPercentEncoding ?? raw
        let nativeID=UUID(uuidString:identifier)
        if let nativeID,workbook.sheets.contains(where:{$0.find(nativeID) != nil}) {return nativeID}
        for sheet in workbook.sheets {
            if let topic=sheet.allTopics.first(where:{$0.foreignID==identifier}) {return topic.id}
        }
        return nativeID
    }
    private func topicLinkID(_ value:String)->UUID? {
        Self.topicLinkID(value,in:store.workbook)
    }
    private var linkedSheetIndex:Int? {
        guard let target=topicLinkID(link),target != id else{return nil}
        return store.workbook.sheets.firstIndex{$0.find(target) != nil}
    }
    private var externalLinkURL:URL? {
        let value=link.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let url=URL(string:value),let scheme=url.scheme?.lowercased(),
              ["https","http","file","mailto"].contains(scheme) else{return nil}
        if (scheme=="https" || scheme=="http") && (url.host?.isEmpty ?? true) {return nil}
        if scheme=="mailto" && url.path.isEmpty {return nil}
        if scheme=="file" && url.path.isEmpty {return nil}
        return url
    }
    private var canResolveLink:Bool {linkedSheetIndex != nil || externalLinkURL != nil}
    private var canFollowLink:Bool {
        if linkedSheetIndex != nil {return sourceTopicExists && !invalidTaskDates}
        return externalLinkURL != nil
    }
    private func follow(){
        // Resolve the destination only after its native field has committed.
        guard commitDetailInput() else{return}
        if let target=topicLinkID(link),let index=linkedSheetIndex {
            guard applyDraft(revealing:target) else{return}
            store.switchSheet(index)
            store.select(target)
            store.focusID=target
            store.fitRequest += 1
            close()
        } else if let url=externalLinkURL {
            guard NSApp?.activationPolicy() != .prohibited else {
                reportError(zh ? "隐藏渲染期间无法打开外部链接。" : "Opening external links is unavailable during hidden rendering.")
                return
            }
            if !NSWorkspace.shared.open(url) { reportError(zh ? "无法打开此链接。" : "This link could not be opened.") }
        }
    }
    private func revealAncestors(of target:UUID,in sheet:inout Sheet) {
        func visit(_ topic:inout Topic)->Bool {
            if topic.id==target {return true}
            for index in topic.children.indices {
                if visit(&topic.children[index]) {topic.collapsed=false;return true}
            }
            return false
        }
        if visit(&sheet.root) {return}
        for index in sheet.floating.indices {
            if visit(&sheet.floating[index]) {return}
        }
    }
    private func normalizedLabels(_ value:String)->[String] {
        let separators=CharacterSet(charactersIn:",，;；").union(.newlines)
        var seen=Set<String>()
        return value.components(separatedBy:separators).compactMap { part in
            let label=part.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !label.isEmpty,seen.insert(label).inserted else{return nil}
            return label
        }
    }

    @discardableResult private func applyDraft(revealing targetToReveal:UUID?=nil)->Bool {
        guard let id,let sourceSheetID,let originalTopic,let liveTopic=sourceTopic else{
            reportError(zh ? "此主题已不在当前工作簿中。" : "This topic is no longer in the workbook.")
            return false
        }
        // Capture and validate exactly what will be stored. This MainActor
        // operation has no suspension between reading the live task and commit.
        let candidateTask=taskCandidate(from:liveTopic.task)
        guard !hasInvalidTaskDateChanges(candidateTask,comparedTo:liveTopic.task) else{
            reportError(zh ? "截止日期不能早于开始日期。" : "The due date must not precede the start date.")
            return false
        }
        // Apply also accepts the pending custom identifier, using the same
        // group replacement and alias rules as Add and Return.
        addCustomMarker()
        let cleanLabels=normalizedLabels(labels)
        let normalizedLink=link.trimmingCharacters(in:.whitespacesAndNewlines)
        let target=topicLinkID(normalizedLink)
        // Only merge fields edited in this sheet. Live CLI or another view may
        // have changed unrelated fields after the details editor was opened.
        store.transact { workbook in
            guard let source=workbook.sheets.firstIndex(where:{$0.id==sourceSheetID}) else{return}
            workbook.sheets[source].update(id) { topic in
                if title != originalTopic.title {topic.title=title}
                if notes != originalTopic.notes {topic.notes=notes}
                if labels != originalTopic.labels.joined(separator:", ") {topic.labels=cleanLabels}
                if markers != originalTopic.markers {topic.markers=markers}
                if link != (originalTopic.link ?? "") || backlink {
                    topic.link=normalizedLink.isEmpty ? nil:(target.map{"xmind:#"+$0.uuidString} ?? normalizedLink)
                }
                if equation != (originalTopic.equation ?? "") {topic.equation=equation.isEmpty ? nil:equation}
                if callout != (originalTopic.callout ?? "") {topic.callout=callout.isEmpty ? nil:callout}
                if imageWasEdited, image == nil || image != topic.image {
                    // Another client may have installed these same bytes and
                    // resized them while the detail draft was open.
                    topic.image=image
                    topic.setImageIntrinsicSize(imagePreview?.size)
                    topic.resetImageDisplaySize()
                }
                topic.task=candidateTask
            }
            if taskProgressWasEdited,let task {
                workbook.sheets[source].setTaskProgress(task.progress,for:id)
            }
            applyBoundaryDrafts(to: &workbook.sheets[source])
            if backlink,let target,target != id,
               let destination=workbook.sheets.firstIndex(where:{$0.find(target) != nil}) {
                workbook.sheets[destination].update(target){$0.link="xmind:#"+id.uuidString}
            }
            if let targetToReveal,
               let destination=workbook.sheets.firstIndex(where:{$0.find(targetToReveal) != nil}) {
                revealAncestors(of:targetToReveal,in:&workbook.sheets[destination])
            }
        }
        return true
    }
    private func reportError(_ message:String) {
        errorText=message
        if NSApp?.activationPolicy() == .prohibited {
            NotificationCenter.default.post(name:.xmindWorkspaceError,object:store,userInfo:["message":message])
        }
    }
    private func commitDetailInput()->Bool {
        guard let window=hostWindow.window else {
            reportError("The topic details editor is no longer attached to its window.")
            return false
        }
        do {
            // The native sheet owns this editor. Do not redirect to the parent
            // document window or send the store's inline-draft commit relay.
            try WorkspaceInputCommit.commit(in:window,store:nil)
            guard hostWindow.window === window else {
                reportError("The topic details editor was closed before its changes could be applied.")
                return false
            }
            return true
        } catch {
            if WorkspaceInputCommit.isCompositionInProgress(error) {
                // Keep the marked text and focus intact; an alert would end IME.
                if NSApp?.activationPolicy() == .prohibited { reportError(error.localizedDescription) }
            } else {
                reportError(error.localizedDescription)
            }
            return false
        }
    }
    private func close() {
        if let onClose {onClose()} else {dismiss()}
    }
    private func commit(){
        guard commitDetailInput() else{return}
        if applyDraft() {close()}
    }
}

// MARK: - Lightweight Anchored Live-Saving Topic Popovers

public enum TopicQuickPopoverKind: String, CaseIterable, Equatable, Sendable {
    case notes, labels, hyperlink, equation

    public var title: String {
        switch self {
        case .notes: "Notes"
        case .labels: "Labels"
        case .hyperlink: "Hyperlink"
        case .equation: "Equation"
        }
    }

    public var icon: MindMapIcon.Name {
        switch self {
        case .notes: .notes
        case .labels: .label
        case .hyperlink: .hyperlink
        case .equation: .equation
        }
    }
}

/// Non-blocking floating editor card for Notes, Labels, Hyperlink, and Equation
/// with live auto-save directly to `MindStore` (zero modal blocking / Cancel-Apply ceremony).
@MainActor
public struct TopicQuickPopoverCard: View {
    @ObservedObject var store: MindStore
    let kind: TopicQuickPopoverKind
    let initialLinkMode: Int?
    let onClose: () -> Void
    let onOpenAllDetails: () -> Void

    @State private var notesDraft = ""
    @State private var newLabelDraft = ""
    @State private var linkMode = 0 // 0 = Webpage, 1 = Topic, 2 = File
    @State private var webURLDraft = ""
    @State private var webURLDirty = false
    @State private var topicSearchDraft = ""
    @State private var equationDraft = ""
    @State private var editingTopicID: UUID? = nil
    @State private var pendingCommitTask: Task<Void, Never>? = nil
    @State private var lastCommittedRevision: Int = -1
    @StateObject private var equationPreview = TopicEquationPreview(source: "")
    @FocusState private var fieldFocused: Bool
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mindMapSurfacePalette) private var surface

    public init(store: MindStore, kind: TopicQuickPopoverKind,
                initialLinkMode: Int? = nil,
                onClose: @escaping () -> Void, onOpenAllDetails: @escaping () -> Void) {
        self.store = store
        self.kind = kind
        self.initialLinkMode = initialLinkMode
        self.onClose = onClose
        self.onOpenAllDetails = onOpenAllDetails
    }

    private var topic: Topic? { store.selectedTopic }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(kind.icon, size: 15)
                    .foregroundStyle(surface.selection)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(surface.primaryText)
                    if let topic {
                        Text(topic.title.isEmpty ? "Untitled Topic" : topic.title)
                            .font(.system(size: 10))
                            .foregroundStyle(surface.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button("All Details…") {
                    flushPendingEdits()
                    onOpenAllDetails()
                }
                .buttonStyle(.plain)
                .mindMapPointingHand()
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(surface.selection)
                WorkspaceCompactButton(glyph: "close", title: "Close \(kind.title)") {
                    flushPendingEdits()
                    onClose()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            DetailHairline()

            if let topic {
                Group {
                    switch kind {
                    case .notes: notesEditor(topic)
                    case .labels: labelsEditor(topic)
                    case .hyperlink: hyperlinkEditor(topic)
                    case .equation: equationEditor(topic)
                    }
                }
                .padding(12)
            } else {
                Text("Select a topic to edit \(kind.title.lowercased()).")
                    .font(MindMapTheme.Typography.control)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .padding(16)
            }
        }
        .frame(width: 344)
        .background(surface.panel, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous)
                .strokeBorder(surface.border, lineWidth: MindMapTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
        .shadow(color: MindMapTheme.shadow, radius: MindMapTheme.Shadow.radius, y: MindMapTheme.Shadow.y)
        .tint(surface.selection)
        .onAppear { syncFromTopic(applyInitialMode: true) }
        .onDisappear { flushPendingEdits() }
        .onChange(of: store.selectedID) { oldID, _ in
            flushPendingEdits(for: oldID ?? editingTopicID)
            syncFromTopic(applyInitialMode: false)
        }
        .onChange(of: kind) { _, _ in
            flushPendingEdits()
            syncFromTopic(applyInitialMode: true)
        }
        .onChange(of: initialLinkMode) { _, nextMode in
            if let nextMode, kind == .hyperlink {
                linkMode = nextMode
            }
        }
        .onChange(of: store.revision) { _, rev in
            guard rev != lastCommittedRevision else { return }
            guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else { return }
            pendingCommitTask?.cancel()
            pendingCommitTask = nil
            syncFromTopic(applyInitialMode: false, keepFocus: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .xmindCommitInput)) { notification in
            if let source = notification.object as? MindStore, source === store {
                flushPendingEdits()
            }
        }
        .onExitCommand {
            guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else { return }
            flushPendingEdits()
            onClose()
        }
    }

    private func syncFromTopic(applyInitialMode: Bool, keepFocus: Bool = false) {
        guard let topic else {
            editingTopicID = nil
            return
        }
        editingTopicID = topic.id
        notesDraft = topic.notes
        equationDraft = topic.equation ?? ""
        equationPreview.update(equationDraft)
        let currentLink = topic.link ?? ""
        webURLDirty = false
        if applyInitialMode, let initialLinkMode, kind == .hyperlink {
            linkMode = initialLinkMode
            webURLDraft = currentLink.lowercased().hasPrefix("xmind:#") ? "" : currentLink
        } else if currentLink.lowercased().hasPrefix("xmind:#") {
            linkMode = 1
            webURLDraft = ""
        } else if currentLink.lowercased().hasPrefix("file://") {
            linkMode = 2
            webURLDraft = currentLink
        } else {
            linkMode = 0
            webURLDraft = currentLink
        }
        if !keepFocus {
            fieldFocused = true
        }
    }

    private func scheduleDebouncedCommit(for targetID: UUID?) {
        guard let targetID else { return }
        pendingCommitTask?.cancel()
        pendingCommitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else { return }
            flushPendingEdits(for: targetID)
        }
    }

    private func flushPendingEdits(for explicitID: UUID? = nil) {
        pendingCommitTask?.cancel()
        pendingCommitTask = nil
        guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else { return }
        guard let id = explicitID ?? editingTopicID ?? store.selectedID,
              let current = store.sheet.find(id) else { return }
        switch kind {
        case .notes:
            if current.notes != notesDraft {
                store.modifyTopic(id) { $0.notes = notesDraft }
                lastCommittedRevision = store.revision
            }
        case .hyperlink:
            if linkMode == 0 && webURLDirty {
                let trimmed = webURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                let next = trimmed.isEmpty ? nil : trimmed
                if current.link != next {
                    store.modifyTopic(id) { $0.link = next }
                    lastCommittedRevision = store.revision
                }
                webURLDirty = false
            }
        case .equation:
            let trimmed = equationDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let next = trimmed.isEmpty ? nil : trimmed
            if current.equation != next {
                store.modifyTopic(id) { $0.equation = next }
                lastCommittedRevision = store.revision
            }
        case .labels:
            break
        }
    }

    // MARK: Notes Popover
    private func notesEditor(_ topic: Topic) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                markdownTool("B", help: "Bold") { appendMarkdown("**bold**") }
                markdownTool("I", help: "Italic") { appendMarkdown("*italic*") }
                markdownTool("H", help: "Heading") { appendMarkdown("\n## Heading\n") }
                markdownTool("• List", help: "Bullet List") { appendMarkdown("\n- Item") }
                markdownTool("1. List", help: "Numbered List") { appendMarkdown("\n1. Item") }
                markdownTool("Link", help: "Markdown Link") { appendMarkdown("[title](https://)") }
                Spacer()
                if !notesDraft.isEmpty {
                    Button {
                        notesDraft = ""
                        commitNotes("")
                    } label: {
                        MindMapIcon(.trash, size: 13)
                            .foregroundStyle(MindMapTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .help("Clear note")
                }
            }
            TextEditor(text: Binding(
                get: { notesDraft },
                set: { value in
                    notesDraft = value
                    scheduleDebouncedCommit(for: topic.id)
                }
            ))
            .font(.system(size: 12.5))
            .scrollContentBackground(.hidden)
            .padding(8)
            .frame(height: 170)
            .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(MindMapTheme.border, lineWidth: MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
            }
            .focused($fieldFocused)
            .accessibilityLabel("Topic notes")
            Text("Auto-saves as you type · Supports Markdown")
                .font(.system(size: 10))
                .foregroundStyle(MindMapTheme.secondaryText)
        }
    }

    private func markdownTool(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(MindMapTheme.primaryText)
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func appendMarkdown(_ snippet: String) {
        let updated = notesDraft.isEmpty ? snippet.trimmingCharacters(in: .newlines) : notesDraft + snippet
        notesDraft = updated
        commitNotes(updated)
    }

    private func commitNotes(_ value: String) {
        pendingCommitTask?.cancel()
        pendingCommitTask = nil
        guard let id = store.selectedID else { return }
        if store.sheet.find(id)?.notes != value {
            store.modifyTopic(id) { $0.notes = value }
            lastCommittedRevision = store.revision
        }
    }

    // MARK: Labels Popover
    private func labelsEditor(_ topic: Topic) -> some View {
        let existingInSheet: [String] = {
            var seen = Set(topic.labels.map { $0.lowercased() })
            var suggestions: [String] = []
            for item in store.sheet.allTopics {
                for label in item.labels {
                    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted {
                        suggestions.append(trimmed)
                    }
                }
            }
            return suggestions
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                TextField("Add label…", text: $newLabelDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                            .strokeBorder(fieldFocused ? MindMapTheme.selection : MindMapTheme.border,
                                          lineWidth: fieldFocused ? 1 : MindMapTheme.hairline(for: displayScale))
                    }
                    .focused($fieldFocused)
                    .onSubmit { addLabel(newLabelDraft) }
                Button("Add") { addLabel(newLabelDraft) }
                    .buttonStyle(DetailActionStyle(prominent: true, compact: true))
                    .disabled(newLabelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if topic.labels.isEmpty {
                Text("No labels on this topic yet.")
                    .font(.system(size: 11))
                    .foregroundStyle(MindMapTheme.secondaryText)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(topic.labels, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text(tag)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                            Button { removeLabel(tag) } label: {
                                MindMapIcon(.close, size: 9)
                                    .foregroundStyle(MindMapTheme.secondaryText)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(tag)")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(MindMapTheme.selectionSurface, in: Capsule())
                        .foregroundStyle(MindMapTheme.selection)
                    }
                }
            }

            if !existingInSheet.isEmpty {
                DetailHairline()
                Text("Existing Labels in Sheet")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(MindMapTheme.secondaryText)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(existingInSheet.prefix(16), id: \.self) { suggestion in
                        Button { addLabel(suggestion) } label: {
                            HStack(spacing: 3) {
                                MindMapIcon(.plus, size: 9)
                                Text(suggestion).lineLimit(1)
                            }
                            .font(.system(size: 11))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(MindMapTheme.controlFill, in: Capsule())
                            .foregroundStyle(MindMapTheme.primaryText)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func addLabel(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let id = store.selectedID else { return }
        store.modifyTopic(id) { topic in
            if !topic.labels.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
                topic.labels.append(cleaned)
            }
        }
        newLabelDraft = ""
    }

    private func removeLabel(_ tag: String) {
        guard let id = store.selectedID else { return }
        store.modifyTopic(id) { topic in
            topic.labels.removeAll { $0 == tag }
        }
    }

    // MARK: Hyperlink Popover
    private func hyperlinkEditor(_ topic: Topic) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Link type", selection: $linkMode) {
                Text("Webpage").tag(0)
                Text("Topic").tag(1)
                Text("File").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if linkMode == 0 {
                HStack(spacing: 6) {
                    TextField("https://example.com", text: Binding(
                        get: { webURLDraft },
                        set: { value in
                            webURLDraft = value
                            webURLDirty = true
                            scheduleDebouncedCommit(for: topic.id)
                        }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                    .focused($fieldFocused)
                    .onSubmit { flushPendingEdits(for: topic.id) }
                    if let url = resolvedWebURL(webURLDraft.isEmpty ? (topic.link ?? "") : webURLDraft) {
                        Button {
                            flushPendingEdits(for: topic.id)
                            NSWorkspace.shared.open(url)
                        } label: {
                            MindMapIcon(.globe, size: 14)
                        }
                        .buttonStyle(DetailActionStyle(compact: true))
                        .help("Open URL")
                    }
                }
            } else if linkMode == 1 {
                TextField("Search topics across workbook…", text: $topicSearchDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                    .focused($fieldFocused)
                let candidates = matchingLinkTopics(excluding: topic.id)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(candidates.prefix(30), id: \.topic.id) { entry in
                            let isCurrent = topic.link == "xmind:#" + entry.topic.id.uuidString
                            Button {
                                setLink("xmind:#" + entry.topic.id.uuidString)
                            } label: {
                                HStack(spacing: 6) {
                                    MindMapIcon(.topic, size: 13)
                                        .foregroundStyle(isCurrent ? MindMapTheme.selection : MindMapTheme.secondaryText)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.topic.title.isEmpty ? "Untitled" : entry.topic.title)
                                            .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
                                            .lineLimit(1)
                                        Text(entry.sheetTitle)
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(MindMapTheme.secondaryText)
                                    }
                                    Spacer()
                                    if isCurrent {
                                        MindMapIcon(.check, size: 12)
                                            .foregroundStyle(MindMapTheme.selection)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(isCurrent ? MindMapTheme.selectionSurface : .clear,
                                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 148)
            } else {
                HStack(spacing: 8) {
                    Text(topic.link?.hasPrefix("file://") == true ? (URL(string: topic.link!)?.lastPathComponent ?? topic.link!) : "No local file linked")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Choose File…") {
                        guard NSApp?.activationPolicy() != .prohibited else { return }
                        let panel = NSOpenPanel()
                        panel.allowsMultipleSelection = false
                        panel.canChooseDirectories = false
                        if panel.runModal() == .OK, let url = panel.url {
                            webURLDraft = url.absoluteString
                            setLink(url.absoluteString)
                        }
                    }
                    .buttonStyle(DetailActionStyle(compact: true))
                }
            }

            if let link = topic.link, !link.isEmpty {
                HStack {
                    Text(link)
                        .font(.system(size: 10))
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .lineLimit(1)
                    Spacer()
                    Button("Remove Link", role: .destructive) {
                        webURLDraft = ""
                        setLink(nil)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: .systemRed))
                }
            }
        }
    }

    private func matchingLinkTopics(excluding id: UUID) -> [(sheetTitle: String, topic: Topic)] {
        let query = topicSearchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [(String, Topic)] = []
        for sheet in store.workbook.sheets {
            for candidate in sheet.allTopics where candidate.id != id {
                if query.isEmpty || candidate.title.localizedCaseInsensitiveContains(query) {
                    results.append((sheet.title, candidate))
                }
            }
        }
        return results
    }

    private func resolvedWebURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("xmind:#") || lower.hasPrefix("xmind:") {
            return nil
        }
        if trimmed.contains("://") || lower.hasPrefix("mailto:") {
            return URL(string: trimmed)
        }
        return URL(string: "https://" + trimmed)
    }

    private func setLink(_ value: String?) {
        pendingCommitTask?.cancel()
        pendingCommitTask = nil
        webURLDirty = false
        guard let id = store.selectedID else { return }
        if store.sheet.find(id)?.link != value {
            store.modifyTopic(id) { $0.link = value }
            lastCommittedRevision = store.revision
        }
    }

    // MARK: Equation Popover
    private func equationEditor(_ topic: Topic) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("LaTeX e.g. E = mc^2 or \\frac{a}{b}", text: Binding(
                get: { equationDraft },
                set: { value in
                    equationDraft = value
                    equationPreview.update(value)
                    scheduleDebouncedCommit(for: topic.id)
                }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 12, design: .monospaced))
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .focused($fieldFocused)
            .onSubmit { flushPendingEdits(for: topic.id) }

            ZStack {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .fill(MindMapTheme.controlFill)
                if let rendering = equationPreview.rendering {
                    let bounds = rendering.path.boundingRect
                    Canvas { context, size in
                        guard bounds.width > 0, bounds.height > 0 else { return }
                        let scale = min(1.0, min((size.width - 20) / bounds.width, (size.height - 16) / bounds.height))
                        var ctx = context
                        ctx.translateBy(x: (size.width - bounds.width * scale) / 2 - bounds.minX * scale,
                                        y: (size.height - bounds.height * scale) / 2 - bounds.minY * scale)
                        ctx.scaleBy(x: scale, y: scale)
                        ctx.fill(rendering.path, with: .foreground)
                    }
                    .foregroundStyle(MindMapTheme.primaryText)
                } else {
                    Text("Live LaTeX preview")
                        .font(.system(size: 11))
                        .foregroundStyle(MindMapTheme.secondaryText)
                }
            }
            .frame(height: 76)

            if !equationDraft.isEmpty {
                HStack {
                    Spacer()
                    Button("Clear Equation", role: .destructive) {
                        equationDraft = ""
                        equationPreview.update("")
                        if let id = store.selectedID {
                            store.modifyTopic(id) { $0.equation = nil }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: .systemRed))
                }
            }
        }
    }
}
