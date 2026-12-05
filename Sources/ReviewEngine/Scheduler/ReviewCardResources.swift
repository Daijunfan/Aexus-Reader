import Foundation
import AppKit
import ImageIO
import MarginCore

/// Immutable results prepared away from SwiftUI rendering. Only the current
/// card's media is retained; attached images are decoded to a bounded bitmap.
struct ReviewCardResources: @unchecked Sendable {
    let cardID: String?
    let nodes: [MindMapNode]
    let excerpts: [Excerpt]
    let crossLinks: [CrossLink]
    let image: NSImage?
    let sourceText: String

    static let empty = ReviewCardResources(
        cardID: nil, nodes: [], excerpts: [], crossLinks: [], image: nil, sourceText: ""
    )

    static func load(
        card: Flashcard,
        database: MarginDatabase,
        mountedStudySetID: String?,
        mountedNodes: [MindMapNode],
        mountedExcerpts: [Excerpt],
        mountedCrossLinks: [CrossLink],
        document: MarginDocument?
    ) -> ReviewCardResources {
        guard !Task.isCancelled else { return .empty }
        let useMounted = mountedStudySetID == card.studySetID
        let nodes = useMounted ? mountedNodes : database.listNodes(studySetID: card.studySetID)
        let excerpts = useMounted ? mountedExcerpts : database.listExcerpts(studySetID: card.studySetID)
        let links = useMounted ? mountedCrossLinks : database.listCrossLinks(studySetID: card.studySetID)
        guard !Task.isCancelled else { return .empty }

        let excerpt = card.sourceExcerptID.flatMap { id in excerpts.first(where: { $0.id == id }) }
        let rawImagePath = card.imagePath ?? excerpt?.imagePath
        let image: NSImage? = rawImagePath.flatMap { rawPath in
            let url = rawPath.hasPrefix("/")
                ? URL(fileURLWithPath: rawPath)
                : database.mediaDirectoryURL.appendingPathComponent(rawPath)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [
                kCGImageSourceShouldCache: false
            ] as CFDictionary),
            let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
            ] as CFDictionary) else { return nil }
            return NSImage(cgImage: bitmap, size: NSSize(width: CGFloat(bitmap.width), height: CGFloat(bitmap.height)))
        }

        var sourceText = excerpt?.text ?? ""
        if sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let document, document.format == .markdown,
           let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: document.filePath)) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 8192) {
                sourceText = String(String(decoding: data, as: UTF8.self).prefix(560))
            }
        }
        return ReviewCardResources(cardID: card.id, nodes: nodes, excerpts: excerpts,
                                   crossLinks: links, image: image, sourceText: sourceText)
    }
}

extension ReviewStudioView {
    var reviewResourceRequestKey: String {
        "\(currentCard?.id ?? "")#\(store.contentMutationRevision)"
    }

    func reviewNodes(for card: Flashcard) -> [MindMapNode] {
        if store.activeStudySet?.id == card.studySetID { return store.nodes }
        return reviewCardResources.cardID == card.id ? reviewCardResources.nodes : []
    }

    func reviewExcerpts(for card: Flashcard) -> [Excerpt] {
        if store.activeStudySet?.id == card.studySetID { return store.excerpts }
        return reviewCardResources.cardID == card.id ? reviewCardResources.excerpts : []
    }

    func reviewCrossLinks(for card: Flashcard) -> [CrossLink] {
        if store.activeStudySet?.id == card.studySetID { return store.crossLinks }
        return reviewCardResources.cardID == card.id ? reviewCardResources.crossLinks : []
    }

    @MainActor
    func refreshReviewCardResources() {
        reviewCardResourceTask?.cancel()
        let requestID = UUID()
        reviewCardResourceRequestID = requestID
        guard let card = currentCard else {
            reviewCardResources = .empty
            reviewCardResourceTask = nil
            return
        }
        let requestKey = reviewResourceRequestKey
        let database = store.database
        let studySetID = store.activeStudySet?.id
        let nodes = store.nodes
        let excerpts = store.excerpts
        let crossLinks = store.crossLinks
        let document = card.documentID.flatMap { id in store.documents.first(where: { $0.id == id }) }
        // Start from the production view lifecycle without blocking its MainActor.
        // Run-loop delivery settles during AppKit modal/tracking and offscreen loops.
        reviewCardResourceTask = Task.detached(priority: .userInitiated) {
            let resources = ReviewCardResources.load(
                card: card, database: database, mountedStudySetID: studySetID,
                mountedNodes: nodes, mountedExcerpts: excerpts,
                mountedCrossLinks: crossLinks, document: document
            )
            guard !Task.isCancelled else { return }
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    guard reviewCardResourceRequestID == requestID,
                          reviewResourceRequestKey == requestKey else { return }
                    reviewCardResources = resources
                    reviewCardResourceTask = nil
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
}
