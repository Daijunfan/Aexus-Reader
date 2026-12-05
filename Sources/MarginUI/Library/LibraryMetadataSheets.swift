import Foundation
import SwiftUI
import MarginCore

private enum LibraryMetadataSaveError: LocalizedError {
    case missingParentFolder
    case folderNotSaved
    case missingDocument
    case missingStudySet
    case tagsNotSaved

    var errorDescription: String? {
        switch self {
        case .missingParentFolder:
            return "目标文件夹已不存在，请重新选择位置。"
        case .folderNotSaved:
            return "创建文件夹失败，请重试。"
        case .missingDocument:
            return "文档已不存在，请重新选择。"
        case .missingStudySet:
            return "学习集已不存在，请重新选择。"
        case .tagsNotSaved:
            return "未能保存全部标签，请重试。"
        }
    }
}

/// The live editor and regression fixtures share this actual persistence path.
@MainActor
enum LibraryCategoryAssignmentWriter {
    static func apply(
        _ changes: [String: Bool],
        to target: TagTargetItem,
        store: MarginWorkspaceStore
    ) throws {
        guard !changes.isEmpty else { return }
        let database = store.database

        func updatedTags(_ existing: [String]) -> [String] {
            var updated = MarginWorkspaceStore.normalizeTagList(existing)
                .filter { changes[$0] != false }
            for name in changes.keys.sorted() where changes[name] == true && !updated.contains(name) {
                updated.append(name)
            }
            return updated
        }

        func updateDocument(_ id: String) throws {
            guard var current = database.getDocument(id: id), !current.isTrashed else {
                throw LibraryMetadataSaveError.missingDocument
            }
            let updated = updatedTags(current.tags)
            if current.tags != updated {
                current.tags = updated
                try database.upsertDocument(current)
            }
            guard database.getDocument(id: id)?.tags == updated else {
                throw LibraryMetadataSaveError.tagsNotSaved
            }
        }

        func updateStudySet(_ id: String) throws {
            guard var current = database.getStudySet(id: id), !current.isTrashed else {
                throw LibraryMetadataSaveError.missingStudySet
            }
            let updated = updatedTags(current.tags)
            if current.tags != updated {
                current.tags = updated
                try database.upsertStudySet(current)
            }
            guard database.getStudySet(id: id)?.tags == updated else {
                throw LibraryMetadataSaveError.tagsNotSaved
            }
        }

        try database.inTransaction {
            // Keep a category even after its last assignment is unchecked.
            try MarginLibraryCategoryCatalog.register(Array(changes.keys), in: database)
            switch target {
            case .document(let document):
                try updateDocument(document.id)
            case .studySet(let studySet):
                try updateStudySet(studySet.id)
            case .batchDocuments(let ids):
                for id in ids.sorted() { try updateDocument(id) }
            case .batchStudySets(let ids):
                for id in ids.sorted() { try updateStudySet(id) }
            }
        }
    }
}

struct LibraryCreateFolderSheet: View {
    @ObservedObject var store: MarginWorkspaceStore
    let parentID: String?
    var onCreated: (CategoryFolder) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var didCreateFolder = false
    @State private var saveError: String?
    @FocusState private var isNameFocused: Bool

    private var palette: MarginThemePalette { store.palette }

    private var parentLocationLabel: String {
        guard let pid = parentID else { return "根目录" }
        guard let parent = store.folders.first(where: { $0.id == pid }) else {
            return "目标已不存在"
        }
        return parent.name
    }

    var body: some View {
        let theme = MN4LibraryTheme(palette: palette)
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.libraryFolderPlus, size: 18, lineWidth: 1.60)
                    .foregroundStyle(palette.secondaryText.color)
                Text(parentID == nil ? "新建文件夹" : "新建子文件夹")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 0)
                Text("位置：\(parentLocationLabel)")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
                    .lineLimit(1)
            }

            TextField("请输入文件夹名称", text: $name)
                .textFieldStyle(.plain)
                .focused($isNameFocused)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .mn4DialogFieldSurface(palette: palette, isFocused: isNameFocused)
                .onSubmit { commit() }

            if let saveError {
                Text(saveError)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.statusDanger.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            MN4DialogActionButtons(
                confirmTitle: "创建",
                theme: theme,
                isConfirmEnabled: !didCreateFolder && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                usesDefaultActionShortcut: !isNameFocused,
                onCancel: { dismiss() },
                onConfirm: { commit() }
            )
        }
        .mn4ModalSheetSurface(palette: palette, width: 348)
        .onAppear { isNameFocused = true }
        .onChange(of: name) { _, _ in saveError = nil }
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !didCreateFolder else { return }
        saveError = nil
        let database = store.database
        do {
            let created = try database.inTransaction { () throws -> CategoryFolder in
                if let parentID, database.getFolder(id: parentID) == nil {
                    throw LibraryMetadataSaveError.missingParentFolder
                }
                let proposed = store.createFolder(name: trimmed, parentID: parentID)
                guard let persisted = database.getFolder(id: proposed.id),
                      persisted.parentID == parentID, persisted.name == trimmed else {
                    throw LibraryMetadataSaveError.folderNotSaved
                }
                return persisted
            }
            didCreateFolder = true
            store.reloadAll()
            onCreated(created)
            dismiss()
        } catch {
            // createFolder publishes its intermediate list; restore it after rollback.
            store.reloadAll()
            saveError = error.localizedDescription
            isNameFocused = true
        }
    }
}

struct LibraryRenameSheet: View {
    @ObservedObject var store: MarginWorkspaceStore
    let target: RenameTargetItem
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String = ""
    @State private var draftTargetID: String?
    @State private var didSave = false
    @State private var saveError: String?
    @FocusState private var isNameFocused: Bool

    private var palette: MarginThemePalette { store.palette }

    var body: some View {
        let theme = MN4LibraryTheme(palette: palette)
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            Text(target.headerTitle)
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)

            TextField("输入新名称", text: $draft)
                .textFieldStyle(.plain)
                .focused($isNameFocused)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .mn4DialogFieldSurface(palette: palette, isFocused: isNameFocused)
                .onSubmit { save() }

            if let saveError {
                Text(saveError)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.statusDanger.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            MN4DialogActionButtons(
                confirmTitle: "保存",
                theme: theme,
                isConfirmEnabled: !didSave && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                usesDefaultActionShortcut: !isNameFocused,
                onCancel: { dismiss() },
                onConfirm: { save() }
            )
        }
        .mn4ModalSheetSurface(palette: palette, width: 348)
        .onAppear { loadDraftIfNeeded() }
        .onChange(of: target.id) { _, _ in loadDraftIfNeeded() }
        .onChange(of: draft) { _, _ in saveError = nil }
    }

    private func loadDraftIfNeeded() {
        guard draftTargetID != target.id else { return }
        draftTargetID = target.id
        didSave = false
        saveError = nil
        switch target {
        case .document(let document):
            draft = store.database.getDocument(id: document.id)?.title ?? document.title
        case .studySet(let studySet):
            draft = store.database.getStudySet(id: studySet.id)?.title ?? studySet.title
        case .folder(let folder):
            draft = store.database.listFolders().first(where: { $0.id == folder.id })?.name ?? folder.name
        }
        isNameFocused = true
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !didSave else { return }
        saveError = nil
        let saved: Bool
        switch target {
        case .document(let document):
            store.libraryRenameDocument(id: document.id, newTitle: trimmed)
            saved = store.database.getDocument(id: document.id)?.title == trimmed
        case .studySet(let studySet):
            store.libraryRenameStudySet(id: studySet.id, newTitle: trimmed)
            saved = store.database.getStudySet(id: studySet.id)?.title == trimmed
        case .folder(let folder):
            guard store.database.listFolders().contains(where: { $0.id == folder.id }) else {
                saveError = "文件夹已不存在，名称草稿仍保留。"
                isNameFocused = true
                return
            }
            store.renameFolder(id: folder.id, newName: trimmed)
            saved = store.database.listFolders().contains(where: { $0.id == folder.id && $0.name == trimmed })
        }
        guard saved else {
            saveError = "未能保存名称，项目可能已被移除。请重试。"
            isNameFocused = true
            return
        }
        didSave = true
        dismiss()
    }
}

struct LibraryTagEditorSheet: View {
    @ObservedObject var store: MarginWorkspaceStore
    let target: TagTargetItem
    @Environment(\.dismiss) private var dismiss

    private enum Membership: Equatable {
        case unassigned
        case mixed
        case assigned

        var accessibilityValue: String {
            switch self {
            case .unassigned: return "未选中"
            case .mixed: return "部分项目已选中"
            case .assigned: return "已选中"
            }
        }
    }

    @State private var categoryNames: [String] = []
    @State private var baselineCounts: [String: Int] = [:]
    @State private var assignmentChanges: [String: Bool] = [:]
    @State private var loadedTargetCount = 0
    @State private var inputTag = ""
    @State private var draftTargetID: String?
    @State private var didSaveTags = false
    @State private var saveError: String?
    @FocusState private var isTagFocused: Bool

    private var palette: MarginThemePalette { store.palette }
    private var normalizedInputTag: String { MarginWorkspaceStore.normalizeSingleTag(inputTag) }

    private var targetItemCount: Int {
        switch target {
        case .batchDocuments(let ids), .batchStudySets(let ids): return ids.count
        case .document, .studySet: return 1
        }
    }

    private var hasLoadedTargets: Bool {
        targetItemCount > 0 && loadedTargetCount == targetItemCount && draftTargetID == target.id
    }

    private var canAppendInputTag: Bool {
        hasLoadedTargets && !didSaveTags && !normalizedInputTag.isEmpty
            && membership(for: normalizedInputTag) != .assigned
    }

    private var canSaveTags: Bool {
        hasLoadedTargets && !didSaveTags && (!assignmentChanges.isEmpty || canAppendInputTag)
    }

    var body: some View {
        let theme = MN4LibraryTheme(palette: palette)
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.libraryTag, size: 16, lineWidth: 1.55)
                    .foregroundStyle(palette.secondaryText.color)
                Text("编辑分类")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 0)
                if targetItemCount > 1 {
                    Text("\(targetItemCount) 个项目")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                }
            }

            if targetItemCount > 1 {
                Text("勾选或取消分类；横线表示仅部分项目属于该分类。")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if categoryNames.isEmpty {
                        Text("暂无分类，可在下方新建。")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(maxWidth: .infinity, minHeight: 88)
                    } else {
                        ForEach(categoryNames, id: \.self) { name in
                            categoryRow(name)
                        }
                    }
                }
                .padding(6)
            }
            .frame(minHeight: 112, maxHeight: 260)
            .background(palette.subtleSurface.color, in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control))
            .accessibilityIdentifier("library.categoryEditor.categories")

            HStack(spacing: MarginTokens.Spacing.sm) {
                TextField("新建分类", text: $inputTag)
                    .textFieldStyle(.plain)
                    .focused($isTagFocused)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .mn4DialogFieldSurface(palette: palette, isFocused: isTagFocused)
                    .onSubmit { appendInputTag() }
                    .accessibilityIdentifier("library.categoryEditor.newCategory")

                Button {
                    appendInputTag()
                } label: {
                    Text("添加")
                        .font(MarginTokens.Typography.toolbarItem())
                        .foregroundStyle(canAppendInputTag ? palette.accent.color : palette.mutedText.color)
                        .padding(.horizontal, MarginTokens.Spacing.md)
                        .frame(height: MarginTokens.libraryControlHeight)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(canAppendInputTag ? palette.sidebarSelectionPill.color : palette.subtleSurface.color)
                        )
                }
                .buttonStyle(.plain)
                .workspacePointingHand(canAppendInputTag)
                .disabled(!canAppendInputTag)
                .accessibilityIdentifier("library.categoryEditor.add")
            }

            if let saveError {
                Text(saveError)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.statusDanger.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            MN4DialogActionButtons(
                confirmTitle: "保存",
                theme: theme,
                isConfirmEnabled: canSaveTags,
                usesDefaultActionShortcut: !isTagFocused,
                onCancel: { dismiss() },
                onConfirm: { commitTags() }
            )
        }
        .mn4ModalSheetSurface(palette: palette, width: 416)
        .onAppear { loadDraftIfNeeded() }
        .onChange(of: target.id) { _, _ in loadDraftIfNeeded() }
        .onChange(of: inputTag) { _, _ in
            if hasLoadedTargets { saveError = nil }
        }
    }

    private func membership(for name: String) -> Membership {
        if let assigned = assignmentChanges[name] {
            return assigned ? .assigned : .unassigned
        }
        let count = baselineCounts[name, default: 0]
        guard count > 0 else { return .unassigned }
        return count == targetItemCount ? .assigned : .mixed
    }

    private func categoryRow(_ name: String) -> some View {
        let state = membership(for: name)
        return Button {
            setAssignment(state != .assigned, for: name)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(state == .assigned ? palette.accent.color : Color.clear)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(
                            state == .unassigned ? palette.cardBorder.color : palette.accent.color,
                            lineWidth: MarginTokens.Stroke.card
                        )
                    if state == .assigned {
                        MarginMN4Icon(.checkmark, size: 11, lineWidth: 1.6)
                            .foregroundStyle(palette.onAccentForeground.color)
                    } else if state == .mixed {
                        Rectangle()
                            .fill(palette.accent.color)
                            .frame(width: 9, height: 2)
                    }
                }
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)

                Text(name)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if state == .mixed {
                    Text("部分项目")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .workspacePointingHand(hasLoadedTargets && !didSaveTags)
        .disabled(!hasLoadedTargets || didSaveTags)
        .help(name)
        .accessibilityLabel("分类 \(name)")
        .accessibilityValue(state.accessibilityValue)
        .accessibilityIdentifier("library.categoryEditor.category.\(name)")
    }

    private func setAssignment(_ assigned: Bool, for name: String) {
        guard hasLoadedTargets, !didSaveTags else { return }
        let originalCount = baselineCounts[name, default: 0]
        let matchesBaseline = assigned
            ? originalCount == targetItemCount
            : originalCount == 0
        if matchesBaseline {
            assignmentChanges.removeValue(forKey: name)
        } else {
            assignmentChanges[name] = assigned
        }
        saveError = nil
    }

    private func loadDraftIfNeeded() {
        guard draftTargetID != target.id else { return }
        draftTargetID = target.id
        didSaveTags = false
        saveError = nil
        inputTag = ""
        categoryNames = []
        baselineCounts = [:]
        assignmentChanges = [:]
        loadedTargetCount = 0
        let database = store.database

        func documentTags(_ id: String) throws -> [String] {
            guard let document = database.getDocument(id: id), !document.isTrashed else {
                throw LibraryMetadataSaveError.missingDocument
            }
            return MarginWorkspaceStore.normalizeTagList(document.tags)
        }

        func studySetTags(_ id: String) throws -> [String] {
            guard let studySet = database.getStudySet(id: id), !studySet.isTrashed else {
                throw LibraryMetadataSaveError.missingStudySet
            }
            return MarginWorkspaceStore.normalizeTagList(studySet.tags)
        }

        do {
            let targetTags: [[String]]
            let knownTags: [[String]]
            switch target {
            case .document(let document):
                targetTags = [try documentTags(document.id)]
                knownTags = store.documents.filter { !$0.isTrashed }.map(\.tags)
            case .studySet(let studySet):
                targetTags = [try studySetTags(studySet.id)]
                knownTags = store.studySets.filter { !$0.isTrashed }.map(\.tags)
            case .batchDocuments(let ids):
                targetTags = try ids.sorted().map { try documentTags($0) }
                knownTags = store.documents.filter { !$0.isTrashed }.map(\.tags)
            case .batchStudySets(let ids):
                targetTags = try ids.sorted().map { try studySetTags($0) }
                knownTags = store.studySets.filter { !$0.isTrashed }.map(\.tags)
            }
            var counts: [String: Int] = [:]
            var names = Set(store.libraryCategories.map(\.name))
            for itemTags in targetTags {
                for name in Set(itemTags) {
                    counts[name, default: 0] += 1
                    names.insert(name)
                }
            }
            for itemTags in knownTags {
                names.formUnion(MarginWorkspaceStore.normalizeTagList(itemTags))
            }
            baselineCounts = counts
            categoryNames = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            loadedTargetCount = targetTags.count
        } catch {
            saveError = error.localizedDescription
        }
        isTagFocused = true
    }

    private func appendInputTag() {
        guard canAppendInputTag else { return }
        let name = normalizedInputTag
        if !categoryNames.contains(name) {
            categoryNames.append(name)
            categoryNames.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        setAssignment(true, for: name)
        inputTag = ""
        isTagFocused = true
    }

    private func commitTags() {
        guard canSaveTags else { return }
        var changes = assignmentChanges
        if !normalizedInputTag.isEmpty {
            changes[normalizedInputTag] = true
        }
        saveError = nil
        do {
            try LibraryCategoryAssignmentWriter.apply(changes, to: target, store: store)
            store.reloadAll()
            didSaveTags = true
            dismiss()
        } catch {
            store.reloadAll()
            saveError = "分类未能保存，草稿已保留。\(error.localizedDescription)"
            isTagFocused = true
        }
    }
}


@MainActor
struct LibraryCreateCategorySheet: View {
    @ObservedObject var store: MarginWorkspaceStore
    let parentName: String?
    var onCreated: (LibraryCategory) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saveError: String?
    @FocusState private var isNameFocused: Bool

    private var palette: MarginThemePalette { store.palette }
    private var cleanName: String { MarginWorkspaceStore.normalizeSingleTag(name) }

    var body: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.libraryTag, size: 18)
                    .foregroundStyle(palette.accent.color)
                Text(parentName == nil ? "新建分类" : "新建子分类")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
            }
            Text(parentName.map { "所属分类：\($0)" } ?? "分类根目录")
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
            TextField("分类名称", text: $name)
                .textFieldStyle(.plain)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .focused($isNameFocused)
                .mn4DialogFieldSurface(palette: palette, isFocused: isNameFocused)
                .onSubmit { createCategory() }
                .accessibilityIdentifier("library.category.create.name")
            if let saveError {
                Text(saveError)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.statusDanger.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            MN4DialogActionButtons(
                confirmTitle: "创建", theme: MN4LibraryTheme(palette: palette),
                isConfirmEnabled: !cleanName.isEmpty,
                onCancel: { dismiss() }, onConfirm: { createCategory() }
            )
        }
        .mn4ModalSheetSurface(palette: palette, width: 360)
        .onAppear { isNameFocused = true }
        .onChange(of: name) { _, _ in saveError = nil }
        .accessibilityIdentifier("library.category.create")
    }

    private func createCategory() {
        guard !cleanName.isEmpty else { return }
        do {
            let created = try store.libraryCreateCategory(name: cleanName, parentName: parentName)
            onCreated(created)
            dismiss()
        } catch {
            saveError = error.localizedDescription
            isNameFocused = true
        }
    }
}
