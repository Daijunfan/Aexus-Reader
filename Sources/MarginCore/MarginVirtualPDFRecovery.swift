import Foundation
import PDFKit

public extension MarginVirtualPDFService {
    /// A document-local recovery and each eligible study have separate subscriptions.
    /// The occurrence itself stays independent until the user asks to recover it.
    func recoverableSourceNoteIDs(in document: MarginDocument, studySetID: String? = nil) throws -> Set<UUID> {
        try database.withReadSnapshot {
            guard let current = database.getDocument(id: document.id), !current.isTrashed,
                  let layout = current.virtualPDF else { return [] }
            let study = try recoveryStudy(studySetID, target: current.id)
            let subscriptions = try recoveredOwners(of: current.id)
            return Set(layout.pages.compactMap { page in
                guard page.documentID != current.id, page.sourceSelection == nil || page.recoveredSourceNotes == true else { return nil }
                return missingOwners(for: page, study: study, subscriptions: subscriptions).isEmpty ? nil : page.id
            })
        }
    }

    /// Adopt a source-data policy without rebuilding the PDF, changing its order or
    /// touching any existing local annotation. Repeating a completed policy is a no-op.
    @discardableResult
    func recoverSourceNotes(in document: MarginDocument, occurrenceIDs: Set<UUID>, kind: VirtualPDFSelection.Kind = .contents,
                            rects: [CodableRect] = [], excerptIDs: [String] = [], studySetID: String? = nil) throws -> MarginDocument {
        guard !occurrenceIDs.isEmpty, let requested = document.virtualPDF else { throw MarginVirtualPDFError.invalidOrder }
        let mode: VirtualPDFSelection.Kind = kind == .pages ? .contents : kind
        guard mode == .selection || (rects.isEmpty && excerptIDs.isEmpty) else { throw MarginVirtualPDFError.recoveryPolicyChanged }
        let windows = try MarginDatabase.validVirtualRects(rects)
        let ids = Set(excerptIDs)
        guard !ids.contains("") else { throw MarginVirtualPDFError.invalidOrder }

        return try database.inTransaction {
            guard var current = database.getDocument(id: document.id), !current.isTrashed, current.format == .pdf,
                  current.filePath == document.filePath, var layout = current.virtualPDF,
                  requested.pages.count == layout.pages.count,
                  zip(requested.pages, layout.pages).allSatisfy({ old, now in
                      old.id == now.id && old.documentID == now.documentID && old.pageIndex == now.pageIndex
                  }) else { throw MarginVirtualPDFError.sourceChanged }

            let indices = layout.pages.indices.filter { occurrenceIDs.contains(layout.pages[$0].id) }
            guard indices.count == occurrenceIDs.count else { throw MarginVirtualPDFError.invalidOrder }
            let study = try recoveryStudy(studySetID, target: current.id)
            let subscriptions = try recoveredOwners(of: current.id)
            var work: [Int] = []
            var owners: [UUID: Set<String>] = [:]

            // Validate the entire selection before copying anything, including cases
            // where another process already recovered one of the selected pages.
            for index in indices {
                let page = layout.pages[index]
                guard page.documentID != current.id, page.sourceSelection == nil || page.recoveredSourceNotes == true else {
                    throw MarginVirtualPDFError.notLegacyOccurrence
                }
                if let previous = page.sourceSelection {
                    guard previous.kind == mode, Set(previous.rects) == Set(windows), Set(previous.excerptIDs) == ids else {
                        throw MarginVirtualPDFError.recoveryPolicyChanged
                    }
                } else {
                    let source = VirtualPDFSelection(documentID: page.documentID, firstPage: page.pageIndex, kind: mode,
                                                     rects: windows, excerptIDs: ids.sorted())
                    layout.pages[index] = page.recording(source, recovered: true)
                }
                let pending = missingOwners(for: page, study: study, subscriptions: subscriptions)
                if !pending.isEmpty {
                    work.append(index)
                    owners[page.id] = pending
                }
            }
            let metadataChanged = current.virtualPDF != layout
            if work.isEmpty && !metadataChanged { return current }

            // A legacy layout recorded the physical source, not a selection in an
            // intermediate virtual document. Read only these original page headers.
            var pdfs: [String: PDFDocument] = [:]
            var geometry = Array(repeating: VirtualPDFRecordGeometry(media: .zero, rotation: 0), count: layout.pages.count)
            for index in work {
                let ref = layout.pages[index]
                if pdfs[ref.documentID] == nil {
                    guard let original = database.getDocument(id: ref.documentID), !original.isTrashed, original.format == .pdf,
                          let pdf = PDFDocument(url: URL(fileURLWithPath: original.virtualPDF?.basePDFPath ?? original.filePath)),
                          !pdf.isLocked else { throw MarginVirtualPDFError.unavailableSource(ref.documentID) }
                    pdfs[ref.documentID] = pdf
                }
                guard let pdf = pdfs[ref.documentID], (0..<pdf.pageCount).contains(ref.pageIndex),
                      let page = pdf.page(at: ref.pageIndex) else { throw MarginVirtualPDFError.invalidPage(ref.documentID, ref.pageIndex) }
                geometry[index] = .init(media: page.bounds(for: .mediaBox), rotation: page.rotation)
            }
            current.virtualPDF = layout
            if metadataChanged { try database.upsertDocument(current) }
            if work.isEmpty { return current }
            return try database.inheritVirtualPDFRecords(in: current, pages: layout.pages, newIndices: work,
                                                        geometry: geometry, creating: false, studySetID: study?.id,
                                                        recoveryOwners: owners)
        }
    }

    private func recoveryStudy(_ id: String?, target: String) throws -> StudySet? {
        guard let id, !id.isEmpty else { return nil }
        guard let study = database.getStudySet(id: id), !study.isTrashed, study.documentIDs.contains(target) else {
            throw MarginVirtualPDFError.unavailableSource(id)
        }
        return study
    }

    private func recoveredOwners(of documentID: String) throws -> [UUID: Set<String>] {
        var owners: [UUID: Set<String>] = [:]
        for row in try database.virtualExcerptSQL("SELECT occurrence_id, study_set_id FROM virtual_excerpt_pages WHERE destination_doc=?", [documentID]) {
            if let id = UUID(uuidString: row[0]) { owners[id, default: []].insert(row[1]) }
        }
        return owners
    }

    private func missingOwners(for page: VirtualPDFPage, study: StudySet?, subscriptions: [UUID: Set<String>]) -> Set<String> {
        var owners: Set<String> = [""]
        if let study, study.documentIDs.contains(page.documentID) { owners.insert(study.id) }
        return owners.subtracting(subscriptions[page.id] ?? [])
    }
}
