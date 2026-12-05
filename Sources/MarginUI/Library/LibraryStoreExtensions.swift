import Foundation
import AppKit
import PDFKit
import MarginCore
import ReaderEngine
import ReviewEngine

// MARK: - Library Domain & Batch Mutation Extensions on MarginWorkspaceStore

private struct LibraryEPUBIndexKey: Hashable, Sendable {
    let databaseID: ObjectIdentifier
    let documentID: String
    let sourcePath: String
}

@MainActor
private enum LibraryEPUBIndexState {
    static var inFlight: Set<LibraryEPUBIndexKey> = []
}

@MainActor
public extension MarginWorkspaceStore {

    private func libraryMutateCurrentDocument(
        id: String,
        change: (inout MarginDocument) -> Void
    ) throws -> MarginDocument? {
        try database.inTransaction { () -> MarginDocument? in
            guard var current = database.getDocument(id: id) else { return nil }
            let previousTags = current.tags
            change(&current)
            if current.tags != previousTags {
                try MarginLibraryCategoryCatalog.register(previousTags + current.tags, in: database)
            }
            try database.upsertDocument(current)
            return current
        }
    }

    private func libraryMutateCurrentStudySet(
        id: String,
        change: (inout StudySet) -> Void
    ) throws -> StudySet? {
        try database.inTransaction { () -> StudySet? in
            guard var current = database.getStudySet(id: id) else { return nil }
            let previousTags = current.tags
            change(&current)
            if current.tags != previousTags {
                try MarginLibraryCategoryCatalog.register(previousTags + current.tags, in: database)
            }
            try database.upsertStudySet(current)
            return current
        }
    }

    /// Reads every record inside the transaction, so a batch never writes a stale shelf snapshot.
    private func libraryMutateCurrentDocuments(
        ids: Set<String>,
        change: (inout MarginDocument) -> Bool
    ) throws -> Set<String> {
        try database.inTransaction {
            var changedIDs: Set<String> = []
            var categoryNames: [String] = []
            for id in ids.sorted() {
                guard var document = database.getDocument(id: id) else { continue }
                let previousTags = document.tags
                guard change(&document) else { continue }
                if previousTags != document.tags { categoryNames += previousTags + document.tags }
                try database.upsertDocument(document)
                changedIDs.insert(id)
            }
            if !categoryNames.isEmpty { try MarginLibraryCategoryCatalog.register(categoryNames, in: database) }
            return changedIDs
        }
    }

    private func libraryMutateCurrentStudySets(
        ids: Set<String>,
        change: (inout StudySet) -> Bool
    ) throws -> Set<String> {
        try database.inTransaction {
            var changedIDs: Set<String> = []
            var categoryNames: [String] = []
            for id in ids.sorted() {
                guard var studySet = database.getStudySet(id: id) else { continue }
                let previousTags = studySet.tags
                guard change(&studySet) else { continue }
                if previousTags != studySet.tags { categoryNames += previousTags + studySet.tags }
                try database.upsertStudySet(studySet)
                changedIDs.insert(id)
            }
            if !categoryNames.isEmpty { try MarginLibraryCategoryCatalog.register(categoryNames, in: database) }
            return changedIDs
        }
    }

    // MARK: - Document Metadata & Lifecycle

    func trashDocument(id: String) {
        libraryMoveDocumentsToTrash(ids: [id], isTrashed: true)
    }

    func trashStudySet(id: String) {
        libraryMoveStudySetsToTrash(ids: [id], isTrashed: true)
    }

    func libraryRenameDocument(id: String, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try libraryMutateCurrentDocument(id: id) { item in
                item.title = trimmed
                item.updatedAt = Date()
            }
            reloadAll()
            guard updated != nil else {
                showToast("文档不存在")
                return
            }
            showToast("已重命名文档：\(trimmed)")
        } catch {
            showToast("重命名文档失败：\(error.localizedDescription)")
        }
    }

    func libraryTogglePinDocument(id: String) {
        do {
            let updated = try libraryMutateCurrentDocument(id: id) { $0.isPinned.toggle() }
            documents = database.listDocuments(includeTrashed: true)
            guard let updated else {
                showToast("文档不存在")
                return
            }
            showToast(updated.isPinned ? "已添加到收藏" : "已从收藏中移除")
        } catch {
            showToast("更新收藏失败：\(error.localizedDescription)")
        }
    }

    func librarySetPinDocuments(ids: Set<String>, isPinned: Bool) {
        guard !ids.isEmpty else { return }
        do {
            let changedIDs = try libraryMutateCurrentDocuments(ids: ids) { document in
                guard document.isPinned != isPinned else { return false }
                document.isPinned = isPinned
                return true
            }
            documents = database.listDocuments(includeTrashed: true)
            let action = isPinned ? "已收藏" : "已取消收藏"
            showToast(changedIDs.isEmpty ? "文档收藏状态未变化" : "\(action) \(changedIDs.count) 个文档")
        } catch {
            showToast("更新文档收藏失败：\(error.localizedDescription)")
        }
    }

    func libraryMoveDocuments(ids: Set<String>, toFolderID folderID: String?) {
        guard !ids.isEmpty else { return }
        do {
            let result = try database.inTransaction { () -> (count: Int, folderName: String)? in
                let destinationName: String
                if let folderID {
                    guard let folder = database.listFolders().first(where: { $0.id == folderID }) else { return nil }
                    destinationName = folder.name
                } else {
                    destinationName = "根目录"
                }
                var count = 0
                for id in ids {
                    if var item = database.getDocument(id: id), item.folderID != folderID {
                        item.folderID = folderID
                        try database.upsertDocument(item)
                        count += 1
                    }
                }
                return (count, destinationName)
            }
            reloadAll()
            guard let result else {
                showToast("目标文件夹不存在")
                return
            }
            showToast(result.count == 0 ? "未找到需要移动的文档" : "已移动 \(result.count) 个文档至「\(result.folderName)」")
        } catch {
            showToast("移动文档失败：\(error.localizedDescription)")
        }
    }

    func libraryResetDocumentProgress(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        do {
            let changedIDs = try libraryMutateCurrentDocuments(ids: ids) { document in
                guard document.currentPage != 0 || document.readingProgress != 0 else { return false }
                document.currentPage = 0
                document.readingProgress = 0
                return true
            }
            reloadAll()
            showToast(changedIDs.isEmpty ? "没有需要重置阅读进度的文档" : "已重置 \(changedIDs.count) 个文档的阅读进度")
        } catch {
            showToast("重置阅读进度失败：\(error.localizedDescription)")
        }
    }

    func libraryMarkDocumentCompleted(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        do {
            let now = Date()
            let changedIDs = try libraryMutateCurrentDocuments(ids: ids) { document in
                let lastPage = max(0, document.pageCount - 1)
                guard document.currentPage != lastPage || document.readingProgress != 1 else { return false }
                document.currentPage = lastPage
                document.readingProgress = 1
                document.lastOpenedAt = now
                return true
            }
            reloadAll()
            showToast(changedIDs.isEmpty ? "没有需要标记的未完成文档" : "已将 \(changedIDs.count) 个文档标记为已读完")
        } catch {
            showToast("标记阅读完成失败：\(error.localizedDescription)")
        }
    }

    func libraryUpdateDocumentTags(id: String, tags: [String]) {
        let normalized = Self.normalizeTagList(tags)
        do {
            let updated = try libraryMutateCurrentDocument(id: id) { $0.tags = normalized }
            documents = database.listDocuments(includeTrashed: true)
            if updated == nil { showToast("文档不存在") }
        } catch {
            showToast("更新标签失败：\(error.localizedDescription)")
        }
    }

    func libraryAddTagToDocuments(ids: Set<String>, tag: String) {
        let clean = Self.normalizeSingleTag(tag)
        guard !clean.isEmpty, !ids.isEmpty else { return }
        do {
            let changedIDs = try libraryMutateCurrentDocuments(ids: ids) { document in
                let updatedTags = Self.normalizeTagList(document.tags + [clean]).sorted()
                guard updatedTags != document.tags else { return false }
                document.tags = updatedTags
                return true
            }
            documents = database.listDocuments(includeTrashed: true)
            showToast(changedIDs.isEmpty ? "没有需要更新分类的文档" : "已为 \(changedIDs.count) 个文档添加 \(Self.formatHashtag(clean))")
        } catch {
            showToast("添加文档分类失败：\(error.localizedDescription)")
        }
    }

    func libraryMoveDocumentsToTrash(ids: Set<String>, isTrashed: Bool) {
        guard !ids.isEmpty else { return }
        do {
            let changedIDs = try libraryMutateCurrentDocuments(ids: ids) { document in
                guard document.isTrashed != isTrashed else { return false }
                document.isTrashed = isTrashed
                return true
            }
            selectedDocumentIDs.subtract(changedIDs)
            reloadAll()
            let action = isTrashed ? "已移入回收站" : "已恢复"
            showToast(changedIDs.isEmpty ? "没有需要更新回收站状态的文档" : "\(action) \(changedIDs.count) 个文档")
        } catch {
            showToast("更新文档回收站状态失败：\(error.localizedDescription)")
        }
    }

    func permanentlyDeleteDocuments(ids: Set<String>) {
        libraryDeleteDocumentsPermanently(ids: ids)
    }

    func libraryDeleteDocumentsPermanently(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var deletedIDs: Set<String> = []
        var deletedLiveCount = 0
        var failedCount = 0
        var firstFailure: String?
        let sortedIDs = ids.sorted()

        for id in sortedIDs {
            guard let existing = database.getDocument(id: id) else { continue }
            let wasLive = !existing.isTrashed
            if openReaderDocuments.contains(where: { $0.id == id }) || activeDocument?.id == id {
                closeReaderDocument(id)
            }
            do {
                try database.deleteDocumentPermanently(id: id)
                deletedIDs.insert(id)
                if wasLive { deletedLiveCount += 1 }
                MarginUndoManager.shared.clearHistory(forDocumentID: id)
                LibraryCoverCache.shared.invalidate(forDocumentID: id)
            } catch {
                failedCount += 1
                if firstFailure == nil { firstFailure = error.localizedDescription }
            }
        }

        if case .documentReader(let activeDocID) = activeRoute, deletedIDs.contains(activeDocID) {
            if let fallback = openReaderDocuments.first(where: { !deletedIDs.contains($0.id) && !$0.isTrashed }) {
                openDocument(fallback)
            } else {
                openLibrary(section: .documents)
            }
        }
        selectedDocumentIDs.subtract(deletedIDs)
        reloadAll()
        if failedCount > 0 {
            showToast("已删除 \(deletedIDs.count) 个文档，\(failedCount) 个未能删除：\(firstFailure ?? "请稍后重试")")
        } else if deletedIDs.isEmpty {
            showToast("未找到需要删除的文档")
        } else if deletedLiveCount > 0 {
            showToast("已直接删除 \(deletedIDs.count) 个文档（不影响原本地文件）")
        } else {
            showToast("已永久删除 \(deletedIDs.count) 个文档（不影响原本地文件）")
        }
    }

    // MARK: - StudySet Metadata & Lifecycle

    func libraryRenameStudySet(id: String, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try libraryMutateCurrentStudySet(id: id) { item in
                item.title = trimmed
                item.updatedAt = Date()
            }
            reloadAll()
            guard updated != nil else {
                showToast("学习集不存在")
                return
            }
            showToast("已重命名学习集：\(trimmed)")
        } catch {
            showToast("重命名学习集失败：\(error.localizedDescription)")
        }
    }

    func libraryTogglePinStudySet(id: String) {
        do {
            let updated = try libraryMutateCurrentStudySet(id: id) { $0.isPinned.toggle() }
            studySets = database.listStudySets(includeTrashed: true)
            guard let updated else {
                showToast("学习集不存在")
                return
            }
            showToast(updated.isPinned ? "已添加到收藏" : "已从收藏中移除")
        } catch {
            showToast("更新收藏失败：\(error.localizedDescription)")
        }
    }

    func librarySetPinStudySets(ids: Set<String>, isPinned: Bool) {
        guard !ids.isEmpty else { return }
        do {
            let changedIDs = try libraryMutateCurrentStudySets(ids: ids) { studySet in
                guard studySet.isPinned != isPinned else { return false }
                studySet.isPinned = isPinned
                return true
            }
            studySets = database.listStudySets(includeTrashed: true)
            let action = isPinned ? "已收藏" : "已取消收藏"
            showToast(changedIDs.isEmpty ? "学习集收藏状态未变化" : "\(action) \(changedIDs.count) 个学习集")
        } catch {
            showToast("更新学习集收藏失败：\(error.localizedDescription)")
        }
    }

    func libraryMoveStudySets(ids: Set<String>, toFolderID folderID: String?) {
        guard !ids.isEmpty else { return }
        do {
            let result = try database.inTransaction { () -> (count: Int, folderName: String)? in
                let destinationName: String
                if let folderID {
                    guard let folder = database.listFolders().first(where: { $0.id == folderID }) else { return nil }
                    destinationName = folder.name
                } else {
                    destinationName = "根目录"
                }
                var count = 0
                for id in ids {
                    if var item = database.getStudySet(id: id), item.folderID != folderID {
                        item.folderID = folderID
                        try database.upsertStudySet(item)
                        count += 1
                    }
                }
                return (count, destinationName)
            }
            reloadAll()
            guard let result else {
                showToast("目标文件夹不存在")
                return
            }
            showToast(result.count == 0 ? "未找到需要移动的学习集" : "已移动 \(result.count) 个学习集至「\(result.folderName)」")
        } catch {
            showToast("移动学习集失败：\(error.localizedDescription)")
        }
    }

    func libraryUpdateStudySetTags(id: String, tags: [String]) {
        let normalized = Self.normalizeTagList(tags)
        do {
            let updated = try libraryMutateCurrentStudySet(id: id) { $0.tags = normalized }
            studySets = database.listStudySets(includeTrashed: true)
            if updated == nil { showToast("学习集不存在") }
        } catch {
            showToast("更新标签失败：\(error.localizedDescription)")
        }
    }

    func libraryAddTagToStudySets(ids: Set<String>, tag: String) {
        let clean = Self.normalizeSingleTag(tag)
        guard !clean.isEmpty, !ids.isEmpty else { return }
        do {
            let changedIDs = try libraryMutateCurrentStudySets(ids: ids) { studySet in
                let updatedTags = Self.normalizeTagList(studySet.tags + [clean]).sorted()
                guard updatedTags != studySet.tags else { return false }
                studySet.tags = updatedTags
                return true
            }
            studySets = database.listStudySets(includeTrashed: true)
            showToast(changedIDs.isEmpty ? "没有需要更新分类的学习集" : "已为 \(changedIDs.count) 个学习集添加 \(Self.formatHashtag(clean))")
        } catch {
            showToast("添加学习集分类失败：\(error.localizedDescription)")
        }
    }

    func libraryMoveStudySetsToTrash(ids: Set<String>, isTrashed: Bool) {
        guard !ids.isEmpty else { return }
        do {
            let changedIDs = try libraryMutateCurrentStudySets(ids: ids) { studySet in
                guard studySet.isTrashed != isTrashed else { return false }
                studySet.isTrashed = isTrashed
                return true
            }
            selectedStudySetIDs.subtract(changedIDs)
            reloadAll()
            let action = isTrashed ? "已移入回收站" : "已恢复"
            showToast(changedIDs.isEmpty ? "没有需要更新回收站状态的学习集" : "\(action) \(changedIDs.count) 个学习集")
        } catch {
            showToast("更新学习集回收站状态失败：\(error.localizedDescription)")
        }
    }

    func permanentlyDeleteStudySets(ids: Set<String>) {
        libraryDeleteStudySetsPermanently(ids: ids)
    }

    func libraryDeleteStudySetsPermanently(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var deletedIDs: Set<String> = []
        var deletedLiveCount = 0
        var failedCount = 0
        var firstFailure: String?
        for id in ids.sorted() {
            guard let existing = database.getStudySet(id: id) else { continue }
            let wasLive = !existing.isTrashed
            do {
                try database.deleteStudySetPermanently(id: id)
                deletedIDs.insert(id)
                if wasLive { deletedLiveCount += 1 }
                MarginUndoManager.shared.clearHistory(forStudySetID: id)
                MN4StudySetCoverColorPreference.remove(for: id, in: database)
            } catch {
                failedCount += 1
                if firstFailure == nil { firstFailure = error.localizedDescription }
            }
        }
        let activeDeleted: Bool = {
            if let current = activeStudySet, deletedIDs.contains(current.id) { return true }
            switch activeRoute {
            case .studySet(let ssid): return deletedIDs.contains(ssid)
            case .reviewDeck(let deckID): return deletedIDs.contains(deckID)
            default: return false
            }
        }()
        if activeDeleted {
            openLibrary(section: workspaceMode == .review ? .review : .studySets)
        }
        selectedStudySetIDs.subtract(deletedIDs)
        reloadAll()
        if failedCount > 0 {
            showToast("已删除 \(deletedIDs.count) 个学习集，\(failedCount) 个未能删除：\(firstFailure ?? "请稍后重试")")
        } else if deletedIDs.isEmpty {
            showToast("未找到需要删除的学习集")
        } else if deletedLiveCount > 0 {
            showToast("已直接删除 \(deletedIDs.count) 个学习集")
        } else {
            showToast("已永久删除 \(deletedIDs.count) 个学习集")
        }
    }

    @discardableResult
    func libraryDuplicateStudySet(id: String) -> StudySet? {
        do {
            let result = try database.inTransaction {
                let result = try MarginStudySetMergeService.merge(sourceStudySetIDs: [id], in: database)
                if let coverIndex = MN4StudySetCoverColorPreference.savedIndex(for: id, in: database) {
                    MN4StudySetCoverColorPreference.save(index: coverIndex, for: result.studySet.id, in: database)
                }
                return result
            }
            reloadAll()
            let warning = result.omittedInvalidReferenceCount > 0
                ? "；忽略 \(result.omittedInvalidReferenceCount) 个已失效引用" : ""
            showToast("已克隆学习集：\(result.studySet.title)\(warning)")
            return result.studySet
        } catch {
            showToast("克隆学习集失败：\(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    func libraryMergeStudySets(ids: Set<String>, title: String? = nil) -> StudySet? {
        guard ids.count >= 2 else {
            showToast("请选择至少两个学习集进行合并")
            return nil
        }
        do {
            let orderedIDs = studySets.filter { ids.contains($0.id) }.map(\.id)
            guard Set(orderedIDs) == ids else {
                throw MarginStudySetMergeError.unavailableSource(ids.subtracting(orderedIDs).sorted().first ?? "")
            }
            let result = try MarginStudySetMergeService.merge(sourceStudySetIDs: orderedIDs, title: title, in: database)
            reloadAll()
            selectedStudySetIDs = [result.studySet.id]
            openStudySet(result.studySet)
            let warning = result.omittedInvalidReferenceCount > 0
                ? "；忽略 \(result.omittedInvalidReferenceCount) 个已失效引用" : ""
            showToast("已将 \(result.sourceStudySetIDs.count) 个学习集合并为「\(result.studySet.title)」\(warning)")
            return result.studySet
        } catch {
            showToast("合并学习集失败：\(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Folder Hierarchy & Safe Deletion

    func libraryMoveFolder(id: String, newParentID: String?) {
        guard id != newParentID else {
            showToast("文件夹不能移入自身")
            return
        }
        do {
            let result = try database.inTransaction { () -> (didMove: Bool, message: String) in
                let currentFolders = database.listFolders()
                guard var folder = currentFolders.first(where: { $0.id == id }) else {
                    return (false, "文件夹不存在")
                }
                guard folder.parentID != newParentID else {
                    return (false, "文件夹已在目标位置")
                }
                var visited: Set<String> = [id]
                var currentParentID = newParentID
                while let parentID = currentParentID {
                    guard visited.insert(parentID).inserted else {
                        return (false, "文件夹不能移入自己的子文件夹")
                    }
                    guard let parent = currentFolders.first(where: { $0.id == parentID }) else {
                        return (false, "目标文件夹不存在")
                    }
                    currentParentID = parent.parentID
                }
                let destinationName = newParentID.flatMap { parentID in
                    currentFolders.first(where: { $0.id == parentID })?.name
                } ?? "根目录"
                folder.parentID = newParentID
                try database.upsertFolder(folder)
                return (true, "已移动文件夹至「\(destinationName)」")
            }
            if result.didMove { folders = database.listFolders() }
            showToast(result.message)
        } catch {
            showToast("移动文件夹失败：\(error.localizedDescription)")
        }
    }

    func libraryDeleteFolderSafely(id: String) {
        do {
            let deletedFolder = try database.inTransaction { () -> CategoryFolder? in
                let currentFolders = database.listFolders()
                guard let target = currentFolders.first(where: { $0.id == id }) else { return nil }
                let fallbackParent = target.parentID
                for var child in currentFolders where child.parentID == id {
                    child.parentID = fallbackParent
                    try database.upsertFolder(child)
                }
                for var doc in database.listDocuments(includeTrashed: true) where doc.folderID == id {
                    doc.folderID = fallbackParent
                    try database.upsertDocument(doc)
                }
                for var studySet in database.listStudySets(includeTrashed: true) where studySet.folderID == id {
                    studySet.folderID = fallbackParent
                    try database.upsertStudySet(studySet)
                }
                try database.deleteFolder(id: id)
                return target
            }
            guard let deletedFolder else {
                reloadAll()
                return
            }
            if selectedFolderID == id { selectedFolderID = deletedFolder.parentID }
            reloadAll()
            showToast("已删除文件夹「\(deletedFolder.name)」，内容已保留")
        } catch {
            showToast("删除文件夹失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Trash Operations

    func libraryRestoreAllTrash() {
        do {
            let restoredCount = try database.inTransaction { () -> Int in
                var count = 0
                for var doc in database.listDocuments(includeTrashed: true) where doc.isTrashed {
                    doc.isTrashed = false
                    try database.upsertDocument(doc)
                    count += 1
                }
                for var studySet in database.listStudySets(includeTrashed: true) where studySet.isTrashed {
                    studySet.isTrashed = false
                    try database.upsertStudySet(studySet)
                    count += 1
                }
                return count
            }
            guard restoredCount > 0 else {
                reloadAll()
                return
            }
            selectedDocumentIDs.removeAll()
            selectedStudySetIDs.removeAll()
            reloadAll()
            showToast("已恢复全部 \(restoredCount) 个项目")
        } catch {
            showToast("恢复回收站失败：\(error.localizedDescription)")
        }
    }

    func libraryEmptyTrash() {
        let documentIDs = database.listDocuments(includeTrashed: true).filter(\.isTrashed).map(\.id)
        let studySetIDs = database.listStudySets(includeTrashed: true).filter(\.isTrashed).map(\.id)
        var deletedDocumentIDs: Set<String> = []
        var deletedStudySetIDs: Set<String> = []
        var failedCount = 0
        var firstFailure: String?

        for id in documentIDs {
            do {
                if try database.deleteTrashedDocumentPermanently(id: id) {
                    deletedDocumentIDs.insert(id)
                    LibraryCoverCache.shared.invalidate(forDocumentID: id)
                }
            } catch {
                failedCount += 1
                if firstFailure == nil { firstFailure = error.localizedDescription }
            }
        }
        for id in studySetIDs {
            do {
                if try database.deleteTrashedStudySetPermanently(id: id) {
                    deletedStudySetIDs.insert(id)
                }
            } catch {
                failedCount += 1
                if firstFailure == nil { firstFailure = error.localizedDescription }
            }
        }

        selectedDocumentIDs.subtract(deletedDocumentIDs)
        selectedStudySetIDs.subtract(deletedStudySetIDs)
        reloadAll()
        let deletedCount = deletedDocumentIDs.count + deletedStudySetIDs.count
        if failedCount > 0 {
            showToast("已删除 \(deletedCount) 个项目，\(failedCount) 个未能删除：\(firstFailure ?? "请稍后重试")")
        } else {
            let remainingCount = documents.filter(\.isTrashed).count + studySets.filter(\.isTrashed).count
            showToast(remainingCount == 0 ? "回收站已清空" : "已删除 \(deletedCount) 个项目，回收站还有 \(remainingCount) 个项目")
        }
    }

    // MARK: - Review Deck Launch & Sync

    func libraryStartReview(for studySet: StudySet, autoGenerateIfNeeded: Bool = true) {
        let targetID = studySet.id
        guard let current = database.getStudySet(id: targetID), !current.isTrashed else {
            reloadAll()
            showToast("学习集不存在或已移入回收站")
            return
        }
        if autoGenerateIfNeeded {
            do {
                _ = try ReviewEngineServices.generateFlashcards(
                    studySetID: targetID, deckName: current.title, database: database
                )
            } catch {
                showToast("准备复习失败：\(error.localizedDescription)")
                return
            }
        }
        openReviewDeck(deckID: targetID)
        reloadAll()
        if activeReviewDeckID != targetID {
            showToast("学习集不存在或已移入回收站")
        }
    }

    func libraryGenerateFlashcardsForDeck(studySetID: String) {
        guard let current = database.getStudySet(id: studySetID), !current.isTrashed else {
            reloadAll()
            showToast("学习集不存在或已移入回收站")
            return
        }
        do {
            let summary = try FlashcardDeckGenerator.generateDeck(
                options: DeckGenerationOptions(studySetID: studySetID),
                in: database
            )
            reloadAll()
            if summary.createdCount == 0 && summary.updatedCount == 0 {
                showToast("没有可同步的复习卡片")
            } else {
                showToast("已新增 \(summary.createdCount) 张、更新 \(summary.updatedCount) 张复习卡片")
            }
        } catch {
            showToast("同步复习卡片失败：\(error.localizedDescription)")
        }
    }

    func libraryResetDeckProgress(studySetID: String) {
        do {
            let resetCount = try database.inTransaction { () -> Int? in
                guard let current = database.getStudySet(id: studySetID), !current.isTrashed else { return nil }
                let cards = database.listFlashcards(studySetID: studySetID)
                let now = Date()
                for var card in cards {
                    card.state = .new
                    card.reps = 0
                    card.lapses = 0
                    card.stability = 0
                    card.difficulty = 5.0
                    card.elapsedDays = 0
                    card.scheduledDays = 0
                    card.sm2EaseFactor = 2.5
                    card.sm2Interval = 0
                    card.dueAt = now
                    card.lastReviewedAt = nil
                    try database.upsertFlashcard(card)
                }
                return cards.count
            }
            reloadAll()
            guard let resetCount else {
                showToast("学习集不存在或已移入回收站")
                return
            }
            showToast(resetCount == 0 ? "当前卡组暂无复习卡片" : "已重置 \(resetCount) 张卡片复习进度")
        } catch {
            showToast("重置复习进度失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Sample Tutorial Seeding (Built-In Original Quickstart PDF)

    func libraryImportSampleTutorials() {
        let fm = FileManager.default
        let samplesDir = database.mediaDirectoryURL.appendingPathComponent("Samples", isDirectory: true)
        try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)

        var copiedURLs: [URL] = []
        let fallbackPDF = samplesDir.appendingPathComponent("示例文档 — 为什么看懂了不等于学会.pdf")
        Self.generateBuiltinQuickstartPDF(at: fallbackPDF)
        if fm.fileExists(atPath: fallbackPDF.path) {
            copiedURLs.append(fallbackPDF)
        }

        guard !copiedURLs.isEmpty else { return }
        let docs = importDocuments(urls: copiedURLs, intoFolderID: selectedFolderID)
        if let first = docs.first {
            let ss = createStudySet(
                title: "引导：你的第一个实验",
                documentIDs: docs.map(\.id),
                folderID: selectedFolderID,
                openImmediately: false
            )
            _ = try? ReviewEngineServices.generateFlashcards(studySetID: ss.id, deckName: ss.title, database: database)
            reloadAll()
            showToast("已导入示例文档与引导学习集：\(first.title)")
        }
    }

    private static func generateBuiltinQuickstartPDF(at url: URL) {
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              var mediaBox = Optional(pageRect),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return }
        let pages: [(String, String)] = [
            ("示例文档 — 为什么看懂了不等于学会", "主动精读的核心在于拆解、连接与间隔检索。通过划词摘录、离线 OCR 框选与脑图重组，将线性阅读转化为可回源的知识结构树。"),
            ("把卡片放进一棵能继续长的树", "将多处相关段落拖拽至目标卡片即可无损合并；点击脑图卡片瞬间定位 PDF 原文位置并高亮显示。"),
            ("让关键点在时间里回来找你", "使用重点挖空与四档记忆评分（重复 / 难 / 良好 / 易），带着原书上下文高效完成间隔复习。")
        ]
        for (heading, body) in pages {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            MarginTokens.readerPaperBackground(for: .lightWhite).nsColor.setFill()
            pageRect.fill()
            (heading as NSString).draw(
                in: NSRect(x: 56, y: 730, width: 480, height: 48),
                withAttributes: [.font: NSFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: MarginTokens.readerPaperInk(for: .lightWhite).nsColor]
            )
            (body as NSString).draw(
                in: NSRect(x: 56, y: 520, width: 480, height: 180),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .regular), .foregroundColor: MarginTokens.palette(for: .lightWhite).secondaryText.nsColor]
            )
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    // MARK: - Tag Normalization & Sidebar Tag Management Helpers

    var libraryCategories: [LibraryCategory] {
        let knownTags = documents.flatMap(\.tags) + studySets.flatMap(\.tags) + allFlashcards.flatMap(\.tags)
        return (try? MarginLibraryCategoryCatalog.list(in: database, discoveredTags: knownTags)) ?? []
    }

    func libraryCategoryScope(for name: String) -> Set<String> {
        MarginLibraryCategoryCatalog.descendantNames(of: name, in: libraryCategories)
    }

    @discardableResult
    func libraryCreateCategory(name: String, parentName: String? = nil) throws -> LibraryCategory {
        let created = try MarginLibraryCategoryCatalog.create(name: name, parent: parentName, in: database)
        reloadAll()
        showToast("已创建分类「\(created.name)」")
        return created
    }

    func libraryMoveCategory(_ name: String, toParent parentName: String?) {
        do {
            _ = try MarginLibraryCategoryCatalog.move(name, toParent: parentName, in: database)
            reloadAll()
            showToast(parentName.map { "已将分类移至「\($0)」" } ?? "已将分类移至根目录")
        } catch {
            showToast("移动分类失败：\(error.localizedDescription)")
        }
    }

    func libraryRenameTag(from oldTag: String, to newTag: String) {
        let cleanOld = Self.normalizeSingleTag(oldTag)
        let cleanNew = Self.normalizeSingleTag(newTag)
        guard !cleanOld.isEmpty, !cleanNew.isEmpty, cleanOld != cleanNew else { return }
        do {
            _ = try MarginLibraryCategoryCatalog.rename(cleanOld, to: cleanNew, in: database)
            if let currentSel = selectedTag, Self.normalizeSingleTag(currentSel) == cleanOld {
                selectedTag = cleanNew
            }
            reloadAll()
            showToast("已将分类「\(cleanOld)」重命名为「\(cleanNew)」")
        } catch {
            showToast("重命名分类失败：\(error.localizedDescription)")
        }
    }

    func libraryRemoveTagFromAllItems(_ tag: String) {
        let clean = Self.normalizeSingleTag(tag)
        guard !clean.isEmpty else { return }
        do {
            _ = try MarginLibraryCategoryCatalog.delete(clean, in: database)
            if let currentSel = selectedTag, Self.normalizeSingleTag(currentSel) == clean {
                selectedTag = nil
            }
            reloadAll()
            showToast("已移除分类「\(clean)」，文档和学习集已保留")
        } catch {
            showToast("移除分类失败：\(error.localizedDescription)")
        }
    }

    static func normalizeSingleTag(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .replacingOccurrences(of: " ", with: "_")
    }

    static func formatHashtag(_ raw: String) -> String {
        let clean = normalizeSingleTag(raw)
        return clean.isEmpty ? "#" : "#\(clean)"
    }

    static func normalizeTagList(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in raw {
            let clean = normalizeSingleTag(item)
            if !clean.isEmpty && !seen.contains(clean) {
                seen.insert(clean)
                out.append(clean)
            }
        }
        return out
    }

    // MARK: - Background EPUB Chapter Count, Cover & FTS5 Indexing on Import

    func libraryIndexPendingEPUBDocuments(_ candidates: [MarginDocument]? = nil) {
        let targetDocs = (candidates ?? documents).filter { !$0.isTrashed && $0.format == .epub }
        guard !targetDocs.isEmpty else { return }
        let db = database
        let mediaDir = db.mediaDirectoryURL

        for candidate in targetDocs {
            guard let current = db.getDocument(id: candidate.id),
                  !current.isTrashed,
                  current.format == .epub else { continue }
            let needsCover = current.coverImagePath == nil
            let needsPages = current.pageCount <= 1
            let needsFTS = db.getDocumentPageText(documentID: current.id, pageIndex: 0) == nil
            guard needsCover || needsPages || needsFTS else { continue }

            let docID = current.id
            let sourcePath = current.filePath
            let fileURL = URL(fileURLWithPath: sourcePath)
            let key = LibraryEPUBIndexKey(
                databaseID: ObjectIdentifier(db),
                documentID: docID,
                sourcePath: sourcePath
            )
            guard LibraryEPUBIndexState.inFlight.insert(key).inserted else { continue }

            Task { @MainActor [weak self] in
                defer { LibraryEPUBIndexState.inFlight.remove(key) }
                let metadataChanged = await Task.detached(priority: .utility) { () -> Bool in
                    guard let parsed = NativeEPUBParser.parseBook(at: fileURL),
                          !parsed.sections.isEmpty else { return false }
                    let sectionCount = max(1, parsed.sections.count)
                    let coverPNG: Data? = {
                        guard needsCover,
                              let coverArchivePath = parsed.coverImagePath,
                              let nsCover = parsed.archive.extractImage(at: coverArchivePath),
                              let tiff = nsCover.tiffRepresentation,
                              let rep = NSBitmapImageRep(data: tiff) else { return nil }
                        return rep.representation(using: .png, properties: [:])
                    }()

                    do {
                        return try db.inTransaction { () -> Bool in
                            guard var stored = db.getDocument(id: docID),
                                  !stored.isTrashed,
                                  stored.format == .epub,
                                  stored.filePath == sourcePath else { return false }
                            var changed = false
                            if stored.pageCount != sectionCount {
                                stored.pageCount = sectionCount
                                changed = true
                            }
                            if stored.coverImagePath == nil, let coverPNG {
                                let coverURL = mediaDir.appendingPathComponent("epub_cover_\(docID).png")
                                try coverPNG.write(to: coverURL, options: .atomic)
                                stored.coverImagePath = coverURL.path
                                changed = true
                            }
                            if db.getDocumentPageText(documentID: docID, pageIndex: 0) == nil {
                                for section in parsed.sections where !section.plainText.isEmpty {
                                    try db.upsertDocumentPageText(
                                        documentID: docID,
                                        documentTitle: stored.title,
                                        pageIndex: section.index,
                                        rawText: "\(section.title)\n\(section.plainText)"
                                    )
                                }
                            }
                            if changed { try db.upsertDocument(stored) }
                            return changed
                        }
                    } catch {
                        return false
                    }
                }.value
                guard metadataChanged, let self, self.database === db else { return }
                self.reloadAll()
            }
        }
    }
}
