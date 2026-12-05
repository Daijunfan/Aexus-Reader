import Foundation
import AppKit
import PDFKit
import MarginCore
import MarginUI
import ReaderEngine
import MindMapEngine
import ReviewEngine

/// Background-only acceptance commands. Every run owns a temporary workspace;
/// neither a default user database nor the live GUI socket is opened.
public enum MarginCLISelfTestCommand {
    public static func run(cmd: MarginCLIParsedCommand, fmt: MarginCLIFormatter) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "interaction"
        let names: [String]
        switch sub {
        case "all": names = ["scroll", "click", "formats", "perf", "snapshots"]
        case "interaction", "interactions": names = ["scroll", "click"]
        case "scroll", "reader": names = ["scroll"]
        case "click", "clicks": names = ["click"]
        case "formats", "format": names = ["formats"]
        case "perf", "performance": names = ["perf"]
        case "snapshots", "visual": names = ["snapshots"]
        default:
            throw MarginCLIError.usage("Usage: aexus-margin selftest <interaction|scroll|click|formats|perf|snapshots|all> [--fixture-dir PATH] [--snapshot-dir PATH] [--json]")
        }
        guard Thread.isMainThread else {
            throw MarginCLIError.executionFailed("Headless selftests must run on the main thread.")
        }
        let results: [SelfTestResult] = MainActor.assumeIsolated {
            HeadlessUISnapshotEngine.ensureHeadlessProhibited()
            return names.map { name in
                let started = DispatchTime.now().uptimeNanoseconds
                do {
                    let outcome: (Bool, DiagnosticJSON)
                    switch name {
                    case "scroll":
                        let pages = try integerOption(cmd, "pages", default: 500, allowed: 2...10_000)
                        let report = try ReaderInteractionDiagnostics.run(pageCount: pages)
                        outcome = (report.passed, try DiagnosticJSON.capture(report))
                    case "click":
                        let report = try LibraryInteractionDiagnostics.run()
                        outcome = (report.passed, try DiagnosticJSON.capture(report))
                    case "formats":
                        let report = try checkFormats(cmd: cmd)
                        outcome = (report.passed, try DiagnosticJSON.capture(report))
                    case "perf":
                        let report = try checkPerformance(cmd: cmd)
                        outcome = (report.passed, try DiagnosticJSON.capture(report))
                    case "snapshots":
                        guard let raw = cmd.flag("snapshot-dir", "snapshots") else {
                            throw MarginCLIError.usage("selftest snapshots requires --snapshot-dir PATH containing the final PNG and .bounds.json matrix.")
                        }
                        let rawScenes = cmd.csvFlags("scene", "scenes")
                        let scenes: [HeadlessSnapshotScene] = try rawScenes.isEmpty || rawScenes == ["all"]
                            ? HeadlessSnapshotScene.allCases : rawScenes.map {
                                guard let value = HeadlessSnapshotScene(rawValue: $0) else {
                                    throw MarginCLIError.invalidInput("Unknown snapshot scene '\($0)'.")
                                }
                                return value
                            }
                        let rawThemes = cmd.csvFlags("theme", "themes")
                        let themes: [ThemePreset] = try rawThemes.isEmpty || rawThemes == ["all"]
                            ? ThemePreset.allCases : rawThemes.map {
                                guard let value = ThemePreset(rawValue: $0) else {
                                    throw MarginCLIError.invalidInput("Unknown theme '\($0)'.")
                                }
                                return value
                            }
                        let report = try HeadlessSnapshotMatrixAudit.validate(
                            directoryURL: URL(fileURLWithPath: MarginCLIPaths.expand(raw), isDirectory: true),
                            scenes: scenes, themes: themes
                        )
                        outcome = (report.passed, try DiagnosticJSON.capture(report))
                    default:
                        throw MarginCLIError.executionFailed("Unknown selftest route.")
                    }
                    return SelfTestResult(name: name, passed: outcome.0,
                                          elapsedMs: elapsedMilliseconds(since: started), evidence: outcome.1)
                } catch {
                    return SelfTestResult(name: name, passed: false,
                                          elapsedMs: elapsedMilliseconds(since: started),
                                          evidence: .object(["error": .string(error.localizedDescription)]))
                }
            }
        }
        let report = SelfTestBatchReport(
            passed: results.allSatisfy(\.passed),
            tests: results,
            scope: "Local isolated acceptance with prohibited AppKit activation. Each evidence object states its actual measurement scope. Offscreen CPU timings do not verify compositor or physical 120Hz refresh."
        )
        if let rawOutput = cmd.flag("out", "output") {
            let output = URL(fileURLWithPath: MarginCLIPaths.expand(rawOutput))
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: output, options: .atomic)
        }
        try fmt.emitObject(
            report, quietId: report.passed ? "passed" : "failed", title: "Background Acceptance Selftest",
            fields: results.map { ($0.name, "\($0.passed ? "PASS" : "FAIL") · \(String(format: "%.2f", $0.elapsedMs)) ms") },
            sections: [("Scope", report.scope)]
        )
        guard report.passed else {
            throw MarginCLIError.executionFailed("Selftest failed: \(results.filter { !$0.passed }.map(\.name).joined(separator: ", ")). Structured evidence was emitted before this error.")
        }
    }

    @MainActor
    private static func checkFormats(cmd: MarginCLIParsedCommand) throws -> FormatSelfTestReport {
        guard let fixturePath = cmd.flag("fixture-dir", "fixtures") else {
            throw MarginCLIError.usage("selftest formats requires --fixture-dir PATH with real sample documents.")
        }
        let rawRequired = cmd.csvFlags("require-ext", "require-extensions")
        let required = Set(rawRequired.isEmpty
            ? ["pdf", "epub", "md", "txt", "rtf", "html", "docx", "csv", "png"]
            : rawRequired.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        let providers = MarginCLIDocumentFormatProvider.registeredProviders()
        let files = try MarginCLICommandsDocAndExcerpt.expandImportCandidateURLs(
            [fixturePath], providers: providers
        )
        let found = Set(files.map { $0.pathExtension.lowercased() })
        let missing = required.subtracting(found).sorted()
        let records: [FormatFixtureResult] = try HeadlessUISnapshotEngine.withIsolatedSnapshotStore(
            sourceDatabasePath: nil, sourceMediaDirectoryURL: nil, isDemo: false
        ) { store, temporary in
            let database = store.database
            return files.map { file in
                autoreleasepool {
                    let started = DispatchTime.now().uptimeNanoseconds
                    var result = FormatFixtureResult(path: file.path, fileExtension: file.pathExtension.lowercased())
                    do {
                        guard let provider = providers.first(where: { $0.supports(file) }) else {
                            throw MarginCLIError.invalidInput("No registered provider accepted this fixture.")
                        }
                        let id = UUID().uuidString
                        let metadata = try provider.inspectDocument(
                            at: file, documentID: id, mediaDirectory: database.mediaDirectoryURL,
                            extractPageTextsLimit: 8
                        )
                        let document = MarginDocument(
                            id: id, title: metadata.title,
                            filePath: metadata.renderedFilePath ?? file.path,
                            coverImagePath: metadata.coverImagePath, format: metadata.format,
                            pageCount: metadata.pageCount, fileSize: metadata.fileSize,
                            originalFilePath: metadata.originalFilePath,
                            conversionWarnings: metadata.conversionWarnings.isEmpty ? nil : metadata.conversionWarnings
                        )
                        result.renderingFamily = document.format.rawValue
                        result.pageCount = document.pageCount
                        result.converted = metadata.renderedFilePath != nil
                        result.warnings = metadata.conversionWarnings
                        guard FileManager.default.fileExists(atPath: document.filePath) else {
                            throw MarginCLIError.executionFailed("The provider returned a missing reading file.")
                        }
                        result.originalPreserved = FileManager.default.fileExists(
                            atPath: document.originalFilePath ?? file.path
                        )
                        guard result.originalPreserved else {
                            throw MarginCLIError.executionFailed("The original file was not preserved.")
                        }
                        try database.upsertDocument(document)
                        for (page, text) in metadata.pageTexts {
                            guard (0..<document.pageCount).contains(page) else {
                                throw MarginCLIError.executionFailed("The provider returned text for an invalid page.")
                            }
                            try database.upsertDocumentPageText(
                                documentID: id, documentTitle: document.title, pageIndex: page, rawText: text
                            )
                        }
                        var sampleText = ""
                        var samplePage = 0
                        for page in 0..<min(8, document.pageCount) {
                            let text = MarginCLIDocInspector.extractSinglePageRawText(for: document, pageIndex: page)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if !text.isEmpty {
                                sampleText = text
                                samplePage = page
                                break
                            }
                        }
                        if sampleText.isEmpty, document.format == .image || document.format == .pdf {
                            let recognized = try MarginCLIDocInspector.runVisionOCR(
                                doc: document, pageIndex: 0, cropRect: nil, languages: ["en-US", "zh-Hans"]
                            )
                            sampleText = recognized.0.trimmingCharacters(in: .whitespacesAndNewlines)
                            result.usedVisionOCR = true
                        }
                        guard !sampleText.isEmpty else {
                            throw MarginCLIError.executionFailed("No native text or Vision OCR text could be extracted from the sample.")
                        }
                        result.extractedCharacterCount = sampleText.count
                        let render = try MarginCLIDocInspector.renderDocumentPagePNG(
                            doc: document, pageIndex: samplePage, scale: 2,
                            theme: .lightWhite, db: database,
                            destinationURL: temporary.appendingPathComponent("fixture-\(id).png")
                        )
                        guard render.widthPixels > 0, render.heightPixels > 0, render.sizeBytes > 0 else {
                            throw MarginCLIError.executionFailed("Page rendering produced an empty image.")
                        }
                        result.renderedPixelWidth = render.widthPixels
                        result.renderedPixelHeight = render.heightPixels
                        let study = StudySet(
                            title: "Acceptance \(file.lastPathComponent)",
                            documentIDs: [id], activeDocumentID: id
                        )
                        var excerpt = Excerpt(
                            studySetID: study.id, documentID: id, pageIndex: samplePage,
                            kind: result.usedVisionOCR ? .ocrText : .text,
                            text: String(sampleText.prefix(500)),
                            ocrText: result.usedVisionOCR ? sampleText : nil
                        )
                        let node = MindMapNode(
                            studySetID: study.id, title: String(sampleText.prefix(64)),
                            bodyText: excerpt.text, excerptID: excerpt.id,
                            documentID: id, pageIndex: samplePage
                        )
                        excerpt.linkedNodeID = node.id
                        try database.inTransaction {
                            try database.upsertStudySet(study)
                            try database.upsertExcerpt(excerpt)
                            try database.upsertNode(node)
                        }
                        result.excerptPersisted = database.listExcerpts(studySetID: study.id)
                            .contains { $0.id == excerpt.id && $0.text == excerpt.text && $0.linkedNodeID == node.id }
                        result.nodePersisted = database.listNodes(studySetID: study.id)
                            .contains { $0.id == node.id && $0.excerptID == excerpt.id }
                        let cards = try ReviewEngineServices.generateFlashcards(
                            studySetID: study.id, deckName: study.title, database: database
                        )
                        result.reviewCardCount = cards.count
                        result.passed = result.excerptPersisted && result.nodePersisted && result.reviewCardCount > 0
                        if !result.passed { result.error = "Excerpt, linked node or review-card round trip failed." }
                    } catch {
                        result.error = error.localizedDescription
                        result.passed = false
                    }
                    result.elapsedMs = elapsedMilliseconds(since: started)
                    return result
                }
            }
        }
        return FormatSelfTestReport(
            passed: !records.isEmpty && missing.isEmpty && records.allSatisfy(\.passed),
            requiredExtensions: required.sorted(), missingExtensions: missing, fixtures: records,
            scope: "Real provider import into a temporary database, reopening reading data, text extraction (Vision OCR fallback for scans), 2x first-readable-page rendering, persisted linked excerpt/node and review-card generation. It does not assert lossless layout fidelity or interactive GUI selection; conversion warnings are preserved."
        )
    }

    @MainActor
    private static func checkPerformance(cmd: MarginCLIParsedCommand) throws -> PerformanceSelfTestReport {
        let pages = try integerOption(cmd, "pages", default: 500, allowed: 2...10_000)
        let nodeCount = try integerOption(cmd, "nodes", default: 2000, allowed: 10...50_000)
        let samples = try integerOption(cmd, "samples", default: 120, allowed: 1...10_000)
        let warmup = try integerOption(cmd, "warmup", default: 120, allowed: 1...1_000)
        let motion = cmd.boolValue("motion") ?? true
        let budget = try positiveOption(cmd, "budget-ms", default: 8.33)
        let rssLimit = try positiveOption(cmd, "max-rss-mib", default: 300)
        let zoom = try positiveOption(cmd, "zoom", default: 0.5)
        let minimumVisible = try integerOption(cmd, "min-visible", default: min(16, nodeCount), allowed: 1...50_000)
        guard zoom >= 0.15, zoom <= 4, minimumVisible <= nodeCount else {
            throw MarginCLIError.invalidInput("--zoom must be in 0.15...4 and --min-visible must not exceed --nodes.")
        }

        return try HeadlessUISnapshotEngine.withIsolatedSnapshotStore(
            sourceDatabasePath: nil, sourceMediaDirectoryURL: nil, isDemo: false
        ) { store, temporary in
            let pdfURL = temporary.appendingPathComponent("stress-\(pages).pdf")
            try MarginCLIStressGenerator.generateAcademicPDF(pageCount: pages, outputURL: pdfURL)
            let document = MarginDocument(title: "Performance PDF", filePath: pdfURL.path, pageCount: pages)
            let study = StudySet(title: "Performance 2000-node canvas", documentIDs: [document.id],
                                 activeDocumentID: document.id, layoutStyle: .treeRight)
            var nodes = [MindMapNode(studySetID: study.id, title: "Performance root",
                                     documentID: document.id, pageIndex: 0)]
            nodes.reserveCapacity(nodeCount)
            for index in 1..<nodeCount {
                let parent = index <= 16 ? nodes[0].id : nodes[(index - 1) / 4].id
                nodes.append(MindMapNode(
                    studySetID: study.id, parentID: parent,
                    title: "Concept \(index)", bodyText: "Viewport sample \(index) · local document excerpt.",
                    documentID: document.id, pageIndex: index % pages,
                    colorIndex: index % 16, sortOrder: index
                ))
            }
            let laidOut = MindMapEngineServices.computeLayout(style: .treeRight, nodes: nodes)
            try store.database.inTransaction {
                try store.database.upsertDocument(document)
                try store.database.upsertStudySet(study)
                for node in laidOut { try store.database.upsertNode(node) }
            }
            store.reloadAll()
            store.openStudySet(study)
            // Keep an actual PDFKit document and laid-out viewport resident during
            // the production canvas draw measurement. No NSWindow is ordered.
            guard let pdf = PDFDocument(url: pdfURL), pdf.pageCount == pages else {
                throw MarginCLIError.executionFailed("The stress PDF could not be reopened with its expected page count.")
            }
            let pdfView = PDFView(frame: CGRect(x: 0, y: 0, width: 660, height: 780))
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
            pdfView.document = pdf
            pdfView.autoScales = true
            pdfView.layoutDocumentView()
            defer { pdfView.document = nil }
            let rssWithPDF = MarginTelemetryService.currentMemoryUsageMB().rssMB
            let drawing = try MindMapOffscreenBenchmark.run(
                store: store, samples: samples, warmupFrames: warmup,
                zoomScale: CGFloat(zoom), motion: motion, preferDenseViewport: true
            )
            withExtendedLifetime(pdfView) {}
            var issues: [String] = []
            if !drawing.p95Ms.isFinite || drawing.p95Ms > budget {
                issues.append("Warm offscreen canvas p95 \(drawing.p95Ms)ms exceeds \(budget)ms.")
            }
            if !drawing.cacheWarmupComplete {
                issues.append("The measured cache was not fully warm; raster work remains in timed samples.")
            }
            if drawing.visibleNodeCount < minimumVisible {
                issues.append("Actual initial viewport contains only \(drawing.visibleNodeCount) cards; at least \(minimumVisible) are required.")
            }
            if drawing.totalNodeCount != nodeCount {
                issues.append("The active canvas did not contain all requested nodes.")
            }
            if let peak = drawing.rssSampledPeakBytes {
                if Double(peak) / 1_048_576 > rssLimit {
                    issues.append("Sampled resident memory exceeds \(rssLimit) MiB.")
                }
            } else {
                issues.append("Resident-memory measurement is unavailable.")
            }
            return PerformanceSelfTestReport(
                passed: issues.isEmpty, pdfPageCount: pdf.pageCount, requestedNodeCount: nodeCount,
                budgetMilliseconds: budget, rssLimitMiB: rssLimit, rssWithPDFMiB: rssWithPDF,
                canvas: drawing, issues: issues,
                scope: "A real generated PDF is opened and laid out in PDFKit while the production mind-map offscreen draw benchmark runs. p95 and sampled process RSS have explicit thresholds. PDF scroll/pinch correctness is a separate selftest scroll measurement. No GPU, display-compositor, official-app comparison or physical refresh-rate claim."
            )
        }
    }

    private static func integerOption(
        _ cmd: MarginCLIParsedCommand, _ name: String, default fallback: Int, allowed: ClosedRange<Int>
    ) throws -> Int {
        guard let raw = cmd.flag(name) else {
            guard !cmd.hasFlag(name) else { throw MarginCLIError.usage("--\(name) requires an integer.") }
            return fallback
        }
        guard let value = Int(raw), allowed.contains(value) else {
            throw MarginCLIError.invalidInput("--\(name) must be in \(allowed.lowerBound)...\(allowed.upperBound).")
        }
        return value
    }

    private static func positiveOption(
        _ cmd: MarginCLIParsedCommand, _ name: String, default fallback: Double
    ) throws -> Double {
        guard let raw = cmd.flag(name) else {
            guard !cmd.hasFlag(name) else { throw MarginCLIError.usage("--\(name) requires a number.") }
            return fallback
        }
        guard let value = Double(raw), value.isFinite, value > 0 else {
            throw MarginCLIError.invalidInput("--\(name) must be finite and positive.")
        }
        return value
    }

    private static func elapsedMilliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
}

private struct SelfTestBatchReport: Encodable {
    let passed: Bool
    let tests: [SelfTestResult]
    let scope: String
}

private struct SelfTestResult: Encodable {
    let name: String
    let passed: Bool
    let elapsedMs: Double
    let evidence: DiagnosticJSON
}

private struct FormatFixtureResult: Encodable {
    let path: String
    let fileExtension: String
    var passed = false
    var renderingFamily: String?
    var pageCount = 0
    var converted = false
    var originalPreserved = false
    var usedVisionOCR = false
    var extractedCharacterCount = 0
    var renderedPixelWidth = 0
    var renderedPixelHeight = 0
    var excerptPersisted = false
    var nodePersisted = false
    var reviewCardCount = 0
    var warnings: [String] = []
    var error: String?
    var elapsedMs = 0.0
}

private struct FormatSelfTestReport: Encodable {
    let passed: Bool
    let requiredExtensions: [String]
    let missingExtensions: [String]
    let fixtures: [FormatFixtureResult]
    let scope: String
}

private struct PerformanceSelfTestReport: Encodable {
    let passed: Bool
    let pdfPageCount: Int
    let requestedNodeCount: Int
    let budgetMilliseconds: Double
    let rssLimitMiB: Double
    let rssWithPDFMiB: Double
    let canvas: MindMapOffscreenBenchmarkReport
    let issues: [String]
    let scope: String
}

/// Preserve diagnostic reports as nested JSON, rather than escaping the JSON
/// inside a string or discarding engine-specific measurements.
private indirect enum DiagnosticJSON: Codable {
    case object([String: DiagnosticJSON])
    case array([DiagnosticJSON])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    static func capture<T: Encodable>(_ value: T) throws -> DiagnosticJSON {
        try JSONDecoder().decode(DiagnosticJSON.self, from: JSONEncoder().encode(value))
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: DiagnosticJSON].self) { self = .object(value) }
        else { self = .array(try container.decode([DiagnosticJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}
