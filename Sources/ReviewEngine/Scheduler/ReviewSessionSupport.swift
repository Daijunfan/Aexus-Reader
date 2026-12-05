import Foundation
import AVFoundation
import Combine
import MarginCore

/// Session-local values paired with the scheduler's persisted undo snapshot.
struct ReviewSessionMetricsSnapshot: Sendable {
    let reviewedCount: Int
    let correctStreak: Int
    let wasIncorrect: Bool
    let wasCompleted: Bool
}

enum ReviewSpeechSpeed: String, CaseIterable, Identifiable, Hashable, Sendable {
    case standard = "default"
    case slow
    case fast
    case veryFast = "very-fast"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "默认"
        case .slow: return "慢"
        case .fast: return "快"
        case .veryFast: return "非常快"
        }
    }

    var rate: Float {
        let multiplier: Float
        switch self {
        case .standard: multiplier = 1
        case .slow: multiplier = 0.75
        case .fast: multiplier = 1.2
        case .veryFast: multiplier = 1.4
        }
        return min(AVSpeechUtteranceMaximumSpeechRate,
                   max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * multiplier))
    }
}

enum ReviewSpeechLanguage: String, CaseIterable, Identifiable, Hashable, Sendable {
    case automatic = "auto"
    case english = "en-US"
    case mandarin = "zh-CN"
    case portuguese = "pt-PT"
    case french = "fr-FR"
    case german = "de-DE"
    case italian = "it-IT"
    case spanish = "es-ES"
    case russian = "ru-RU"
    case japanese = "ja-JP"
    case korean = "ko-KR"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "自动"
        case .english: return "英语"
        case .mandarin: return "普通话"
        case .portuguese: return "葡萄牙语"
        case .french: return "法语"
        case .german: return "德语"
        case .italian: return "意大利语"
        case .spanish: return "西班牙语"
        case .russian: return "俄语"
        case .japanese: return "日语"
        case .korean: return "韩语"
        }
    }
}

/// One narrator per mounted review workspace. Delegate callbacks carry only an
/// immutable identity across the actor boundary, never AVFoundation objects.
@MainActor
final class ReviewSpeechSession: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isSpeaking = false
    @Published private(set) var isPaused = false
    /// Remains enabled after a card finishes so explicit next/previous navigation
    /// can keep reading. It never advances or grades the review queue by itself.
    @Published private(set) var isNarrationEnabled = false
    @Published private(set) var speed: ReviewSpeechSpeed = .standard
    @Published private(set) var language: ReviewSpeechLanguage = .automatic

    private let synthesizer = AVSpeechSynthesizer()
    private var activeUtteranceID: ObjectIdentifier?
    private var completion: (@MainActor () -> Void)?
    private weak var preferencesDatabase: MarginDatabase?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func configurePreferences(database: MarginDatabase) {
        preferencesDatabase = database
        let storedSpeed = database.getSetting(forKey: "review.speech.speed")
            .flatMap(ReviewSpeechSpeed.init(rawValue:)) ?? .standard
        let storedLanguage = database.getSetting(forKey: "review.speech.language")
            .flatMap(ReviewSpeechLanguage.init(rawValue:)) ?? .automatic
        // The same database can receive CLI changes while this workspace is open.
        // Avoid unnecessary publications when an unrelated card mutation reloads it.
        if speed != storedSpeed { speed = storedSpeed }
        if language != storedLanguage { language = storedLanguage }
    }

    func selectSpeed(_ value: ReviewSpeechSpeed) throws {
        guard let database = preferencesDatabase else {
            throw MarginPreferenceError.persistenceFailed("review.speech.speed")
        }
        _ = try MarginPreferenceCatalog.set(
            "review.speech.speed", value: value.rawValue, in: database
        )
        // The shared catalog validates, commits, reads back and publishes a revision
        // before a requested option becomes visible in the review controls.
        if speed != value { speed = value }
    }

    func selectLanguage(_ value: ReviewSpeechLanguage) throws {
        guard let database = preferencesDatabase else {
            throw MarginPreferenceError.persistenceFailed("review.speech.language")
        }
        _ = try MarginPreferenceCatalog.set(
            "review.speech.language", value: value.rawValue, in: database
        )
        if language != value { language = value }
    }

    func stop() {
        isNarrationEnabled = false
        interrupt()
    }

    /// Cancels only the current utterance. The card-change observer restarts
    /// narration after all reveal-state resets have completed.
    func interrupt() {
        activeUtteranceID = nil
        completion = nil
        isSpeaking = false
        isPaused = false
        synthesizer.stopSpeaking(at: .immediate)
    }

    func pauseOrResume() {
        guard isSpeaking else { return }
        if isPaused {
            if synthesizer.continueSpeaking() { isPaused = false }
        } else if synthesizer.pauseSpeaking(at: .word) {
            isPaused = true
        }
    }

    func speak(_ text: String, onFinished: (@MainActor () -> Void)? = nil) {
        if let database = preferencesDatabase {
            configurePreferences(database: database)
        }
        interrupt()
        isNarrationEnabled = true
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            onFinished?()
            return
        }
        let utterance = AVSpeechUtterance(string: cleanText)
        utterance.rate = speed.rate
        let languageCode = language == .automatic
            ? NSLinguisticTagger.dominantLanguage(for: cleanText)
            : language.rawValue
        if let languageCode {
            // An unavailable system voice falls back to the system default.
            utterance.voice = AVSpeechSynthesisVoice(language: languageCode)
        }
        activeUtteranceID = ObjectIdentifier(utterance)
        completion = onFinished
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.finish(utteranceID)
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == utteranceID else { return }
            self.activeUtteranceID = nil
            self.completion = nil
            self.isSpeaking = false
            self.isPaused = false
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didPause utterance: AVSpeechUtterance
    ) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == utteranceID else { return }
            self.isPaused = true
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didContinue utterance: AVSpeechUtterance
    ) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == utteranceID else { return }
            self.isPaused = false
        }
    }

    private func finish(_ utteranceID: ObjectIdentifier) {
        guard activeUtteranceID == utteranceID else { return }
        activeUtteranceID = nil
        isSpeaking = false
        isPaused = false
        let callback = completion
        completion = nil
        callback?()
    }
}
