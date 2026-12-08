import Foundation

enum ArchiveZIP {
    static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aexus-mind-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        return try body(root)
    }

    static func run(_ executable: String, _ args: [String], directory: URL? = nil) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        p.currentDirectoryURL = directory
        let output = Pipe()
        p.standardError = output
        p.standardOutput = output
        try p.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw MindMapArchiveError.zipFailure(String(decoding: data, as: UTF8.self))
        }
    }

    static func load(_ url: URL) throws -> [String: Data] {
        try withTemporaryDirectory { root in
            try run("/usr/bin/unzip", ["-qq", "-o", url.standardizedFileURL.path, "-d", root.path])
            let fm = FileManager.default
            var files: [String: Data] = [:]
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
            if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys) {
                for case let file as URL in enumerator {
                    let values = try file.resourceValues(forKeys: Set(keys))
                    guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                    let name = String(file.resolvingSymlinksInPath().path.dropFirst(root.resolvingSymlinksInPath().path.count + 1))
                    files[name] = try Data(contentsOf: file, options: .mappedIfSafe)
                }
            }
            return files
        }
    }

    static func save(_ entries: [String: Data], to url: URL) throws {
        try withTemporaryDirectory { root in
            let fm = FileManager.default
            let folder = root.appendingPathComponent("contents", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, data) in entries {
                let parts = name.split(separator: "/", omittingEmptySubsequences: false)
                guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                    throw MindMapArchiveError.invalidContent("Invalid ZIP entry: \(name)")
                }
                let target = folder.appendingPathComponent(name)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target)
            }
            let temporary = root.appendingPathComponent("output.zip")
            try run("/usr/bin/zip", ["-q", "-r", "-X", temporary.path, "."], directory: folder)
            try Data(contentsOf: temporary, options: .mappedIfSafe).write(to: url, options: .atomic)
        }
    }
}
