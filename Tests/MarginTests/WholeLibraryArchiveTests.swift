import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import MarginCore
import ReviewEngine
import XCTest

final class WholeLibraryArchiveTests: XCTestCase {
    private let fm = FileManager.default
    private var work: URL!
    private var library: MarginDatabase!
    private var original: URL!
    private var rich: URL!
    private var doc: MarginDocument!
    private var unused: MarginDocument!
    private var study: StudySet!
    private var excerpt: Excerpt!

    override func setUpWithError() throws {
        work = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        library = try MarginDatabase(path: work.appendingPathComponent("Live/library.sqlite").path)
        original = work.appendingPathComponent("Textbook.pdf")
        var bounds = CGRect(x: 0,y: 0,width: 200,height: 300)
        let pdf = try XCTUnwrap(CGContext(original as CFURL, mediaBox: &bounds, nil))
        pdf.beginPDFPage(nil); pdf.fill(bounds); pdf.endPDFPage(); pdf.closePDF()
        rich = work.appendingPathComponent("原始手稿.rtfd", isDirectory: true)
        try fm.createDirectory(at: rich.appendingPathComponent("Empty/Subdirectory"), withIntermediateDirectories: true)
        try Data(#"{\rtf1 Reader notes}"#.utf8).write(to: rich.appendingPathComponent("TXT.rtf"))
        doc = MarginDocument(title: "Study document", filePath: original.path, format: .pdf, pageCount: 1)
        doc.originalFilePath = rich.path
        let otherURL = work.appendingPathComponent("Unattached.pdf")
        try fm.copyItem(at: original, to: otherURL)
        unused = MarginDocument(title: "Unattached", filePath: otherURL.path, format: .pdf, pageCount: 1)
        study = StudySet(title: "Study", documentIDs: [doc.id])
        try library.upsertDocument(doc); try library.upsertDocument(unused); try library.upsertStudySet(study)
        let media = library.mediaDirectoryURL.appendingPathComponent("figure.png")
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9WBPk4sAAAAASUVORK5CYII="))
        try png.write(to: media)
        excerpt = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 0, text: "Private note", imagePath: media.path)
        try library.upsertExcerpt(excerpt)
        _ = try NotebookVersionStore(database: library).save(owner: .init(kind: .study, id: study.id))
    }

    override func tearDownWithError() throws {
        library = nil
        try fm.removeItem(at: work)
    }

    private func assertRestored(_ path: String, inside directory: URL, distinctFrom source: URL,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        func physical(_ path: String) throws -> URL {
            let real = try XCTUnwrap(realpath(path, nil), file: file, line: line)
            defer { free(real) }
            return URL(fileURLWithPath: String(cString: real))
        }
        let fileURL = try physical(path), rootURL = try physical(directory.path)
        XCTAssertTrue(fileURL.pathComponents.starts(with: rootURL.pathComponents), "\(fileURL.path) is not in \(rootURL.path)", file: file, line: line)
        var restored = stat(), original = stat()
        XCTAssertEqual(lstat(fileURL.path, &restored), 0, file: file, line: line)
        XCTAssertEqual(lstat(source.path, &original), 0, file: file, line: line)
        XCTAssertFalse(restored.st_dev == original.st_dev && restored.st_ino == original.st_ino, file: file, line: line)
    }

    private func package(_ mode: LibraryBackupMode = .full, name: String = "Library") throws -> URL {
        let url = work.appendingPathComponent(name).appendingPathExtension("aexusbackup")
        _ = try MarginLibraryArchive.export(database: library, mode: mode, to: url)
        return url
    }

    func testEachModeRestoresToSeparateOfflineLibraryWithVerifiedTree() throws {
        let originalPDF = try Data(contentsOf: original)
        for mode in LibraryBackupMode.allCases {
            let url = try package(mode, name: mode.rawValue)
            let inspected = try MarginLibraryArchive.inspect(at: url)
            XCTAssertEqual(inspected.mode, mode)
            XCTAssertEqual(inspected.databaseSHA256.count, 64)
            XCTAssertNil(inspected.libraryPath)
            XCTAssertGreaterThan(inspected.totalBytes, inspected.databaseBytes)
            let target = work.appendingPathComponent("New folder/\(mode.rawValue)", isDirectory: true)
            let report = try MarginLibraryArchive.restoreNew(from: url, to: target)
            XCTAssertEqual(report.databaseSHA256, inspected.databaseSHA256)
            let restored = try MarginDatabase(path: XCTUnwrap(report.libraryPath))
            XCTAssertEqual(restored.getStudySet(id: study.id)?.title, study.title)
            XCTAssertEqual(restored.getExcerpt(id: excerpt.id)?.text, excerpt.text)
            let pic = try XCTUnwrap(restored.getExcerpt(id: excerpt.id)?.imagePath)
            try assertRestored(pic, inside: target, distinctFrom: URL(fileURLWithPath: excerpt.imagePath!))
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: pic)), try Data(contentsOf: URL(fileURLWithPath: excerpt.imagePath!)))
            if mode == .full || mode == .studyDocuments {
                let copy = try XCTUnwrap(restored.getDocument(id: doc.id))
                try assertRestored(copy.filePath, inside: target, distinctFrom: original)
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: copy.filePath)), originalPDF)
                let source = URL(fileURLWithPath: try XCTUnwrap(copy.originalFilePath))
                var directory: ObjCBool = false
                XCTAssertTrue(fm.fileExists(atPath: source.appendingPathComponent("Empty/Subdirectory").path, isDirectory: &directory))
                XCTAssertTrue(directory.boolValue)
                XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("TXT.rtf")), try Data(contentsOf: rich.appendingPathComponent("TXT.rtf")))
            }
            let count = try NotebookVersionStore(database: restored).list(owner: .init(kind: .study, id: study.id)).count
            XCTAssertEqual(count, mode == .full || mode == .notesAndHistory ? 1 : 0)
            XCTAssertEqual(try Data(contentsOf: original), originalPDF)
            XCTAssertEqual(try MarginLibraryArchive.inspect(at: url).databaseSHA256, inspected.databaseSHA256)
        }
    }

    func testRapidBackupsExposeSubsecondOrderingAndOlderWholeSecondIndexesStillOpen() throws {
        let first = try package(.notesOnly, name: "First instant"), second = try package(.notesOnly, name: "Second instant")
        let a = try MarginLibraryArchive.summary(at: first), b = try MarginLibraryArchive.summary(at: second)
        XCTAssertGreaterThan(b.createdAtMicroseconds, a.createdAtMicroseconds)
        XCTAssertGreaterThan(b.createdAt, a.createdAt)
        let seconds = Int64(floor(a.createdAt.timeIntervalSince1970))
        func timestamp(_ micros: Int64?, in url: URL) throws {
            let manifest = url.appendingPathComponent("manifest.json")
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String:Any])
            json["createdAt"] = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(seconds)))
            json["createdAtMicroseconds"] = micros
            let bytes = try JSONSerialization.data(withJSONObject: json)
            try bytes.write(to: manifest)
            let seal = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            try Data((seal + "\n").utf8).write(to: url.appendingPathComponent("manifest.sha256"))
        }
        try timestamp(seconds * 1_000_000 + 123_000, in: first)
        try timestamp(seconds * 1_000_000 + 124_000, in: second)
        let newest = try [first,second].map(MarginLibraryArchive.summary(at:)).sorted { $0.createdAt > $1.createdAt }
        XCTAssertEqual(URL(fileURLWithPath: newest[0].packagePath).lastPathComponent, second.lastPathComponent)
        try timestamp(nil, in: first)
        XCTAssertEqual(try MarginLibraryArchive.inspect(at: first).createdAtMicroseconds, seconds * 1_000_000)
    }

    func testDamagedPayloadAndResealedUnsafePathLeaveTargetAndSiblingFilesIntact() throws {
        let big = rich.appendingPathComponent("Multi-block material.bin")
        XCTAssertTrue(fm.createFile(atPath: big.path, contents: nil))
        let writer = try FileHandle(forWritingTo: big)
        for _ in 0..<5 { try writer.write(contentsOf: Data(repeating: 0x40, count: 600_000)) }
        try writer.close()
        let url = try package()
        let target = work.appendingPathComponent("Empty destination")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let manifest = url.appendingPathComponent("manifest.json"), seal = url.appendingPathComponent("manifest.sha256")
        let goodIndex = try Data(contentsOf: manifest)
        var contents = try XCTUnwrap(JSONSerialization.jsonObject(with: goodIndex) as? [String:Any])
        var entries = try XCTUnwrap(contents["entries"] as? [[String:Any]])
        let index = try XCTUnwrap(entries.firstIndex { ($0["path"] as? String)?.hasSuffix("Multi-block material.bin") == true })
        let path = url.appendingPathComponent("Library").appendingPathComponent(try XCTUnwrap(entries[index]["path"] as? String))
        let bytes = try FileHandle(forUpdating: path)
        try bytes.seek(toOffset: 1_500_000); try bytes.write(contentsOf: Data([0xff])); try bytes.close()
        XCTAssertEqual(try MarginLibraryArchive.summary(at: url).databaseSHA256.count, 64)
        XCTAssertThrowsError(try MarginLibraryArchive.inspect(at: url))
        XCTAssertThrowsError(try MarginLibraryArchive.restoreNew(from: url, to: target))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: target.path).isEmpty)
        let restore = try FileHandle(forWritingTo: path)
        try restore.seek(toOffset: 1_500_000); try restore.write(contentsOf: Data([0x40])); try restore.close()
        XCTAssertNoThrow(try MarginLibraryArchive.inspect(at: url))

        let marker = work.appendingPathComponent("keep-this")
        try Data("Unrelated".utf8).write(to: marker)
        entries[index]["path"] = "../keep-this"
        contents["entries"] = entries
        let changed = try JSONSerialization.data(withJSONObject: contents)
        try changed.write(to: manifest)
        let checksum = SHA256.hash(data: changed).map { String(format: "%02x", $0) }.joined()
        try Data((checksum + "\n").utf8).write(to: seal)
        XCTAssertThrowsError(try MarginLibraryArchive.restoreNew(from: url, to: target))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: target.path).isEmpty)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "Unrelated")
    }

    func testAtomicReplacementAndCollisionHandlingNeverEraseOriginalsOrForeignMaterial() throws {
        let url = try package()
        let before = try MarginLibraryArchive.inspect(at: url)
        let second = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 0, text: "Captured after the first export")
        try library.upsertExcerpt(second)
        let replaced = try MarginLibraryArchive.export(database: library, mode: .full, to: url)
        XCTAssertNotEqual(before.databaseSHA256, replaced.databaseSHA256)
        XCTAssertNotEqual(before.packageDigest, replaced.packageDigest)
        XCTAssertEqual(replaced.packageDigest, try MarginLibraryArchive.inspect(at: url).packageDigest)
        let guarded = work.appendingPathComponent("Reviewed destination")
        try fm.createDirectory(at: guarded, withIntermediateDirectories: true)
        XCTAssertThrowsError(try MarginLibraryArchive.restoreNew(from: url, to: guarded, expectedPackageDigest: before.packageDigest))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: guarded.path).isEmpty)
        let correct = try MarginLibraryArchive.restoreNew(from: url, to: guarded, expectedPackageDigest: replaced.packageDigest)
        XCTAssertEqual(correct.packageDigest, replaced.packageDigest)
        let target = work.appendingPathComponent("Existing folder")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let marker = target.appendingPathComponent("User file")
        try Data("Preserve".utf8).write(to: marker)
        XCTAssertThrowsError(try MarginLibraryArchive.restoreNew(from: url, to: target))
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "Preserve")
        XCTAssertThrowsError(try MarginLibraryArchive.restoreNew(from: url, to: url.appendingPathComponent("restored")))
        XCTAssertThrowsError(try MarginLibraryArchive.export(database: library, mode: .notesOnly, to: rich.appendingPathComponent("nested.aexusbackup")))
        XCTAssertFalse(fm.fileExists(atPath: rich.appendingPathComponent("nested.aexusbackup").path))
        XCTAssertEqual(try String(contentsOf: rich.appendingPathComponent("TXT.rtf"), encoding: .utf8), #"{\rtf1 Reader notes}"#)

        let unowned = url.appendingPathComponent("Preserve unrelated contents")
        try Data([1,2,3]).write(to: unowned)
        XCTAssertThrowsError(try MarginLibraryArchive.export(database: library, mode: .full, to: url))
        XCTAssertEqual(try Data(contentsOf: unowned), Data([1,2,3]))
        try fm.removeItem(at: unowned)
        let finder = url.appendingPathComponent(".DS_Store")
        try Data("Finder cache".utf8).write(to: finder)
        XCTAssertEqual(try MarginLibraryArchive.inspect(at: url).databaseSHA256, replaced.databaseSHA256)
        try fm.removeItem(at: finder)

        let appendix = try XCTUnwrap(fm.enumerator(at: url.appendingPathComponent("Library"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.pathExtension.lowercased() == "pdf" })
        let crossReference = MarginDocument(title: "Borrowed from this backup", filePath: appendix.path, format: .pdf, pageCount: 1)
        try library.upsertDocument(crossReference)
        XCTAssertThrowsError(try MarginLibraryArchive.export(database: library, mode: .notesOnly, to: url))
        XCTAssertTrue(fm.fileExists(atPath: appendix.path))
        XCTAssertEqual(try MarginLibraryArchive.inspect(at: url).databaseSHA256, replaced.databaseSHA256)
    }

    func testCopyOnWritePredecessorPreservesChangedShortenedAndRemovedPayloads() throws {
        let large = library.mediaDirectoryURL.appendingPathComponent("History image.bin")
        let chunk = Data(repeating: 0x53, count: 256 * 1024)
        XCTAssertTrue(fm.createFile(atPath: large.path, contents: nil))
        let stream = try FileHandle(forWritingTo: large)
        for _ in 0..<16 { try stream.write(contentsOf: chunk) }
        try stream.close()
        excerpt.imagePath = large.path
        try library.upsertExcerpt(excerpt)
        let history = NotebookVersionStore(database: library)
        let version = try history.save(owner: .init(kind: .study, id: study.id), label: "COW fixture")
        let toShorten = rich.appendingPathComponent("shortened.bin"), toRemove = rich.appendingPathComponent("removed.bin")
        try chunk.write(to: toShorten)
        try Data("Keep in first backup".utf8).write(to: toRemove)
        let first = try package(name: "Original backup")
        let originalInfo = try MarginLibraryArchive.inspect(at: first)
        excerpt.text = "Changed note"
        try library.upsertExcerpt(excerpt)
        let short = Data("small".utf8)
        try short.write(to: toShorten)
        try fm.removeItem(at: toRemove)
        let second = work.appendingPathComponent("Hourly.aexusbackup")
        let secondInfo = try MarginLibraryArchive.export(database: library, mode: .full, to: second, sharingBlocksWith: first)
        XCTAssertEqual(try MarginLibraryArchive.inspect(at: first).packageDigest, originalInfo.packageDigest)
        let stats = try XCTUnwrap(secondInfo.copyStats)
        let probe = work.appendingPathComponent("clone test")
        if clonefile(original.path, probe.path, 0) == 0 {
            try fm.removeItem(at: probe)
            XCTAssertTrue(stats.usedPreviousDatabase)
            XCTAssertGreaterThan(stats.clonedFiles, 1)
            XCTAssertEqual(stats.sqliteComparedBytes, secondInfo.databaseBytes)
            XCTAssertLessThan(stats.sqlitePatchedBytes, secondInfo.databaseBytes / 2)
        }
        let result = try MarginLibraryArchive.restoreNew(from: second, to: work.appendingPathComponent("Recovered hourly"))
        let restored = try MarginDatabase(path: XCTUnwrap(result.libraryPath))
        let bundle = URL(fileURLWithPath: try XCTUnwrap(restored.getDocument(id: doc.id)?.originalFilePath))
        XCTAssertEqual(try Data(contentsOf: bundle.appendingPathComponent("shortened.bin")), short)
        XCTAssertFalse(fm.fileExists(atPath: bundle.appendingPathComponent("removed.bin").path))
        XCTAssertEqual(restored.getExcerpt(id: excerpt.id)?.text, excerpt.text)

        try history.remove(ids: [version.id], owner: .init(kind: .study, id: study.id))
        let dbInSecond = second.appendingPathComponent("Library/library.sqlite")
        let damage = try FileHandle(forUpdating: dbInSecond)
        try damage.seek(toOffset: 4096 * 4)
        let prior = try XCTUnwrap(damage.read(upToCount: 1)?.first)
        try damage.seek(toOffset: 4096 * 4); try damage.write(contentsOf: Data([prior ^ 0xff])); try damage.close()
        XCTAssertThrowsError(try MarginLibraryArchive.inspect(at: second))
        let last = work.appendingPathComponent("Smaller.aexusbackup")
        let lastInfo = try MarginLibraryArchive.export(database: library, mode: .full, to: last, sharingBlocksWith: second)
        XCTAssertLessThan(lastInfo.databaseBytes, secondInfo.databaseBytes)
        XCTAssertEqual(try MarginLibraryArchive.inspect(at: last).packageDigest, lastInfo.packageDigest)
        XCTAssertThrowsError(try MarginLibraryArchive.inspect(at: second))
    }

    func testLinksAreRejectedAndConcurrentRestoresPublishExactlyOneLibrary() async throws {
        let url = try package()
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: url.appendingPathComponent("manifest.json"))) as? [String:Any]
        let files = try XCTUnwrap(manifest?["entries"] as? [[String:Any]])
        let item = try XCTUnwrap(files.first { ($0["path"] as? String)?.hasSuffix(".png") == true })
        let asset = url.appendingPathComponent("Library").appendingPathComponent(try XCTUnwrap(item["path"] as? String))
        let payload = try Data(contentsOf: asset)
        try fm.removeItem(at: asset)
        try fm.createSymbolicLink(at: asset, withDestinationURL: URL(fileURLWithPath: excerpt.imagePath!))
        let dest = work.appendingPathComponent("Concurrent restore")
        XCTAssertThrowsError(try MarginLibraryArchive.inspect(at: url))
        XCTAssertThrowsError(try MarginLibraryArchive.restoreNew(from: url, to: dest))
        XCTAssertFalse(fm.fileExists(atPath: dest.path))
        try fm.removeItem(at: asset)
        try payload.write(to: asset)
        let results = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for _ in 0..<2 { group.addTask { (try? MarginLibraryArchive.restoreNew(from: url, to: dest)) != nil } }
            var results: [Bool] = []
            for await value in group { results.append(value) }
            return results
        }
        XCTAssertEqual(results.filter { $0 }.count, 1)
        let restored = try MarginDatabase(path: dest.appendingPathComponent("library.sqlite").path)
        XCTAssertEqual(restored.getExcerpt(id: excerpt.id)?.text, excerpt.text)
        XCTAssertEqual(payload, try Data(contentsOf: URL(fileURLWithPath: excerpt.imagePath!)))
    }
}
