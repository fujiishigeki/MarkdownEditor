import Foundation
import MarkdownCore
import XCTest

/// AST-level tests. HTML-level conformance is covered exhaustively by
/// `SpecConformanceTests`.
final class MarkdownParserTests: XCTestCase {
    func testATXAndSetextHeadings() {
        let blocks = MarkdownParser.parse(
            "# Title #\n\nSection\n-------\n\nTop\n==="
        )
        XCTAssertEqual(blocks, [
            .heading(level: 1, [.text("Title")]),
            .heading(level: 2, [.text("Section")]),
            .heading(level: 1, [.text("Top")]),
        ])
    }

    func testNestedEmphasisAndStrikethrough() {
        let blocks = MarkdownParser.parse("**bold *both*** ~~gone~~")
        XCTAssertEqual(blocks, [.paragraph([
            .strong([.text("bold "), .emphasis([.text("both")])]),
            .text(" "),
            .strikethrough([.text("gone")]),
        ])])
    }

    func testStrikethroughIsAnExtension() {
        let blocks = MarkdownParser.parse("~~a~~", options: .commonMark)
        XCTAssertEqual(blocks, [.paragraph([.text("~~a~~")])])
    }

    func testSnakeCaseIsNotEmphasis() {
        XCTAssertEqual(
            MarkdownParser.parse("snake_case_name"),
            [.paragraph([.text("snake_case_name")])]
        )
    }

    func testLinksImagesAndReferences() {
        let blocks = MarkdownParser.parse("""
            [Apple][1] and ![logo](img/logo.png "Logo")

            [1]: https://www.apple.com
            """)
        XCTAssertEqual(blocks, [.paragraph([
            .link(
                destination: "https://www.apple.com", title: nil,
                [.text("Apple")]
            ),
            .text(" and "),
            .image(
                source: "img/logo.png", title: "Logo",
                alt: [.text("logo")]
            ),
        ])])
    }

    func testNestedListsAndBlockQuote() {
        let blocks = MarkdownParser.parse("""
            > - one
            >   1. nested
            > - two
            """)
        let nested = MarkdownList(
            kind: .ordered(start: 1), isTight: true,
            items: [MarkdownListItem(blocks: [.paragraph([.text("nested")])])]
        )
        XCTAssertEqual(blocks, [.blockQuote([.list(MarkdownList(
            kind: .bullet, isTight: true,
            items: [
                MarkdownListItem(blocks: [
                    .paragraph([.text("one")]), .list(nested),
                ]),
                MarkdownListItem(blocks: [.paragraph([.text("two")])]),
            ]
        ))])])
    }

    func testLooseList() {
        guard case let .list(list)? = MarkdownParser.parse(
            "- a\n\n- b"
        ).first else {
            return XCTFail("Expected a list")
        }
        XCTAssertFalse(list.isTight)
    }

    func testTaskList() {
        guard case let .list(list)? = MarkdownParser.parse(
            "- [ ] todo\n- [x] done\n- plain"
        ).first else {
            return XCTFail("Expected a list")
        }
        XCTAssertEqual(list.items.map(\.isChecked), [false, true, nil])
        XCTAssertEqual(list.items[1].blocks, [.paragraph([.text("done")])])
    }

    func testTable() {
        let blocks = MarkdownParser.parse(
            "| Name | Count |\n| :-- | --: |\n| `a\\|b` | 1 |\n| B |"
        )
        XCTAssertEqual(blocks, [.table(MarkdownTable(
            alignments: [.left, .right],
            header: [[.text("Name")], [.text("Count")]],
            rows: [
                [[.code("a|b")], [.text("1")]],
                [[.text("B")]],
            ]
        ))])
    }

    func testSparseTableStoresOnlyExplicitCells() {
        let header = String(repeating: "|h", count: 400)
        let separator = String(repeating: "|---", count: 400)
        let body = String(repeating: "x\n", count: 400)
        let input = header + "|\n" + separator + "|\n" + body
        guard case let .table(table)? = MarkdownParser.parse(input).first
        else { return XCTFail("Expected a table") }
        XCTAssertEqual(table.rows.count, 400)
        XCTAssertTrue(table.rows.allSatisfy { $0.count == 1 })
    }

    func testImplicitCellsKeepColumnAlignment() {
        let html = MarkdownParser.html("| A | B |\n| --- | --: |\n| x |")
        XCTAssertTrue(html.contains("<td>x</td>\n<td align=\"right\"></td>"))
    }

    func testCodeBlocks() {
        let blocks = MarkdownParser.parse(
            "```swift\nlet x = 1\n```\n\n    indented\n"
        )
        XCTAssertEqual(blocks, [
            .codeBlock(info: "swift", code: "let x = 1\n"),
            .codeBlock(info: nil, code: "indented\n"),
        ])
    }

    func testHTMLBlockAndInlineHTML() {
        let blocks = MarkdownParser.parse(
            "<div align=\"center\">\nhi\n</div>\n\nPress <kbd>⌘S</kbd>."
        )
        XCTAssertEqual(blocks, [
            .htmlBlock("<div align=\"center\">\nhi\n</div>"),
            .paragraph([
                .text("Press "), .html("<kbd>"), .text("⌘S"),
                .html("</kbd>"), .text("."),
            ]),
        ])
    }

    func testExtendedAutolinks() {
        let blocks = MarkdownParser.parse(
            "Visit www.example.com/a. or mail a.b@example.org."
        )
        XCTAssertEqual(blocks, [.paragraph([
            .text("Visit "),
            .link(
                destination: "http://www.example.com/a", title: nil,
                [.text("www.example.com/a")]
            ),
            .text(". or mail "),
            .link(
                destination: "mailto:a.b@example.org", title: nil,
                [.text("a.b@example.org")]
            ),
            .text("."),
        ])])
    }

    func testHardAndSoftBreaks() {
        XCTAssertEqual(
            MarkdownParser.parse("a  \nb\\\nc\nd"),
            [.paragraph([
                .text("a"), .hardBreak, .text("b"), .hardBreak,
                .text("c"), .softBreak, .text("d"),
            ])]
        )
    }

    func testUnclosedMarkersStayLiteral() {
        XCTAssertEqual(
            MarkdownParser.parse("This is **not closed"),
            [.paragraph([.text("This is **not closed")])]
        )
    }

    func testEntitiesAndEscapes() {
        XCTAssertEqual(
            MarkdownParser.parse("&copy; &#35; \\*x\\*"),
            [.paragraph([.text("© # *x*")])]
        )
    }

    func testCRLFLineEndings() {
        XCTAssertEqual(
            MarkdownParser.parse("# A\r\n\r\nb\r\nc"),
            [
                .heading(level: 1, [.text("A")]),
                .paragraph([.text("b"), .softBreak, .text("c")]),
            ]
        )
    }

    /// Pathological inputs (after cmark's test suite) must neither crash
    /// (deep recursion / long node chains) nor take quadratic time.
    func testPathologicalInputsAreFast() {
        func r(_ s: String, _ n: Int) -> String {
            String(repeating: s, count: n)
        }
        let n = 20_000
        let inputs = [
            r("*a **a ", n) + "b" + r(" a** a*", n),
            r("a_ ", n), r("_a ", n), r("a]", n), r("[a", n),
            r("*a_ ", n), r("[ (](", n), r("![[]()", n),
            r("[", n) + "a" + r("]", n), r("> ", n) + "a",
            r("[a](<b", n), r("[a](b", n), "</" + r("<!--", n),
            r("a <?", n), r("a <![CDATA[", n), r("a <!A", n),
            r("<a b=\"", n), r("~~a ", n), r("www.a.com/(( ", n),
            r("word *x* `y` [z](u) \n", n),
            (1..<1500).map { "e" + r("`", $0) }.joined(),
            (0..<1000).map { r("  ", $0) + "* a" }
                .joined(separator: "\n"),
        ]
        // Each input takes well under 0.1 s in a release build; the
        // generous bound keeps debug builds (~10x slower) from flaking
        // while still catching quadratic behavior.
        let start = Date()
        for input in inputs {
            _ = MarkdownParser.html(input)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 15)
    }
}
