import Foundation
import MarginCore
import ReviewEngine

private struct PDFFoldMutationResult: Encodable {
    let action: String
    let documentID: String
    let fold: PDFReadingFold
    let foldCount: Int
}

extension MarginCLICommandsDocAndExcerpt {
    static func runPDFFold(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        if cmd.positional(2) == "export" {
            try exportPDFFold(cmd: cmd, db: db, fmt: fmt)
            return
        }
        let usage = "Usage: aexus-margin doc fold list|add|update|remove <document> [<fold-uuid>] [--pages <first[-last]>]"
        guard let action = cmd.positional(2), let key = cmd.positional(3),
              ["list", "add", "update", "remove"].contains(action),
              cmd.positionals.count == (action == "update" || action == "remove" ? 5 : 4) else {
            throw MarginCLIError.usage(usage)
        }
        guard let doc = resolveDocument(idOrPrefix: key, in: db) else {
            throw MarginCLIError.notFound("Document '\(key)' not found.")
        }
        guard doc.format == .pdf, !doc.isTrashed else {
            throw MarginCLIError.invalidInput("Document '\(doc.title)' must be an available PDF.")
        }
        let folds = doc.pdfReadingFolds ?? []
        if action == "list" {
            try fmt.emitList(folds, quietIds: folds.map { $0.id.uuidString }, headers: ["ID", "TITLE", "PAGES"],
                             rows: folds.map { [$0.id.uuidString, $0.title, foldPageLabel($0)] },
                             emptyMessage: "No PDF reading folds.", footer: "Total: \(folds.count) fold(s).")
            return
        }

        let existing: PDFReadingFold?
        if let rawID = cmd.positional(4) {
            guard let id = UUID(uuidString: rawID) else { throw MarginCLIError.usage("Invalid fold UUID.\n\(usage)") }
            guard let match = folds.first(where: { $0.id == id }) else { throw MarginCLIError.notFound("Fold '\(rawID)' not found.") }
            existing = match
        } else {
            existing = nil
        }

        let fold: PDFReadingFold
        let change: PDFReadingFoldChange
        let resultAction: String
        if action == "remove", let existing {
            fold = existing
            change = .remove([existing.id])
            resultAction = "removed"
        } else {
            let parts = cmd.flag("pages")?.split(separator: "-", omittingEmptySubsequences: false) ?? []
            guard (1...2).contains(parts.count), let first = parts.first.flatMap({ Int($0) }), first > 0,
                  let last = parts.last.flatMap({ Int($0) }), last >= first else {
                throw MarginCLIError.usage("Pass a one-based page or inclusive range with --pages.\n\(usage)")
            }
            guard last <= doc.pageCount else { throw MarginCLIError.invalidInput("Page range exceeds '\(doc.title)' (\(doc.pageCount) pages).") }
            let from = try foldFraction(cmd, name: "from", fallback: 0)
            let to = try foldFraction(cmd, name: "to", fallback: 1)
            let firstEnd = first == last ? to : 1
            guard firstEnd - from >= 0.005, to >= 0.005 else { throw MarginCLIError.usage("A fold must cover at least 0.5% of each boundary page.") }
            let bands = (first...last).map { page in
                PDFReadingFold.Band(pageIndex: page - 1, from: page == first ? from : 0, to: page == last ? to : 1)
            }
            let title = cmd.flag("title") ?? existing?.title ?? (first == last ? "P.\(first)" : "P.\(first)–\(last)")
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !cmd.boolFlags.contains("title") else {
                throw MarginCLIError.usage("--title requires a non-empty label.")
            }
            fold = PDFReadingFold(id: existing?.id ?? UUID(), title: title, chapterID: existing?.chapterID, bands: bands)
            change = .save(fold)
            resultAction = existing == nil ? "added" : "updated"
        }

        let updated = try db.changePDFReadingFolds(documentID: doc.id, expectedFilePath: doc.filePath, change: change)
        let result = PDFFoldMutationResult(action: resultAction, documentID: updated.id, fold: fold,
                                          foldCount: updated.pdfReadingFolds?.count ?? 0)
        try fmt.emitObject(result, quietId: fold.id.uuidString, title: "PDF Fold \(resultAction.capitalized)",
                           fields: [("Document", updated.title), ("Fold ID", fold.id.uuidString), ("Pages", foldPageLabel(fold))])
    }

    static func exportPDFFold(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        let usage = "Usage: aexus-margin doc fold export <document> [<fold-uuid>] --out <file.pdf|file.png> [--studyset <id>] [--scale <factor>]"
        guard (4...5).contains(cmd.positionals.count), let key = cmd.positional(3),
              let out = cmd.flag("out", "output", "o"), !out.isEmpty else { throw MarginCLIError.usage(usage) }
        guard let doc = resolveDocument(idOrPrefix: key, in: db), !doc.isTrashed else {
            throw MarginCLIError.notFound("Unavailable document '\(key)'.")
        }
        let foldID = try cmd.positional(4).map { raw in
            guard let id = UUID(uuidString: raw) else { throw MarginCLIError.usage(usage) }
            return id
        }
        let scale = cmd.containsOption("scale") ? cmd.doubleFlag("scale") : 2.0
        guard let scale, scale.isFinite, scale > 0 else { throw MarginCLIError.usage("--scale requires a positive number.") }
        let studyID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        let url = URL(fileURLWithPath: MarginCLIPaths.expand(out))
        do {
            let report = try FoldedPDFExporter.export(documentID: doc.id, studySetID: studyID, foldID: foldID,
                                                      to: url, database: db, scale: CGFloat(scale))
            try fmt.emitObject(report, quietId: report.outputPath, title: "PDF Reading Export",
                               fields: [("Document", doc.title), ("Pages", "\(report.pageCount)"), ("Output", report.outputPath)])
        } catch FoldedPDFExportError.unavailableFold {
            throw MarginCLIError.notFound("The selected fold does not exist in '\(doc.title)'.")
        } catch let error as FoldedPDFExportError {
            throw MarginCLIError.invalidInput(error.localizedDescription)
        }
    }

    private static func foldFraction(_ cmd: MarginCLIParsedCommand, name: String, fallback: Double) throws -> Double {
        if let raw = cmd.flag(name), let value = Double(raw), (0...1).contains(value) { return value }
        if cmd.containsOption(name) { throw MarginCLIError.usage("--\(name) requires a fraction between 0 and 1.") }
        return fallback
    }

    private static func foldPageLabel(_ fold: PDFReadingFold) -> String {
        Set(fold.bands.map { $0.pageIndex + 1 }).sorted().map(String.init).joined(separator: ", ")
    }
}
