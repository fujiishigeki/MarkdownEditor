import Foundation
import XCTest

/// Checks the app's `Localizable.strings` tables (read from the source
/// tree, as the test target does not link the executable).
final class LocalizationTests: XCTestCase {
    private let appSources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/MarkdownEditor")

    private func table(_ language: String) throws -> [String: String] {
        let url = appSources.appendingPathComponent(
            "Resources/\(language).lproj/Localizable.strings"
        )
        return try PropertyListDecoder().decode(
            [String: String].self, from: Data(contentsOf: url)
        )
    }

    func testEnglishAndJapaneseHaveTheSameKeys() throws {
        let english = try table("en")
        let japanese = try table("ja")
        XCTAssertFalse(english.isEmpty)
        XCTAssertEqual(
            Set(english.keys).symmetricDifference(japanese.keys), []
        )
        for (key, value) in english {
            XCTAssertEqual(key, value, "English values must equal keys")
        }
    }

    func testFormatSpecifiersMatch() throws {
        let japanese = try table("ja")
        let specifier = /%(?:lld|@|d)/
        for (key, value) in japanese {
            let expected = key.matches(of: specifier).map { String($0.0) }
            let actual = value.matches(of: specifier).map { String($0.0) }
            XCTAssertEqual(expected, actual, key)
        }
    }

    /// Every literal key passed to `Localization.text` / `.format` in the
    /// app sources must be in the table.
    func testSourceKeysAreTranslated() throws {
        let english = try table("en")
        let files = try XCTUnwrap(
            FileManager.default.enumerator(
                at: appSources, includingPropertiesForKeys: nil
            )
        ).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let call = /Localization\.(?:text|format)\(\s*"((?:[^"\\]|\\.)*)"/
        var keys: Set<String> = []
        for file in files {
            // Join literals split with `+` across lines.
            let source = try String(contentsOf: file, encoding: .utf8)
                .replacing(/"\s*\+\s*"/, with: "")
            for match in source.matches(of: call) {
                keys.insert(String(match.1))
            }
        }
        XCTAssertGreaterThan(keys.count, 20)
        for key in keys.sorted() {
            XCTAssertNotNil(english[key], "Missing translation: \(key)")
        }
    }
}
