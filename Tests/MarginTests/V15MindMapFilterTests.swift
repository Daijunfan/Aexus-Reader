import Foundation
import XCTest
@testable import MarginCore

final class V15MindMapFilterTests: XCTestCase {
    private func source(
        id: String = "primary",
        text: String = "source-only sentence",
        ocrText: String? = nil,
        commentText: String? = nil
    ) -> Excerpt {
        Excerpt(id: id, studySetID: "study", documentID: "document", pageIndex: 0,
                text: text, ocrText: ocrText, commentText: commentText)
    }

    func testPrimarySourceTextOCRAndReaderNoteMatchWithoutCopiedCardText() {
        let node = MindMapNode(studySetID: "study", title: "Card heading", excerptID: "primary")
        let excerpt = source(ocrText: "扫描识别独有内容", commentText: "reader-only observation")
        for query in ["source-only", "识别独有", "reader-only observation"] {
            XCTAssertTrue(MindMapFilterCriteria(searchText: query).matches(node: node, excerpt: excerpt), query)
            XCTAssertFalse(MindMapFilterCriteria(searchText: query).matches(node: node), query)
        }
        XCTAssertFalse(MindMapFilterCriteria(searchText: "unrelated missing phrase").matches(node: node, excerpt: excerpt))
    }

    func testMergedSourceFieldsMatchWithAndWithoutPrimarySource() {
        let node = MindMapNode(studySetID: "study", title: "Card", excerptID: "primary",
                               mergedExcerptIDs: ["merged-text", "merged-image"])
        let primary = source(text: "primary content")
        let merged = [source(id: "merged-text", text: "merged quotation"),
                      source(id: "merged-image", text: "", ocrText: "merged OCR evidence",
                             commentText: "merged reader note")]
        for query in ["merged quotation", "merged OCR evidence", "merged reader note"] {
            let criteria = MindMapFilterCriteria(searchText: query)
            XCTAssertFalse(criteria.matches(node: node, excerpt: primary), query)
            XCTAssertTrue(criteria.matches(node: node, excerpt: primary, additionalExcerpts: merged), query)
            XCTAssertTrue(criteria.matches(node: node, additionalExcerpts: merged), query)
        }
    }

    func testQueryNormalizationAndLiteralPhraseSemanticsRemainIntact() {
        let node = MindMapNode(studySetID: "study", title: "Card")
        let excerpt = source(text: "Mixed CASE literal OR phrase plus C++ symbols")
        XCTAssertTrue(MindMapFilterCriteria(searchText: " \nMiXeD cAsE\t ").matches(node: node, excerpt: excerpt))
        XCTAssertTrue(MindMapFilterCriteria(searchText: "literal OR phrase").matches(node: node, excerpt: excerpt))
        XCTAssertTrue(MindMapFilterCriteria(searchText: "C++").matches(node: node, excerpt: excerpt))
        XCTAssertFalse(MindMapFilterCriteria(searchText: "absent OR mixed").matches(node: node, excerpt: excerpt))
        XCTAssertTrue(MindMapFilterCriteria(searchText: " \n\t").matches(node: node))
    }

    func testExistingCardFieldsRemainSearchable() {
        let node = MindMapNode(studySetID: "study", title: "Heading-only", bodyText: "Body-only",
                               comments: [CommentBlock(content: "Node-comment-only")], tags: ["Tag-only"])
        for query in ["heading-only", "body-only", "node-comment-only", "tag-only"] {
            XCTAssertTrue(MindMapFilterCriteria(searchText: query).matches(node: node), query)
        }
        XCTAssertFalse(MindMapFilterCriteria(searchText: "source-only").matches(node: node))
    }

    func testSourceMatchDoesNotBypassColorTagDocumentOrNodeCommentFilters() {
        var node = MindMapNode(studySetID: "study", title: "Card", documentID: "document",
                               tags: ["category"], colorIndex: 2)
        let excerpt = source(commentText: "reader annotation")
        let matching = MindMapFilterCriteria(colorIndices: [2], tags: ["category"],
                                             documentIDs: ["document"], searchText: "source-only")
        XCTAssertTrue(matching.matches(node: node, excerpt: excerpt))
        var criteria = matching
        criteria.colorIndices = [3]
        XCTAssertFalse(criteria.matches(node: node, excerpt: excerpt))
        criteria = matching
        criteria.tags = ["different"]
        XCTAssertFalse(criteria.matches(node: node, excerpt: excerpt))
        criteria = matching
        criteria.documentIDs = ["different"]
        XCTAssertFalse(criteria.matches(node: node, excerpt: excerpt))
        criteria = matching
        criteria.onlyWithComments = true
        XCTAssertFalse(criteria.matches(node: node, excerpt: excerpt), "Reader notes must not change the existing node-comment gate")
        node.comments = [CommentBlock(content: "node annotation")]
        XCTAssertTrue(criteria.matches(node: node, excerpt: excerpt))
    }

    func testExistingNodeAndPrimaryExcerptClozeSemanticsArePreserved() {
        var node = MindMapNode(studySetID: "study", title: "Card")
        let criteria = MindMapFilterCriteria(onlyWithCloze: true)
        var excerpt = source()
        XCTAssertFalse(criteria.matches(node: node, excerpt: excerpt))
        excerpt.clozeSpans = [ClozeSpan(location: 0, length: 6, answerText: "source")]
        XCTAssertTrue(criteria.matches(node: node, excerpt: excerpt))
        excerpt.clozeSpans = []
        excerpt.text = "{{c1::source}}"
        XCTAssertTrue(criteria.matches(node: node, excerpt: excerpt))
        node.bodyText = "{{C2::node answer}}"
        XCTAssertTrue(criteria.matches(node: node))
        node.bodyText = ""
        node.title = "{{c3::heading answer}}"
        XCTAssertTrue(criteria.matches(node: node))
        node.title = "Card"
        XCTAssertFalse(criteria.matches(node: node, additionalExcerpts: [excerpt]),
                       "Adding source text to search must not silently change the primary-excerpt cloze gate")
    }

    func testRepeatedMergedReferenceDoesNotInventARepeatedPhrase() {
        let node = MindMapNode(studySetID: "study", title: "Card")
        let excerpt = source(text: "unique phrase")
        let criteria = MindMapFilterCriteria(searchText: "unique phrase unique phrase")
        XCTAssertFalse(criteria.matches(node: node, excerpt: excerpt, additionalExcerpts: [excerpt, excerpt]))
        XCTAssertTrue(MindMapFilterCriteria(searchText: "unique phrase")
            .matches(node: node, excerpt: excerpt, additionalExcerpts: [excerpt, excerpt]))
    }
}
