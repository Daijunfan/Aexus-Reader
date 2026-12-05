import Foundation

/// Presentation requests cross the same local IPC boundary as navigation.
/// The view owning a surface presents its existing production content.
public enum MarginUIPresentationSurface: String, Codable, CaseIterable, Sendable {
    case libraryNewFolder = "library-new-folder"
    case libraryRenameFolder = "library-rename-folder"
    case libraryMove = "library-move"
    case libraryNewStudySet = "library-new-studyset"
    case libraryDocumentInfo = "library-document-info"
    case libraryStudySetInfo = "library-studyset-info"
    case librarySort = "library-sort"
    case libraryFilter = "library-filter"
    case appearance = "appearance"
    case omniSearch = "omni-search"
    case readerPenBox = "reader-pen-box"
    case studyNavigator = "study-navigator"
    case mindmapStyle = "mindmap-style"
    case mindmapFilter = "mindmap-filter"
    case cardEditor = "card-editor"
    case reviewSettings = "review-settings"
    case reviewStatistics = "review-statistics"
    case reviewExport = "review-export"
}

public struct MarginUIPresentationRequest: Identifiable, Equatable, Sendable {
    public let id: String
    public let surface: MarginUIPresentationSurface
    public let isPresented: Bool
    public let studySetID: String?
    public let documentID: String?
    public let nodeID: String?
    public let folderID: String?

    public init(id: String = UUID().uuidString, surface: MarginUIPresentationSurface,
                isPresented: Bool, studySetID: String? = nil, documentID: String? = nil,
                nodeID: String? = nil, folderID: String? = nil) {
        self.id = id
        self.surface = surface
        self.isPresented = isPresented
        self.studySetID = studySetID
        self.documentID = documentID
        self.nodeID = nodeID
        self.folderID = folderID
    }
}
