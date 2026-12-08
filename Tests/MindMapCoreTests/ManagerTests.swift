import XCTest
@testable import MindMapCore
final class ManagerTests: XCTestCase {
    func testMoveAndCycle() { var s=Sheet(root:Topic(title:"Root",children:[Topic(title:"A",children:[Topic(title:"B")]),Topic(title:"C")]));let a=s.root.children[0].id,b=s.root.children[0].children[0].id,c=s.root.children[1].id;XCTAssertFalse(s.move(a,to:b));XCTAssertTrue(s.move(b,to:c));XCTAssertEqual(s.find(c)?.children.first?.id,b);XCTAssertEqual(s.allTopics.count,4) }
    func testCodable() throws {let b=Workbook.sample();XCTAssertEqual(try JSONDecoder().decode(Workbook.self,from:JSONEncoder().encode(b)),b)}
}
