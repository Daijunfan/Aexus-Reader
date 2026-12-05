import Foundation
import PDFKit
import MarginCore

enum MarginCLIPDFAnnotations {
    private static let usage = "Usage: aexus-margin doc annotation list|add|get|update|remove <PDF> [annotation-id] [--studyset <id>]"

    static func run(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        guard let action = cmd.positional(2)?.lowercased(), ["list","add","get","update","remove"].contains(action),
              let documentKey = cmd.positional(3), cmd.positionals.count == (["list","add"].contains(action) ? 4 : 5) else {
            throw MarginCLIError.usage(usage)
        }
        guard let document = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: documentKey, in: db),
              document.format == .pdf, !document.isTrashed else { throw MarginCLIError.notFound("Available PDF '\(documentKey)' not found.") }
        let studyID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db) ?? ""
        func context() throws -> (MarginDocument, StudySet?, ReaderInkLayerState) {
            guard let doc = db.getDocument(id: document.id), !doc.isTrashed, doc.format == .pdf else {
                throw MarginCLIError.notFound("The PDF is no longer available.")
            }
            guard !studyID.isEmpty else { return (doc, nil, doc.inkLayers ?? .init()) }
            guard let study = db.getStudySet(id: studyID), !study.isTrashed, study.documentIDs.contains(doc.id) else {
                throw MarginCLIError.invalidInput("The selected study does not contain this PDF.")
            }
            return (doc, study, study.inkLayersByDocument?[doc.id] ?? .init())
        }
        func rows(_ doc: MarginDocument, at page: Int? = nil) -> [PageAnnotation] {
            studyID.isEmpty ? db.listDocumentAnnotations(documentID: doc.id, pageIndex: page)
                : db.listAnnotations(studySetID: studyID, documentID: doc.id, pageIndex: page)
        }
        func resolve(in doc: MarginDocument) throws -> PageAnnotation {
            guard let key = cmd.positional(4) else { throw MarginCLIError.usage(usage) }
            if let record = db.getAnnotation(id: key), record.documentID == doc.id && record.studySetID == studyID { return record }
            guard let record = MarginCLICommandsDocAndExcerpt.uniqueRecord(matching: key, in: rows(doc), id: { $0.id }) else {
                throw MarginCLIError.notFound("Annotation '\(key)' is absent or ambiguous in this document and scope.")
            }
            return record
        }
        if action == "list" {
            let annotations = try db.withReadSnapshot {
                let (doc, _, layers) = try context()
                let kind = try requestedKind(cmd)
                var records = rows(doc, at: try page(cmd, in: doc))
                if let kind { records.removeAll { $0.kind != kind } }
                if cmd.containsOption("layer") {
                    let id = try layer(cmd, state: layers)
                    records.removeAll { $0.effectiveInkLayerID != id }
                }
                return records
            }
            try fmt.emitList(annotations, quietIds: annotations.map(\.id), headers: ["ID","PAGE","KIND","LAYER","COLOR","POINTS"],
                             rows: annotations.map { [$0.id, String($0.pageIndex + 1), $0.kind.rawValue, $0.effectiveInkLayerID ?? "shared",
                                                     fmt.colorChip($0.colorIndex), String($0.points.count)] }, emptyMessage: "No PDF annotations.")
            return
        }
        let result: PageAnnotation
        if action == "get" {
            result = try db.withReadSnapshot { try resolve(in: context().0) }
        } else {
            let explicitText = cmd.containsOption("text","content","file","text-file","stdin") || cmd.globals.readStdin
            let effectiveKind = action == "remove" ? nil : try requestedKind(cmd) ?? (action == "update" ? try resolve(in: document).kind : nil)
            let incoming = action == "remove" ? nil : try cmd.resolveText(inlineFlags: ["text","content"], allowPipedStdin: effectiveKind == .textbox)
            let text = explicitText ? incoming : incoming.flatMap { $0.isEmpty ? nil : $0 }
            if explicitText && incoming == nil { throw MarginCLIError.usage("Supply the textbox content with --text, --text-file, or --stdin.") }
            result = try db.inTransaction {
                let (doc, study, layers) = try context()
                let old = action == "add" ? nil : try resolve(in: doc)
                if action == "remove", let old {
                    try MarginCLIUndoCommand.writePDFAnnotation(nil, replacing: old, in: db)
                    return old
                }
                guard let kind = try requestedKind(cmd) ?? old?.kind,
                      let index = try page(cmd, in: doc) ?? old?.pageIndex else {
                    throw MarginCLIError.usage("Adding a PDF annotation requires --kind and a zero-based --page.")
                }
                let defaultWidth = kind == .highlighterStroke ? 14.0 : kind == .textbox ? 1.5 : 2.6
                var mark = old ?? PageAnnotation(studySetID: studyID, documentID: doc.id, pageIndex: index, kind: kind,
                                                  lineWidth: defaultWidth, opacity: kind == .highlighterStroke ? 0.36 : kind == .inkPen ? 0.92 : 1)
                mark.kind = kind
                mark.pageIndex = index
                try geometry(of: &mark, old: old, cmd: cmd, document: doc)
                if cmd.containsOption("color") {
                    guard let value = cmd.flag("color").flatMap(MarginCLISyncBridge.parseColorIndex) else {
                        throw MarginCLIError.invalidInput("--color requires a swatch name or an index from 0 through 15.")
                    }
                    mark.colorIndex = value
                }
                if let width = try number("width", cmd) {
                    guard width > 0 else { throw MarginCLIError.invalidInput("--width must be positive.") }
                    mark.lineWidth = width
                }
                if let opacity = try number("opacity", cmd) {
                    guard (0...1).contains(opacity) else { throw MarginCLIError.invalidInput("--opacity must be between 0 and 1.") }
                    mark.opacity = opacity
                }
                if kind == .textbox { mark.textContent = text ?? mark.textContent ?? "" }
                else {
                    guard text == nil else { throw MarginCLIError.invalidInput("Text content belongs to a textbox annotation.") }
                    mark.textContent = nil
                }
                if cmd.containsOption("layer") {
                    let id = try layer(cmd, state: layers)
                    guard id != nil || kind == .textbox else { throw MarginCLIError.invalidInput("Only textboxes can be on the shared layer.") }
                    mark.inkLayerID = id == ReaderInkLayer.base.id && kind != .textbox ? nil : id
                } else if old == nil || old?.kind != kind {
                    mark.inkLayerID = layers.layerForNewAnnotation(kind)
                }
                if old == nil || old?.pageIndex != index, let study {
                    mark.attachedNotebookAnchor = db.attachedNotebookAnchor(in: study, notebookID: doc.id, pageIndex: index)
                }
                try MarginCLIUndoCommand.writePDFAnnotation(mark, replacing: old, in: db)
                return mark
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        }
        if action == "remove" {
            struct Removed: Encodable { let id: String; let deleted: Bool }
            try fmt.emitObject(Removed(id: result.id, deleted: true), quietId: result.id, title: "Removed PDF Annotation", fields: [("ID", result.id)])
        } else {
            try fmt.emitObject(result, quietId: result.id, title: "PDF Annotation",
                               fields: [("ID",result.id), ("Page",String(result.pageIndex + 1)), ("Kind",result.kind.rawValue),
                                        ("Layer",result.effectiveInkLayerID ?? "shared"), ("Text",result.textContent ?? "")])
        }
    }

    private static func page(_ cmd: MarginCLIParsedCommand, in doc: MarginDocument) throws -> Int? {
        guard cmd.containsOption("page") else { return nil }
        guard let page = cmd.intFlag("page"), (0..<doc.pageCount).contains(page) else {
            throw MarginCLIError.invalidInput("--page requires a valid zero-based page index.")
        }
        return page
    }

    private static func requestedKind(_ cmd: MarginCLIParsedCommand) throws -> AnnotationKind? {
        guard cmd.containsOption("kind") else { return nil }
        guard let raw = cmd.flag("kind"), let kind = AnnotationKind.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }) else {
            throw MarginCLIError.invalidInput("--kind must be \(AnnotationKind.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return kind
    }

    private static func number(_ key: String, _ cmd: MarginCLIParsedCommand) throws -> Double? {
        guard cmd.containsOption(key) else { return nil }
        guard let value = cmd.doubleFlag(key), value.isFinite else { throw MarginCLIError.invalidInput("--\(key) requires a finite number.") }
        return value
    }

    private static func layer(_ cmd: MarginCLIParsedCommand, state: ReaderInkLayerState) throws -> String? {
        guard let name = cmd.flag("layer") else { throw MarginCLIError.usage("--layer requires an existing layer name, ID, active, default, or shared.") }
        switch name.lowercased() {
        case "active": return state.activeID
        case "default": return ReaderInkLayer.base.id
        case "shared": return nil
        default:
            guard let layer = state.layers.first(where: { $0.id.caseInsensitiveCompare(name) == .orderedSame || $0.title.caseInsensitiveCompare(name) == .orderedSame })
            else { throw MarginCLIError.notFound("Ink layer '\(name)' was not found in this document and scope.") }
            return layer.id
        }
    }

    private static func geometry(of mark: inout PageAnnotation, old: PageAnnotation?, cmd: MarginCLIParsedCommand, document: MarginDocument) throws {
        let hasPoints = cmd.containsOption("points")
        let rect = try cmd.codableRectFlag("rect")
        let normalized = cmd.boolValue("normalized")
        if cmd.containsOption("normalized"), normalized == nil { throw MarginCLIError.invalidInput("--normalized requires true or false.") }
        let supplied: [CodablePoint]? = try hasPoints ? points(cmd.flag("points")) : nil
        let units = normalized ?? rect?.isNormalized ?? supplied.map { $0.allSatisfy(unitPoint) } ?? mark.rect.isNormalized

        if old != nil && mark.rect.isNormalized != units && supplied == nil && rect == nil {
            guard let page = PDFDocument(url: URL(fileURLWithPath: document.filePath))?.page(at: mark.pageIndex) else {
                throw MarginCLIError.executionFailed("Cannot read the PDF page to convert its coordinates.")
            }
            let box = page.bounds(for: .mediaBox)
            guard box.width > 0 && box.height > 0 else { throw MarginCLIError.invalidInput("The PDF media box is empty.") }
            func convert(_ p: CodablePoint) -> CodablePoint {
                units ? .init(x: (p.x - box.minX) / box.width, y: (p.y - box.minY) / box.height)
                      : .init(x: box.minX + p.x * box.width, y: box.minY + p.y * box.height)
            }
            mark.points = mark.points.map(convert)
            let r = mark.rect
            let s = convert(.init(x: r.x,y: r.y)), e = convert(.init(x: r.x+r.width,y: r.y+r.height))
            mark.rect = .init(x: s.x,y: s.y,width: e.x-s.x,height: e.y-s.y,isNormalized: units)
        }
        if !hasPoints && rect == nil && old?.kind == mark.kind { return }
        let rectangular = mark.kind == .rect || mark.kind == .ellipse || mark.kind == .textbox
        let segment = mark.kind == .line || mark.kind == .arrow
        if rectangular {
            guard supplied == nil else { throw MarginCLIError.usage("Use --rect x,y,w,h for rectangles, ellipses and textboxes.") }
            guard let bounds = rect ?? (old != nil ? mark.rect : nil) else { throw MarginCLIError.usage("This annotation requires --rect x,y,w,h.") }
            mark.rect = bounds
            mark.points = []
        } else {
            if let supplied { mark.points = supplied }
            else if let rect, segment { mark.points = [.init(x: rect.x,y: rect.y), .init(x: rect.x+rect.width,y: rect.y+rect.height)] }
            else if rect != nil { throw MarginCLIError.usage("Use --points for a stroke, or supply both its points and bounding rectangle.") }
            guard !mark.points.isEmpty && (!segment || mark.points.count == 2) else {
                throw MarginCLIError.usage(segment ? "A line or arrow needs two endpoints in --points or a --rect." : "A stroke needs at least one point in --points.")
            }
            if units && !mark.points.allSatisfy(unitPoint) { throw MarginCLIError.invalidInput("Normalized points must be within the unit square.") }
            mark.rect = rect ?? boundingRect(mark.points, normalized: units)
            let b = mark.rect
            guard mark.points.allSatisfy({ $0.x >= b.x - 1e-9 && $0.y >= b.y - 1e-9 && $0.x <= b.x+b.width+1e-9 && $0.y <= b.y+b.height+1e-9 })
            else { throw MarginCLIError.invalidInput("The supplied rectangle must contain the annotation's points.") }
        }
        mark.rect.isNormalized = units
        let b = mark.rect
        guard b.width > 0 && b.height > 0 && (b.x+b.width).isFinite && (b.y+b.height).isFinite,
              !units || (b.x >= 0 && b.y >= 0 && b.x+b.width <= 1+1e-9 && b.y+b.height <= 1+1e-9) else {
            throw MarginCLIError.invalidInput("Annotation geometry needs positive dimensions within its coordinate system.")
        }
    }

    private static func points(_ raw: String?) throws -> [CodablePoint] {
        guard let raw else { throw MarginCLIError.usage("--points expects a quoted list of x,y pairs.") }
        return try raw.split(whereSeparator: { $0.isWhitespace || $0 == ";" }).map { pair in
            let parts = pair.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]), x.isFinite && y.isFinite else {
                throw MarginCLIError.invalidInput("Invalid point '\(pair)'. Use --points 'x,y x,y'.")
            }
            return .init(x: x,y: y)
        }
    }

    private static func unitPoint(_ p: CodablePoint) -> Bool { (0...1).contains(p.x) && (0...1).contains(p.y) }

    private static func boundingRect(_ points: [CodablePoint], normalized: Bool) -> CodableRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        let x = xs.min() ?? 0, y = ys.min() ?? 0
        let minimum = normalized ? 0.002 : 0.5
        let w = max(minimum, (xs.max() ?? x) - x), h = max(minimum, (ys.max() ?? y) - y)
        return .init(x: normalized ? min(x, 1-w) : x, y: normalized ? min(y, 1-h) : y, width: w, height: h, isNormalized: normalized)
    }
}
