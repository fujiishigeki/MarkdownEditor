/// A caret position as an editor's status bar shows it.
public struct TextPosition: Equatable, Sendable {
    /// 1-based line number.
    public var line: Int
    /// 1-based column, counted in characters (grapheme clusters).
    public var column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }

    /// The position of `index` in `text`, or `nil` if the index is past
    /// the end (e.g. a stale selection from before an edit).
    public init?(of index: String.Index, in text: String) {
        guard index <= text.endIndex else { return nil }
        self.init(after: text[..<index])
    }

    /// The position just after `prefix`, the text before the caret.
    public init(after prefix: some Sequence<Character>) {
        var line = 1
        var column = 1
        for character in prefix {
            if character.isNewline {
                line += 1
                column = 1
            } else {
                column += 1
            }
        }
        self.init(line: line, column: column)
    }
}
