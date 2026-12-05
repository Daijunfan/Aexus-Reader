import Foundation
import MarginCore
import ReaderEngine

/// Populates only the isolated snapshot database with real annotation records.
/// Production annotation navigation and thumbnail rendering consume these records.
@MainActor
enum HeadlessAnnotationFixture {
    static func prepare(in store: MarginWorkspaceStore) throws {
        guard let document = store.activeDocument,
              let ownerID = store.readerAnnotationStudySetID else { return }
        guard !store.annotations.contains(where: { $0.documentID == document.id }) else { return }
        let ink = PageAnnotation(
            studySetID: ownerID, documentID: document.id, pageIndex: 0, kind: .inkPen,
            points: [CodablePoint(x: 78, y: 600), CodablePoint(x: 105, y: 618),
                     CodablePoint(x: 145, y: 606), CodablePoint(x: 178, y: 624)],
            rect: CodableRect(x: 78, y: 600, width: 100, height: 24),
            colorIndex: 2, lineWidth: 2.4, opacity: 0.94
        )
        let box = PageAnnotation(
            studySetID: ownerID, documentID: document.id,
            pageIndex: min(1, max(0, document.pageCount - 1)), kind: .rect,
            rect: CodableRect(x: 72, y: 240, width: 260, height: 72),
            colorIndex: 4, lineWidth: 2, opacity: 0.92
        )
        try store.database.upsertAnnotation(ink)
        try store.database.upsertAnnotation(box)
        if let study = store.activeStudySet, !store.isDocumentReaderVisible {
            store.reloadActiveStudySetContents(for: study)
        } else {
            store.reloadActiveDocumentContents()
        }
    }
}
