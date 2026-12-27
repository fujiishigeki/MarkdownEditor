import MarkdownCore
import XCTest

final class HTMLTextTests: XCTestCase {
    func testParsesOpenTagWithAttributes() {
        let tag = HTMLTag("<IMG src=\"a.png\" alt='A &amp; B' width=10 />")
        XCTAssertEqual(tag?.name, "img")
        XCTAssertEqual(tag?.isClosing, false)
        XCTAssertEqual(tag?.isSelfClosing, true)
        XCTAssertEqual(tag?.attributes, [
            "src": "a.png", "alt": "A & B", "width": "10",
        ])
    }

    func testParsesClosingTag() {
        let tag = HTMLTag("</kbd >")
        XCTAssertEqual(tag?.name, "kbd")
        XCTAssertEqual(tag?.isClosing, true)
    }

    func testRejectsNonTags() {
        XCTAssertNil(HTMLTag("<!-- comment -->"))
        XCTAssertNil(HTMLTag("<b>text</b>"))
    }

    func testBlockTokenization() {
        let inlines = HTMLText.inlines(fromBlock: """
            <p align="center">
              <b>Hello</b> &amp;
              <!-- hidden -->
              world
            </p>
            <script>alert(1)</script>
            """)
        XCTAssertEqual(inlines, [
            .html("<p align=\"center\">"), .text(" "),
            .html("<b>"), .text("Hello"), .html("</b>"),
            .text(" & world "),
            .html("</p>"), .text(" "),
        ])
    }

    func testPreservesWhitespaceInPre() {
        XCTAssertEqual(
            HTMLText.inlines(fromBlock: "<pre>a\n  b</pre>"),
            [.html("<pre>"), .text("a\n  b"), .html("</pre>")]
        )
    }
}
