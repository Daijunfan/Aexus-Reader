import Foundation
import MarginCore

enum MarginCLIExtendedNotes {
    static func run(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        let usage = "Usage: aexus-margin doc note list|add|from-excerpt|get|update|remove|block-add|block-update|block-remove|stroke-add|stroke-remove|export <document> [<note-id> [<item-id>]] [--studyset <id>]"
        guard let action = cmd.positional(2)?.lowercased(), let docKey = cmd.positional(3) else { throw MarginCLIError.usage(usage) }
        guard let doc = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: docKey, in: db), doc.format == .pdf, !doc.isTrashed else {
            throw MarginCLIError.notFound("Available PDF '\(docKey)' not found.")
        }
        let studyID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db) ?? ""
        if !studyID.isEmpty, db.getStudySet(id: studyID)?.documentIDs.contains(doc.id) != true {
            throw MarginCLIError.invalidInput("The selected study does not contain this PDF.")
        }

        switch action {
        case "export":
            guard cmd.positionals.count == 4 else { throw MarginCLIError.usage(usage) }
            try MarginCLICommandsDocAndExcerpt.exportPDFFold(cmd: cmd, db: db, fmt: fmt)
            return
        case "from-excerpt":
            guard cmd.positionals.count == 5, let key = cmd.positional(4) else { throw MarginCLIError.usage(usage) }
            let exact = db.getExcerpt(id: key)
            let match = exact ?? MarginCLICommandsDocAndExcerpt.uniqueRecord(
                matching: key, in: db.listExcerpts(studySetID: studyID, documentID: doc.id), id: { $0.id })
            guard let excerpt = match, excerpt.studySetID == studyID, excerpt.documentID == doc.id else {
                throw MarginCLIError.notFound("Choose an excerpt from this PDF and scope.")
            }
            let mode = cmd.flag("mode").flatMap(PDFExtendedNote.Mode.init(rawValue:))
            if cmd.containsOption("mode"), mode == nil { throw MarginCLIError.usage("--mode must be embedded, margin or collapsed.") }
            let revision = cmd.intFlag("if-revision")
            if cmd.containsOption("if-revision"), revision == nil { throw MarginCLIError.usage("--if-revision requires an integer.") }
            let initialText = try cmd.resolveText(allowPipedStdin: true)
            let result = try MarginCLIUndoCommand.extendPDFExcerpt(excerpt, mode: mode, text: initialText,
                                                                  expectedRevision: revision, in: db)
            if result.created { MarginCLISyncBridge.notifyReload(db: db, cmd: cmd) }
            let note = result.note
            try fmt.emitObject(note, quietId: note.id, title: "Excerpt Paper",
                               fields: [("ID", note.id), ("Excerpt", excerpt.id), ("Page", String(note.pageIndex + 1)),
                                        ("Mode", note.mode.rawValue), ("Revision", String(note.revision))])
            return
        case "list":
            guard cmd.positionals.count == 4 else { throw MarginCLIError.usage(usage) }
            var rows = try db.listPDFExtendedNotes(documentID: doc.id, studySetID: studyID)
            if cmd.containsOption("page") {
                guard let page = cmd.intFlag("page"), (0..<doc.pageCount).contains(page) else {
                    throw MarginCLIError.invalidInput("--page must be a valid zero-based page index.")
                }
                rows = rows.filter { $0.pageIndex == page }
            }
            try fmt.emitList(rows, quietIds: rows.map(\.id), headers: ["ID", "PAGE", "MODE", "BLOCKS", "STROKES", "REV"],
                             rows: rows.map { [$0.id, String($0.pageIndex + 1), $0.mode.rawValue, String($0.blocks.count),
                                               String($0.strokes.count), String($0.revision)] }, emptyMessage: "No extended notes.")
            return
        case "add", "get", "update", "remove", "block-add", "block-update", "block-remove", "stroke-add", "stroke-remove":
            break
        default: throw MarginCLIError.usage(usage)
        }

        var note: PDFExtendedNote
        if action == "add" {
            guard cmd.positionals.count == 4, let page = cmd.intFlag("page") else {
                throw MarginCLIError.usage("Specify a zero-based --page. Use --x and --y to choose a location.")
            }
            note = PDFExtendedNote(documentID: doc.id, studySetID: studyID, pageIndex: page, anchor: .init(x: 0.5, y: 0.5), mode: try PDFExtendedNote.defaultMode(in: db))
        } else {
            let itemAction = ["block-update", "block-remove", "stroke-remove"].contains(action)
            guard cmd.positionals.count == (itemAction ? 6 : 5), let id = cmd.positional(4) else { throw MarginCLIError.usage(usage) }
            guard let stored = try db.pdfExtendedNote(id: id), stored.documentID == doc.id, stored.studySetID == studyID else {
                throw MarginCLIError.notFound("Extended note '\(id)' not found in this document and scope.")
            }
            note = stored
        }
        if cmd.containsOption("if-revision") {
            guard let revision = cmd.intFlag("if-revision") else { throw MarginCLIError.usage("--if-revision requires an integer.") }
            guard revision == note.revision else { throw MarginCLIError.invalidInput("Extended note changed. Current revision is \(note.revision).") }
        }
        let previous = note
        switch action {
        case "get": break
        case "remove":
            try MarginCLIUndoCommand.deletePDFExtendedNote(note, in: db)
        case "add", "update":
            if cmd.containsOption("page") {
                guard let page = cmd.intFlag("page") else { throw MarginCLIError.usage("--page requires an integer.") }
                note.pageIndex = page
            }
            if let x = try number(cmd, "x") { note.anchor.x = x }
            if let y = try number(cmd, "y") { note.anchor.y = y }
            if let h = try number(cmd, "height") { note.minimumHeight = h }
            if cmd.containsOption("mode") {
                guard let mode = cmd.flag("mode").flatMap(PDFExtendedNote.Mode.init(rawValue:)) else {
                    throw MarginCLIError.usage("--mode must be embedded, margin or collapsed.")
                }
                note.mode = mode
            }
            if let content = try cmd.resolveText() {
                if let first = note.blocks.firstIndex(where: { $0.kind == .plainText }) {
                    note.blocks[first].content = content
                } else {
                    note.blocks.insert(CommentBlock(kind: .plainText, content: content), at: 0)
                }
            }
        case "block-add":
            note.blocks.append(try block(cmd: cmd, db: db))
        case "block-update", "block-remove":
            guard let index = note.blocks.firstIndex(where: { $0.id == cmd.positional(5) }) else {
                throw MarginCLIError.notFound("Note block not found.")
            }
            if action == "block-update" { note.blocks[index] = try block(cmd: cmd, db: db, existing: note.blocks[index]) }
            else { note.blocks.remove(at: index) }
        case "stroke-add":
            guard let raw = cmd.flag("points"), !raw.isEmpty else {
                throw MarginCLIError.usage("Use --points \"x,y x,y …\" in local paper coordinates.")
            }
            let points = try raw.split(whereSeparator: { $0.isWhitespace || $0 == ";" }).map { token -> CodablePoint in
                let pair = token.split(separator: ",", omittingEmptySubsequences: false)
                guard pair.count == 2, let x = Double(pair[0]), let y = Double(pair[1]) else {
                    throw MarginCLIError.usage("Invalid stroke point '\(token)'.")
                }
                return .init(x: x, y: y)
            }
            let color: Int
            if cmd.containsOption("color") {
                guard let parsed = cmd.flag("color").flatMap(MarginCLISyncBridge.parseColorIndex) else {
                    throw MarginCLIError.invalidInput("Unknown stroke color.")
                }
                color = parsed
            } else { color = 0 }
            note.strokes.append(.init(points: points, colorIndex: color, width: try number(cmd, "width") ?? 2.5))
        case "stroke-remove":
            guard let index = note.strokes.firstIndex(where: { $0.id == cmd.positional(5) }) else {
                throw MarginCLIError.notFound("Note stroke not found.")
            }
            note.strokes.remove(at: index)
        default: throw MarginCLIError.usage(usage)
        }
        let saving = action == "add" || note != previous
        if saving {
            note = try MarginCLIUndoCommand.savePDFExtendedNote(note, in: db,
                                actionName: action == "add" ? "插入扩展笔记" : "编辑扩展笔记")
        }
        if saving || action == "remove" { MarginCLISyncBridge.notifyReload(db: db, cmd: cmd) }
        try fmt.emitObject(note, quietId: note.id, title: action == "remove" ? "Removed Extended Note" : "Extended Note",
                           fields: [("ID", note.id), ("Document", doc.title), ("Page", String(note.pageIndex + 1)),
                                    ("Mode", note.mode.rawValue), ("Revision", String(note.revision))])
    }

    private static func number(_ cmd: MarginCLIParsedCommand, _ name: String) throws -> Double? {
        guard cmd.containsOption(name) else { return nil }
        guard let value = cmd.doubleFlag(name), value.isFinite else { throw MarginCLIError.usage("--\(name) requires a finite number.") }
        return value
    }

    private static func block(cmd: MarginCLIParsedCommand, db: MarginDatabase, existing: CommentBlock? = nil) throws -> CommentBlock {
        let raw = cmd.flag("kind") ?? (cmd.containsOption("image") ? "image" : existing?.kind.rawValue ?? "text")
        guard let kind = raw == "text" ? CommentBlockKind.plainText : CommentBlockKind(rawValue: raw), kind != .drawing else {
            throw MarginCLIError.usage("--kind must be text, markdown, latex or image. Use stroke-add for ink.")
        }
        var value = existing ?? CommentBlock()
        value.kind = kind
        if kind == .image {
            if let image = cmd.flag("image") {
                value.imagePath = try PDFExtendedNote.importImage(at: URL(fileURLWithPath: MarginCLIPaths.expand(image)), into: db.mediaDirectoryURL)
            }
            guard value.imagePath != nil else { throw MarginCLIError.usage("An image block needs --image <file>.") }
            if let caption = try cmd.resolveText() { value.content = caption }
        } else {
            guard let text = try cmd.resolveText(allowPipedStdin: true) else { throw MarginCLIError.usage("Supply --text, --text-file or stdin for this block.") }
            value.content = text
            value.imagePath = nil
        }
        return value
    }
}
