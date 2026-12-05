import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine

// MARK: - Review Studio Sub-Modes & Theme-Aware Source Snippet Cache

public enum ReviewWorkbenchTab: String, CaseIterable, Identifiable, Sendable {
    case deckHome      // 复习卡片组主页
    case dueStage      // 卡片复习（待复习队列）
    case cramAllStage  // 全卡强化演练
    case cardBrowser   // 卡片浏览
    case statsHeatmap  // 统计

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .deckHome: return "卡片组"
        case .dueStage: return "卡片复习"
        case .cramAllStage: return "全卡演练"
        case .cardBrowser: return "卡片浏览"
        case .statsHeatmap: return "统计"
        }
    }

    public var iconName: String {
        switch self {
        case .deckHome: return "rectangle.stack"
        case .dueStage: return "play"
        case .cramAllStage: return "repeat"
        case .cardBrowser: return "list.bullet"
        case .statsHeatmap: return "chart.bar"
        }
    }
}

public enum ReviewQueueSortOrder: String, CaseIterable, Identifiable, Sendable {
    case addedDateDescending
    case dueDateAscending
    case sourcePageOrder
    case titleAlphabetical
    case randomShuffle
    case difficultyDescending

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .addedDateDescending: return "添加时间（最新在前）"
        case .dueDateAscending: return "到期时间"
        case .randomShuffle: return "随机"
        case .sourcePageOrder: return "文档位置"
        case .difficultyDescending: return "记忆难度"
        case .titleAlphabetical: return "文本"
        }
    }

    public var iconName: String {
        switch self {
        case .addedDateDescending: return "calendar.badge.plus"
        case .dueDateAscending: return "clock"
        case .randomShuffle: return "shuffle"
        case .sourcePageOrder: return "book"
        case .difficultyDescending: return "chart.line.uptrend.xyaxis"
        case .titleAlphabetical: return "textformat"
        }
    }
}

public enum ReviewRightDrawerTab: String, CaseIterable, Identifiable, Sendable {
    case sourceCard
    case mindMapPosition
    case originalBookPDF
    case dualSplit

    public var id: String { rawValue }

    /// Calm header title shown in the right context drawer when this mode is active.
    public var title: String {
        switch self {
        case .sourceCard: return "原卡片"
        case .mindMapPosition: return "脑图位置"
        case .originalBookPDF: return "原文对照"
        case .dualSplit: return "脑图与原文"
        }
    }

    /// Unified stage context switcher label (`卡片 | 脑图 | 文档 | 双栏`).
    public var compactTitle: String {
        switch self {
        case .sourceCard: return "卡片"
        case .mindMapPosition: return "脑图"
        case .originalBookPDF: return "文档"
        case .dualSplit: return "双栏"
        }
    }

    public var iconName: String {
        switch self {
        case .sourceCard: return "rectangle.on.rectangle"
        case .dualSplit: return "rectangle.split.1x2"
        case .originalBookPDF: return "doc.text"
        case .mindMapPosition: return "point.3.connected.trianglepath.dotted"
        }
    }

    public var mn4IconKind: MarginMN4IconKind {
        switch self {
        case .sourceCard: return .libraryReview
        case .mindMapPosition: return .mindMapTree
        case .originalBookPDF: return .libraryDocuments
        case .dualSplit: return .splitTopDocBottomMap
        }
    }
}

/// Thread-safe 5-Theme Retina PDF crop & full-page cache delegating 100% to `PDFThemeFilterPipeline`.
// MARK: - Card Deck Cover Summary Model (`MarginDeckCoverItem`)

struct MarginDeckCoverItem: Identifiable, Equatable {
    let id: String
    let deckName: String
    let studySetID: String?
    let studySetTitle: String
    let dominantColorIndex: Int
    let totalCount: Int
    let dueCount: Int
    let newCount: Int
    let learningCount: Int
    let masteredCount: Int
    let sampleQuestionTitles: [String]
    let lastUpdatedAt: Date
    let isSmartAllDueDeck: Bool
}
