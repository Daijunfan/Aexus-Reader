import Foundation

public struct PDFReadingFold: Codable, Hashable, Identifiable, Sendable {
    public struct Band: Codable, Hashable, Sendable {
        public static let minimumLength = 0.005
        public var pageIndex: Int
        /// Fractions measured from the top of the rotated source page.
        public let from: Double
        public let to: Double

        public init(pageIndex: Int, from: Double, to: Double) {
            self.pageIndex = pageIndex
            self.from = from
            self.to = to
        }
    }

    public let id: UUID
    public let title: String
    public let chapterID: String?
    public var bands: [Band]

    public init(id: UUID = UUID(), title: String, chapterID: String? = nil, bands: [Band]) {
        self.id = id
        self.title = title
        self.chapterID = chapterID
        self.bands = bands
    }
}

public enum PDFReadingFoldChange: Sendable {
    case save(PDFReadingFold)
    case remove(Set<UUID>)
}

public enum PDFReadingFoldError: LocalizedError {
    case unavailableDocument
    case invalidRange
    case changedFold

    public var errorDescription: String? {
        switch self {
        case .unavailableDocument: return "无法访问要折叠的 PDF"
        case .invalidRange: return "折叠范围不在文档内或过短"
        case .changedFold: return "折叠范围已在另一处修改，请重新调整"
        }
    }
}

public extension MarginDatabase {
    @discardableResult
    func changePDFReadingFolds(documentID: String, expectedFilePath: String? = nil,
                               change: PDFReadingFoldChange, replacing previous: PDFReadingFold? = nil) throws -> MarginDocument {
        try inTransaction {
            guard var document = getDocument(id: documentID), !document.isTrashed, document.format == .pdf,
                  expectedFilePath == nil || document.filePath == expectedFilePath else {
                throw PDFReadingFoldError.unavailableDocument
            }
            var folds = document.pdfReadingFolds ?? []
            if let previous, !folds.contains(previous) { throw PDFReadingFoldError.changedFold }
            switch change {
            case .save(let fold):
                guard !fold.bands.isEmpty, fold.bands.allSatisfy({ $0.pageIndex >= 0 && $0.pageIndex < document.pageCount
                    && $0.from >= 0 && $0.to <= 1 && $0.to - $0.from >= PDFReadingFold.Band.minimumLength }) else {
                    throw PDFReadingFoldError.invalidRange
                }
                folds.removeAll { $0.id == fold.id || (fold.chapterID != nil && $0.chapterID == fold.chapterID) }
                folds.append(fold)
            case .remove(let ids):
                folds.removeAll { ids.contains($0.id) }
            }
            if folds != (document.pdfReadingFolds ?? []) {
                document.pdfReadingFolds = folds.isEmpty ? nil : folds
                try upsertDocument(document)
            }
            return document
        }
    }
}

public extension MarginWorkspaceStore {
    func savePDFReadingFold(_ fold: PDFReadingFold, for document: MarginDocument) {
        editPDFReadingFolds(for: document, change: .save(fold))
    }

    /// A border drag edits an expanded fold. Keep it expanded so its other border remains editable.
    func resizePDFReadingFold(_ previous: PDFReadingFold, to bands: [PDFReadingFold.Band], for document: MarginDocument) {
        var updated = previous
        updated.bands = bands
        editPDFReadingFolds(for: document, change: .save(updated), replacing: previous)
    }

    func removePDFReadingFolds(_ ids: Set<UUID>, for document: MarginDocument) {
        editPDFReadingFolds(for: document, change: .remove(ids))
    }

    private func editPDFReadingFolds(for document: MarginDocument, change: PDFReadingFoldChange, replacing previous: PDFReadingFold? = nil) {
        do {
            try database.changePDFReadingFolds(documentID: document.id, expectedFilePath: document.filePath, change: change, replacing: previous)
            switch change {
            case .save(let fold):
                if previous == nil { previewedPDFReadingFolds.remove(fold.id) }
            case .remove(let ids): previewedPDFReadingFolds.subtract(ids)
            }
            reloadAll()
        } catch {
            if case PDFReadingFoldError.changedFold = error { reloadAll() }
            showToast("书页折叠保存失败：\(error.localizedDescription)")
        }
    }
}
