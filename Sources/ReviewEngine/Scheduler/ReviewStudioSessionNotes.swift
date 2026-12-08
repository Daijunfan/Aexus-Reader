import SwiftUI
import AexusCore

extension ReviewStudioView {
    @ViewBuilder
    func reviewSessionComments(for card: Flashcard) -> some View {
        if let comments = sessionReviewComments[card.id], !comments.isEmpty {
            VStack(alignment: .leading, spacing: AexusTokens.Spacing.sm) {
                HStack {
                    Label {
                        Text("本轮批注")
                            .font(AexusTokens.Typography.cardMeta)
                    } icon: {
                        ReaderIcon(.excerptCommentBubble, size: 12)
                    }
                    Spacer()
                    Button {
                        sessionReviewComments.removeValue(forKey: card.id)
                    } label: {
                        Text("清空")
                            .font(AexusTokens.Typography.caption)
                            .padding(.horizontal, AexusTokens.Spacing.xs)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(ReaderReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: AexusTokens.Radius.micro, pressedScale: 0.96))
                    .accessibilityLabel("清空当前卡片的本轮批注")
                }
                .foregroundStyle(palette.mutedText.color)

                ForEach(Array(comments.enumerated()), id: \.offset) { _, comment in
                    richCardTextOrMath(comment, fontSize: 13.5, isBold: false, colorIndex: card.colorIndex)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(AexusTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control)
                    .fill(palette.subtleSurface.color)
            )
            .accessibilityIdentifier("review.sessionComments")
        }
    }
}
