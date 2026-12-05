import Foundation
import XCTest
import MarginCore
import ReviewEngine

final class MediaDocumentTests: XCTestCase {
    @MainActor
    func testAudioImportTimelineExcerptAndPackagedSourceRemainPlayable() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wave = folder.appendingPathComponent("field-notes.wav")
        try writeWave(to: wave)
        let database = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let document = try MarginDocumentImportService(database: database).importDocument(at: wave)
        let info = try XCTUnwrap(document.mediaInfo)
        XCTAssertEqual(document.format, .media)
        XCTAssertEqual(info.durationMilliseconds, 3_000)
        XCTAssertFalse(info.hasVideo)
        XCTAssertNotEqual(document.filePath, wave.path)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: document.filePath)), try Data(contentsOf: wave))

        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        let study = store.createStudySet(title: "Field study", documentIDs: [document.id])
        defer { MarginUndoManager.shared.clearHistory(forStudySetID: study.id) }
        let range = MediaTimeRange(startMilliseconds: 640, endMilliseconds: 2_240)
        let excerpt = try XCTUnwrap(store.createMediaReaderExcerpt(document: document, range: range, text: "Sampling interval"))
        XCTAssertEqual(excerpt.kind, .mediaClip)
        XCTAssertEqual(excerpt.mediaRange, range)
        let nodeID = try XCTUnwrap(excerpt.linkedNodeID)
        store.updateActiveStudySet { $0.viewMode = .mindMapOnly }
        store.jumpToPDFSource(ofNodeID: nodeID)
        XCTAssertEqual(store.latestPulseJump?.mediaRange, range)
        XCTAssertEqual(store.activeStudySet?.viewMode, .splitDocAndMindMap)
        XCTAssertEqual(store.activeDocument?.id, document.id)

        let archive = folder.appendingPathComponent("field.marginpkg")
        try MarginPackageArchive.exportPackage(studySetID: study.id, database: database, to: archive,
                                              options: .init(includeSourceDocuments: true))
        let destination = folder.appendingPathComponent("restored", isDirectory: true)
        let imported = try MarginDatabase(path: destination.appendingPathComponent("library.sqlite").path)
        _ = try MarginPackageArchive.importPackage(from: archive, database: imported)
        let restored = try XCTUnwrap(imported.getDocument(id: document.id))
        XCTAssertNotEqual(restored.filePath, document.filePath)
        XCTAssertEqual(restored.mediaInfo, document.mediaInfo)
        XCTAssertEqual(imported.getExcerpt(id: excerpt.id)?.mediaRange, range)
        let probed = try await MarginMediaDocument.inspect(URL(fileURLWithPath: restored.filePath))
        XCTAssertEqual(probed, info)
    }

    @MainActor
    func testMediaPositionIsVersionedAndTimeValidationDoesNotCreateRasterExcerpts() async throws {
        let database = try MarginDatabase(path: ":memory:")
        let document = MarginDocument(title: "Local audio", filePath: "/tmp/aexus-media-test.wav", format: .media,
                                      mediaInfo: MediaDocumentInfo(durationMilliseconds: 10_000, hasVideo: false))
        try database.upsertDocument(document)
        let date = Date(timeIntervalSince1970: 2_000_000)
        try database.updateMediaPlaybackPosition(documentID: document.id, filePath: document.filePath,
                                                 milliseconds: 7_100, recordedAt: date)
        try database.updateMediaPlaybackPosition(documentID: document.id, filePath: document.filePath,
                                                 milliseconds: 2_000, recordedAt: date.addingTimeInterval(-1))
        try database.updateMediaPlaybackPosition(documentID: document.id, filePath: "/tmp/replaced.wav",
                                                 milliseconds: 5_000, recordedAt: date.addingTimeInterval(1))
        XCTAssertNil(try database.updateDocumentReadingProgress(documentID: document.id, pageIndex: 0))
        XCTAssertEqual(database.getDocument(id: document.id)?.mediaPositionMilliseconds, 7_100)
        XCTAssertEqual(database.getDocument(id: document.id)?.readingProgress, 0.71)

        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openDocument(document)
        defer { MarginUndoManager.shared.clearHistory(forDocumentID: document.id) }
        XCTAssertNil(store.createMediaReaderExcerpt(document: document, range: .init(startMilliseconds: 9_000, endMilliseconds: 11_000),
                                                    text: "invalid"))
        let point = MediaTimeRange(startMilliseconds: 1_234, endMilliseconds: 1_234)
        let saved = try XCTUnwrap(store.createMediaReaderExcerpt(document: document, range: point, text: "point"))
        XCTAssertEqual(saved.rects, [])
        XCTAssertNil(saved.linkedNodeID)
        XCTAssertEqual(point.label, "0:01.234")
        store.jumpToPDFSource(ofExcerpt: saved)
        XCTAssertEqual(store.latestPulseJump?.mediaRange, point)
        XCTAssertNil(store.latestPulseJump?.studySetID)
        XCTAssertEqual(database.getDocument(id: document.id)?.mediaPositionMilliseconds, 7_100)
    }

    func testDamagedMediaIsRejectedByNativeInspection() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("invalid.mp4")
        try Data("This is not a media container.".utf8).write(to: file)
        let db = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        XCTAssertThrowsError(try MarginDocumentImportService(database: db).importDocument(at: file))
        XCTAssertTrue(db.listDocuments().isEmpty)
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeWave(to url: URL) throws {
        let frequency: UInt32 = 8_000
        let sampleBytes = frequency * 3 * 2
        var bytes = Data()
        func append<T: FixedWidthInteger>(_ number: T) {
            var littleEndian = number.littleEndian
            withUnsafeBytes(of: &littleEndian) { bytes.append(contentsOf: $0) }
        }
        bytes.append(contentsOf: "RIFF".utf8)
        append(sampleBytes + 36)
        bytes.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(frequency)
        append(frequency * 2)
        append(UInt16(2))
        append(UInt16(16))
        bytes.append(contentsOf: "data".utf8)
        append(sampleBytes)
        bytes.append(Data(repeating: 0, count: Int(sampleBytes)))
        try bytes.write(to: url)
    }
}
