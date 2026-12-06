import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MarginCore
import ReviewEngine

@MainActor
struct LibraryBackupWorkspace: View {
    @ObservedObject var store: MarginWorkspaceStore
    @StateObject private var model: LibraryBackupWorkspaceModel
    var topSafeInset: CGFloat = 0
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedPathID: String?
    private static let packageType = UTType("com.aexus.marginreader.library-backup")
        ?? UTType(exportedAs: "com.aexus.marginreader.library-backup", conformingTo: .package)
    private static let locale = Locale(identifier: "zh_CN")

    private var palette: MarginThemePalette { store.palette }

    init(store: MarginWorkspaceStore, model: LibraryBackupWorkspaceModel? = nil, topSafeInset: CGFloat = 0, close: @escaping () -> Void) {
        self.store = store
        self._model = StateObject(wrappedValue: model ?? LibraryBackupWorkspaceModel(store: store))
        self.topSafeInset = topSafeInset
        self.close = close
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(palette.divider.color)
            .frame(height: MarginTokens.Stroke.hairline)
    }

    private var friendlyLibraryTitle: String {
        let url = URL(fileURLWithPath: model.databasePath)
        let parentName = url.deletingLastPathComponent().lastPathComponent
        if parentName.isEmpty || parentName == "MarginReader" || parentName == "AexusMarginReader" || parentName == "Application Support" || parentName.hasPrefix("aexus") {
            return "当前文库 · Reader 默认文库"
        }
        return "当前文库 · \(parentName)"
    }

    private func tabIcon(for section: LibraryBackupWorkspaceModel.Section) -> String {
        switch section {
        case .create: return "externaldrive.badge.plus"
        case .restore: return "arrow.counterclockwise.circle"
        case .schedule: return "clock.arrow.2.circlepath"
        }
    }

    private func modeIcon(_ value: LibraryBackupMode) -> String {
        switch value {
        case .full: return "books.vertical"
        case .studyDocuments: return "doc.on.doc"
        case .notesOnly: return "note.text"
        case .notesAndHistory: return "clock.arrow.circlepath"
        }
    }

    private func shortDescription(_ mode: LibraryBackupMode) -> String {
        switch mode {
        case .full: return "文库记录、全部阅读原文件、附件与历史版本。"
        case .studyDocuments: return "整库笔记与附件，外加学习集引用的阅读原文件。"
        case .notesOnly: return "仅文库记录、脑图笔记与自建附件，体积最轻巧。"
        case .notesAndHistory: return "整库笔记、自建附件与历史版本快照。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                if topSafeInset > 0 {
                    MN4RightHeaderWindowDragHandle()
                        .frame(height: topSafeInset)
                }

                HStack(spacing: MarginTokens.Spacing.md) {
                    Button(action: close) {
                        MarginMN4Icon(.chevronLeft, size: 15, lineWidth: 1.60)
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(MarginTactileButtonStyle(palette: palette))
                    .help("返回资料库")
                    .accessibilityLabel("返回资料库")

                    Text("备份与恢复")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)

                    Text("·")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)

                    HStack(spacing: MarginTokens.Spacing.xs) {
                        Text(friendlyLibraryTitle)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                            .lineLimit(1)
                            .help("当前文库数据库位置：" + model.databasePath)
                        Button {
                            let url = URL(fileURLWithPath: model.databasePath)
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.mutedText.color)
                        }
                        .buttonStyle(.plain)
                        .marginPointingHand()
                        .help("在访达中显示数据库位置：\n" + model.databasePath)
                        .accessibilityLabel("在访达中显示当前文库位置")
                    }

                    Spacer(minLength: MarginTokens.Spacing.md)

                    if model.busy {
                        ProgressView().controlSize(.small)
                        Text(model.progress)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.xl)
                .frame(height: MainLibraryShellView.v7TopBarHeight)
            }
            .frame(height: topSafeInset + MainLibraryShellView.v7TopBarHeight)
            .background(palette.toolbarBackground.color, ignoresSafeAreaEdges: [])
            .overlay(alignment: .bottom) {
                hairlineDivider
            }

            // Native top tab strip (visually distinct from form controls below)
            HStack(spacing: MarginTokens.Spacing.xxl) {
                ForEach(LibraryBackupWorkspaceModel.Section.allCases, id: \.self) { section in
                    let isSelected = (model.section == section)
                    Button {
                        withAnimation(MarginMotion.resolve(MarginMotion.snappySpring, reduceMotion: reduceMotion)) {
                            model.section = section
                        }
                    } label: {
                        VStack(spacing: 0) {
                            HStack(spacing: MarginTokens.Spacing.xs) {
                                Image(systemName: tabIcon(for: section))
                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                Text(section.rawValue)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            }
                            .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                            .padding(.vertical, MarginTokens.Spacing.md)
                            .padding(.horizontal, MarginTokens.Spacing.xs)

                            Rectangle()
                                .fill(isSelected ? palette.accent.color : Color.clear)
                                .frame(height: 2)
                                .clipShape(Capsule())
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .marginPointingHand()
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(.horizontal, MarginTokens.Spacing.xxl)
            .frame(maxWidth: .infinity, alignment: .center)
            .background(palette.toolbarBackground.withOpacity(0.55).color)
            .accessibilityIdentifier("backup.tabs")

            hairlineDivider

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.xl) {
                        let finished = model.receipt != .inspected && model.resultSection == model.section
                        if finished, let report = model.result { receipt(report) }
                        if !model.error.isEmpty {
                            Label(model.error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(palette.statusDanger.color)
                                .font(MarginTokens.Typography.cardBody)
                                .textSelection(.enabled)
                        } else if !model.statusMessage.isEmpty {
                            Label(model.statusMessage, systemImage: "checkmark.circle")
                                .foregroundStyle(palette.statusSuccess.color)
                                .font(MarginTokens.Typography.cardBody)
                        }
                        Group {
                            switch model.section {
                            case .create: manual
                            case .restore: restore
                            case .schedule: VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) { schedule; scheduledPackages }
                            }
                        }.disabled(model.busy)
                        if !finished, let report = model.result, model.resultSection == model.section { receipt(report) }
                    }
                    .frame(maxWidth: 920, alignment: .leading)
                    .padding(.horizontal, MarginTokens.Spacing.xxl)
                    .padding(.top, MarginTokens.Spacing.xl)
                    .padding(.bottom, MarginTokens.Spacing.section)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .id("backup.section.content")
                }
                .onChange(of: model.completedBackupAction) { _, _ in
                    if model.resultSection == model.section { proxy.scrollTo("backup.section.content", anchor: .top) }
                }
                .onChange(of: model.section) { _, _ in proxy.scrollTo("backup.section.content", anchor: .top) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.libraryShelfBackground.color)
        .foregroundStyle(palette.primaryText.color)
        .tint(palette.accent.color)
        .colorScheme(palette.isDark ? .dark : .light)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .accessibilityIdentifier("library.backup.workspace")
        .task { await model.readSchedule() }
        .onAppear { openRequestedPackage() }
        .onChange(of: store.libraryBackupOpenRequest?.id) { _, _ in openRequestedPackage() }
        .onChange(of: model.section) { _, section in
            model.cancelRestore()
            if section == .schedule { Task { await model.readSchedule() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.section == .schedule && !model.busy { Task { await model.readSchedule() } }
        }
    }

    private func openRequestedPackage() {
        guard let request = store.libraryBackupOpenRequest else { return }
        store.consumeLibraryBackupOpenRequest(request)
        model.receiveFinderPackage(request.url)
    }

    static let manualBackupModes: [LibraryBackupMode] = [
        .full,
        .studyDocuments,
        .notesAndHistory,
        .notesOnly
    ]

    private static func modeName(_ value: LibraryBackupMode) -> String {
        switch value {
        case .full: return "完整文库"
        case .studyDocuments: return "学习集原文"
        case .notesOnly: return "仅笔记"
        case .notesAndHistory: return "笔记与历史版本"
        }
    }
    private func explanation(_ mode: LibraryBackupMode) -> String {
        switch mode {
        case .full: return "包含文库记录、所有阅读原文件、自建附件和历史版本。"
        case .studyDocuments: return "保留整库笔记与附件，并收录学习集引用的原文件及其依赖。"
        case .notesOnly: return "包含文库记录、笔记和自建附件，适合已有阅读原文件的位置。"
        case .notesAndHistory: return "包含整库笔记、自建附件及历史版本，适合另存阅读原文件的设备。"
        }
    }
    private func frequencyName(_ value: LibraryBackupFrequency) -> String {
        switch value {
        case .manual: return "手动"
        case .hourly: return "每小时"
        case .sixHours: return "每 6 小时"
        case .twelveHours: return "每 12 小时"
        case .daily: return "每天"
        case .weekly: return "每周"
        }
    }
    private func date(_ value: Date) -> String { value.formatted(.dateTime.year().month().day().hour().minute().second().locale(Self.locale)) }
    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(Self.locale)) }

    private func card<Body: View>(_ title: String, @ViewBuilder content: () -> Body) -> some View {
        let shape = RoundedRectangle(cornerRadius: MarginTokens.Radius.panel, style: .continuous)
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.primaryText.color)
            content()
        }
        .padding(MarginTokens.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(palette.cardElevatedBackground.color))
        .overlay { shape.strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline) }
        .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
    }

    private func pathRow(_ title: String, value: Binding<String>, id: String, choose: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            Text(title)
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)
            HStack(spacing: MarginTokens.Spacing.sm) {
                TextField("选择位置，或粘贴绝对路径", text: value)
                    .textFieldStyle(.plain)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .focused($focusedPathID, equals: id)
                    .mn4DialogFieldSurface(palette: palette, isFocused: focusedPathID == id)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("backup.path." + id)
                Button("选择…", action: choose)
                    .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                    .fixedSize()
                    .accessibilityLabel("选择" + title)
            }
        }
    }

    private var manual: some View {
        card("创建本地备份") {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                Text("备份范围")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: MarginTokens.Spacing.md, alignment: .top),
                        GridItem(.flexible(), spacing: MarginTokens.Spacing.md, alignment: .top)
                    ],
                    alignment: .leading,
                    spacing: MarginTokens.Spacing.md
                ) {
                    ForEach(Self.manualBackupModes, id: \.self) { option in
                        backupModeRadioCard(option)
                    }
                }
            }

            pathRow("备份包位置", value: $model.exportPath, id: "output") { chooseOutput() }
            HStack {
                Spacer()
                Button("创建备份") { model.create() }
                    .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.exportPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("backup.create")
            }
        }
    }

    private func backupModeRadioCard(_ option: LibraryBackupMode) -> some View {
        let isSelected = (model.mode == option)
        let shape = RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
        return Button {
            withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
                model.mode = option
            }
        } label: {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    Image(systemName: modeIcon(option))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                        .frame(width: 20, height: 20)

                    Text(Self.modeName(option))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? palette.primaryText.color : palette.primaryText.color.opacity(0.9))
                        .lineLimit(1)

                    Spacer(minLength: MarginTokens.Spacing.xs)

                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? palette.accent.color : palette.mutedText.color)
                }

                Text(shortDescription(option))
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(MarginTokens.Spacing.lg)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
            .background(
                shape.fill(isSelected ? palette.selectionFill.color : palette.subtleSurface.color)
            )
            .overlay(
                shape.strokeBorder(
                    isSelected ? palette.accent.color : palette.cardBorder.color,
                    lineWidth: isSelected ? 1.25 : MarginTokens.Stroke.hairline
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .marginPointingHand()
        .accessibilityLabel(Self.modeName(option))
        .accessibilityValue(isSelected ? "已选择" : "未选择")
    }

    private var restore: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            card("检查备份包") {
                pathRow("本地 .aexusbackup 备份包", value: $model.packagePath, id: "input") { choosePackage() }
                HStack {
                    Spacer()
                    Button("检查备份") { model.inspect() }
                        .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(model.packagePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("backup.inspect")
                }
            }
            if model.inspected != nil {
                card("恢复为新文库") {
                    pathRow("新文库文件夹", value: $model.restorePath, id: "restore") {
                        chooseFolder(title: "选择新建或空的文库文件夹") { model.restorePath = $0.path }
                    }
                    if model.confirmingRestore {
                        Text("已检查的备份将写入以下新建或空文件夹。")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.primaryText.color)
                        Text(model.restorePath)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(palette.secondaryText.color)
                            .lineLimit(2)
                            .textSelection(.enabled)
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            Spacer()
                            Button("取消") { model.cancelRestore() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                                .keyboardShortcut(.cancelAction)
                            Button("确认恢复") { model.restoreNew() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
                                .keyboardShortcut(.defaultAction)
                                .accessibilityIdentifier("backup.restore.confirm")
                        }
                    } else {
                        HStack {
                            Text("恢复后可从新位置使用独立的文库数据库。")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.secondaryText.color)
                            Spacer()
                            Button("恢复为新文库…") { model.requestRestore() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                                .keyboardShortcut(.defaultAction)
                                .disabled(model.restorePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.confirmation != nil)
                                .accessibilityIdentifier("backup.restore")
                        }
                    }
                }
                card("当前资料库") {
                    pathValue("当前数据库", model.databasePath)
                    if model.confirmation == .merge {
                        Text("确认将检查过的备份合并到当前资料库？文档与学习集将作为导入项加入书架。")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.primaryText.color)
                        pathValue("已检查的备份", model.packagePath)
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            Spacer()
                            Button("取消合并") { model.cancelRestore() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                                .keyboardShortcut(.cancelAction)
                            Button("确认合并到当前资料库") { model.mergeCurrent() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
                                .keyboardShortcut("m", modifiers: [.command, .option, .shift])
                                .accessibilityIdentifier("backup.merge.confirm")
                        }
                    } else if model.confirmingReplacement {
                        Text("确认用已检查的备份替换正在使用的资料库？原数据库将保留为安全副本。")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.primaryText.color)
                        pathValue("已检查的备份", model.packagePath)
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            Spacer()
                            Button("取消替换") { model.cancelRestore() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                                .keyboardShortcut(.cancelAction)
                            Button("确认替换当前资料库", role: .destructive) { model.replaceCurrent() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .destructive))
                                .keyboardShortcut("r", modifiers: [.command, .option, .shift])
                                .accessibilityIdentifier("backup.replace.confirm")
                        }
                    } else {
                        HStack {
                            Button("合并到当前资料库…") { model.requestMerge() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                                .keyboardShortcut("m", modifiers: [.command, .option])
                                .accessibilityIdentifier("backup.merge")
                                .fixedSize()
                            Spacer()
                            Button("替换当前资料库…", role: .destructive) { model.requestReplacement() }
                                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .destructive))
                                .keyboardShortcut("r", modifiers: [.command, .option])
                                .accessibilityIdentifier("backup.replace")
                                .fixedSize()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var scheduledPackages: some View {
        if model.savedSchedule?.folder != nil {
            card("计划目录中的备份") {
                let latest = model.history.first(where: { $0.report != nil })?.packagePath
                if model.readingHistory { ProgressView().controlSize(.small) }
                if !model.historyError.isEmpty {
                    Label(model.historyError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(palette.statusDanger.color)
                        .font(MarginTokens.Typography.cardBody)
                } else if model.history.isEmpty && !model.readingHistory {
                    Text("此文件夹中尚无备份包。")
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.secondaryText.color)
                }
                if let latest {
                    HStack {
                        Text("\(model.history.count) 个备份包")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                        Spacer()
                        Button("检查最新备份") { model.receiveFinderPackage(URL(fileURLWithPath: latest)) }
                            .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                            .keyboardShortcut("i", modifiers: .command)
                            .accessibilityIdentifier("backup.schedule.inspectLatest")
                    }
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.history, id: \.packagePath) { entry in
                        HStack(spacing: MarginTokens.Spacing.md) {
                            Image(systemName: entry.report == nil ? "exclamationmark.triangle" : "archivebox")
                                .foregroundStyle(entry.report == nil ? palette.statusWarning.color : palette.secondaryText.color)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(URL(fileURLWithPath: entry.packagePath).lastPathComponent)
                                    .font(MarginTokens.Typography.cardBody)
                                    .foregroundStyle(palette.primaryText.color)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(entry.packagePath)
                                if let report = entry.report {
                                    Text(date(report.createdAt) + " · " + Self.modeName(report.mode) + " · " + size(report.totalBytes))
                                        .font(MarginTokens.Typography.caption)
                                        .foregroundStyle(palette.secondaryText.color)
                                } else if let problem = entry.error {
                                    Text(problem)
                                        .font(MarginTokens.Typography.caption)
                                        .foregroundStyle(palette.statusDanger.color)
                                        .lineLimit(3)
                                        .textSelection(.enabled)
                                }
                            }
                            Spacer(minLength: MarginTokens.Spacing.xs)
                            if entry.report != nil {
                                Button("检查") { model.receiveFinderPackage(URL(fileURLWithPath: entry.packagePath)) }
                                    .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary, height: 24, horizontalPadding: MarginTokens.Spacing.md))
                                    .fixedSize()
                                    .accessibilityLabel("检查 " + URL(fileURLWithPath: entry.packagePath).lastPathComponent)
                            }
                        }
                        .padding(.vertical, MarginTokens.Spacing.sm)
                        hairlineDivider
                    }
                }.accessibilityIdentifier("backup.schedule.history")
            }
        }
    }

    private var schedule: some View {
        card("本机备份计划") {
            pathRow("本地备份文件夹", value: $model.scheduleFolder, id: "schedule") {
                chooseFolder(title: "选择保存本机计划备份的文件夹") { model.scheduleFolder = $0.path }
            }
            HStack(spacing: MarginTokens.Spacing.section) {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    Text("频率")
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.primaryText.color)
                    MN4CustomPopoverButton(
                        palette: palette,
                        arrowEdge: .bottom,
                        minWidth: 136,
                        maxWidth: 180,
                        controlID: "backup.schedule.frequency",
                        controlLabel: "频率：\(frequencyName(model.frequency))",
                        sections: {
                            [
                                MN4PopoverMenuSection(
                                    id: "backup.frequency.options",
                                    items: LibraryBackupFrequency.allCases.map { option in
                                        MN4PopoverMenuItem(
                                            id: "backup.frequency.\(option.rawValue)",
                                            title: frequencyName(option),
                                            isSelected: model.frequency == option
                                        ) {
                                            model.frequency = option
                                        }
                                    }
                                )
                            ]
                        }
                    ) {
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            Text(frequencyName(model.frequency))
                                .font(MarginTokens.Typography.cardBody)
                                .foregroundStyle(palette.primaryText.color)
                                .lineLimit(1)
                            Spacer(minLength: MarginTokens.Spacing.xs)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.secondaryText.color)
                        }
                        .padding(.horizontal, MarginTokens.Spacing.md)
                        .frame(minWidth: 108)
                        .frame(height: MarginTokens.libraryControlHeight)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.subtleSurface.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .strokeBorder(
                                    palette.isDark ? palette.secondaryText.withOpacity(0.32).color : palette.cardBorder.color,
                                    lineWidth: MarginTokens.Stroke.hairline
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
                    }
                    .fixedSize()
                    .accessibilityLabel("频率")
                    .accessibilityValue(frequencyName(model.frequency))
                    .accessibilityIdentifier("backup.schedule.frequency")
                }

                Toggle("包含阅读原文件", isOn: Binding(get: { model.includesOriginals }, set: { model.includesOriginals = $0 }))
                    .foregroundStyle(palette.primaryText.color)
                    .font(MarginTokens.Typography.cardBody)
            }
            Text(explanation(model.scheduleMode))
                .foregroundStyle(palette.secondaryText.color)
                .font(MarginTokens.Typography.cardBody)
            HStack(spacing: MarginTokens.Spacing.sm) {
                Button("保存计划") { model.saveSchedule() }
                    .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.hasScheduleEdits || (model.frequency != .manual && model.scheduleFolder.isEmpty))
                    .accessibilityIdentifier("backup.schedule.save")
                Spacer()
                Button { Task { await model.readSchedule() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText.color)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(MarginTactileButtonStyle(palette: palette))
                .help("刷新本机计划")
                .accessibilityLabel("刷新本机计划")
                Button("立即备份") { model.runNow() }
                    .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!model.canRunNow)
                    .accessibilityIdentifier("backup.schedule.run")
            }
            if let s = model.savedSchedule {
                hairlineDivider
                LabeledContent("已保存的计划", value: frequencyName(s.frequency) + " · " + Self.modeName(s.mode))
                if let folder = s.folder { pathValue("备份位置", folder) }
                if let attempt = s.lastAttempt { LabeledContent("上次尝试", value: date(attempt)) }
                if let success = s.lastSuccess { LabeledContent("上次成功", value: date(success)) }
                if let last = s.lastPackage { pathValue("上次备份", last) }
                if let problem = s.lastError {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(palette.statusDanger.color)
                        .font(MarginTokens.Typography.cardBody)
                }
            }
        }
    }

    private func pathValue(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.secondaryText.color)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(value)
        }
    }

    private func receipt(_ report: LibraryBackupReport) -> some View {
        card(model.resultTitle) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), alignment: .leading)], alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                summary("文档", report.counts["documents"] ?? 0)
                summary("学习集", report.counts["studySets"] ?? 0)
                summary("摘录", report.counts["excerpts"] ?? 0)
                summary("历史版本", report.counts["versions"] ?? 0)
            }
            hairlineDivider
            LabeledContent("备份内容", value: Self.modeName(report.mode))
            LabeledContent("创建时间", value: date(report.createdAt))
            LabeledContent("包内文件", value: "\(report.fileCount) 个 · \(size(report.totalBytes))")
            LabeledContent("阅读原文", value: "已收录 \(report.sourceDocumentCount) 份 · 另有 \(report.omittedSourceDocumentCount) 份仅保留记录")
            pathValue("备份包", report.packagePath)
            if let imported = model.imported {
                LabeledContent("已加入", value: "\(imported.documents.count) 份文档 · \(imported.studies.count) 个学习集 · \(imported.folders) 个文件夹 · \(imported.versions) 个历史版本")
                pathValue("当前数据库", model.databasePath)
                Button("在书架查看导入项") { model.showImportedItems() }
                    .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .accessibilityIdentifier("backup.showImported")
            } else if let replaced = model.replacedDatabasePath {
                pathValue("当前数据库", replaced)
                if let previous = model.previousDatabasePath {
                    pathValue("原数据库安全副本", previous)
                    Button("打开替换前的资料库") { model.openPreviousLibrary() }
                        .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                        .disabled(model.busy)
                        .accessibilityIdentifier("backup.openPrevious")
                }
            } else if let path = report.libraryPath {
                pathValue("新文库数据库", path)
                Button("打开新资料库") { model.openRestoredLibrary() }
                    .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(model.busy)
                    .accessibilityIdentifier("backup.openRestored")
            }
            if let previous = report.retainedPreviousPath { pathValue("已保留的原位置", previous) }
            DisclosureGroup("校验信息") {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    Text("数据库 SHA-256")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                    Text(report.databaseSHA256)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.primaryText.color)
                        .textSelection(.enabled)
                    Text("数据库 \(size(report.databaseBytes)) · \(report.directoryCount) 个目录 · 格式版本 \(report.formatVersion)")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, MarginTokens.Spacing.xs)
            }
        }.accessibilityIdentifier("backup.receipt")
    }

    private func summary(_ title: String, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
            Text(count, format: .number)
                .font(.system(size: 18, weight: .semibold).monospacedDigit())
                .foregroundStyle(palette.primaryText.color)
        }.frame(minWidth: 60, alignment: .leading)
    }

    private func chooseOutput() {
        guard !LibraryImportExportCoordinator.isHeadlessEnvironment else { return }
        let panel = NSSavePanel()
        panel.title = "创建本地文库备份"
        panel.allowedContentTypes = [Self.packageType]; panel.canCreateDirectories = true
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = .current; formatter.dateFormat = "yyyy-MM-dd"
        let date = formatter.string(from: .now)
        panel.nameFieldStringValue = "文库-" + date + ".aexusbackup"
        panel.begin { result in if result == .OK, let url = panel.url { model.exportPath = url.path } }
    }
    private func choosePackage() {
        guard !LibraryImportExportCoordinator.isHeadlessEnvironment else { return }
        let panel = NSOpenPanel()
        panel.title = "检查本地文库备份"; panel.allowedContentTypes = [Self.packageType]
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.begin { result in if result == .OK, let url = panel.url { model.receiveFinderPackage(url) } }
    }
    private func chooseFolder(title: String, use: @escaping @MainActor (URL) -> Void) {
        guard !LibraryImportExportCoordinator.isHeadlessEnvironment else { return }
        let panel = NSOpenPanel()
        panel.title = title; panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.begin { result in if result == .OK, let url = panel.url { use(url) } }
    }
}
