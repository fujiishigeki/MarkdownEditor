/// Hand-rolled Markdown parser implementing CommonMark 0.31.2, plus the
/// GitHub Flavored Markdown extensions (tables, strikethrough, task list
/// items and extended autolinks), each switchable via `Options`.
///
/// Parsing follows the spec's two-phase strategy: `BlockParser` builds
/// the block structure line by line (collecting link reference
/// definitions), then `InlineParser` parses the text of each paragraph,
/// heading and table cell. No SwiftUI types are involved.
public enum MarkdownParser {
    public struct Options: OptionSet, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let tables = Options(rawValue: 1 << 0)
        public static let strikethrough = Options(rawValue: 1 << 1)
        public static let taskLists = Options(rawValue: 1 << 2)
        public static let autolinks = Options(rawValue: 1 << 3)

        /// Strict CommonMark: no extensions.
        public static let commonMark: Options = []
        /// GitHub Flavored Markdown: all extensions.
        public static let gfm: Options = [
            .tables, .strikethrough, .taskLists, .autolinks,
        ]
    }

    public static func parse(
        _ markdown: String, options: Options = .gfm
    ) -> [MarkdownBlock] {
        var blockParser = BlockParser(options: options)
        let document = blockParser.parse(markdown)
        let inlineParser = InlineParser(
            references: blockParser.references, options: options
        )
        return convert(document.children, inlineParser, options)
    }

    /// Parses and renders to HTML in one step.
    public static func html(
        _ markdown: String, options: Options = .gfm
    ) -> String {
        MarkdownHTMLRenderer.render(parse(markdown, options: options))
    }

    private static func convert(
        _ nodes: [BlockNode], _ inline: InlineParser, _ options: Options
    ) -> [MarkdownBlock] {
        nodes.map { node in
            switch node.kind {
            case .document, .item:
                // Items are converted by their list; documents never nest.
                return .blockQuote(convert(node.children, inline, options))
            case .paragraph:
                return .paragraph(inline.parse(node.content))
            case .heading:
                return .heading(
                    level: node.level, inline.parse(node.content)
                )
            case .thematicBreak:
                return .thematicBreak
            case .codeBlock:
                return .codeBlock(
                    info: node.isFenced ? node.info : nil,
                    code: node.literal
                )
            case .htmlBlock:
                return .htmlBlock(node.literal)
            case .blockQuote:
                return .blockQuote(convert(node.children, inline, options))
            case .list:
                let items = node.children.map { item in
                    convertItem(item, inline, options)
                }
                return .list(MarkdownList(
                    kind: node.listData.isOrdered
                        ? .ordered(start: node.listData.start) : .bullet,
                    isTight: node.isTight,
                    items: items
                ))
            case .table:
                return .table(MarkdownTable(
                    alignments: node.tableAlignments,
                    header: node.tableHeader.map(inline.parse),
                    rows: node.tableRows.map { $0.map(inline.parse) }
                ))
            }
        }
    }

    private static func convertItem(
        _ item: BlockNode, _ inline: InlineParser, _ options: Options
    ) -> MarkdownListItem {
        var isChecked: Bool?
        if options.contains(.taskLists),
           let first = item.children.first, first.kind == .paragraph,
           let (checked, length) = taskMarker(first.content) {
            isChecked = checked
            first.content.removeFirst(length)
            if first.content.allSatisfy({ $0.isSpaceOrTab || $0 == "\n" }) {
                first.remove()
            }
        }
        return MarkdownListItem(
            blocks: convert(item.children, inline, options),
            isChecked: isChecked
        )
    }

    /// `[ ]`, `[x]` or `[X]` followed by whitespace.
    private static func taskMarker(_ content: Scalars) -> (Bool, Int)? {
        guard content.count >= 4, content[0] == "[", content[2] == "]",
              content[3].isSpaceOrTab || content[3] == "\n"
        else { return nil }
        let checked: Bool
        switch content[1] {
        case " ", "\t": checked = false
        case "x", "X": checked = true
        default: return nil
        }
        var length = 4
        while length < content.count, content[length].isSpaceOrTab {
            length += 1
        }
        return (checked, length)
    }
}
