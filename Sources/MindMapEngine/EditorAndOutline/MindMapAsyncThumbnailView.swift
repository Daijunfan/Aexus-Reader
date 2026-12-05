import SwiftUI
import Foundation
import CoreGraphics
import ImageIO

/// A thumbnail-only image surface for the outline and rich-card paper stream.
/// File access and decoding belong to the serial cache actor, never a View body.
@MainActor
struct MindMapAsyncThumbnailView<FailureContent: View>: View {
    private let path: String
    private let maximumPixelDimension: Int
    private let placeholderHeight: CGFloat
    private let failureContent: () -> FailureContent

    @State private var displayedImage: CGImage?
    @State private var displayedRequest: MindMapThumbnailRequest?
    @State private var failedRequest: MindMapThumbnailRequest?

    init(
        path: String,
        maximumPixelDimension: Int = 1280,
        placeholderHeight: CGFloat = 80,
        @ViewBuilder failureContent: @escaping () -> FailureContent
    ) {
        self.path = path
        self.maximumPixelDimension = maximumPixelDimension
        self.placeholderHeight = placeholderHeight
        self.failureContent = failureContent
    }

    private var request: MindMapThumbnailRequest {
        MindMapThumbnailRequest(
            path: path,
            maximumPixelDimension: min(1600, max(256, maximumPixelDimension))
        )
    }

    var body: some View {
        let currentRequest = request
        ZStack(alignment: .leading) {
            if displayedRequest == currentRequest, let displayedImage {
                Image(decorative: displayedImage, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else if failedRequest == currentRequest {
                failureContent()
            } else {
                Color.clear
                    .frame(height: max(1, placeholderHeight))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .task(id: currentRequest) {
            displayedImage = nil
            displayedRequest = nil
            failedRequest = nil
            let thumbnail = await MindMapThumbnailCache.shared.thumbnail(for: currentRequest)
            // A path change or disappearing lazy row must not publish an old image.
            guard !Task.isCancelled else { return }
            if let thumbnail {
                displayedImage = thumbnail.image
                displayedRequest = currentRequest
            } else {
                failedRequest = currentRequest
            }
        }
        .onDisappear {
            // The shared LRU, rather than offscreen row state, owns retained images.
            displayedImage = nil
            displayedRequest = nil
            failedRequest = nil
        }
    }
}

extension MindMapAsyncThumbnailView where FailureContent == EmptyView {
    init(
        path: String,
        maximumPixelDimension: Int = 1280,
        placeholderHeight: CGFloat = 80
    ) {
        self.init(
            path: path,
            maximumPixelDimension: maximumPixelDimension,
            placeholderHeight: placeholderHeight
        ) { EmptyView() }
    }
}

private struct MindMapThumbnailRequest: Hashable, Sendable {
    let path: String
    let maximumPixelDimension: Int
}

/// CGImage is immutable here; no mutable ImageIO source or AppKit object crosses actors.
private struct MindMapDecodedThumbnail: @unchecked Sendable {
    let image: CGImage
    let byteCost: Int
}

/// Synchronous actor work has no suspension points: at most one file is decoded at
/// a time, with queued SwiftUI requests checking cancellation before touching disk.
private actor MindMapThumbnailCache {
    static let shared = MindMapThumbnailCache()

    private struct Entry {
        let thumbnail: MindMapDecodedThumbnail?
        let loadedAt: Date
        var lastAccess: UInt64
    }

    private let maximumEntryCount = 96
    private let maximumByteCost = 24 * 1024 * 1024
    private var entries: [MindMapThumbnailRequest: Entry] = [:]
    private var totalByteCost = 0
    private var accessSequence: UInt64 = 0

    func thumbnail(for request: MindMapThumbnailRequest) -> MindMapDecodedThumbnail? {
        guard !Task.isCancelled, !request.path.isEmpty else { return nil }
        accessSequence &+= 1
        let now = Date()
        if var cached = entries[request] {
            // Recheck replaced files on a later mount without stat calls in View body.
            let lifetime: TimeInterval = cached.thumbnail == nil ? 3 : 60
            if now.timeIntervalSince(cached.loadedAt) < lifetime {
                cached.lastAccess = accessSequence
                entries[request] = cached
                return cached.thumbnail
            }
            remove(request)
        }

        let thumbnail: MindMapDecodedThumbnail? = autoreleasepool {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(
                URL(fileURLWithPath: request.path) as CFURL,
                options
            ) else { return nil }
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: request.maximumPixelDimension,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
                return nil
            }
            let (byteCost, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
            guard !overflow, byteCost > 0, byteCost <= maximumByteCost else { return nil }
            return MindMapDecodedThumbnail(image: image, byteCost: byteCost)
        }
        guard !Task.isCancelled else { return nil }

        let incomingCost = thumbnail?.byteCost ?? 0
        while entries.count >= maximumEntryCount || totalByteCost + incomingCost > maximumByteCost {
            guard let oldest = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key else { break }
            remove(oldest)
        }
        entries[request] = Entry(thumbnail: thumbnail, loadedAt: now, lastAccess: accessSequence)
        totalByteCost += incomingCost
        return thumbnail
    }

    private func remove(_ request: MindMapThumbnailRequest) {
        if let removed = entries.removeValue(forKey: request) {
            totalByteCost -= removed.thumbnail?.byteCost ?? 0
        }
    }
}
