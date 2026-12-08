import XCTest
import AppKit
import MindMapCore

final class TitleWidthRegressionTests: XCTestCase {
    @MainActor
    func testOrdinaryWideLatinTitlesFitTheirNativeCanvasFont() throws {
        for title in ["Gamma", "minimum", "swimming", "www", "mmmmmmm", "WWW", "QUICK", "Width 中文 mm"] {
            for size in [15.0, 22.0, 48.0] {
                for bold in [false, true] {
                    var child = Topic(title: title)
                    child.style.fontSize = size
                    child.style.bold = bold
                    let sheet = Sheet(root: Topic(title: "Root", children: [child]))
                    let frame = try XCTUnwrap(MindLayout.compute(sheet).frames[child.id])
                    let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
                    let nativeWidth = NSAttributedString(string: title, attributes: [.font: font]).size().width
                    XCTAssertGreaterThanOrEqual(frame.width - 30, ceil(nativeWidth),
                        "Native text must fit without ellipsis: \(title), \(size) pt, bold=\(bold)")
                }
            }
        }
    }
}
