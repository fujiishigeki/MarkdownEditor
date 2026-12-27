import Foundation
import MarkdownCore
import XCTest

@MainActor
final class MarkdownDocumentTests: XCTestCase {
    func testStartsWithCleanSample() {
        let document = MarkdownDocument()
        XCTAssertFalse(document.isDirty)
        XCTAssertEqual(document.title, "Untitled.md")
        XCTAssertGreaterThan(document.characterCount, 0)
    }

    func testNormalizationChangeIsAnEdit() {
        let document = MarkdownDocument(text: "が")
        let original = document.snapshot
        document.text = "か\u{3099}"
        XCTAssertNotEqual(document.snapshot, original)
        XCTAssertTrue(document.isDirty)
        document.text = original.text
        XCTAssertFalse(document.isDirty)
    }

    func testEditingMarksDirtyAndNewDocumentClears() {
        let document = MarkdownDocument()
        document.text += " edit"
        XCTAssertTrue(document.isDirty)

        document.newDocument()
        XCTAssertFalse(document.isDirty)
        XCTAssertEqual(document.text, "")
        XCTAssertEqual(document.title, "Untitled.md")
    }

    func testSaveThenOpenRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "MarkdownDocumentTests-\(UUID().uuidString).md"
            )
        defer { try? FileManager.default.removeItem(at: url) }

        let document = MarkdownDocument()
        document.text = "# Saved\n\nHello"
        try document.save(to: url)
        XCTAssertFalse(document.isDirty)
        XCTAssertEqual(document.title, url.lastPathComponent)

        let reopened = MarkdownDocument()
        try reopened.open(from: url)
        XCTAssertEqual(reopened.text, "# Saved\n\nHello")
        XCTAssertFalse(reopened.isDirty)
    }

    func testSaveWithoutFileReturnsFalse() throws {
        let document = MarkdownDocument()
        XCTAssertFalse(try document.save())
    }

    func testExternalEditRequiresExplicitOverwrite() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let first = MarkdownDocument(text: "abc")
        try first.save(to: url)
        let second = MarkdownDocument()
        try second.open(from: url)
        first.text = "xyz"
        try first.save()
        second.text = "local"
        XCTAssertThrowsError(try second.save()) {
            XCTAssertEqual($0 as? MarkdownDocument.SaveError, .conflict)
        }
        XCTAssertTrue(second.isDirty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "xyz")
        XCTAssertTrue(try second.save(overwrite: true))
        XCTAssertFalse(second.isDirty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "local")
    }

    func testDeletedFileCanBeSavedElsewhere() throws {
        let manager = FileManager.default
        let url = manager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let copy = url.appendingPathExtension("md")
        defer {
            try? manager.removeItem(at: url)
            try? manager.removeItem(at: copy)
        }
        let document = MarkdownDocument(text: "original")
        try document.save(to: url)
        try manager.removeItem(at: url)
        document.text = "new"
        XCTAssertThrowsError(try document.save()) {
            XCTAssertEqual($0 as? MarkdownDocument.SaveError, .conflict)
        }
        XCTAssertFalse(manager.fileExists(atPath: url.path))
        try document.save(to: copy)
        XCTAssertEqual(document.fileURL, copy)
        XCTAssertFalse(document.isDirty)
    }

    func testFileIdentityIncludesLinks() throws {
        let manager = FileManager.default
        let url = manager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let link = url.appendingPathExtension("link")
        defer {
            try? manager.removeItem(at: link)
            try? manager.removeItem(at: url)
        }
        let document = MarkdownDocument(text: "abc")
        try document.save(to: url)
        XCTAssertFalse(document.represents(link))
        try manager.linkItem(at: url, to: link)
        XCTAssertTrue(document.represents(link))
        try manager.removeItem(at: link)
        try manager.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertTrue(document.represents(link))
    }

    func testCounts() {
        let document = MarkdownDocument()
        document.text = "one two\nthree"
        XCTAssertEqual(document.wordCount, 3)
        XCTAssertEqual(document.characterCount, "one two\nthree".count)
        XCTAssertEqual(document.lineCount, 2)
    }

    func testLineCountIgnoresFinalLineBreak() {
        let document = MarkdownDocument(text: "")
        let cases: [(String, Int)] = [
            ("", 0), ("a", 1), ("a\n", 1), ("a\nb", 2), ("a\nb\n", 2),
            ("\n", 1), ("a\n\n", 2), ("a\r\nb\r\n", 2),
        ]
        for (text, expected) in cases {
            document.text = text
            XCTAssertEqual(document.lineCount, expected, text.debugDescription)
        }
    }

    func testDidSaveRecordsWithoutWriting() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("not-written-\(UUID().uuidString).md")
        let document = MarkdownDocument(text: "")
        document.text = "snapshot"
        document.didSave("snapshot", to: url)
        XCTAssertFalse(document.isDirty)
        XCTAssertEqual(document.fileURL, url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        document.didSave("older", to: url)
        XCTAssertTrue(document.isDirty)
    }
}

final class TextPositionTests: XCTestCase {
    func testLineAndColumn() {
        let text = "ab\r\ncdé\nf"
        func position(_ offset: Int) -> TextPosition? {
            TextPosition(
                of: text.index(text.startIndex, offsetBy: offset), in: text
            )
        }
        XCTAssertEqual(position(0), TextPosition(line: 1, column: 1))
        XCTAssertEqual(position(2), TextPosition(line: 1, column: 3))
        // "\r\n" is one Character, so offset 3 is the start of line 2.
        XCTAssertEqual(position(3), TextPosition(line: 2, column: 1))
        XCTAssertEqual(position(6), TextPosition(line: 2, column: 4))
        XCTAssertEqual(position(8), TextPosition(line: 3, column: 2))
    }

    func testStaleIndexPastEndIsRejected() {
        let long = "hello world"
        let index = long.index(long.startIndex, offsetBy: 8)
        XCTAssertNil(TextPosition(of: index, in: "short"))
    }
}
