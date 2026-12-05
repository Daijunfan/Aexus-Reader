import AppKit
import AVKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import MarginCore
import XmindCore

@MainActor
struct MediaDocumentReaderView: View {
    @ObservedObject var store: MarginWorkspaceStore
    let document: MarginDocument
    @StateObject private var playback: MediaPlayback
    @State private var start: Int64?
    @State private var end: Int64?
    @State private var note = ""
    @State private var scrubbing = false
    @State private var sliderPosition = 0.0
    @State private var resumeAfterScrubbing = false
    @State private var savingFrame = false
    @State private var dragAnchor: Int64?
    @State private var exportingClip: String?

    init(store: MarginWorkspaceStore, document: MarginDocument) {
        self.store = store
        self.document = document
        _playback = StateObject(wrappedValue: MediaPlayback(document: document, database: store.database))
    }

    private var clips: [Excerpt] {
        store.excerpts.filter { $0.documentID == document.id && $0.mediaRange != nil }
            .sorted {
                let lhs = $0.mediaRange?.startMilliseconds ?? 0
                let rhs = $1.mediaRange?.startMilliseconds ?? 0
                return lhs == rhs ? $0.createdAt < $1.createdAt : lhs < rhs
            }
    }

    private var range: MediaTimeRange? {
        guard let start, let end, end > start else { return nil }
        return MediaTimeRange(startMilliseconds: start, endMilliseconds: end)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let error = playback.error {
                    ContentUnavailableView("音视频无法播放", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if document.mediaInfo?.hasVideo == true {
                    Color.black
                    MediaPlayerSurface(player: playback.player)
                        .accessibilityLabel("视频画面")
                } else {
                    Image(systemName: "waveform")
                        .font(.system(size: 60, weight: .light))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("音频")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 86, maxHeight: .infinity)
            .background(store.palette.readerBackdrop.color)

            VStack(alignment: .leading, spacing: 8) {
                transport
                timeline
                captureControls
            }
            .padding(10)
            .background(.bar)

            if !clips.isEmpty {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(clips) { excerpt in clipRow(excerpt) }
                    }
                }
                .frame(idealHeight: min(132, CGFloat(clips.count) * 32), maxHeight: 132)
                .accessibilityIdentifier("reader.media.excerpts")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.media")
        .onAppear {
            playback.start()
            applySourceJump(store.latestPulseJump)
        }
        .onDisappear { playback.stop() }
        .onChange(of: store.latestPulseJump) { _, jump in applySourceJump(jump) }
    }

    private var transport: some View {
        HStack(spacing: 8) {
            Button { playback.skip(by: -5_000) } label: { Image(systemName: "gobackward.5") }
                .accessibilityLabel("后退 5 秒")
            Button { playback.toggle() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 16)
            }
            .accessibilityLabel(playback.isPlaying ? "暂停" : "播放")
            .accessibilityIdentifier("reader.media.play")
            Button { playback.skip(by: 5_000) } label: { Image(systemName: "goforward.5") }
                .accessibilityLabel("前进 5 秒")
            let position = scrubbing ? Int64(sliderPosition.rounded()) : playback.position
            Text(MediaTimeRange.clockLabel(position))
                .monospacedDigit()
                .accessibilityIdentifier("reader.media.position")
            Text("/")
            Text(MediaTimeRange.clockLabel(playback.duration))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            Picker("倍速", selection: Binding(get: { playback.speed }, set: { playback.setSpeed($0) })) {
                ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) {
                    Text("\(String(format: "%g", Double($0)))×").tag($0)
                }
            }
            .fixedSize()
            Button { playback.toggleMute() } label: {
                Image(systemName: playback.isMuted ? "speaker.slash" : "speaker.wave.2")
            }
            .accessibilityLabel(playback.isMuted ? "取消静音" : "静音")
        }
        .controlSize(.small)
        .disabled(playback.error != nil)
    }

    private var timeline: some View {
        VStack(spacing: 3) {
            Slider(value: Binding(
                get: { scrubbing ? sliderPosition : Double(playback.position) },
                set: { value in
                    if scrubbing { sliderPosition = value }
                    else { playback.seek(to: Int64(value.rounded())) }
                }
            ), in: 0...max(1, Double(playback.duration))) { editing in
                if editing {
                    sliderPosition = Double(playback.position)
                    resumeAfterScrubbing = playback.isPlaying
                    playback.pause()
                    scrubbing = true
                } else {
                    scrubbing = false
                    playback.seek(to: Int64(sliderPosition.rounded()), resume: resumeAfterScrubbing)
                }
            }
            .accessibilityLabel("播放时间轴")
            .accessibilityValue(MediaTimeRange.clockLabel(playback.position, fractions: true))
            .accessibilityIdentifier("reader.media.timeline")
            rangeTrack
        }
        .disabled(playback.error != nil || playback.duration == 0)
    }

    private var rangeTrack: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let duration = max(1, Double(playback.duration))
                context.fill(Path(roundedRect: CGRect(x: 0, y: 3, width: size.width, height: 8), cornerRadius: 4),
                             with: .color(.secondary.opacity(0.14)))
                for excerpt in clips {
                    guard let window = excerpt.mediaRange else { continue }
                    let x = Double(window.startMilliseconds) / duration * size.width
                    let width = max(2, Double(window.endMilliseconds - window.startMilliseconds) / duration * size.width)
                    context.fill(Path(roundedRect: CGRect(x: x, y: 3, width: width, height: 8), cornerRadius: 3),
                                 with: .color(MarginTokens.swatch(excerpt.colorIndex).base.color))
                }
                if let range {
                    let x = Double(range.startMilliseconds) / duration * size.width
                    let width = max(2, Double(range.endMilliseconds - range.startMilliseconds) / duration * size.width)
                    let box = Path(roundedRect: CGRect(x: x, y: 1, width: width, height: 12), cornerRadius: 2)
                    context.fill(box, with: .color(.accentColor.opacity(0.25)))
                    context.stroke(box, with: .color(.accentColor))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard store.activeDocument?.id == document.id else { return }
                    let width = max(1, geometry.size.width)
                    if dragAnchor == nil {
                        dragAnchor = timeAt(point: value.startLocation.x, width: width)
                        playback.pause()
                    }
                    if let dragAnchor {
                        let latest = timeAt(point: value.location.x, width: width)
                        start = min(dragAnchor, latest)
                        end = max(dragAnchor, latest)
                    }
                }
                .onEnded { _ in dragAnchor = nil }
            )
        }
        .frame(height: 14)
        .help("拖选时间段")
        .accessibilityLabel("片段选择轨道，键盘可用标记起点和终点")
        .accessibilityIdentifier("reader.media.rangeTrack")
    }

    private func timeAt(point: CGFloat, width: CGFloat) -> Int64 {
        Int64((min(1, max(0, Double(point / width))) * Double(playback.duration)).rounded())
    }

    private var captureControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Button(start.map { "起点 \(MediaTimeRange.clockLabel($0, fractions: true))" } ?? "标记起点") {
                    start = playback.position
                    if let end, end < playback.position { self.end = nil }
                }
                .accessibilityIdentifier("reader.media.markStart")
                Button(end.map { "终点 \(MediaTimeRange.clockLabel($0, fractions: true))" } ?? "标记终点") {
                    end = playback.position
                }
                .accessibilityIdentifier("reader.media.markEnd")
                Spacer()
                if let range {
                    Button("预览片段") { playback.play(range) }
                }
                if document.mediaInfo?.hasVideo == true {
                    Button {
                        saveFrame()
                    } label: {
                        Image(systemName: "camera")
                    }
                    .disabled(savingFrame)
                    .accessibilityLabel("截取当前画面")
                    .accessibilityIdentifier("reader.media.captureFrame")
                }
            }
            HStack {
                TextField("摘录笔记", text: $note)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("reader.media.note")
                Button("保存片段") {
                    guard let range else { return }
                    if save(range) { start = nil; end = nil; note = "" }
                }
                .disabled(range == nil)
                .accessibilityIdentifier("reader.media.save")
            }
            if let start, let end, end <= start {
                Text("终点须晚于起点").font(.caption).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .disabled(store.activeDocument?.id != document.id || playback.error != nil || playback.duration == 0)
    }

    private func clipRow(_ excerpt: Excerpt) -> some View {
        HStack {
            Button {
                store.jumpToPDFSource(ofExcerpt: excerpt)
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(MarginTokens.swatch(excerpt.colorIndex).base.color).frame(width: 7, height: 7)
                    Text(excerpt.mediaRange?.label ?? "").monospacedDigit()
                    if excerpt.text != excerpt.mediaRange?.label {
                        Text(ClozeMarkupProjection.strip(excerpt.text)).lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reader.media.excerpt.\(excerpt.id)")
            Spacer()
            if let range = excerpt.mediaRange, !range.isPoint {
                Button { playback.play(range) } label: { Image(systemName: "play.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("播放 \(range.label) 片段")
                if exportingClip == excerpt.id {
                    ProgressView().controlSize(.small).accessibilityLabel("正在导出片段")
                } else {
                    Button { exportClip(excerpt, range: range) } label: { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(.borderless)
                        .disabled(exportingClip != nil)
                        .help("导出片段")
                        .accessibilityLabel("导出 \(range.label) 片段")
                        .accessibilityIdentifier("reader.media.export.\(excerpt.id)")
                }
            }
            if store.activeDocument?.id == document.id {
                Button { store.deleteMediaReaderExcerpt(excerpt) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("删除 \(excerpt.mediaRange?.label ?? "") 摘录")
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
    }

    private func exportClip(_ excerpt: Excerpt, range: MediaTimeRange) {
        guard NSApp?.activationPolicy() != .prohibited else { return }
        let types: [UTType] = document.mediaInfo?.hasVideo == true ? [.mpeg4Movie, .quickTimeMovie] : [.mpeg4Audio]
        let panel = NSSavePanel()
        panel.title = "导出媒体片段"
        panel.allowedContentTypes = types
        panel.canCreateDirectories = true
        let title = "\(document.title) · \(range.label)".replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = title + "." + (types[0].preferredFilenameExtension ?? "m4a")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            exportingClip = excerpt.id
            Task {
                defer { exportingClip = nil }
                do {
                    _ = try await MediaClipExporter.export(excerpt, from: document, to: url)
                    store.showToast("已导出 \(url.lastPathComponent)")
                } catch {
                    store.showToast(error.localizedDescription)
                }
            }
        }
    }

    private func applySourceJump(_ jump: PulseJumpRequest?) {
        guard let jump, jump.documentID == document.id else { return }
        let scope = store.readerAnnotationStudySetID
        guard (jump.studySetID ?? "") == scope else { return }
        if let range = jump.mediaRange {
            playback.seek(to: range.startMilliseconds)
        }
    }

    private func save(_ range: MediaTimeRange, imagePath: String? = nil) -> Bool {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.createMediaReaderExcerpt(
            document: document, range: range, text: text.isEmpty ? range.label : text, imagePath: imagePath
        ) != nil
    }

    private func saveFrame() {
        guard !savingFrame else { return }
        savingFrame = true
        let position = playback.position
        let range = MediaTimeRange(startMilliseconds: position, endMilliseconds: position)
        let url = URL(fileURLWithPath: document.filePath)
        let folder = store.database.mediaDirectoryURL
        Task { @MainActor in
            defer { savingFrame = false }
            let worker = Task.detached(priority: .userInitiated) {
                let file = folder.appendingPathComponent("media_frame_\(UUID().uuidString).png")
                try await MarginMediaDocument.writeFrame(from: url, milliseconds: position, maxDimension: 1_280, to: file)
                return file
            }
            do {
                let file = try await worker.value
                if save(range, imagePath: file.path) { note = "" }
                else { try? FileManager.default.removeItem(at: file) }
            } catch {
                store.showToast("未能截取视频画面")
            }
        }
    }
}

@MainActor
private struct MediaPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

@MainActor
private final class MediaPlayback: ObservableObject {
    let player = AVPlayer()
    let duration: Int64
    @Published private(set) var position: Int64
    @Published private(set) var isPlaying = false
    @Published private(set) var speed: Float = 1
    @Published private(set) var isMuted = false
    @Published private(set) var error: String?

    private let document: MarginDocument
    private let database: MarginDatabase
    private var timer: Any?
    private var playbackObservation: AnyCancellable?
    private var itemObservation: AnyCancellable?
    private var seekGeneration = 0
    private var isSeeking = false
    private var lastSave: Date = .distantPast

    init(document: MarginDocument, database: MarginDatabase) {
        self.document = document
        self.database = database
        duration = max(0, document.mediaInfo?.durationMilliseconds ?? 0)
        position = min(max(0, document.mediaPositionMilliseconds ?? 0), duration)
    }

    func start() {
        guard timer == nil else { return }
        guard duration > 0, FileManager.default.fileExists(atPath: document.filePath) else {
            error = MarginMediaError.unavailable(document.title).localizedDescription
            return
        }
        let asset = AVURLAsset(url: URL(fileURLWithPath: document.filePath),
                              options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        itemObservation = item.publisher(for: \.status).receive(on: RunLoop.main).sink { [weak self, weak item] state in
            if state == .failed { self?.error = item?.error?.localizedDescription ?? "无法播放这个文件" }
        }
        playbackObservation = player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main).sink { [weak self] state in
            self?.isPlaying = state != .paused
        }
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 6), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isSeeking, let current = MarginMediaDocument.milliseconds(time) else { return }
                self.position = min(self.duration, current)
                if self.player.rate != 0 && Date().timeIntervalSince(self.lastSave) >= 4 {
                    self.checkpoint()
                }
            }
        }
        if position > 0 { seek(to: position) }
    }

    func stop() {
        if let timer { player.removeTimeObserver(timer) }
        guard timer != nil else { return }
        timer = nil
        seekGeneration += 1
        isSeeking = false
        player.pause()
        checkpoint(refreshLibrary: true)
        itemObservation = nil
        playbackObservation = nil
        player.replaceCurrentItem(with: nil)
    }

    func toggle() {
        if isPlaying { pause() }
        else if position >= duration { seek(to: 0, resume: true) }
        else {
            player.currentItem?.forwardPlaybackEndTime = .invalid
            player.playImmediately(atRate: speed)
        }
    }

    func pause() {
        player.pause()
        checkpoint()
    }

    func setSpeed(_ value: Float) {
        speed = value
        if isPlaying { player.rate = value }
    }

    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
    }

    func skip(by delta: Int64) {
        seek(to: min(duration, max(0, position + delta)), resume: isPlaying)
    }

    func play(_ range: MediaTimeRange) {
        seek(to: range.startMilliseconds, resume: true, endingAt: range.endMilliseconds)
    }

    func seek(to milliseconds: Int64, resume: Bool = false, endingAt: Int64? = nil) {
        guard player.currentItem != nil else { return }
        let target = min(duration, max(0, milliseconds))
        seekGeneration += 1
        let generation = seekGeneration
        isSeeking = true
        position = target
        player.pause()
        player.currentItem?.forwardPlaybackEndTime = endingAt.map { CMTime(value: $0, timescale: 1_000) } ?? .invalid
        player.seek(to: CMTime(value: target, timescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekGeneration == generation else { return }
                self.isSeeking = false
                if finished {
                    self.checkpoint()
                    if resume { self.player.playImmediately(atRate: self.speed) }
                }
            }
        }
    }

    private func checkpoint(refreshLibrary: Bool = false) {
        let recordedAt = Date()
        lastSave = recordedAt
        let value = position
        let documentID = document.id
        let filePath = document.filePath
        let db = database
        Task.detached(priority: .utility) {
            try? db.updateMediaPlaybackPosition(documentID: documentID, filePath: filePath,
                                                milliseconds: value, recordedAt: recordedAt, refreshLibrary: refreshLibrary)
        }
    }
}
