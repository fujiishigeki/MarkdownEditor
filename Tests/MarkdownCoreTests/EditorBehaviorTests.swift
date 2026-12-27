import Foundation
import MarkdownCore
import XCTest

final class EditorBehaviorTests: XCTestCase {
    @MainActor
    func testBOMRoundTripAndExternalRemoval() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let bom = Data([0xef, 0xbb, 0xbf])
        try (bom + Data("# 日本語".utf8)).write(to: url)
        let doc = MarkdownDocument()
        try doc.open(from: url)
        XCTAssertEqual(doc.text, "# 日本語")
        XCTAssertTrue(doc.hasUTF8BOM)
        doc.text += "!"
        try doc.save()
        try doc.save()
        let expected = bom + Data(doc.text.utf8)
        XCTAssertEqual(try Data(contentsOf: url), expected)
        XCTAssertEqual(doc.contents.data, expected)
        try Data(doc.text.utf8).write(to: url)
        XCTAssertThrowsError(try doc.save()) {
            XCTAssertEqual($0 as? MarkdownDocument.SaveError, .conflict)
        }
        doc.newDocument()
        XCTAssertFalse(doc.hasUTF8BOM)
        XCTAssertTrue(doc.contents.data.isEmpty)
    }

    func testDecodeOnlyOneBOM() throws {
        let bom = Data([0xef, 0xbb, 0xbf])
        let file = try MarkdownFileContents(data: bom + bom)
        XCTAssertEqual(file.text, "\u{feff}")
        XCTAssertEqual(file.data, bom + bom)
        XCTAssertThrowsError(try MarkdownFileContents(data: Data([0xff])))
    }

    @MainActor
    func testSavingHardLinkRequiresConsentAndKeepsInode() throws {
        let manager = FileManager.default
        let url = manager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let other = url.appendingPathExtension("link")
        defer {
            try? manager.removeItem(at: other)
            try? manager.removeItem(at: url)
        }
        let doc = MarkdownDocument(text: "long original")
        try doc.save(to: url)
        try manager.linkItem(at: url, to: other)
        doc.text = "new"
        XCTAssertThrowsError(try doc.save()) {
            XCTAssertEqual($0 as? MarkdownDocument.SaveError, .multipleLinks)
        }
        XCTAssertTrue(doc.isDirty)
        try doc.save(preserveLinks: true)
        XCTAssertTrue(doc.represents(other))
        XCTAssertEqual(try Data(contentsOf: other), Data("new".utf8))
        doc.text = "second"
        try doc.save()
        XCTAssertEqual(try Data(contentsOf: other), Data("second".utf8))
        XCTAssertTrue(doc.represents(other))
        try Data("external".utf8).write(to: other)
        XCTAssertThrowsError(try doc.save()) {
            XCTAssertEqual($0 as? MarkdownDocument.SaveError, .conflict)
        }
    }

    @MainActor
    func testLinkApprovalExpiresOnReopenOrLinkChange() throws {
        let manager = FileManager.default
        let url = manager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let other = url.appendingPathExtension("link")
        let third = url.appendingPathExtension("third")
        defer {
            for item in [url, other, third] {
                try? manager.removeItem(at: item)
            }
        }
        let doc = MarkdownDocument(text: "first")
        try doc.save(to: url)
        try manager.linkItem(at: url, to: other)
        try doc.save(preserveLinks: true)
        try doc.open(from: url)
        XCTAssertThrowsError(try doc.save()) {
            XCTAssertEqual($0 as? MarkdownDocument.SaveError, .multipleLinks)
        }
        try doc.save(preserveLinks: true)
        try manager.linkItem(at: url, to: third)
        XCTAssertThrowsError(try doc.save()) {
            XCTAssertEqual($0 as? MarkdownDocument.SaveError, .multipleLinks)
        }
    }

    func testPreviewPointSize() {
        let retina = PreviewPolicy.pointSize(
            width: 200, height: 100, dpiX: 144, dpiY: 144
        )
        XCTAssertEqual(retina, CGSize(width: 100, height: 50))
        for dpi: Double? in [nil, 0, -1, .nan, .infinity] {
            let size = PreviewPolicy.pointSize(
                width: 200, height: 100, dpiX: dpi, dpiY: 144
            )
            XCTAssertEqual(size, CGSize(width: 200, height: 50))
        }
    }

    func testMetricsMatchGraphemePositions() throws {
        let text = String(repeating: "😀か\u{3099} ", count: 500)
            + "\r\nA\nB\u{2028}"
        let metrics = try TextMetrics(text)
        XCTAssertEqual(metrics.words, 502)
        XCTAssertEqual(metrics.characters, text.count)
        XCTAssertEqual(metrics.lines, 3)
        let offset = text.utf16.count
        let (position, count) = metrics.selection(0..<offset)
        XCTAssertEqual(position, TextPosition(line: 1, column: 1))
        XCTAssertEqual(count, text.count)
        for i in [0, 255, 256, 257, 1450, 1501, text.count] {
            let prefix = text.prefix(i)
            let start = prefix.utf16.count
            let (caret, selected) = metrics.selection(start..<offset)
            XCTAssertEqual(caret, TextPosition(after: prefix))
            XCTAssertEqual(selected, text.count - i)
        }
        XCTAssertEqual(try TextMetrics("").lines, 0)
        XCTAssertEqual(try TextMetrics("one\ntwo").lines, 2)
    }

    func testLinkAndImagePolicy() throws {
        for scheme in ["http", "https", "HTTPS"] {
            let url = try XCTUnwrap(URL(string: "\(scheme)://example.org"))
            XCTAssertEqual(PreviewPolicy.action(for: url), .open)
            XCTAssertFalse(PreviewPolicy.permitsImage(url, remote: false))
            XCTAssertTrue(PreviewPolicy.permitsImage(url, remote: true))
        }
        let mail = try XCTUnwrap(URL(string: "mailto:user@example.org"))
        XCTAssertEqual(PreviewPolicy.action(for: mail), .open)
        XCTAssertFalse(PreviewPolicy.permitsImage(mail, remote: true))
        let file = URL(fileURLWithPath: "/tmp/document.md")
        let link = try XCTUnwrap(URL(string: "run.command", relativeTo: file))
        XCTAssertEqual(PreviewPolicy.action(for: link.absoluteURL), .reveal)
        for value in ["custom:test", "file://server/image", "data:,abc"] {
            let url = try XCTUnwrap(URL(string: value))
            XCTAssertEqual(PreviewPolicy.action(for: url), .block)
            XCTAssertFalse(PreviewPolicy.permitsImage(url, remote: true))
        }
    }

    func testImageDimensions() {
        XCTAssertTrue(PreviewPolicy.permitsSize(width: 4000, height: 4000))
        XCTAssertFalse(PreviewPolicy.permitsSize(width: 4001, height: 4000))
        XCTAssertFalse(PreviewPolicy.permitsSize(width: 1, height: 0))
        XCTAssertFalse(PreviewPolicy.permitsSize(width: .max, height: 2))
    }
}
