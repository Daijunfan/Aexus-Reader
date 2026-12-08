import XCTest
import Foundation
import MindMapCore
@testable import MindMapCodec

/// Source fixtures for Manager execution. No running application is required.
final class V10LegacyImportTests: XCTestCase {
    private typealias Object = [String: JSONValue]

    private func object(_ value: JSONValue?, file: StaticString = #filePath,
                        line: UInt = #line) throws -> Object {
        let result: Object?
        if case .object(let fields)? = value { result = fields } else { result = nil }
        return try XCTUnwrap(result, "Expected retained native object", file: file, line: line)
    }

    private func contentXML(_ body: String, attributes: String = "") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <xmap-content xmlns="urn:xmind:xmap:xmlns:content:2.0"
          xmlns:fo="http://www.w3.org/1999/XSL/Format"
          xmlns:svg="http://www.w3.org/2000/svg">
          <sheet id="legacy-sheet"><title>Legacy sheet</title>
            <topic id="legacy-root" \(attributes)><title>Legacy root</title>\(body)</topic>
          </sheet>
        </xmap-content>
        """
    }

    private func legacyBook(_ body: String, attributes: String = "",
                            styles: String? = nil) throws -> Workbook {
        let rows = try LegacyXmindXML.read(
            Data(contentXML(body, attributes: attributes).utf8),
            styles: styles.map { Data($0.utf8) })
        XCTAssertEqual(rows.count, 1)
        let raw = try XCTUnwrap(rows.first)
        var reader = XmindJSONReader(resources: [:])
        return Workbook(sheets: [try reader.sheet(raw)])
    }

    private var stylesXML: String {
        """
        <xmap-styles xmlns="urn:xmind:xmap:xmlns:style:2.0"
          xmlns:fo="http://www.w3.org/1999/XSL/Format"
          xmlns:svg="http://www.w3.org/2000/svg">
          <styles><style id="shared" type="topic">
            <topic-properties fo:font-size="20pt" fo:font-family="Menlo"
              fo:font-weight="bold" svg:fill="#DDEEFF" border-line-width="2pt"
              border-line-color="#334455" vendor="retained"/>
          </style></styles>
        </xmap-styles>
        """
    }

    func testLegacyPlainNotesTakePriorityIncludingExplicitEmpty() throws {
        let html = "<html><![CDATA[<p>HTML fallback</p>]]></html>"
        let cases: [(body: String, expected: String)] = [
            ("<plain> First\n  second &amp; third </plain>", " First\n  second & third "),
            ("<plain>Plain wins</plain>" + html, "Plain wins"),
            ("<plain/>" + html, ""),
            ("<plain></plain>" + html, "")
        ]
        for fixture in cases {
            let book = try legacyBook("<notes>" + fixture.body + "</notes>")
            XCTAssertEqual(book.sheets[0].root.notes, fixture.expected)
            let notes = try object(book.sheets[0].root.extras["notes"])
            XCTAssertEqual(try object(notes["plain"])["content"], .string(fixture.expected))
            if fixture.body.contains("<html>") {
                XCTAssertEqual(try object(notes["html"])["content"], .string("<p>HTML fallback</p>"))
            }
        }
    }

    func testLegacyHTMLOnlyNotesRetainMarkupAndUnknownPayload() throws {
        let html = "<html><body><p>First &amp; second</p><p>Next<br>Line</p></body></html>"
        let body = """
        <notes vendor="opaque">
          <html><![CDATA[\(html)]]></html>
          <vendor-note value="kept">original payload</vendor-note>
        </notes>
        """
        let topic = try legacyBook(body).sheets[0].root
        XCTAssertEqual(topic.notes, "First & second\nNext\nLine")
        let notes = try object(topic.extras["notes"])
        XCTAssertEqual(try object(notes["html"])["content"], .string(html))
        let original = try XCTUnwrap(notes["legacyXML"]?.str)
        XCTAssertTrue(original.contains("vendor-note"))
        XCTAssertTrue(original.contains("original payload"))
        XCTAssertTrue(original.contains("opaque"))
    }

    func testEmbeddedXHTMLAndEscapedMarkupBothBecomeEditableNotes() throws {
        let embedded = """
        <notes><html xmlns="http://www.w3.org/1999/xhtml"><body>
          <p>Embedded <strong>bold</strong></p><p>Second<br/>line</p>
        </body></html></notes>
        """
        let embeddedTopic = try legacyBook(embedded).sheets[0].root
        XCTAssertEqual(embeddedTopic.notes, "Embedded bold\nSecond\nline")
        let embeddedHTML = try XCTUnwrap(try object(try object(embeddedTopic.extras["notes"])["html"])["content"]?.str)
        XCTAssertTrue(embeddedHTML.contains("strong"))
        XCTAssertTrue(embeddedHTML.contains("http://www.w3.org/1999/xhtml"))

        let escaped = "<notes><html>&lt;p&gt;Escaped &amp;amp; encoded&lt;/p&gt;</html></notes>"
        let escapedTopic = try legacyBook(escaped).sheets[0].root
        XCTAssertEqual(escapedTopic.notes, "Escaped & encoded")
        XCTAssertEqual(try object(try object(escapedTopic.extras["notes"])["html"])["content"],
                       .string("<p>Escaped &amp; encoded</p>"))
    }

    func testForeignPlainPayloadDoesNotSuppressNativeHTML() throws {
        let body = """
        <notes xmlns:vendor="urn:vendor:notes">
          <vendor:plain>Opaque vendor value</vendor:plain>
          <html><![CDATA[<p>Native visible note</p>]]></html>
        </notes>
        """
        let topic = try legacyBook(body).sheets[0].root
        XCTAssertEqual(topic.notes, "Native visible note")
        let original = try XCTUnwrap(try object(topic.extras["notes"])["legacyXML"]?.str)
        XCTAssertTrue(original.contains("Opaque vendor value"))
        XCTAssertTrue(original.contains("urn:vendor:notes"))

        let containers = """
        <v:notes xmlns:v="urn:vendor">
          <plain xmlns="urn:xmind:xmap:xmlns:content:2.0">Vendor container</plain>
        </v:notes>
        <notes><plain>Native selected</plain></notes>
        """
        XCTAssertEqual(try legacyBook(containers).sheets[0].root.notes, "Native selected",
                       "An earlier vendor notes container must not hide native notes")
    }

    func testHTMLProjectionKeepsEntitiesBreaksAndNestedListNumbering() {
        let html = """
        <html><body>
          <p>A&nbsp;B &amp; &lt;tag&gt; &copy; &ndash; &#169; &#x1F642;</p>
          <ul><li>Alpha</li><li><p>Beta</p>
            <ol start="3"><li>Nested</li><li value="8">Eight</li><li>Nine</li></ol>
          </li></ul>
          <p>Break<br><br>After</p>
        </body></html>
        """
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: html),
                       "A\u{00A0}B & <tag> © – © 🙂\n• Alpha\n• Beta\n  3. Nested\n  8. Eight\n  9. Nine\nBreak\n\nAfter")
    }

    func testHTMLProjectionRetainsMalformedAndUnknownText() {
        let malformed = ArchiveNotes.plainText(fromHTML: "<p>First<br>Second<p>Third")
        XCTAssertEqual(malformed, "First\nSecond\nThird")
        let unknown = ArchiveNotes.plainText(fromHTML: "<p>Before</p><custom-note>Opaque wording</custom-note>")
        XCTAssertTrue(unknown.contains("Before"))
        XCTAssertTrue(unknown.contains("Opaque wording"))
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: ""), "")
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: " \n\t "), "")

        let document = """
        <html><head><title>Metadata</title><style>hidden-style</style></head>
        <body><p>Visible</p><!--hidden-comment--><script>hiddenScript()</script></body></html>
        """
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: document), "Visible")
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: "<pre>  code\n    line</pre><p>Tail</p>"),
                       "  code\n    line\nTail")
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: "<br>Visible<br><br>"),
                       "\nVisible\n\n")
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: "<pre>  code\n\n</pre>"),
                       "  code\n\n")
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: "<ul><li>Item</li><li></li></ul>"),
                       "• Item\n• ")
        let fragment = "<p>First</p><p>Second</p><pre>  code\n\n</pre><ul><li>Item</li><li></li></ul>"
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: fragment),
                       "First\nSecond\n  code\n\n• Item\n• ")
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: "<pre>  code\n\n</pre><br>"),
                       "  code\n\n\n")
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: "<p>&copy;</p><ul><li>Item</li><li></li></ul>"),
                       "©\n• Item\n• ")
        XCTAssertEqual(ArchiveNotes.plainText(fromHTML: "<p>&copy;</p><pre>  code\n\n</pre>"),
                       "©\n  code\n\n")
    }

    func testReferencedStylesAndExplicitLocalOverridesProjectSupportedFields() throws {
        let reference = try legacyBook("", attributes: #"style-id="shared""#, styles: stylesXML).sheets[0].root
        XCTAssertEqual(reference.style.fontSize, 20)
        XCTAssertEqual(reference.style.fontName, "Menlo")
        XCTAssertEqual(reference.style.bold, true)
        XCTAssertEqual(reference.style.fill, "#DDEEFF")
        XCTAssertEqual(reference.style.border, "#334455")
        XCTAssertEqual(reference.style.borderWidth, 2)
        XCTAssertEqual(reference.extras["legacyStyleId"], .string("shared"))
        let referenceProperties = try object(try object(reference.extras["style"])["properties"])
        XCTAssertEqual(referenceProperties["vendor"], .string("retained"))

        let local = """
        <style><topic-properties fo:font-size="22pt" fo:font-style="italic"/></style>
        <topic-properties fo:font-size="24pt" svg:fill="#AABBCC" border-line-color="#010203"/>
        """
        let changed = try legacyBook(local, attributes: ##"style-id="shared" fo:color="#112233""##,
                                     styles: stylesXML).sheets[0].root
        XCTAssertEqual(changed.style.fontSize, 24)
        XCTAssertEqual(changed.style.fill, "#AABBCC")
        XCTAssertEqual(changed.style.border, "#010203")
        XCTAssertEqual(changed.style.italic, true)
        XCTAssertEqual(changed.style.textColor, "#112233")
        XCTAssertEqual(changed.style.fontName, "Menlo")
        XCTAssertEqual(changed.style.bold, true)
        XCTAssertEqual(changed.style.borderWidth, 2)
        XCTAssertEqual(try object(try object(changed.extras["style"])["properties"])["vendor"],
                       .string("retained"))

        let direct = try legacyBook(local, attributes: #"style-id="shared" fo:font-size="28pt""#,
                                    styles: stylesXML).sheets[0].root
        XCTAssertEqual(direct.style.fontSize, 28)
    }

    func testMissingMalformedAndUnrelatedStylesKeepLegacyContent() throws {
        let variants: [(styles: String?, id: String)] = [
            (nil, "shared"),
            ("<xmap-styles><styles><style", "shared"),
            (stylesXML, "missing"),
            (stylesXML.replacingOccurrences(of: #"type="topic""#, with: #"type="relationship""#), "shared")
        ]
        for variant in variants {
            let topic = try legacyBook("<notes><plain>Retained notes</plain></notes>",
                                       attributes: "style-id=\"\(variant.id)\"",
                                       styles: variant.styles).sheets[0].root
            XCTAssertEqual(topic.title, "Legacy root")
            XCTAssertEqual(topic.notes, "Retained notes")
            XCTAssertEqual(topic.extras["legacyStyleId"], .string(variant.id))
            XCTAssertNil(topic.extras["style"])
        }
        XCTAssertThrowsError(try LegacyXmindXML.read(Data("<xmap-content><sheet>".utf8)))
    }

    func testLegacyArchiveNoOpEditAndClearKeepOpaquePayloadAndSourceResources() throws {
        let html = "<p>Original <strong>note</strong></p><p>Second line</p>"
        let xml = contentXML("""
        <notes vendor="kept"><html><![CDATA[\(html)]]></html>
          <vendor-data>opaque payload</vendor-data>
        </notes>
        """, attributes: #"style-id="shared""#)
        let originalContent = Data(xml.utf8)
        let originalStyles = Data(stylesXML.utf8)

        try ArchiveZIP.withTemporaryDirectory { folder in
            let input = folder.appendingPathComponent("legacy.xmind")
            try ArchiveZIP.save(["content.xml": originalContent, "styles.xml": originalStyles], to: input)
            let imported = try MindMapArchive.load(input)
            XCTAssertEqual(imported.sheets[0].root.notes, "Original note\nSecond line")
            XCTAssertEqual(imported.sheets[0].root.style.fontSize, 20)
            XCTAssertEqual(imported.resources["aexus-legacy/content.xml"], originalContent)
            XCTAssertEqual(imported.resources["styles.xml"], originalStyles)
            let originalOpaque = try object(imported.sheets[0].root.extras["notes"])["legacyXML"]

            let unchangedURL = folder.appendingPathComponent("unchanged.xmind")
            try MindMapArchive.save(imported, to: unchangedURL)
            let unchanged = try MindMapArchive.load(unchangedURL)
            XCTAssertEqual(unchanged.sheets[0].root.notes, imported.sheets[0].root.notes)
            XCTAssertEqual(try object(try object(unchanged.sheets[0].root.extras["notes"])["html"])["content"],
                           .string(html))
            XCTAssertEqual(try object(unchanged.sheets[0].root.extras["notes"])["legacyXML"], originalOpaque)

            for (index, text) in ["Edited\nnotes", ""].enumerated() {
                var changed = unchanged
                changed.sheets[0].root.notes = text
                changed.sheets[0].root.style.fontSize = 26
                let output = folder.appendingPathComponent("edited-\(index).xmind")
                try MindMapArchive.save(changed, to: output)
                let reloaded = try MindMapArchive.load(output)
                let root = reloaded.sheets[0].root
                XCTAssertEqual(root.notes, text)
                XCTAssertEqual(root.style.fontSize, 26)
                let notes = try object(root.extras["notes"])
                XCTAssertNil(notes["html"], "Edited plain text must not reload stale HTML")
                XCTAssertEqual(notes["legacyXML"], originalOpaque)
                XCTAssertEqual(try object(try object(root.extras["style"])["properties"])["vendor"],
                               .string("retained"))
                XCTAssertEqual(reloaded.resources["aexus-legacy/content.xml"], originalContent)
                XCTAssertEqual(reloaded.resources["styles.xml"], originalStyles)
            }
        }
    }

    func testExplicitEmptyPlainSurvivesNoOpSaveBesideOriginalHTML() throws {
        let html = "<p>HTML must not win</p>"
        let book = try legacyBook("<notes><plain/><html><![CDATA[\(html)]]></html></notes>")
        try ArchiveZIP.withTemporaryDirectory { folder in
            let output = folder.appendingPathComponent("empty-plain.xmind")
            try MindMapArchive.save(book, to: output)
            let reloaded = try MindMapArchive.load(output)
            XCTAssertEqual(reloaded.sheets[0].root.notes, "")
            let notes = try object(reloaded.sheets[0].root.extras["notes"])
            XCTAssertEqual(try object(notes["plain"])["content"], .string(""))
            XCTAssertEqual(try object(notes["html"])["content"], .string(html))
        }
    }
}
