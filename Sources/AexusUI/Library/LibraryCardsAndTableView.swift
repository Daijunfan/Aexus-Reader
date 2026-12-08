import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AexusCore
import ReaderEngine
import ReviewEngine

/// Shared Aexus Reader custom popover section builders for Library cards and list rows
/// (synchronous ViewThatFits <= 460pt, inline drill-down submenus, zero broken TapGesture button styles).
@MainActor
enum LibraryPopoverMenuSections {
    static func notebookExportItems(prefix: String, title: String, formats: [ExportFormatKind],
                                    export: @escaping (ExportFormatKind, Bool?) -> Void) -> [ReaderPopoverMenuItem] {
        formats.flatMap { format -> [ReaderPopoverMenuItem] in
            if format == .openStudyPkg {
                return [
                    .init(id: "\(prefix).backup.full", title: "\(title)完整备份（含源文件与历史版本）…", iconKind: .exportShare) {
                        export(format, true)
                    },
                    .init(id: "\(prefix).backup.notes", title: "\(title)备份（仅笔记）…", iconKind: .exportShare) {
                        export(format, false)
                    }
                ]
            }
            return [.init(id: "\(prefix).\(format.rawValue)", title: LibraryImportExportCoordinator.displayLabel(for: format), iconKind: .exportShare) {
                export(format, nil)
            }]
        }
    }

    static func documentExportItems(_ document: AexusDocument, store: AexusWorkspaceStore) -> [ReaderPopoverMenuItem] {
        notebookExportItems(prefix: "doc.export", title: "文档笔记",
                            formats: ExportFormatKind.allCases.filter { $0 != .annotatedPDF || document.format == .pdf }) { format, files in
            LibraryImportExportCoordinator.presentDocumentExportPanel(format: format, document: document, store: store, includeSourceDocuments: files)
        }
    }

    static func studyExportItems(_ study: StudySet, store: AexusWorkspaceStore) -> [ReaderPopoverMenuItem] {
        notebookExportItems(prefix: "ss.export", title: "学习集", formats: ExportFormatKind.allCases) { format, files in
            LibraryImportExportCoordinator.presentExportPanel(format: format, studySet: study, store: store, includeSourceDocuments: files)
        }
    }

    static func folderSections(
        store: AexusWorkspaceStore,
        folder: CategoryFolder,
        onOpenFolder: @escaping () -> Void,
        onCreateSubfolder: @escaping () -> Void,
        onRenameFolder: @escaping () -> Void
    ) -> [ReaderPopoverMenuSection] {
        [
            ReaderPopoverMenuSection(id: "folder.primary", items: [
                ReaderPopoverMenuItem(id: "folder.open", title: "打开文件夹", iconKind: .libraryFolder) {
                    onOpenFolder()
                },
                ReaderPopoverMenuItem(id: "folder.import", title: "添加文档到此文件夹…", iconKind: .importDocument) {
                    LibraryImportExportCoordinator.presentImportPanel(store: store, intoFolderID: folder.id)
                },
                ReaderPopoverMenuItem(id: "folder.subfolder", title: "新建子文件夹…", iconKind: .libraryFolderPlus) {
                    onCreateSubfolder()
                },
                ReaderPopoverMenuItem(id: "folder.rename", title: "重命名…", iconKind: .renamePencil) {
                    onRenameFolder()
                }
            ]),
            ReaderPopoverMenuSection(id: "folder.delete", items: [
                ReaderPopoverMenuItem(id: "folder.remove", title: "删除文件夹（保留内部项目）", iconKind: .libraryTrash, isDestructive: true) {
                    store.libraryDeleteFolderSafely(id: folder.id)
                }
            ])
        ]
    }

    static func documentSections(
        store: AexusWorkspaceStore,
        document: AexusDocument,
        onOpen: @escaping () -> Void,
        onCreateStudySet: @escaping () -> Void,
        onQuickInfo: @escaping () -> Void,
        onRename: @escaping () -> Void,
        onEditTags: @escaping () -> Void,
        onDirectDelete: @escaping () -> Void
    ) -> [ReaderPopoverMenuSection] {
        if document.isTrashed {
            return [
                ReaderPopoverMenuSection(id: "doc.trash.restore", items: [
                    ReaderPopoverMenuItem(id: "doc.restore", title: "从回收站恢复", iconKind: .refresh) {
                        store.libraryMoveDocumentsToTrash(ids: [document.id], isTrashed: false)
                    }
                ]),
                ReaderPopoverMenuSection(id: "doc.trash.delete", items: [
                    ReaderPopoverMenuItem(id: "doc.permDelete", title: "永久删除", iconKind: .libraryTrash, isDestructive: true) {
                        store.libraryDeleteDocumentsPermanently(ids: [document.id])
                    }
                ])
            ]
        }

        var openItems: [ReaderPopoverMenuItem] = [
            ReaderPopoverMenuItem(id: "doc.open", title: "在学习集中打开", iconKind: .libraryDocuments) {
                onOpen()
            },
            ReaderPopoverMenuItem(id: "doc.newStudySet", title: "在新学习集中打开…", iconKind: .libraryStudySets) {
                onCreateStudySet()
            }
        ]
        let activeSets = store.studySets.filter { !$0.isTrashed }
        if !activeSets.isEmpty {
            openItems.append(
                ReaderPopoverMenuItem(
                    id: "doc.attachStudySet",
                    title: "关联到已有学习集",
                    iconKind: .importDocument,
                    children: [
                        ReaderPopoverMenuSection(id: "doc.attach.sets", items: activeSets.map { ss in
                            ReaderPopoverMenuItem(
                                id: "attach.\(ss.id)",
                                title: ss.title,
                                iconKind: .libraryStudySets,
                                isSelected: ss.documentIDs.contains(document.id)
                            ) {
                                store.attachDocument(document.id, toStudySetID: ss.id)
                                store.showToast("已添加到学习集：\(ss.title)")
                            }
                        })
                    ]
                )
            )
        }

        var folderSections: [ReaderPopoverMenuSection] = [
            ReaderPopoverMenuSection(id: "doc.move.rootSec", items: [
                ReaderPopoverMenuItem(id: "doc.move.root", title: "根目录", iconKind: .libraryFolder, isSelected: document.folderID == nil) {
                    store.libraryMoveDocuments(ids: [document.id], toFolderID: nil)
                }
            ])
        ]
        if !store.folders.isEmpty {
            folderSections.append(
                ReaderPopoverMenuSection(id: "doc.move.folderSec", items: store.folders.map { folder in
                    ReaderPopoverMenuItem(id: "doc.move.\(folder.id)", title: folder.name, iconKind: .libraryFolder, isSelected: document.folderID == folder.id) {
                        store.libraryMoveDocuments(ids: [document.id], toFolderID: folder.id)
                    }
                })
            )
        }

        let exportItems = documentExportItems(document, store: store)

        let manageItems: [ReaderPopoverMenuItem] = [
            ReaderPopoverMenuItem(id: "doc.pin", title: document.isPinned ? "取消收藏" : "添加到收藏", iconKind: .star) {
                store.libraryTogglePinDocument(id: document.id)
            },
            ReaderPopoverMenuItem(id: "doc.rename", title: "重命名…", iconKind: .renamePencil) {
                onRename()
            },
            ReaderPopoverMenuItem(id: "doc.move", title: "移动到文件夹", iconKind: .libraryFolder, children: folderSections),
            ReaderPopoverMenuItem(id: "doc.tags", title: "设置标签…", iconKind: .libraryTag) {
                onEditTags()
            },
            ReaderPopoverMenuItem(
                id: "doc.progress",
                title: "阅读进度管理",
                iconKind: .listView,
                children: [
                    ReaderPopoverMenuSection(id: "doc.prog.sec", items: [
                        ReaderPopoverMenuItem(id: "doc.prog.done", title: "标记为已读完 (100%)", iconKind: .checkmark) {
                            store.libraryMarkDocumentCompleted(ids: [document.id])
                        },
                        ReaderPopoverMenuItem(id: "doc.prog.reset", title: "重置阅读进度", iconKind: .refresh) {
                            store.libraryResetDocumentProgress(ids: [document.id])
                        }
                    ])
                ]
            ),
            ReaderPopoverMenuItem(id: "doc.info", title: "文档信息 (Space)", iconKind: .infoCircle) {
                onQuickInfo()
            },
            ReaderPopoverMenuItem(id: "doc.finder", title: "在 Finder 中显示", iconKind: .libraryFolder) {
                LibraryImportExportCoordinator.revealInFinderSafely(URL(fileURLWithPath: document.filePath))
            },
            ReaderPopoverMenuItem(
                id: "doc.export",
                title: "导出文档备份…",
                iconKind: .exportShare,
                children: [ReaderPopoverMenuSection(id: "doc.export.sec", items: exportItems)]
            )
        ]

        let deleteItems: [ReaderPopoverMenuItem] = [
            ReaderPopoverMenuItem(
                id: "doc.trash",
                title: "移入回收站",
                iconKind: .libraryTrash,
                isDestructive: true,
                accessibilityIdentifier: "reader.library.doc.trash"
            ) {
                store.libraryMoveDocumentsToTrash(ids: [document.id], isTrashed: true)
            },
            ReaderPopoverMenuItem(
                id: "doc.directDelete",
                title: "直接删除…",
                systemImage: "trash.slash",
                isDestructive: true,
                accessibilityIdentifier: "reader.library.doc.directDelete"
            ) {
                onDirectDelete()
            }
        ]

        return [
            ReaderPopoverMenuSection(id: "doc.open.sec", items: openItems),
            ReaderPopoverMenuSection(id: "doc.manage.sec", items: manageItems),
            ReaderPopoverMenuSection(id: "doc.delete.sec", items: deleteItems)
        ]
    }

    static func studySetSections(
        store: AexusWorkspaceStore,
        studySet: StudySet,
        onOpen: @escaping () -> Void,
        onStartReview: @escaping () -> Void,
        onAttachDocuments: @escaping () -> Void,
        onQuickInfo: @escaping () -> Void,
        onRename: @escaping () -> Void,
        onEditTags: @escaping () -> Void,
        onDirectDelete: @escaping () -> Void
    ) -> [ReaderPopoverMenuSection] {
        if studySet.isTrashed {
            return [
                ReaderPopoverMenuSection(id: "ss.trash.restore", items: [
                    ReaderPopoverMenuItem(id: "ss.restore", title: "从回收站恢复", iconKind: .refresh) {
                        store.libraryMoveStudySetsToTrash(ids: [studySet.id], isTrashed: false)
                    }
                ]),
                ReaderPopoverMenuSection(id: "ss.trash.delete", items: [
                    ReaderPopoverMenuItem(id: "ss.permDelete", title: "永久删除", iconKind: .libraryTrash, isDestructive: true) {
                        store.libraryDeleteStudySetsPermanently(ids: [studySet.id])
                    }
                ])
            ]
        }

        let liveIDs = Set(store.studySets.filter { !$0.isTrashed }.map(\.id))
        let selected = store.selectedStudySetIDs.intersection(liveIDs)
        let mergeCandidateIDs = selected.contains(studySet.id) && selected.count >= 2 ? selected : []

        let primaryItems: [ReaderPopoverMenuItem] = [
            ReaderPopoverMenuItem(id: "ss.open", title: "打开学习集", iconKind: .libraryStudySets) {
                onOpen()
            },
            ReaderPopoverMenuItem(id: "ss.review", title: "开始复习", iconKind: .libraryReview) {
                onStartReview()
            },
            ReaderPopoverMenuItem(id: "ss.attachDocs", title: "管理学习集文档…", iconKind: .importDocument) {
                onAttachDocuments()
            }
        ]

        var folderSections: [ReaderPopoverMenuSection] = [
            ReaderPopoverMenuSection(id: "ss.move.rootSec", items: [
                ReaderPopoverMenuItem(id: "ss.move.root", title: "根目录", iconKind: .libraryFolder, isSelected: studySet.folderID == nil) {
                    store.libraryMoveStudySets(ids: [studySet.id], toFolderID: nil)
                }
            ])
        ]
        if !store.folders.isEmpty {
            folderSections.append(
                ReaderPopoverMenuSection(id: "ss.move.folderSec", items: store.folders.map { folder in
                    ReaderPopoverMenuItem(id: "ss.move.\(folder.id)", title: folder.name, iconKind: .libraryFolder, isSelected: studySet.folderID == folder.id) {
                        store.libraryMoveStudySets(ids: [studySet.id], toFolderID: folder.id)
                    }
                })
            )
        }

        let exportItems = studyExportItems(studySet, store: store)

        var manageItems: [ReaderPopoverMenuItem] = [
            ReaderPopoverMenuItem(id: "ss.pin", title: studySet.isPinned ? "取消收藏" : "添加到收藏", iconKind: .star) {
                store.libraryTogglePinStudySet(id: studySet.id)
            },
            ReaderPopoverMenuItem(id: "ss.rename", title: "重命名…", iconKind: .renamePencil) {
                onRename()
            },
            ReaderPopoverMenuItem(id: "ss.duplicate", title: "克隆学习集", iconKind: .copyClip) {
                _ = store.libraryDuplicateStudySet(id: studySet.id)
            }
        ]
        if mergeCandidateIDs.count >= 2 {
            manageItems.append(
                ReaderPopoverMenuItem(
                    id: "ss.merge",
                    title: "将所选 \(mergeCandidateIDs.count) 个合并为新学习集",
                    iconKind: .libraryStudySets,
                    accessibilityIdentifier: "library.studySets.mergeSelection"
                ) {
                    _ = store.libraryMergeStudySets(ids: mergeCandidateIDs)
                }
            )
        }
        manageItems.append(contentsOf: [
            ReaderPopoverMenuItem(id: "ss.move", title: "移动到文件夹", iconKind: .libraryFolder, children: folderSections),
            ReaderPopoverMenuItem(id: "ss.tags", title: "设置标签…", iconKind: .libraryTag) {
                onEditTags()
            },
            ReaderPopoverMenuItem(id: "ss.info", title: "学习集信息 (Space)", iconKind: .infoCircle) {
                onQuickInfo()
            },
            ReaderPopoverMenuItem(
                id: "ss.export",
                title: "导出学习集备份…",
                iconKind: .exportShare,
                children: [ReaderPopoverMenuSection(id: "ss.export.sec", items: exportItems)]
            )
        ])

        let deleteItems: [ReaderPopoverMenuItem] = [
            ReaderPopoverMenuItem(
                id: "ss.trash",
                title: "移入回收站",
                iconKind: .libraryTrash,
                isDestructive: true,
                accessibilityIdentifier: "reader.library.studySet.trash"
            ) {
                store.libraryMoveStudySetsToTrash(ids: [studySet.id], isTrashed: true)
            },
            ReaderPopoverMenuItem(
                id: "ss.directDelete",
                title: "直接删除…",
                systemImage: "trash.slash",
                isDestructive: true,
                accessibilityIdentifier: "reader.library.studySet.directDelete"
            ) {
                onDirectDelete()
            }
        ]

        return [
            ReaderPopoverMenuSection(id: "ss.primary.sec", items: primaryItems),
            ReaderPopoverMenuSection(id: "ss.manage.sec", items: manageItems),
            ReaderPopoverMenuSection(id: "ss.delete.sec", items: deleteItems)
        ]
    }
}

/// The library keeps metadata inside a nearly square-cornered paper card.
/// Hover changes only its quiet edge; the cover must not jump under the pointer.
private struct ReaderLibraryMetadataCard: ViewModifier {
    let palette: AexusThemePalette
    var isHovered = false
    var isSelected = false
    var isDropTargeted = false
    var height: CGFloat = LibraryCardTokens.shelfCardHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: LibraryCardTokens.cardCornerRadius, style: .continuous)
        let cardFill: Color = palette.preset == .darkBlack
            ? palette.cardElevatedBackground.withOpacity(0.84).color
            : palette.cardBackground.color
        let strokeColor: Color = {
            if isDropTargeted { return palette.accent.color }
            if isSelected { return palette.accent.withOpacity(palette.isDark ? 0.88 : 0.78).color }
            if isHovered { return palette.cardBorder.withOpacity(palette.isDark ? 0.95 : 0.85).color }
            return palette.isDark
                ? palette.cardBorder.withOpacity(0.54).color
                : palette.cardBorder.withOpacity(0.48).color
        }()
        let strokeWidth: CGFloat = isDropTargeted
            ? AexusTokens.Stroke.selection
            : (isSelected ? AexusTokens.Stroke.selection : AexusTokens.Stroke.hairline)

        content
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(cardFill)
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(strokeColor, lineWidth: strokeWidth)
            }
            .readerShadow(isHovered || isSelected
                ? AexusTokens.Elevation.card(isDark: palette.isDark)
                : AexusTokens.Elevation.cover(isDark: palette.isDark))
            .animation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
            .animation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion), value: isSelected)
            .animation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion), value: isDropTargeted)
    }
}

private struct ReaderLibrarySelectionMark: View {
    let isSelected: Bool
    let palette: AexusThemePalette
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            ReaderIcon(isSelected ? .selectionCircleOn : .selectionCircleOff, size: 21)
                .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                .background(Circle().fill(palette.cardBackground.color))
        }
        .buttonStyle(.plain)
        .marginPointingHand()
        .accessibilityLabel(isSelected ? "取消选择" : "选择")
    }
}

// MARK: - Sort, Filter & Metrics Types

enum LibrarySortField: String, CaseIterable, Sendable {
    case recent = "最近阅读"
    case updated = "修改时间"
    case created = "添加时间"
    case title = "名称"
    case progress = "阅读进度"
    case size = "大小"
    case cards = "卡片数量"
}

enum LibraryReadingStatusFilter: String, CaseIterable, Sendable {
    case all = "全部状态"
    case unread = "未读"
    case reading = "阅读中"
    case completed = "已读完"
    case bookmarked = "含书签"
    case inStudySet = "已关联学习集"
}

enum LibrarySelectionModifier: Equatable, Sendable {
    case replace
    case toggle
    case extendRange
    case extendRangeAdditively

    @MainActor
    static func fromCurrentModifiers(isBatchMode: Bool) -> LibrarySelectionModifier {
        let flags = NSEvent.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags.contains(.shift) {
            return flags.contains(.command) ? .extendRangeAdditively : .extendRange
        }
        if flags.contains(.command) || isBatchMode {
            return .toggle
        }
        return .replace
    }
}

/// A browse click is navigation. Selection requires an explicit mode or modifier;
/// an existing keyboard selection must never silently change the next click.
enum LibraryPrimaryAction: String, Sendable {
    case open
    case replaceSelection
    case toggleSelection
    case extendSelection
    case extendSelectionAdditively
    case ignore
}

enum LibraryPrimaryActionPolicy {
    static func resolve(
        isBatchMode: Bool,
        isTrashed: Bool,
        modifierFlags: NSEvent.ModifierFlags
    ) -> LibraryPrimaryAction {
        // Control-click belongs to the native context menu, not card navigation.
        if modifierFlags.contains(.control) { return .ignore }
        if modifierFlags.contains(.shift) {
            return modifierFlags.contains(.command) ? .extendSelectionAdditively : .extendSelection
        }
        if modifierFlags.contains(.command) || isBatchMode { return .toggleSelection }
        if isTrashed { return .replaceSelection }
        return .open
    }

    @MainActor
    @discardableResult
    static func perform(
        isBatchMode: Bool,
        isTrashed: Bool,
        modifierFlags: NSEvent.ModifierFlags,
        onSelect: (LibrarySelectionModifier) -> Void,
        onOpen: () -> Void
    ) -> LibraryPrimaryAction {
        let action = resolve(
            isBatchMode: isBatchMode,
            isTrashed: isTrashed,
            modifierFlags: modifierFlags
        )
        switch action {
        case .open: onOpen()
        case .replaceSelection: onSelect(.replace)
        case .toggleSelection: onSelect(.toggle)
        case .extendSelection: onSelect(.extendRange)
        case .extendSelectionAdditively: onSelect(.extendRangeAdditively)
        case .ignore: break
        }
        return action
    }
}

@MainActor
private struct LibraryPrimaryActionModifier: ViewModifier {
    let isBatchMode: Bool
    let isTrashed: Bool
    let onSelect: (LibrarySelectionModifier) -> Void
    let onOpen: () -> Void

    func body(content: Content) -> some View {
        content
            .onTapGesture {
                perform(modifierFlags: NSEvent.modifierFlags)
            }
            .accessibilityAction {
                // Accessibility activation is deliberate, independent of held keys.
                perform(modifierFlags: [])
            }
    }

    private func perform(modifierFlags: NSEvent.ModifierFlags) {
        LibraryPrimaryActionPolicy.perform(
            isBatchMode: isBatchMode,
            isTrashed: isTrashed,
            modifierFlags: modifierFlags,
            onSelect: onSelect,
            onOpen: onOpen
        )
    }
}

@MainActor
extension View {
    func libraryPrimaryAction(
        isBatchMode: Bool,
        isTrashed: Bool,
        onSelect: @escaping (LibrarySelectionModifier) -> Void,
        onOpen: @escaping () -> Void
    ) -> some View {
        modifier(LibraryPrimaryActionModifier(
            isBatchMode: isBatchMode,
            isTrashed: isTrashed,
            onSelect: onSelect,
            onOpen: onOpen
        ))
    }
}

struct LibraryStudySetStats: Sendable {
    let nodeCount: Int
    let excerptCount: Int
    let flashcardCount: Int
    let dueCount: Int
}

enum ReaderShelfDateFormatter {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f
    }()

    private static let compactFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yy/MM/dd HH:mm"
        return f
    }()

    static func string(from date: Date, compact: Bool = false) -> String {
        compact ? compactFormatter.string(from: date) : formatter.string(from: date)
    }
}

// MARK: - Exact List Table Column Geometry (`110 / 130 / 84 / 100 / 80 / 132 / 36` at >=920pt, Zero Clipping at 1024pt)

struct LibraryTableColumnMetrics: Sendable {
    let isCompact: Bool
    let categoryWidth: CGFloat
    let tagsWidth: CGFloat
    let pagesOrNodesWidth: CGFloat
    let progressWidth: CGFloat
    let sizeWidth: CGFloat
    let recentWidth: CGFloat
    let actionWidth: CGFloat
    var horizontalSpacing: CGFloat { isCompact ? 10 : 12 }
    var rowHorizontalPadding: CGFloat { isCompact ? AexusTokens.Spacing.md : 14 }

    init(availableWidth: CGFloat) {
        if availableWidth <= 0 || availableWidth >= 920 {
            self.isCompact = false
            self.categoryWidth = 108
            self.tagsWidth = 126
            self.pagesOrNodesWidth = 64
            self.progressWidth = 72
            self.sizeWidth = 64
            self.recentWidth = 114
            self.actionWidth = 30
        } else {
            self.isCompact = true
            self.categoryWidth = 82
            self.tagsWidth = 86
            self.pagesOrNodesWidth = 58
            self.progressWidth = 68
            self.sizeWidth = 60
            self.recentWidth = 94
            self.actionWidth = 28
        }
    }
}

// MARK: - Document library metadata cards (Aexus Reader macOS 160 × 200pt)

struct LibraryFolderGridCard: View {
    @ObservedObject var store: AexusWorkspaceStore
    let folder: CategoryFolder
    let itemCount: Int
    var previewDocuments: [AexusDocument] = []
    var lastModified: Date? = nil
    var itemUnitLabel: String = "份文档"
    var onOpenFolder: () -> Void
    var onRenameFolder: () -> Void
    var onCreateSubfolder: () -> Void

    @State private var isHovered = false
    @State private var isDropTargeted = false
    private var palette: AexusThemePalette { store.palette }

    var body: some View {
        VStack(spacing: 0) {
            LibraryFolderCoverGraphicView(
                itemCount: itemCount, palette: palette, isDropTargeted: isDropTargeted
            )
            .frame(width: LibraryCardTokens.folderIconWidth, height: LibraryCardTokens.folderIconHeight)
            .frame(maxWidth: .infinity)
            .frame(height: LibraryCardTokens.documentCoverStageHeight)

            Text(folder.name.replacingOccurrences(of: "_", with: "\u{200B}_"))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(2)
                .truncationMode(.tail)
                .allowsTightening(true)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .frame(height: LibraryCardTokens.cardTitleHeight, alignment: .top)

            HStack(spacing: 4) {
                Spacer(minLength: 0)
                ReaderCustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 204,
                    maxWidth: 264,
                    controlID: "reader.library.folder.more.\(folder.id)",
                    controlLabel: "文件夹更多操作",
                    sections: {
                        LibraryPopoverMenuSections.folderSections(
                            store: store,
                            folder: folder,
                            onOpenFolder: onOpenFolder,
                            onCreateSubfolder: onCreateSubfolder,
                            onRenameFolder: onRenameFolder
                        )
                    }
                ) {
                    ReaderIcon(.ellipsis, size: 14.5)
                        .foregroundStyle(isHovered ? palette.primaryText.color : palette.secondaryText.color)
                        .frame(width: 24, height: 20)
                }
                .accessibilityLabel("更多操作")
            }
            .padding(.horizontal, 5)
            .frame(height: LibraryCardTokens.cardFooterHeight)
        }
        .modifier(ReaderLibraryMetadataCard(
            palette: palette, isHovered: isHovered, isDropTargeted: isDropTargeted
        ))
        .contentShape(Rectangle())
        .marginPointingHand()
        .onHover { isHovered = $0 }
        .onTapGesture { onOpenFolder() }
        .onDrag {
            NSItemProvider(object: LibraryDragPayload.encodeFolder(folder.id) as NSString)
        }
        .onDrop(of: [UTType.fileURL, UTType.plainText], isTargeted: $isDropTargeted) { providers in
            LibraryImportExportCoordinator.handleDropProviders(
                providers, store: store, targetFolderID: folder.id
            )
        }
        .contextMenu { folderMenuItems }
        .accessibilityLabel("\(folder.name)，文件夹，\(itemCount) 项")
    }

    @ViewBuilder
    private var folderMenuItems: some View {
        Button(action: onOpenFolder) {
            Label { Text("打开文件夹") } icon: { ReaderIcon(.libraryFolder) }
        }
        Button {
            LibraryImportExportCoordinator.presentImportPanel(store: store, intoFolderID: folder.id)
        } label: {
            Label { Text("添加文档到此文件夹…") } icon: { ReaderIcon(.importDocument) }
        }
        Button(action: onCreateSubfolder) {
            Label { Text("新建子文件夹…") } icon: { ReaderIcon(.libraryFolderPlus) }
        }
        Button(action: onRenameFolder) {
            Label { Text("重命名…") } icon: { ReaderIcon(.renamePencil) }
        }
        Divider()
        Button(role: .destructive) {
            store.libraryDeleteFolderSafely(id: folder.id)
        } label: {
            Label { Text("删除文件夹（保留内部项目）") } icon: { ReaderIcon(.libraryTrash) }
        }
    }
}

struct LibraryDocumentGridCard: View {
    @ObservedObject var store: AexusWorkspaceStore
    let document: AexusDocument
    let cardCount: Int
    let folderName: String?
    let isBatchMode: Bool
    let isSelected: Bool
    var onSelect: (LibrarySelectionModifier) -> Void
    var onOpen: () -> Void
    var onCreateStudySetFromDoc: () -> Void
    var onQuickInfo: () -> Void = {}
    var onRename: () -> Void
    var onEditTags: () -> Void
    var onDirectDelete: () -> Void = {}

    @State private var isHovered = false
    private var palette: AexusThemePalette { store.palette }

    static func formatBadgeLabel(for document: AexusDocument) -> String {
        if document.hasConvertedReadingCache {
            return document.sourceFormatDisplayName
        }
        switch document.format {
        case .pdf: return "PDF"
        case .epub: return "EPUB"
        case .markdown: return "MD"
        case .image: return "IMG"
        case .media: return document.sourceFormatDisplayName
        }
    }

    private var formatShortLabel: String {
        Self.formatBadgeLabel(for: document)
    }

    private var formatTint: Color {
        switch document.format {
        case .pdf: return palette.statusDanger.color
        case .epub: return AexusTokens.swatch(15).cardHeader.color
        case .markdown: return palette.accent.color
        case .image: return palette.statusSuccess.color
        case .media: return palette.accent.color
        }
    }

    private var categoryLabel: String {
        folderName ?? document.tags.first ?? ""
    }

    var body: some View {
        let coverShape = RoundedRectangle(cornerRadius: LibraryCardTokens.coverCornerRadius, style: .continuous)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                LibraryDocumentCoverView(
                    document: document,
                    palette: palette,
                    cornerRadius: LibraryCardTokens.coverCornerRadius,
                    mediaDirectoryURL: store.database.mediaDirectoryURL
                )
                .overlay {
                    if palette.isDark && (document.format == .pdf || document.format == .markdown) {
                        coverShape.fill(Color.black.opacity(0.06))
                    }
                }
                .clipShape(coverShape)
                .overlay {
                    coverShape.strokeBorder(
                        palette.cardBorder.withOpacity(palette.isDark ? 0.42 : 0.52).color,
                        lineWidth: AexusTokens.Stroke.hairline
                    )
                }
                .readerShadow(AexusTokens.Elevation.cover(isDark: palette.isDark))
                .frame(
                    width: LibraryCardTokens.documentCoverWidth,
                    height: LibraryCardTokens.documentCoverHeight
                )
                .padding(.top, LibraryCardTokens.documentCoverTopPadding)

                HStack(alignment: .top, spacing: 2) {
                    if isBatchMode || isSelected {
                        ReaderLibrarySelectionMark(isSelected: isSelected, palette: palette, onToggle: { onSelect(.toggle) })
                    } else {
                        Text(formatShortLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(formatTint)
                    }
                    Spacer(minLength: 0)
                    if document.format != .image && document.pageCount > 0 {
                        Text("\(document.pageCount)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.mutedText.color)
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 9)
            }
            .frame(maxWidth: .infinity)
            .frame(height: LibraryCardTokens.documentCoverStageHeight)

            Text(document.title.replacingOccurrences(of: "_", with: "\u{200B}_"))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(2)
                .truncationMode(.tail)
                .allowsTightening(true)
                .multilineTextAlignment(.center)
                .padding(.horizontal, LibraryCardTokens.cardInnerHorizontalPadding)
                .frame(maxWidth: .infinity)
                .frame(height: LibraryCardTokens.cardTitleHeight, alignment: .top)

            HStack(spacing: 4) {
                Text(categoryLabel)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(1)
                if document.isPinned {
                    ReaderIcon(.star, size: 10)
                        .foregroundStyle(palette.statusWarning.color)
                }
                Spacer(minLength: 0)
                ReaderCustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 204,
                    maxWidth: 268,
                    controlID: "reader.library.doc.more.\(document.id)",
                    controlLabel: "文档更多操作",
                    sections: {
                        LibraryPopoverMenuSections.documentSections(
                            store: store,
                            document: document,
                            onOpen: onOpen,
                            onCreateStudySet: onCreateStudySetFromDoc,
                            onQuickInfo: onQuickInfo,
                            onRename: onRename,
                            onEditTags: onEditTags,
                            onDirectDelete: onDirectDelete
                        )
                    }
                ) {
                    ReaderIcon(.ellipsis, size: 14.5)
                        .foregroundStyle(isHovered ? palette.primaryText.color : palette.secondaryText.color)
                        .frame(width: 24, height: 20)
                }
                .accessibilityLabel("更多操作")
                .accessibilityIdentifier("reader.library.doc.more.\(document.id)")
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(height: LibraryCardTokens.cardFooterHeight)
        }
        .modifier(ReaderLibraryMetadataCard(
            palette: palette, isHovered: isHovered, isSelected: isSelected
        ))
        .contentShape(Rectangle())
        .marginPointingHand()
        .onHover { isHovered = $0 }
        .libraryPrimaryAction(
            isBatchMode: isBatchMode,
            isTrashed: document.isTrashed,
            onSelect: onSelect,
            onOpen: onOpen
        )
        .onDrag {
            NSItemProvider(object: LibraryDragPayload.encodeDocument(document.id) as NSString)
        }
        .contextMenu { documentMenu }
        .help("\(document.title) · \(formatShortLabel) · \(document.readingExtentLabel) · \(cardCount) 张卡片")
    }

    private var documentMenu: some View {
        LibraryDocumentContextMenu(
            store: store, document: document, onOpen: onOpen,
            onCreateStudySet: onCreateStudySetFromDoc, onQuickInfo: onQuickInfo,
            onRename: onRename, onEditTags: onEditTags, onDirectDelete: onDirectDelete
        )
    }
}

// MARK: - Study set cards: real document / mind-map contact previews (Aexus Reader 176pt)

struct LibraryStudySetGridCard: View {
    @ObservedObject var store: AexusWorkspaceStore
    let studySet: StudySet
    let linkedDocs: [AexusDocument]
    let stats: LibraryStudySetStats
    var previewNodes: [LibraryMiniNodePreview] = []
    var coverPaletteIndex: Int? = nil
    let folderName: String?
    let isBatchMode: Bool
    let isSelected: Bool
    var onSelect: (LibrarySelectionModifier) -> Void
    var onOpen: () -> Void
    var onStartReview: () -> Void
    var onAttachDocuments: () -> Void
    var onQuickInfo: () -> Void = {}
    var onRename: () -> Void
    var onEditTags: () -> Void
    var onDirectDelete: () -> Void = {}

    @State private var isHovered = false
    private var palette: AexusThemePalette { store.palette }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                LibraryStudySetMosaicCoverView(
                    studySet: studySet, linkedDocuments: linkedDocs,
                    nodeCount: stats.nodeCount, dueCount: stats.dueCount,
                    previewNodes: previewNodes,
                    coverPaletteIndex: coverPaletteIndex,
                    palette: palette, mediaDirectoryURL: store.database.mediaDirectoryURL
                )
                .padding(.horizontal, 9)
                .padding(.top, 10)
                .padding(.bottom, 10)

                if isBatchMode || isSelected {
                    ReaderLibrarySelectionMark(isSelected: isSelected, palette: palette, onToggle: { onSelect(.toggle) })
                        .padding(6)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: LibraryCardTokens.studySetStageHeight)

            Text(studySet.title.replacingOccurrences(of: "_", with: "\u{200B}_"))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(2)
                .truncationMode(.tail)
                .allowsTightening(true)
                .multilineTextAlignment(.center)
                .padding(.horizontal, LibraryCardTokens.cardInnerHorizontalPadding)
                .frame(maxWidth: .infinity)
                .frame(height: LibraryCardTokens.studySetTitleHeight, alignment: .top)

            HStack(spacing: 4) {
                Text(folderName ?? studySet.tags.first ?? "")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(1)
                if studySet.isPinned {
                    ReaderIcon(.star, size: 10)
                        .foregroundStyle(palette.statusWarning.color)
                }
                Spacer(minLength: 0)
                ReaderCustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 204,
                    maxWidth: 268,
                    controlID: "reader.library.studySet.more.\(studySet.id)",
                    controlLabel: "学习集更多操作",
                    sections: {
                        LibraryPopoverMenuSections.studySetSections(
                            store: store,
                            studySet: studySet,
                            onOpen: onOpen,
                            onStartReview: onStartReview,
                            onAttachDocuments: onAttachDocuments,
                            onQuickInfo: onQuickInfo,
                            onRename: onRename,
                            onEditTags: onEditTags,
                            onDirectDelete: onDirectDelete
                        )
                    }
                ) {
                    ReaderIcon(.ellipsis, size: 14.5)
                        .foregroundStyle(isHovered ? palette.primaryText.color : palette.secondaryText.color)
                        .frame(width: 24, height: 20)
                }
                .accessibilityLabel("更多操作")
                .accessibilityIdentifier("reader.library.studySet.more.\(studySet.id)")
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(height: LibraryCardTokens.cardFooterHeight)
        }
        .modifier(ReaderLibraryMetadataCard(
            palette: palette, isHovered: isHovered, isSelected: isSelected, height: LibraryCardTokens.studySetCardHeight
        ))
        .contentShape(Rectangle())
        .marginPointingHand()
        .onHover { isHovered = $0 }
        .libraryPrimaryAction(
            isBatchMode: isBatchMode,
            isTrashed: studySet.isTrashed,
            onSelect: onSelect,
            onOpen: onOpen
        )
        .onDrag {
            NSItemProvider(object: LibraryDragPayload.encodeStudySet(studySet.id) as NSString)
        }
        .contextMenu { studySetMenu }
        .help("\(studySet.title) · \(linkedDocs.count) 份文档 · \(stats.nodeCount) 张卡片 · \(stats.dueCount) 待复习")
    }

    private var studySetMenu: some View {
        LibraryStudySetContextMenu(
            store: store, studySet: studySet, onOpen: onOpen,
            onStartReview: onStartReview, onAttachDocuments: onAttachDocuments,
            onQuickInfo: onQuickInfo, onRename: onRename, onEditTags: onEditTags,
            onDirectDelete: onDirectDelete
        )
    }
}

// MARK: - 3. AppKit-Grade List Table (`30pt` Header, `38pt` Rows, `22×29pt` Mini Covers & `24×20pt` Mini `bigfolder`)

struct LibraryListTableHeaderBar: View {
    let isStudySetMode: Bool
    @Binding var sortField: LibrarySortField
    @Binding var sortAscending: Bool
    let palette: AexusThemePalette
    var availableWidth: CGFloat = 1040
    var showSelectionSlot: Bool = false
    var isTrashMode: Bool = false

    var body: some View {
        let theme = ReaderLibraryTheme(palette: palette)
        let cols = LibraryTableColumnMetrics(availableWidth: availableWidth)

        HStack(spacing: cols.horizontalSpacing) {
            HStack(spacing: 0) {
                if showSelectionSlot {
                    Color.clear.frame(width: 16 + AexusTokens.Spacing.sm)
                }
                headerCell("名称", target: .title, alignment: .leading, theme: theme)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            staticHeaderLabel(isTrashMode ? "原位置" : "所属文件夹", alignment: .leading, theme: theme)
                .frame(width: cols.categoryWidth, alignment: .leading)

            staticHeaderLabel("标签", alignment: .leading, theme: theme)
                .padding(.trailing, 6)
                .frame(width: cols.tagsWidth, alignment: .leading)

            headerCell(isStudySetMode ? "节点数" : (isTrashMode ? "页数" : "页数/章数"), target: .cards, alignment: .leading, theme: theme)
                .frame(width: cols.pagesOrNodesWidth, alignment: .leading)

            headerCell(isStudySetMode ? "复习状态" : (isTrashMode ? "进度" : "阅读进度"), target: .progress, alignment: .leading, theme: theme)
                .frame(width: cols.progressWidth, alignment: .leading)

            headerCell("大小", target: .size, alignment: .leading, theme: theme)
                .frame(width: cols.sizeWidth, alignment: .leading)

            headerCell(isTrashMode ? "日期" : (isStudySetMode ? "最近更新" : "最近打开"), target: .recent, alignment: .leading, theme: theme)
                .frame(width: cols.recentWidth, alignment: .leading)

            staticHeaderLabel("操作", alignment: .center, theme: theme)
                .frame(width: cols.actionWidth, alignment: .center)
        }
        .padding(.horizontal, cols.rowHorizontalPadding)
        .frame(height: 30)
        .background(theme.headerBarBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.stageHairline).frame(height: AexusTokens.Stroke.hairline)
        }
    }

    private func staticHeaderLabel(_ label: String, alignment: Alignment, theme: ReaderLibraryTheme) -> some View {
        Text(label)
            .font(AexusTokens.Typography.sectionHeader)
            .foregroundStyle(theme.mutedText)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    private func headerCell(_ label: String, target: LibrarySortField, alignment: Alignment, theme: ReaderLibraryTheme) -> some View {
        let active = sortField == target
            || (isStudySetMode && target == .recent && sortField == .updated)
        return Button {
            if active {
                sortAscending.toggle()
            } else {
                sortField = target
                sortAscending = (target == .title)
            }
        } label: {
            HStack(spacing: AexusTokens.Spacing.xxs) {
                Text(label)
                    .font(AexusTokens.Typography.sectionHeader)
                    .foregroundStyle(active ? theme.primaryText : theme.mutedText)
                    .lineLimit(1)
                if active {
                    ReaderIcon(sortAscending ? .chevronUp : .chevronDown, size: 10)
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(theme.activeBlue)
                }
            }
            .frame(maxWidth: .infinity, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .marginPointingHand()
    }
}

struct LibraryFolderListRow: View {
    @ObservedObject var store: AexusWorkspaceStore
    let folder: CategoryFolder
    let itemCount: Int
    var availableWidth: CGFloat = 1040
    var showSelectionSlot: Bool = false
    var onOpenFolder: () -> Void
    var onRenameFolder: () -> Void

    @State private var isHovered = false
    @State private var isDropTargeted = false
    private var palette: AexusThemePalette { store.palette }
    private var theme: ReaderLibraryTheme { ReaderLibraryTheme(palette: palette) }

    var body: some View {
        let cols = LibraryTableColumnMetrics(availableWidth: availableWidth)

        HStack(spacing: cols.horizontalSpacing) {
            HStack(spacing: AexusTokens.Spacing.sm) {
                if showSelectionSlot {
                    Color.clear.frame(width: 16)
                }

                LibraryFolderCoverGraphicView(
                    itemCount: itemCount,
                    palette: palette,
                    isDropTargeted: isDropTargeted
                )
                .frame(width: 32, height: 30)

                Text(folder.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("—")
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(theme.mutedText)
                .frame(width: cols.categoryWidth, alignment: .leading)

            Text("—")
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(theme.mutedText)
                .frame(width: cols.tagsWidth, alignment: .leading)

            Text("\(itemCount) 项")
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(theme.secondaryText)
                .frame(width: cols.pagesOrNodesWidth, alignment: .leading)

            Text("—")
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(theme.mutedText)
                .frame(width: cols.progressWidth, alignment: .leading)

            Text("—")
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(theme.mutedText)
                .frame(width: cols.sizeWidth, alignment: .leading)

            Text(ReaderShelfDateFormatter.string(from: folder.createdAt, compact: cols.isCompact))
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(theme.mutedText)
                .lineLimit(1)
                .frame(width: cols.recentWidth, alignment: .leading)

            ReaderIcon(.chevronRight, size: 12.5)
                .foregroundStyle(theme.mutedText)
                .frame(width: cols.actionWidth, alignment: .center)
        }
        .padding(.horizontal, cols.rowHorizontalPadding)
        .frame(height: 50)
        .background(
            isDropTargeted
                ? theme.selectedSidebarPill
                : (isHovered ? palette.hoverFill.color : theme.paperSurface)
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.stageHairline).frame(height: AexusTokens.Stroke.hairline)
        }
        .contentShape(Rectangle())
        .marginPointingHand()
        .onHover { isHovered = $0 }
        .onTapGesture { onOpenFolder() }
        .onDrop(of: [UTType.fileURL, UTType.plainText], isTargeted: $isDropTargeted) { providers in
            LibraryImportExportCoordinator.handleDropProviders(providers, store: store, targetFolderID: folder.id)
        }
        .contextMenu {
            Button("打开文件夹") { onOpenFolder() }
            Button("重命名…") { onRenameFolder() }
            Divider()
            Button("删除文件夹（保留内部项目）", role: .destructive) {
                store.libraryDeleteFolderSafely(id: folder.id)
            }
        }
    }
}

struct LibraryDocumentListRow: View {
    @ObservedObject var store: AexusWorkspaceStore
    let document: AexusDocument
    let cardCount: Int
    let folderName: String?
    let isBatchMode: Bool
    let isSelected: Bool
    var availableWidth: CGFloat = 1040
    var showSelectionSlot: Bool? = nil
    var onSelect: (LibrarySelectionModifier) -> Void
    var onOpen: () -> Void
    var onCreateStudySet: () -> Void
    var onQuickInfo: () -> Void = {}
    var onRename: () -> Void
    var onEditTags: () -> Void
    var onDirectDelete: () -> Void = {}

    @State private var isHovered = false
    private var palette: AexusThemePalette { store.palette }
    private var theme: ReaderLibraryTheme { ReaderLibraryTheme(palette: palette) }

    var body: some View {
        let cols = LibraryTableColumnMetrics(availableWidth: availableWidth)
        let pct = document.readingProgress.isFinite ? Int((min(1.0, max(0.0, document.readingProgress)) * 100).rounded()) : 0
        let hasSelectionSlot = showSelectionSlot ?? (isBatchMode || isSelected)

        HStack(spacing: cols.horizontalSpacing) {
            // 1. 名称 (`24×32pt` mini cover + pin star + title)
            HStack(spacing: AexusTokens.Spacing.sm) {
                if hasSelectionSlot {
                    Button { onSelect(.toggle) } label: {
                        ReaderIcon(isSelected ? .selectionCircleOn : .selectionCircleOff, size: 16)
                            .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                            .frame(width: 16)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSelected ? "取消选择" : "选择")
                }

                LibraryDocumentCoverView(
                    document: document,
                    palette: palette,
                    cornerRadius: 3.0,
                    mediaDirectoryURL: store.database.mediaDirectoryURL
                )
                .frame(width: 32, height: 42)
                .readerShadow(AexusTokens.Elevation.card(isDark: palette.isDark))

                if document.isPinned {
                    ReaderIcon(.star, size: 12.5)
                        .foregroundStyle(palette.statusWarning.color)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(document.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSelected ? theme.activeBlue : theme.primaryText)
                        .lineLimit(1)

                    Text(LibraryDocumentGridCard.formatBadgeLabel(for: document))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(theme.mutedText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 2. 所属文件夹 (`108pt`)
            Text(folderName ?? "根目录")
                .font(AexusTokens.Typography.subbarTitle)
                .foregroundStyle(folderName == nil ? theme.mutedText : theme.secondaryText)
                .lineLimit(1)
                .frame(width: cols.categoryWidth, alignment: .leading)

            // 3. 标签（幂等 `#` 前缀保护，右侧留白避免与页数列贴边）
            Text(document.tags.isEmpty ? "—" : document.tags.map { AexusWorkspaceStore.formatHashtag($0) }.joined(separator: " · "))
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
                .lineLimit(1)
                .padding(.trailing, 6)
                .frame(width: cols.tagsWidth, alignment: .leading)

            // 4. 页数/节点 (`84pt`)
            let unit = document.format == .epub ? "章" : "页"
            Text(cardCount > 0 ? "\(max(1, document.pageCount)) \(unit) · \(cardCount) 卡" : "\(max(1, document.pageCount)) \(unit)")
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(theme.secondaryText)
                .lineLimit(1)
                .frame(width: cols.pagesOrNodesWidth, alignment: .leading)

            // 5. 阅读进度（纯等宽数字，零绿色进度条）
            Text("\(pct)%")
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(pct > 0 ? palette.secondaryText.color : palette.mutedText.color)
                .frame(width: cols.progressWidth, alignment: .leading)

            // 6. 大小 (`80pt`)
            Text(Self.formatLocalizedByteSize(max(0, document.fileSize)))
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(theme.mutedText)
                .lineLimit(1)
                .frame(width: cols.sizeWidth, alignment: .leading)

            // 7. 最近打开 (`132pt`)
            Text(ReaderShelfDateFormatter.string(from: document.lastOpenedAt ?? document.updatedAt, compact: cols.isCompact))
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(theme.mutedText)
                .lineLimit(1)
                .frame(width: cols.recentWidth, alignment: .leading)

            // 8. 操作 `•••` (`36pt`, Hover 激活原生菜单避免静息态幽灵按钮)
            Group {
                if document.isTrashed {
                    Button {
                        store.libraryMoveDocumentsToTrash(ids: [document.id], isTrashed: false)
                    } label: {
                        ReaderIcon(.refresh, size: 13.5)
                            .foregroundStyle(theme.activeBlue)
                            .frame(width: 28, height: 24)
                            .background(RoundedRectangle(cornerRadius: AexusTokens.Radius.control).fill(theme.selectedSidebarPill))
                    }
                    .buttonStyle(.plain)
                    .help("从回收站恢复")
                } else {
                    ReaderCustomPopoverButton(
                        palette: palette,
                        arrowEdge: .bottom,
                        minWidth: 204,
                        maxWidth: 268,
                        controlID: "reader.library.doc.more.\(document.id)",
                        controlLabel: "文档更多操作",
                        sections: {
                            LibraryPopoverMenuSections.documentSections(
                                store: store,
                                document: document,
                                onOpen: onOpen,
                                onCreateStudySet: onCreateStudySet,
                                onQuickInfo: onQuickInfo,
                                onRename: onRename,
                                onEditTags: onEditTags,
                                onDirectDelete: onDirectDelete
                            )
                        }
                    ) {
                        ReaderIcon(.ellipsis, size: 14)
                            .foregroundStyle(isHovered ? theme.primaryText : theme.mutedText.opacity(0.65))
                            .frame(width: 28, height: 24)
                    }
                    .accessibilityLabel("更多操作")
                    .accessibilityIdentifier("reader.library.doc.more.\(document.id)")
                }
            }
            .frame(width: cols.actionWidth, alignment: .center)
        }
        .padding(.horizontal, cols.rowHorizontalPadding)
        .frame(height: 50)
        .background(
            isSelected
                ? theme.selectedSidebarPill
                : (isHovered ? palette.hoverFill.color : theme.paperSurface)
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.stageHairline).frame(height: AexusTokens.Stroke.hairline)
        }
        .contentShape(Rectangle())
        .marginPointingHand()
        .onHover { isHovered = $0 }
        .libraryPrimaryAction(
            isBatchMode: isBatchMode,
            isTrashed: document.isTrashed,
            onSelect: onSelect,
            onOpen: onOpen
        )
        .onDrag {
            NSItemProvider(object: LibraryDragPayload.encodeDocument(document.id) as NSString)
        }
        .contextMenu {
            LibraryDocumentContextMenu(
                store: store,
                document: document,
                onOpen: onOpen,
                onCreateStudySet: onCreateStudySet,
                onQuickInfo: onQuickInfo,
                onRename: onRename,
                onEditTags: onEditTags,
                onDirectDelete: onDirectDelete
            )
        }
    }

    private static func formatLocalizedByteSize(_ bytes: Int64) -> String {
        let clamped = max(0, bytes)
        if clamped < 1_000 {
            return "\(clamped) B"
        }
        let kb = Double(clamped) / 1_000.0
        if kb < 1_000.0 {
            return String(format: kb < 10 ? "%.1f KB" : "%.0f KB", kb)
        }
        let mb = kb / 1_000.0
        if mb < 1_000.0 {
            return String(format: mb < 10 ? "%.1f MB" : "%.0f MB", mb)
        }
        let gb = mb / 1_000.0
        return String(format: "%.2f GB", gb)
    }
}

struct LibraryStudySetListRow: View {
    @ObservedObject var store: AexusWorkspaceStore
    let studySet: StudySet
    let linkedDocs: [AexusDocument]
    let stats: LibraryStudySetStats
    var coverPaletteIndex: Int? = nil
    let folderName: String?
    let isBatchMode: Bool
    let isSelected: Bool
    var availableWidth: CGFloat = 1040
    var showSelectionSlot: Bool? = nil
    var onSelect: (LibrarySelectionModifier) -> Void
    var onOpen: () -> Void
    var onStartReview: () -> Void
    var onAttachDocuments: () -> Void
    var onQuickInfo: () -> Void = {}
    var onRename: () -> Void
    var onEditTags: () -> Void
    var onDirectDelete: () -> Void = {}

    @State private var isHovered = false
    private var palette: AexusThemePalette { store.palette }
    private var theme: ReaderLibraryTheme { ReaderLibraryTheme(palette: palette) }

    var body: some View {
        let cols = LibraryTableColumnMetrics(availableWidth: availableWidth)
        let totalSize = linkedDocs.reduce(Int64(0)) { $0 + $1.fileSize }
        let hasSelectionSlot = showSelectionSlot ?? (isBatchMode || isSelected)

        HStack(spacing: cols.horizontalSpacing) {
            // 1. 名称 (`32×42pt` mini `notebookcover` + title + subtitle)
            HStack(spacing: AexusTokens.Spacing.sm) {
                if hasSelectionSlot {
                    Button { onSelect(.toggle) } label: {
                        ReaderIcon(isSelected ? .selectionCircleOn : .selectionCircleOff, size: 16)
                            .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                            .frame(width: 16)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSelected ? "取消选择" : "选择")
                }

                LibraryStudySetMosaicCoverView(
                    studySet: studySet,
                    linkedDocuments: linkedDocs,
                    nodeCount: stats.nodeCount,
                    dueCount: stats.dueCount,
                    coverPaletteIndex: coverPaletteIndex,
                    palette: palette,
                    mediaDirectoryURL: store.database.mediaDirectoryURL
                )
                .frame(width: 32, height: 42)
                .readerShadow(AexusTokens.Elevation.card(isDark: palette.isDark))

                if studySet.isPinned {
                    ReaderIcon(.star, size: 12.5)
                        .foregroundStyle(palette.statusWarning.color)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(studySet.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSelected ? theme.activeBlue : theme.primaryText)
                        .lineLimit(1)

                    Text("\(linkedDocs.count) 份文档 · \(max(0, stats.nodeCount)) 张卡片")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(theme.mutedText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 2. 所属文件夹 (`108pt`)
            Text(folderName ?? "根目录")
                .font(AexusTokens.Typography.subbarTitle)
                .foregroundStyle(folderName == nil ? theme.mutedText : theme.secondaryText)
                .lineLimit(1)
                .frame(width: cols.categoryWidth, alignment: .leading)

            // 3. 标签（幂等 `#` 前缀保护，右侧留白避免与节点数列贴边）
            Text(studySet.tags.isEmpty ? "—" : studySet.tags.map { AexusWorkspaceStore.formatHashtag($0) }.joined(separator: " · "))
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
                .lineLimit(1)
                .padding(.trailing, 6)
                .frame(width: cols.tagsWidth, alignment: .leading)

            // 4. 节点数 (`84pt`)
            Text("\(max(0, stats.nodeCount)) 节点")
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(theme.secondaryText)
                .lineLimit(1)
                .frame(width: cols.pagesOrNodesWidth, alignment: .leading)

            // 5. 复习状态 (`100pt`, 暖金 `#C08A2E` 待复习计数)
            Group {
                if stats.dueCount > 0 {
                    Text("\(stats.dueCount) 待复习")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(palette.statusWarning.color)
                } else if stats.flashcardCount > 0 {
                    Text("\(stats.flashcardCount) 卡就绪")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(theme.secondaryText)
                } else {
                    Text("未建卡")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(theme.mutedText)
                }
            }
            .frame(width: cols.progressWidth, alignment: .leading)

            // 6. 大小 (`80pt`)
            Text(totalSize > 0 ? ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file) : "—")
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(theme.mutedText)
                .lineLimit(1)
                .frame(width: cols.sizeWidth, alignment: .leading)

            // 7. 最近打开 (`132pt`)
            Text(ReaderShelfDateFormatter.string(from: studySet.updatedAt, compact: cols.isCompact))
                .font(AexusTokens.Typography.microNumeric)
                .foregroundStyle(theme.mutedText)
                .lineLimit(1)
                .frame(width: cols.recentWidth, alignment: .leading)

            // 8. 操作 `•••` (`36pt`, Hover 激活原生菜单避免静息态幽灵按钮)
            Group {
                if studySet.isTrashed {
                    Button {
                        store.libraryMoveStudySetsToTrash(ids: [studySet.id], isTrashed: false)
                    } label: {
                        ReaderIcon(.refresh, size: 13.5)
                            .foregroundStyle(theme.activeBlue)
                            .frame(width: 28, height: 24)
                            .background(RoundedRectangle(cornerRadius: AexusTokens.Radius.control).fill(theme.selectedSidebarPill))
                    }
                    .buttonStyle(.plain)
                    .help("从回收站恢复")
                } else {
                    ReaderCustomPopoverButton(
                        palette: palette,
                        arrowEdge: .bottom,
                        minWidth: 204,
                        maxWidth: 268,
                        controlID: "reader.library.studySet.more.\(studySet.id)",
                        controlLabel: "学习集更多操作",
                        sections: {
                            LibraryPopoverMenuSections.studySetSections(
                                store: store,
                                studySet: studySet,
                                onOpen: onOpen,
                                onStartReview: onStartReview,
                                onAttachDocuments: onAttachDocuments,
                                onQuickInfo: onQuickInfo,
                                onRename: onRename,
                                onEditTags: onEditTags,
                                onDirectDelete: onDirectDelete
                            )
                        }
                    ) {
                        ReaderIcon(.ellipsis, size: 14)
                            .foregroundStyle(isHovered ? theme.primaryText : theme.mutedText.opacity(0.65))
                            .frame(width: 28, height: 24)
                    }
                    .accessibilityLabel("更多操作")
                    .accessibilityIdentifier("reader.library.studySet.more.\(studySet.id)")
                }
            }
            .frame(width: cols.actionWidth, alignment: .center)
        }
        .padding(.horizontal, cols.rowHorizontalPadding)
        .frame(height: 54)
        .background(
            isSelected
                ? theme.selectedSidebarPill
                : (isHovered ? palette.hoverFill.color : theme.paperSurface)
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.stageHairline).frame(height: AexusTokens.Stroke.hairline)
        }
        .contentShape(Rectangle())
        .marginPointingHand()
        .onHover { isHovered = $0 }
        .libraryPrimaryAction(
            isBatchMode: isBatchMode,
            isTrashed: studySet.isTrashed,
            onSelect: onSelect,
            onOpen: onOpen
        )
        .onDrag {
            NSItemProvider(object: LibraryDragPayload.encodeStudySet(studySet.id) as NSString)
        }
        .contextMenu {
            LibraryStudySetContextMenu(
                store: store,
                studySet: studySet,
                onOpen: onOpen,
                onStartReview: onStartReview,
                onAttachDocuments: onAttachDocuments,
                onQuickInfo: onQuickInfo,
                onRename: onRename,
                onEditTags: onEditTags,
                onDirectDelete: onDirectDelete
            )
        }
    }
}

// MARK: - 5. Aexus Reader Context Menus (Localized Terminology & Headless-Safe Finder Action)

/// A true submenu inside AppKit's secondary-click menu. The shelf overflow
/// popovers use the same commands and their own anchored presentation.
struct LibraryNativeExportMenu: View {
    let title: String
    let items: [ReaderPopoverMenuItem]

    var body: some View {
        Menu {
            ForEach(items, id: \.id) { item in
                Button(item.title) { item.action?() }
                    .disabled(item.isDisabled)
                    .accessibilityIdentifier(item.id)
            }
        } label: {
            Label { Text(title) } icon: { ReaderIcon(.exportShare) }
        }
    }
}

struct LibraryDocumentContextMenu: View {
    @ObservedObject var store: AexusWorkspaceStore
    let document: AexusDocument
    var onOpen: () -> Void
    var onCreateStudySet: () -> Void
    var onQuickInfo: () -> Void = {}
    var onRename: () -> Void
    var onEditTags: () -> Void
    var onDirectDelete: () -> Void = {}

    var body: some View {
        if document.isTrashed {
            Button {
                store.libraryMoveDocumentsToTrash(ids: [document.id], isTrashed: false)
            } label: {
                Label { Text("从回收站恢复") } icon: { ReaderIcon(.refresh) }
            }
            Divider()
            Button(role: .destructive) {
                store.libraryDeleteDocumentsPermanently(ids: [document.id])
            } label: {
                Label { Text("永久删除") } icon: { ReaderIcon(.libraryTrash) }
            }
        } else {
            Button {
                onOpen()
            } label: {
                Label { Text("在学习集中打开") } icon: { ReaderIcon(.libraryDocuments) }
            }

            Button {
                onCreateStudySet()
            } label: {
                Label { Text("在新学习集中打开…") } icon: { ReaderIcon(.libraryStudySets) }
            }

            let activeSets = store.studySets.filter { !$0.isTrashed }
            if !activeSets.isEmpty {
                ReaderCustomPopoverButton(
                    palette: store.palette,
                    arrowEdge: .trailing,
                    minWidth: 196,
                    items: {
                        activeSets.map { ss in
                            ReaderPopoverMenuItem(
                                id: "attach.\(ss.id)",
                                title: ss.title,
                                isSelected: ss.documentIDs.contains(document.id)
                            ) {
                                store.attachDocument(document.id, toStudySetID: ss.id)
                                store.showToast("已添加到学习集：\(ss.title)")
                            }
                        }
                    }
                ) {
                    Label { Text("关联到已有学习集") } icon: { ReaderIcon(.importDocument) }
                }
            }

            Divider()

            Button {
                store.libraryTogglePinDocument(id: document.id)
            } label: {
                Label { Text(document.isPinned ? "取消收藏" : "添加到收藏") } icon: { ReaderIcon(.star) }
            }

            Button {
                onRename()
            } label: {
                Label { Text("重命名…") } icon: { ReaderIcon(.renamePencil) }
            }

            ReaderCustomPopoverButton(
                palette: store.palette,
                arrowEdge: .trailing,
                minWidth: 184,
                sections: {
                    var sections = [ReaderPopoverMenuSection(id: "root", items: [
                        ReaderPopoverMenuItem(id: "doc.move.root", title: "根目录", iconKind: .libraryFolder) {
                            store.libraryMoveDocuments(ids: [document.id], toFolderID: nil)
                        }
                    ])]
                    if !store.folders.isEmpty {
                        sections.append(ReaderPopoverMenuSection(id: "folders", items: store.folders.map { folder in
                            ReaderPopoverMenuItem(id: "doc.move.\(folder.id)", title: folder.name, iconKind: .libraryFolder) {
                                store.libraryMoveDocuments(ids: [document.id], toFolderID: folder.id)
                            }
                        }))
                    }
                    return sections
                }
            ) {
                Label { Text("移动到文件夹") } icon: { ReaderIcon(.libraryFolder) }
            }

            Button {
                onEditTags()
            } label: {
                Label { Text("设置标签…") } icon: { ReaderIcon(.libraryTag) }
            }

            ReaderCustomPopoverButton(
                palette: store.palette,
                arrowEdge: .trailing,
                minWidth: 184,
                items: {
                    [
                        ReaderPopoverMenuItem(id: "doc.prog.done", title: "标记为已读完 (100%)", iconKind: .checkmark) {
                            store.libraryMarkDocumentCompleted(ids: [document.id])
                        },
                        ReaderPopoverMenuItem(id: "doc.prog.reset", title: "重置阅读进度", iconKind: .refresh) {
                            store.libraryResetDocumentProgress(ids: [document.id])
                        }
                    ]
                }
            ) {
                Label { Text("阅读进度管理") } icon: { ReaderIcon(.listView) }
            }

            Button {
                onQuickInfo()
            } label: {
                Label { Text("文档信息 (Space)") } icon: { ReaderIcon(.infoCircle) }
            }

            Button {
                LibraryImportExportCoordinator.revealInFinderSafely(URL(fileURLWithPath: document.filePath))
            } label: {
                Label { Text("在 Finder 中显示") } icon: { ReaderIcon(.libraryFolder) }
            }

            LibraryNativeExportMenu(title: "导出文档备份…", items: LibraryPopoverMenuSections.documentExportItems(document, store: store))

            Divider()

            Button(role: .destructive) {
                store.libraryMoveDocumentsToTrash(ids: [document.id], isTrashed: true)
            } label: {
                Label { Text("移入回收站") } icon: { ReaderIcon(.libraryTrash) }
            }

            Button(role: .destructive) {
                onDirectDelete()
            } label: {
                Label { Text("直接删除…") } icon: { Image(systemName: "trash.slash") }
            }
            .accessibilityIdentifier("reader.library.doc.directDelete")
        }
    }
}

struct LibraryStudySetContextMenu: View {
    @ObservedObject var store: AexusWorkspaceStore
    let studySet: StudySet
    var onOpen: () -> Void
    var onStartReview: () -> Void
    var onAttachDocuments: () -> Void
    var onQuickInfo: () -> Void = {}
    var onRename: () -> Void
    var onEditTags: () -> Void
    var onDirectDelete: () -> Void = {}

    private var mergeCandidateIDs: Set<String> {
        let liveIDs = Set(store.studySets.filter { !$0.isTrashed }.map(\.id))
        let selected = store.selectedStudySetIDs.intersection(liveIDs)
        return selected.contains(studySet.id) && selected.count >= 2 ? selected : []
    }

    var body: some View {
        if studySet.isTrashed {
            Button {
                store.libraryMoveStudySetsToTrash(ids: [studySet.id], isTrashed: false)
            } label: {
                Label { Text("从回收站恢复") } icon: { ReaderIcon(.refresh) }
            }
            Divider()
            Button(role: .destructive) {
                store.libraryDeleteStudySetsPermanently(ids: [studySet.id])
            } label: {
                Label { Text("永久删除") } icon: { ReaderIcon(.libraryTrash) }
            }
        } else {
            Button {
                onOpen()
            } label: {
                Label { Text("打开学习集") } icon: { ReaderIcon(.libraryStudySets) }
            }

            Button {
                onStartReview()
            } label: {
                Label { Text("开始复习") } icon: { ReaderIcon(.libraryReview) }
            }

            Button {
                onAttachDocuments()
            } label: {
                Label { Text("管理学习集文档…") } icon: { ReaderIcon(.importDocument) }
            }

            Divider()

            Button {
                store.libraryTogglePinStudySet(id: studySet.id)
            } label: {
                Label { Text(studySet.isPinned ? "取消收藏" : "添加到收藏") } icon: { ReaderIcon(.star) }
            }

            Button {
                onRename()
            } label: {
                Label { Text("重命名…") } icon: { ReaderIcon(.renamePencil) }
            }

            Button {
                _ = store.libraryDuplicateStudySet(id: studySet.id)
            } label: {
                Label { Text("克隆学习集") } icon: { ReaderIcon(.copyClip) }
            }

            if mergeCandidateIDs.count >= 2 {
                Button {
                    _ = store.libraryMergeStudySets(ids: mergeCandidateIDs)
                } label: {
                    Label { Text("将所选 \(mergeCandidateIDs.count) 个合并为新学习集") } icon: { ReaderIcon(.libraryStudySets) }
                }
                .accessibilityIdentifier("library.studySets.mergeSelection")
            }

            ReaderCustomPopoverButton(
                palette: store.palette,
                arrowEdge: .trailing,
                minWidth: 184,
                sections: {
                    var sections = [ReaderPopoverMenuSection(id: "root", items: [
                        ReaderPopoverMenuItem(id: "ss.move.root", title: "根目录", iconKind: .libraryFolder) {
                            store.libraryMoveStudySets(ids: [studySet.id], toFolderID: nil)
                        }
                    ])]
                    if !store.folders.isEmpty {
                        sections.append(ReaderPopoverMenuSection(id: "folders", items: store.folders.map { folder in
                            ReaderPopoverMenuItem(id: "ss.move.\(folder.id)", title: folder.name, iconKind: .libraryFolder) {
                                store.libraryMoveStudySets(ids: [studySet.id], toFolderID: folder.id)
                            }
                        }))
                    }
                    return sections
                }
            ) {
                Label { Text("移动到文件夹") } icon: { ReaderIcon(.libraryFolder) }
            }

            Button {
                onEditTags()
            } label: {
                Label { Text("设置标签…") } icon: { ReaderIcon(.libraryTag) }
            }

            Button {
                onQuickInfo()
            } label: {
                Label { Text("学习集信息 (Space)") } icon: { ReaderIcon(.infoCircle) }
            }

            LibraryNativeExportMenu(title: "导出学习集备份…", items: LibraryPopoverMenuSections.studyExportItems(studySet, store: store))

            Divider()

            Button(role: .destructive) {
                store.libraryMoveStudySetsToTrash(ids: [studySet.id], isTrashed: true)
            } label: {
                Label { Text("移入回收站") } icon: { ReaderIcon(.libraryTrash) }
            }

            Button(role: .destructive) {
                onDirectDelete()
            } label: {
                Label { Text("直接删除…") } icon: { Image(systemName: "trash.slash") }
            }
            .accessibilityIdentifier("reader.library.studySet.directDelete")
        }
    }
}
