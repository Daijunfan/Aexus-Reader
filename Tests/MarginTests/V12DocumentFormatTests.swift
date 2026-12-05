import XCTest
import AppKit
import PDFKit
@testable import MarginCore
import ReviewEngine
@testable import ReaderEngine

@MainActor
final class V12DocumentFormatTests: XCTestCase {
    override func setUp() {
        super.setUp()
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aexus_v12_formats_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func zip(_ members: [String: String], to url: URL) throws {
        try MarginZipArchive.writeArchive(entries: members.sorted { $0.key < $1.key }.map {
            MarginZipEntry(path: $0.key, data: Data($0.value.utf8))
        }, to: url)
    }

    private func readingText(_ path: String) throws -> String {
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: path)))
        XCTAssertGreaterThan(pdf.pageCount, 0)
        return (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
    }

    func testUnknownAndCorruptInputsAreRejectedInsteadOfEmptyPDFs() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let unknown = root.appendingPathComponent("unknown.bin")
        try Data("hello".utf8).write(to: unknown)
        let invalidPDF = root.appendingPathComponent("invalid.pdf")
        try Data("not a PDF".utf8).write(to: invalidPDF)
        let database = try MarginDatabase(path: root.appendingPathComponent("library.sqlite").path)
        let service = MarginDocumentImportService(database: database,
            indexingScope: MarginDocumentIndexingScope(executionPolicy: .synchronous))
        XCTAssertFalse(DefaultDocumentFormatProvider().supports(unknown))
        XCTAssertFalse(UniversalDocumentFormatProvider().supports(unknown))
        XCTAssertThrowsError(try service.importDocument(at: unknown))
        XCTAssertThrowsError(try service.importDocument(at: invalidPDF))
        XCTAssertTrue(database.listDocuments().isEmpty)
    }

    func testNativeRichWebCSVAndDOCXImportsCreateSearchableCacheAndPreserveOriginal() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MarginDatabase(path: root.appendingPathComponent("library.sqlite").path)
        let service = MarginDocumentImportService(database: database,
            indexingScope: MarginDocumentIndexingScope(executionPolicy: .synchronous))
        let source = NSAttributedString(string: "RichNeedle Alpha beta", attributes: [.font: NSFont.systemFont(ofSize: 16)])
        let range = NSRange(location: 0, length: source.length)
        let rtf = root.appendingPathComponent("sample.rtf")
        try source.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: rtf)
        let rtfd = root.appendingPathComponent("bundle.rtfd")
        let wrapper = try source.fileWrapper(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        try wrapper.write(to: rtfd, options: .atomic, originalContentsURL: nil)
        let html = root.appendingPathComponent("sample.html")
        try "<html><body><h1>WebNeedle</h1><p>Offline text <b>bold</b>.</p><script>HiddenNeedle</script><img src='https://example.invalid/missing.png' alt='offline image'></body></html>".write(to: html, atomically: true, encoding: .utf8)
        let archive = root.appendingPathComponent("sample.webarchive")
        let plist: [String: Any] = ["WebMainResource": [
            "WebResourceData": Data("<html><body><p>ArchiveNeedle</p></body></html>".utf8),
            "WebResourceMIMEType": "text/html", "WebResourceURL": "https://example.invalid/"
        ]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: archive)
        let csv = root.appendingPathComponent("sample.csv")
        try "name,note\r\nAlice,\"CSVNeedle, quoted\"\r\nBob,\"two\nlines\"".write(to: csv, atomically: true, encoding: .utf8)
        let docx = root.appendingPathComponent("sample.docx")
        try zip([
            "[Content_Types].xml": """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
            """,
            "_rels/.rels": """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
            """,
            "word/document.xml": """
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>DOCXNeedle Native text</w:t></w:r></w:p><w:sectPr/></w:body></w:document>
            """
        ], to: docx)
        for (url, needle) in [(rtf, "RichNeedle"), (rtfd, "RichNeedle"), (html, "WebNeedle"),
                              (archive, "ArchiveNeedle"), (csv, "CSVNeedle"), (docx, "DOCXNeedle")] {
            let doc = try service.importDocument(at: url)
            XCTAssertEqual(doc.format, .pdf)
            XCTAssertNotEqual(doc.filePath, url.path)
            let originalPath = try XCTUnwrap(doc.originalFilePath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: originalPath))
            XCTAssertEqual(doc.sourceFileExtension, url.pathExtension.lowercased())
            XCTAssertTrue(doc.hasConvertedReadingCache)
            XCTAssertTrue(try readingText(doc.filePath).contains(needle), url.lastPathComponent)
            XCTAssertTrue(database.getDocumentPageText(documentID: doc.id, pageIndex: 0)?.rawText.contains(needle) == true)
            if url.pathExtension != "rtfd" {
                XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: URL(fileURLWithPath: originalPath)))
            }
        }
    }

    func testOfficeRelationshipsPreserveReorderedSlidesAndSheetNames() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pptx = root.appendingPathComponent("reordered.pptx")
        let relationshipNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
        try zip([
            "ppt/presentation.xml": """
            <p:presentation xmlns:p="urn:p" xmlns:r="urn:r"><p:sldIdLst><p:sldId id="2" r:id="rSecond"/><p:sldId id="1" r:id="rFirst"/></p:sldIdLst></p:presentation>
            """,
            "ppt/_rels/presentation.xml.rels": """
            <Relationships xmlns="\(relationshipNamespace)"><Relationship Id="rFirst" Target="slides/slide1.xml"/><Relationship Id="rSecond" Target="slides/slide2.xml"/></Relationships>
            """,
            "ppt/slides/slide1.xml": "<p:sld xmlns:p='urn:p' xmlns:a='urn:a'><a:p><a:r><a:t>FirstSlideNeedle</a:t></a:r></a:p></p:sld>",
            "ppt/slides/slide2.xml": "<p:sld xmlns:p='urn:p' xmlns:a='urn:a'><a:p><a:r><a:t>SecondSlideNeedle</a:t></a:r></a:p></p:sld>"
        ], to: pptx)
        let slides = try UniversalDocumentConverter.convert(at: pptx, mediaDirectory: root.appendingPathComponent("media"))
        let slidePDF = try XCTUnwrap(PDFDocument(url: slides.renderedFileURL))
        XCTAssertTrue(slidePDF.page(at: 0)?.string?.contains("SecondSlideNeedle") == true)
        XCTAssertTrue(slidePDF.page(at: 1)?.string?.contains("FirstSlideNeedle") == true)

        let xlsx = root.appendingPathComponent("reordered.xlsx")
        try zip([
            "xl/workbook.xml": """
            <workbook xmlns:r="urn:r"><sheets><sheet name="BetaSheet" r:id="rSecond"/><sheet name="AlphaSheet" r:id="rFirst"/></sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <Relationships xmlns="\(relationshipNamespace)"><Relationship Id="rFirst" Target="worksheets/sheet1.xml"/><Relationship Id="rSecond" Target="worksheets/sheet2.xml"/></Relationships>
            """,
            "xl/worksheets/sheet1.xml": "<worksheet><sheetData><row r='1'><c r='A1' t='inlineStr'><is><t>AlphaValue</t></is></c></row></sheetData></worksheet>",
            "xl/worksheets/sheet2.xml": "<worksheet><sheetData><row r='1'><c r='A1' t='inlineStr'><is><t>BetaValue</t></is></c><c r='B1'><f>SUM(A1:A2)</f></c></row></sheetData></worksheet>"
        ], to: xlsx)
        let workbook = try UniversalDocumentConverter.convert(at: xlsx, mediaDirectory: root.appendingPathComponent("media"))
        let sheetPDF = try XCTUnwrap(PDFDocument(url: workbook.renderedFileURL))
        let first = sheetPDF.page(at: 0)?.string ?? ""
        let second = sheetPDF.page(at: 1)?.string ?? ""
        XCTAssertTrue(first.contains("BetaSheet") && first.contains("BetaValue"))
        XCTAssertTrue(first.contains("SUM(A1:A2)"), "An uncached formula must remain visible rather than disappear")
        XCTAssertFalse(first.contains("AlphaValue"))
        XCTAssertTrue(second.contains("AlphaSheet") && second.contains("AlphaValue"))
    }

    func testLegacyIWorkXMLDoesNotDuplicateNestedText() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for ext in ["pages", "key", "numbers"] {
            let source = root.appendingPathComponent("legacy.\(ext)")
            try zip(["index.xml": "<document><p>Prefix <span>NestedNeedle</span> suffix</p><p>FinalNeedle</p></document>"], to: source)
            let converted = try UniversalDocumentConverter.convert(at: source, mediaDirectory: root.appendingPathComponent("media"))
            let text = try readingText(converted.renderedFileURL.path)
            XCTAssertEqual(text.components(separatedBy: "NestedNeedle").count - 1, 1, ext)
            XCTAssertTrue(text.contains("Prefix") && text.contains("suffix") && text.contains("FinalNeedle"), ext)
        }
    }

    func testLongTextPaginationIncludesFinalParagraphAndUTF16Decoding() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("large.txt")
        let text = (0..<250).map { "Paragraph \($0): measurable searchable text." }.joined(separator: "\n")
            + "\nFinalPaginationNeedle"
        try text.write(to: input, atomically: true, encoding: .utf16)
        XCTAssertEqual(try UniversalDocumentConverter.decodeText(at: input), text)
        let converted = try UniversalDocumentConverter.convert(at: input, mediaDirectory: root.appendingPathComponent("media"))
        XCTAssertGreaterThan(converted.pageCount, 1)
        XCTAssertTrue(try readingText(converted.renderedFileURL.path).contains("FinalPaginationNeedle"))
    }

    func testTallNarrowRTFDAttachmentPreservesTailText() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = NSMutableAttributedString(string: "BeforeAttachmentNeedle\n", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let image = NSImage(size: CGSize(width: 200, height: 3000), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        source.append(NSAttributedString(attachment: attachment))
        source.append(NSAttributedString(string: "\nAfterAttachmentNeedle", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        let wrapper = try source.fileWrapper(from: NSRange(location: 0, length: source.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        let input = root.appendingPathComponent("tall.rtfd")
        try wrapper.write(to: input, options: .atomic, originalContentsURL: nil)
        let output = try UniversalDocumentConverter.convert(at: input, mediaDirectory: root.appendingPathComponent("media"))
        let text = try readingText(output.renderedFileURL.path)
        XCTAssertTrue(text.contains("BeforeAttachmentNeedle"))
        XCTAssertTrue(text.contains("AfterAttachmentNeedle"))
    }

    func testDocumentPayloadBeforeConversionFieldsStillDecodes() throws {
        let doc = MarginDocument(title: "Legacy", filePath: "/tmp/legacy.pdf")
        let encoded = try JSONEncoder().encode(doc)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "originalFilePath")
        object.removeValue(forKey: "conversionWarnings")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(MarginDocument.self, from: old)
        XCTAssertNil(decoded.originalFilePath)
        XCTAssertNil(decoded.conversionWarnings)
        XCTAssertEqual(decoded.sourceFormatDisplayName, "PDF")
    }
}
