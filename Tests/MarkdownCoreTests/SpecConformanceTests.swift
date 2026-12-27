import Foundation
import MarkdownCore
import XCTest

/// Runs every example of the CommonMark 0.31.2 spec (strict mode) and the
/// GFM extension examples (GFM mode) through the parser + HTML renderer.
final class SpecConformanceTests: XCTestCase {
    private struct Example: Decodable {
        let markdown: String
        let html: String
        let section: String
        let example: Int?
        let line: Int?
    }

    private func load(_ name: String) throws -> [Example] {
        let url = try XCTUnwrap(
            Bundle.module.url(
                forResource: name, withExtension: "json",
                subdirectory: "Resources"
            )
        )
        return try JSONDecoder().decode(
            [Example].self, from: Data(contentsOf: url)
        )
    }

    private func check(
        _ examples: [Example], options: MarkdownParser.Options
    ) {
        var failures: [String] = []
        for example in examples {
            let actual = MarkdownParser.html(
                example.markdown, options: options
            )
            if actual != example.html {
                let id = example.example.map { "#\($0)" }
                    ?? "line \(example.line ?? 0)"
                failures.append(
                    "\(id) [\(example.section)]\n"
                        + "  markdown: \(example.markdown.debugDescription)\n"
                        + "  expected: \(example.html.debugDescription)\n"
                        + "  actual:   \(actual.debugDescription)"
                )
            }
        }
        XCTAssertTrue(
            failures.isEmpty,
            "\(failures.count) of \(examples.count) examples failed:\n"
                + failures.joined(separator: "\n")
        )
    }

    func testCommonMarkSpec() throws {
        let examples = try load("commonmark-spec-0.31.2")
        XCTAssertEqual(examples.count, 652)
        check(examples, options: .commonMark)
    }

    func testGFMExtensions() throws {
        let examples = try load("gfm-extensions")
        XCTAssertFalse(examples.isEmpty)
        check(examples, options: .gfm)
    }
}
