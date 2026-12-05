import CoreGraphics
import Foundation
import ImageIO
import MarginCore
import ReviewEngine
import UniformTypeIdentifiers
import XCTest

final class MarkdownTopicImageTests: XCTestCase {
    func testScopedTopicImagesAreByteExactDeduplicatedAndUseStableRelativePaths() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let study = StudySet(title: "Images")
        let branch = MindMapNode(studySetID: study.id, title: "Branch")
        let child = MindMapNode(studySetID: study.id, parentID: branch.id, title: "Child")
        let other = MindMapNode(studySetID: study.id, parentID: branch.id, title: "Repeated photo")
        let outside = MindMapNode(studySetID: study.id, title: "Excluded")
        let nodes = [branch, child, other, outside]
        let png = try picture(.png)
        let jpeg = try picture(.jpeg)
        let images = [branch.id: png, child.id: jpeg, other.id: png, outside.id: Data([0])]
        let options = MarkdownExportOptions(rootNodeID: branch.id, assetsFolderName: "image assets")
        let output = folder.appendingPathComponent("branch.md")
        let result = try MarkdownExporter.exportToFile(studySet: study, documents: [], nodes: nodes, excerpts: [],
                                                       to: output, options: options, topicImages: images)
        XCTAssertEqual(result.nodeCount, 3)
        XCTAssertEqual(result.copiedAssetURLs.count, 2)
        for url in result.copiedAssetURLs {
            let bytes = try Data(contentsOf: url)
            let isPNG = url.pathExtension == "png"
            XCTAssertTrue(isPNG || ["jpg", "jpeg"].contains(url.pathExtension))
            XCTAssertEqual(bytes, isPNG ? png : jpeg)
            let link = "image%20assets/" + url.lastPathComponent
            XCTAssertEqual(result.markdown.components(separatedBy: link).count - 1, isPNG ? 2 : 1)
        }
        XCTAssertFalse(result.markdown.contains("Excluded"))
        let second = try MarkdownExporter.exportToFile(studySet: study, documents: [], nodes: nodes, excerpts: [],
                                                       to: output, options: options, topicImages: images)
        XCTAssertEqual(second.copiedAssetURLs, result.copiedAssetURLs)
        XCTAssertEqual(second.markdown, result.markdown)
    }

    func testMatchingCaptureIsLinkedOnceAndMissingCaptureUsesNativeBytes() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let study = StudySet(title: "Snapshots")
        let png = try picture(.png)
        let source = folder.appendingPathComponent("real capture.png")
        try png.write(to: source)
        let row = MindMapNode(id: "../../unsafe-alias", studySetID: study.id, title: "Snapshot [ROI]", imagePath: source.path)
        func write() throws -> MarkdownExportResult {
            try MarkdownExporter.exportToFile(studySet: study, documents: [], nodes: [row], excerpts: [],
                                              to: folder.appendingPathComponent("map.md"), topicImages: [row.id: png])
        }
        let existing = try write()
        XCTAssertEqual(existing.markdown.components(separatedBy: "![").count, 2)
        XCTAssertTrue(existing.markdown.contains(#"![Snapshot \[ROI\]]("#))
        let capture = try XCTUnwrap(existing.copiedAssetURLs.first)
        XCTAssertEqual(capture.deletingLastPathComponent().standardizedFileURL.path, folder.appendingPathComponent("assets").path)
        XCTAssertEqual(try Data(contentsOf: capture), png)
        try FileManager.default.removeItem(at: source)
        let archived = try write()
        XCTAssertEqual(archived.markdown.components(separatedBy: "![").count, 2)
        XCTAssertEqual(archived.copiedAssetURLs.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(archived.copiedAssetURLs.first)), png)
    }

    func testInvalidEmbeddedImageLeavesOldExportIntactAndSnapshotsCanBeDisabled() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("notes.md")
        let study = StudySet(title: "Notes")
        let row = MindMapNode(studySetID: study.id, title: "Native")
        let previous = Data("prior markdown".utf8)
        try previous.write(to: output)
        let images = [row.id: Data("<html><svg></svg></html>".utf8)]
        XCTAssertThrowsError(try MarkdownExporter.exportToFile(studySet: study, documents: [], nodes: [row],
                                                               excerpts: [], to: output, topicImages: images))
        XCTAssertEqual(try Data(contentsOf: output), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["notes.md"])
        let result = try MarkdownExporter.exportToFile(studySet: study, documents: [], nodes: [row], excerpts: [],
                                                       to: output, options: .init(includeSnapshots: false), topicImages: images)
        XCTAssertFalse(result.markdown.contains("!["))
        XCTAssertTrue(result.copiedAssetURLs.isEmpty)
        let svg = Data(#"<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>"#.utf8)
        let vector = try MarkdownExporter.exportToFile(studySet: study, documents: [], nodes: [row], excerpts: [],
                                                      to: output, topicImages: [row.id: svg])
        let asset = try XCTUnwrap(vector.copiedAssetURLs.first)
        XCTAssertEqual(asset.pathExtension, "svg")
        XCTAssertEqual(try Data(contentsOf: asset), svg)
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func picture(_ type: UTType) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 12,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(canvas.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
