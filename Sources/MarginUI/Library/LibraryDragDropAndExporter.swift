import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MarginCore
import ReaderEngine
import ReviewEngine

// MARK: - Drag Payload Prefix Constants (Internal to Library)

enum LibraryDragPayload {
    enum DecodedItem: Equatable, Sendable {
        case document(String)
        case studySet(String)
        case folder(String)
    }

    static let docPrefix = "margin-doc:"
    static let studySetPrefix = "margin-studyset:"
    static let folderPrefix = "margin-folder:"

    static func encodeDocument(_ id: String) -> String { docPrefix + id }
    static func encodeStudySet(_ id: String) -> String { studySetPrefix + id }
    static func encodeFolder(_ id: String) -> String { folderPrefix + id }

    static func decode(_ raw: String) -> DecodedItem? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(docPrefix) {
            let id = String(trimmed.dropFirst(docPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : .document(id)
        }
        if trimmed.hasPrefix(studySetPrefix) {
            let id = String(trimmed.dropFirst(studySetPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : .studySet(id)
        }
        if trimmed.hasPrefix(folderPrefix) {
            let id = String(trimmed.dropFirst(folderPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : .folder(id)
        }
        return nil
    }
}

/// Enumeration crosses the actor boundary as values; no store, view or database escapes.
private struct LibraryImportPlan: Sendable {
    struct Directory: Sendable {
        let name: String
        let parentIndex: Int?
    }

    struct Entry: Sendable {
        let url: URL
        let directoryIndex: Int?
    }

    var directories: [Directory] = []
    var documents: [Entry] = []
    var packages: [Entry] = []
    var readFailures: [String] = []
}

private enum LibraryImportPlanner {
    nonisolated static func makePlan(
        urls: [URL],
        documentExtensions: Set<String>,
        packageExtensions: Set<String>
    ) throws -> LibraryImportPlan {
        try Task.checkCancellation()
        let fileManager = FileManager()
        var plan = LibraryImportPlan()
        var pending = urls.reversed().map { LibraryImportPlan.Entry(url: $0, directoryIndex: nil) }
        var visitedDirectories: Set<String> = []

        while let entry = pending.popLast() {
            try Task.checkCancellation()
            let url = entry.url
            guard url.isFileURL else {
                plan.readFailures.append("\(url.lastPathComponent)：仅支持本地文件")
                continue
            }
            let fileExtension = url.pathExtension.lowercased()
            // A study-set bundle is imported as one package, never as a folder tree.
            if fileExtension == "marginpkg" || fileExtension == "marginnotes" || fileExtension == "mn4" {
                plan.packages.append(entry)
                continue
            }

            do {
                var resource = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if resource.isSymbolicLink == true {
                    resource = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey])
                }
                // RTFD and iWork bundles remain individual documents.
                if documentExtensions.contains(fileExtension) {
                    plan.documents.append(entry)
                } else if resource.isDirectory == true {
                    let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
                    guard visitedDirectories.insert(resolvedPath).inserted else { continue }
                    let children = try fileManager.contentsOfDirectory(
                        at: url,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                        options: [.skipsHiddenFiles]
                    )
                    try Task.checkCancellation()
                    // Only a successful enumeration is allowed to create a library folder.
                    let index = plan.directories.count
                    plan.directories.append(.init(name: url.lastPathComponent, parentIndex: entry.directoryIndex))
                    for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).reversed() {
                        pending.append(.init(url: child, directoryIndex: index))
                    }
                } else if packageExtensions.contains(fileExtension) {
                    plan.packages.append(entry)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                plan.readFailures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        return plan
    }
}

private enum LibraryImportFolderError: LocalizedError {
    case destinationMissing
    case invalidParent

    var errorDescription: String? {
        switch self {
        case .destinationMissing: return "导入目标文件夹已不存在"
        case .invalidParent: return "无法还原导入文件夹的层级"
        }
    }
}

// MARK: - Multi-Format Batch Import & Open-Format Export Coordinator

@MainActor
public enum LibraryImportExportCoordinator {

    public static var isHeadlessEnvironment: Bool {
        if ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] == "1" {
            return true
        }
        return NSApp?.activationPolicy() == .prohibited
    }

    public static func revealInFinderSafely(_ url: URL) {
        guard !isHeadlessEnvironment, FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public static func revealInFinderSafely(url: URL) {
        revealInFinderSafely(url)
    }

    public static let supportedDocExtensions = DocumentFormat.supportedFileExtensions

    public static let supportedPackageExtensions: Set<String> = [
        "marginpkg", "marginnotes", "mn4", "opml", "xml", "json"
    ]

    public static var allowedImportContentTypes: [UTType] {
        var types: [UTType] = [.pdf, .epub, .plainText, .png, .jpeg, .tiff, .gif, .heic, .folder, .package, .xml, .json]
        for ext in DocumentFormat.supportedFileExtensions.union(supportedPackageExtensions).sorted() {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }

    public static var allowedPackageContentTypes: [UTType] {
        var types: [UTType] = [.xml, .json, .package, .folder]
        for ext in ["marginpkg", "marginnotes", "mn4", "opml"] {
            if let ut = UTType(filenameExtension: ext) {
                types.insert(ut, at: 0)
            }
        }
        return types
    }

    public static let revealImportedDocumentsNotification = Notification.Name("MarginLibraryRevealImportedDocuments")

    /// Opens native macOS NSOpenPanel supporting files and folders (strictly no-op in headless mode)
    public static func presentImportPanel(
        store: MarginWorkspaceStore,
        intoFolderID folderID: String? = nil,
        attachToStudySetID: String? = nil,
        revealInLibrary: Bool = true,
        onImported: (@MainActor ([MarginDocument]) -> Void)? = nil
    ) {
        guard !isHeadlessEnvironment else { return }
        let panel = NSOpenPanel()
        panel.title = "导入文档、电子书或学习集项目包"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.resolvesAliases = true
        panel.allowedContentTypes = allowedImportContentTypes

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        handleIncomingURLs(
            panel.urls,
            store: store,
            targetFolderID: folderID ?? store.selectedFolderID,
            attachToStudySetID: attachToStudySetID,
            revealInLibrary: revealInLibrary,
            onImported: onImported
        )
    }

    /// Opens native NSOpenPanel specifically for .marginpkg / .marginnotes / .opml packages
    public static func presentImportPackagePanel(store: MarginWorkspaceStore) {
        guard !isHeadlessEnvironment else { return }
        let panel = NSOpenPanel()
        panel.title = "导入学习集备份包 (.marginpkg / .marginnotes / .opml)"
        panel.prompt = "导入学习集"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = allowedPackageContentTypes

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        handleIncomingURLs(panel.urls, store: store, targetFolderID: store.selectedFolderID, attachToStudySetID: nil)
    }

    private static func importCategoryTags(in store: MarginWorkspaceStore) -> [String] {
        guard store.isLibraryVisible, !store.showingTrash, let category = store.selectedTag else { return [] }
        return MarginWorkspaceStore.normalizeTagList([category])
    }

    private static func createPlannedFolders(
        _ plan: LibraryImportPlan,
        targetFolderID: String?,
        store: MarginWorkspaceStore
    ) throws -> [Int: String] {
        let folderIDs = try store.database.inTransaction { () -> [Int: String] in
            try Task.checkCancellation()
            let existingFolders = store.database.listFolders()
            if let targetFolderID, !existingFolders.contains(where: { $0.id == targetFolderID }) {
                throw LibraryImportFolderError.destinationMissing
            }
            var createdIDs: [Int: String] = [:]
            for (index, directory) in plan.directories.enumerated() {
                try Task.checkCancellation()
                let parentID: String?
                if let parentIndex = directory.parentIndex {
                    guard let createdParentID = createdIDs[parentIndex] else {
                        throw LibraryImportFolderError.invalidParent
                    }
                    parentID = createdParentID
                } else {
                    parentID = targetFolderID
                }
                let folder = CategoryFolder(
                    name: directory.name,
                    parentID: parentID,
                    sortOrder: existingFolders.count + index
                )
                try store.database.upsertFolder(folder)
                createdIDs[index] = folder.id
            }
            try Task.checkCancellation()
            return createdIDs
        }
        if !folderIDs.isEmpty { store.folders = store.database.listFolders() }
        return folderIDs
    }

    /// Starts an interactive import without blocking reader gestures.
    public static func handleIncomingURLs(
        _ urls: [URL],
        store: MarginWorkspaceStore,
        targetFolderID: String?,
        attachToStudySetID: String? = nil,
        revealInLibrary: Bool = true,
        onImported: (@MainActor ([MarginDocument]) -> Void)? = nil
    ) {
        let categoryTags = importCategoryTags(in: store)
        Task { @MainActor in
            await handleIncomingURLsInBackground(
                urls, store: store, targetFolderID: targetFolderID,
                attachToStudySetID: attachToStudySetID,
                targetCategoryTags: categoryTags,
                revealInLibrary: revealInLibrary,
                onImported: onImported)
        }
    }

    /// Awaitable variant for callers that need the import to finish before their
    /// own work. Folder/study/category destinations are captured before conversion starts.
    /// A supplied empty category list deliberately preserves an unfiltered drop context.
    public static func handleIncomingURLsInBackground(
        _ urls: [URL],
        store: MarginWorkspaceStore,
        targetFolderID: String?,
        attachToStudySetID: String? = nil,
        targetCategoryTags: [String]? = nil,
        revealInLibrary: Bool = true,
        onImported: (@MainActor ([MarginDocument]) -> Void)? = nil
    ) async {
        let initialRoute = store.activeRoute
        let initialStudySetID = store.activeStudySet?.id
        let initialDocumentID = store.activeDocument?.id
        let initialFolderID = store.selectedFolderID
        let initialCategory = store.selectedTag
        let initialTrashVisibility = store.showingTrash
        let initialMode = store.workspaceMode
        let categoryTags = targetCategoryTags.map { MarginWorkspaceStore.normalizeTagList($0) }
            ?? importCategoryTags(in: store)
        let initialCategoryScopeMatches = targetCategoryTags == nil || categoryTags == importCategoryTags(in: store)
        func isOriginalNavigationContext() -> Bool {
            initialCategoryScopeMatches && store.activeRoute == initialRoute
                && store.activeStudySet?.id == initialStudySetID
                && store.activeDocument?.id == initialDocumentID
                && store.selectedFolderID == initialFolderID
                && store.selectedTag == initialCategory
                && store.showingTrash == initialTrashVisibility
                && store.workspaceMode == initialMode
        }
        func completeImportedCategories(
            _ importedDocuments: [MarginDocument],
            studySetIDs: Set<String>
        ) throws -> (documents: [MarginDocument], taggedCount: Int) {
            guard !categoryTags.isEmpty, !importedDocuments.isEmpty || !studySetIDs.isEmpty else {
                return (importedDocuments, 0)
            }
            let taggedItemCount = try store.database.inTransaction { () -> Int in
                var count = 0
                for document in importedDocuments {
                    guard var current = store.database.getDocument(id: document.id) else { continue }
                    count += 1
                    let tags = MarginWorkspaceStore.normalizeTagList(current.tags + categoryTags).sorted()
                    if current.tags != tags {
                        current.tags = tags
                        try store.database.upsertDocument(current)
                    }
                }
                for studySetID in studySetIDs {
                    guard var current = store.database.getStudySet(id: studySetID) else { continue }
                    count += 1
                    let tags = MarginWorkspaceStore.normalizeTagList(current.tags + categoryTags).sorted()
                    if current.tags != tags {
                        current.tags = tags
                        try store.database.upsertStudySet(current)
                    }
                }
                return count
            }
            store.reloadAll()
            let currentDocuments = importedDocuments.compactMap { store.database.getDocument(id: $0.id) }
            return (currentDocuments, taggedItemCount)
        }
        func finishCancellation(
            _ importedDocuments: [MarginDocument],
            studySetIDs: Set<String> = []
        ) {
            // Finalize only captured categories for committed records; never start another import.
            var currentDocuments = importedDocuments
            var message = "导入已取消，已完成的项目已保留"
            do {
                let result = try completeImportedCategories(importedDocuments, studySetIDs: studySetIDs)
                currentDocuments = result.documents
            } catch {
                message += "；添加分类失败：\(error.localizedDescription)"
            }
            store.showToast(message)
            onImported?(currentDocuments)
        }

        let documentExtensions = supportedDocExtensions
        let packageExtensions = supportedPackageExtensions
        let plan: LibraryImportPlan
        let createdFolderIDs: [Int: String]
        do {
            try Task.checkCancellation()
            let enumeration = Task.detached(priority: .userInitiated) {
                try LibraryImportPlanner.makePlan(
                    urls: urls,
                    documentExtensions: documentExtensions,
                    packageExtensions: packageExtensions
                )
            }
            plan = try await withTaskCancellationHandler {
                try await enumeration.value
            } onCancel: {
                enumeration.cancel()
            }
            try Task.checkCancellation()
            createdFolderIDs = try createPlannedFolders(plan, targetFolderID: targetFolderID, store: store)
        } catch is CancellationError {
            finishCancellation([])
            return
        } catch {
            store.showToast("导入失败：\(error.localizedDescription)")
            onImported?([])
            return
        }

        var importWarnings = plan.readFailures
        var docURLsByFolder: [String?: [URL]] = [:]
        var documentFolderOrder: [String?] = []
        for entry in plan.documents {
            let parentID = entry.directoryIndex.flatMap { createdFolderIDs[$0] } ?? targetFolderID
            if docURLsByFolder[parentID] == nil { documentFolderOrder.append(parentID) }
            docURLsByFolder[parentID, default: []].append(entry.url)
        }
        let packageURLs = plan.packages.map { entry in
            (url: entry.url, folderID: entry.directoryIndex.flatMap { createdFolderIDs[$0] } ?? targetFolderID)
        }

        var allImportedDocs: [MarginDocument] = []
        for folderKey in documentFolderOrder {
            guard !Task.isCancelled else {
                finishCancellation(allImportedDocs)
                return
            }
            guard let groupURLs = docURLsByFolder[folderKey], !groupURLs.isEmpty else { continue }
            let docs = await store.importDocumentsInBackground(urls: groupURLs, intoFolderID: folderKey)
            allImportedDocs.append(contentsOf: docs)
        }
        guard !Task.isCancelled else {
            finishCancellation(allImportedDocs)
            return
        }
        if !allImportedDocs.isEmpty {
            store.libraryIndexPendingEPUBDocuments(allImportedDocs)
        }

        if let attachID = attachToStudySetID {
            let shouldRevealAttached = initialStudySetID == attachID
                && store.activeStudySet?.id == attachID
                && isOriginalNavigationContext()
            for doc in allImportedDocs {
                guard !Task.isCancelled else {
                    finishCancellation(allImportedDocs)
                    return
                }
                store.attachDocument(doc.id, toStudySetID: attachID)
            }
            if let lastDoc = allImportedDocs.last,
               shouldRevealAttached,
               store.activeStudySet?.id == attachID,
               store.activeRoute == initialRoute {
                store.selectMountedDocument(lastDoc.id)
                switch store.activeStudySet?.viewMode {
                case .mindMapOnly:
                    store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                case .outlineOnly:
                    store.updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
                default:
                    break
                }
            }
            if !allImportedDocs.isEmpty {
                store.showToast("已关联 \(allImportedDocs.count) 份文档到学习集")
            }
        }

        var lastImportedSet: StudySet? = nil
        var importedStudySetIDs: Set<String> = []
        var importedSetCount = 0
        for package in packageURLs {
            guard !Task.isCancelled else {
                finishCancellation(allImportedDocs, studySetIDs: importedStudySetIDs)
                return
            }
            if let imported = importNotebookPackage(from: package.url, intoFolderID: package.folderID, store: store) {
                switch imported {
                case .study(let ss):
                    importedSetCount += 1
                    importedStudySetIDs.insert(ss.id)
                    lastImportedSet = ss
                    if packageURLs.count == 1 && allImportedDocs.isEmpty && isOriginalNavigationContext() {
                        store.workspaceMode = .studySets
                        store.selectedStudySetIDs = [ss.id]
                    }
                case .document(let doc):
                    allImportedDocs.append(doc)
                    if let attachToStudySetID { store.attachDocument(doc.id, toStudySetID: attachToStudySetID) }
                    if packageURLs.count == 1 && isOriginalNavigationContext() && attachToStudySetID == nil {
                        store.workspaceMode = .documents
                        store.selectedDocumentIDs = [doc.id]
                    }
                }
            }
        }

        guard !Task.isCancelled else {
            finishCancellation(allImportedDocs, studySetIDs: importedStudySetIDs)
            return
        }
        if importedSetCount > 0 {
            store.reloadAll()
            if attachToStudySetID != nil, importedSetCount == 1, allImportedDocs.isEmpty,
               isOriginalNavigationContext(), let ss = lastImportedSet {
                store.openStudySet(ss)
                store.showToast("已导入学习集：\(ss.title)")
            } else {
                store.showToast("已导入 \(importedSetCount) 个学习集包")
            }
        } else if !urls.isEmpty && plan.documents.isEmpty && packageURLs.isEmpty {
            if !createdFolderIDs.isEmpty {
                store.showToast("已导入 \(createdFolderIDs.count) 个文件夹，未发现支持的文档")
            } else if importWarnings.isEmpty {
                store.showToast("导入失败：不支持的文件格式（支持 PDF、EPUB、文本、富文本、网页、Office、iWork、图片及学习集包）")
            }
        }
        if !categoryTags.isEmpty && (!allImportedDocs.isEmpty || !importedStudySetIDs.isEmpty) {
            do {
                let result = try completeImportedCategories(allImportedDocs, studySetIDs: importedStudySetIDs)
                allImportedDocs = result.documents
                if result.taggedCount > 0 {
                    store.showToast("已将 \(result.taggedCount) 个导入项目加入分类「\(categoryTags.joined(separator: "、"))」")
                } else {
                    store.showToast("导入项目已不存在，未更新分类")
                }
            } catch {
                importWarnings.append("内容已导入，添加分类失败：\(error.localizedDescription)")
            }
        }
        if !importWarnings.isEmpty {
            let outcome = !allImportedDocs.isEmpty || importedSetCount > 0 || !createdFolderIDs.isEmpty
                ? "部分导入已完成" : "导入失败"
            let detail = importWarnings.prefix(2).joined(separator: "；")
            let remaining = importWarnings.count > 2 ? "；另有 \(importWarnings.count - 2) 个读取或分类问题" : ""
            store.showToast("\(outcome)：\(detail)\(remaining)")
        }
        if !allImportedDocs.isEmpty {
            let startedInLibrary: Bool
            let startedInDocumentReader: Bool
            let startedInReviewDeck: Bool
            switch initialRoute {
            case .library:
                startedInLibrary = true
                startedInDocumentReader = false
                startedInReviewDeck = false
            case .documentReader:
                startedInLibrary = false
                startedInDocumentReader = true
                startedInReviewDeck = false
            case .reviewDeck:
                startedInLibrary = false
                startedInDocumentReader = false
                startedInReviewDeck = true
            case .studySet:
                startedInLibrary = false
                startedInDocumentReader = false
                startedInReviewDeck = false
            }

            if attachToStudySetID == nil && importedSetCount == 0 && revealInLibrary
                && startedInLibrary && store.isLibraryVisible {
                store.openLibrary(section: .documents)
                store.libraryUtilitySection = nil
                store.showingTrash = false
                store.selectedFolderID = targetFolderID
                if let selectedTag = store.selectedTag {
                    let scope = store.libraryCategoryScope(for: selectedTag)
                    let allMatchTag = allImportedDocs.allSatisfy { doc in
                        doc.tags.contains { scope.contains(MarginWorkspaceStore.normalizeSingleTag($0)) }
                    }
                    if !allMatchTag {
                        store.selectedTag = nil
                    }
                }
                let importedIDs = Set(allImportedDocs.map(\.id))
                store.selectedDocumentIDs = importedIDs
                NotificationCenter.default.post(
                    name: revealImportedDocumentsNotification,
                    object: store,
                    userInfo: [
                        "documentIDs": allImportedDocs.map(\.id),
                        "formats": allImportedDocs.map(\.format.rawValue),
                        "titles": allImportedDocs.map(\.title),
                        "filePaths": allImportedDocs.map(\.filePath),
                        "tags": allImportedDocs.map(\.tags)
                    ]
                )
            } else if attachToStudySetID == nil && startedInDocumentReader && store.isDocumentReaderVisible {
                for doc in allImportedDocs {
                    store.openDocument(doc)
                }
            } else if attachToStudySetID == nil && importedSetCount == 0 && revealInLibrary
                && startedInReviewDeck && store.activeRoute == initialRoute {
                for doc in allImportedDocs {
                    store.openDocument(doc)
                }
            }
        }
        onImported?(allImportedDocs)
    }

    /// Extracts file URLs or internal drag tokens from SwiftUI DropInfo / NSItemProvider array
    public static func handleDropProviders(
        _ providers: [NSItemProvider],
        store: MarginWorkspaceStore,
        targetFolderID: String?
    ) -> Bool {
        let selectedDocumentIDsAtDrop = store.selectedDocumentIDs
        let selectedStudySetIDsAtDrop = store.selectedStudySetIDs
        let categoryTagsAtDrop = importCategoryTags(in: store)
        var handled = false

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else if let str = item as? String {
                        resolvedURL = URL(string: str)
                    } else {
                        resolvedURL = nil
                    }
                    guard let url = resolvedURL else { return }
                    Task { @MainActor in
                        await Self.handleIncomingURLsInBackground(
                            [url], store: store, targetFolderID: targetFolderID,
                            targetCategoryTags: categoryTagsAtDrop
                        )
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let token: String?
                    if let string = item as? String {
                        token = string
                    } else if let data = item as? Data {
                        token = String(data: data, encoding: .utf8)
                    } else {
                        token = nil
                    }
                    guard let token else { return }
                    Task { @MainActor in
                        switch LibraryDragPayload.decode(token) {
                        case .document(let id):
                            let ids: Set<String> = selectedDocumentIDsAtDrop.contains(id) ? selectedDocumentIDsAtDrop : [id]
                            store.libraryMoveDocuments(ids: ids, toFolderID: targetFolderID)
                        case .studySet(let id):
                            let ids: Set<String> = selectedStudySetIDsAtDrop.contains(id) ? selectedStudySetIDsAtDrop : [id]
                            store.libraryMoveStudySets(ids: ids, toFolderID: targetFolderID)
                        case .folder(let id):
                            store.libraryMoveFolder(id: id, newParentID: targetFolderID)
                        case .none:
                            break
                        }
                    }
                }
            }
        }
        return handled
    }

    // MARK: - Package Import

    private static func hasPrefixBytes(_ bytes: [UInt8], in fileURL: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue,
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return false
        }
        let header = (try? handle.read(upToCount: bytes.count)) ?? Data()
        try? handle.close()
        return header.starts(with: bytes)
    }

    /// A restored package may replace source bytes while keeping every database
    /// identifier and path unchanged. Invalidate only that package's preview inputs
    /// before publishing the refreshed library snapshot.
    private static func invalidateImportedPreviews(
        for studySet: StudySet,
        store: MarginWorkspaceStore
    ) {
        let documentPaths = studySet.documentIDs.compactMap {
            store.database.getDocument(id: $0)?.filePath
        }
        let excerptPaths = store.database.listExcerpts(studySetID: studySet.id).compactMap(\.imagePath)
        for filePath in Set(documentPaths + excerptPaths) where !filePath.isEmpty {
            ReaderPageThumbnailCache.shared.invalidate(filePath: filePath)
        }
    }

    @discardableResult
    public static func importNotebookPackage(from url: URL, intoFolderID folderID: String?,
                                             store: MarginWorkspaceStore) -> ImportedNotebookPackage? {
        do {
            if try MarginDocumentNotebookArchive.isDocumentPackage(url) {
                let document = try MarginDocumentNotebookArchive.importPackage(from: url, database: store.database, folderID: folderID)
                ReaderPageThumbnailCache.shared.invalidate(filePath: document.filePath)
                store.reloadAll()
                return .document(document)
            }
        } catch {
            store.showToast("导入文档笔记备份失败：\(error.localizedDescription)")
            return nil
        }
        return importStudySetPackage(from: url, intoFolderID: folderID, store: store).map(ImportedNotebookPackage.study)
    }

    public static func importStudySetPackage(
        from url: URL,
        intoFolderID folderID: String?,
        store: MarginWorkspaceStore
    ) -> StudySet? {
        let ext = url.pathExtension.lowercased()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            store.showToast("导入学习集包失败：文件不存在（\(url.lastPathComponent)）")
            return nil
        }

        if isDir.boolValue,
           FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path),
           FileManager.default.fileExists(atPath: url.appendingPathComponent("studyset.json").path) {
            do {
                let study = try MarginPackageArchive.importPackage(from: url, database: store.database, targetFolderID: folderID)
                invalidateImportedPreviews(for: study, store: store)
                store.reloadAll()
                return study
            } catch {
                store.showToast("学习集备份校验或导入失败：\(error.localizedDescription)")
                return nil
            }
        }

        var lastImportError: Error? = nil

        if ext == "marginnotes" {
            do {
                let mnImported = try MarginNote4Importer.importMarginNotesFile(from: url, into: store.database)
                if let folderID {
                    store.libraryMoveStudySets(ids: [mnImported.id], toFolderID: folderID)
                }
                invalidateImportedPreviews(for: mnImported, store: store)
                store.reloadAll()
                return mnImported
            } catch {
                lastImportError = error
            }

            let isZip = Self.hasPrefixBytes([0x50, 0x4B, 0x03, 0x04], in: url)
            let hasBundleJSON = isDir.boolValue && (
                FileManager.default.fileExists(atPath: url.appendingPathComponent("studyset.json").path) ||
                FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path)
            )
            if isZip || hasBundleJSON {
                do {
                    let zippedImported = try ExportCoordinator.importPackage(from: url, database: store.database)
                    if !hasBundleJSON
                        && store.database.listNodes(studySetID: zippedImported.id).isEmpty
                        && zippedImported.documentIDs.isEmpty {
                        try? store.database.deleteStudySetPermanently(id: zippedImported.id)
                        store.reloadAll()
                    } else {
                        if let folderID {
                            store.libraryMoveStudySets(ids: [zippedImported.id], toFolderID: folderID)
                        }
                        invalidateImportedPreviews(for: zippedImported, store: store)
                        store.reloadAll()
                        return zippedImported
                    }
                } catch {
                    lastImportError = error
                }
            }

            let detail = lastImportError?.localizedDescription ?? "无效或已损坏的 .marginnotes 学习集包（\(url.lastPathComponent)）"
            store.showToast("导入学习集包失败：\(detail)")
            return nil
        }

        if ext == "opml" || ext == "xml" {
            guard !isDir.boolValue,
                  let rawData = try? Data(contentsOf: url),
                  let rawXML = String(data: rawData, encoding: .utf8) ?? String(data: rawData, encoding: .utf16),
                  rawXML.range(of: "<opml", options: .caseInsensitive) != nil,
                  rawXML.range(of: "<outline", options: .caseInsensitive) != nil else {
                store.showToast("导入学习集包失败：无效或已损坏的 OPML 大纲文件（\(url.lastPathComponent)）")
                return nil
            }
            do {
                let opmlImported = try ExportCoordinator.importPackage(from: url, database: store.database)
                guard !store.database.listNodes(studySetID: opmlImported.id).isEmpty else {
                    try? store.database.deleteStudySetPermanently(id: opmlImported.id)
                    store.reloadAll()
                    store.showToast("导入学习集包失败：OPML 大纲未包含有效节点（\(url.lastPathComponent)）")
                    return nil
                }
                if let folderID {
                    store.libraryMoveStudySets(ids: [opmlImported.id], toFolderID: folderID)
                }
                invalidateImportedPreviews(for: opmlImported, store: store)
                store.reloadAll()
                return opmlImported
            } catch {
                store.showToast("导入学习集包失败：\(error.localizedDescription)")
                return nil
            }
        }

        if !isDir.boolValue && MarginNote4Importer.isSQLiteDatabaseFile(url) {
            do {
                let sqlImported = try MarginNote4Importer.importMarginNotesFile(from: url, into: store.database)
                if let folderID {
                    store.libraryMoveStudySets(ids: [sqlImported.id], toFolderID: folderID)
                }
                invalidateImportedPreviews(for: sqlImported, store: store)
                store.reloadAll()
                return sqlImported
            } catch {
                store.showToast("导入学习集包失败：\(error.localizedDescription)")
                return nil
            }
        }

        if let customImporter = ReviewEngineBridgeRegistry.shared.customImportPkgHandler {
            do {
                let imported = try customImporter(url, store.database)
                let hasBundleJSON = isDir.boolValue && (
                    FileManager.default.fileExists(atPath: url.appendingPathComponent("studyset.json").path) ||
                    FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path)
                )
                if isDir.boolValue && !hasBundleJSON
                    && store.database.listNodes(studySetID: imported.id).isEmpty
                    && imported.documentIDs.isEmpty {
                    try? store.database.deleteStudySetPermanently(id: imported.id)
                    store.reloadAll()
                } else {
                    if let folderID {
                        store.libraryMoveStudySets(ids: [imported.id], toFolderID: folderID)
                    }
                    invalidateImportedPreviews(for: imported, store: store)
                    store.reloadAll()
                    return imported
                }
            } catch {
                lastImportError = error
            }
        }

        do {
            let coordImported = try ExportCoordinator.importPackage(from: url, database: store.database)
            if let folderID {
                store.libraryMoveStudySets(ids: [coordImported.id], toFolderID: folderID)
            }
            invalidateImportedPreviews(for: coordImported, store: store)
            store.reloadAll()
            return coordImported
        } catch {
            if lastImportError == nil {
                lastImportError = error
            }
        }

        let jsonCandidates: [URL] = isDir.boolValue
            ? [
                url.appendingPathComponent("studyset.json"),
                url.appendingPathComponent("manifest.json"),
                url.appendingPathComponent("bundle.json")
            ]
            : [url]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601

        for candidate in jsonCandidates {
            if let data = try? Data(contentsOf: candidate),
               let bundle = (try? decoder.decode(MarginPackageBundle.self, from: data))
                ?? (try? isoDecoder.decode(MarginPackageBundle.self, from: data))
                ?? (try? JSONDecoder().decode(MarginPackageBundle.self, from: data)) {
                var ss = bundle.studySet
                if let folderID { ss.folderID = folderID }
                ss.isTrashed = false
                do {
                    try store.database.inTransaction {
                        for d in bundle.documents { try store.database.upsertDocument(d) }
                        try store.database.upsertStudySet(ss)
                        for e in bundle.excerpts { try store.database.upsertExcerpt(e) }
                        for a in bundle.annotations { try store.database.upsertAnnotation(a) }
                        for n in bundle.nodes { try store.database.upsertNode(n) }
                        for f in bundle.frames { try store.database.upsertFrame(f) }
                        for l in bundle.crossLinks { try store.database.upsertCrossLink(l) }
                        for c in bundle.flashcards { try store.database.upsertFlashcard(c) }
                        for r in bundle.reviewLogs { try store.database.insertReviewLog(r) }
                    }
                } catch {
                    store.showToast("导入学习集包失败：\(error.localizedDescription)")
                    return nil
                }
                invalidateImportedPreviews(for: ss, store: store)
                store.reloadAll()
                return ss
            }
        }

        let detail = lastImportError?.localizedDescription ?? "无法识别学习集包格式（\(url.lastPathComponent)）"
        store.showToast("导入学习集包失败：\(detail)")
        return nil
    }

    // MARK: - Interactive Export via NSSavePanel

    public static func presentExportPanel(
        format: ExportFormatKind,
        studySet: StudySet,
        store: MarginWorkspaceStore,
        options: ExportRequestOptions = .init(),
        suggestedBaseName: String? = nil,
        includeSourceDocuments: Bool? = nil
    ) {
        guard !isHeadlessEnvironment else { return }
        let savePanel = NSSavePanel()
        savePanel.canCreateDirectories = true
        let baseTitle = suggestedBaseName ?? studySet.title
        let safeName = baseTitle.replacingOccurrences(of: "/", with: "_")
        let ext = fileExtension(for: format)
        savePanel.nameFieldStringValue = "\(safeName).\(ext)"
        savePanel.title = "导出「\(baseTitle)」为 \(displayLabel(for: format))"

        guard savePanel.runModal() == .OK, let dstURL = savePanel.url else { return }

        var resolvedOptions = options
        resolvedOptions.themePreset = store.theme
        resolvedOptions.pdfOptions.themePreset = store.theme
        if options == ExportRequestOptions() { resolvedOptions.pdfOptions.includeMarginColumn = true }
        resolvedOptions.imageOptions.themePreset = store.theme
        if let includeSourceDocuments {
            resolvedOptions.packageOptions.includeSourceDocuments = includeSourceDocuments
            resolvedOptions.packageOptions.includeVersionHistory = includeSourceDocuments
        }
        let request = resolvedOptions, database = store.database
        Task {
            do {
                if format == .marginPkg { try store.flushNotebookVersionEditors(for: .init(kind: .study, id: studySet.id)) }
                let finalURL = try await Task.detached(priority: .userInitiated) {
                    try performExport(format: format, studySet: studySet, destinationURL: dstURL, database: database, options: request)
                }.value
                store.showToast("已导出：\(finalURL.lastPathComponent)")
                revealInFinderSafely(finalURL)
            } catch { store.showToast("导出失败：\(error.localizedDescription)") }
        }
    }

    public static func presentDocumentExportPanel(
        format: ExportFormatKind,
        document: MarginDocument,
        store: MarginWorkspaceStore,
        includeSourceDocuments: Bool? = nil
    ) {
        guard !isHeadlessEnvironment else { return }
        var reqOptions = ExportRequestOptions(
            documentID: document.id,
            themePreset: store.theme,
            pdfOptions: AnnotatedPDFExportOptions(
                includeMarginColumn: true,
                themePreset: store.theme
            ),
            imageOptions: MindMapImageExportOptions(
                themePreset: store.theme,
                scaleFactor: 2.0
            )
        )
        if let includeSourceDocuments {
            reqOptions.packageOptions.includeSourceDocuments = includeSourceDocuments
            reqOptions.packageOptions.includeVersionHistory = includeSourceDocuments
        }
        let savePanel = NSSavePanel()
        savePanel.canCreateDirectories = true
        let safeName = document.title.replacingOccurrences(of: "/", with: "_")
        let ext = fileExtension(for: format)
        savePanel.nameFieldStringValue = "\(safeName).\(ext)"
        savePanel.title = "导出文档「\(document.title)」为 \(displayLabel(for: format))"
        guard savePanel.runModal() == .OK, let dstURL = savePanel.url else { return }

        let database = store.database
        let options = reqOptions
        Task {
            do {
                if format == .marginPkg { try store.flushNotebookVersionEditors(for: .init(kind: .document, id: document.id)) }
                let out = try await Task.detached(priority: .userInitiated) {
                    try performDocumentExport(format: format, document: document, destinationURL: dstURL, database: database, options: options)
                }.value
                store.showToast("已导出：\(out.lastPathComponent)")
            } catch { store.showToast("导出失败：\(error.localizedDescription)") }
        }
    }

    /// A document export keeps its own source scope even when study sets reference it.
    nonisolated public static func performDocumentExport(
        format: ExportFormatKind,
        document: MarginDocument,
        destinationURL: URL,
        database: MarginDatabase,
        options: ExportRequestOptions = .init()
    ) throws -> URL {
        var requestOptions = options
        requestOptions.documentID = document.id
        let report = try ExportCoordinator.exportWithReport(
            format: format,
            studySetID: document.id,
            destinationURL: destinationURL,
            database: database,
            options: requestOptions
        )
        return URL(fileURLWithPath: report.outputPath)
    }

    nonisolated public static func performExport(
        format: ExportFormatKind,
        studySet: StudySet,
        destinationURL: URL,
        database: MarginDatabase,
        options: ExportRequestOptions = .init()
    ) throws -> URL {
        let report = try ExportCoordinator.exportWithReport(
            format: format,
            studySetID: studySet.id,
            destinationURL: destinationURL,
            database: database,
            options: options
        )
        return URL(fileURLWithPath: report.outputPath)
    }

    public static func fileExtension(for format: ExportFormatKind) -> String {
        switch format {
        case .markdown: return "md"
        case .anki: return "apkg"
        case .opml: return "opml"
        case .annotatedPDF: return "pdf"
        case .png: return "png"
        case .svg: return "svg"
        case .marginPkg: return "marginpkg"
        }
    }

    public static func displayLabel(for format: ExportFormatKind) -> String {
        switch format {
        case .markdown: return "Markdown 结构化笔记 (.md)"
        case .anki: return "Anki 记忆卡组 (.apkg)"
        case .opml: return "OPML 2.0 思维大纲 (.opml)"
        case .annotatedPDF: return "带批注便携 PDF (.pdf)"
        case .png: return "高清脑图长图 (.png)"
        case .svg: return "纯矢量无损脑图 (.svg)"
        case .marginPkg: return "便携学习集项目包 (.marginpkg)"
        }
    }
}
