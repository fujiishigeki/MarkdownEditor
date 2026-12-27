import Foundation
import Observation

/// Observable state for the document being edited.
///
/// Lives in `MarkdownCore` (no SwiftUI dependency) so opening, saving and
/// dirty-tracking can be unit-tested. The app binds `text` to its editor.
@MainActor
@Observable
public final class MarkdownDocument {
    /// Observation and preview updates must see normalization changes.
    public struct Snapshot: Equatable, Sendable {
        public let text: String

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    public private(set) var snapshot: Snapshot
    public var text: String {
        get { snapshot.text }
        set { snapshot = Snapshot(text: newValue) }
    }
    public private(set) var fileURL: URL?
    private var saved: Snapshot

    /// A clean, untitled document (the sample text by default).
    public init(text: String = SampleMarkdown.text) {
        let initial = Snapshot(text: text)
        snapshot = initial
        saved = initial
        self.fileURL = nil
    }

    public var isDirty: Bool { snapshot != saved }

    public var title: String {
        fileURL?.lastPathComponent ?? "Untitled.md"
    }

    public var characterCount: Int { text.count }

    /// Lines as an editor shows them: a final line break ends the last
    /// line rather than starting a new one (like `wc -l` plus an
    /// unterminated last line). `\r\n` counts as one break.
    public var lineCount: Int {
        var count = 0
        var lineHasContent = false
        for character in text {
            if character.isNewline {
                count += 1
                lineHasContent = false
            } else {
                lineHasContent = true
            }
        }
        return lineHasContent ? count + 1 : count
    }

    public var wordCount: Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    public func newDocument() {
        text = ""
        saved = snapshot
        fileURL = nil
    }

    public func open(from url: URL) throws {
        let content = try String(contentsOf: url, encoding: .utf8)
        text = content
        saved = snapshot
        fileURL = url
    }

    @discardableResult
    public func save() throws -> Bool {
        guard let fileURL else { return false }
        try save(to: fileURL)
        return true
    }

    public func save(to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        didSave(text, to: url)
    }

    /// Records that `savedText` was written to `url` by someone else
    /// (e.g. a save panel), without writing the file again. Edits made
    /// since that snapshot stay dirty.
    public func didSave(_ savedText: String, to url: URL) {
        fileURL = url
        saved = Snapshot(text: savedText)
    }
}
