import XCTest
import Foundation
@testable import XmindCore
@testable import XmindCodec

final class V8ExportColorTests: XCTestCase {
    func testAutomaticExportInkUsesActualContrastAndPreservesExplicitInk() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v8-contrast-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cases: [(fill: String, opacity: Double?, explicit: String?, expected: String)] = [
            ("#777777", nil, nil, "#000000"),
            ("#FFFFFF", nil, nil, "#172033"),
            ("#222222", nil, nil, "#FFFFFF"),
            ("#000000", 0.5, nil, "#000000"),
            ("#777777", nil, "#FFFFFF", "#FFFFFF"),
        ]
        for (index, item) in cases.enumerated() {
            var root = Topic(title: "Contrast sentinel")
            root.style.fill = item.fill
            root.style.fillOpacity = item.opacity
            root.style.textColor = item.explicit
            var sheet = Sheet(root: root)
            sheet.theme = "snowbrush"
            let url = directory.appendingPathComponent("contrast-\(index).svg")
            try XmindExport.write(Workbook(sheets: [sheet]), format: "svg", to: url)
            let document = try XMLDocument(contentsOf: url, options: [])
            let nodes = try document.nodes(forXPath: "//*[local-name()='text']")
            let label = try XCTUnwrap(nodes.first { $0.stringValue == "Contrast sentinel" } as? XMLElement)
            XCTAssertEqual(label.attribute(forName: "fill")?.stringValue, item.expected,
                           "Rendered SVG ink must be legible for \(item.fill), opacity \(String(describing: item.opacity)); explicit user color must survive")
        }
    }
}
