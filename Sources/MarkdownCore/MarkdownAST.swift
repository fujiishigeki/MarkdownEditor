import Foundation

/// A parsed Markdown block. Container blocks (block quotes and list
/// items) nest other blocks, as in CommonMark.
public indirect enum MarkdownBlock: Equatable, Sendable {
    case paragraph([MarkdownInline])
    case heading(level: Int, [MarkdownInline])
    case thematicBreak
    /// `info` is `nil` for an indented code block and the (possibly
    /// empty) info string for a fenced one.
    case codeBlock(info: String?, code: String)
    /// Raw HTML, kept verbatim.
    case htmlBlock(String)
    case blockQuote([MarkdownBlock])
    case list(MarkdownList)
    /// GFM table extension.
    case table(MarkdownTable)
}

public struct MarkdownList: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case bullet
        case ordered(start: Int)
    }

    public var kind: Kind
    /// Tight lists render their paragraphs without spacing.
    public var isTight: Bool
    public var items: [MarkdownListItem]

    public init(kind: Kind, isTight: Bool, items: [MarkdownListItem]) {
        self.kind = kind
        self.isTight = isTight
        self.items = items
    }
}

public struct MarkdownListItem: Equatable, Sendable {
    public var blocks: [MarkdownBlock]
    /// GFM task list item state; `nil` for an ordinary item.
    public var isChecked: Bool?

    public init(blocks: [MarkdownBlock], isChecked: Bool? = nil) {
        self.blocks = blocks
        self.isChecked = isChecked
    }
}

public enum MarkdownTableAlignment: Equatable, Sendable {
    case none
    case left
    case center
    case right
}

public struct MarkdownTable: Equatable, Sendable {
    public var alignments: [MarkdownTableAlignment]
    public var header: [[MarkdownInline]]
    /// Short rows omit implicit trailing empty cells.
    public var rows: [[[MarkdownInline]]]

    public init(
        alignments: [MarkdownTableAlignment],
        header: [[MarkdownInline]],
        rows: [[[MarkdownInline]]]
    ) {
        self.alignments = alignments
        self.header = header
        self.rows = rows
    }
}

/// A parsed inline element.
public indirect enum MarkdownInline: Equatable, Sendable {
    case text(String)
    case softBreak
    case hardBreak
    case code(String)
    /// Raw inline HTML (a tag, comment, etc.), kept verbatim.
    case html(String)
    case emphasis([MarkdownInline])
    case strong([MarkdownInline])
    /// GFM strikethrough extension.
    case strikethrough([MarkdownInline])
    case link(destination: String, title: String?, [MarkdownInline])
    case image(source: String, title: String?, alt: [MarkdownInline])
}

extension MarkdownInline {
    /// The text content with all formatting removed (used for image
    /// alt text).
    public var plainText: String {
        switch self {
        case let .text(text), let .code(text), let .html(text):
            text
        case .softBreak, .hardBreak:
            "\n"
        case let .emphasis(children), let .strong(children),
             let .strikethrough(children), let .link(_, _, children),
             let .image(_, _, children):
            children.plainText
        }
    }
}

extension Array where Element == MarkdownInline {
    public var plainText: String {
        map(\.plainText).joined()
    }
}
