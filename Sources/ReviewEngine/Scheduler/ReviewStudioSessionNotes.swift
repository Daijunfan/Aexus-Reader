import SwiftUI
import MarginCore

extension ReviewStudioView {
    @ViewBuilder
    func reviewSessionComments(for card: Flashcard) -> some View {
        if let comments = sessionReviewComments[card.id], !comments.isEmpty {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                HStack {
                    Label {
                        Text("本轮批注")
                            .font(MarginTokens.Typography.cardMeta)
                    } icon: {
                        MarginMN4Icon(.excerptCommentBubble, size: 12)
                    }
                    Spacer()
                    Button {
                        sessionReviewComments.removeValue(forKey: card.id)
                    } label: {
                        Text("清空")
                            .font(MarginTokens.Typography.caption)
                            .padding(.horizontal, MarginTokens.Spacing.xs)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.96))
                    .accessibilityLabel("清空当前卡片的本轮批注")
                }
                .foregroundStyle(palette.mutedText.color)

                ForEach(Array(comments.enumerated()), id: \.offset) { _, comment in
                    richCardTextOrMath(comment, fontSize: 13.5, isBold: false, colorIndex: card.colorIndex)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(MarginTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control)
                    .fill(palette.subtleSurface.color)
            )
            .accessibilityIdentifier("review.sessionComments")
        }
    }
}
