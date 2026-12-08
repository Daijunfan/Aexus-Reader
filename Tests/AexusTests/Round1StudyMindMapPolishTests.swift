import XCTest
import SwiftUI
import AppKit
@testable import AexusUI
@testable import MindMapCore
@testable import MindMapCodec
@testable import MindMapUI

@MainActor
final class Round1StudyMindMapPolishTests: XCTestCase {
    override func setUp() {
        super.setUp()
        NSApplication.shared.setActivationPolicy(.prohibited)
    }

    // MARK: - 1. StudyTopToolbarView MaxWidthClampedLayout

    func testMaxWidthClampedLayoutDoesNotStretchShortChildAndClampsLongChild() {
        let shortHost = NSHostingView(rootView: HStack(spacing: 4) {
            MaxWidthClampedLayout(maxWidth: 220) {
                Text("法学笔记")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            Color.clear.frame(width: 10, height: 10)
        })
        let shortSize = shortHost.fittingSize
        // Short title (~52pt) + 4pt spacing + 10pt icon must stay far below 220pt.
        XCTAssertGreaterThan(shortSize.width, 30)
        XCTAssertLessThan(shortSize.width, 130, "Short title should not be stretched to maxWidth")

        let longTitle = String(repeating: "民法典合同编重点法条解析与案例研习", count: 4)
        let longHost = NSHostingView(rootView: MaxWidthClampedLayout(maxWidth: 160) {
            Text(longTitle)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        })
        let longSize = longHost.fittingSize
        XCTAssertLessThanOrEqual(longSize.width, 160.5, "Long title must be clamped to maxWidth")
        XCTAssertGreaterThan(longSize.width, 120, "Long title should fill up to maxWidth before truncating")
    }

    // MARK: - 2. OmniSearch Chinese Substring Highlighting & Snippet Deduplication

    func testOmniSearchHighlightTermsExtractsCleanChineseAndEnglishSubstrings() {
        let terms = GlobalOmniSearchOverlayView.highlightTerms(from: "合同法 AND title:违约责任 \"损害赔偿\" NOT 排除")
        XCTAssertTrue(terms.contains("违约责任"))
        XCTAssertTrue(terms.contains("损害赔偿"))
        XCTAssertTrue(terms.contains("合同法"))
        XCTAssertFalse(terms.contains("AND"))
        XCTAssertFalse(terms.contains("NOT"))
        XCTAssertFalse(terms.contains("title:违约责任"))

        // Leading tag hash is stripped and longest terms appear first.
        let tagTerms = GlobalOmniSearchOverlayView.highlightTerms(from: "#重要 考点 重要考点")
        XCTAssertEqual(tagTerms.first, "重要考点")
        XCTAssertEqual(Set(tagTerms), Set(["重要考点", "重要", "考点"]))

        // Duplicate terms differing only in case are deduplicated.
        let dedupTerms = GlobalOmniSearchOverlayView.highlightTerms(from: "Swift swift SWIFT")
        XCTAssertEqual(dedupTerms.count, 1)
    }

    func testOmniSearchDeduplicatedSnippetStripsMarkersAndRemovesDuplicates() {
        let raw = "【违约责任】的构成要件\n违约责任的构成要件\n继续履行、采取补救措施或者赔偿损失"
        let cleaned = GlobalOmniSearchOverlayView.deduplicatedSnippet(raw, title: "违约责任的构成要件")
        XCTAssertFalse(cleaned.contains("【"))
        XCTAssertFalse(cleaned.contains("】"))
        XCTAssertTrue(cleaned.contains("继续履行、采取补救措施或者赔偿损失"))
        // Repeated title line should not appear twice.
        let occurrences = cleaned.components(separatedBy: "违约责任的构成要件").count - 1
        XCTAssertLessThanOrEqual(occurrences, 1)
    }

    // MARK: - 3. Mermaid Export -> Import -> Export Lossless Roundtrip

    func testMermaidExportImportExportLosslessRoundtrip() throws {
        let childA1 = Topic(title: "要约与承诺")
        let childA2 = Topic(title: "格式条款审查")
        let branchA = Topic(title: "合同订立", children: [childA1, childA2])
        let branchB = Topic(title: "违约救济", children: [
            Topic(title: "继续履行"),
            Topic(title: "损害赔偿")
        ])
        let root = Topic(title: "民法典合同编", children: [branchA, branchB])
        let sheet = Sheet(title: "核心框架", root: root)
        let workbook = Workbook(sheets: [sheet])

        let exported1 = MindCodeDSL.serialize(workbook, language: .mermaid)
        XCTAssertTrue(exported1.contains("mindmap"))
        XCTAssertTrue(exported1.contains("民法典合同编"))

        let parsed = MindCodeDSL.parse(exported1, language: .mermaid)
        XCTAssertEqual(parsed.sheets.count, 1)
        XCTAssertEqual(parsed.sheet.root.title, "民法典合同编")
        XCTAssertEqual(parsed.sheet.root.children.map(\.title), ["合同订立", "违约救济"])
        XCTAssertEqual(parsed.sheet.root.children[0].children.map(\.title), ["要约与承诺", "格式条款审查"])
        XCTAssertEqual(parsed.sheet.root.children[1].children.map(\.title), ["继续履行", "损害赔偿"])

        let roundtrippedWorkbook = Workbook(sheets: parsed.sheets)
        let exported2 = MindCodeDSL.serialize(roundtrippedWorkbook, language: .mermaid)
        XCTAssertEqual(exported1, exported2, "Mermaid export -> import -> export must be 100% lossless")
    }

    func testMermaidFlowchartImportPreservesHierarchyAndRelationships() {
        let flowchart = """
        flowchart LR
            root["知识体系"]
            a["基础理论"]
            b["实务案例"]
            root --> a
            root --> b
            a -.->|"相互印证"| b
        """
        let parsed = MindCodeDSL.parse(flowchart, language: .mermaid)
        XCTAssertEqual(parsed.sheet.root.title, "知识体系")
        XCTAssertEqual(parsed.sheet.root.children.map(\.title), ["基础理论", "实务案例"])
        XCTAssertEqual(parsed.sheet.relationships.count, 1)
        XCTAssertEqual(parsed.sheet.relationships.first?.title, "相互印证")
    }

    // MARK: - 4. Live Code Unobstructed Canvas Width & Auto-Collapse Inspector

    func testUnobstructedCanvasWidthAccountsForLiveCodeSplitAndInspectorReserve() {
        // Without Live Code or floating inspector: full contentWidth is available.
        let full = WorkspaceView.unobstructedCanvasWidth(
            contentWidth: 1200,
            codePaneActive: false,
            codePaneWidth: 420,
            dividerWidth: 1,
            floatingTrailingReserve: 0
        )
        XCTAssertEqual(full, 1200, accuracy: 0.01)

        // With Live Code active (420pt pane + 1pt divider) on a 1080pt pane: 659pt map canvas remains.
        let liveCodeOnly = WorkspaceView.unobstructedCanvasWidth(
            contentWidth: 1080,
            codePaneActive: true,
            codePaneWidth: 420,
            dividerWidth: 1,
            floatingTrailingReserve: 0
        )
        XCTAssertEqual(liveCodeOnly, 659, accuracy: 0.01)

        // With both Live Code and a 280pt floating trailing reserve: never overlaps or goes negative.
        let both = WorkspaceView.unobstructedCanvasWidth(
            contentWidth: 1080,
            codePaneActive: true,
            codePaneWidth: 420,
            dividerWidth: 1,
            floatingTrailingReserve: 280
        )
        XCTAssertEqual(both, 379, accuracy: 0.01)

        // Extreme narrow case clamps safely to 0.
        let clamped = WorkspaceView.unobstructedCanvasWidth(
            contentWidth: 300,
            codePaneActive: true,
            codePaneWidth: 280,
            dividerWidth: 1,
            floatingTrailingReserve: 200
        )
        XCTAssertEqual(clamped, 0, accuracy: 0.01)

        // Narrow split pane width borrowing threshold is configured for Live Code.
        XCTAssertGreaterThanOrEqual(MindMapTheme.Layout.minimumPaneWidthWithLiveCode, 640)
    }

    func testEnteringLiveCodeAutoCollapsesEmbeddedInspectorAndAvoidsShortcutConflicts() {
        // Verify embedded tooltips never advertise conflicting ⌘1/⌘2/⌘3/⌘4 or ⌥⌘F shortcuts.
        let embeddedMapHelp = workspaceToolHelp("Mind Map", localizedChinese: true, embedded: true)
        let embeddedOutlineHelp = workspaceToolHelp("Outliner", localizedChinese: true, embedded: true)
        let embeddedTasksHelp = workspaceToolHelp("Tasks", localizedChinese: true, embedded: true)
        let embeddedCodeHelp = workspaceToolHelp("Live Code", localizedChinese: true, embedded: true)
        let embeddedFormatHelp = workspaceToolHelp("Format", localizedChinese: true, embedded: true)

        XCTAssertFalse(embeddedMapHelp.contains("⌘1"))
        XCTAssertFalse(embeddedOutlineHelp.contains("⌘2"))
        XCTAssertFalse(embeddedTasksHelp.contains("⌘3"))
        XCTAssertFalse(embeddedCodeHelp.contains("⌘4"))
        XCTAssertTrue(embeddedFormatHelp.contains("⌥⌘I"))
        XCTAssertFalse(embeddedFormatHelp.contains("⌥⌘F"))

        // Standalone tooltips keep standard mind-map shortcuts.
        XCTAssertTrue(workspaceToolHelp("Mind Map", localizedChinese: true, embedded: false).contains("⌘1"))
        XCTAssertTrue(workspaceToolHelp("Format", localizedChinese: true, embedded: false).contains("⌥⌘F"))

        // Verify entering Live Code via WorkspaceActionChannel auto-collapses an open embedded inspector.
        let store = MindStore()
        var inspectorOpen = true
        var outlineOpen = false
        let inspectorBinding = Binding<Bool>(get: { inspectorOpen }, set: { inspectorOpen = $0 })
        let outlineBinding = Binding<Bool>(get: { outlineOpen }, set: { outlineOpen = $0 })
        let view = WorkspaceView(
            store: store,
            embeddedOutline: outlineBinding,
            embeddedInspector: inspectorBinding
        )
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1440, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view.frame(width: 1440, height: 900))
        host.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        WorkspaceInputCommit.withWindowContext(in: window, store: store) {
            NotificationCenter.default.post(name: .mindMapAction, object: "show-code")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertFalse(inspectorOpen, "Entering Live Code must auto-collapse the open inspector")
        window.contentView = nil
    }

    func testOmniSearchDeduplicatedSnippetCollapsesMaskedClozeAndOriginalDuplicate() {
        let raw = "2019 年哈佛大学物理系实验表明：[实验组]组的客观测试得分比传统讲座组高出近一个标准差，而被动听讲容易产生[元认知偏差]。 2019 年哈佛大学物理系实验表明：主动学习组的客观测试得分比传统讲座组高出近一个标准差，而被动听讲容易产生知觉流畅性错觉。"
        let cleaned = GlobalOmniSearchOverlayView.deduplicatedSnippet(raw, title: "一、流畅性错觉与主动学习实证", query: "主动")
        let occurrences = cleaned.components(separatedBy: "2019 年哈佛大学物理系实验表明").count - 1
        XCTAssertEqual(occurrences, 1, "Masked cloze and unmasked original sentence must deduplicate to a single sentence: \(cleaned)")
        XCTAssertTrue(cleaned.contains("主动学习组"), "Should prefer the unmasked original sentence matching query: \(cleaned)")
        XCTAssertFalse(cleaned.contains("[实验组]"), "Should drop the redundant masked cloze duplicate: \(cleaned)")
    }
}
