import Foundation
import PDFKit
import MarginCore
import MarginUI
import ReaderEngine

/// Standalone conversion deliberately bypasses the library database and GUI IPC.
public enum MarginCLIDocumentConversionCommand {
    public static func run(cmd: MarginCLIParsedCommand, fmt: MarginCLIFormatter) throws {
        if cmd.positional(1)?.lowercased() == "formats" {
            let rows = DocumentFormat.supportedFileExtensions.sorted().map { ext in
                DocumentFormatCapability(
                    fileExtension: ext,
                    renderingFamily: DocumentFormat.detect(from: URL(fileURLWithPath: "sample.\(ext)")).rawValue,
                    localConversionRequired: DocumentFormat.convertibleFileExtensions.contains(ext),
                    directoryPackage: DocumentFormat.documentPackageExtensions.contains(ext)
                )
            }
            try fmt.emitList(
                rows, quietIds: rows.map(\.fileExtension),
                headers: ["EXTENSION", "RENDERER", "CONVERSION", "PACKAGE"],
                rows: rows.map { [$0.fileExtension, $0.renderingFamily,
                                 $0.localConversionRequired ? "local PDF cache" : "native",
                                 $0.directoryPackage ? "yes" : "no"] },
                footer: "Provider admission is shared with import/drop. Actual decoding depends on file content and native codecs; conversion warnings are returned with each imported document. Study exchange packages use the import command."
            )
            return
        }
        guard let rawSource = cmd.positional(2) ?? cmd.flag("file", "path"),
              let rawOutput = cmd.flag("out", "output", "o") else {
            throw MarginCLIError.usage("Usage: aexus-margin doc convert <source> --out <reading.pdf> [--json]")
        }
        let source = URL(fileURLWithPath: MarginCLIPaths.expand(rawSource)).standardizedFileURL
        let output = URL(fileURLWithPath: MarginCLIPaths.expand(rawOutput)).standardizedFileURL
        guard output.pathExtension.lowercased() == "pdf" else {
            throw MarginCLIError.invalidInput("doc convert currently creates PDF reading files; --out must end in .pdf.")
        }
        guard source.resolvingSymlinksInPath() != output.resolvingSymlinksInPath() else {
            throw MarginCLIError.invalidInput("The output must differ from the original source.")
        }
        guard DocumentFormat.isSupported(source) else {
            throw MarginCLIError.invalidInput("Unsupported document extension '\(source.pathExtension)'. Use doc formats for the provider catalog.")
        }
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw MarginCLIError.notFound("Source file not found: \(source.path)")
        }
        guard Thread.isMainThread else {
            throw MarginCLIError.executionFailed("Native document conversion must be dispatched on the main thread.")
        }

        let temporary = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aexus_document_conversion_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let started = DispatchTime.now().uptimeNanoseconds
        let report: DocumentConversionReport = try MainActor.assumeIsolated {
            HeadlessUISnapshotEngine.ensureHeadlessProhibited()
            var conversionSource = source
            var supplementalWarnings: [String] = []
            if source.pathExtension.lowercased() == "epub" {
                guard let book = NativeEPUBParser.parseBook(at: source), !book.sections.isEmpty else {
                    throw MarginCLIError.invalidInput("The EPUB contains no readable chapters.")
                }
                let text = book.sections.map { $0.plainText }.joined(separator: "\n\n")
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw MarginCLIError.invalidInput("The EPUB chapters contain no extractable text.")
                }
                conversionSource = temporary.appendingPathComponent(source.deletingPathExtension().lastPathComponent + ".txt")
                try text.write(to: conversionSource, atomically: true, encoding: .utf8)
                supplementalWarnings.append("EPUB-to-PDF reflows chapter text; CSS layout and embedded media are retained only in the untouched original EPUB.")
            }
            let converted = try UniversalDocumentConverter.convert(
                at: conversionSource, documentID: UUID().uuidString, mediaDirectory: temporary
            )
            guard let pdf = PDFDocument(url: converted.renderedFileURL), pdf.pageCount > 0 else {
                throw MarginCLIError.executionFailed("The converter did not produce a readable PDF.")
            }
            let searchable = (0..<pdf.pageCount).reduce(0) { count, index in
                count + ((pdf.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? 1 : 0)
            }
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Data(contentsOf: converted.renderedFileURL)
            try data.write(to: output, options: .atomic)
            var warnings = supplementalWarnings + converted.warnings
            if searchable == 0 {
                warnings.append("No embedded text was found. Vision OCR remains available after import for scanned/image pages.")
            }
            return DocumentConversionReport(
                sourcePath: source.path, outputPath: output.path, pageCount: pdf.pageCount,
                searchablePageCount: searchable, sizeBytes: data.count,
                elapsedMs: Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000,
                originalPreserved: FileManager.default.fileExists(atPath: source.path), warnings: warnings
            )
        }
        try fmt.emitObject(
            report, quietId: report.outputPath, title: "Local PDF Conversion",
            fields: [
                ("Original", report.sourcePath),
                ("Reading PDF", report.outputPath),
                ("Pages", "\(report.pageCount) total · \(report.searchablePageCount) with embedded text"),
                ("Bytes", "\(report.sizeBytes)"),
                ("Original Preserved", "\(report.originalPreserved)")
            ],
            sections: report.warnings.isEmpty ? [] : [("Conversion Notes", report.warnings.joined(separator: "\n"))]
        )
    }
}

private struct DocumentFormatCapability: Encodable {
    let fileExtension: String
    let renderingFamily: String
    let localConversionRequired: Bool
    let directoryPackage: Bool
}

private struct DocumentConversionReport: Encodable {
    let sourcePath: String
    let outputPath: String
    let pageCount: Int
    let searchablePageCount: Int
    let sizeBytes: Int
    let elapsedMs: Double
    let originalPreserved: Bool
    let warnings: [String]
}
