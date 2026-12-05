import XCTest
import Foundation
import MarginCore
import MarginUI

final class MarginApplicationEntryTests: XCTestCase {

    private func builtAppBinaryURL() -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return repoRoot.appendingPathComponent(".build/debug/AexusMarginReader")
    }

    func testUnknownDoubleDashFlagExitsImmediatelyWithCode2() throws {
        let appBin = builtAppBinaryURL()
        guard FileManager.default.isExecutableFile(atPath: appBin.path) else {
            throw XCTSkip("AexusMarginReader debug binary not built yet at \(appBin.path)")
        }

        let process = Process()
        process.executableURL = appBin
        process.arguments = ["--ui-snapshot"]
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "AEXUS_MARGIN_CLI")
        env["AEXUS_HEADLESS_TEST"] = "1"
        process.environment = env

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()

        let start = Date()
        try process.run()
        let deadline = Date().addingTimeInterval(5.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            XCTFail("AexusMarginReader hung on unknown --ui-snapshot flag instead of exiting immediately with code 2")
            return
        }

        let elapsed = Date().timeIntervalSince(start)
        let stderrText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 2, "Expected exit code 2 for unknown --* flag; stderr=\(stderrText)")
        XCTAssertTrue(stderrText.contains("--ui-snapshot"), "Expected stderr usage error to mention unknown flag; stderr=\(stderrText)")
        XCTAssertLessThan(elapsed, 3.0, "Unknown flag should exit immediately, took \(elapsed)s")
    }

    func testHeadlessWithUnknownDoubleDashFlagAlsoExitsWithCode2() throws {
        let appBin = builtAppBinaryURL()
        guard FileManager.default.isExecutableFile(atPath: appBin.path) else {
            throw XCTSkip("AexusMarginReader debug binary not built yet at \(appBin.path)")
        }

        let process = Process()
        process.executableURL = appBin
        process.arguments = ["--headless", "--not-a-real-flag"]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()

        try process.run()
        let deadline = Date().addingTimeInterval(5.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            XCTFail("AexusMarginReader --headless --not-a-real-flag hung instead of exiting with code 2")
            return
        }

        let stderrText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 2)
        XCTAssertTrue(stderrText.contains("--not-a-real-flag"))
    }

    @MainActor
    func testMN4CanonicalThemeOrderAndDocumentReaderThreeRowHeights() {
        XCTAssertEqual(
            ThemePreset.canonicalPickerOrder.map(\.canonicalShortTitle),
            ["白色", "棕褐色", "灰色", "暗黑", "绿色"]
        )
        XCTAssertEqual(DocumentReaderTopToolbarView.titlebarRailHeight, 32)
        XCTAssertEqual(DocumentReaderTopToolbarView.navigationRowHeight, 32)
        XCTAssertEqual(MarginTokens.docTabBarHeight, 34)
        XCTAssertEqual(DocumentReaderTopToolbarView.documentControlsHeight, 38)
    }
}
