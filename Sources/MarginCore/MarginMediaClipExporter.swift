import AVFoundation
import Darwin
import Foundation

public struct MediaClipExportReport: Codable, Sendable {
    public let excerptID: String
    public let documentID: String
    public let startMilliseconds: Int64
    public let endMilliseconds: Int64
    public let durationMilliseconds: Int64
    public let hasVideo: Bool
    public let outputPath: String
}

public enum MediaClipExporter {
    public static func export(_ excerpt: Excerpt, from document: MarginDocument,
                              to destination: URL) async throws -> MediaClipExportReport {
        guard excerpt.documentID == document.id, document.format == .media, !document.isTrashed,
              excerpt.kind == .mediaClip, let range = excerpt.mediaRange else {
            throw ExportError("请选择音视频文档中的时间范围摘录")
        }
        guard !range.isPoint else { throw ExportError("时间点没有片段时长，请选择有起点和终点的摘录") }
        guard destination.isFileURL else { throw ExportError("请选择本地导出文件") }

        let output = destination.standardizedFileURL
        let source = URL(fileURLWithPath: document.filePath)
        let outputID = (try? output.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        for path in [document.filePath, document.originalFilePath].compactMap({ $0 }) {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let sourceID = (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
            guard output.resolvingSymlinksInPath() != url.resolvingSymlinksInPath(),
                  !(outputID?.isEqual(sourceID) ?? false) else {
                throw ExportError("导出位置与源媒体相同，请另选文件")
            }
        }
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let info = try await MarginMediaDocument.inspect(asset: asset)
        guard range.isContained(in: info) else { throw MarginMediaError.invalidRange }
        let type: AVFileType
        let preset: String
        switch (info.hasVideo, output.pathExtension.lowercased()) {
        case (false, "m4a"): type = .m4a; preset = AVAssetExportPresetAppleM4A
        case (true, "mp4"): type = .mp4; preset = AVAssetExportPresetHighestQuality
        case (true, "mov"): type = .mov; preset = AVAssetExportPresetHighestQuality
        default: throw ExportError(info.hasVideo ? "视频片段请选择 .mp4 或 .mov 文件" : "音频片段请选择 .m4a 文件")
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset),
              session.supportedFileTypes.contains(type) else {
            throw ExportError("当前媒体无法编码为所选格式")
        }
        // Transcoding honors non-keyframe starts; passthrough may retain earlier video.
        let start = CMTime(value: range.startMilliseconds, timescale: 1_000)
        let end = CMTimeMinimum(CMTime(value: range.endMilliseconds, timescale: 1_000), try await asset.load(.duration))
        session.timeRange = CMTimeRange(start: start, end: end)
        let folder = output.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(".aexus-clip-\(UUID().uuidString).\(output.pathExtension)")
        defer { try? FileManager.default.removeItem(at: staging) }
        try await session.export(to: staging, as: type)

        let encoded = try await MarginMediaDocument.inspect(staging)
        // Permit a single encoded frame at the cut, including low-frame-rate video.
        var tolerance: Int64 = 25
        if let video = try await asset.loadTracks(withMediaType: .video).first,
           let frame = MarginMediaDocument.milliseconds(try await video.load(.minFrameDuration)) {
            tolerance = max(tolerance, frame)
        }
        guard encoded.hasVideo == info.hasVideo,
              abs(encoded.durationMilliseconds - (range.endMilliseconds - range.startMilliseconds)) <= tolerance else {
            throw ExportError("导出片段的时长或轨道与摘录范围不符")
        }
        try Task.checkCancellation()
        guard Darwin.rename(staging.path, output.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: output.path])
        }
        return MediaClipExportReport(excerptID: excerpt.id, documentID: document.id,
                                     startMilliseconds: range.startMilliseconds, endMilliseconds: range.endMilliseconds,
                                     durationMilliseconds: encoded.durationMilliseconds, hasVideo: encoded.hasVideo,
                                     outputPath: output.path)
    }

    private struct ExportError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
