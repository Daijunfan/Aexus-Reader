import AppKit
import CoreGraphics
import Darwin
import Foundation
import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import MarginCore
import MarginUI

private struct V14ResearchBrowserFixtureFailure: Error, CustomStringConvertible, Sendable {
    let description: String
    init(_ description: String) { self.description = description }
}

private struct V14ResearchBrowserHTTPRequest: Decodable, Sendable {
    let sequence: Int
    let path: String
    let query: String
}

/// Real native-consumer coverage. The public drawer owns the WKWebView and its
/// delegates; this test never substitutes completion callbacks or calls Core's
/// completion API. All HTTP traffic and data belong to a disposable fixture.
@MainActor
final class V14ResearchBrowserTests: XCTestCase {
    private typealias FixtureFailure = V14ResearchBrowserFixtureFailure
    private typealias RequestRecord = V14ResearchBrowserHTTPRequest

    @MainActor
    private final class LoopbackServer {
        let directory: URL
        let readyURL: URL
        let requestsURL: URL
        let releaseURL: URL
        let logURL: URL
        private let process = Process()
        private var launched = false
        private var logHandle: FileHandle?
        private(set) var port = 0

        init(directory: URL) {
            self.directory = directory
            readyURL = directory.appendingPathComponent("http-ready.json")
            requestsURL = directory.appendingPathComponent("http-requests.jsonl")
            releaseURL = directory.appendingPathComponent("release-slow-response")
            logURL = directory.appendingPathComponent("http-server.log")
        }

        var baseURL: String { "http://127.0.0.1:\(port)" }

        var requests: [RequestRecord] {
            guard let data = try? Data(contentsOf: requestsURL),
                  let text = String(data: data, encoding: .utf8) else { return [] }
            // A concurrent final line may still be in flight; the next poll will
            // observe it. Every completed request line is independently encoded.
            return text.split(separator: "\n").compactMap {
                try? JSONDecoder().decode(RequestRecord.self, from: Data($0.utf8))
            }
        }

        func start() async throws {
            let paths = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
                + (ProcessInfo.processInfo.environment["PATH"] ?? "")
                    .split(separator: ":").map { String($0) + "/python3" }
            guard let python = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                throw FixtureFailure("The owned loopback fixture requires an installed Python 3 interpreter.")
            }
            let scriptURL = directory.appendingPathComponent("loopback_server.py")
            try Self.script.write(to: scriptURL, atomically: true, encoding: .utf8)
            _ = FileManager.default.createFile(atPath: logURL.path, contents: nil)
            logHandle = try FileHandle(forWritingTo: logURL)
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = [scriptURL.path, directory.path]
            process.currentDirectoryURL = directory
            var environment = ProcessInfo.processInfo.environment
            environment["PYTHONUNBUFFERED"] = "1"
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = logHandle
            process.standardError = logHandle
            try process.run()
            launched = true

            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                if let data = try? Data(contentsOf: readyURL),
                   let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let value = object["port"] as? Int, value > 0 {
                    port = value
                    return
                }
                guard process.isRunning else {
                    let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                    throw FixtureFailure("Owned loopback server exited before binding: \(log)")
                }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            throw FixtureFailure("Owned loopback server did not publish its bound port.")
        }

        func stop() async -> Bool {
            guard launched else {
                try? logHandle?.close()
                logHandle = nil
                return true
            }
            if process.isRunning { process.terminate() }
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            if process.isRunning {
                // This PID belongs to the Process launched above. Never use a
                // process name, process group, shared server or unrelated PID.
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
                let killDeadline = Date().addingTimeInterval(2)
                while process.isRunning && Date() < killDeadline {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            if !process.isRunning { process.waitUntilExit() }
            try? logHandle?.close()
            logHandle = nil
            return !process.isRunning
        }

        private static let script = #"""
        import html
        import http.server
        import json
        import os
        from pathlib import Path
        import socket
        import sys
        import threading
        import time
        import urllib.parse

        root = Path(sys.argv[1])
        log_lock = threading.Lock()
        sequence = 0

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_args):
                pass

            def do_GET(self):
                global sequence
                parsed = urllib.parse.urlsplit(self.path)
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True).get("q", [""])[0]
                with log_lock:
                    sequence += 1
                    current_sequence = sequence
                    record = {"sequence": current_sequence, "path": parsed.path, "query": query}
                    with (root / "http-requests.jsonl").open("a", encoding="utf-8") as output:
                        output.write(json.dumps(record, ensure_ascii=False) + "\n")
                        output.flush()
                        os.fsync(output.fileno())

                if parsed.path == "/abort":
                    try:
                        self.connection.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass
                    self.connection.close()
                    self.close_connection = True
                    return

                body = (
                    '<!doctype html><html><head><meta charset="utf-8">'
                    '<title>Aexus loopback fixture</title>'
                    '<style>body{font:16px sans-serif;margin:28px;color:#17202a}'
                    'pre{white-space:pre-wrap;overflow-wrap:anywhere}</style>'
                    '</head><body><h1>Loopback fixture</h1><pre id="query">'
                    + html.escape(query)
                    + '</pre><p id="request-sequence">'
                    + str(current_sequence)
                    + '</p></body></html>'
                ).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'")
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.flush()
                if parsed.path == "/slow":
                    deadline = time.monotonic() + 12
                    while not (root / "release-slow-response").exists() and time.monotonic() < deadline:
                        time.sleep(0.02)
                try:
                    self.wfile.write(body)
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError, OSError):
                    pass
                self.close_connection = True

        class Server(http.server.ThreadingHTTPServer):
            daemon_threads = True
            allow_reuse_address = False

        server = Server(("127.0.0.1", 0), Handler)
        temporary = root / "http-ready.pending"
        temporary.write_text(json.dumps({"port": server.server_address[1]}), encoding="utf-8")
        os.replace(temporary, root / "http-ready.json")
        server.serve_forever(poll_interval=0.05)
        """#
    }

    @MainActor
    private struct Fixture {
        let directory: URL
        let database: MarginDatabase
        let store: MarginWorkspaceStore
        let document: MarginDocument
        let server: LoopbackServer
        let hostingView: NSHostingView<AnyView>
        let window: NSWindow

        func layout() {
            hostingView.needsLayout = true
            hostingView.layoutSubtreeIfNeeded()
        }

        var webView: WKWebView? {
            Self.findWebView(in: hostingView)
        }

        private static func findWebView(in view: NSView) -> WKWebView? {
            if let browser = view as? WKWebView { return browser }
            for child in view.subviews {
                if let browser = findWebView(in: child) { return browser }
            }
            return nil
        }
    }

    private func withFixture(_ body: @MainActor (Fixture) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v14-research-browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        NSApplication.shared.setActivationPolicy(.prohibited)

        let pdfURL = directory.appendingPathComponent("private-source.pdf")
        var pageBounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let pdf = CGContext(pdfURL as CFURL, mediaBox: &pageBounds, nil) else {
            throw FixtureFailure("Could not create the private source PDF.")
        }
        pdf.beginPDFPage(nil)
        pdf.setFillColor(CGColor(gray: 1, alpha: 1))
        pdf.fill(pageBounds)
        pdf.endPDFPage()
        pdf.closePDF()

        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        let document = MarginDocument(title: "Private browser fixture", filePath: pdfURL.path, pageCount: 1)
        try database.upsertDocument(document)
        let scope = MarginDocumentIndexingScope(executionPolicy: .synchronous)
        let store = MarginWorkspaceStore(
            database: database, indexingScope: scope, preferencePersistencePolicy: .synchronous
        )
        store.openDocument(document)
        let server = LoopbackServer(directory: directory)
        var window: NSWindow?
        var hosting: NSHostingView<AnyView>?

        do {
            try await server.start()
            // Every provider is pointed at the owned loopback fixture before the
            // view exists. No page, resource or URL in this fixture uses the internet.
            for provider in ["video", "dictionary", "text", "academic", "questions", "images", "translation", "pdf"] {
                try store.setResearchPreference(
                    "research.browser.template.\(provider)",
                    value: "\(server.baseURL)/search?provider=\(provider)&q=%s"
                )
            }
            try store.setResearchPreference("research.browser.provider", value: "text")
            try store.setResearchPreference("research.browser.locked", value: "false")
            XCTAssertTrue(store.requestResearch(query: "A local query before the browser is requested"))
            let localID = try XCTUnwrap(store.researchQueryRequest?.id)

            let hostingView = NSHostingView(rootView: AnyView(
                ResearchReferenceDrawerView(store: store).frame(width: 520, height: 760)
            ))
            hostingView.frame = NSRect(x: 0, y: 0, width: 520, height: 760)
            let offscreenWindow = NSWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: 520, height: 760),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            offscreenWindow.isReleasedWhenClosed = false
            offscreenWindow.isExcludedFromWindowsMenu = true
            offscreenWindow.contentView = hostingView
            offscreenWindow.orderOut(nil)
            hosting = hostingView
            window = offscreenWindow
            let fixture = Fixture(
                directory: directory, database: database, store: store, document: document,
                server: server, hostingView: hostingView, window: offscreenWindow
            )
            fixture.layout()
            try await waitFor("public drawer appearance and local-query consumption") {
                fixture.layout()
                return database.getSetting(forKey: "research.browser.last-request-id") == localID.uuidString
            }
            try await body(fixture)
            hostingView.rootView = AnyView(EmptyView())
            fixture.layout()
            try await Task.sleep(nanoseconds: 50_000_000)
            offscreenWindow.contentView = nil
            offscreenWindow.close()
            try await store.flushPendingPreferences()
            try await store.flushPendingReaderProgress()
            await scope.closeAndJoin(cancelPending: true)
            let stopped = await server.stop()
            XCTAssertTrue(stopped, "The owned loopback server did not stop.")
        } catch {
            hosting?.rootView = AnyView(EmptyView())
            hosting?.layoutSubtreeIfNeeded()
            window?.contentView = nil
            window?.orderOut(nil)
            window?.close()
            await scope.closeAndJoin(cancelPending: true)
            let stopped = await server.stop()
            XCTAssertTrue(stopped, "The owned loopback server did not stop after a test failure.")
            throw error
        }
    }

    private func waitFor(
        _ label: String, timeout: TimeInterval = 15, condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                throw FixtureFailure("Timed out waiting for \(label). No browser execution was assumed.")
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func receipt(
        for request: ResearchBrowserCommandRequest, in fixture: Fixture,
        expected: ResearchBrowserCommandStatus, timeout: TimeInterval = 15
    ) async throws -> ResearchBrowserCommandResult {
        try await waitFor("native \(request.action.rawValue) receipt for \(request.id)", timeout: timeout) {
            fixture.layout()
            guard let result = fixture.store.researchBrowserCommandResult else { return false }
            return result.requestID == request.id && result.status != .queued
        }
        let result = try XCTUnwrap(fixture.store.researchBrowserCommandResult)
        XCTAssertEqual(result.requestID, request.id)
        XCTAssertEqual(result.action, request.action)
        XCTAssertNotNil(result.completedAt)
        XCTAssertFalse(result.message.isEmpty)
        guard result.status == expected else {
            throw FixtureFailure("Native \(request.action.rawValue) returned \(result.status.rawValue), expected \(expected.rawValue): \(result.message)")
        }
        XCTAssertFalse(fixture.window.isVisible)
        XCTAssertFalse(fixture.window.isKeyWindow)
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
        return result
    }

    private func evaluateText(_ script: String, in browser: WKWebView) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            browser.evaluateJavaScript(script) { value, error in
                if let error { continuation.resume(throwing: error); return }
                guard let text = value as? String else {
                    continuation.resume(throwing: FixtureFailure("WebKit did not return the expected DOM string."))
                    return
                }
                continuation.resume(returning: text)
            }
        }
    }

    private func query(in browser: WKWebView) -> String? {
        guard let url = browser.url else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "q" })?.value
    }

    func testPublicDrawerExecutesCorrelatedLoopbackBrowserCommandsWithoutShowingWindow() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.document.id))
            XCTAssertNil(store.researchBrowserCommandRequest)
            XCTAssertNil(fixture.webView)
            XCTAssertTrue(fixture.server.requests.isEmpty)

            try store.setResearchPreference(
                "research.browser.template.text",
                value: "\(fixture.server.baseURL)/search?provider=updated&q=%s"
            )
            XCTAssertTrue(store.requestResearch(query: "Second local-only handoff before explicit search"))
            let handoffID = try XCTUnwrap(store.researchQueryRequest?.id)
            try await waitFor("second local handoff without web creation") {
                fixture.layout()
                return fixture.database.getSetting(forKey: "research.browser.last-request-id") == handoffID.uuidString
            }
            try await Task.sleep(nanoseconds: 150_000_000)
            XCTAssertTrue(fixture.server.requests.isEmpty, "Appearance, local handoff or preference changes started HTTP.")
            XCTAssertNil(fixture.webView, "The drawer eagerly created WebKit before explicit browser navigation.")

            // These failures are emitted by the mounted real consumer, not a
            // test completion hook. No action may manufacture an executed receipt.
            for action in [ResearchBrowserAction.back, .forward, .reload, .stop] {
                let request = try store.requestResearchBrowserAction(action)
                _ = try await receipt(for: request, in: fixture, expected: .failed)
            }
            let prematurePDF = fixture.directory.appendingPathComponent("before-search.pdf")
            let premature = try store.requestResearchBrowserAction(.savePDF, outputPath: prematurePDF.path)
            _ = try await receipt(for: premature, in: fixture, expected: .failed)
            XCTAssertFalse(FileManager.default.fileExists(atPath: prematurePDF.path))
            XCTAssertTrue(fixture.server.requests.isEmpty)
            XCTAssertNil(fixture.webView)

            let fullQuery = "完整选择原文：研究浏览器必须保留全部内容。\n"
                + String(repeating: "Unicode ✓ & # + / % \" < > and a complete sentence. ", count: 5)
                + "最后一段也必须到达本地服务器。"
            let first = try store.requestResearchBrowserAction(.search, query: fullQuery)
            XCTAssertEqual(first.query, fullQuery)
            XCTAssertEqual(store.researchBrowserCommandResult?.status, .queued)
            _ = try await receipt(for: first, in: fixture, expected: .executed)
            try await waitFor("actual WKWebView attachment") {
                fixture.layout()
                return fixture.webView != nil
            }
            let browser = try XCTUnwrap(fixture.webView)
            XCTAssertTrue(browser.window === fixture.window)
            XCTAssertEqual(browser.url?.host, "127.0.0.1")
            XCTAssertEqual(query(in: browser), fullQuery)
            let firstDOMQuery = try await evaluateText("document.getElementById('query').textContent", in: browser)
            XCTAssertEqual(firstDOMQuery, fullQuery)
            XCTAssertFalse(browser.isLoading)
            XCTAssertTrue(fixture.server.requests.contains { $0.path == "/search" && $0.query == fullQuery })

            let secondQuery = "A second explicit loopback page for native history"
            let second = try store.requestResearchBrowserAction(.search, query: secondQuery)
            XCTAssertNotEqual(first.id, second.id)
            _ = try await receipt(for: second, in: fixture, expected: .executed)
            XCTAssertEqual(query(in: browser), secondQuery)
            XCTAssertTrue(browser.canGoBack)

            let back = try store.requestResearchBrowserAction(.back)
            _ = try await receipt(for: back, in: fixture, expected: .executed)
            XCTAssertEqual(query(in: browser), fullQuery)
            let backDOMQuery = try await evaluateText("document.getElementById('query').textContent", in: browser)
            XCTAssertEqual(backDOMQuery, fullQuery)
            XCTAssertTrue(browser.canGoForward)

            let forward = try store.requestResearchBrowserAction(.forward)
            _ = try await receipt(for: forward, in: fixture, expected: .executed)
            XCTAssertEqual(query(in: browser), secondQuery)
            let previousSequence = try await evaluateText("document.getElementById('request-sequence').textContent", in: browser)
            let reload = try store.requestResearchBrowserAction(.reload)
            _ = try await receipt(for: reload, in: fixture, expected: .executed)
            let reloadedSequence = try await evaluateText("document.getElementById('request-sequence').textContent", in: browser)
            XCTAssertNotEqual(reloadedSequence, previousSequence, "Reload did not obtain a new loopback response.")
            XCTAssertEqual(query(in: browser), secondQuery)
            XCTAssertFalse(browser.isLoading)

            let destination = fixture.directory.appendingPathComponent("saved/page.pdf")
            let save = try store.requestResearchBrowserAction(.savePDF, outputPath: destination.path)
            let saved = try await receipt(for: save, in: fixture, expected: .executed, timeout: 20)
            XCTAssertEqual(saved.outputPath, destination.path)
            let data = try Data(contentsOf: destination)
            XCTAssertTrue(data.starts(with: Data("%PDF-".utf8)))
            XCTAssertGreaterThan(data.count, 1000)
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertGreaterThan(pdf.pageCount, 0)
            XCTAssertTrue((pdf.string ?? "").contains("Loopback fixture"), "Saved PDF omitted the actual loaded page content.")

            // The consumer must report an actual write failure, including its
            // request identity, after WebKit capture succeeds.
            let blockedParent = fixture.directory.appendingPathComponent("not-a-directory")
            let sentinel = Data("owned regular file".utf8)
            try sentinel.write(to: blockedParent)
            let blockedDestination = blockedParent.appendingPathComponent("page.pdf")
            let failedSave = try store.requestResearchBrowserAction(.savePDF, outputPath: blockedDestination.path)
            let failedSaved = try await receipt(for: failedSave, in: fixture, expected: .failed, timeout: 20)
            XCTAssertNil(failedSaved.outputPath)
            XCTAssertEqual(try Data(contentsOf: blockedParent), sentinel)
            XCTAssertFalse(FileManager.default.fileExists(atPath: blockedDestination.path))

            let aborted = try store.requestResearchBrowserAction(.search, query: "\(fixture.server.baseURL)/abort")
            _ = try await receipt(for: aborted, in: fixture, expected: .failed)
            XCTAssertTrue(fixture.server.requests.contains { $0.path == "/abort" })

            let slow = try store.requestResearchBrowserAction(.search, query: "\(fixture.server.baseURL)/slow")
            try await waitFor("real in-flight loopback WebKit navigation") {
                fixture.layout()
                return fixture.server.requests.contains { $0.path == "/slow" } && browser.isLoading
            }
            XCTAssertEqual(store.researchBrowserCommandResult?.requestID, slow.id)
            XCTAssertEqual(store.researchBrowserCommandResult?.status, .queued)
            let stop = try store.requestResearchBrowserAction(.stop)
            XCTAssertNotEqual(stop.id, slow.id)
            let stopped = try await receipt(for: stop, in: fixture, expected: .executed)
            try await waitFor("WebKit loading to stop") { !browser.isLoading }
            try Data("release".utf8).write(to: fixture.server.releaseURL)
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertEqual(store.researchBrowserCommandResult?.requestID, stop.id)
            XCTAssertEqual(store.researchBrowserCommandResult?.status, .executed)
            XCTAssertEqual(store.researchBrowserCommandResult, stopped, "A retired navigation overwrote the newer stop receipt.")
            XCTAssertFalse(fixture.window.isVisible)
            XCTAssertFalse(fixture.window.isKeyWindow)
        }
    }
}
