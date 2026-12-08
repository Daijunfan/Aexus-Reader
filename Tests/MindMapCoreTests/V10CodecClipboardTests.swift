import XCTest
import Foundation
import MindMapCore
@testable import MindMapCodec

/// Focused codec boundary tests; the Canvas suite exercises the actual pasteboard.
final class V10CodecClipboardTests: XCTestCase {
    private typealias Object = [String: JSONValue]
    private let keptPath = "attachments/kept.pdf"
    private let omittedPath = "attachments/omitted.pdf"

    private var vendorProvenance: JSONValue {
        .object([
            "version": .number(1),
            "topics": .object(["source-a": .string("22222222-2222-2222-2222-222222222222")]),
            "annotations": .object([:]),
            "vendor": .string("native field, never a live bridge")
        ])
    }

    private var childVendor: JSONValue {
        .object([
            "id": .string("summary-ab"),
            "link": .string("xmind:#source-a"),
            "__aexusCloneProvenance": vendorProvenance
        ])
    }

    private func fixture() throws -> Sheet {
        func topic(_ id: String, _ title: String) -> JSONValue {
            .object(["id": .string(id), "title": .string(title)])
        }
        let richChild: JSONValue = .object([
            "id": .string("summary-ab"), "title": .string("Kept summary"),
            "href": .string("xap:" + keptPath),
            "notes": .object(["plain": .object(["content": .string("xmind:#source-a remains text")])]),
            "style": .object(["id": .string("summary-style"), "properties": .object(["fo:font-size": .string("18pt")])]),
            "vendor": childVendor,
            "children": .object(["attached": .array([
                .object(["id": .string("summary-nested"), "title": .string("Native child"),
                         "href": .string("xmind:#source-a")])
            ])])
        ])
        let root: Object = [
            "id": .string("source-root"), "title": .string("Source"),
            "children": .object([
                "attached": .array([topic("source-a", "A"), topic("source-b", "B"), topic("source-c", "C")]),
                "summary": .array([
                    richChild,
                    .object(["id": .string("summary-bc"), "title": .string("Omitted summary"),
                             "href": .string("xap:" + omittedPath)])
                ])
            ]),
            "boundaries": .array([
                .object(["id": .string("boundary-ab"), "range": .string("(0,1)"),
                         "vendor": .string("kept boundary")]),
                .object(["id": .string("boundary-bc"), "range": .string("(1,2)"),
                         "vendor": .string("omitted boundary")])
            ]),
            "summaries": .array([
                .object(["id": .string("group-ab"), "range": .string("(0,1)"),
                         "topicId": .string("summary-ab"), "vendor": .string("kept record")]),
                .object(["id": .string("group-bc"), "range": .string("(1,2)"),
                         "topicId": .string("summary-bc"), "vendor": .string("omitted record")])
            ])
        ]
        let raw: Object = [
            "id": .string("source-sheet"), "title": .string("Fixture"), "rootTopic": .object(root),
            "__aexusCloneProvenance": vendorProvenance,
            "vendor": .string("sheet metadata does not belong to a selection"),
            "relationships": .array([
                .object(["id": .string("relation-ab"), "end1Id": .string("source-a"),
                         "end2Id": .string("source-b"), "vendor": .string("kept relation")]),
                .object(["id": .string("relation-ac"), "end1Id": .string("source-a"),
                         "end2Id": .string("source-c"), "vendor": .string("omitted relation")])
            ])
        ]
        var reader = XmindJSONReader(resources: [:])
        return try reader.sheet(raw)
    }

    private func origins(_ sheet: Sheet) throws -> ArchiveAnnotationOrigins {
        try XCTUnwrap(ArchiveImportState.annotationOrigins(in: sheet.extras))
    }

    func testCaptureFiltersAnnotationOriginsAndSurvivesPayloadReconstruction() throws {
        let source = try fixture()
        let selected = Array(source.root.children.prefix(2))
        let captured = ArchiveClipboard.capture(topics: selected, from: source)
        XCTAssertEqual(captured.root.children.map(\.id), selected.map(\.id))
        XCTAssertEqual(captured.boundaries.count, 1)
        XCTAssertEqual(captured.summaries.count, 1)
        XCTAssertEqual(captured.relationships.count, 1)
        XCTAssertNil(captured.extras["vendor"])
        XCTAssertNil(captured.extras["__aexusCloneProvenance"])

        let retained = try origins(captured)
        XCTAssertEqual(retained.boundaries.count, 1)
        XCTAssertEqual(retained.summaries.count, 1)
        let origin = try XCTUnwrap(retained.summaries[captured.summaries[0].id])
        XCTAssertEqual(origin.owner, source.root.id)
        XCTAssertEqual(origin.child?["vendor"], childVendor)
        XCTAssertEqual(origin.record["vendor"], .string("kept record"))
        XCTAssertEqual(captured.extras["relationships"]?.list?.first?.dict?["vendor"], .string("kept relation"))

        // The pasteboard serializes the forest once, with sheet extras separate.
        // Rebuilding a different synthetic root must not invalidate origin owners.
        var reconstructed = Sheet(root: Topic(title: "New wrapper", children: captured.root.children))
        reconstructed.boundaries = captured.boundaries
        reconstructed.summaries = captured.summaries
        reconstructed.relationships = captured.relationships
        reconstructed.extras = captured.extras
        let normalized = ArchiveClipboard.capture(topics: reconstructed.root.children, from: reconstructed)
        XCTAssertEqual(try origins(normalized).json, retained.json)
        let available = [keptPath: Data([1, 2, 3]), omittedPath: Data([4, 5, 6])]
        XCTAssertEqual(WorkbookResourceTransfer.referencedResources(in: normalized, from: available),
                       [keptPath: Data([1, 2, 3])])
        XCTAssertEqual(source.root.children.count, 3)
        XCTAssertEqual(source.summaries.count, 2)
    }

    func testMaterializeReidentifiesKnownNativeFieldsAndRetainsOrdinaryText() throws {
        let source = try fixture()
        let capsule = ArchiveClipboard.capture(topics: Array(source.root.children.prefix(2)), from: source)
        let first = ArchiveClipboard.materialize(capsule)
        let second = ArchiveClipboard.materialize(capsule)
        XCTAssertTrue(Set(first.allTopics.map(\.id)).isDisjoint(with: Set(second.allTopics.map(\.id))))
        XCTAssertNotEqual(first.summaries[0].id, second.summaries[0].id)
        XCTAssertNil(first.extras["__aexusCloneProvenance"])
        XCTAssertNil(second.extras["__aexusCloneProvenance"])

        let firstChild = try XCTUnwrap(try origins(first).summaries[first.summaries[0].id]?.child)
        let secondChild = try XCTUnwrap(try origins(second).summaries[second.summaries[0].id]?.child)
        XCTAssertNotEqual(firstChild["id"], secondChild["id"])
        XCTAssertNotEqual(firstChild["style"]?.dict?["id"], .string("summary-style"))
        XCTAssertEqual(firstChild["vendor"], childVendor)
        XCTAssertEqual(firstChild["notes"]?.dict?["plain"]?.dict?["content"], .string("xmind:#source-a remains text"))
        XCTAssertEqual(firstChild["href"], .string("xap:" + keptPath))
        let nested = try XCTUnwrap(firstChild["children"]?.dict?["attached"]?.list?.first?.dict)
        XCTAssertEqual(nested["href"], .string("xmind:#" + first.root.children[0].id.uuidString))
        XCTAssertEqual(try origins(capsule).summaries[capsule.summaries[0].id]?.child?["id"], .string("summary-ab"))
    }

    func testMergeConsumesDestinationBridgeBeforePastedModelsAndKeepsVendorField() throws {
        let source = try fixture()
        var destination = source.duplicated() // deliberately not saved yet
        let previousSummaryIDs = Set(destination.summaries.map(\.id))
        XCTAssertNotNil(destination.extras["__aexusCloneProvenance"])
        let capsule = ArchiveClipboard.materialize(
            ArchiveClipboard.capture(topics: Array(source.root.children.prefix(2)), from: source)
        )
        ArchiveClipboard.mergeNativePayload(from: capsule, into: &destination)
        XCTAssertNil(destination.extras["__aexusCloneProvenance"])
        destination.root.children.append(contentsOf: capsule.root.children)
        destination.relationships.append(contentsOf: capsule.relationships)
        destination.boundaries.append(contentsOf: capsule.boundaries)
        destination.summaries.append(contentsOf: capsule.summaries)
        let expectedIDs = previousSummaryIDs.union(capsule.summaries.map(\.id))

        for _ in 0..<2 {
            var writer = XmindJSONWriter(resources: [keptPath: Data([1, 2, 3]), omittedPath: Data([4, 5, 6])])
            let native = writer.sheet(destination)
            XCTAssertEqual(native["__aexusCloneProvenance"], vendorProvenance)
            XCTAssertEqual(native["vendor"], .string("sheet metadata does not belong to a selection"))
            var reader = XmindJSONReader(resources: writer.resources)
            destination = try reader.sheet(native)
            XCTAssertEqual(Set(destination.summaries.map(\.id)), expectedIDs)
            XCTAssertEqual(destination.relationships.count, 3)
            XCTAssertEqual(destination.boundaries.count, 3)
            let retained = try origins(destination)
            let incoming = try XCTUnwrap(retained.summaries[capsule.summaries[0].id])
            XCTAssertEqual(incoming.child?["vendor"], childVendor)
            XCTAssertEqual(incoming.record["vendor"], .string("kept record"))
            for id in previousSummaryIDs { XCTAssertNotNil(retained.summaries[id]?.child) }
        }
    }
}
