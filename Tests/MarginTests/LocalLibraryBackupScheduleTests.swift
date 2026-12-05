import Foundation
import MarginCore
@testable import ReviewEngine
import XCTest

final class LocalLibraryBackupScheduleTests: XCTestCase {
    private var folder: URL!
    private var db: MarginDatabase!
    private var backups: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        db = try MarginDatabase(path: folder.appendingPathComponent("source/library.sqlite").path)
        backups = folder.appendingPathComponent("backups")
        try db.upsertStudySet(.init(title: "Private test library"))
    }
    override func tearDownWithError() throws {
        db = nil
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    func testScheduledCaptureManualCatchupAndOffSwitch() throws {
        var jobs: [Bool] = []
        XCTAssertEqual(try MarginLocalBackupSchedule.run(database: db, force: false).outcome, "manual")
        let enabled = try MarginLocalBackupSchedule.configure(database: db, folder: backups, frequency: .sixHours, mode: .notesOnly) { _, on in jobs.append(on) }
        XCTAssertEqual(enabled.frequency, .sixHours)
        let first = try MarginLocalBackupSchedule.run(database: db, force: false)
        XCTAssertEqual(first.outcome, "saved")
        let package = URL(fileURLWithPath: try XCTUnwrap(first.status.lastPackage))
        XCTAssertEqual(try MarginLibraryArchive.inspect(at: package).mode, .notesOnly)
        XCTAssertEqual(try MarginLocalBackupSchedule.run(database: db, force: false).outcome, "notDue")
        let forced = try MarginLocalBackupSchedule.run(database: db, force: true)
        XCTAssertEqual(forced.outcome, "saved")
        XCTAssertNotEqual(forced.status.lastPackage, first.status.lastPackage)
        let target = folder.appendingPathComponent("restored")
        _ = try MarginLibraryArchive.restoreNew(from: package, to: target)
        let restored = try MarginDatabase(path: target.appendingPathComponent("library.sqlite").path)
        XCTAssertEqual(restored.listStudySets().map(\.title), ["Private test library"])
        XCTAssertNil(try MarginLocalBackupSchedule.status(for: restored).folder)
        _ = try MarginLocalBackupSchedule.configure(database: db, folder: backups, frequency: .manual, mode: .full) { _, on in jobs.append(on) }
        XCTAssertEqual(jobs, [true, false])
        XCTAssertEqual(try MarginLocalBackupSchedule.run(database: db, force: false).outcome, "manual")
    }

    func testConfigurationFailureAndDisconnectedDestinationPreserveLastGoodPackage() throws {
        enum JobError: Error { case refused }
        _ = try MarginLocalBackupSchedule.configure(database: db, folder: backups, frequency: .manual, mode: .full) { _, _ in XCTFail("Manual needs no job") }
        XCTAssertThrowsError(try MarginLocalBackupSchedule.configure(database: db, folder: backups, frequency: .hourly, mode: .studyDocuments) { _,_ in throw JobError.refused })
        XCTAssertEqual(try MarginLocalBackupSchedule.status(for: db).frequency, .manual)
        XCTAssertEqual(try MarginLocalBackupSchedule.status(for: db).mode, .full)
        XCTAssertThrowsError(try MarginLocalBackupSchedule.configure(database: db, folder: db.managedDocumentsDirectory.appendingPathComponent("backups"),
                                                                    frequency: .hourly, mode: .full) { _, _ in XCTFail("Invalid folder") })
        let good = try MarginLocalBackupSchedule.run(database: db, force: true)
        try FileManager.default.moveItem(at: backups, to: folder.appendingPathComponent("offline-drive"))
        XCTAssertThrowsError(try MarginLocalBackupSchedule.run(database: db, force: true))
        let final = try MarginLocalBackupSchedule.status(for: db)
        XCTAssertEqual(final.lastPackage, good.status.lastPackage)
        XCTAssertNotNil(final.lastSuccess); XCTAssertNotNil(final.lastError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path))
    }

    func testHistoryReadsSealedMetadataAndLeavesByteVerificationToChosenPackage() throws {
        _ = try MarginLocalBackupSchedule.configure(database: db, folder: backups, frequency: .manual, mode: .full) { _, _ in }
        let first = try XCTUnwrap(MarginLocalBackupSchedule.run(database: db, force: true).report)
        let second = try XCTUnwrap(MarginLocalBackupSchedule.run(database: db, force: true).report)
        let invalid = backups.appendingPathComponent("broken.aexusbackup")
        try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: false)
        let file = URL(fileURLWithPath: first.packagePath).appendingPathComponent("Library/library.sqlite")
        let handle = try FileHandle(forUpdating: file)
        let end = try handle.seekToEnd()
        try handle.seek(toOffset: end - 1)
        let old = try XCTUnwrap(handle.read(upToCount: 1)?.first)
        try handle.seek(toOffset: end - 1); try handle.write(contentsOf: Data([old ^ 1])); try handle.close()
        let entries = try MarginLocalBackupSchedule.history(in: backups)
        XCTAssertEqual(entries.compactMap { $0.report?.packageDigest }, [second.packageDigest, first.packageDigest])
        XCTAssertEqual(entries.map(\.status), ["indexed", "indexed", "unreadable"])
        XCTAssertNotNil(entries.last?.error)
        XCTAssertThrowsError(try MarginLibraryArchive.inspect(at: URL(fileURLWithPath: first.packagePath)))
        XCTAssertEqual(try MarginLibraryArchive.inspect(at: URL(fileURLWithPath: second.packagePath)).packageDigest, second.packageDigest)
    }
}
