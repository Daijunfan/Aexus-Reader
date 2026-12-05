import AppKit
import CryptoKit
import Darwin
import Foundation

/// The installed app keeps its ordinary process defaults. These three overrides
/// address one independently restored database and its two local IPC endpoints.
public struct MarginLibraryInstanceLaunch: Equatable, Sendable {
    public let databaseURL: URL
    public let applicationURL: URL
    public let environment: [String: String]

    public init(databaseURL: URL, applicationURL: URL = Bundle.main.bundleURL) throws {
        guard databaseURL.isFileURL, let resolved = realpath(databaseURL.path, nil) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        defer { free(resolved) }
        let file = URL(fileURLWithPath: String(cString: resolved))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadInvalidFileName) }
        let hash = SHA256.hash(data: Data(file.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let temp = FileManager.default.temporaryDirectory
        self.databaseURL = file
        self.applicationURL = applicationURL
        self.environment = [
            "AEXUS_MARGIN_DB": file.path,
            "AEXUS_MARGIN_SOCK": temp.appendingPathComponent("axm-" + hash + ".sock").path,
            "AEXUS_XMIND_SOCKET": temp.appendingPathComponent("axx-" + hash + ".sock").path
        ]
    }

    @MainActor public func configuration() -> NSWorkspace.OpenConfiguration {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.environment = environment
        return config
    }

    @MainActor public func open() async throws {
        guard NSApp?.activationPolicy() != .prohibited,
              ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] != "1",
              applicationURL.pathExtension.lowercased() == "app" else {
            throw NSError(domain: "LibraryInstanceLaunch", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "请从已安装的桌面应用打开独立文库。"])
        }
        _ = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration())
    }
}
