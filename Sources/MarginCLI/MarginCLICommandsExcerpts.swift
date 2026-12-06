import Foundation
import CoreGraphics
import PDFKit
import os
import MarginCore
import ReaderEngine
import MindMapEngine

extension MarginCLICommandsDocAndExcerpt {

    // MARK: - 4. `aexus-margin excerpt` (`excerpts`, `ex`)

    public static func runExcerpt(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        mediaDir: URL,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "list"
        let graph = MarginCLIStudyGraph(database: db)
        switch sub {
        case "create", "add", "create-text", "text":
            let doc = try resolveExcerptTargetDocument(cmd: cmd, db: db)
            let studySet = try resolveExplicitStudySetForDoc(cmd: cmd, doc: doc, db: db)
            let pageIdx = max(0, min(doc.pageCount - 1, cmd.intFlag("page", "p") ?? 0))
            let colorIdx = try parseExcerptColorFlag(cmd: cmd, defaultColor: 0)
            let parsedCodableRect = try cmd.codableRectFlag("rect", "bounds")
            let codableRects: [CodableRect] = parsedCodableRect.map { [$0] } ?? []

            var bodyText = (try cmd.resolveText(inlineFlags: ["text", "content", "quote"], allowPipedStdin: true)) ?? ""
            var savedCropPath: String? = nil
            var exKind: ExcerptKind = .text

            if doc.format == .pdf, let pdf = PDFDocument(url: URL(fileURLWithPath: doc.filePath)), let page = pdf.page(at: pageIdx) {
                if let r = codableRects.first {
                    if sub == "create" || sub == "add" || cmd.hasFlag("save-crop") {
                        let imgURL = mediaDir.appendingPathComponent("excerpt_\(UUID().uuidString).png")
                        if MarginCLIDocInspector.renderPDFPageToPNG(page: page, maxDimension: 960, cropRect: r, destinationURL: imgURL) {
                            savedCropPath = imgURL.path
                        }
                    }
                    if bodyText.isEmpty {
                        if sub == "create" || sub == "add" {
                            exKind = .rectImage
                        }
                        let bounds = page.bounds(for: .mediaBox)
                        let pdfRect = r.isNormalized
                            ? CGRect(x: bounds.minX + r.x * bounds.width, y: bounds.minY + r.y * bounds.height, width: r.width * bounds.width, height: r.height * bounds.height)
                            : r.cgRect
                        bodyText = page.selection(for: pdfRect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    }
                } else if bodyText.isEmpty {
                    bodyText = String((page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
                }
            } else if bodyText.isEmpty {
                bodyText = String(MarginCLIDocInspector.extractSinglePageRawText(for: doc, pageIndex: pageIdx).prefix(240))
            }

            if (sub == "create-text" || sub == "text") && bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw MarginCLIError.usage("Usage: aexus-margin excerpt create-text --doc <doc-id> --page <n> --text <quote> [--studyset <id>] [--color 0..15]")
            }

            var clozeSpans: [ClozeSpan] = []
            if let clozeTarget = cmd.flag("cloze"), !clozeTarget.isEmpty,
               let range = (bodyText as NSString?)?.range(of: clozeTarget), range.location != NSNotFound {
                clozeSpans.append(ClozeSpan(clozeIndex: 1, location: range.location, length: range.length, answerText: clozeTarget))
            }

            try persistCreatedExcerptAndNode(
                cmd: cmd,
                db: db,
                fmt: fmt,
                doc: doc,
                studySet: studySet,
                pageIdx: pageIdx,
                kind: exKind,
                text: bodyText,
                ocrText: nil,
                imagePath: savedCropPath,
                rects: codableRects,
                colorIdx: colorIdx,
                clozeSpans: clozeSpans,
                titleBanner: sub == "create-text" || sub == "text" ? "Created Text Excerpt" : "Created Excerpt"
            )

        case "create-rect", "rect", "crop":
            let doc = try resolveExcerptTargetDocument(cmd: cmd, db: db)
            let studySet = try resolveExplicitStudySetForDoc(cmd: cmd, doc: doc, db: db)
            let pageIdx = max(0, min(doc.pageCount - 1, cmd.intFlag("page", "p") ?? 0))
            guard let crop = try cmd.codableRectFlag("rect", "bounds", "crop") else {
                throw MarginCLIError.usage("Usage: aexus-margin excerpt create-rect --doc <doc-id> --page <n> --rect x,y,w,h [--ocr] [--studyset <id>] [--color 0..15]")
            }
            let colorIdx = try parseExcerptColorFlag(cmd: cmd, defaultColor: 0)
            let shouldRunOCR = cmd.hasFlag("ocr", "run-ocr") || (studySet?.autoOCR ?? false)
            let langs = cmd.csvFlags("lang", "languages")
            let explicitText = try cmd.resolveText(inlineFlags: ["text", "content", "quote"], allowPipedStdin: false)

            var croppedPath: String? = nil
            var recognizedOCR: String? = nil
            var finalText = explicitText ?? ""
            var exKind: ExcerptKind = .rectImage

            if shouldRunOCR {
                let (ocrStr, savedPath) = try MarginCLIDocInspector.runVisionOCR(
                    doc: doc,
                    pageIndex: pageIdx,
                    cropRect: crop,
                    languages: langs,
                    saveCropTo: mediaDir
                )
                recognizedOCR = ocrStr
                croppedPath = savedPath
                exKind = .ocrText
                if finalText.isEmpty {
                    finalText = ocrStr
                }
            } else {
                let cropURL = mediaDir.appendingPathComponent("excerpt_\(UUID().uuidString).png")
                let rendered = try MarginCLIDocInspector.renderDocumentPagePNG(
                    doc: doc,
                    pageIndex: pageIdx,
                    scale: 2.2,
                    theme: .lightWhite,
                    withAnnotations: false,
                    cropRect: crop,
                    studySetID: studySet?.id,
                    db: db,
                    destinationURL: cropURL
                )
                croppedPath = rendered.outputPath
                if finalText.isEmpty, doc.format == .pdf,
                   let pdf = PDFDocument(url: URL(fileURLWithPath: doc.filePath)),
                   let page = pdf.page(at: pageIdx) {
                    let bounds = page.bounds(for: .mediaBox)
                    let pdfRect = crop.isNormalized
                        ? CGRect(x: bounds.minX + crop.x * bounds.width, y: bounds.minY + crop.y * bounds.height, width: crop.width * bounds.width, height: crop.height * bounds.height)
                        : crop.cgRect
                    finalText = page.selection(for: pdfRect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
            }

            try persistCreatedExcerptAndNode(
                cmd: cmd,
                db: db,
                fmt: fmt,
                doc: doc,
                studySet: studySet,
                pageIdx: pageIdx,
                kind: exKind,
                text: finalText,
                ocrText: recognizedOCR,
                imagePath: croppedPath,
                rects: [crop],
                colorIdx: colorIdx,
                clozeSpans: [],
                titleBanner: shouldRunOCR ? "Created Rect Excerpt (with Vision OCR)" : "Created Rect Image Excerpt"
            )

        case "create-clip":
            let doc = try resolveExcerptTargetDocument(cmd: cmd, db: db)
            guard doc.format == .media, let info = doc.mediaInfo else {
                throw MarginCLIError.invalidInput("Choose a local audio or video document.")
            }
            guard let start = cmd.flag("start-ms").flatMap(Int64.init),
                  let end = cmd.flag("end-ms").flatMap(Int64.init) else {
                throw MarginCLIError.usage("Usage: aexus-margin excerpt create-clip --doc <id> --start-ms <integer> --end-ms <integer> [--studyset <id>] [--text <note>]")
            }
            let range = MediaTimeRange(startMilliseconds: start, endMilliseconds: end)
            guard range.isContained(in: info) else { throw MarginMediaError.invalidRange }
            let study = try resolveExplicitStudySetForDoc(cmd: cmd, doc: doc, db: db)
            let note = try cmd.resolveText(inlineFlags: ["text", "note", "content"], allowPipedStdin: true) ?? ""
            try persistCreatedExcerptAndNode(cmd: cmd, db: db, fmt: fmt, doc: doc, studySet: study,
                                            pageIdx: 0, kind: .mediaClip, text: note.isEmpty ? range.label : note,
                                            ocrText: nil, imagePath: nil, rects: [],
                                            colorIdx: try parseExcerptColorFlag(cmd: cmd, defaultColor: 0),
                                            clozeSpans: [], titleBanner: "Created Media Excerpt", mediaRange: range)

        case "export-clip":
            let id = try cmd.requireID(at: 2, flags: ["excerpt", "id"], label: "excerpt-id")
            let scope = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard let excerpt = resolveExcerpt(idOrPrefix: id, studySetID: scope, in: db),
                  let document = db.getDocument(id: excerpt.documentID), !document.isTrashed else {
                throw MarginCLIError.notFound("Excerpt '\(id)' or its source document was not found.")
            }
            guard let path = cmd.flag("out", "output", "o"), !path.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin excerpt export-clip <id> --out <audio.m4a|video.mp4|video.mov> [--studyset <id>] [--json]")
            }
            let destination = URL(fileURLWithPath: MarginCLIPaths.expand(path))
            let result = OSAllocatedUnfairLock<Result<MediaClipExportReport, Error>?>(initialState: nil)
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                do {
                    let report = try await MediaClipExporter.export(excerpt, from: document, to: destination)
                    result.withLock { $0 = .success(report) }
                } catch { result.withLock { $0 = .failure(error) } }
                done.signal()
            }
            done.wait()
            let report = try result.withLock { try $0!.get() }
            try fmt.emitObject(report, quietId: report.outputPath, title: "Exported Media Excerpt",
                               fields: [("File", report.outputPath), ("Excerpt", report.excerptID),
                                        ("Range (ms)", "\(report.startMilliseconds)–\(report.endMilliseconds)"),
                                        ("Duration (ms)", "\(report.durationMilliseconds)")])

        case "list", "ls":
            let resolvedSSID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let resolvedDocID = try optionalDocumentID(cmd: cmd, db: db)
            let pageFilter = cmd.intFlag("page", "p")
            let colorFilter = cmd.flag("color", "c").flatMap(MarginCLISyncBridge.parseColorIndex)
            let tagFilter = cmd.flag("tag").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
            let kindFilter = cmd.flag("kind").flatMap { ExcerptKind(rawValue: $0) }

            var items: [Excerpt] = []
            if let resolvedSSID {
                items = db.listExcerpts(studySetID: resolvedSSID, documentID: resolvedDocID)
            } else if let resolvedDocID, !cmd.hasFlag("all-scopes") {
                items = db.listDocumentExcerpts(documentID: resolvedDocID)
            } else {
                let availableDocumentIDs = Set(db.listDocuments(includeTrashed: false).map(\.id))
                items = db.listExcerpts(studySetID: "", documentID: resolvedDocID)
                    .filter { availableDocumentIDs.contains($0.documentID) }
                for s in db.listStudySets(includeTrashed: false) {
                    items.append(contentsOf: db.listExcerpts(studySetID: s.id, documentID: resolvedDocID))
                }
            }
            if let pageFilter { items = items.filter { $0.pageIndex == pageFilter } }
            if let colorFilter { items = items.filter { $0.colorIndex == colorFilter } }
            if let tagFilter, !tagFilter.isEmpty { items = items.filter { $0.tags.contains(tagFilter) } }
            if let kindFilter { items = items.filter { $0.kind == kindFilter } }

            let rows = items.map { ex in
                [
                    ex.id,
                    "P.\(ex.pageIndex + 1)",
                    ex.kind.rawValue,
                    fmt.colorChip(ex.colorIndex),
                    ex.linkedNodeID ?? "—",
                    ex.effectiveClozeMarkup.replacingOccurrences(of: "\n", with: " ")
                ]
            }
            try fmt.emitList(
                items,
                quietIds: items.map(\.id),
                headers: ["ID", "PAGE", "KIND", "COLOR", "NODE", "TEXT / CLOZE"],
                rows: rows,
                emptyMessage: "No excerpts found.",
                footer: "Total: \(items.count) excerpt(s)."
            )

        case "get", "info", "show":
            let id = try cmd.requireID(at: 2, flags: ["excerpt", "id"], label: "excerpt-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard let ex = resolveExcerpt(idOrPrefix: id, studySetID: explicitSS, in: db) else {
                throw MarginCLIError.notFound("Excerpt '\(id)' not found.")
            }
            try fmt.emitObject(
                ex,
                quietId: ex.id,
                title: "Excerpt Info — \(ex.id)",
                fields: [
                    ("Excerpt ID", ex.id),
                    ("Scope", ex.studySetID.isEmpty ? "document-local" : ex.studySetID),
                    ("Document", "\(ex.documentID) · P.\(ex.pageIndex + 1)"),
                    ("Kind", ex.kind.rawValue),
                    ("Color", fmt.colorChip(ex.colorIndex, hex: MarginTokens.swatch(ex.colorIndex).base.hexString)),
                    ("Linked Node", ex.linkedNodeID ?? "—"),
                    ("Cloze Spans", "\(ex.clozeSpans.count)"),
                    ("Image Crop", ex.imagePath ?? "—"),
                    ("Note", ex.commentText ?? "—"),
                    ("Text", ex.effectiveClozeMarkup.isEmpty ? "—" : ex.effectiveClozeMarkup)
                ]
            )

        case "color", "set-color", "recolor":
            let id = try cmd.requireID(at: 2, flags: ["excerpt", "id"], label: "excerpt-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard var excerpt = resolveExcerpt(idOrPrefix: id, studySetID: explicitSS, in: db) else {
                throw MarginCLIError.notFound("Excerpt '\(id)' not found.")
            }
            guard let rawColor = cmd.flag("color", "c") ?? cmd.positional(3) else {
                throw MarginCLIError.usage("Usage: aexus-margin excerpt color <excerpt-id> <0..15> (or --color <0..15>)")
            }
            guard let colorIdx = MarginCLISyncBridge.parseColorIndex(rawColor) else {
                throw MarginCLIError.invalidInput("Invalid color '\(rawColor)'. Expected index 0..15 or MN4 swatch name.")
            }
            let prevColor = excerpt.colorIndex
            let original = excerpt
            let linked = try linkedNode(for: original, in: graph)
            excerpt.colorIndex = colorIdx
            excerpt.updatedAt = Date()

            var updatedNodeID: String? = nil
            try editExcerpt(original, action: "修改摘录颜色", graph: graph, db: db) {
                try db.upsertExcerpt(excerpt)
                if var node = linked {
                    node.colorIndex = colorIdx
                    node.updatedAt = Date()
                    try graph.upsertNode(node)
                    updatedNodeID = node.id
                    var siblingExIDs = Set(node.mergedExcerptIDs)
                    if let primaryExID = node.excerptID { siblingExIDs.insert(primaryExID) }
                    siblingExIDs.remove(excerpt.id)
                    for sibID in siblingExIDs {
                        if var sib = db.getExcerpt(id: sibID) {
                            sib.colorIndex = colorIdx
                            sib.updatedAt = Date()
                            try db.upsertExcerpt(sib)
                        }
                    }
                }
                for var card in db.listFlashcards(studySetID: excerpt.studySetID)
                where card.sourceExcerptID == excerpt.id || (updatedNodeID != nil && card.sourceNodeID == updatedNodeID) {
                    card.colorIndex = colorIdx
                    try db.upsertFlashcard(card)
                }
            }
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            let swatch = MarginTokens.swatch(colorIdx)

            struct ExcerptColorResult: Codable, Sendable {
                let excerptID: String
                let previousColorIndex: Int
                let colorIndex: Int
                let colorName: String
                let colorHex: String
                let updatedNodeID: String?
                let ipcSynced: Bool
            }
            let res = ExcerptColorResult(
                excerptID: excerpt.id,
                previousColorIndex: prevColor,
                colorIndex: colorIdx,
                colorName: swatch.name,
                colorHex: swatch.base.hexString,
                updatedNodeID: updatedNodeID,
                ipcSynced: ipcSynced
            )
            try fmt.emitObject(
                res,
                quietId: excerpt.id,
                title: "Updated Excerpt Color",
                fields: [
                    ("Excerpt ID", excerpt.id),
                    ("Color", "\(colorIdx) — \(swatch.name) (\(swatch.base.hexString))"),
                    ("Linked Node", updatedNodeID ?? "—"),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "comment-add", "comment":
            let hasExplicitPayload = cmd.flag("text", "content", "comment", "latex", "file", "text-file", "image", "image-path") != nil || cmd.positional(3) != nil
            let idFromArgOrFlag = cmd.positional(2) != nil || cmd.flag("excerpt", "id") != nil
            let id = try cmd.requireID(at: 2, flags: ["excerpt", "id"], label: "excerpt-id", allowStdinPipe: hasExplicitPayload)
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard var excerpt = resolveExcerpt(idOrPrefix: id, studySetID: explicitSS, in: db) else {
                throw MarginCLIError.notFound("Excerpt '\(id)' not found.")
            }
            let kindRaw = cmd.flag("kind", "type") ?? CommentBlockKind.plainText.rawValue
            guard let kind = CommentBlockKind(rawValue: kindRaw) else {
                throw MarginCLIError.invalidInput("Unknown comment kind '\(kindRaw)'.")
            }
            let content = (try cmd.resolveText(inlineFlags: ["text", "content", "comment", "latex"], allowPipedStdin: idFromArgOrFlag)) ?? cmd.positional(3) ?? ""
            let imagePath = cmd.flag("image", "image-path").map(MarginCLIPaths.expand)
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || imagePath != nil else {
                throw MarginCLIError.usage("Usage: aexus-margin excerpt comment-add <excerpt-id> --text <content> [--kind plainText|markdown|latex|image]")
            }

            if excerpt.studySetID.isEmpty {
                guard kind != .image, kind != .drawing, imagePath == nil else {
                    throw MarginCLIError.usage("Document-local notes store text, Markdown, or LaTeX source. Image and drawing comment blocks require a study card.")
                }
                try editExcerpt(excerpt, action: "添加摘录批注", graph: graph, db: db) {
                    guard var current = db.getExcerpt(id: excerpt.id), current.studySetID.isEmpty else {
                        throw MarginCLIError.notFound("Document excerpt '\(excerpt.id)' is no longer available in this scope.")
                    }
                    guard let document = db.getDocument(id: current.documentID), !document.isTrashed else {
                        throw MarginCLIError.notFound("Document '\(current.documentID)' is no longer available.")
                    }
                    let previous = current.commentText ?? ""
                    current.commentText = previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? content : previous + "\n\n" + content
                    current.updatedAt = Date()
                    try db.upsertExcerpt(current)
                    excerpt = current
                }
                let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
                struct DocumentExcerptCommentOutput: Codable, Sendable {
                    let excerptID: String
                    let nodeID: String?
                    let commentText: String
                    let ipcSynced: Bool
                }
                let output = DocumentExcerptCommentOutput(
                    excerptID: excerpt.id, nodeID: nil,
                    commentText: excerpt.commentText ?? "", ipcSynced: ipcSynced
                )
                try fmt.emitObject(
                    output, quietId: excerpt.id, title: "Added Document Excerpt Note",
                    fields: [
                        ("Excerpt ID", excerpt.id),
                        ("Scope", "document-local"),
                        ("Note", output.commentText),
                        ("IPC Synced", "\(ipcSynced)")
                    ]
                )
                return
            }
            let original = excerpt
            let commentBlock = CommentBlock(kind: kind, content: content, imagePath: imagePath)
            var targetNode: MindMapNode
            if let existingNode = try linkedNode(for: excerpt, in: graph) {
                targetNode = existingNode
            } else {
                let existingNodes = try graph.listNodes(studySetID: excerpt.studySetID)
                let rootParent = existingNodes.first(where: { $0.parentID == nil && $0.childMindMapOwnerID == nil })
                let siblings = existingNodes.filter { $0.parentID == rootParent?.id && $0.childMindMapOwnerID == nil }
                let node = MindMapNode(
                    studySetID: excerpt.studySetID,
                    parentID: rootParent?.id,
                    title: deriveTitle(from: excerpt.text, pageIndex: excerpt.pageIndex),
                    bodyText: excerpt.effectiveClozeMarkup,
                    excerptID: excerpt.id,
                    documentID: excerpt.documentID,
                    pageIndex: excerpt.pageIndex,
                    highlightRect: excerpt.rects.first,
                    imagePath: excerpt.imagePath,
                    tags: excerpt.tags,
                    colorIndex: excerpt.colorIndex,
                    x: (rootParent?.x ?? 80) + 290,
                    y: (siblings.last?.y ?? (rootParent?.y ?? 140)) + (siblings.isEmpty ? 0 : 116),
                    sortOrder: siblings.count
                )
                excerpt.linkedNodeID = node.id
                excerpt.updatedAt = Date()
                targetNode = node
            }
            targetNode.comments.append(commentBlock)
            targetNode.updatedAt = Date()

            try editExcerpt(original, action: "添加摘录评论", graph: graph, db: db) {
                excerpt.linkedNodeID = targetNode.id
                try db.upsertExcerpt(excerpt)
                try graph.upsertNode(targetNode)
                try graph.acknowledgeCaptures([excerpt.id], studySetID: excerpt.studySetID)
            }
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

            struct ExcerptCommentOutput: Codable, Sendable {
                let excerptID: String
                let nodeID: String
                let comment: CommentBlock
                let totalComments: Int
                let ipcSynced: Bool
            }
            let out = ExcerptCommentOutput(
                excerptID: excerpt.id,
                nodeID: targetNode.id,
                comment: commentBlock,
                totalComments: targetNode.comments.count,
                ipcSynced: ipcSynced
            )
            try fmt.emitObject(
                out,
                quietId: commentBlock.id,
                title: "Added Comment to Excerpt Card",
                fields: [
                    ("Excerpt ID", excerpt.id),
                    ("Linked Node", targetNode.id),
                    ("Comment ID", commentBlock.id),
                    ("Kind", commentBlock.kind.rawValue),
                    ("Total Comments", "\(targetNode.comments.count)"),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "merge":
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            var inferredTargetNode: MindMapNode? = nil
            var rawTokens: [String] = []
            for (offset, p) in cmd.positionals.dropFirst(2).enumerated() {
                let parts = p.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if offset == 0 && parts.count == 1 && !cmd.csvFlags("excerpts", "from", "sources", "ids").isEmpty,
                   resolveExcerpt(idOrPrefix: parts[0], studySetID: explicitSS, in: db) == nil,
                   let asNode = try graph.resolveNode(idOrPrefix: parts[0], studySetID: explicitSS) {
                    inferredTargetNode = asNode
                } else {
                    rawTokens.append(contentsOf: parts)
                }
            }
            rawTokens.append(contentsOf: cmd.csvFlags("excerpts", "from", "sources", "ids"))

            var seenExIDs = Set<String>()
            var excerptsToMerge: [Excerpt] = []
            for tok in rawTokens {
                guard let ex = resolveExcerpt(idOrPrefix: tok, studySetID: explicitSS, in: db) else {
                    throw MarginCLIError.notFound("Excerpt '\(tok)' not found.")
                }
                if seenExIDs.insert(ex.id).inserted {
                    excerptsToMerge.append(ex)
                }
            }
            guard excerptsToMerge.count >= 2 || (excerptsToMerge.count == 1 && (inferredTargetNode != nil || cmd.flag("into-node", "node", "target-node") != nil)) else {
                throw MarginCLIError.usage("Usage: aexus-margin excerpt merge <excerpt-id1> <excerpt-id2> [...] [--into-node <node-id>] [--title <title>]")
            }
            let ssID = excerptsToMerge[0].studySetID
            guard !ssID.isEmpty else {
                throw MarginCLIError.usage("Merging excerpts into a mind map card requires study-owned excerpts. Attach the document to a study set first.")
            }
            guard excerptsToMerge.allSatisfy({ $0.studySetID == ssID }) else {
                throw MarginCLIError.invalidInput("All merged excerpts must belong to the same StudySet.")
            }

            let keepNodes = cmd.hasFlag("keep-nodes", "keep-sources")
            let allNodes = try graph.listNodes(studySetID: ssID)
            var sourceNodes: [String: MindMapNode] = [:]
            for excerpt in excerptsToMerge { sourceNodes[excerpt.id] = try linkedNode(for: excerpt, in: graph) }
            var targetNode: MindMapNode
            if let inferredTargetNode {
                guard inferredTargetNode.studySetID == ssID else {
                    throw MarginCLIError.invalidInput("Target node '\(inferredTargetNode.id)' belongs to a different StudySet.")
                }
                targetNode = inferredTargetNode
            } else if let explicitNodeRaw = cmd.flag("into-node", "node", "target-node") {
                guard let found = try graph.resolveNode(idOrPrefix: explicitNodeRaw, studySetID: ssID) else {
                    throw MarginCLIError.notFound("Target node '\(explicitNodeRaw)' not found in StudySet.")
                }
                targetNode = found
            } else if let existingNode = excerptsToMerge.lazy.compactMap({ sourceNodes[$0.id] }).first {
                targetNode = existingNode
            } else {
                let firstEx = excerptsToMerge[0]
                let rootParent = allNodes.first(where: { $0.parentID == nil && $0.childMindMapOwnerID == nil })
                let siblings = allNodes.filter { $0.parentID == rootParent?.id && $0.childMindMapOwnerID == nil }
                targetNode = MindMapNode(
                    studySetID: ssID,
                    parentID: rootParent?.id,
                    title: cmd.flag("title") ?? deriveTitle(from: firstEx.text, pageIndex: firstEx.pageIndex),
                    bodyText: "",
                    excerptID: firstEx.id,
                    documentID: firstEx.documentID,
                    pageIndex: firstEx.pageIndex,
                    highlightRect: firstEx.rects.first,
                    imagePath: firstEx.imagePath,
                    tags: firstEx.tags,
                    colorIndex: firstEx.colorIndex,
                    x: (rootParent?.x ?? 80) + 290,
                    y: (siblings.last?.y ?? (rootParent?.y ?? 140)) + (siblings.isEmpty ? 0 : 116),
                    sortOrder: siblings.count
                )
            }

            if let customTitle = cmd.flag("title"), !customTitle.isEmpty {
                targetNode.title = customTitle
            }
            if let customColorRaw = cmd.flag("color", "c"), let customColor = MarginCLISyncBridge.parseColorIndex(customColorRaw) {
                targetNode.colorIndex = customColor
            }

            if targetNode.excerptID == nil {
                targetNode.excerptID = excerptsToMerge[0].id
            }
            var absorbedNodeIDs: [String] = []

            var processedSources = Set<String>()
            try editExcerpt(excerptsToMerge[0], action: "合并摘录", graph: graph, db: db) {
                guard excerptsToMerge.allSatisfy({ db.getExcerpt(id: $0.id) == $0 }) else {
                    throw MarginCLIError.executionFailed("An excerpt changed before it could be merged.")
                }
                for var ex in excerptsToMerge {
                    let markup = ex.effectiveClozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines)
                    targetNode.bodyText = replacingCapturedText(in: targetNode.bodyText, from: "", to: markup)
                    if ex.id != targetNode.excerptID && !targetNode.mergedExcerptIDs.contains(ex.id) {
                        targetNode.mergedExcerptIDs.append(ex.id)
                    }
                    if targetNode.imagePath == nil, let img = ex.imagePath {
                        targetNode.imagePath = img
                    }
                    for t in ex.tags where !targetNode.tags.contains(t) {
                        targetNode.tags.append(t)
                    }
                    ex.linkedNodeID = targetNode.id
                    ex.colorIndex = targetNode.colorIndex
                    ex.updatedAt = Date()
                    try db.upsertExcerpt(ex)

                    if var secNode = sourceNodes[ex.id], secNode.id != targetNode.id, processedSources.insert(secNode.id).inserted {
                        let secID = secNode.id
                        targetNode.comments.append(contentsOf: secNode.comments)
                        for t in secNode.tags where !targetNode.tags.contains(t) {
                            targetNode.tags.append(t)
                        }
                        let otherSources = ([secNode.excerptID].compactMap { $0 } + secNode.mergedExcerptIDs).filter { !seenExIDs.contains($0) }
                        if !keepNodes, !otherSources.isEmpty {
                            secNode.excerptID = otherSources.first
                            secNode.mergedExcerptIDs = Array(otherSources.dropFirst())
                            try graph.upsertNode(secNode)
                        } else if !keepNodes {
                            for var child in allNodes where child.parentID == secID && child.id != targetNode.id {
                                child.parentID = targetNode.id
                                child.updatedAt = Date()
                                try graph.upsertNode(child)
                            }
                            try graph.deleteNode(id: secID, studySetID: ssID)
                            // Re-ensure ex.linkedNodeID and colorIndex remain bound to targetNode after deleteNode cleanup
                            ex.linkedNodeID = targetNode.id
                            ex.colorIndex = targetNode.colorIndex
                            try db.upsertExcerpt(ex)
                            absorbedNodeIDs.append(secID)
                        }
                    }
                }
                targetNode.height = min(280, max(targetNode.height, Double(92 + excerptsToMerge.count * 28)))
                targetNode.updatedAt = Date()
                // Keep all linked excerpts on targetNode aligned with targetNode.colorIndex
                for linkedID in ([targetNode.excerptID].compactMap { $0 } + targetNode.mergedExcerptIDs) where !seenExIDs.contains(linkedID) {
                    if var linkedEx = db.getExcerpt(id: linkedID), linkedEx.colorIndex != targetNode.colorIndex {
                        linkedEx.colorIndex = targetNode.colorIndex
                        linkedEx.updatedAt = Date()
                        try db.upsertExcerpt(linkedEx)
                    }
                }
                try graph.upsertNode(targetNode)
                try graph.acknowledgeCaptures(seenExIDs, studySetID: ssID)
            }
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

            struct ExcerptMergeOutput: Codable, Sendable {
                let targetNode: MindMapNode
                let mergedExcerptIDs: [String]
                let absorbedSecondaryNodeIDs: [String]
                let ipcSynced: Bool
            }
            let out = ExcerptMergeOutput(
                targetNode: targetNode,
                mergedExcerptIDs: excerptsToMerge.map(\.id),
                absorbedSecondaryNodeIDs: absorbedNodeIDs,
                ipcSynced: ipcSynced
            )
            try fmt.emitObject(
                out,
                quietId: targetNode.id,
                title: "Merged \(excerptsToMerge.count) Excerpts into Card",
                fields: [
                    ("Target Node ID", targetNode.id),
                    ("Title", targetNode.title),
                    ("Excerpts Linked", "\(excerptsToMerge.count)"),
                    ("Absorbed Nodes", "\(absorbedNodeIDs.count)"),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "jump-source", "source", "locate", "goto-source":
            let id = try cmd.requireID(at: 2, flags: ["excerpt", "node", "id"], label: "excerpt-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            var resolvedEx = resolveExcerpt(idOrPrefix: id, studySetID: explicitSS, in: db)
            var fallbackNode: MindMapNode? = nil
            if resolvedEx == nil,
               let node = MarginCLICommandsMindMapAndOutline.resolveNode(idOrPrefix: id, studySetID: explicitSS, in: db) {
                fallbackNode = node
                if let exID = node.excerptID {
                    resolvedEx = db.getExcerpt(id: exID)
                }
            }
            guard let ex = resolvedEx else {
                if let node = fallbackNode, let docID = node.documentID, var doc = db.getDocument(id: docID) {
                    let pIdx = max(0, min(doc.pageCount - 1, node.pageIndex ?? 0))
                    let pageBounds = MarginCLIDocInspector.resolvePageBounds(for: doc, pageIndex: pIdx)
                    let normRect = node.highlightRect.map { MarginCLIDocInspector.toNormalizedRect($0, pageBounds: pageBounds) }
                    let (ipcTriggered, _) = MarginCLISyncBridge.sendIfSocketOnline(
                        IPCRequest(
                            action: .jumpPDF,
                            studySetID: node.studySetID,
                            documentID: doc.id,
                            nodeID: node.id,
                            excerptID: nil,
                            pageIndex: pIdx,
                            highlightRect: node.highlightRect
                        ),
                        cmd: cmd
                    )
                    if !ipcTriggered {
                        doc.currentPage = pIdx
                        doc.lastOpenedAt = Date()
                        try? db.upsertDocument(doc)
                    }
                    struct NodeJumpSourcePayload: Codable, Sendable {
                        let excerptID: String?
                        let studySetID: String
                        let documentID: String
                        let documentTitle: String
                        let filePath: String
                        let format: String
                        let pageIndex: Int
                        let pageNumber: Int
                        let pageBounds: CodableRect
                        let rects: [CodableRect]
                        let unionRect: CodableRect?
                        let normalizedRect: CodableRect?
                        let linkedNodeID: String?
                        let ipcTriggered: Bool
                    }
                    let payload = NodeJumpSourcePayload(
                        excerptID: nil,
                        studySetID: node.studySetID,
                        documentID: doc.id,
                        documentTitle: doc.title,
                        filePath: doc.filePath,
                        format: doc.format.rawValue,
                        pageIndex: pIdx,
                        pageNumber: pIdx + 1,
                        pageBounds: CodableRect(pageBounds),
                        rects: node.highlightRect.map { [$0] } ?? [],
                        unionRect: node.highlightRect,
                        normalizedRect: normRect,
                        linkedNodeID: node.id,
                        ipcTriggered: ipcTriggered
                    )
                    try fmt.emitObject(
                        payload,
                        quietId: "\(doc.filePath)#page=\(pIdx + 1)",
                        title: "Jump Source Resolved (from Node)",
                        fields: [
                            ("Document", "\(doc.title) (\(doc.id))"),
                            ("File Path", doc.filePath),
                            ("Page", "P.\(pIdx + 1) (index \(pIdx))"),
                            ("Normalized Rect", normRect.map { String(format: "%.4f, %.4f, %.4f, %.4f", $0.x, $0.y, $0.width, $0.height) } ?? "—"),
                            ("IPC Pulse Triggered", "\(ipcTriggered)")
                        ]
                    )
                    return
                }
                throw MarginCLIError.notFound("Excerpt '\(id)' not found.")
            }

            guard var doc = db.getDocument(id: ex.documentID) else {
                throw MarginCLIError.notFound("Source document '\(ex.documentID)' for excerpt '\(ex.id)' not found.")
            }
            let pIdx = max(0, min(max(0, doc.pageCount - 1), ex.pageIndex))
            let pageBounds = MarginCLIDocInspector.resolvePageBounds(for: doc, pageIndex: pIdx)
            let unionRect: CodableRect? = {
                guard let first = ex.rects.first else { return nil }
                let merged = ex.rects.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
                return CodableRect(merged, isNormalized: first.isNormalized)
            }()
            let normalizedRect = unionRect.map { MarginCLIDocInspector.toNormalizedRect($0, pageBounds: pageBounds) }

            let (ipcTriggered, _) = MarginCLISyncBridge.sendIfSocketOnline(
                IPCRequest(
                    action: .jumpPDF,
                    studySetID: ex.studySetID.isEmpty ? nil : ex.studySetID,
                    documentID: doc.id,
                    nodeID: ex.linkedNodeID,
                    excerptID: ex.id,
                    pageIndex: pIdx,
                    highlightRect: unionRect
                ),
                cmd: cmd
            )
            if !ipcTriggered {
                doc.currentPage = pIdx
                doc.readingProgress = doc.pageCount > 1 ? Double(pIdx + 1) / Double(doc.pageCount) : 1.0
                doc.lastOpenedAt = Date()
                try db.upsertDocument(doc)
            }

            struct ExcerptJumpSourcePayload: Codable, Sendable {
                let excerptID: String
                let studySetID: String
                let documentID: String
                let documentTitle: String
                let filePath: String
                let format: String
                let pageIndex: Int
                let pageNumber: Int
                let pageBounds: CodableRect
                let rects: [CodableRect]
                let unionRect: CodableRect?
                let normalizedRect: CodableRect?
                let textGeometryAnchor: ReaderTextGeometryAnchor?
                let linkedNodeID: String?
                let ipcTriggered: Bool
            }
            let payload = ExcerptJumpSourcePayload(
                excerptID: ex.id,
                studySetID: ex.studySetID,
                documentID: doc.id,
                documentTitle: doc.title,
                filePath: doc.filePath,
                format: doc.format.rawValue,
                pageIndex: pIdx,
                pageNumber: pIdx + 1,
                pageBounds: CodableRect(pageBounds),
                rects: ex.rects,
                unionRect: unionRect,
                normalizedRect: normalizedRect,
                textGeometryAnchor: ex.textGeometryAnchor,
                linkedNodeID: ex.linkedNodeID,
                ipcTriggered: ipcTriggered
            )
            try fmt.emitObject(
                payload,
                quietId: "\(doc.filePath)#page=\(pIdx + 1)",
                title: "Excerpt Source Location — \(doc.title) P.\(pIdx + 1)",
                fields: [
                    ("Excerpt ID", ex.id),
                    ("Document", "\(doc.title) (\(doc.id))"),
                    ("File Path", doc.filePath),
                    ("Page", "P.\(pIdx + 1) (index \(pIdx))"),
                    ("Normalized Rect", normalizedRect.map { String(format: "%.4f, %.4f, %.4f, %.4f", $0.x, $0.y, $0.width, $0.height) } ?? "—"),
                    ("Linked Node", ex.linkedNodeID ?? "—"),
                    ("IPC Pulse Triggered", "\(ipcTriggered)")
                ]
            )

        case "cloze":
            let id = try cmd.requireID(at: 2, flags: ["excerpt", "id"], label: "excerpt-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            var resolvedExcerpt = resolveExcerpt(idOrPrefix: id, studySetID: explicitSS, in: db)
            if resolvedExcerpt == nil,
               let node = MarginCLICommandsMindMapAndOutline.resolveNode(idOrPrefix: id, studySetID: explicitSS, in: db),
               let exID = node.excerptID {
                resolvedExcerpt = db.getExcerpt(id: exID)
            }
            guard var excerpt = resolvedExcerpt else {
                throw MarginCLIError.notFound("Excerpt '\(id)' not found.")
            }
            let original = excerpt
            let linked = try linkedNode(for: original, in: graph)
            let clozeIdx = cmd.intFlag("index")
                ?? MarginWorkspaceStore.nextClozeIndex(
                    in: excerpt.effectiveClozeMarkup,
                    existingSpans: excerpt.clozeSpans
                )
            let hint = cmd.flag("hint")
            let hintPart = (hint?.isEmpty == false) ? "::\(hint!)" : ""
            if excerpt.text.contains("{{") && !excerpt.clozeSpans.isEmpty {
                excerpt.text = excerpt.effectiveClozeMarkup
                excerpt.clozeSpans.removeAll()
            }
            let hasInlineClozeMarkup = excerpt.text.contains("{{")

            if let targetSub = cmd.flag("target", "word", "answer"), !targetSub.isEmpty {
                guard let r = MarginWorkspaceStore.findUnclozedRange(
                    of: targetSub,
                    in: excerpt.text,
                    existingSpans: hasInlineClozeMarkup ? [] : excerpt.clozeSpans
                ) else {
                    throw MarginCLIError.invalidInput("Substring '\(targetSub)' not found (or already clozed) inside excerpt text.")
                }
                if hasInlineClozeMarkup {
                    let token = "{{c\(clozeIdx)::\(targetSub)\(hintPart)}}"
                    excerpt.text = (excerpt.text as NSString).replacingCharacters(in: r, with: token)
                } else {
                    excerpt.clozeSpans.append(ClozeSpan(clozeIndex: clozeIdx, location: r.location, length: r.length, answerText: targetSub, hint: hint))
                }
            } else if let rangeRaw = cmd.flag("range") {
                let nums = rangeRaw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard nums.count == 2 else {
                    throw MarginCLIError.invalidInput("Invalid --range '\(rangeRaw)'. Expected 'location,length'.")
                }
                let ns = excerpt.text as NSString
                let targetRange = NSRange(location: nums[0], length: nums[1])
                guard targetRange.location >= 0 && targetRange.length > 0 && targetRange.location + targetRange.length <= ns.length else {
                    throw MarginCLIError.invalidInput("Range \(nums[0]),\(nums[1]) out of bounds for excerpt length \(ns.length).")
                }
                let blocked = MarginWorkspaceStore.blockedClozeRanges(
                    in: excerpt.text,
                    existingSpans: hasInlineClozeMarkup ? [] : excerpt.clozeSpans
                )
                if blocked.contains(where: { NSIntersectionRange($0, targetRange).length > 0 }) {
                    throw MarginCLIError.invalidInput("Range \(nums[0]),\(nums[1]) overlaps an existing cloze inside excerpt text.")
                }
                let ans = ns.substring(with: targetRange)
                if hasInlineClozeMarkup {
                    let token = "{{c\(clozeIdx)::\(ans)\(hintPart)}}"
                    excerpt.text = ns.replacingCharacters(in: targetRange, with: token)
                } else {
                    excerpt.clozeSpans.append(ClozeSpan(clozeIndex: clozeIdx, location: targetRange.location, length: targetRange.length, answerText: ans, hint: hint))
                }
            } else if let fullMarkup = cmd.flag("text", "markup"), !fullMarkup.isEmpty {
                if !fullMarkup.contains("{{") {
                    if let r = MarginWorkspaceStore.findUnclozedRange(
                        of: fullMarkup,
                        in: excerpt.text,
                        existingSpans: hasInlineClozeMarkup ? [] : excerpt.clozeSpans
                    ), fullMarkup.count < excerpt.text.count {
                        if hasInlineClozeMarkup {
                            excerpt.text = (excerpt.text as NSString).replacingCharacters(in: r, with: "{{c\(clozeIdx)::\(fullMarkup)\(hintPart)}}")
                        } else {
                            excerpt.clozeSpans.append(ClozeSpan(clozeIndex: clozeIdx, location: r.location, length: r.length, answerText: fullMarkup, hint: hint))
                        }
                    } else if fullMarkup.count < excerpt.text.count && excerpt.text.contains(fullMarkup) {
                        throw MarginCLIError.invalidInput("Substring '\(fullMarkup)' is already clozed inside excerpt text.")
                    } else {
                        excerpt.text = "{{c\(clozeIdx)::\(fullMarkup)\(hintPart)}}"
                        excerpt.clozeSpans.removeAll()
                    }
                } else {
                    excerpt.text = fullMarkup
                    excerpt.clozeSpans.removeAll()
                }
            } else {
                let ans = excerpt.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !ans.isEmpty else {
                    throw MarginCLIError.invalidInput("Excerpt text is empty; pass --text '{{c1::answer}}'.")
                }
                let ns = excerpt.text as NSString
                let fullTrimmedRange = ns.range(of: ans)
                let blocked = MarginWorkspaceStore.blockedClozeRanges(
                    in: excerpt.text,
                    existingSpans: hasInlineClozeMarkup ? [] : excerpt.clozeSpans
                ).sorted { $0.location < $1.location }

                if blocked.isEmpty {
                    let targetRange = fullTrimmedRange.location != NSNotFound ? fullTrimmedRange : NSRange(location: 0, length: ns.length)
                    if hasInlineClozeMarkup {
                        excerpt.text = ns.replacingCharacters(in: targetRange, with: "{{c\(clozeIdx)::\(ans)\(hintPart)}}")
                    } else {
                        excerpt.clozeSpans.append(ClozeSpan(clozeIndex: clozeIdx, location: targetRange.location, length: targetRange.length, answerText: ans, hint: hint))
                    }
                } else if blocked.count == 1 && fullTrimmedRange.location != NSNotFound &&
                          blocked[0].location == fullTrimmedRange.location && blocked[0].length == fullTrimmedRange.length {
                    // Already wrapped in an outer cloze; keep idempotent.
                } else {
                    let trimSet = CharacterSet.whitespacesAndNewlines
                        .union(.punctuationCharacters)
                        .union(CharacterSet(charactersIn: "，。；：！？、（）【】「」《》"))
                    var freeSegments: [NSRange] = []
                    var cursor = 0
                    for b in blocked {
                        if b.location > cursor {
                            freeSegments.append(NSRange(location: cursor, length: b.location - cursor))
                        }
                        cursor = max(cursor, b.location + b.length)
                    }
                    if cursor < ns.length {
                        freeSegments.append(NSRange(location: cursor, length: ns.length - cursor))
                    }
                    var chosenRange: NSRange? = nil
                    for seg in freeSegments {
                        let rawSeg = ns.substring(with: seg)
                        let cleaned = rawSeg.trimmingCharacters(in: trimSet)
                        if !cleaned.isEmpty {
                            let subRange = (rawSeg as NSString).range(of: cleaned)
                            if subRange.location != NSNotFound {
                                chosenRange = NSRange(location: seg.location + subRange.location, length: subRange.length)
                                break
                            }
                        }
                    }
                    guard let validSegRange = chosenRange else {
                        throw MarginCLIError.invalidInput("Excerpt is already fully clozed; pass --text to rewrite cloze markup.")
                    }
                    let segAns = ns.substring(with: validSegRange)
                    if hasInlineClozeMarkup {
                        excerpt.text = ns.replacingCharacters(in: validSegRange, with: "{{c\(clozeIdx)::\(segAns)\(hintPart)}}")
                    } else {
                        excerpt.clozeSpans.append(ClozeSpan(clozeIndex: clozeIdx, location: validSegRange.location, length: validSegRange.length, answerText: segAns, hint: hint))
                    }
                }
            }
            excerpt.isEmphasis = true
            excerpt.updatedAt = Date()

            try editExcerpt(original, action: "添加挖空", graph: graph, db: db) {
                try db.upsertExcerpt(excerpt)
                if var node = linked {
                    node.bodyText = replacingCapturedText(in: node.bodyText, from: original.effectiveClozeMarkup, to: excerpt.effectiveClozeMarkup)
                    node.updatedAt = Date()
                    try graph.upsertNode(node)
                }
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                excerpt,
                quietId: excerpt.id,
                title: "Updated Excerpt Cloze",
                fields: [
                    ("Excerpt ID", excerpt.id),
                    ("Cloze Count", "\(excerpt.clozeSpans.count)"),
                    ("Cloze Markup", excerpt.effectiveClozeMarkup)
                ]
            )

        case "ocr", "ocr-rect":
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let langs = cmd.csvFlags("lang", "languages")

            // Mode A: Existing Excerpt ID passed (positional 2 or --excerpt/--id without --doc)
            let candidateExcerptID = cmd.flag("excerpt") ?? (cmd.flag("doc", "document", "d") == nil ? (cmd.positional(2) ?? cmd.flag("id")) : nil)
            if sub == "ocr",
               let exToken = candidateExcerptID,
               var existingExcerpt = resolveExcerpt(idOrPrefix: exToken, studySetID: explicitSS, in: db) {
                guard let doc = db.getDocument(id: existingExcerpt.documentID) else {
                    throw MarginCLIError.notFound("Source document '\(existingExcerpt.documentID)' not found.")
                }
                let original = existingExcerpt
                let linked = try linkedNode(for: original, in: graph)
                let cropOverride = try cmd.codableRectFlag("rect", "bounds") ?? existingExcerpt.rects.first
                let (recognizedText, savedPath) = try MarginCLIDocInspector.runVisionOCR(
                    doc: doc,
                    pageIndex: existingExcerpt.pageIndex,
                    cropRect: cropOverride,
                    languages: langs,
                    saveCropTo: mediaDir
                )
                existingExcerpt.ocrText = recognizedText
                existingExcerpt.kind = .ocrText
                if existingExcerpt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || cmd.hasFlag("replace-text") {
                    existingExcerpt.text = recognizedText
                }
                if existingExcerpt.imagePath == nil, let savedPath {
                    existingExcerpt.imagePath = savedPath
                }
                existingExcerpt.updatedAt = Date()

                var updatedNodeID: String? = nil
                try editExcerpt(original, action: "OCR 更新摘录", graph: graph, db: db) {
                    try db.upsertExcerpt(existingExcerpt)
                    if var node = linked {
                        if node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || node.bodyText == "图片摘录" || cmd.hasFlag("replace-text") {
                            node.bodyText = node.bodyText == "图片摘录" ? recognizedText
                                : replacingCapturedText(in: node.bodyText, from: original.effectiveClozeMarkup, to: recognizedText)
                        }
                        if node.title.hasPrefix("摘录 ·") || node.title == "图片摘录", !recognizedText.isEmpty {
                            node.title = deriveTitle(from: recognizedText, pageIndex: existingExcerpt.pageIndex)
                        }
                        if node.imagePath == nil, let img = existingExcerpt.imagePath {
                            node.imagePath = img
                        }
                        node.updatedAt = Date()
                        try graph.upsertNode(node)
                        updatedNodeID = node.id
                    }
                }
                MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

                struct ExcerptOCROutput: Codable, Sendable {
                    let excerptID: String
                    let documentID: String
                    let pageIndex: Int
                    let recognizedText: String
                    let imagePath: String?
                    let nodeID: String?
                }
                let out = ExcerptOCROutput(
                    excerptID: existingExcerpt.id,
                    documentID: doc.id,
                    pageIndex: existingExcerpt.pageIndex,
                    recognizedText: recognizedText,
                    imagePath: existingExcerpt.imagePath,
                    nodeID: updatedNodeID ?? existingExcerpt.linkedNodeID
                )
                try fmt.emitObject(
                    out,
                    quietId: recognizedText.isEmpty ? existingExcerpt.id : recognizedText,
                    title: "Excerpt Vision OCR Completed",
                    fields: [
                        ("Excerpt ID", existingExcerpt.id),
                        ("Document", "\(doc.title) · P.\(existingExcerpt.pageIndex + 1)"),
                        ("Linked Node", out.nodeID ?? "—"),
                        ("Recognized", recognizedText.isEmpty ? "(empty)" : recognizedText)
                    ]
                )
                return
            }

            // Mode B: Document + Page + Rect Vision OCR (compatible with `ocr-rect` & `excerpt ocr --doc ... --rect ...`)
            let rawDocID = try cmd.requireID(at: 2, flags: ["doc", "document", "d"], label: "doc-id or excerpt-id", allowStdinPipe: false)
            guard let doc = resolveDocument(idOrPrefix: rawDocID, in: db) else {
                throw MarginCLIError.notFound("Excerpt or Document '\(rawDocID)' not found.")
            }
            let pageIdx = max(0, min(doc.pageCount - 1, cmd.intFlag("page", "p") ?? 0))
            let crop = try cmd.codableRectFlag("rect", "bounds")
            if sub == "ocr-rect" && crop == nil {
                throw MarginCLIError.usage("Usage: aexus-margin excerpt ocr-rect --doc <doc-id> --page <n> --rect x,y,w,h [--studyset <id>] [--create-excerpt]")
            }
            let (recognizedText, croppedPath) = try MarginCLIDocInspector.runVisionOCR(
                doc: doc,
                pageIndex: pageIdx,
                cropRect: crop,
                languages: langs,
                saveCropTo: mediaDir
            )

            var createdEx: Excerpt? = nil
            var createdNode: MindMapNode? = nil
            if cmd.hasFlag("create-excerpt") || cmd.flag("studyset", "studyset-id", "s") != nil {
                let studySet = try resolveExplicitStudySetForDoc(cmd: cmd, doc: doc, db: db)
                let colorIdx = try parseExcerptColorFlag(cmd: cmd, defaultColor: 0)
                let saved = try persistCreatedExcerptAndNode(
                    cmd: cmd, db: db, fmt: fmt, doc: doc, studySet: studySet,
                    pageIdx: pageIdx, kind: .ocrText, text: recognizedText,
                    ocrText: recognizedText, imagePath: croppedPath,
                    rects: crop.map { [$0] } ?? [], colorIdx: colorIdx,
                    clozeSpans: [], titleBanner: "Created OCR Excerpt", emitOutput: false
                )
                createdEx = saved.0
                createdNode = saved.1
            }

            struct OCRRectOutput: Codable {
                let documentID: String
                let pageIndex: Int
                let rect: CodableRect?
                let recognizedText: String
                let imagePath: String?
                let excerptID: String?
                let nodeID: String?
            }
            let out = OCRRectOutput(
                documentID: doc.id,
                pageIndex: pageIdx,
                rect: crop,
                recognizedText: recognizedText,
                imagePath: croppedPath,
                excerptID: createdEx?.id,
                nodeID: createdNode?.id
            )
            try fmt.emitObject(
                out,
                quietId: createdEx?.id ?? recognizedText,
                title: "Rect Vision OCR Result",
                fields: [
                    ("Document", "\(doc.title) · P.\(pageIdx + 1)"),
                    ("Crop Image", croppedPath ?? "—"),
                    ("Excerpt ID", createdEx?.id ?? "—"),
                    ("Node ID", createdNode?.id ?? "—"),
                    ("Recognized", recognizedText.isEmpty ? "(empty)" : recognizedText)
                ]
            )

        case "delete", "rm":
            let id = try cmd.requireID(at: 2, flags: ["excerpt", "id"], label: "excerpt-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard let ex = resolveExcerpt(idOrPrefix: id, studySetID: explicitSS, in: db) else {
                throw MarginCLIError.notFound("Excerpt '\(id)' not found.")
            }
            let native = try !ex.studySetID.isEmpty && graph.hasWorkbook(studySetID: ex.studySetID)
            let linked = native ? try graph.listNodes(studySetID: ex.studySetID).filter {
                $0.excerptID == ex.id || $0.mergedExcerptIDs.contains(ex.id)
            } : []
            try editExcerpt(ex, action: "删除摘录", graph: graph, db: db) {
                let deletion = try db.recordingPDFExcerptDeletion(ex) {
                    for var node in linked {
                        let ids = ([node.excerptID].compactMap { $0 } + node.mergedExcerptIDs).filter { $0 != ex.id }
                        if node.excerptID == ex.id {
                            let next = ids.first.flatMap { db.getExcerpt(id: $0) }
                            node.documentID = next?.documentID
                            node.pageIndex = next?.pageIndex
                            node.highlightRect = next?.rects.first
                        }
                        node.excerptID = ids.first
                        node.mergedExcerptIDs = Array(ids.dropFirst())
                        node.updatedAt = Date()
                        try graph.upsertNode(node)
                    }
                    try db.deleteExcerpt(id: ex.id)
                }
                if let deletion { try MarginCLIUndoCommand.recordPDFExcerptDeletion(deletion, for: ex, in: db) }
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct DelEx: Codable { let id: String; let deleted: Bool }
            try fmt.emitObject(DelEx(id: ex.id, deleted: true), quietId: ex.id, title: "Deleted Excerpt", fields: [("ID", ex.id)])

        default:
            throw MarginCLIError.usage(
                "Unknown 'excerpt' subcommand '\(sub)'. Expected: list | create-text | create-rect | create-clip | export-clip | ocr | color | cloze | comment-add | merge | delete | jump-source | create"
            )
        }
    }

    private static func linkedNode(for source: Excerpt, in graph: MarginCLIStudyGraph) throws -> MindMapNode? {
        guard !source.studySetID.isEmpty else { return nil }
        if let id = source.linkedNodeID, let node = try graph.getNode(id: id, studySetID: source.studySetID) { return node }
        guard try graph.hasWorkbook(studySetID: source.studySetID) else { return nil }
        return try graph.listNodes(studySetID: source.studySetID).first { $0.excerptID == source.id || $0.mergedExcerptIDs.contains(source.id) }
    }

    private static func editExcerpt(_ source: Excerpt, action: String, graph: MarginCLIStudyGraph,
                                    db: MarginDatabase, inserting: Bool = false, _ change: () throws -> Void) throws {
        func apply() throws {
            if !inserting, db.getExcerpt(id: source.id) != source {
                throw MarginCLIError.executionFailed("The excerpt changed before this edit could be saved.")
            }
            try change()
        }
        if source.studySetID.isEmpty {
            try db.inTransaction {
                let undoID = try MarginCLIUndoCommand.recordOfflineSnapshotChecked(in: db, studySetID: "", documentID: source.documentID, actionName: action)
                try apply()
                try MarginCLIUndoCommand.finishVirtualRowSnapshot(id: undoID, studySetID: "", documentID: source.documentID, in: db)
            }
        } else {
            graph.recordUndo(studySetID: source.studySetID, actionName: action)
            try graph.transaction { try apply() }
        }
    }

    private static func replacingCapturedText(in body: String, from old: String, to new: String) -> String {
        guard !new.isEmpty else { return body }
        if body.isEmpty || body == old { return new }
        let separator = "\n\n"
        var padded = separator + body + separator
        if !old.isEmpty, let range = padded.range(of: separator + old + separator) {
            padded.replaceSubrange(range, with: separator + new + separator)
            return String(padded.dropFirst(separator.count).dropLast(separator.count))
        }
        return padded.contains(separator + new + separator) ? body : body + separator + new
    }

    private static func resolveExcerptTargetDocument(cmd: MarginCLIParsedCommand, db: MarginDatabase) throws -> MarginDocument {
        if let rawDocID = cmd.flag("doc", "document", "d") {
            guard let resolved = resolveDocument(idOrPrefix: rawDocID, in: db), !resolved.isTrashed else {
                throw MarginCLIError.notFound("Document '\(rawDocID)' not found.")
            }
            return resolved
        }
        if let rawSS = cmd.flag("studyset", "studyset-id", "s") {
            guard let studySet = resolveStudySet(idOrPrefix: rawSS, in: db), !studySet.isTrashed else {
                throw MarginCLIError.notFound("StudySet '\(rawSS)' not found.")
            }
            guard let activeDocumentID = studySet.activeDocumentID ?? studySet.documentIDs.first,
                  let document = db.getDocument(id: activeDocumentID), !document.isTrashed else {
                throw MarginCLIError.notFound("StudySet '\(rawSS)' has no available document.")
            }
            return document
        }
        throw MarginCLIError.usage("Specify --doc <id> for a document excerpt, or --studyset <id> for an explicit study excerpt.")
    }

    private static func parseExcerptColorFlag(cmd: MarginCLIParsedCommand, defaultColor: Int) throws -> Int {
        guard let raw = cmd.flag("color", "c") else { return defaultColor }
        guard let parsed = MarginCLISyncBridge.parseColorIndex(raw) else {
            throw MarginCLIError.invalidInput("Invalid color '\(raw)'. Expected index 0..15 or MN4 swatch name.")
        }
        return parsed
    }

    @discardableResult
    private static func persistCreatedExcerptAndNode(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter,
        doc: MarginDocument,
        studySet: StudySet?,
        pageIdx: Int,
        kind: ExcerptKind,
        text: String,
        ocrText: String?,
        imagePath: String?,
        rects: [CodableRect],
        colorIdx: Int,
        clozeSpans: [ClozeSpan],
        titleBanner: String,
        mediaRange: MediaTimeRange? = nil,
        emitOutput: Bool = true
    ) throws -> (Excerpt, MindMapNode?) {
        let graph = MarginCLIStudyGraph(database: db)
        let explicitParentFlag = cmd.flag("parent-node", "parent")
        if studySet == nil && (cmd.boolValue("auto-node") == true || explicitParentFlag != nil) {
            throw MarginCLIError.usage("Mind map insertion requires --studyset <id>; document excerpts never create nodes automatically.")
        }
        let autoNode = studySet.map { cmd.boolValue("auto-node") ?? $0.autoAddToMindMap } ?? false
        let commentText = cmd.flag("comment").flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        let ownerID = studySet?.id ?? ""
        var excerpt = Excerpt(
            studySetID: ownerID,
            documentID: doc.id,
            pageIndex: pageIdx,
            kind: kind,
            text: text,
            ocrText: ocrText,
            imagePath: imagePath,
            rects: rects,
            colorIndex: colorIdx,
            clozeSpans: clozeSpans,
            tags: normalizeTags(cmd.csvFlags("tags", "tag")),
            isEmphasis: !clozeSpans.isEmpty,
            commentText: autoNode ? nil : commentText,
            mediaRange: mediaRange
        )

        var createdNode: MindMapNode? = nil
        if autoNode, let studySet {
            let existingNodes = try graph.listNodes(studySetID: studySet.id)
            let (parentID, parentNode, resolvedOwnerID) = try resolveParentAndChildMindMapScope(
                explicitParentRaw: explicitParentFlag, in: existingNodes, studySetID: studySet.id, graph: graph
            )
            let rawTitle = cmd.flag("title") ?? deriveTitle(from: text, pageIndex: pageIdx)
            let siblings = existingNodes.filter { $0.parentID == parentID && $0.childMindMapOwnerID == resolvedOwnerID }
            var comments: [CommentBlock] = []
            if let cText = cmd.flag("comment"), !cText.isEmpty {
                comments.append(CommentBlock(kind: .plainText, content: cText))
            }
            let node = MindMapNode(
                studySetID: studySet.id,
                parentID: parentID,
                childMindMapOwnerID: resolvedOwnerID,
                title: rawTitle,
                bodyText: excerpt.effectiveClozeMarkup,
                excerptID: excerpt.id,
                documentID: doc.id,
                pageIndex: pageIdx,
                highlightRect: rects.first,
                imagePath: imagePath,
                comments: comments,
                tags: excerpt.tags,
                colorIndex: colorIdx,
                x: (parentNode?.x ?? 80) + 290,
                y: (siblings.last?.y ?? (parentNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 116),
                sortOrder: siblings.count
            )
            excerpt.linkedNodeID = node.id
            createdNode = node
        }

        try editExcerpt(excerpt, action: "新建摘录", graph: graph, db: db, inserting: true) {
            guard let currentDocument = db.getDocument(id: doc.id), !currentDocument.isTrashed else {
                throw MarginCLIError.notFound("Document '\(doc.id)' is no longer available.")
            }
            if let mediaRange {
                guard currentDocument.filePath == doc.filePath,
                      let info = currentDocument.mediaInfo, mediaRange.isContained(in: info) else {
                    throw MarginMediaError.invalidRange
                }
            }
            if let studySet {
                guard let currentStudySet = db.getStudySet(id: studySet.id), !currentStudySet.isTrashed else {
                    throw MarginCLIError.notFound("StudySet '\(studySet.id)' is no longer available.")
                }
            }
            try db.upsertExcerpt(excerpt)
            if let createdNode {
                try graph.upsertNode(createdNode)
                try graph.acknowledgeCaptures([excerpt.id], studySetID: ownerID)
            }
        }
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

        if emitOutput {
            struct ExcerptCreateOutput: Codable {
                let excerpt: Excerpt
                let linkedNode: MindMapNode?
            }
            let out = ExcerptCreateOutput(excerpt: excerpt, linkedNode: createdNode)
            try fmt.emitObject(
                out,
                quietId: excerpt.id,
                title: titleBanner,
                fields: [
                    ("Excerpt ID", excerpt.id),
                    ("Kind", excerpt.kind.rawValue),
                    ("Scope", studySet?.id ?? "document-local"),
                    ("Document", "\(doc.title) · \(mediaRange?.label ?? "P.\(pageIdx + 1)")"),
                    ("Color", fmt.colorChip(colorIdx, hex: MarginTokens.swatch(colorIdx).base.hexString)),
                    ("Linked Node", createdNode?.id ?? "—"),
                    ("Image Crop", excerpt.imagePath ?? "—"),
                    ("Note", excerpt.commentText ?? "—"),
                    ("Text", String(excerpt.effectiveClozeMarkup.prefix(96)))
                ]
            )
        }
        return (excerpt, createdNode)
    }

    private static func resolveParentAndChildMindMapScope(
        explicitParentRaw: String?,
        in existingNodes: [MindMapNode],
        studySetID: String,
        graph: MarginCLIStudyGraph
    ) throws -> (parentID: String?, parentNode: MindMapNode?, childMindMapOwnerID: String?) {
        if let raw = explicitParentRaw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let lower = raw.lowercased()
            if lower == "root" || lower == "none" {
                return (nil, nil, nil)
            }
            guard let resolvedParent = try graph.resolveNode(idOrPrefix: raw, studySetID: studySetID) else {
                throw MarginCLIError.notFound("Parent node '\(raw)' was not found or ambiguous in StudySet '\(studySetID)'.")
            }
            let ownerID: String? = resolvedParent.hasChildMindMap ? resolvedParent.id : resolvedParent.childMindMapOwnerID
            return (resolvedParent.id, resolvedParent, ownerID)
        }
        let defaultMainRoot = existingNodes.first(where: { $0.parentID == nil && $0.childMindMapOwnerID == nil })
        let ownerID: String? = defaultMainRoot.flatMap { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID }
        return (defaultMainRoot?.id, defaultMainRoot, ownerID)
    }

    private static func deriveTitle(from text: String, pageIndex: Int) -> String {
        MarginTokens.deriveExcerptCardTitle(from: text, pageIndex: pageIndex, fallbackPrefix: "摘录")
    }

}
