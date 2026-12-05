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

/// Actual review surfaces, rendered without creating native popover windows.
public enum ReviewSnapshotSurface: String, CaseIterable, Sendable {
    case settings
    case statistics
    case generateDeck
    case newCard
    case renameDeck
    case editCard
    case exportConfiguration
    case deckSelector
    case filters
}

extension ReviewStudioView {
    @ViewBuilder
    func reviewSnapshotContent(_ surface: ReviewSnapshotSurface) -> some View {
        switch surface {
        case .settings:
            reviewSettingsPopover
        case .statistics:
            reviewStatsQuickPopover
        case .generateDeck:
            generateDeckPopover
        case .newCard:
            newCardPopover
        case .renameDeck:
            renameDeckSheet
        case .exportConfiguration:
            reviewExportConfiguration
        case .deckSelector:
            reviewDeckSelectorPopover
        case .filters:
            reviewFilterPopover
        case .editCard:
            if let card = currentCard {
                editCardPopover(card: card)
                    .onAppear { openCardEditor(for: card) }
            } else {
                Text("暂无复习卡片")
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(MarginTokens.Spacing.xl)
                    .background(palette.cardElevatedBackground.color)
            }
        }
    }
}
