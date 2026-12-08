import XCTest
import Foundation
import CoreGraphics
@testable import MindMapCore
@testable import MindMapCodec

final class V5ExportTests: XCTestCase {
    func testEveryProgressEighthExportsDistinctVectorsAndAliasesMatch() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v5-markers-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func markerVectors(_ marker: String) throws -> [String] {
            var root = Topic(title: "Progress")
            root.markers = [marker]
            let url = directory.appendingPathComponent(marker + ".svg")
            try MindMapExport.write(Workbook(sheets: [Sheet(root: root)]), format: "svg", to: url)
            let document = try XMLDocument(contentsOf: url, options: [])
            let paths = try document.nodes(forXPath: "//*[@data-structure='marker-\(marker)']")
            XCTAssertFalse(paths.isEmpty, marker)
            return paths.compactMap { node in
                guard let element = node as? XMLElement else { return nil }
                // Compare actual vector paint, not marker metadata or text labels.
                return ["d", "fill", "stroke", "stroke-width", "fill-opacity", "stroke-opacity"]
                    .map { name in name + "=" + (element.attribute(forName: name)?.stringValue ?? "") }
                    .joined(separator: "|")
            }
        }

        let markers = ["task-start", "task-1oct", "task-quarter", "task-3oct", "task-half",
                       "task-5oct", "task-3quar", "task-7oct", "task-done"]
        var drawings: Set<String> = []
        for marker in markers {
            XCTAssertTrue(drawings.insert(try markerVectors(marker).joined(separator: "\n")).inserted,
                          "Progress stage must have distinct rendered geometry: \(marker)")
        }
        for (alias, canonical) in [("task-1eighth", "task-1oct"), ("task-3eighth", "task-3oct"),
                                   ("task-5eighth", "task-5oct"), ("task-7eighth", "task-7oct")] {
            XCTAssertEqual(try markerVectors(alias), try markerVectors(canonical), alias)
        }

        var root = Topic(title: "All progress stages")
        root.children = markers.map { marker in
            var topic = Topic(title: marker)
            topic.markers = [marker]
            return topic
        }
        let pdf = directory.appendingPathComponent("progress.pdf")
        try MindMapExport.write(Workbook(sheets: [Sheet(root: root)]), format: "pdf", to: pdf)
        let document = try XCTUnwrap(CGPDFDocument(pdf as CFURL))
        XCTAssertEqual(document.numberOfPages, 1)
        XCTAssertGreaterThan(try XCTUnwrap(document.page(at: 1)).getBoxRect(.mediaBox).width, 0)
    }
}
