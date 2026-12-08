import XCTest
import Foundation
import Dispatch
import Darwin
@testable import MindMapCore

final class V10LiveTests: XCTestCase {
    func testSecondListenerCannotReplaceAnActiveEndpoint() throws {
        let directory = try LiveSocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("live.sock").path
        let listener = try LiveIPC.makeListener(at: path)
        defer { LiveSocketFixture.closeListener(listener) }
        let identity = try LiveSocketFixture.identity(at: path)

        for descriptor in [listener.socket, listener.lease] {
            let flags = Darwin.fcntl(descriptor, F_GETFD)
            XCTAssertGreaterThanOrEqual(flags, 0)
            XCTAssertEqual(flags & FD_CLOEXEC, FD_CLOEXEC)
        }
        XCTAssertThrowsError(try LiveSocketFixture.startAndCloseListener(at: path))
        XCTAssertEqual(try LiveSocketFixture.identity(at: path), identity)
        XCTAssertTrue(try LiveSocketFixture.isListening(listener.socket))
    }

    func testClosedListenerLeavesAStaleSocketThatCanBeRestarted() throws {
        let directory = try LiveSocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("live.sock").path
        let original = try LiveIPC.makeListener(at: path)
        LiveSocketFixture.closeListener(original)

        XCTAssertEqual(try LiveSocketFixture.identity(at: path).kind, mode_t(S_IFSOCK))
        let restarted = try LiveIPC.makeListener(at: path)
        defer { LiveSocketFixture.closeListener(restarted) }
        XCTAssertTrue(try LiveSocketFixture.isListening(restarted.socket))
        XCTAssertEqual(try LiveSocketFixture.identity(at: path).kind, mode_t(S_IFSOCK))
    }

    func testListenerStartupPreservesAnExistingRegularFile() throws {
        let directory = try LiveSocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endpoint = directory.appendingPathComponent("live.sock")
        let expected = Data([0x00, 0xFF, 0x41, 0x78, 0x0A])
        try expected.write(to: endpoint)
        let identity = try LiveSocketFixture.identity(at: endpoint.path)

        XCTAssertThrowsError(try LiveSocketFixture.startAndCloseListener(at: endpoint.path))
        XCTAssertEqual(try LiveSocketFixture.identity(at: endpoint.path), identity)
        XCTAssertEqual(try Data(contentsOf: endpoint), expected)
    }

    func testActiveLegacyListenerWithoutLeaseKeepsItsEndpoint() throws {
        let directory = try LiveSocketFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("live.sock").path
        let listener = try LiveIPC.makeListener(at: path)
        // Simulate an older process that listens without holding the new lease.
        _ = Darwin.close(listener.lease)
        defer { _ = Darwin.close(listener.socket) }
        let identity = try LiveSocketFixture.identity(at: path)

        XCTAssertThrowsError(try LiveSocketFixture.startAndCloseListener(at: path))
        XCTAssertEqual(try LiveSocketFixture.identity(at: path), identity)
        XCTAssertTrue(try LiveSocketFixture.isListening(listener.socket))
    }

    func testLegacyEnvelopesDecodeWithoutSessionIdentity() throws {
        let decoder = JSONDecoder()
        let request = try decoder.decode(
            LiveRequest.self, from: Data(#"{"args":["status"]}"#.utf8)
        )
        XCTAssertEqual(request.args, ["status"])
        XCTAssertNil(request.sessionID)
        XCTAssertNil(request.revision)

        let response = try decoder.decode(
            LiveResponse.self, from: Data(#"{"ok":true,"message":"OK"}"#.utf8)
        )
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.message, "OK")
        XCTAssertNil(response.sessionID)
        XCTAssertNil(response.revision)
    }

    func testSessionIdentityAndRevisionSurviveTransport() throws {
        let sessionID = UUID()
        let revision = 37
        let client = try LiveSocketFixture.client { request in
            LiveResponse(
                message: request.args.first ?? "",
                revision: request.revision,
                sessionID: request.sessionID
            )
        }
        defer { _ = Darwin.close(client) }

        let response = try LiveSocketFixture.exchange(
            LiveRequest(["snapshot"], revision: revision, sessionID: sessionID),
            over: client
        )
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.message, "snapshot")
        XCTAssertEqual(response.sessionID, sessionID)
        XCTAssertEqual(response.revision, revision)
    }

    func testUnfinishedClientDoesNotPreventIndependentRequest() throws {
        let echo: @Sendable (LiveRequest) async -> LiveResponse = { request in
            LiveResponse(message: request.args.first ?? "")
        }
        let handled = DispatchSemaphore(value: 0)
        let slowClient = try LiveSocketFixture.client { request in
            handled.signal()
            return await echo(request)
        }
        defer { _ = Darwin.close(slowClient) }

        // A complete JSON value is still an unfinished request until SHUT_WR.
        // Keep it open while another connection traverses the whole transport.
        try LiveSocketFixture.write(
            JSONEncoder().encode(LiveRequest(["slow"])), to: slowClient
        )

        let fastClient = try LiveSocketFixture.client(handler: echo)
        defer { _ = Darwin.close(fastClient) }
        let fastResponse = try LiveSocketFixture.exchange(
            LiveRequest(["fast"]), over: fastClient
        )
        XCTAssertTrue(fastResponse.ok)
        XCTAssertEqual(fastResponse.message, "fast")

        XCTAssertEqual(handled.wait(timeout: .now() + .milliseconds(350)), .timedOut)
        try LiveSocketFixture.finishWriting(slowClient)
        let slowResponse = try LiveSocketFixture.response(from: slowClient)
        XCTAssertTrue(slowResponse.ok)
        XCTAssertEqual(slowResponse.message, "slow")
    }

    func testMalformedJSONReturnsFailureWithoutCallingHandler() throws {
        let invocation = LiveHandlerInvocation()
        let client = try LiveSocketFixture.client { _ in
            invocation.record()
            return LiveResponse(message: "Handler must not run")
        }
        defer { _ = Darwin.close(client) }

        try LiveSocketFixture.write(Data("{\"args\":[".utf8), to: client)
        try LiveSocketFixture.finishWriting(client)
        let response = try LiveSocketFixture.response(from: client)

        XCTAssertFalse(response.ok)
        XCTAssertFalse(response.message.isEmpty)
        XCTAssertFalse(invocation.wasCalled)
    }

    func testUnencodableResponseBecomesOneCompleteFailureResponse() throws {
        let client = try LiveSocketFixture.client { _ in
            LiveResponse(message: "Invalid numeric response", zoom: Double.nan)
        }
        defer { _ = Darwin.close(client) }

        // response(from:) reads through EOF and decodes the complete stream.
        // A partial response followed by another JSON object cannot pass.
        let response = try LiveSocketFixture.exchange(
            LiveRequest(["status"]), over: client
        )
        XCTAssertFalse(response.ok)
        XCTAssertFalse(response.message.isEmpty)
        XCTAssertNil(response.zoom)
    }

    func testLargeUnicodeRequestAndResponseRemainComplete() throws {
        let expected = String(repeating: "aβ界🙂\n", count: 32_768)
        let client = try LiveSocketFixture.client(responseBufferBytes: 4_096) { request in
            LiveResponse(message: request.args.last ?? "")
        }
        defer { _ = Darwin.close(client) }

        // This exceeds both the socket send buffer and the transport read chunk.
        // Unicode plus JSON escaping also detects byte/string truncation.
        let response = try LiveSocketFixture.exchange(
            LiveRequest(["echo", expected]), over: client
        )
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.message, expected)
    }
}

/// The boolean is always accessed under the same lock; no lock spans an await.
private final class LiveHandlerInvocation: @unchecked Sendable {
    private let lock = NSLock()
    private var called = false

    func record() {
        lock.lock()
        defer { lock.unlock() }
        called = true
    }

    var wasCalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return called
    }
}

private enum LiveSocketFixture {
    private enum Failure: Error {
        case systemCall(String, Int32)
        case zeroLengthWrite
    }

    struct EndpointIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let kind: mode_t
    }

    /// mkdtemp atomically creates a directory owned solely by this test.
    /// A short /tmp path also stays within sockaddr_un's pathname capacity.
    static func temporaryDirectory() throws -> URL {
        var template = Array("/tmp/aexus-v10-live-XXXXXX".utf8CString)
        let path = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let created = Darwin.mkdtemp(buffer.baseAddress!) else { return nil }
            return String(cString: created)
        }
        guard let path else { throw Failure.systemCall("mkdtemp", errno) }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func identity(at path: String) throws -> EndpointIdentity {
        var attributes = stat()
        guard Darwin.lstat(path, &attributes) == 0 else {
            throw Failure.systemCall("lstat", errno)
        }
        return EndpointIdentity(
            device: attributes.st_dev, inode: attributes.st_ino,
            kind: attributes.st_mode & mode_t(S_IFMT)
        )
    }

    /// Prove that this exact listener can accept a new connection to its address.
    /// An older startup probe may already have queued an empty, closed connection;
    /// only receiving our marker counts as success. Every retry shares one deadline.
    static func isListening(_ descriptor: Int32) throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var address = sockaddr_un()
        var length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(descriptor, $0, &length)
            }
        }
        guard named == 0 else { throw Failure.systemCall("getsockname", errno) }

        let client = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard client >= 0 else { throw Failure.systemCall("probe socket", errno) }
        defer { _ = Darwin.close(client) }
        try configureProbeSocket(client, writesMarker: true)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(client, $0, length)
            }
        }
        if connected != 0 {
            let code = errno
            guard code == EINPROGRESS || isRetryable(code) else {
                throw Failure.systemCall("probe connect", code)
            }
        }
        try waitFor(client, events: Int16(POLLOUT), until: deadline)
        var connectionError: Int32 = 0
        var errorSize = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(
            client, SOL_SOCKET, SO_ERROR, &connectionError, &errorSize
        ) == 0 else { throw Failure.systemCall("probe SO_ERROR", errno) }
        guard connectionError == 0 else {
            throw Failure.systemCall("probe connect completion", connectionError)
        }

        let expected: UInt8 = 0xA5
        while true {
            try waitFor(client, events: Int16(POLLOUT), until: deadline)
            let written = withUnsafeBytes(of: expected) {
                Darwin.write(client, $0.baseAddress, $0.count)
            }
            if written == 1 { break }
            let code = written == 0 ? EIO : errno
            if written < 0 && isRetryable(code) { continue }
            throw Failure.systemCall("probe marker write", code)
        }

        // Borrow the listener without closing it; restore its original flags
        // even when a poll, accept, read or handshake assertion fails.
        return try withNonblocking(descriptor) {
            while true {
                try waitFor(descriptor, events: Int16(POLLIN), until: deadline)
                let accepted = Darwin.accept(descriptor, nil, nil)
                if accepted < 0 {
                    let code = errno
                    if isRetryable(code) || code == ECONNABORTED { continue }
                    throw Failure.systemCall("probe accept", code)
                }
                defer { _ = Darwin.close(accepted) }
                try configureProbeSocket(accepted, writesMarker: false)
                while true {
                    try waitFor(accepted, events: Int16(POLLIN), until: deadline)
                    var marker: UInt8 = 0
                    let received = Darwin.read(accepted, &marker, 1)
                    if received == 0 { break } // The old startup probe closed.
                    if received < 0 {
                        let code = errno
                        if isRetryable(code) { continue }
                        if code == ECONNRESET { break } // Also a closed probe.
                        throw Failure.systemCall("probe marker read", code)
                    }
                    return received == 1 && marker == expected
                }
            }
        }
    }

    private static func isRetryable(_ code: Int32) -> Bool {
        code == EINTR || code == EAGAIN || code == EWOULDBLOCK
    }

    private static func configureProbeSocket(_ descriptor: Int32, writesMarker: Bool) throws {
        if writesMarker {
            var noSignal: Int32 = 1
            guard Darwin.setsockopt(
                descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                socklen_t(MemoryLayout<Int32>.size)
            ) == 0 else { throw Failure.systemCall("probe SO_NOSIGPIPE", errno) }
        }
        let flags = Darwin.fcntl(descriptor, F_GETFL)
        guard flags >= 0,
              Darwin.fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw Failure.systemCall("probe nonblocking", errno)
        }
    }

    private static func withNonblocking<T>(
        _ descriptor: Int32, operation: () throws -> T
    ) throws -> T {
        let flags = Darwin.fcntl(descriptor, F_GETFL)
        guard flags >= 0,
              Darwin.fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw Failure.systemCall("listener nonblocking", errno)
        }
        let result = Result<T, Error> { try operation() }
        guard Darwin.fcntl(descriptor, F_SETFL, flags) == 0 else {
            throw Failure.systemCall("restore listener flags", errno)
        }
        return try result.get()
    }

    private static func waitFor(
        _ descriptor: Int32, events: Int16, until deadline: TimeInterval
    ) throws {
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                throw Failure.systemCall("listener proof deadline", ETIMEDOUT)
            }
            let milliseconds = Int32(min(5_000, max(1, (remaining * 1_000).rounded(.up))))
            var item = pollfd(fd: descriptor, events: events, revents: 0)
            let ready = Darwin.poll(&item, 1, milliseconds)
            if ready < 0 {
                let code = errno
                if code == EINTR { continue }
                throw Failure.systemCall("probe poll", code)
            }
            if ready == 0 { continue }
            if item.revents & Int16(POLLNVAL) != 0 {
                throw Failure.systemCall("probe poll descriptor", EBADF)
            }
            if item.revents & (events | Int16(POLLERR) | Int16(POLLHUP)) != 0 {
                return
            }
        }
    }

    static func closeListener(_ listener: (socket: Int32, lease: Int32)) {
        _ = Darwin.close(listener.socket)
        _ = Darwin.close(listener.lease)
    }

    /// If a rejection assertion unexpectedly succeeds, still release both fds.
    static func startAndCloseListener(at path: String) throws {
        let listener = try LiveIPC.makeListener(at: path)
        closeListener(listener)
    }

    /// Own both descriptors during setup, then transfer the server descriptor
    /// exactly once. Only the returned client remains owned by the test.
    static func client(
        responseBufferBytes: Int32? = nil,
        handler: @escaping @Sendable (LiveRequest) async -> LiveResponse
    ) throws -> Int32 {
        var descriptors: [Int32] = [-1, -1]
        let result = descriptors.withUnsafeMutableBufferPointer { buffer in
            Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, buffer.baseAddress!)
        }
        guard result == 0 else { throw Failure.systemCall("socketpair", errno) }
        let client = descriptors[0]
        let server = descriptors[1]

        do {
            // A regression must fail with a bounded I/O error, not hang XCTest.
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            guard Darwin.setsockopt(
                client, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                socklen_t(MemoryLayout<timeval>.size)
            ) == 0 else { throw Failure.systemCall("SO_RCVTIMEO", errno) }
            guard Darwin.setsockopt(
                client, SOL_SOCKET, SO_SNDTIMEO, &timeout,
                socklen_t(MemoryLayout<timeval>.size)
            ) == 0 else { throw Failure.systemCall("SO_SNDTIMEO", errno) }

            // socketpair bypasses the listener's socket configuration.
            var noSignal: Int32 = 1
            for descriptor in [client, server] {
                guard Darwin.setsockopt(
                    descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                    socklen_t(MemoryLayout<Int32>.size)
                ) == 0 else { throw Failure.systemCall("SO_NOSIGPIPE", errno) }
            }
            if var size = responseBufferBytes {
                guard Darwin.setsockopt(
                    server, SOL_SOCKET, SO_SNDBUF, &size,
                    socklen_t(MemoryLayout<Int32>.size)
                ) == 0 else { throw Failure.systemCall("SO_SNDBUF", errno) }
            }
        } catch {
            _ = Darwin.close(client)
            _ = Darwin.close(server)
            throw error
        }

        LiveIPC.handleConnection(server, handler: handler)
        return client
    }

    static func exchange(_ request: LiveRequest, over client: Int32) throws -> LiveResponse {
        try write(JSONEncoder().encode(request), to: client)
        try finishWriting(client)
        return try response(from: client)
    }

    static func finishWriting(_ client: Int32) throws {
        guard Darwin.shutdown(client, SHUT_WR) == 0 else {
            throw Failure.systemCall("shutdown", errno)
        }
    }

    static func write(_ data: Data, to client: Int32) throws {
        try data.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(
                    client, start.advanced(by: offset), buffer.count - offset
                )
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    throw Failure.systemCall("write", code)
                }
                guard count > 0 else { throw Failure.zeroLengthWrite }
                offset += count
            }
        }
    }

    static func response(from client: Int32) throws -> LiveResponse {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(client, bytes.baseAddress, bytes.count)
            }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                throw Failure.systemCall("read", code)
            }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return try JSONDecoder().decode(LiveResponse.self, from: data)
    }
}
