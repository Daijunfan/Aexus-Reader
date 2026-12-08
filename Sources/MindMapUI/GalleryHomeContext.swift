import Foundation
import AppKit

/// File operations stay with the document owner so open stores retain their URL.
public enum GalleryRecentDocumentAction: Sendable {
    case duplicate(URL)
    case rename(URL, String)
    case reveal(URL)
    /// Removes the history entry only; it never deletes the document.
    case remove(URL)
}

@MainActor
public struct GalleryHomeContext {
    public let recentDocuments: [URL]
    public let resumeTitle: String?
    public let initialSection: String
    public let navigationRequest: Int
    public let onOpen: () -> Void
    public let onOpenRecent: (URL) -> Void
    public let onRecentAction: (GalleryRecentDocumentAction) -> Void

    public init(recentDocuments: [URL], resumeTitle: String? = nil,
                initialSection: String = "recent", navigationRequest: Int = 0,
                onOpen: @escaping () -> Void,
                onOpenRecent: @escaping (URL) -> Void,
                onRecentAction: @escaping (GalleryRecentDocumentAction) -> Void) {
        self.recentDocuments = recentDocuments
        self.resumeTitle = resumeTitle
        self.initialSection = initialSection.lowercased()
        self.navigationRequest = navigationRequest
        self.onOpen = onOpen
        self.onOpenRecent = onOpenRecent
        self.onRecentAction = onRecentAction
    }

    static let documentRenamed = Notification.Name("AexusMindGalleryDocumentRenamed")

    /// The document owner calls this only after the file move succeeds.
    /// It also covers a favorite that has already left the recent-file list.
    public static func documentDidRename(from source: URL, to destination: URL) {
        let oldPath = source.standardizedFileURL.path
        let newPath = destination.standardizedFileURL.path
        guard oldPath != newPath else { return }
        var favorites = GalleryFavorites.documentPaths
        if favorites.remove(oldPath) != nil {
            favorites.insert(newPath)
            GalleryFavorites.saveDocumentPaths(favorites)
        }
        NotificationCenter.default.post(name: documentRenamed, object: nil,
                                        userInfo: ["oldPath": oldPath, "newPath": newPath])
    }
}

@MainActor
enum GalleryFavorites {
    private static var preferences: UserDefaults? {
        if let domain = ProcessInfo.processInfo.environment["AEXUS_TEMPLATE_HISTORY_DOMAIN"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !domain.isEmpty {
            return UserDefaults(suiteName: domain)
        }
        // Hidden QA without a fixture domain must neither read nor alter user favorites.
        guard NSApp?.activationPolicy() != .prohibited else { return nil }
        return UserDefaults(suiteName: "com.aexus.mindmap.gallery")
    }
    static var templateIDs: Set<String> {
        Set(preferences?.stringArray(forKey: "favoriteTemplateIDs") ?? [])
    }
    static var documentPaths: Set<String> {
        Set((preferences?.stringArray(forKey: "favoriteDocumentPaths") ?? []).filter { $0.hasPrefix("/") })
    }
    static func saveTemplateIDs(_ ids: Set<String>) {
        preferences?.set(ids.sorted(), forKey: "favoriteTemplateIDs")
    }
    static func saveDocumentPaths(_ paths: Set<String>) {
        preferences?.set(paths.sorted(), forKey: "favoriteDocumentPaths")
    }
}
