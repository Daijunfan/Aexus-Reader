import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MarginCore
import ReviewEngine
@testable import MarginUI

final class V12CLIDiagnosticsTests: XCTestCase {
    func testMatrixRejectsMissingSceneAndMissingTheme() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFixture(in: directory)
        let result = try HeadlessSnapshotMatrixAudit.validate(
            directoryURL: directory,
            scenes: [.libraryDocs, .libraryDocsList],
            themes: [.lightWhite, .darkBlack]
        )
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.expectedCaptureCount, 4)
        XCTAssertEqual(result.validatedCaptureCount, 1)
        XCTAssertEqual(result.missingCaptures.count, 3)
    }

    func testPNGDimensionsAreReadFromImageNotTrustedFromReport() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFixture(in: directory, pointWidth: 6, declaredPixelWidth: 12)
        let result = try HeadlessSnapshotMatrixAudit.validate(
            directoryURL: directory, scenes: [.libraryDocs], themes: [.lightWhite]
        )
        XCTAssertFalse(result.passed)
        XCTAssertTrue(result.issues.contains { $0.contains("PNG dimensions") })
    }

    func testDuplicateEvidenceCannotFillAnotherTheme() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFixture(in: directory)
        let first = directory.appendingPathComponent("fixture.bounds.json")
        try FileManager.default.copyItem(at: first, to: directory.appendingPathComponent("duplicate.bounds.json"))
        let result = try HeadlessSnapshotMatrixAudit.validate(
            directoryURL: directory, scenes: [.libraryDocs], themes: [.lightWhite, .darkBlack]
        )
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.duplicateCaptures, ["library-docs__lightWhite"])
        XCTAssertEqual(result.missingCaptures, ["library-docs__darkBlack"])
    }

    func testPassingRequestedSubsetStillListsUncapturedNativeChrome() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFixture(in: directory)
        let result = try HeadlessSnapshotMatrixAudit.validate(
            directoryURL: directory, scenes: [.libraryDocs], themes: [.lightWhite]
        )
        XCTAssertTrue(result.passed, result.issues.joined(separator: "\n"))
        XCTAssertEqual(result.validatedCaptureCount, 1)
        XCTAssertTrue(result.uncapturedNativeSurfaces.contains("document-import-panel"))
        XCTAssertTrue(result.uncapturedNativeSurfaces.contains("mindmap-context-menu"))
    }

    func testMissingPNGAndOneTimesCaptureFail() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFixture(in: directory, scale: 1)
        let lowResolution = try HeadlessSnapshotMatrixAudit.validate(
            directoryURL: directory, scenes: [.libraryDocs], themes: [.lightWhite]
        )
        XCTAssertFalse(lowResolution.passed)
        XCTAssertTrue(lowResolution.issues.contains { $0.contains("below 2") })
        try FileManager.default.removeItem(at: directory.appendingPathComponent("fixture.png"))
        let absentImage = try HeadlessSnapshotMatrixAudit.validate(
            directoryURL: directory, scenes: [.libraryDocs], themes: [.lightWhite]
        )
        XCTAssertFalse(absentImage.passed)
        XCTAssertTrue(absentImage.issues.contains { $0.contains("PNG is absent") })
    }

    func testNestedMovedMatrixResolvesImageBesideBounds() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = root.appendingPathComponent("initial", isDirectory: true)
        try FileManager.default.createDirectory(at: initial, withIntermediateDirectories: true)
        try writeFixture(in: initial)
        try FileManager.default.moveItem(at: initial, to: root.appendingPathComponent("library-docs"))
        let result = try HeadlessSnapshotMatrixAudit.validate(
            directoryURL: root, scenes: [.libraryDocs], themes: [.lightWhite]
        )
        XCTAssertTrue(result.passed, result.issues.joined(separator: "\n"))
        XCTAssertEqual(result.validatedCaptureCount, 1)
    }

    func testDuplicateEvidenceAcrossSceneDirectoriesIsRejected() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a", "b"] {
            let child = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            try writeFixture(in: child)
        }
        let result = try HeadlessSnapshotMatrixAudit.validate(
            directoryURL: root, scenes: [.libraryDocs], themes: [.lightWhite]
        )
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.duplicateCaptures, ["library-docs__lightWhite"])
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v12-matrix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeFixture(
        in directory: URL, pointWidth: Int = 4, declaredPixelWidth: Int = 8, scale: Double = 2
    ) throws {
        let imageURL = directory.appendingPathComponent("fixture.png")
        let boundsURL = directory.appendingPathComponent("fixture.bounds.json")
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 8))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            imageURL as CFURL, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var report = HeadlessSnapshotItemReport(
            scene: "library-docs", theme: "lightWhite",
            imagePath: imageURL.path, boundsJSONPath: boundsURL.path,
            pointWidth: pointWidth, pointHeight: 4,
            pixelWidth: declaredPixelWidth, pixelHeight: 8, scaleFactor: scale,
            topLeftSampleHex: "#FFFFFF", sidebarSampleHex: "#FFFFFF", stageSampleHex: "#000000",
            nonUniformPixelRatio: 0.5, elementCount: 0, keyRegions: [:], elements: [],
            paneArrangement: nil, topDeltaPt: nil, leftDeltaPt: nil, widthDeltaPt: nil,
            issues: []
        )
        report.activeRoute = .library(section: .documents)
        report.isMindMapVisible = false
        try JSONEncoder().encode(report).write(to: boundsURL, options: .atomic)
    }
}

extension V12CLIDiagnosticsTests {
    func testPackageCarriesConvertedOriginalDirectoryAfterSourceRemoval() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceAssets = root.appendingPathComponent("source-assets", isDirectory: true)
        let original = sourceAssets.appendingPathComponent("original.rtfd", isDirectory: true)
        let nested = original.appendingPathComponent("Attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let rtf = Data(#"{\rtf1\ansi Original rich document}"#.utf8)
        let attachment = Data([0, 1, 2, 3, 254, 255])
        try rtf.write(to: original.appendingPathComponent("TXT.rtf"))
        try attachment.write(to: nested.appendingPathComponent("illustration.bin"))
        let reading = sourceAssets.appendingPathComponent("reader.pdf")
        // Opaque payloads are intentional: this test checks archive byte fidelity;
        // format parsing/rendering is covered by the real-fixture selftest.
        let readingBytes = Data("reading-cache-byte-fidelity".utf8)
        try readingBytes.write(to: reading)
        let sourceDB = try MarginDatabase(path: root.appendingPathComponent("source.sqlite").path)
        let document = MarginDocument(
            title: "Converted RTFD", filePath: reading.path, format: .pdf,
            originalFilePath: original.path, conversionWarnings: ["Original layout may differ."]
        )
        let study = StudySet(title: "Portable converted source", documentIDs: [document.id])
        try sourceDB.upsertDocument(document)
        try sourceDB.upsertStudySet(study)
        let package = root.appendingPathComponent("portable.marginpkg")
        let manifest = try MarginPackageArchive.exportPackage(
            studySetID: study.id, database: sourceDB, to: package,
            options: .init(includeMediaFiles: true, includeSourceDocuments: true)
        )
        XCTAssertNotNil(manifest.bundledOriginalDocuments?[document.id])
        XCTAssertEqual(manifest.bundledDocumentPackages?.count, 1)
        let originalRelative = try XCTUnwrap(manifest.bundledOriginalDocuments?[document.id])
        let members = try XCTUnwrap(manifest.bundledDocumentPackages?[originalRelative])
        XCTAssertEqual(
            Set(members.map { String($0.dropFirst(originalRelative.count + 1)) }),
            Set(["TXT.rtf", "Attachments/illustration.bin"])
        )
        try FileManager.default.removeItem(at: sourceAssets)
        let receiverRoot = root.appendingPathComponent("receiver", isDirectory: true)
        try FileManager.default.createDirectory(at: receiverRoot, withIntermediateDirectories: true)
        let receiver = try MarginDatabase(path: receiverRoot.appendingPathComponent("margin.sqlite").path)
        _ = try MarginPackageArchive.importPackage(from: package, database: receiver)
        let restored = try XCTUnwrap(receiver.getDocument(id: document.id))
        let restoredOriginal = URL(fileURLWithPath: try XCTUnwrap(restored.originalFilePath))
        XCTAssertTrue(restored.filePath.hasPrefix(receiver.mediaDirectoryURL.path))
        XCTAssertTrue(restoredOriginal.path.hasPrefix(receiver.mediaDirectoryURL.path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restored.filePath)), readingBytes)
        XCTAssertEqual(try Data(contentsOf: restoredOriginal.appendingPathComponent("TXT.rtf")), rtf)
        XCTAssertEqual(try Data(contentsOf: restoredOriginal.appendingPathComponent("Attachments/illustration.bin")), attachment)
        XCTAssertEqual(restored.conversionWarnings, ["Original layout may differ."])
    }

    func testPackageImportClearsMissingUnbundledOriginalReference() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let reading = root.appendingPathComponent("reader.pdf")
        try Data("reading".utf8).write(to: reading)
        let source = try MarginDatabase(path: root.appendingPathComponent("source.sqlite").path)
        let document = MarginDocument(
            title: "Metadata-only source", filePath: reading.path, format: .pdf,
            originalFilePath: root.appendingPathComponent("removed-original.docx").path
        )
        let study = StudySet(title: "Missing original", documentIDs: [document.id])
        try source.upsertDocument(document)
        try source.upsertStudySet(study)
        let package = root.appendingPathComponent("without-sources.marginpkg")
        _ = try MarginPackageArchive.exportPackage(
            studySetID: study.id, database: source, to: package,
            options: .init(includeSourceDocuments: false)
        )
        let receiver = try MarginDatabase(path: root.appendingPathComponent("receiver.sqlite").path)
        _ = try MarginPackageArchive.importPackage(from: package, database: receiver)
        let restored = try XCTUnwrap(receiver.getDocument(id: document.id))
        XCTAssertNil(restored.originalFilePath)
        XCTAssertTrue(restored.conversionWarnings?.contains {
            $0.contains("not bundled") && $0.contains("unavailable")
        } == true)
    }
}
