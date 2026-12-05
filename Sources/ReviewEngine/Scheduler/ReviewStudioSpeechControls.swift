import SwiftUI
import MarginCore

extension ReviewStudioView {
    var reviewSpeechControls: some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                Button {
                    if let card = currentCard { speakCardAloud(card) }
                } label: {
                    MN4ReviewVectorGlyph(kind: .speakerWave, size: 15.5, lineWidth: 1.5)
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(
                    surface: isCharcoalSessionToolbar
                        ? .stageGhost(foreground: reviewStageForeground, isActive: reviewSpeechSession.isNarrationEnabled)
                        : .ghost(palette: palette, isActive: reviewSpeechSession.isNarrationEnabled),
                    cornerRadius: MarginTokens.Radius.control,
                    pressedScale: 0.94
                ))
                .disabled(currentCard == nil)
                .help(reviewSpeechSession.isNarrationEnabled ? "停止朗读" : "朗读正面，自动翻面后继续朗读背面")
                .accessibilityLabel(reviewSpeechSession.isNarrationEnabled ? "停止朗读卡片" : "朗读卡片")
                .accessibilityValue(reviewSpeechSession.isPaused ? "已暂停" :
                    (reviewSpeechSession.isSpeaking ? "正在朗读" :
                        (reviewSpeechSession.isNarrationEnabled ? "切换卡片后继续朗读" : "已停止")))
                .accessibilityIdentifier("review.speech")
                .mn4LiveTestableControl(id: "review.toolbar.speech", label: "朗读卡片") {
                    if let card = currentCard { speakCardAloud(card) }
                }

                Rectangle()
                    .fill(palette.divider.withOpacity(0.65).color)
                    .frame(width: MarginTokens.Stroke.hairline, height: 12)

                MN4CustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 196,
                    controlID: "review.toolbar.speechSettings",
                    controlLabel: "朗读设置",
                    sections: {
                        let speedItems = ReviewSpeechSpeed.allCases.map { speed in
                            MN4PopoverMenuItem(
                                id: "speed-\(speed.id)",
                                title: speed.title,
                                isSelected: reviewSpeechSession.speed == speed
                            ) {
                                do {
                                    try reviewSpeechSession.selectSpeed(speed)
                                } catch {
                                    store.showToast("朗读速度保存失败：\(error.localizedDescription)")
                                }
                            }
                        }
                        let langItems = ReviewSpeechLanguage.allCases.map { language in
                            MN4PopoverMenuItem(
                                id: "lang-\(language.id)",
                                title: language.title,
                                isSelected: reviewSpeechSession.language == language
                            ) {
                                do {
                                    try reviewSpeechSession.selectLanguage(language)
                                } catch {
                                    store.showToast("朗读语言保存失败：\(error.localizedDescription)")
                                }
                            }
                        }
                        return [
                            MN4PopoverMenuSection(id: "speed", title: "朗读速度", items: speedItems),
                            MN4PopoverMenuSection(id: "lang", title: "朗读语言", items: langItems)
                        ]
                    }
                ) {
                    MarginMN4Icon(.chevronDown, size: 8.5)
                        .foregroundStyle(isCharcoalSessionToolbar ? reviewStageForeground.opacity(0.82) : palette.secondaryText.color)
                        .frame(width: 16, height: 24)
                }
                .help("朗读速度与语言")
                .accessibilityLabel("朗读设置")
                .accessibilityValue("\(reviewSpeechSession.speed.title)，\(reviewSpeechSession.language.title)")
                .accessibilityIdentifier("review.speech.settings")
            }
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isCharcoalSessionToolbar ? reviewStageForeground.opacity(0.10) : palette.subtleSurface.withOpacity(0.7).color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .strokeBorder(isCharcoalSessionToolbar ? reviewStageForeground.opacity(0.18) : palette.divider.withOpacity(0.65).color, lineWidth: MarginTokens.Stroke.hairline)
            )

            if reviewSpeechSession.isSpeaking {
                Button {
                    reviewSpeechSession.pauseOrResume()
                } label: {
                    Group {
                        if reviewSpeechSession.isPaused {
                            MarginMN4Icon(.play, size: 13)
                        } else {
                            HStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 1).frame(width: 3, height: 12)
                                RoundedRectangle(cornerRadius: 1).frame(width: 3, height: 12)
                            }
                        }
                    }
                    .frame(width: 24, height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(
                    surface: isCharcoalSessionToolbar
                        ? .stageGhost(foreground: reviewStageForeground)
                        : .ghost(palette: palette),
                    cornerRadius: MarginTokens.Radius.control,
                    pressedScale: 0.94
                ))
                .help(reviewSpeechSession.isPaused ? "继续朗读" : "暂停朗读")
                .accessibilityLabel(reviewSpeechSession.isPaused ? "继续朗读" : "暂停朗读")
                .accessibilityIdentifier("review.speech.pause")
            }

            if reviewSpeechSession.isNarrationEnabled {
                Button {
                    reviewSpeechSession.stop()
                } label: {
                    MarginMN4Icon(.closeCross, size: 11)
                        .frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(
                    surface: isCharcoalSessionToolbar
                        ? .stageGhost(foreground: reviewStageForeground)
                        : .ghost(palette: palette),
                    cornerRadius: MarginTokens.Radius.control,
                    pressedScale: 0.94
                ))
                .help("结束朗读")
                .accessibilityLabel("结束朗读")
                .accessibilityIdentifier("review.speech.stop")
            }
        }
        .foregroundStyle(reviewSpeechSession.isNarrationEnabled ? brandTint :
            (isIndependentReviewWorkspace ? palette.secondaryText.color : reviewStageForeground))
        .accessibilityElement(children: .contain)
        .onAppear {
            reviewSpeechSession.configurePreferences(database: store.database)
        }
        .onChange(of: store.contentMutationRevision) { _, _ in
            reviewSpeechSession.configurePreferences(database: store.database)
        }
    }
}
