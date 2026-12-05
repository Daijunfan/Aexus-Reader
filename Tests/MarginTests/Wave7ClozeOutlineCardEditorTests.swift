import XCTest
import SwiftUI
@testable import MarginCore
@testable import MindMapEngine
@testable import ReaderEngine
@testable import ReviewEngine
@testable import MarginUI
import XmindCore

final class Wave7ClozeOutlineCardEditorTests: XCTestCase {

    // MARK: - O1: Cloze Projection Across Display Paths

    func testCanvasMeasurementAndLayoutStripClozeViaCanonicalProjection() {
        let raw = "为什么看懂了不等于学会? {{c1::流畅度错觉::元认知偏差}} (Illusion of Competence)"
        let measured = MN4NodeCardRenderer.normalizedDisplayStringForMeasurement(raw)
        XCTAssertFalse(measured.contains("{{c"), "Measurement text must never contain raw cloze delimiters")
        XCTAssertFalse(measured.contains("}}"))
        XCTAssertTrue(measured.contains("流畅度错觉"))
        XCTAssertFalse(measured.contains("元认知偏差"))

        let stripped = ClozeMarkupProjection.strip(raw)
        XCTAssertEqual(
            AdvancedMindMapLayoutEngine.visualCharacterUnits(raw),
            AdvancedMindMapLayoutEngine.visualCharacterUnits(stripped),
            "Layout character units must match cloze-stripped display text"
        )
    }

    @MainActor
    func testOutlineHeadlineTruncationNeverSlicesClozeDelimiter() {
        let longBody = String(repeating: "主动学习提升记忆保持率，", count: 4) + "{{c1::流畅度错觉}} (Illusion of Competence)"
        let headline = OutlineStudioView.resolvedOutlineHeadline(
            rawTitle: "",
            rawBody: longBody,
            hasImage: false,
            recallMasked: false
        )
        XCTAssertFalse(headline.contains("{{c"), "Truncated headline must never leak partial {{c1:: delimiters")
        XCTAssertFalse(headline.contains("}}"))
        XCTAssertTrue(headline.hasSuffix("…"))

        let maskedHeadline = OutlineStudioView.resolvedOutlineHeadline(
            rawTitle: "",
            rawBody: longBody,
            hasImage: false,
            recallMasked: true
        )
        XCTAssertFalse(maskedHeadline.contains("{{c"))
        XCTAssertFalse(maskedHeadline.contains("}}"))
    }

    @MainActor
    func testOutlineHeadlinePreservesShortClozedFirstLine() {
        let shortBody = "核心概念：{{c1::流畅度错觉}}"
        let headline = OutlineStudioView.resolvedOutlineHeadline(
            rawTitle: "",
            rawBody: shortBody,
            hasImage: false,
            recallMasked: false
        )
        XCTAssertEqual(headline, shortBody)
    }

    // MARK: - O2: Outline Title vs Body Deduplication

    @MainActor
    func testOutlineBodyDeduplicationHidesExactAndClozeDuplicates() {
        XCTAssertNil(
            OutlineStudioView.deduplicatedOutlineBody(
                title: "流畅性错觉",
                body: "流畅性错觉"
            )
        )
        XCTAssertNil(
            OutlineStudioView.deduplicatedOutlineBody(
                title: "  流畅性错觉。 ",
                body: "流畅性错觉\n"
            )
        )
        XCTAssertNil(
            OutlineStudioView.deduplicatedOutlineBody(
                title: "为什么看懂了不等于学会？流畅度错觉",
                body: "为什么看懂了不等于学会? {{c1::流畅度错觉}}"
            )
        )
        XCTAssertNil(
            OutlineStudioView.deduplicatedOutlineBody(
                title: "为什么看懂了不等于学会? {{c1::流畅度错觉}}",
                body: "为什么看懂了不等于学会? 流畅度错觉。"
            )
        )
    }

    @MainActor
    func testOutlineBodyDeduplicationReturnsNonEmptyRemainderPreservingCloze() {
        let remainderColon = OutlineStudioView.deduplicatedOutlineBody(
            title: "流畅性错觉",
            body: "流畅性错觉：翻看解析觉得简单，是因为 {{c1::工作记忆}} 残留着线索。"
        )
        XCTAssertEqual(remainderColon, "翻看解析觉得简单，是因为 {{c1::工作记忆}} 残留着线索。")

        let remainderNewline = OutlineStudioView.deduplicatedOutlineBody(
            title: "主动学习实验",
            body: "主动学习实验\n客观测试得分比传统讲座组高出 {{c1::一个标准差}}。"
        )
        XCTAssertEqual(remainderNewline, "客观测试得分比传统讲座组高出 {{c1::一个标准差}}。")
    }

    @MainActor
    func testOutlineBodyDeduplicationKeepsDistinctBodyIntact() {
        let body = "教授讲得越清楚，学生的 {{c1::流畅性错觉}} 越强。"
        let result = OutlineStudioView.deduplicatedOutlineBody(
            title: "一、流畅性错觉与主动学习实证",
            body: body
        )
        XCTAssertEqual(result, body)
    }

    // MARK: - C1: Floating Card Editor Docked Spatial Relationship

    @MainActor
    func testFloatingCardEditorDefaultFrameDocksBelowDocumentTabStrip() {
        let stageSize = CGSize(width: 1320, height: 796)
        let frame = StudySplitStageContainerView.defaultFloatingEditorFrame(in: stageSize)

        let expectedTop = MarginTokens.mindMapSubToolbarHeight + MarginTokens.Spacing.lg
        XCTAssertEqual(frame.minY, expectedTop, accuracy: 0.5)
        XCTAssertEqual(frame.maxX, stageSize.width - MarginTokens.Spacing.lg, accuracy: 0.5)
        XCTAssertLessThanOrEqual(
            frame.maxY,
            stageSize.height - MarginTokens.mindMapSubToolbarHeight - MarginTokens.Spacing.lg + 0.5,
            "Default docked card editor should clear the bottom status/scrubber bar"
        )
        XCTAssertGreaterThanOrEqual(frame.width, 320)
        XCTAssertGreaterThanOrEqual(frame.height, 420)
    }

    @MainActor
    func testFloatingCardEditorClampNeverOverlapsTabStrip() {
        let stageSize = CGSize(width: 1320, height: 796)
        let attemptedAboveTabStrip = CGRect(x: 900, y: 0, width: 412, height: 560)
        let clamped = StudySplitStageContainerView.clampFloatingEditorFrame(attemptedAboveTabStrip, in: stageSize)

        XCTAssertGreaterThanOrEqual(
            clamped.minY,
            MarginTokens.mindMapSubToolbarHeight + MarginTokens.Spacing.sm,
            "Clamped floating card editor must stay below the document tab strip"
        )
    }
}
