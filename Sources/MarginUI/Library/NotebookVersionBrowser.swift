import SwiftUI
import MarginCore
import notify

/// The library and the editor's history sheet share the same catalog and restore boundary.
@MainActor
struct NotebookVersionBrowser: View {
    @ObservedObject var store: MarginWorkspaceStore
    let owner: NotebookVersionOwner?
    var topSafeInset: CGFloat = 0
    let close: () -> Void
    @State private var chosen: NotebookVersionOwner?
    @State private var rows: [NotebookVersionOwner: [NotebookVersionInfo]] = [:]
    @State private var selected: Set<String> = []
    @State private var preview: NotebookVersionPreview?
    @State private var query = ""
    @State private var label = ""
    @State private var usage: NotebookVersionUsage?
    @State private var showingStorage = false
    @State private var generation = 0
    @State private var previewGeneration = 0
    @State private var busy = false
    @State private var message = ""
    @State private var error = ""
    @State private var confirmation: Action?
    @State private var catalogToken: Int32?
    @FocusState private var focusedField: String?

    private var palette: MarginThemePalette { store.palette }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(palette.divider.color)
            .frame(height: MarginTokens.Stroke.hairline)
    }

    enum Action: Equatable, Sendable {
        case save(String?)
        case restore(String, String)
        case remove(Set<String>)
        case compact
    }
    private struct Choice: Identifiable {
        let id: NotebookVersionOwner
        let name: String
        let available: Bool
        let isTrashed: Bool
    }
    private struct PreviewKey: Equatable {
        let id: String?
        let generation: Int
    }

    init(store: MarginWorkspaceStore, owner: NotebookVersionOwner?, topSafeInset: CGFloat = 0, close: @escaping () -> Void) {
        self.store = store
        self.owner = owner
        self.topSafeInset = topSafeInset
        self.close = close
        _chosen = State(initialValue: owner)
    }

    private var choices: [Choice] {
        var names: [NotebookVersionOwner: Choice] = [:]
        let trashedStudyIDs = Set(store.studySets.filter(\.isTrashed).map(\.id))
        let trashedDocIDs = Set(store.documents.filter(\.isTrashed).map(\.id))
        for study in store.studySets where !study.isTrashed {
            let id = NotebookVersionOwner(kind: .study, id: study.id)
            names[id] = Choice(id: id, name: study.title, available: true, isTrashed: false)
        }
        for doc in store.documents where !doc.isTrashed {
            let id = NotebookVersionOwner(kind: .document, id: doc.id)
            names[id] = Choice(id: id, name: doc.title, available: true, isTrashed: false)
        }
        for (id, versions) in rows where names[id] == nil {
            let trashed = (id.kind == .study && trashedStudyIDs.contains(id.id))
                || (id.kind == .document && trashedDocIDs.contains(id.id))
            names[id] = Choice(id: id, name: versions.first?.title ?? id.id, available: false, isTrashed: trashed)
        }
        return names.values.sorted {
            if $0.available != $1.available { return $0.available && !$1.available }
            if $0.isTrashed != $1.isTrashed { return $0.isTrashed && !$1.isTrashed }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.id < $1.id.id : order == .orderedAscending
        }
    }

    private var notebook: Choice? { choices.first { $0.id == chosen } }
    private var versions: [NotebookVersionInfo] { chosen.flatMap { rows[$0] } ?? [] }
    private var selectedID: String? { selected.count == 1 ? selected.first : nil }
    private static let locale = Locale(identifier: "zh_CN")
    private static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale)) }
    private static func date(_ value: Date) -> String {
        value.formatted(.dateTime.year().month().day().hour().minute().second().locale(locale))
    }
    private func reason(_ value: NotebookVersionReason) -> String {
        switch value {
        case .manual: return "手动保存"
        case .idle: return "空闲时自动保存"
        case .leave: return "返回资料库时保存"
        case .beforeRestore: return "恢复前的安全版本"
        }
    }

    var body: some View {
        let headerRowHeight: CGFloat = owner == nil ? MainLibraryShellView.v7TopBarHeight : 44
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if topSafeInset > 0 {
                    MN4RightHeaderWindowDragHandle()
                        .frame(height: topSafeInset)
                }

                HStack(spacing: MarginTokens.Spacing.md) {
                    Button(action: close) {
                        MarginMN4Icon(owner == nil ? .chevronLeft : .closeCross, size: owner == nil ? 15 : 13, lineWidth: 1.60)
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(MarginTactileButtonStyle(palette: palette))
                    .help(owner == nil ? "返回资料库" : "关闭历史版本")
                    .accessibilityLabel(owner == nil ? "返回资料库" : "关闭历史版本")

                    Text(owner == nil ? "版本库" : (notebook?.name ?? "历史版本"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)

                    Text("·")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)

                    Text("\(usage?.versionCount ?? 0) 个版本 · 版本对象 \(Self.size(usage?.physicalBytes ?? 0))")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                        .lineLimit(1)

                    Spacer(minLength: MarginTokens.Spacing.md)

                    Toggle("自动记录版本", isOn: $store.autoNotebookVersions)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(MarginTokens.Typography.toolbarItem())
                        .foregroundStyle(palette.secondaryText.color)
                        .keyboardShortcut("a", modifiers: [.command, .option])
                        .help("笔记内容变更后，在空闲或返回资料库时保存版本。")
                        .accessibilityIdentifier("history.autoVersions")
                    Button { showingStorage.toggle() } label: {
                        Image(systemName: "externaldrive")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(showingStorage ? palette.accent.color : palette.secondaryText.color)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(MarginTactileButtonStyle(palette: palette, isSelected: showingStorage))
                    .help("存储空间")
                    .accessibilityLabel("存储空间")
                    .keyboardShortcut("i", modifiers: .command)
                    .accessibilityIdentifier("history.storage")
                    Button { generation += 1 } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(MarginTactileButtonStyle(palette: palette))
                    .help("刷新版本库")
                    .accessibilityLabel("刷新版本库")
                }
                .padding(.horizontal, MarginTokens.Spacing.xl)
                .frame(height: headerRowHeight)
            }
            .frame(height: topSafeInset + headerRowHeight)
            .background(palette.toolbarBackground.color, ignoresSafeAreaEdges: [])
            .overlay(alignment: .bottom) {
                hairlineDivider
            }

            if showingStorage, let usage {
                HStack(spacing: MarginTokens.Spacing.xl) {
                    storage("逻辑版本内容", usage.logicalBytes)
                    storage("去重后对象", usage.physicalBytes)
                    storage("整个数据库文件", usage.databaseBytes)
                    storage("引用原文件", usage.sourceDocumentBytes)
                    Spacer()
                    Button("整理磁盘空间…") { confirmation = .compact }
                        .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                        .disabled(busy)
                        .help("回收所有者删除版本后留在 SQLite 数据库中的可复用页。")
                        .accessibilityIdentifier("history.compact")
                }
                .padding(.horizontal, MarginTokens.Spacing.xl)
                .padding(.vertical, MarginTokens.Spacing.md)
                .background(palette.subtleSurface.color)
                hairlineDivider
            }

            HSplitView {
                if owner == nil { ownerList.frame(minWidth: 195, idealWidth: 225, maxWidth: 260).disabled(busy) }
                if versions.isEmpty {
                    unifiedEmptyVersionsPane
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    timeline.frame(minWidth: 190, idealWidth: 225, maxWidth: 265).disabled(busy)
                    detail.frame(minWidth: 275, maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            hairlineDivider

            if let confirmation { confirmationBar(confirmation) } else { actions }

            if !error.isEmpty || !message.isEmpty {
                HStack {
                    Label(error.isEmpty ? message : error, systemImage: error.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(error.isEmpty ? palette.statusSuccess.color : palette.statusDanger.color)
                    Spacer()
                }
                .padding(.horizontal, MarginTokens.Spacing.xl)
                .padding(.bottom, MarginTokens.Spacing.md)
                .background(palette.toolbarBackground.color)
            }
        }
        .background(palette.libraryShelfBackground.color)
        .foregroundStyle(palette.primaryText.color)
        .tint(palette.accent.color)
        .colorScheme(palette.isDark ? .dark : .light)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .accessibilityIdentifier("history.browser")
        .task(id: generation) { await load() }
        .onAppear {
            guard catalogToken == nil else { return }
            var token: Int32 = 0
            if notify_register_dispatch(store.database.notebookVersionNotificationName, &token, .main, { _ in
                Task { @MainActor in generation += 1 }
            }) == NOTIFY_STATUS_OK { catalogToken = token }
        }
        .onDisappear { if let catalogToken { notify_cancel(catalogToken) }; catalogToken = nil }
        .task(id: PreviewKey(id: selectedID, generation: previewGeneration)) { await loadPreview() }
        .onChange(of: chosen) { _, _ in
            confirmation = nil; message = ""; error = ""; label = ""; preview = nil
            selected = versions.first.map { [$0.id] } ?? []
        }
        .onChange(of: selected) { _, _ in confirmation = nil }
        .onReceive(store.libraryMetadataUpdates) { _ in
            if confirmation == nil, !busy { previewGeneration += 1 }
        }
    }

    private func storage(_ title: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
            Text(Self.size(value))
                .font(MarginTokens.Typography.cardTitle.monospacedDigit())
                .foregroundStyle(palette.primaryText.color)
        }
    }

    private var unifiedEmptyVersionsPane: some View {
        let shape = RoundedRectangle(cornerRadius: MarginTokens.Radius.panel, style: .continuous)
        return VStack(spacing: MarginTokens.Spacing.lg) {
            ZStack {
                RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                    .fill(palette.subtleSurface.color)
                    .frame(width: 52, height: 52)
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                            .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(palette.accent.color)
            }

            VStack(spacing: MarginTokens.Spacing.xs) {
                Text(notebook.map { "「\($0.name)」尚无历史版本" } ?? "尚未创建任何版本快照")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                    .multilineTextAlignment(.center)

                Text("版本快照会在你手动保存，或开启「自动记录版本」后于编辑空闲及返回资料库时自动生成。随时可对比记录变更并一键回溯。")
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.secondaryText.color)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 400)
            }

            if notebook?.available == true {
                Button {
                    run(.save(label.trimmingCharacters(in: .whitespacesAndNewlines)))
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 13))
                        Text("创建首个版本快照")
                    }
                }
                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
                .disabled(busy)
                .accessibilityIdentifier("history.emptyCreateSnapshot")
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.section)
        .padding(.vertical, MarginTokens.Spacing.xxl)
        .background(
            shape.fill(palette.cardBackground.color)
                .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
        )
        .overlay(
            shape.strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
        .padding(MarginTokens.Spacing.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.libraryShelfBackground.color)
        .accessibilityIdentifier("history.emptyUnified")
    }

    private func themedEmptyPane(title: String, symbol: String, description: String? = nil) -> some View {
        VStack(spacing: MarginTokens.Spacing.sm) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(palette.mutedText.color)
            Text(title)
                .font(MarginTokens.Typography.emptyStateTitle)
                .foregroundStyle(palette.primaryText.color)
            if let description {
                Text(description)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 240)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(MarginTokens.Spacing.xl)
    }

    private var ownerList: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                MarginMN4Icon(.search, size: 13, lineWidth: 1.5)
                    .foregroundStyle(palette.mutedText.color)
                TextField("查找笔记", text: $query)
                    .textFieldStyle(.plain)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .focused($focusedField, equals: "query")
            }
            .mn4DialogFieldSurface(palette: palette, isFocused: focusedField == "query")
            .padding([.top, .horizontal], MarginTokens.Spacing.md)

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(choices.filter { query.isEmpty || $0.name.localizedStandardContains(query) }) { item in
                        let isSelected = (chosen == item.id)
                        Button {
                            chosen = item.id
                        } label: {
                            HStack(spacing: MarginTokens.Spacing.sm) {
                                Image(systemName: item.isTrashed ? "trash" : (item.id.kind == .study ? "books.vertical" : "doc.text"))
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(
                                        item.isTrashed
                                            ? palette.statusWarning.color
                                            : (isSelected ? palette.accent.color : palette.secondaryText.color)
                                    )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(MarginTokens.Typography.sidebarRow(selected: isSelected))
                                        .foregroundStyle(
                                            isSelected
                                                ? (palette.isDark ? palette.primaryText.color : palette.accent.color)
                                                : (item.available ? palette.primaryText.color : palette.secondaryText.color)
                                        )
                                        .lineLimit(1)
                                    if item.isTrashed || !item.available {
                                        Text(item.isTrashed ? "已移入回收站" : "已移除")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(item.isTrashed ? palette.statusWarning.color : palette.mutedText.color)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(
                                                Capsule()
                                                    .fill(
                                                        item.isTrashed
                                                            ? palette.statusWarning.withOpacity(0.14).color
                                                            : palette.subtleSurface.color
                                                    )
                                            )
                                    }
                                }
                                Spacer(minLength: MarginTokens.Spacing.xs)
                                let count = rows[item.id]?.count ?? 0
                                if count > 0 {
                                    Text("\(count) 个版本")
                                        .font(MarginTokens.Typography.caption.monospacedDigit())
                                        .foregroundStyle(isSelected ? palette.accent.color : palette.mutedText.color)
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                            }
                            .padding(.horizontal, MarginTokens.Spacing.sm + 2)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(isSelected ? palette.selectionFill.color : Color.clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .padding(.vertical, MarginTokens.Spacing.xs)
            }
            .accessibilityIdentifier("history.notebooks")
        }
        .background(palette.sidebarBackground.color)
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("历史版本")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)
                .padding(.horizontal, MarginTokens.Spacing.lg)
                .padding(.vertical, MarginTokens.Spacing.md)
            hairlineDivider
            if versions.isEmpty {
                themedEmptyPane(title: "尚无版本", symbol: "clock", description: "保存当前笔记后，可在这里查看和恢复。")
            } else {
                List(selection: $selected) {
                    ForEach(versions, id: \.id) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.label.flatMap { $0.isEmpty ? nil : $0 } ?? reason(item.reason))
                                .font(MarginTokens.Typography.shelfItemTitle)
                                .foregroundStyle(palette.primaryText.color)
                                .lineLimit(1)
                            Text(Self.date(item.createdAt))
                                .font(MarginTokens.Typography.shelfItemMeta)
                                .foregroundStyle(palette.secondaryText.color)
                        }
                        .padding(.vertical, MarginTokens.Spacing.xxs)
                        .tag(item.id)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("history.versions")
            }
        }
        .background(palette.cardBackground.color)
    }

    @ViewBuilder private var detail: some View {
        if let p = preview, p.version.id == selectedID {
            ScrollView {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                        Text(p.version.label ?? reason(p.version.reason))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.primaryText.color)
                        Text(p.version.label == nil ? Self.date(p.version.createdAt) : "\(reason(p.version.reason)) · \(Self.date(p.version.createdAt))")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.secondaryText.color)
                        Text("\(p.version.recordCount) 条记录 · \(p.version.assetCount) 个附件 · 逻辑大小 \(Self.size(p.version.logicalBytes))")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                    }
                    hairlineDivider
                    Text("恢复到此版本后")
                        .font(MarginTokens.Typography.cardTitle)
                        .foregroundStyle(palette.primaryText.color)
                    if !p.missingCurrentAssets.isEmpty {
                        Label(Self.mediaNotice(p), systemImage: p.unrecoverableCurrentAssets.isEmpty ? "arrow.down.doc" : "exclamationmark.triangle")
                            .foregroundStyle(p.unrecoverableCurrentAssets.isEmpty ? palette.secondaryText.color : palette.statusDanger.color)
                            .font(MarginTokens.Typography.cardBody)
                            .accessibilityIdentifier("history.missingMedia")
                    }
                    if !p.ownerExists {
                        Text("此笔记已移除，恢复后将重新出现在资料库。")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.secondaryText.color)
                    } else if p.ownerTrashed {
                        Text("当前笔记位于回收站。")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    Grid(alignment: .leading, horizontalSpacing: MarginTokens.Spacing.xl, verticalSpacing: MarginTokens.Spacing.sm) {
                        GridRow { Text(""); Text("新增"); Text("修改"); Text("移除") }
                            .foregroundStyle(palette.secondaryText.color)
                        GridRow { Text("记录"); Text("\(p.records.added)"); Text("\(p.records.modified)"); Text("\(p.records.removed)") }
                        GridRow { Text("附件"); Text("\(p.assets.added)"); Text("\(p.assets.modified)"); Text("\(p.assets.removed)") }
                    }
                    .font(MarginTokens.Typography.cardBody.monospacedDigit())
                    .padding(MarginTokens.Spacing.lg)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(palette.cardElevatedBackground.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
                    if p.changes.isEmpty && p.ownerExists {
                        Text("内容与当前笔记一致。")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    ForEach(Array(p.changes.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
                            switch item.direction {
                            case .added: Image(systemName: "plus.circle").foregroundStyle(palette.statusSuccess.color).accessibilityLabel("新增")
                            case .modified: Image(systemName: "pencil.circle").foregroundStyle(palette.secondaryText.color).accessibilityLabel("修改")
                            case .removed: Image(systemName: "minus.circle").foregroundStyle(palette.statusDanger.color).accessibilityLabel("移除")
                            }
                            Text(item.summary)
                                .foregroundStyle(palette.primaryText.color)
                                .lineLimit(3)
                                .textSelection(.enabled)
                        }
                        .font(MarginTokens.Typography.cardBody)
                    }
                }
                .padding(MarginTokens.Spacing.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(palette.libraryShelfBackground.color)
            .accessibilityIdentifier("history.preview")
        } else if selected.count > 1 {
            themedEmptyPane(title: "已选择 \(selected.count) 个版本", symbol: "checklist", description: "选择一个版本即可对照当前笔记。")
                .background(palette.libraryShelfBackground.color)
        } else if selectedID != nil && error.isEmpty {
            ProgressView()
                .controlSize(.small)
                .colorScheme(palette.isDark ? .dark : .light)
                .tint(palette.accent.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.libraryShelfBackground.color)
        } else {
            themedEmptyPane(title: "版本预览", symbol: "clock.arrow.circlepath", description: "在左侧选择一个历史版本以预览变更详情。")
                .background(palette.libraryShelfBackground.color)
        }
    }

    static func mediaNotice(_ p: NotebookVersionPreview) -> String {
        let count = p.missingCurrentAssets.count
        if p.unrecoverableCurrentAssets.isEmpty { return "当前缺少 \(count) 个媒体文件。恢复时可从历史记录取回。" }
        return "当前缺少 \(count) 个媒体文件，其中 \(p.unrecoverableCurrentAssets.count) 个没有可验证的历史副本。补回这些文件后才能安全恢复。"
    }

    private var actions: some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            TextField("版本说明（可选）", text: $label)
                .textFieldStyle(.plain)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .focused($focusedField, equals: "label")
                .mn4DialogFieldSurface(palette: palette, isFocused: focusedField == "label")
                .frame(maxWidth: 240)
                .disabled(busy || notebook?.available != true)
            Button("保存当前版本") { run(.save(label.trimmingCharacters(in: .whitespacesAndNewlines))) }
                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                .keyboardShortcut("s", modifiers: .command)
                .disabled(notebook?.available != true || busy)
                .accessibilityIdentifier("history.save")
            Spacer()
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .colorScheme(palette.isDark ? .dark : .light)
                    .tint(palette.accent.color)
            }
            Button { message = ""; error = ""; confirmation = .remove(selected) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(
                        selected.isEmpty || busy
                            ? (palette.isDark ? palette.secondaryText.withOpacity(0.75).color : palette.mutedText.color)
                            : palette.statusDanger.color
                    )
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(MarginTactileButtonStyle(palette: palette))
            .disabled(selected.isEmpty || busy)
            .help("删除所选版本")
            .accessibilityLabel("删除所选版本")
            .keyboardShortcut(.delete, modifiers: .command)
            .accessibilityIdentifier("history.remove")
            Button("恢复此版本…") {
                if let p = preview, p.version.id == selectedID, p.unrecoverableCurrentAssets.isEmpty {
                    message = ""; error = ""; confirmation = .restore(p.version.id, p.currentDigest)
                }
            }
            .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
            .disabled(busy || preview?.version.id != selectedID || selectedID == nil || preview?.unrecoverableCurrentAssets.isEmpty == false)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("history.restore")
        }
        .padding(.horizontal, MarginTokens.Spacing.xl)
        .padding(.vertical, MarginTokens.Spacing.lg)
        .background(palette.toolbarBackground.color)
    }

    private func confirmationBar(_ action: Action) -> some View {
        let isDestructive: Bool = {
            if case .remove = action { return true }
            return false
        }()
        return HStack(spacing: MarginTokens.Spacing.sm) {
            switch action {
            case .restore:
                Text("恢复将替换当前笔记，系统会先保存一个安全版本。")
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
            case .remove(let ids):
                Text("永久删除所选的 \(ids.count) 个版本？")
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.statusDanger.color)
            case .compact:
                Text("整理将回收整个本地数据库中可释放的磁盘空间。")
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
            case .save:
                EmptyView()
            }
            Spacer()
            Button("取消") { confirmation = nil }
                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                .keyboardShortcut(.cancelAction)
            Button("确认") { if let current = confirmation, current == action { run(current) } }
                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: isDestructive ? .destructive : .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(busy)
                .accessibilityIdentifier("history.confirm")
        }
        .padding(.horizontal, MarginTokens.Spacing.xl)
        .padding(.vertical, MarginTokens.Spacing.lg)
        .background(palette.toolbarBackground.color)
    }

    private func load() async {
        let db = store.database, fixed = owner
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let catalog = NotebookVersionStore(database: db)
                let all = try catalog.list(owner: fixed)
                let usage = try catalog.usage(owner: fixed)
                return (Dictionary(grouping: all, by: \.owner), usage)
            }.value
            guard !Task.isCancelled else { return }
            rows = result.0; usage = result.1
            if chosen == nil { chosen = fixed ?? choices.first?.id }
            selected.formIntersection(versions.map(\.id))
            if selected.isEmpty, let first = versions.first { selected = [first.id] }
            previewGeneration += 1
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func loadPreview() async {
        guard let id = selectedID else { preview = nil; return }
        let db = store.database
        do {
            try await Task.sleep(for: .milliseconds(100))
            let loaded = try await Task.detached(priority: .userInitiated) { try NotebookVersionStore(database: db).preview(id: id) }.value
            if !Task.isCancelled, selectedID == id { preview = loaded }
        } catch is CancellationError {}
        catch { if !Task.isCancelled { preview = nil; self.error = error.localizedDescription } }
    }

    private func run(_ action: Action) {
        guard !busy else { return }
        let owner = chosen
        confirmation = nil
        error = ""; message = ""
        do {
            switch action {
            case .save, .restore:
                guard let owner else { return }
                if case .restore(let id, _) = action, rows[owner]?.contains(where: { $0.id == id }) != true { return }
                try store.flushNotebookVersionEditors(for: owner)
            case .remove: guard owner != nil else { return }
            case .compact: break
            }
        } catch { self.error = error.localizedDescription; return }
        busy = true
        let db = store.database
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) { () -> (String?, Int64?) in
                    let catalog = NotebookVersionStore(database: db)
                    switch action {
                    case .save(let name):
                        guard let owner else { throw NotebookVersionError.notFound }
                        return (try catalog.save(owner: owner, reason: .manual, label: name?.isEmpty == true ? nil : name).id, nil)
                    case let .restore(id, digest): return (try catalog.restore(id: id, expectedCurrent: digest).id, nil)
                    case .remove(let ids): _ = try catalog.remove(ids: ids, owner: owner); return (nil, nil)
                    case .compact: return (nil, try catalog.compactStorage().reclaimedBytes)
                    }
                }.value
                if case .restore = action, let owner {
                    store.notebookVersionDidRestore(owner)
                    message = "已恢复所选版本"
                } else if let reclaimed = result.1 { message = "已整理数据库，释放 \(Self.size(reclaimed))" }
                else if case .remove(let ids) = action { message = "已删除 \(ids.count) 个版本" }
                else { label = ""; message = "已保存当前版本" }
                if case .compact = action {} else { selected = result.0.map { [$0] } ?? [] }
                preview = nil
                generation += 1
            } catch { self.error = error.localizedDescription; preview = nil; generation += 1 }
        }
    }
}
