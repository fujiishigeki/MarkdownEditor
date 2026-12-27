import XCTest
@testable import MarkdownCore

final class MarkdownHighlighterTests: XCTestCase {
    private typealias Style = MarkdownHighlighter.Style

    /// The text of each run with the given style.
    private func pieces(
        _ text: String, _ style: Style
    ) -> [String] {
        let bytes = Array(text.utf8)
        var result: [String] = []
        var current: Range<Int>?
        for run in MarkdownHighlighter.runs(in: text)
        where run.style.contains(style) {
            if let range = current, range.upperBound == run.range.lowerBound {
                current = range.lowerBound..<run.range.upperBound
            } else {
                if let range = current {
                    result.append(
                        String(decoding: bytes[range], as: UTF8.self)
                    )
                }
                current = run.range
            }
        }
        if let range = current {
            result.append(String(decoding: bytes[range], as: UTF8.self))
        }
        return result
    }

    func testHeadings() {
        XCTAssertEqual(pieces("# Title *x*\ntext", .heading), ["# Title *x*"])
        XCTAssertEqual(pieces("# Title", .syntax), ["#"])
        XCTAssertEqual(pieces("#hashtag", .heading), [])
        XCTAssertEqual(pieces("Title\n=====\n", .heading), ["Title"])
        XCTAssertEqual(pieces("Title\n---\n", .heading), ["Title"])
        // After a blank line "---" is a thematic break.
        XCTAssertEqual(pieces("Title\n\n---\n", .heading), [])
        XCTAssertEqual(pieces("Title\n\n---\n", .syntax), ["---"])
    }

    func testEmphasis() {
        let text = "a *em* **strong** ***both*** ~~gone~~ snake_case_name"
        XCTAssertEqual(pieces(text, .emphasis), ["*em*", "***both***"])
        XCTAssertEqual(pieces(text, .strong), ["**strong**", "**both**"])
        XCTAssertEqual(pieces(text, .strikethrough), ["~~gone~~"])
        XCTAssertEqual(pieces("2 * 3 * 4", .emphasis), [])
        XCTAssertEqual(pieces("_a_ and snake_case_", .emphasis), ["_a_"])
    }

    func testCode() {
        XCTAssertEqual(pieces("x `a*b*` y", .code), ["`a*b*`"])
        XCTAssertEqual(pieces("x `a*b*` y", .emphasis), [])
        XCTAssertEqual(pieces("``a ` b``", .code), ["``a ` b``"])
        XCTAssertEqual(pieces("`unclosed", .code), [])
        let fenced = "```swift\nlet *x* = 1\n```\nafter *em*"
        XCTAssertEqual(pieces(fenced, .code), ["let *x* = 1"])
        XCTAssertEqual(pieces(fenced, .syntax), ["```swift", "```", "*", "*"])
        XCTAssertEqual(pieces(fenced, .emphasis), ["*em*"])
    }

    func testFencesRespectQuoteDepth() {
        let literal = "```\n> ```\n# code\n```\n# heading"
        XCTAssertEqual(pieces(literal, .heading), ["# heading"])
        XCTAssertEqual(pieces(literal, .code), ["> ```", "# code"])

        let quoted = "> ```\n> code\n# heading"
        XCTAssertEqual(pieces(quoted, .heading), ["# heading"])
        let nested = "> > ~~~\n> > code\n> # heading"
        XCTAssertEqual(pieces(nested, .heading), ["# heading"])
        let closed = "> ```\n> > ```\n> # code\n> ```\n> # heading"
        XCTAssertEqual(pieces(closed, .heading), ["# heading"])
        XCTAssertEqual(pieces("> ```\n\n# title", .heading), ["# title"])
    }

    func testRepeatedDelimiters() {
        let odd = "*****x*****"
        XCTAssertEqual(pieces(odd, .strong), ["****x****"])
        XCTAssertEqual(pieces(odd, .emphasis), [odd])
        XCTAssertEqual(pieces("****a** b**", .strong), ["****a** b**"])
        XCTAssertEqual(pieces("**a** b **c**", .strong), ["**a**", "**c**"])
        XCTAssertEqual(pieces("- - - x", .syntax), ["-", "-", "-"])
        XCTAssertEqual(pieces("- * * *", .syntax), ["-", "* * *"])
    }

    func testLinksAndHTML() {
        let text = "[a *b*](http://x.y \"t\") ![img](p.png) <https://z.w>"
        XCTAssertEqual(pieces(text, .link), ["a *b*", "img", "<https://z.w>"])
        XCTAssertEqual(pieces(text, .url), ["(http://x.y \"t\")", "(p.png)"])
        XCTAssertEqual(pieces("see www.example.com.", .link),
                       ["www.example.com"])
        XCTAssertEqual(pieces("press <kbd>⌘</kbd>!", .html),
                       ["<kbd>", "</kbd>"])
        XCTAssertEqual(pieces("[ref]: http://x \"t\"", .link), ["[ref]:"])
        XCTAssertEqual(pieces("a < b > c", .html), [])
    }

    func testContainers() {
        let text = "> quote *x*\n- item\n1. one\n- [x] done\n"
        XCTAssertEqual(pieces(text, .quote), ["quote *x*"])
        XCTAssertEqual(pieces(text, .syntax),
                       [">", "*", "*", "-", "1.", "-", "[x]"])
        XCTAssertEqual(pieces("*not a list*", .emphasis), ["*not a list*"])
        XCTAssertEqual(pieces("| a | b |\n|---|:-:|\n", .syntax),
                       ["|---|:-:|"])
    }

    func testRunsUseUTF8OffsetsAndCRLF() {
        let text = "日本 **語**\r\n# 見出し"
        let runs = MarkdownHighlighter.runs(in: text)
        let bytes = Array(text.utf8)
        for run in runs {
            XCTAssertNotNil(
                String(validating: bytes[run.range], as: UTF8.self)
            )
        }
        XCTAssertEqual(pieces(text, .strong), ["**語**"])
        let utf16 = Array(text.utf16)
        for run in runs {
            XCTAssertEqual(
                String(decoding: bytes[run.range], as: UTF8.self),
                String(decoding: utf16[run.utf16Range], as: UTF16.self)
            )
        }
        // "😀" is two UTF-16 units: the code span "`x`" starts at 3.
        let code = MarkdownHighlighter.runs(in: "😀 `x`")
            .filter { $0.style.contains(.code) }
        XCTAssertEqual(code.first?.utf16Range.lowerBound, 3)
        XCTAssertEqual(code.last?.utf16Range.upperBound, 6)
        XCTAssertEqual(pieces(text, .heading), ["# 見出し"])
    }

    func testPathologicalInputsAreFast() {
        let n = 20_000
        let stars = String(repeating: "*", count: n)
        let inputs = [
            String(repeating: "- ", count: n) + "x",
            stars + "a" + stars,
            stars + String(repeating: "a** ", count: n / 2),
            String(repeating: "*a ", count: n),
            String(repeating: "_", count: n),
            String(repeating: "](", count: n),
            String(repeating: "[a](", count: n),
            String(repeating: "<a ", count: n),
            String(repeating: "` ``", count: n),
            String(repeating: "~~a ", count: n),
            String(repeating: "> - ", count: n),
            String(repeating: "http://", count: n),
        ]
        let clock = ContinuousClock()
        for input in inputs {
            let elapsed = clock.measure {
                _ = MarkdownHighlighter.runs(in: input)
            }
            XCTAssertLessThan(
                elapsed, .seconds(2), "slow: \(input.prefix(8))…"
            )
        }
    }
}
