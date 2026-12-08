import SwiftUI
import AexusCore

@MainActor
struct LibraryQuickInfoSheet: View {
    @ObservedObject var store: AexusWorkspaceStore
    let target: QuickInfoTargetItem
    let studySetStats: [String: LibraryStudySetStats]
    let studySetMiniNodes: [String: [LibraryMiniNodePreview]]
    @Environment(\.dismiss) private var dismiss
    @StateObject private var coverPalettes: ReaderStudySetCoverPaletteCache

    init(
        store: AexusWorkspaceStore,
        target: QuickInfoTargetItem,
        studySetStats: [String: LibraryStudySetStats],
        studySetMiniNodes: [String: [LibraryMiniNodePreview]]
    ) {
        self.store = store
        self.target = target
        self.studySetStats = studySetStats
        self.studySetMiniNodes = studySetMiniNodes
        let coverCache = ReaderStudySetCoverPaletteCache.shared(for: store.database)
        _coverPalettes = StateObject(wrappedValue: coverCache)
    }

    private var palette: AexusThemePalette { store.palette }
    private var theme: ReaderLibraryTheme { ReaderLibraryTheme(palette: palette) }

    var body: some View {
        switch target {
        case .document(let doc):
            documentInspector(store.documents.first(where: { $0.id == doc.id }) ?? doc)
        case .studySet(let ss):
            studySetInspector(store.studySets.first(where: { $0.id == ss.id }) ?? ss)
                .task(id: store.contentMutationRevision) {
                    await coverPalettes.refresh(studySetIDs: [ss.id])
                }
        }
    }

    private func documentInspector(_ doc: AexusDocument) -> some View {
        let linkedSets = store.studySets.filter { !$0.isTrashed && $0.documentIDs.contains(doc.id) }
        let folderName = doc.folderID.flatMap { fid in store.folders.first(where: { $0.id == fid })?.name } ?? "根目录"
        let sourceFilePath = doc.originalFilePath ?? doc.filePath
        let conversionWarningText = (doc.conversionWarnings ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        return VStack(alignment: .leading, spacing: AexusTokens.Spacing.lg) {
            HStack(alignment: .top, spacing: AexusTokens.Spacing.lg) {
                LibraryDocumentCoverView(
                    document: doc,
                    palette: palette,
                    cornerRadius: 5.0,
                    mediaDirectoryURL: store.database.mediaDirectoryURL
                )
                .frame(width: 108, height: 144)
                .readerShadow(AexusTokens.Elevation.cover(isDark: palette.isDark))

                VStack(alignment: .leading, spacing: AexusTokens.Spacing.sm) {
                    Text(doc.title)
                        .font(AexusTokens.Typography.cardTitle)
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(2)
                        .help(doc.title)

                    Grid(alignment: .leading, horizontalSpacing: AexusTokens.Spacing.lg, verticalSpacing: 5) {
                        infoRow("文件格式", doc.sourceFormatDisplayName)
                        infoRow(doc.format == .epub ? "章节与进度" : "页数与进度", readingProgressText(doc))
                        infoRow("文件大小", ByteCountFormatter.string(fromByteCount: max(0, doc.fileSize), countStyle: .file))
                        infoRow("所属文件夹", folderName)
                        infoRow("书签数量", "\(doc.bookmarks.count) 个")
                    }

                    if !doc.tags.isEmpty {
                        inspectorTags(doc.tags)
                    }
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.hairlineWidth)

            VStack(alignment: .leading, spacing: 4) {
                Text(doc.hasConvertedReadingCache ? "原始文件路径" : "本地文件路径")
                    .font(AexusTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)
                Text(sourceFilePath)
                    .font(AexusTokens.Typography.shelfItemMeta)
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .help(sourceFilePath)
            }

            if !conversionWarningText.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("转换提示")
                        .font(AexusTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.mutedText.color)
                    Text(conversionWarningText)
                        .font(AexusTokens.Typography.caption)
                        .foregroundStyle(palette.statusWarning.color)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .help(conversionWarningText)
                }
            }

            if !linkedSets.isEmpty {
                VStack(alignment: .leading, spacing: AexusTokens.Spacing.xs) {
                    Text("关联学习集（\(linkedSets.count)）")
                        .font(AexusTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.mutedText.color)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AexusTokens.Spacing.xs) {
                            ForEach(linkedSets) { ss in
                                Button {
                                    guard let current = store.database.getStudySet(id: ss.id), !current.isTrashed else {
                                        store.reloadAll()
                                        store.showToast("学习集已删除或移入回收站")
                                        return
                                    }
                                    dismiss()
                                    store.openStudySet(current)
                                } label: {
                                    HStack(spacing: 5) {
                                        ReaderIcon(.libraryStudySets, size: 13, lineWidth: 1.5)
                                        Text(ss.title)
                                            .font(AexusTokens.Typography.subbarTitle)
                                            .lineLimit(1)
                                            .help(ss.title)
                                    }
                                    .foregroundStyle(palette.accent.color)
                                    .padding(.horizontal, AexusTokens.Spacing.sm)
                                    .frame(height: 24)
                                    .background(
                                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                                            .fill(palette.sidebarSelectionPill.color)
                                    )
                                }
                                .buttonStyle(.plain)
                                .workspacePointingHand()
                            }
                        }
                    }
                }
            }

            HStack(spacing: AexusTokens.Spacing.md) {
                Button {
                    guard FileManager.default.fileExists(atPath: sourceFilePath) else {
                        store.showToast("文件已移动或不存在，无法在 Finder 中显示")
                        return
                    }
                    LibraryImportExportCoordinator.revealInFinderSafely(url: URL(fileURLWithPath: sourceFilePath))
                } label: {
                    HStack(spacing: 5) {
                        ReaderIcon(.libraryFolder, size: 14, lineWidth: 1.5)
                        Text("在 Finder 中显示")
                            .font(AexusTokens.Typography.cardBody)
                    }
                    .foregroundStyle(palette.secondaryText.color)
                }
                .buttonStyle(.plain)
                .workspacePointingHand()

                Spacer()

                ReaderDialogActionButtons(
                    cancelTitle: "关闭",
                    confirmTitle: "打开文档",
                    theme: theme,
                    isConfirmEnabled: store.documents.contains(where: { $0.id == doc.id && !$0.isTrashed }),
                    onCancel: { dismiss() },
                    onConfirm: {
                        guard let current = store.database.getDocument(id: doc.id), !current.isTrashed else {
                            store.reloadAll()
                            store.showToast("文档已删除或移入回收站")
                            return
                        }
                        dismiss()
                        store.openDocument(current)
                    }
                )
            }
        }
        .readerModalSheetSurface(palette: palette, width: 472)
    }

    private func studySetInspector(_ ss: StudySet) -> some View {
        var seenDocumentIDs = Set<String>()
        let docs = ss.documentIDs.compactMap { id -> AexusDocument? in
            guard seenDocumentIDs.insert(id).inserted else { return nil }
            return store.documents.first(where: { $0.id == id && !$0.isTrashed })
        }
        let canOpenStudySet = store.studySets.contains(where: { $0.id == ss.id && !$0.isTrashed })
        let stats = studySetStats[ss.id] ?? LibraryStudySetStats(nodeCount: 0, excerptCount: 0, flashcardCount: 0, dueCount: 0)
        let folderName = ss.folderID.flatMap { fid in store.folders.first(where: { $0.id == fid })?.name } ?? "根目录"

        return VStack(alignment: .leading, spacing: AexusTokens.Spacing.lg) {
            HStack(alignment: .top, spacing: AexusTokens.Spacing.lg) {
                let coverShape = RoundedRectangle(cornerRadius: 6.0, style: .continuous)
                LibraryStudySetMosaicCoverView(
                    studySet: ss,
                    linkedDocuments: docs,
                    nodeCount: stats.nodeCount,
                    dueCount: stats.dueCount,
                    previewNodes: studySetMiniNodes[ss.id] ?? [],
                    coverPaletteIndex: coverPalettes.index(for: ss.id),
                    palette: palette,
                    mediaDirectoryURL: store.database.mediaDirectoryURL
                )
                .padding(6)
                .frame(width: 136, height: 104)
                .background(coverShape.fill(palette.cardBackground.color))
                .clipShape(coverShape)
                .clipped()
                .overlay(
                    coverShape.strokeBorder(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.hairline)
                )
                .readerShadow(AexusTokens.Elevation.cover(isDark: palette.isDark))

                VStack(alignment: .leading, spacing: AexusTokens.Spacing.sm) {
                    Text(ss.title)
                        .font(AexusTokens.Typography.cardTitle)
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(2)
                        .help(ss.title)

                    Grid(alignment: .leading, horizontalSpacing: AexusTokens.Spacing.lg, verticalSpacing: 5) {
                        infoRow("脑图卡片", "\(stats.nodeCount) 个节点 · \(stats.excerptCount) 条摘录")
                        infoRow("复习卡片组", "\(stats.flashcardCount) 张闪卡（\(stats.dueCount) 待复习）")
                        infoRow("默认布局", ss.layoutStyle.displayTitle)
                        infoRow("所属文件夹", folderName)
                    }

                    if !ss.tags.isEmpty {
                        inspectorTags(ss.tags)
                    }
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.hairlineWidth)

            VStack(alignment: .leading, spacing: AexusTokens.Spacing.xs) {
                Text("学习集关联文档（\(docs.count)）")
                    .font(AexusTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)

                if docs.isEmpty {
                    Text(ss.documentIDs.isEmpty ? "尚未关联文档（纯脑图学习集）" : "关联文档已移入回收站或不可用")
                        .font(AexusTokens.Typography.cardBody)
                        .foregroundStyle(palette.mutedText.color)
                        .padding(.vertical, 2)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(docs) { document in
                                HStack(spacing: AexusTokens.Spacing.sm) {
                                    ReaderIcon(.libraryDocuments, size: 15, lineWidth: 1.5)
                                        .foregroundStyle(palette.secondaryText.color)
                                    Text(document.title)
                                        .font(AexusTokens.Typography.cardBody)
                                        .foregroundStyle(palette.primaryText.color)
                                        .lineLimit(1)
                                        .help(document.title)
                                    Spacer(minLength: AexusTokens.Spacing.sm)
                                    Text(document.readingExtentLabel)
                                        .font(AexusTokens.Typography.shelfItemMeta)
                                        .foregroundStyle(palette.mutedText.color)
                                }
                                .padding(.horizontal, AexusTokens.Spacing.sm)
                                .frame(height: 28)
                            }
                        }
                    }
                    .frame(height: CGFloat(min(docs.count, 5)) * 28)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .fill(palette.cardBackground.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .strokeBorder(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.hairline)
                    )
                }
            }

            HStack(spacing: AexusTokens.Spacing.md) {
                if canOpenStudySet {
                    Button {
                        guard let current = store.database.getStudySet(id: ss.id), !current.isTrashed else {
                            store.reloadAll()
                            store.showToast("学习集已删除或移入回收站")
                            return
                        }
                        dismiss()
                        store.libraryStartReview(for: current)
                    } label: {
                        HStack(spacing: 5) {
                            ReaderIcon(.libraryReview, size: 14, lineWidth: 1.5)
                            Text("开始复习")
                                .font(AexusTokens.Typography.toolbarItem())
                        }
                        .foregroundStyle(palette.accent.color)
                    }
                    .buttonStyle(.plain)
                    .workspacePointingHand()
                }

                Spacer()

                ReaderDialogActionButtons(
                    cancelTitle: "关闭",
                    confirmTitle: "打开学习集",
                    theme: theme,
                    isConfirmEnabled: canOpenStudySet,
                    onCancel: { dismiss() },
                    onConfirm: {
                        guard let current = store.database.getStudySet(id: ss.id), !current.isTrashed else {
                            store.reloadAll()
                            store.showToast("学习集已删除或移入回收站")
                            return
                        }
                        dismiss()
                        store.openStudySet(current)
                    }
                )
            }
        }
        .readerModalSheetSurface(palette: palette, width: 484)
    }

    private func inspectorTags(_ tags: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(AexusWorkspaceStore.normalizeTagList(tags), id: \.self) { cleanTag in
                    Button {
                        store.showingTrash = false
                        store.selectedFolderID = nil
                        store.selectedTag = cleanTag
                        dismiss()
                    } label: {
                        Text(AexusWorkspaceStore.formatHashtag(cleanTag))
                            .font(AexusTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                            .padding(.horizontal, 7)
                            .frame(height: 20)
                            .background(
                                RoundedRectangle(cornerRadius: AexusTokens.Radius.micro, style: .continuous)
                                    .fill(palette.subtleSurface.color)
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .workspacePointingHand()
                    .help("按标签 \(AexusWorkspaceStore.formatHashtag(cleanTag)) 筛选")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 24)
    }

    private func readingProgressText(_ document: AexusDocument) -> String {
        if document.format == .media {
            return "\(MediaTimeRange.clockLabel(document.mediaPositionMilliseconds ?? 0)) / \(document.readingExtentLabel)"
        }
        guard document.pageCount > 0 else { return document.format == .epub ? "章数待解析" : "页数待解析" }
        let page = min(max(0, document.currentPage), document.pageCount - 1) + 1
        let progress = document.readingProgress.isFinite
            ? min(1, max(0, document.readingProgress)) : 0
        return "第 \(page) / \(document.pageCount) \(document.format == .epub ? "章" : "页")（\(Int((progress * 100).rounded()))%）"
    }

    private func infoRow(_ key: String, _ val: String) -> some View {
        GridRow {
            Text(key)
                .font(AexusTokens.Typography.subbarTitle)
                .foregroundStyle(palette.mutedText.color)
                .fixedSize(horizontal: true, vertical: false)
            Text(val)
                .font(AexusTokens.Typography.subbarTitle)
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(val)
        }
    }
}
