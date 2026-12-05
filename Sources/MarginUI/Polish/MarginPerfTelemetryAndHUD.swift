import Foundation
import SwiftUI
import AppKit
import os
import MarginCore

// MARK: - 120Hz ProMotion Frame-Budget & Subsystem Latency Telemetry Engine

public enum MarginPerfSubsystem: String, CaseIterable, Hashable, Codable, Sendable {
    case pdfTileRender = "pdf_tile_render"
    case mindMapCull = "mindmap_rtree_cull"
    case mindMapLayout = "mindmap_layout"
    case mindMapFrameDraw = "mindmap_frame_draw"
    case ftsSearch = "fts5_search"
    case sqliteWrite = "sqlite_wal_write"
    case visionOCR = "vision_ocr"
    case themeSwitch = "theme_switch"
    case ipcRoundTrip = "ipc_roundtrip"

    public var displayName: String {
        switch self {
        case .pdfTileRender: return "PDF 瓦片渲染"
        case .mindMapCull: return "R-Tree 视口裁剪"
        case .mindMapLayout: return "脑图布局计算"
        case .mindMapFrameDraw: return "120Hz 画布帧绘"
        case .ftsSearch: return "FTS5 联合检索"
        case .sqliteWrite: return "SQLite WAL 落盘"
        case .visionOCR: return "Vision 离线 OCR"
        case .themeSwitch: return "5 主题零闪切换"
        case .ipcRoundTrip: return "CLI Socket IPC"
        }
    }

    /// Target p95 latency budget in milliseconds for 120Hz fluidity.
    public var targetBudgetMs: Double {
        switch self {
        case .pdfTileRender: return 6.50
        case .mindMapCull: return 0.80
        case .mindMapLayout: return 16.00
        case .mindMapFrameDraw: return 8.33
        case .ftsSearch: return 5.00
        case .sqliteWrite: return 4.00
        case .visionOCR: return 450.00
        case .themeSwitch: return 1.00
        case .ipcRoundTrip: return 8.00
        }
    }
}

public struct MarginPerfSnapshot: Identifiable, Codable, Equatable, Sendable {
    public var id: String { subsystem.rawValue }
    public let subsystem: MarginPerfSubsystem
    public let sampleCount: Int
    public let totalInvocations: UInt64
    public let budgetViolations: UInt64
    public let lastMs: Double
    public let meanMs: Double
    public let p50Ms: Double
    public let p95Ms: Double
    public let p99Ms: Double
    public let maxMs: Double

    public var isWithinBudget: Bool {
        sampleCount == 0 || p95Ms <= subsystem.targetBudgetMs
    }
}

/// Zero-steady-state-allocation `os_unfair_lock` 256-sample ring-buffer telemetry recorder + `OSSignposter` bridge.
public final class MarginPerfTelemetry: @unchecked Sendable {
    public static let shared = MarginPerfTelemetry()
    public static let proMotionFrameBudgetMs: Double = 1000.0 / 120.0 // 8.333ms

    private struct RingBuffer {
        static let capacity = 256
        var samples: [Double] = Array(repeating: 0.0, count: RingBuffer.capacity)
        var writeCursor: Int = 0
        var count: Int = 0
        var totalInvocations: UInt64 = 0
        var budgetViolations: UInt64 = 0
        var lastMs: Double = 0.0
        var maxMs: Double = 0.0

        mutating func record(_ ms: Double, budgetMs: Double) {
            let safe = ms.isFinite ? max(0.0, ms) : 0.0
            samples[writeCursor] = safe
            writeCursor = (writeCursor + 1) & (Self.capacity - 1)
            if count < Self.capacity {
                count += 1
            }
            totalInvocations &+= 1
            if safe > budgetMs {
                budgetViolations &+= 1
            }
            lastMs = safe
            if safe > maxMs {
                maxMs = safe
            }
        }

        func snapshot(for subsystem: MarginPerfSubsystem) -> MarginPerfSnapshot {
            guard count > 0 else {
                return MarginPerfSnapshot(
                    subsystem: subsystem,
                    sampleCount: 0,
                    totalInvocations: 0,
                    budgetViolations: 0,
                    lastMs: 0,
                    meanMs: 0,
                    p50Ms: 0,
                    p95Ms: 0,
                    p99Ms: 0,
                    maxMs: 0
                )
            }
            var slice = Array(samples.prefix(count))
            slice.sort()
            let sum = slice.reduce(0.0, +)
            let p50 = slice[min(count - 1, (count - 1) * 50 / 100)]
            let p95 = slice[min(count - 1, (count - 1) * 95 / 100)]
            let p99 = slice[min(count - 1, (count - 1) * 99 / 100)]
            return MarginPerfSnapshot(
                subsystem: subsystem,
                sampleCount: count,
                totalInvocations: totalInvocations,
                budgetViolations: budgetViolations,
                lastMs: lastMs,
                meanMs: sum / Double(count),
                p50Ms: p50,
                p95Ms: p95,
                p99Ms: p99,
                maxMs: maxMs
            )
        }
    }

    private let lockPtr: UnsafeMutablePointer<os_unfair_lock>
    private var rings: [MarginPerfSubsystem: RingBuffer]
    private let signposter = OSSignposter(subsystem: "com.aexus.marginreader.perf", category: "120HzTelemetry")
    private var isSignpostingEnabled: Bool = false

    public var signpostsEnabled: Bool {
        get {
            os_unfair_lock_lock(lockPtr)
            defer { os_unfair_lock_unlock(lockPtr) }
            return isSignpostingEnabled
        }
        set {
            os_unfair_lock_lock(lockPtr)
            isSignpostingEnabled = newValue
            os_unfair_lock_unlock(lockPtr)
        }
    }

    public init() {
        let ptr = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        ptr.initialize(to: os_unfair_lock())
        self.lockPtr = ptr

        var map: [MarginPerfSubsystem: RingBuffer] = [:]
        map.reserveCapacity(MarginPerfSubsystem.allCases.count)
        for sub in MarginPerfSubsystem.allCases {
            map[sub] = RingBuffer()
        }
        self.rings = map
    }

    deinit {
        lockPtr.deinitialize(count: 1)
        lockPtr.deallocate()
    }

    @inline(__always)
    public func measure<T>(_ subsystem: MarginPerfSubsystem, _ block: () throws -> T) rethrows -> T {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let spState: OSSignpostIntervalState? = signpostsEnabled
            ? signposter.beginInterval("MarginOp", id: signposter.makeSignpostID(), "\(subsystem.rawValue, privacy: .public)")
            : nil
        defer {
            if let spState {
                signposter.endInterval("MarginOp", spState)
            }
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- t0) / 1_000_000.0
            record(subsystem, durationMs: elapsedMs)
        }
        return try block()
    }

    public func measureAsync<T>(_ subsystem: MarginPerfSubsystem, _ block: () async throws -> T) async rethrows -> T {
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer {
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- t0) / 1_000_000.0
            record(subsystem, durationMs: elapsedMs)
        }
        return try await block()
    }

    public func record(_ subsystem: MarginPerfSubsystem, durationMs: Double) {
        let budget = subsystem.targetBudgetMs
        os_unfair_lock_lock(lockPtr)
        rings[subsystem, default: RingBuffer()].record(durationMs, budgetMs: budget)
        os_unfair_lock_unlock(lockPtr)
    }

    public func snapshot(for subsystem: MarginPerfSubsystem) -> MarginPerfSnapshot {
        os_unfair_lock_lock(lockPtr)
        let buf = rings[subsystem] ?? RingBuffer()
        os_unfair_lock_unlock(lockPtr)
        return buf.snapshot(for: subsystem)
    }

    public func allSnapshots() -> [MarginPerfSnapshot] {
        os_unfair_lock_lock(lockPtr)
        let copy = rings
        os_unfair_lock_unlock(lockPtr)
        return MarginPerfSubsystem.allCases.map { sub in
            (copy[sub] ?? RingBuffer()).snapshot(for: sub)
        }
    }

    public func reset() {
        os_unfair_lock_lock(lockPtr)
        for sub in MarginPerfSubsystem.allCases {
            rings[sub] = RingBuffer()
        }
        os_unfair_lock_unlock(lockPtr)
    }

    @MainActor
    public static var hardwareMaxRefreshHz: Int {
        let maxFPS = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        return max(1, maxFPS)
    }
}

// MARK: - Floating Performance HUD & Breakdown Popover

@MainActor
public struct MarginPerfHUDView: View {
    public let palette: MarginThemePalette
    public let telemetry: MarginPerfTelemetry
    public let visibleNodeCount: Int
    public let pageCount: Int

    @Environment(\.scenePhase) private var scenePhase
    @State private var isExpanded: Bool = false
    @State private var isPillHovered: Bool = false
    @State private var isResetHovered: Bool = false
    @State private var snapshots: [MarginPerfSnapshot] = []
    @State private var systemSnapshot: MarginTelemetryService.TelemetrySnapshot?

    public init(
        palette: MarginThemePalette,
        telemetry: MarginPerfTelemetry = .shared,
        visibleNodeCount: Int = 0,
        pageCount: Int = 0
    ) {
        self.palette = palette
        self.telemetry = telemetry
        self.visibleNodeCount = visibleNodeCount
        self.pageCount = pageCount
    }

    private var shouldRefresh: Bool {
        isExpanded && scenePhase == .active
    }

    private var sampledFrameP95: Double? {
        guard let systemSnapshot, systemSnapshot.sampleCount > 0 else { return nil }
        return systemSnapshot.p95FrameMs
    }

    private var sampledFrameStatusColor: Color {
        guard let frameP95 = sampledFrameP95 else { return palette.mutedText.color }
        let budget = MarginPerfTelemetry.proMotionFrameBudgetMs
        return budgetStatusColor(isWithinBudget: frameP95 <= budget, actualMs: frameP95, budgetMs: budget)
    }

    private var pillSamplingSummary: String {
        guard shouldRefresh else { return "· 已暂停" }
        guard let frameP95 = sampledFrameP95 else { return "· 待采样" }
        return String(format: "· 帧 p95 %.2fms", frameP95)
    }

    private func budgetStatusColor(isWithinBudget: Bool, actualMs: Double, budgetMs: Double) -> Color {
        if isWithinBudget {
            return palette.statusSuccess.color
        }
        let ratio = budgetMs > 0 ? (actualMs / budgetMs) : 2.0
        return ratio > 1.5 ? palette.statusDanger.color : palette.statusWarning.color
    }

    public var body: some View {
        let maxHz = MarginPerfTelemetry.hardwareMaxRefreshHz
        let pillStatusColor = shouldRefresh ? sampledFrameStatusColor : palette.mutedText.color

        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            if isExpanded {
                expandedTelemetryCard(maxHz: maxHz)
                    .transition(.scale(scale: 0.96, anchor: .bottomLeading).combined(with: .opacity))
            }

            Button {
                withAnimation(MarginMotion.snappySpring) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    Circle()
                        .fill(pillStatusColor)
                        .frame(width: 6.5, height: 6.5)

                    Text("性能 · \(maxHz)Hz 显示上限")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.primaryText.color)

                    if visibleNodeCount > 0 || pageCount > 0 {
                        Text("· \(pageCount)p / \(visibleNodeCount)n")
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.secondaryText.color)
                    }

                    if isExpanded {
                        Text(pillSamplingSummary)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(pillStatusColor)
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.md)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                        .fill(isPillHovered ? palette.cardElevatedBackground.color : palette.floatingBarBackground.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                        .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                )
                .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isPillHovered = hovering
            }
            .animation(MarginMotion.microHover, value: isPillHovered)
            .marginPointingHand()
        }
        .task(id: shouldRefresh) {
            await refreshWhileExpanded()
        }
    }

    private func refreshWhileExpanded() async {
        guard shouldRefresh else { return }
        // SwiftUI cancels this task on collapse, scene deactivation, or removal.
        // No timer remains connected while the HUD is collapsed or inactive.
        while !Task.isCancelled {
            snapshots = telemetry.allSnapshots()
            systemSnapshot = MarginTelemetryService.shared.captureSnapshot()
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
        }
    }

    private func expandedTelemetryCard(maxHz: Int) -> some View {
        let sysSnap = systemSnapshot

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("性能与子系统耗时")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText.color)
                    Text(shouldRefresh
                         ? "显示上限 \(maxHz)Hz · 120Hz 目标 8.33ms"
                         : "已暂停 · 显示上次快照")
                        .font(.system(size: 10.0, weight: .regular))
                        .foregroundStyle(palette.mutedText.color)
                }
                Spacer()
                Button {
                    telemetry.reset()
                    snapshots = telemetry.allSnapshots()
                } label: {
                    HStack(spacing: 4) {
                        MarginMN4Icon(.refresh, size: 13.5, lineWidth: 1.55)
                        Text("重置")
                            .font(.system(size: 11.0, weight: .medium))
                    }
                    .foregroundStyle(palette.accent.color)
                    .padding(.horizontal, MarginTokens.Spacing.xs)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(isResetHovered ? palette.hoverFill.color : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isResetHovered = hovering
                }
                .animation(MarginMotion.microHover, value: isResetHovered)
                .marginPointingHand()
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                compactSummaryMetric(
                    label: "冷启动",
                    value: sysSnap.map { String(format: "%.0fms", $0.coldStartMs) } ?? "—",
                    dotColor: palette.accent.color
                )
                WorkspaceHairline(.vertical, palette: palette)
                    .frame(height: 11)
                compactSummaryMetric(
                    label: "物理内存",
                    value: sysSnap.map { String(format: "%.1fMB", $0.physicalFootprintMB) } ?? "—",
                    dotColor: palette.statusInfo.color
                )
                WorkspaceHairline(.vertical, palette: palette)
                    .frame(height: 11)
                compactSummaryMetric(
                    label: "帧间隔 p95",
                    value: sampledFrameP95.map { String(format: "%.2fms", $0) } ?? "待采样",
                    dotColor: sampledFrameStatusColor
                )
            }

            WorkspaceHairline(.horizontal, palette: palette)

            ForEach(snapshots) { snap in
                let rowStatusColor = budgetStatusColor(
                    isWithinBudget: snap.isWithinBudget,
                    actualMs: snap.p95Ms,
                    budgetMs: snap.subsystem.targetBudgetMs
                )

                HStack(spacing: MarginTokens.Spacing.sm) {
                    Circle()
                        .fill(snap.sampleCount == 0 ? palette.mutedText.withOpacity(0.45).color : rowStatusColor)
                        .frame(width: 5.5, height: 5.5)

                    Text(snap.subsystem.displayName)
                        .font(.system(size: 11.0, weight: .medium))
                        .foregroundStyle(palette.primaryText.color)
                        .frame(width: 112, alignment: .leading)

                    Spacer()

                    if snap.sampleCount == 0 {
                        Text("待采样")
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.mutedText.color)
                    } else {
                        Text(String(format: "p50 %.2fms · p95 %.2fms (n=%llu)", snap.p50Ms, snap.p95Ms, snap.totalInvocations))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(snap.isWithinBudget ? palette.secondaryText.color : rowStatusColor)
                    }
                }
            }
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(width: 384)
        .mn4PopoverChrome(palette: palette, cornerRadius: MarginTokens.Radius.panel)
        .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
    }

    private func compactSummaryMetric(label: String, value: String, dotColor: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 4.5, height: 4.5)
            Text(label)
                .font(.system(size: 10.0, weight: .regular))
                .foregroundStyle(palette.mutedText.color)
            Text(value)
                .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryText.color)
        }
    }
}
