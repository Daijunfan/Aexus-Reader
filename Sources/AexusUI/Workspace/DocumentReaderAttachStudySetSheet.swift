import Foundation
import SwiftUI
import AexusCore

/// An explicit transition from document reading into a chosen learning workspace.
@MainActor
struct DocumentReaderAttachStudySetSheet: View {
    @ObservedObject var store: AexusWorkspaceStore
    let document: AexusDocument

    @Environment(\.dismiss) private var dismiss
    @State private var destination: Destination = .existing
    @State private var selectedStudySetID: String?
    @State private var searchText = ""
    @State private var newStudySetTitle: String
    @State private var createdStudySetID: String?
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var didSave = false
    @FocusState private var focusedField: Field?

    private enum Destination {
        case existing
        case newStudySet
    }

    private enum Field: Hashable {
        case search
        case name
    }

    init(store: AexusWorkspaceStore, document: AexusDocument) {
        self.store = store
        self.document = document
        _newStudySetTitle = State(initialValue: document.title)
    }

    /// Presents the production sheet with only its initial local choice changed.
    static func snapshotView(
        store: AexusWorkspaceStore,
        document: AexusDocument,
        createsNewStudySet: Bool = false
    ) -> DocumentReaderAttachStudySetSheet {
        var view = Self(store: store, document: document)
        view._destination = State(initialValue: createsNewStudySet ? .newStudySet : .existing)
        return view
    }

    private var palette: AexusThemePalette { store.palette }

    private var currentDocument: AexusDocument? {
        store.documents.first { $0.id == document.id }
            ?? store.mountedDocuments.first { $0.id == document.id }
    }

    private var isDocumentAvailable: Bool {
        currentDocument.map { !$0.isTrashed } ?? false
    }

    private var availableStudySets: [StudySet] {
        store.studySets.filter { !$0.isTrashed }
    }

    private var visibleStudySets: [StudySet] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return availableStudySets }
        return availableStudySets.filter { studySet in
            studySet.title.localizedStandardContains(query)
                || studySet.tags.contains { $0.localizedStandardContains(query) }
        }
    }

    private var selectedStudySet: StudySet? {
        availableStudySets.first { $0.id == selectedStudySetID }
    }

    private var confirmTitle: String {
        switch destination {
        case .existing:
            return selectedStudySet?.documentIDs.contains(document.id) == true
                ? "打开学习集" : "加入并打开"
        case .newStudySet:
            return createdStudySetID == nil ? "创建并打开" : "打开学习集"
        }
    }

    private var canConfirm: Bool {
        guard isDocumentAvailable, !isSaving, !didSave else { return false }
        switch destination {
        case .existing:
            return selectedStudySet != nil
        case .newStudySet:
            return createdStudySetID != nil
                || !newStudySetTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.lg) {
            heading

            HStack(spacing: AexusTokens.Spacing.xs) {
                LibrarySheetSelectionPill(
                    title: "已有学习集",
                    isSelected: destination == .existing,
                    palette: palette,
                    expands: true,
                    height: 30
                ) { selectDestination(.existing) }

                LibrarySheetSelectionPill(
                    title: "新建学习集",
                    isSelected: destination == .newStudySet,
                    palette: palette,
                    expands: true,
                    height: 30
                ) { selectDestination(.newStudySet) }
            }
            .disabled(isSaving || didSave)

            if destination == .existing {
                existingStudySets
            } else {
                newStudySet
            }

            if !isDocumentAvailable {
                validationText("文档已删除或移入废纸篓，无法加入学习集")
            } else if let errorMessage {
                validationText(errorMessage)
            } else if destination == .existing,
                      selectedStudySetID != nil, selectedStudySet == nil {
                validationText("所选学习集已不可用，请重新选择")
            }

            ReaderDialogActionButtons(
                confirmTitle: confirmTitle,
                theme: ReaderLibraryTheme(palette: palette),
                isConfirmEnabled: canConfirm,
                usesDefaultActionShortcut: focusedField == nil,
                onCancel: { dismiss() },
                onConfirm: confirm
            )
        }
        .readerModalSheetSurface(palette: palette, width: 456)
        .accessibilityIdentifier("document-reader-attach-study-set")
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.sm) {
            HStack(spacing: AexusTokens.Spacing.sm) {
                ReaderIcon(.libraryStudySets, size: 18, lineWidth: 1.6)
                    .foregroundStyle(palette.secondaryText.color)
                Text("加入学习集")
                    .font(AexusTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
            }
            HStack(spacing: AexusTokens.Spacing.xs) {
                ReaderIcon(.libraryDocuments, size: 14, lineWidth: 1.5)
                    .foregroundStyle(palette.mutedText.color)
                Text((currentDocument ?? document).title)
                    .font(AexusTokens.Typography.cardBody)
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(2)
            }
        }
    }

    private var existingStudySets: some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.sm) {
            HStack(spacing: AexusTokens.Spacing.xs) {
                ReaderIcon(.search, size: 14, lineWidth: 1.55)
                    .foregroundStyle(focusedField == .search ? palette.accent.color : palette.mutedText.color)
                TextField("搜索学习集名称或标签", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(AexusTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .focused($focusedField, equals: .search)
                    .onSubmit { focusedField = nil }
            }
            .readerDialogFieldSurface(palette: palette, isFocused: focusedField == .search)

            ScrollView {
                LazyVStack(spacing: 0) {
                    if visibleStudySets.isEmpty {
                        Text(availableStudySets.isEmpty
                             ? "暂无学习集，可选择「新建学习集」"
                             : "没有匹配的学习集，请更换名称或标签")
                            .font(AexusTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                            .multilineTextAlignment(.center)
                            .padding(AexusTokens.Spacing.xxl)
                            .frame(maxWidth: .infinity)
                    } else {
                        ForEach(visibleStudySets) { studySet in
                            studySetRow(studySet)
                        }
                    }
                }
            }
            .frame(height: 204)
            .readerDialogInsetSurface(palette: palette)

            Text(selectedStudySet?.documentIDs.contains(document.id) == true
                 ? "此文档已关联，可直接打开所选学习集。"
                 : "选择学习集后，加入此文档并打开学习模式。")
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(palette.mutedText.color)
        }
        .disabled(isSaving || didSave)
    }

    private func studySetRow(_ studySet: StudySet) -> some View {
        let isSelected = selectedStudySetID == studySet.id
        let isAttached = studySet.documentIDs.contains(document.id)
        return Button {
            selectedStudySetID = studySet.id
            errorMessage = nil
            focusedField = nil
        } label: {
            HStack(spacing: AexusTokens.Spacing.sm) {
                ReaderIcon(
                    isSelected ? .selectionCircleOn : .selectionCircleOff,
                    size: 16,
                    lineWidth: 1.55
                )
                .foregroundStyle(isSelected ? palette.selectionCheckBlue.color : palette.mutedText.color)
                ReaderIcon(.libraryStudySets, size: 18, lineWidth: 1.55)
                    .foregroundStyle(palette.secondaryText.color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(studySet.title)
                        .font(AexusTokens.Typography.shelfItemTitle)
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)
                    Text("\(studySet.documentIDs.count) 份文档")
                        .font(AexusTokens.Typography.shelfItemMeta)
                        .foregroundStyle(palette.mutedText.color)
                }
                Spacer(minLength: AexusTokens.Spacing.xs)
                if isAttached {
                    Text("已关联")
                        .font(AexusTokens.Typography.caption)
                        .foregroundStyle(palette.accent.color)
                }
            }
            .padding(.horizontal, AexusTokens.Spacing.md)
            .frame(height: 52)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? palette.sidebarSelectionPill.withOpacity(0.65).color : Color.clear)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.divider.withOpacity(0.55).color)
                    .frame(height: AexusTokens.Stroke.hairline)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .workspacePointingHand()
        .help(studySet.title)
        .accessibilityLabel(studySet.title)
        .accessibilityValue(isSelected ? "已选择" : "未选择")
    }

    private var newStudySet: some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.sm) {
            Text("学习集名称")
                .font(AexusTokens.Typography.sectionHeader)
                .foregroundStyle(palette.mutedText.color)
            TextField("输入学习集名称", text: $newStudySetTitle)
                .textFieldStyle(.plain)
                .font(AexusTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .focused($focusedField, equals: .name)
                .readerDialogFieldSurface(palette: palette, isFocused: focusedField == .name)
                .onSubmit { confirm() }
                .disabled(createdStudySetID != nil)
            Text("创建后将此文档加入学习集，并打开文档与脑图工作区。")
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(palette.mutedText.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(isSaving || didSave)
    }

    private func validationText(_ message: String) -> some View {
        Text(message)
            .font(AexusTokens.Typography.caption)
            .foregroundStyle(palette.statusDanger.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func selectDestination(_ selected: Destination) {
        destination = selected
        errorMessage = nil
        focusedField = selected == .existing ? .search : .name
    }

    private func confirm() {
        guard canConfirm else { return }
        guard let current = store.database.getDocument(id: document.id), !current.isTrashed else {
            errorMessage = "文档已删除或移入废纸篓，无法加入学习集"
            return
        }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        let targetID: String
        switch destination {
        case .existing:
            guard let selectedStudySetID,
                  let target = store.database.getStudySet(id: selectedStudySetID),
                  !target.isTrashed else {
                errorMessage = "学习集已删除或移入废纸篓，请重新选择"
                return
            }
            targetID = target.id
            store.addDocumentToStudySet(
                documentID: current.id, studySetID: targetID, openStudySet: true
            )
        case .newStudySet:
            if let createdStudySetID {
                targetID = createdStudySetID
                store.addDocumentToStudySet(
                    documentID: current.id, studySetID: targetID, openStudySet: true
                )
            } else {
                let title = newStudySetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                let folderID = current.folderID.flatMap { id in
                    store.folders.contains { $0.id == id } ? id : nil
                }
                let created = store.createStudySet(
                    title: title,
                    documentIDs: [current.id],
                    folderID: folderID,
                    openImmediately: true
                )
                guard let persisted = store.database.getStudySet(id: created.id), !persisted.isTrashed else {
                    errorMessage = "创建学习集失败，请重试"
                    return
                }
                createdStudySetID = persisted.id
                targetID = persisted.id
            }
        }

        guard let saved = store.database.getStudySet(id: targetID),
              !saved.isTrashed, saved.documentIDs.contains(current.id) else {
            errorMessage = "未能加入学习集，请重试"
            return
        }
        guard store.activeRoute == .studySet(studySetID: targetID) else {
            errorMessage = "文档已加入学习集，打开失败，请重试"
            return
        }
        didSave = true
        dismiss()
    }
}
