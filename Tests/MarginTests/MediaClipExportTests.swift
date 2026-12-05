import AVFoundation
import MarginCore
import XCTest

final class MediaClipExportTests: XCTestCase {
    func testAudioExportContainsOnlyTheMarkedToneAndReplacesExistingOutput() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("sequence.wav")
        try writeTones(to: source)
        let document = MarginDocument(title: "Three tones", filePath: source.path, format: .media)
        let range = MediaTimeRange(startMilliseconds: 1_235, endMilliseconds: 1_715)
        let excerpt = Excerpt(studySetID: "", documentID: document.id, pageIndex: 0, kind: .mediaClip,
                              text: "Second tone", mediaRange: range)
        let out = folder.appendingPathComponent("trimmed.m4a")
        try Data("old output".utf8).write(to: out)

        let report = try await MediaClipExporter.export(excerpt, from: document, to: out)
        XCTAssertEqual(report.excerptID, excerpt.id)
        XCTAssertEqual(report.startMilliseconds, 1_235)
        XCTAssertEqual(report.endMilliseconds, 1_715)
        XCTAssertFalse(report.hasVideo)
        XCTAssertEqual(Double(report.durationMilliseconds), 480, accuracy: 25)
        let audio = try AVAudioFile(forReading: out)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        let count = Int(buffer.frameLength)
        let central = (count / 4)..<(count * 3 / 4)
        let crossings = central.filter { channel[$0] <= 0 && channel[$0 + 1] > 0 }.count
        let measuredHz = Double(crossings) * audio.processingFormat.sampleRate / Double(central.count)
        XCTAssertEqual(measuredHz, 880, accuracy: 9)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["sequence.wav", "trimmed.m4a"])
    }

    func testInvalidTimeOutputAndSourceAliasLeaveExistingFilesAlone() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.wav")
        try writeTones(to: source)
        let original = try Data(contentsOf: source)
        let doc = MarginDocument(title: "Tones", filePath: source.path, format: .media)
        let snapshot = Data("keep me".utf8)
        let existing = folder.appendingPathComponent("existing.m4a")
        try snapshot.write(to: existing)
        func clip(_ start: Int64, _ end: Int64) -> Excerpt {
            Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, kind: .mediaClip, text: "",
                    mediaRange: MediaTimeRange(startMilliseconds: start, endMilliseconds: end))
        }
        let alias = folder.appendingPathComponent("alias.m4a")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
        let directory = folder.appendingPathComponent("folder.m4a")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let protected = directory.appendingPathComponent("existing")
        try snapshot.write(to: protected)
        for (excerpt, path) in [(clip(1, 1), existing), (clip(3_000, 4_000), existing), (clip(-1, 2), existing),
                                (clip(10, 400), alias), (clip(10, 400), directory)] {
            do {
                _ = try await MediaClipExporter.export(excerpt, from: doc, to: path)
                XCTFail("Unexpected export to \(path.lastPathComponent)")
            } catch {
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try Data(contentsOf: alias), original)
        XCTAssertEqual(try Data(contentsOf: existing), snapshot)
        XCTAssertEqual(try Data(contentsOf: protected), snapshot)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".aexus-clip-") })
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func writeTones(to url: URL) throws {
        let rate = 44_100
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 3)))
        buffer.frameLength = buffer.frameCapacity
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for frame in 0..<Int(buffer.frameLength) {
            let hz = [220.0, 880, 330][frame / rate]
            channel[frame] = Float(0.5 * sin(2 * .pi * hz * Double(frame) / Double(rate)))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
