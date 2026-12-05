import Foundation
import AppKit
import PDFKit

/// Registry provider shared by GUI, drag/drop and CLI. Office/web source files
/// become ordinary PDF reader documents, so all excerpt, OCR, annotation,
/// mind-map, review, theme and navigation code uses the same production engine.
public struct UniversalDocumentFormatProvider: DocumentFormatProvider {
    public init() {}

    public func supports(_ fileURL: URL) -> Bool {
        DocumentFormat.requiresConversion(fileURL)
    }

    public func inspectDocument(
        at fileURL: URL,
        documentID: String,
        mediaDirectory: URL,
        extractPageTextsLimit: Int
    ) throws -> DocumentImportMetadata {
        let converted = try UniversalDocumentConverter.convert(
            at: fileURL, documentID: documentID, mediaDirectory: mediaDirectory)
        let convertedDirectory = converted.renderedFileURL.deletingLastPathComponent()
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: convertedDirectory) } }
        guard let pdf = PDFDocument(url: converted.renderedFileURL), pdf.pageCount > 0 else {
            throw UniversalDocumentConversionError.cannotCreatePDF
        }
        var text: [(Int, String)] = []
        // The first page is immediately searchable. The import service indexes
        // remaining PDF pages on its serial background indexing queue.
        for index in 0..<min(pdf.pageCount, max(1, extractPageTextsLimit)) {
            try Task.checkCancellation()
            if let value = pdf.page(at: index)?.string, !value.isEmpty { text.append((index, value)) }
        }
        var coverPath: String?
        if let first = pdf.page(at: 0) {
            let thumbnail = first.thumbnail(of: CGSize(width: 320, height: 440), for: .cropBox)
            if let tiff = thumbnail.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
               let png = bitmap.representation(using: .png, properties: [:]) {
                let cover = convertedDirectory.appendingPathComponent("cover.png")
                try png.write(to: cover, options: .atomic)
                coverPath = cover.path
            }
        }
        let size = Self.fileSize(fileURL)
        complete = true
        return DocumentImportMetadata(
            title: fileURL.deletingPathExtension().lastPathComponent,
            format: .pdf, pageCount: pdf.pageCount, fileSize: size,
            coverImagePath: coverPath, pageTexts: text,
            renderedFilePath: converted.renderedFileURL.path,
            originalFilePath: converted.originalFileURL.path,
            conversionWarnings: converted.warnings)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey]
        guard let resource = try? url.resourceValues(forKeys: keys) else { return 0 }
        if resource.isDirectory != true { return Int64(resource.fileSize ?? 0) }
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let child = enumerator?.nextObject() as? URL {
            total += Int64((try? child.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
