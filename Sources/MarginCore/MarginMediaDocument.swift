import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

public struct MediaDocumentInfo: Codable, Hashable, Sendable {
    public let durationMilliseconds: Int64
    public let hasVideo: Bool

    public init(durationMilliseconds: Int64, hasVideo: Bool) {
        self.durationMilliseconds = durationMilliseconds
        self.hasVideo = hasVideo
    }
}

public struct MediaTimeRange: Codable, Hashable, Sendable {
    public let startMilliseconds: Int64
    public let endMilliseconds: Int64

    public init(startMilliseconds: Int64, endMilliseconds: Int64) {
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
    }

    public var isPoint: Bool { startMilliseconds == endMilliseconds }

    public func isContained(in info: MediaDocumentInfo) -> Bool {
        startMilliseconds >= 0 && endMilliseconds >= startMilliseconds
            && endMilliseconds <= info.durationMilliseconds
    }

    public var label: String {
        let fractions = startMilliseconds % 1_000 != 0 || endMilliseconds % 1_000 != 0
        let start = Self.clockLabel(startMilliseconds, fractions: fractions)
        return isPoint ? start : "\(start)–\(Self.clockLabel(endMilliseconds, fractions: fractions))"
    }

    public static func clockLabel(_ milliseconds: Int64, fractions: Bool = false) -> String {
        let value = max(0, milliseconds)
        let whole = value / 1_000
        let mins = whole / 60
        let secs = whole % 60
        let clock = mins >= 60
            ? "\(mins / 60):\(String(format: "%02lld", mins % 60)):\(String(format: "%02lld", secs))"
            : "\(mins):\(String(format: "%02lld", secs))"
        return fractions ? "\(clock).\(String(format: "%03lld", value % 1_000))" : clock
    }
}

public enum MarginMediaError: LocalizedError {
    case unavailable(String)
    case invalidRange

    public var errorDescription: String? {
        switch self {
        case .unavailable(let name): return "无法读取音视频：\(name)"
        case .invalidRange: return "摘录时间超出原媒体范围"
        }
    }
}

public enum MarginMediaDocument {
    public static func milliseconds(_ time: CMTime) -> Int64? {
        let seconds = time.seconds
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return Int64(exactly: (seconds * 1_000).rounded())
    }

    public static func inspect(_ url: URL) async throws -> MediaDocumentInfo {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        return try await inspect(asset: asset)
    }

    static func inspect(asset: AVURLAsset) async throws -> MediaDocumentInfo {
        let (playable, duration) = try await asset.load(.isPlayable, .duration)
        guard playable, let duration = milliseconds(duration), duration > 0 else {
            throw MarginMediaError.unavailable(asset.url.lastPathComponent)
        }
        let video = try await asset.loadTracks(withMediaType: .video)
        if video.isEmpty {
            let audio = try await asset.loadTracks(withMediaType: .audio)
            guard !audio.isEmpty else { throw MarginMediaError.unavailable(asset.url.lastPathComponent) }
        }
        return MediaDocumentInfo(durationMilliseconds: duration, hasVideo: !video.isEmpty)
    }

    /// Existing import providers are synchronous. The media probe runs on its
    /// own executor and never waits on the UI actor. GUI imports use a worker.
    public static func inspectForImport(_ url: URL, posterURL: URL? = nil) throws -> MediaDocumentInfo {
        let result = OSAllocatedUnfairLock<Result<MediaDocumentInfo, Error>?>(initialState: nil)
        let finished = DispatchSemaphore(value: 0)
        let worker = Task.detached(priority: .userInitiated) {
            do {
                let info = try await inspect(url)
                if info.hasVideo, let posterURL {
                    try? await writeFrame(from: url, milliseconds: min(1_000, info.durationMilliseconds / 10),
                                          maxDimension: 480, to: posterURL)
                }
                result.withLock { $0 = .success(info) }
            } catch {
                result.withLock { $0 = .failure(error) }
            }
            finished.signal()
        }
        guard finished.wait(timeout: .now() + 15) == .success else {
            worker.cancel()
            throw MarginMediaError.unavailable(url.lastPathComponent)
        }
        let outcome = result.withLock { $0 }
        guard let outcome else { throw MarginMediaError.unavailable(url.lastPathComponent) }
        return try outcome.get()
    }

    public static func writeFrame(
        from url: URL, milliseconds: Int64, maxDimension: CGFloat, to outputURL: URL
    ) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frame = try await generator.image(at: CMTime(value: milliseconds, timescale: 1_000))
        try Task.checkCancellation()
        guard let image = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw MarginMediaError.unavailable(url.lastPathComponent)
        }
        CGImageDestinationAddImage(image, frame.image, nil)
        guard CGImageDestinationFinalize(image) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw MarginMediaError.unavailable(url.lastPathComponent)
        }
    }
}

public extension MarginDocument {
    var readingExtentLabel: String {
        if format == .media {
            return mediaInfo.map { MediaTimeRange.clockLabel($0.durationMilliseconds) } ?? "时长待解析"
        }
        return "\(max(1, pageCount)) \(format == .epub ? "章" : "页")"
    }
}

@MainActor
public extension MarginWorkspaceStore {
    @discardableResult
    func createMediaReaderExcerpt(
        document: MarginDocument, range: MediaTimeRange, text: String, imagePath: String? = nil
    ) -> Excerpt? {
        guard activeDocument?.id == document.id, readerAnnotationStudySetID != nil,
              let live = database.getDocument(id: document.id), !live.isTrashed, live.filePath == document.filePath,
              let info = live.mediaInfo, range.isContained(in: info) else {
            showToast(MarginMediaError.invalidRange.localizedDescription)
            return nil
        }
        let result = createExcerpt(documentID: document.id, pageIndex: 0, kind: .mediaClip,
                                   text: text, imagePath: imagePath, mediaRange: range)
        return database.getExcerpt(id: result.0.id)
    }

    func deleteMediaReaderExcerpt(_ excerpt: Excerpt) {
        guard excerpt.kind == .mediaClip else { return }
        do {
            if try deleteReaderExcerpt(id: excerpt.id) { showToast("已删除媒体摘录") }
        } catch {
            showToast(error.localizedDescription)
        }
    }
}
