import Foundation
import SwiftUI
import CoreGraphics
import MarginCore

public enum LibraryBlankNotebookPaper: String, CaseIterable, Codable, Hashable, Sendable {
    case blank
    case dotted
    case grid
    case ruled

    public var displayName: String {
        switch self {
        case .blank: return "空白"
        case .dotted: return "点阵"
        case .grid: return "方格"
        case .ruled: return "横线"
        }
    }
}

public struct LibraryBlankNotebookCreationResult: Codable, Sendable {
    public let document: MarginDocument
    public let warnings: [String]

    public init(document: MarginDocument, warnings: [String] = []) {
        self.document = document
        self.warnings = warnings
    }
}

private enum LibraryBlankNotebookError: LocalizedError {
    case emptyTitle
    case invalidPageCount
    case missingFolder
    case pdfCreationFailed
    case importFailed
    case notebookUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyTitle: return "请输入笔记本名称。"
        case .invalidPageCount: return "页数须为 \(LibraryBlankNotebookCreator.pageCountRange.lowerBound)–\(LibraryBlankNotebookCreator.pageCountRange.upperBound) 的整数。"
        case .missingFolder: return "目标文件夹已不存在，请重新选择位置。"
        case .pdfCreationFailed: return "无法创建笔记本文档，请重试。"
        case .importFailed: return "笔记本文档未能加入文档库，请重试。"
        case .notebookUnavailable: return "笔记本文档已不存在或已移入回收站。"
        }
    }
}

/// Shared by library UI and CLI. Creation never opens a window or changes navigation.
/// Storage uses vector PDF pages with the requested background/count. Subsequent
/// virtual page insertion and live paper restyling remain reader responsibilities.
@MainActor
public enum LibraryBlankNotebookCreator {
    nonisolated public static var pageCountRange: ClosedRange<Int> { 1...500 }

    public static func create(
        title: String,
        store: MarginWorkspaceStore,
        folderID: String? = nil,
        tags: [String] = [],
        paper: LibraryBlankNotebookPaper = .blank,
        pageCount: Int = 1
    ) async throws -> LibraryBlankNotebookCreationResult {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw LibraryBlankNotebookError.emptyTitle }
        guard pageCountRange.contains(pageCount) else { throw LibraryBlankNotebookError.invalidPageCount }
        let database = store.database
        if let folderID, database.getFolder(id: folderID) == nil {
            throw LibraryBlankNotebookError.missingFolder
        }
        let categories = MarginWorkspaceStore.normalizeTagList(tags)
        let directory = database.mediaDirectoryURL
            .appendingPathComponent("Notebooks", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = directory.appendingPathComponent("Notebook.pdf")
        let worker = Task.detached(priority: .userInitiated) {
            try writePages(to: fileURL, title: name, paperStyle: paper, pageCount: pageCount)
        }
        do {
            try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            try Task.checkCancellation()
            if let folderID, database.getFolder(id: folderID) == nil {
                throw LibraryBlankNotebookError.missingFolder
            }
        } catch {
            // This UUID directory is owned by this creation and has not been imported.
            try? FileManager.default.removeItem(at: directory)
            throw error
        }

        let imported = await store.importDocumentsInBackground(urls: [fileURL], intoFolderID: folderID)
        if imported.isEmpty { store.reloadAll() }
        // An import may finish committing just as cancellation is requested.
        // Retain any registered document instead of deleting its source PDF.
        guard let document = imported.first
            ?? store.documents.first(where: { $0.filePath == fileURL.path }) else {
            try? FileManager.default.removeItem(at: directory)
            if Task.isCancelled { throw CancellationError() }
            throw LibraryBlankNotebookError.importFailed
        }

        var warnings: [String] = []
        do {
            let movedToRoot = try database.inTransaction { () throws -> Bool in
                guard var current = database.getDocument(id: document.id), !current.isTrashed else {
                    throw LibraryBlankNotebookError.notebookUnavailable
                }
                current.title = name
                current.tags = MarginWorkspaceStore.normalizeTagList(current.tags + categories)
                let missingFolder = folderID.map { database.getFolder(id: $0) == nil } ?? false
                if missingFolder { current.folderID = nil }
                try database.upsertDocument(current)
                return missingFolder
            }
            if movedToRoot {
                warnings.append("原文件夹已不存在，笔记本已保存到根目录。")
            }
        } catch {
            warnings.append("笔记本已创建，名称或分类设置未完成：\(error.localizedDescription)")
        }
        store.reloadAll()
        guard let current = database.getDocument(id: document.id), !current.isTrashed else {
            throw LibraryBlankNotebookError.notebookUnavailable
        }
        return LibraryBlankNotebookCreationResult(document: current, warnings: warnings)
    }

    public static func createAttached(source: MarginDocument, studySetID: String,
                                      store: MarginWorkspaceStore) async throws -> AttachedPDFNotebook {
        guard source.format == .pdf, !source.isTrashed, source.pageCount > 0 else {
            throw AttachedNotebookError.unavailable
        }
        let database = store.database
        let id = UUID().uuidString
        let title = "\(source.title) · 笔记本"
        let directory = database.managedDocumentsDirectory.appendingPathComponent(id, isDirectory: true)
        let fileURL = directory.appendingPathComponent("Notebook.pdf")
        let worker = Task.detached(priority: .userInitiated) {
            try writePages(to: fileURL, title: title, paperStyle: .ruled, pageCount: source.pageCount)
        }
        let pair = AttachedPDFNotebook(sourceDocumentID: source.id, notebookDocumentID: id)
        do {
            try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            try Task.checkCancellation()
            let liveFolderID = source.folderID.flatMap { database.getFolder(id: $0)?.id }
            let fileSize = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let notebook = MarginDocument(id: id, title: title, filePath: fileURL.path,
                                          pageCount: source.pageCount, fileSize: Int64(fileSize), folderID: liveFolderID)
            try database.bindAttachedNotebook(pair, studySetID: studySetID, newNotebook: notebook,
                                              expectedSourcePath: source.filePath)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        store.reloadAll()
        return pair
    }

    nonisolated private static func writePages(
        to url: URL,
        title: String,
        paperStyle: LibraryBlankNotebookPaper,
        pageCount: Int
    ) throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A4 is a storage default, not a claimed native creation-dialog setting.
        var paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let metadata = [kCGPDFContextTitle as String: title] as CFDictionary
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &paper, metadata) else {
            throw LibraryBlankNotebookError.pdfCreationFailed
        }
        defer { context.closePDF() }

        // Reuse one vector path for every page instead of rebuilding its geometry.
        let pattern = paperPattern(for: paperStyle, bounds: paper)
        for _ in 0..<pageCount {
            try Task.checkCancellation()
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(paper)
            if paperStyle == .dotted {
                context.setFillColor(CGColor(gray: 0.72, alpha: 1))
                context.addPath(pattern)
                context.fillPath()
            } else if paperStyle != .blank {
                context.setStrokeColor(CGColor(gray: 0.82, alpha: 1))
                context.setLineWidth(0.5)
                context.addPath(pattern)
                context.strokePath()
            }
            context.endPDFPage()
        }
        try Task.checkCancellation()
    }

    nonisolated private static func paperPattern(
        for paper: LibraryBlankNotebookPaper,
        bounds: CGRect
    ) -> CGPath {
        let path = CGMutablePath()
        guard paper != .blank else { return path }
        let content = bounds.insetBy(dx: 32, dy: 32)
        let spacing: CGFloat = 20

        if paper == .dotted {
            var y = content.minY
            while y <= content.maxY {
                var x = content.minX
                while x <= content.maxX {
                    path.addEllipse(in: CGRect(x: x - 0.7, y: y - 0.7, width: 1.4, height: 1.4))
                    x += spacing
                }
                y += spacing
            }
        } else {
            var y = content.minY
            while y <= content.maxY {
                path.move(to: CGPoint(x: content.minX, y: y))
                path.addLine(to: CGPoint(x: content.maxX, y: y))
                y += spacing
            }
            if paper == .grid {
                var x = content.minX
                while x <= content.maxX {
                    path.move(to: CGPoint(x: x, y: content.minY))
                    path.addLine(to: CGPoint(x: x, y: content.maxY))
                    x += spacing
                }
            }
        }
        return path
    }

}

@MainActor
struct LibraryBlankNotebookSheet: View {
    @ObservedObject var store: MarginWorkspaceStore
    let folderID: String?
    var categoryTags: [String] = []
    var onCreated: (MarginDocument) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = "未命名笔记本"
    @State private var paper: LibraryBlankNotebookPaper = .blank
    @State private var pageCountText = "1"
    @State private var isCreating = false
    @State private var creationError: String?
    @State private var creationTask: Task<Void, Never>?
    @FocusState private var isNameFocused: Bool
    @FocusState private var isPageCountFocused: Bool

    private var palette: MarginThemePalette { store.palette }
    private var pageCount: Int? { Int(pageCountText.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var isPageCountValid: Bool {
        guard let pageCount else { return false }
        return LibraryBlankNotebookCreator.pageCountRange.contains(pageCount)
    }
    private var pageCountBinding: Binding<Int> {
        Binding(
            get: {
                let limits = LibraryBlankNotebookCreator.pageCountRange
                return min(max(pageCount ?? limits.lowerBound, limits.lowerBound), limits.upperBound)
            },
            set: { pageCountText = String($0) }
        )
    }
    private var canCreate: Bool {
        !isCreating && isPageCountValid && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let theme = MN4LibraryTheme(palette: palette)
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.libraryDocuments, size: 18)
                    .foregroundStyle(palette.secondaryText.color)
                Text("新建笔记本")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
            }

            TextField("输入文档名", text: $name)
                .textFieldStyle(.plain)
                .focused($isNameFocused)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .mn4DialogFieldSurface(palette: palette, isFocused: isNameFocused)
                .disabled(isCreating)
                .onSubmit { createNotebook() }
                .accessibilityIdentifier("library.blankNotebook.name")

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                Text("纸张")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.secondaryText.color)
                HStack(spacing: 4) {
                    ForEach(LibraryBlankNotebookPaper.allCases, id: \.self) { option in
                        let isSelected = paper == option
                        Button {
                            paper = option
                        } label: {
                            Text(option.displayName)
                                .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                                .foregroundStyle(isSelected ? palette.accent.color : palette.primaryText.color)
                                .frame(maxWidth: .infinity, minHeight: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                        .fill(isSelected ? palette.segmentedActiveThumb.color : Color.clear)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .marginPointingHand()
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                        .fill(palette.segmentedTrack.color)
                )
                .labelsHidden()
                .disabled(isCreating)
                .accessibilityIdentifier("library.blankNotebook.paper")
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                Text("页数")
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 0)
                TextField("页数", text: $pageCountText)
                    .textFieldStyle(.plain)
                    .focused($isPageCountFocused)
                    .multilineTextAlignment(.trailing)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .frame(width: 50)
                    .mn4DialogFieldSurface(palette: palette, isFocused: isPageCountFocused)
                    .disabled(isCreating)
                    .onSubmit { createNotebook() }
                    .accessibilityIdentifier("library.blankNotebook.pageCount")
                Stepper("", value: pageCountBinding, in: LibraryBlankNotebookCreator.pageCountRange)
                    .labelsHidden()
                    .disabled(isCreating)
                    .accessibilityLabel("调整页数")
            }
            if !isPageCountValid {
                Text("页数须为 \(LibraryBlankNotebookCreator.pageCountRange.lowerBound)–\(LibraryBlankNotebookCreator.pageCountRange.upperBound) 的整数。")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.statusDanger.color)
            }

            if isCreating {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("正在创建…")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                }
            }
            if let creationError {
                Text(creationError)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.statusDanger.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            MN4DialogActionButtons(
                confirmTitle: "创建",
                theme: theme,
                isConfirmEnabled: canCreate,
                usesDefaultActionShortcut: !isNameFocused && !isPageCountFocused,
                onCancel: {
                    creationTask?.cancel()
                    dismiss()
                },
                onConfirm: createNotebook
            )
        }
        .mn4ModalSheetSurface(palette: palette, width: 348)
        .interactiveDismissDisabled(isCreating)
        .onAppear { isNameFocused = true }
        .onChange(of: name) { _, _ in creationError = nil }
        .onChange(of: paper) { _, _ in creationError = nil }
        .onChange(of: pageCountText) { _, _ in creationError = nil }
        .onDisappear {
            creationTask?.cancel()
            creationTask = nil
        }
        .accessibilityIdentifier("library.blankNotebook")
    }

    private func createNotebook() {
        guard canCreate, let requestedPages = pageCount else { return }
        isCreating = true
        creationError = nil
        let title = name
        let destination = folderID
        let tags = categoryTags
        let selectedPaper = paper
        creationTask = Task { @MainActor in
            defer {
                isCreating = false
                creationTask = nil
            }
            do {
                let result = try await LibraryBlankNotebookCreator.create(
                    title: title, store: store, folderID: destination, tags: tags,
                    paper: selectedPaper, pageCount: requestedPages
                )
                guard !Task.isCancelled else { return }
                dismiss()
                onCreated(result.document)
                if !result.warnings.isEmpty {
                    store.showToast(result.warnings.joined(separator: "；"))
                }
            } catch is CancellationError {
                // Cancellation keeps the current navigation and any completed import.
            } catch {
                guard !Task.isCancelled else { return }
                creationError = error.localizedDescription
                isNameFocused = true
            }
        }
    }
}
