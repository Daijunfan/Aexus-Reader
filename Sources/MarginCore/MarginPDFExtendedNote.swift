import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A writing area anchored on a source PDF page, independent of text selection.
public struct PDFExtendedNote: Identifiable, Codable, Hashable, Sendable {
    public enum Mode: String, CaseIterable, Codable, Sendable { case embedded, margin, collapsed }

    public struct Stroke: Identifiable, Codable, Hashable, Sendable {
        public var id: String
        /// Paper points measured from the top left of the note, independent of its display mode.
        public var points: [CodablePoint]
        public var colorIndex: Int
        public var width: Double

        public init(id: String = UUID().uuidString, points: [CodablePoint], colorIndex: Int = 0, width: Double = 2.5) {
            self.id = id
            self.points = points
            self.colorIndex = colorIndex
            self.width = width
        }
    }

    public var id: String
    public var documentID: String
    public var studySetID: String
    public var pageIndex: Int
    /// Unit fractions of the unrotated PDF media box, measured from its lower left.
    public var anchor: CodablePoint
    public var mode: Mode
    public var blocks: [CommentBlock]
    public var strokes: [Stroke]
    public var minimumHeight: Double
    public var sourceExcerptID: String?
    public var revision: Int

    public init(id: String = UUID().uuidString, documentID: String, studySetID: String = "", pageIndex: Int,
                anchor: CodablePoint, mode: Mode = .embedded, blocks: [CommentBlock] = [], strokes: [Stroke] = [],
                minimumHeight: Double = 96, revision: Int = 0, sourceExcerptID: String? = nil) {
        self.id = id
        self.documentID = documentID
        self.studySetID = studySetID
        self.pageIndex = pageIndex
        self.anchor = anchor
        self.mode = mode
        self.blocks = blocks
        self.strokes = strokes
        self.minimumHeight = minimumHeight
        self.sourceExcerptID = sourceExcerptID
        self.revision = revision
    }

    func validate(in db: MarginDatabase, archived: Bool = false) throws {
        guard let doc = db.getDocument(id: documentID), archived || !doc.isTrashed, doc.format == .pdf,
              (0..<doc.pageCount).contains(pageIndex) else { throw PDFExtendedNoteError.unavailableOwner }
        if !studySetID.isEmpty {
            guard let study = db.getStudySet(id: studySetID), archived || (!study.isTrashed && study.documentIDs.contains(documentID)) else {
                throw PDFExtendedNoteError.unavailableOwner
            }
        }
        if let sourceExcerptID {
            guard let source = db.getExcerpt(id: sourceExcerptID), source.documentID == documentID,
                  source.studySetID == studySetID, source.pageIndex == pageIndex else { throw PDFExtendedNoteError.unavailableOwner }
        }
        guard UUID(uuidString: id) != nil, revision >= 0, revision < Int.max,
              (0...1).contains(anchor.x), (0...1).contains(anchor.y), minimumHeight.isFinite, minimumHeight >= 0,
              Set(strokes.map(\.id)).count == strokes.count, Set(blocks.map(\.id)).count == blocks.count else {
            throw PDFExtendedNoteError.invalidContents
        }
        for stroke in strokes {
            guard !stroke.id.isEmpty, !stroke.points.isEmpty, (0...15).contains(stroke.colorIndex),
                  stroke.width.isFinite, stroke.width > 0,
                  stroke.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.x >= 0 && $0.y >= 0 }) else {
                throw PDFExtendedNoteError.invalidContents
            }
        }
        for block in blocks {
            guard !block.id.isEmpty, block.kind != .drawing,
                  block.kind != .image || block.imagePath?.isEmpty == false else { throw PDFExtendedNoteError.invalidContents }
        }
    }

    func archiveCopyID(_ number: Int) -> String {
        let key = "extended-note-import/\(id)/\(studySetID)/\(documentID)/\(number)"
        let bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])).uuidString
    }

    func matchesArchived(_ archived: Self) -> Bool {
        guard id == archived.id, documentID == archived.documentID, studySetID == archived.studySetID,
              blocks.count == archived.blocks.count else { return false }
        var copy = self
        copy.revision = archived.revision
        for i in blocks.indices {
            let block = archived.blocks[i]
            // Older package JSON dates have whole-second precision.
            if floor(copy.blocks[i].createdAt.timeIntervalSince1970) == floor(block.createdAt.timeIntervalSince1970) {
                copy.blocks[i].createdAt = block.createdAt
            }
            if block.kind == .image, let source = copy.blocks[i].imagePath, let restored = block.imagePath, source != restored {
                let sourceURL = URL(fileURLWithPath: source)
                let restoredURL = URL(fileURLWithPath: restored)
                if (try? sourceURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                   (try? restoredURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                   FileManager.default.contentsEqual(atPath: source, andPath: restored) {
                    copy.blocks[i].imagePath = restored
                }
            }
        }
        return copy == archived
    }

    /// Keep one managed copy even when the same image is added by multiple notes.
    public static func importImage(at url: URL, into mediaDirectory: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source), let ext = UTType(type as String)?.preferredFilenameExtension else {
            throw PDFExtendedNoteError.invalidImage
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        let target = mediaDirectory.appendingPathComponent("extended-\(digest).\(ext)")
        if !FileManager.default.fileExists(atPath: target.path) { try data.write(to: target, options: .atomic) }
        return target.path
    }
}

public enum PDFExtendedNoteError: LocalizedError {
    case unavailableOwner, invalidContents, conflict, invalidImage, missingSelection

    public var errorDescription: String? {
        switch self {
        case .unavailableOwner: return "扩展笔记对应的文档、学习集或页码不可用"
        case .invalidContents: return "扩展笔记的位置、书写范围或内容无效"
        case .conflict: return "扩展笔记已在另一处修改，请重新读取"
        case .invalidImage: return "所选文件不是可读取的图片"
        case .missingSelection: return "摘录缺少可定位的原页选区"
        }
    }
}

public struct PDFExtendedNoteUndoStep: Codable, Equatable, Sendable {
    public let id: String
    public let documentID: String
    public let studySetID: String
    public var previous: PDFExtendedNote?
    public let previousRevision: Int
    public var expectedRevision: Int
    var capture: PDFExtendedNoteCapture?

    public init(note: PDFExtendedNote, previous: PDFExtendedNote?, previousRevision: Int, expectedRevision: Int) {
        self.id = note.id
        self.documentID = note.documentID
        self.studySetID = note.studySetID
        self.previous = previous
        self.previousRevision = previousRevision
        self.expectedRevision = expectedRevision
    }

}

public extension MarginDatabase {
    /// Capture only this note's previous value. Other workspace edits do not read its paper or ink.
    func editPDFExtendedNoteWithHistory(_ note: PDFExtendedNote, deleting: Bool = false) throws
        -> (note: PDFExtendedNote, undo: PDFExtendedNoteUndoStep) {
        try inTransaction {
            let previous = try pdfExtendedNote(id: note.id)
            let result: PDFExtendedNote
            if deleting {
                try deletePDFExtendedNote(note)
                result = note
            } else {
                result = try savePDFExtendedNote(note)
            }
            let step = PDFExtendedNoteUndoStep(note: note, previous: previous, previousRevision: note.revision,
                                               expectedRevision: note.revision + 1)
            return (result, step)
        }
    }
}

public extension MarginWorkspaceStore {
    @discardableResult
    func savePDFExtendedNote(_ note: PDFExtendedNote, actionName: String = "编辑扩展笔记") throws -> PDFExtendedNote {
        try editPDFExtendedNote(note, deleting: false, actionName: actionName)
    }

    func deletePDFExtendedNote(_ note: PDFExtendedNote, actionName: String = "删除扩展笔记") throws {
        _ = try editPDFExtendedNote(note, deleting: true, actionName: actionName)
    }

    private func editPDFExtendedNote(_ note: PDFExtendedNote, deleting: Bool, actionName: String) throws -> PDFExtendedNote {
        switch activeRoute {
        case .studySet(let id) where id == note.studySetID: break
        case .documentReader(let id) where note.studySetID.isEmpty && note.documentID == id: break
        default: throw PDFExtendedNoteError.unavailableOwner
        }
        let result = try performMutation { try database.editPDFExtendedNoteWithHistory(note, deleting: deleting) }
        MarginUndoManager.shared.recordPDFExtendedNote(result.undo, in: self, actionName: actionName)
        updatePDFExtendedNote(id: note.id, value: deleting ? nil : result.note)
        return result.note
    }

    internal func updatePDFExtendedNote(id: String, value: PDFExtendedNote?) {
        var notes = pdfExtendedNotes.filter { $0.id != id }
        if let value {
            notes.append(value)
            notes.sort { ($0.pageIndex, $0.id) < ($1.pageIndex, $1.id) }
        }
        if pdfExtendedNotes != notes { pdfExtendedNotes = notes }
    }
}
