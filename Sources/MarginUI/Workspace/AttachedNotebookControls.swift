import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MarginCore
import ReviewEngine

struct AttachedNotebookControls: View {
    @ObservedObject var store: MarginWorkspaceStore
    let study: StudySet
    let document: MarginDocument
    @State private var isCreating = false
    @State private var pendingUnlink: AttachedPDFNotebook?

    private var pair: AttachedPDFNotebook? {
        study.attachedNotebook(forSource: document.id) ?? study.attachedNotebook(forNotebook: document.id)
    }

    var body: some View {
        Menu {
            if let pair {
                if store.attachedNotebookComparison == pair {
                    Button("关闭附属笔记本") { store.secondaryReferenceDocumentID = nil }
                } else {
                    Button("打开附属笔记本") { store.showAttachedNotebook(pair) }
                }
                Button("导出笔记本 PDF…") { exportNotebook(pair) }
                Divider()
                Button("解除附属关系…") { pendingUnlink = pair }
            } else {
                Button("新建附属笔记本") { createNotebook() }
                if let referenceID = store.secondaryReferenceDocumentID,
                   store.mountedDocuments.contains(where: { $0.id == referenceID && $0.format == .pdf }) {
                    Button("保存当前对照为附属笔记本") { bindComparison(referenceID) }
                }
            }
        } label: {
            if isCreating {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "book.closed")
                    .foregroundStyle(pair == nil ? store.palette.secondaryText.color : store.palette.primaryText.color)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 26)
        .disabled(isCreating)
        .accessibilityLabel("附属笔记本")
        .accessibilityIdentifier("study.docStrip.attachedNotebook")
        .help("附属笔记本")
        .confirmationDialog("解除附属关系", isPresented: Binding(
            get: { pendingUnlink != nil }, set: { if !$0 { pendingUnlink = nil } }
        ), titleVisibility: .visible, presenting: pendingUnlink) { pair in
            Button("解除并保留笔记本") { unlink(pair, trash: false) }
            Button("解除并移入回收站", role: .destructive) { unlink(pair, trash: true) }
            Button("取消", role: .cancel) {}
        }
    }

    private func createNotebook() {
        isCreating = true
        Task { @MainActor in
            defer { isCreating = false }
            do {
                let created = try await LibraryBlankNotebookCreator.createAttached(source: document, studySetID: study.id, store: store)
                if store.activeRoute == .studySet(studySetID: study.id), store.activeDocument?.id == document.id {
                    store.showAttachedNotebook(created)
                }
            } catch {
                store.showToast(error.localizedDescription)
            }
        }
    }

    private func bindComparison(_ referenceID: String) {
        guard let page = store.readerPageIndex(for: referenceID) else { return }
        let pair = AttachedPDFNotebook(sourceDocumentID: document.id, notebookDocumentID: referenceID,
                                       pageOffset: store.activePageIndex - page)
        do {
            try store.database.bindAttachedNotebook(pair, studySetID: study.id)
            store.reloadAll()
            store.showAttachedNotebook(pair)
        } catch {
            store.showToast(error.localizedDescription)
        }
    }

    private func unlink(_ pair: AttachedPDFNotebook, trash: Bool) {
        do {
            try store.database.unbindAttachedNotebook(pair, studySetID: study.id, trashNotebook: trash)
            if store.attachedNotebookComparison == pair { store.secondaryReferenceDocumentID = nil }
            store.reloadAll()
            store.showToast(trash ? "已解除附属关系并将笔记本移入回收站" : "已解除附属关系，笔记本已保留")
        } catch {
            store.showToast(error.localizedDescription)
        }
    }

    private func exportNotebook(_ pair: AttachedPDFNotebook) {
        guard let notebook = store.mountedDocuments.first(where: { $0.id == pair.notebookDocumentID }) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = notebook.title.replacingOccurrences(of: "/", with: "-") + ".pdf"
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            let database = store.database
            let studyID = study.id
            Task { @MainActor in
                do {
                    _ = try await Task.detached(priority: .userInitiated) {
                        try ExportCoordinator.exportWithReport(
                            format: .annotatedPDF, studySetID: studyID, destinationURL: destination, database: database,
                            options: .init(documentID: pair.notebookDocumentID, pdfOptions: .init(includeMarginColumn: false))
                        )
                    }.value
                    store.showToast("笔记本 PDF 已导出")
                } catch {
                    store.showToast(error.localizedDescription)
                }
            }
        }
    }
}
