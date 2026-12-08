import Foundation
import Dispatch
import Darwin

public struct LiveRequest: Codable, Sendable {
    public var args: [String]
    public var workbook: Workbook?
    public var revision: Int?
    /// The stable Store identity from the snapshot, independent of its revision.
    /// Optional decoding keeps older request envelopes readable.
    public var sessionID: UUID?

    public init(
        _ args: [String],
        workbook: Workbook? = nil,
        revision: Int? = nil,
        sessionID: UUID? = nil
    ) {
        self.args = args
        self.workbook = workbook
        self.revision = revision
        self.sessionID = sessionID
    }
}

public struct LiveResponse: Codable, Sendable {
    public var ok: Bool
    public var message: String
    public var workbook: Workbook?
    public var sheetIndex: Int?
    public var selection: [UUID]?
    public var mode: String?
    public var editingID: UUID?
    public var revision: Int?
    /// Supplied by the owning Store, never generated for an individual request.
    public var sessionID: UUID?
    public var isDirty: Bool?
    public var filePath: String?
    public var zoom: Double?
    public var focusID: UUID?
    public var fitRequest: Int?
    public var showMinimap: Bool?
    public var canUndo: Bool?
    public var canRedo: Bool?

    public init(
        ok: Bool = true,
        message: String = "",
        workbook: Workbook? = nil,
        sheetIndex: Int? = nil,
        selection: [UUID]? = nil,
        revision: Int? = nil,
        sessionID: UUID? = nil,
        mode: String? = nil,
        editingID: UUID? = nil,
        isDirty: Bool? = nil,
        filePath: String? = nil,
        zoom: Double? = nil,
        focusID: UUID? = nil,
        fitRequest: Int? = nil,
        showMinimap: Bool? = nil,
        canUndo: Bool? = nil,
        canRedo: Bool? = nil
    ) {
        self.ok = ok
        self.message = message
        self.workbook = workbook
        self.sheetIndex = sheetIndex
        self.selection = selection
        self.revision = revision
        self.sessionID = sessionID
        self.mode = mode
        self.editingID = editingID
        self.isDirty = isDirty
        self.filePath = filePath
        self.zoom = zoom
        self.focusID = focusID
        self.fitRequest = fitRequest
        self.showMinimap = showMinimap
        self.canUndo = canUndo
        self.canRedo = canRedo
    }
}
public enum LiveIPC {
    /// EOF-framed socket I/O can block while a peer is still sending or reading.
    /// Keep that work off Swift's cooperative executor, and let independent
    /// clients progress even when another connection has not half-closed yet.
    private static let transportQueue = DispatchQueue(
        label: "com.aexus.mindmap.live-transport",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public static var path: String {
        if let alternate = ProcessInfo.processInfo.environment["AEXUS_MIND_SOCKET"],
           !alternate.isEmpty, alternate.hasPrefix("/"), alternate.utf8.count < 100 {
            return alternate
        }
        return "/tmp/aexus-mind-\(getuid()).sock"
    }

    private static func socketError(_ context: String, code: Int32 = errno) -> NSError {
        NSError(
            domain: "AexusMind.IPC",
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: "\(context): \(String(cString: strerror(code)))"]
        )
    }

    private static func withAddress<T>(
        _ path: String,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> T
    ) -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            bytes.withUnsafeBytes { source in target.copyBytes(from: source) }
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    private static func configureSocket(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFD)
        guard flags >= 0, fcntl(fd, F_SETFD, flags | FD_CLOEXEC) == 0 else {
            throw socketError("fcntl close-on-exec")
        }
        var enabled: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled,
                         socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw socketError("setsockopt")
        }
    }

    private static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw socketError("socket") }
        do {
            try configureSocket(fd)
        } catch {
            Darwin.close(fd)
            throw error
        }
        return fd
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, start.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    throw socketError("write", code: count == 0 ? EIO : errno)
                }
                offset += count
            }
        }
    }

    private static func readAll(_ fd: Int32) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var readiness = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                Darwin.recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT)
            }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                guard code == EAGAIN || code == EWOULDBLOCK else { throw socketError("read", code: code) }
                // Darwin can miss a blocking reader's wakeup after a backpressured peer half-closes.
                // Recheck the descriptor periodically. Only recv returning zero completes the frame.
                if Darwin.poll(&readiness, 1, 250) < 0 && errno != EINTR { throw socketError("poll read") }
                continue
            }
            if count == 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }

    public static func request(_ request: LiveRequest) throws -> LiveResponse {
        let socketPath = path
        let fd = try makeSocket()
        defer { Darwin.close(fd) }
        guard withAddress(socketPath, { connect(fd, $0, $1) }) == 0 else {
            throw socketError("Connect to Aexus Reader (launch the app first)")
        }
        try writeAll(JSONEncoder().encode(request), to: fd)
        while shutdown(fd, SHUT_WR) != 0 {
            if errno == EINTR { continue }
            throw socketError("shutdown write")
        }
        return try JSONDecoder().decode(LiveResponse.self, from: readAll(fd))
    }

    /// Takes exclusive ownership of a connected descriptor. The read stage
    /// transfers it to the async handler and then the reply stage; only the
    /// final stage closes it. Internal visibility permits isolated socket-pair
    /// regression coverage without starting a listener or changing its path.
    static func handleConnection(
        _ client: Int32,
        handler: @escaping @Sendable (LiveRequest) async -> LiveResponse
    ) {
        transportQueue.async {
            do {
                // Configure accepted sockets explicitly rather than relying on
                // inheritance from the listener when a client disconnects early.
                try configureSocket(client)
            } catch {
                Darwin.close(client)
                return
            }

            let request: LiveRequest
            do {
                request = try JSONDecoder().decode(LiveRequest.self, from: readAll(client))
            } catch {
                finishConnection(client, response: .init(ok: false, message: error.localizedDescription))
                return
            }

            Task.detached {
                let response = await handler(request)
                transportQueue.async {
                    finishConnection(client, response: response)
                }
            }
        }
    }

    /// Runs on the transport queue. Encode before writing so an encoding error
    /// can become one complete failure response. A partial write must never be
    /// followed by a second JSON object on the same EOF-framed connection.
    private static func finishConnection(_ client: Int32, response: LiveResponse) {
        defer { Darwin.close(client) }
        let data: Data
        do {
            data = try JSONEncoder().encode(response)
        } catch {
            guard let failure = try? JSONEncoder().encode(
                LiveResponse(ok: false, message: error.localizedDescription)
            ) else { return }
            data = failure
        }
        try? writeAll(data, to: client)
    }

    /// Keep one lease for the listener's complete lifetime. The lock file stays
    /// in place after release: unlinking it could let two processes lock different
    /// inodes while believing they own the same endpoint.
    private static func acquireListenerLease(at socketPath: String) throws -> Int32 {
        let lease = Darwin.open(socketPath + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, mode_t(0o600))
        guard lease >= 0 else { throw socketError("Open listener lease") }
        while flock(lease, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            Darwin.close(lease)
            throw socketError("Aexus Reader listener is already in use", code: code)
        }
        return lease
    }

    /// The lease serializes cooperating starts. Probe older listeners too, and
    /// remove only a refused socket whose identity has not changed meanwhile.
    /// A nonblocking probe cannot hold up the app while another backlog is full.
    private static func removeStaleEndpoint(at socketPath: String) throws {
        var original = stat()
        guard lstat(socketPath, &original) == 0 else {
            if errno == ENOENT { return }
            throw socketError("Inspect listener path")
        }
        guard (original.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK) else {
            throw socketError("Listener path is occupied by a non-socket file", code: EADDRINUSE)
        }

        let probe = try makeSocket()
        defer { Darwin.close(probe) }
        let flags = fcntl(probe, F_GETFL)
        guard flags >= 0, fcntl(probe, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw socketError("Configure listener probe")
        }
        let connected = withAddress(socketPath, { connect(probe, $0, $1) })
        let code = errno
        guard connected != 0 else {
            throw socketError("Aexus Reader listener is already running", code: EADDRINUSE)
        }
        if code == ENOENT { return }
        guard code == ECONNREFUSED else {
            // In-progress, would-block, and all unknown outcomes must preserve
            // the endpoint; none proves that its listener has gone away.
            throw socketError("Probe existing Aexus Reader listener", code: code)
        }

        var current = stat()
        guard lstat(socketPath, &current) == 0 else {
            if errno == ENOENT { return }
            throw socketError("Recheck listener path")
        }
        guard current.st_dev == original.st_dev, current.st_ino == original.st_ino,
              (current.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK) else {
            throw socketError("Listener path changed during startup", code: EADDRINUSE)
        }
        guard unlink(socketPath) == 0 else {
            if errno == ENOENT { return }
            throw socketError("Remove stale listener")
        }
    }

    /// Transfers both descriptors to the caller on success. Keeping startup
    /// separate lets regression tests close a listener without spawning an
    /// accept loop, touching global environment, or exposing a new public API.
    static func makeListener(at socketPath: String) throws -> (socket: Int32, lease: Int32) {
        guard socketPath.hasPrefix("/"), socketPath.utf8.count < 100 else {
            throw socketError("Expected an absolute listener path under 100 UTF-8 bytes", code: EINVAL)
        }
        let lease = try acquireListenerLease(at: socketPath)
        do {
            let fd = try makeSocket()
            do {
                try removeStaleEndpoint(at: socketPath)
                guard withAddress(socketPath, { bind(fd, $0, $1) }) == 0 else {
                    throw socketError("bind")
                }
                chmod(socketPath, 0o600)
                guard listen(fd, 16) == 0 else { throw socketError("listen") }
            } catch {
                Darwin.close(fd)
                throw error
            }
            return (socket: fd, lease: lease)
        } catch {
            Darwin.close(lease)
            throw error
        }
    }

    public static func serve(
        _ handler: @escaping @Sendable (LiveRequest) async -> LiveResponse
    ) throws {
        let (fd, lease) = try makeListener(at: path)
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                Darwin.close(fd)
                Darwin.close(lease)
            }
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    return
                }
                handleConnection(client, handler: handler)
            }
        }
    }
}
