import SwiftUI
import UniformTypeIdentifiers
import MarginCore

struct ReaderPDFFoldControls: View {
    @ObservedObject var store: MarginWorkspaceStore
    let document: MarginDocument
    @State private var draft: Draft?
    @State private var exportTask: Task<Void, Never>?

    private struct Draft: Identifiable {
        let id: UUID
        let chapterID: String?
        var title: String
        var startPage: Int
        var endPage: Int
        var startPercent: Int
        var endPercent: Int

        init(fold: PDFReadingFold? = nil, page: Int) {
            let bands = fold?.bands.sorted { $0.pageIndex < $1.pageIndex } ?? []
            id = fold?.id ?? UUID()
            chapterID = fold?.chapterID
            title = fold?.title ?? ""
            startPage = (bands.first?.pageIndex ?? page) + 1
            endPage = (bands.last?.pageIndex ?? page) + 1
            startPercent = Int(((bands.first?.from ?? 0) * 100).rounded())
            endPercent = Int(((bands.last?.to ?? 1) * 100).rounded())
        }
    }

    var body: some View {
        Menu {
            Button("折叠本页") {
                let page = store.activePageIndex
                store.savePDFReadingFold(.init(title: "第 \(page + 1) 页", bands: [.init(pageIndex: page, from: 0, to: 1)]),
                                         for: document)
            }
            Button("输入折叠范围…") { draft = Draft(page: store.activePageIndex) }
            if let folds = document.pdfReadingFolds, !folds.isEmpty {
                Divider()
                if exportTask != nil {
                    Button("取消正在进行的导出") { exportTask?.cancel() }
                } else {
                    exportMenu(for: nil)
                }
                ForEach(folds) { fold in
                    Menu(fold.title) {
                        if store.previewedPDFReadingFolds.contains(fold.id) {
                            Button("恢复折叠") { store.previewedPDFReadingFolds.remove(fold.id) }
                        } else {
                            Button("展开预览并调整边界") {
                                store.previewedPDFReadingFolds.insert(fold.id)
                                if let page = fold.bands.map(\.pageIndex).min() {
                                    store.updateDocumentProgress(documentID: document.id, pageIndex: page)
                                }
                            }
                        }
                        Button("调整范围…") { draft = Draft(fold: fold, page: store.activePageIndex) }
                        exportMenu(for: fold)
                        Button("取消折叠") { store.removePDFReadingFolds([fold.id], for: document) }
                    }
                }
            }
        } label: {
            Image(systemName: "rectangle.compress.vertical")
                .font(.system(size: 12))
                .foregroundStyle(store.palette.secondaryText.color)
                .frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityIdentifier("reader.drawer.pdfFolds")
        .accessibilityLabel("书页折叠")
        .help("书页折叠")
        .sheet(item: $draft) { initial in
            Editor(store: store, document: document, value: initial)
        }
    }

    private func exportMenu(for fold: PDFReadingFold?) -> some View {
        Menu(fold == nil ? "导出折叠后的文档" : "导出此折叠区域") {
            Button("PDF…") { chooseExport(fold: fold, type: .pdf) }
            Button("PNG 长图…") { chooseExport(fold: fold, type: .png) }
        }
        .disabled(exportTask != nil || ReaderEngineBridgeRegistry.shared.exportPDFFold == nil)
    }

    private func chooseExport(fold: PDFReadingFold?, type: UTType) {
        guard NSApp?.activationPolicy() != .prohibited,
              let export = ReaderEngineBridgeRegistry.shared.exportPDFFold else { return }
        let studyID = store.isDocumentReaderVisible ? nil : store.activeStudySet?.id
        let documentID = document.id
        let database = store.database
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        let title = [document.title, fold?.title ?? "折叠版"].joined(separator: " · ")
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = title + "." + (type.preferredFilenameExtension ?? type.identifier)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let worker = Task.detached(priority: .userInitiated) { try export(documentID, studyID, fold?.id, url, database) }
            exportTask = Task { @MainActor in
                defer { exportTask = nil }
                do {
                    try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    store.showToast("已导出 \(url.lastPathComponent)")
                } catch is CancellationError {
                    store.showToast("已取消折叠导出")
                } catch {
                    store.showToast(error.localizedDescription)
                }
            }
        }
    }

    private struct Editor: View {
        @ObservedObject var store: MarginWorkspaceStore
        let document: MarginDocument
        @State var value: Draft
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            let first = value.startPage
            let last = value.endPage
            let from = value.startPercent
            let to = value.endPercent
            let isValid = first >= 1 && first <= last && last <= document.pageCount
                && (0..<100).contains(from) && (1...100).contains(to) && (first != last || from < to)
            VStack(alignment: .leading, spacing: 15) {
                Text("书页折叠范围").font(.system(size: 17, weight: .semibold))
                TextField("名称（可选）", text: $value.title)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                    GridRow {
                        Text("起始页")
                        Text("结束页")
                    }
                    GridRow {
                        TextField("起始页", value: $value.startPage, format: .number)
                        TextField("结束页", value: $value.endPage, format: .number)
                    }
                    GridRow {
                        Text("起始位置 (%)")
                        Text("结束位置 (%)")
                    }
                    GridRow {
                        TextField("起始位置百分比", value: $value.startPercent, format: .number)
                        TextField("结束位置百分比", value: $value.endPercent, format: .number)
                    }
                }
                .font(MarginTokens.Typography.cardBody)
                Text("位置从页顶计算，0% 是页顶，100% 是页底。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("折叠") {
                        guard isValid else { return }
                        let bands = (first...last).map { page in
                            PDFReadingFold.Band(pageIndex: page - 1, from: page == first ? Double(from) / 100 : 0,
                                                to: page == last ? Double(to) / 100 : 1)
                        }
                        let text = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let label = first == last ? "第 \(first) 页" : "第 \(first)–\(last) 页"
                        store.savePDFReadingFold(.init(id: value.id, title: text.isEmpty ? label : text,
                                                       chapterID: value.chapterID, bands: bands), for: document)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
                }
            }
            .padding(22)
            .frame(width: 340)
        }
    }
}
