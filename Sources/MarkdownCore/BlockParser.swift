/// Mutable block tree built line by line (phase 1 of the CommonMark
/// parsing strategy). Converted to `MarkdownBlock` once complete.
final class BlockNode {
    enum Kind {
        case document, blockQuote, list, item, paragraph, heading
        case thematicBreak, codeBlock, htmlBlock, table
    }

    struct ListData {
        var isOrdered = false
        var bulletChar: Unicode.Scalar = "-"
        var start = 1
        var delimiter: Unicode.Scalar = "."
        var padding = 0
        var markerOffset = 0
    }

    let kind: Kind
    let startLine: Int
    weak var parent: BlockNode?
    var children: [BlockNode] = []
    var isOpen = true
    var lastLineBlank = false

    /// Accumulated lines (each ending in `\n`) for leaf blocks.
    var content: Scalars = []
    var level = 0
    var isFenced = false
    var fenceChar: Unicode.Scalar = "`"
    var fenceLength = 0
    var fenceOffset = 0
    var info = ""
    var literal = ""
    var htmlKind = 0
    var listData = ListData()
    var isTight = true
    var tableAlignments: [MarkdownTableAlignment] = []
    var tableHeader: [Scalars] = []
    var tableRows: [[Scalars]] = []

    init(_ kind: Kind, startLine: Int) {
        self.kind = kind
        self.startLine = startLine
    }

    var acceptsLines: Bool {
        kind == .paragraph || kind == .codeBlock || kind == .htmlBlock
            || kind == .table
    }

    func canContain(_ child: Kind) -> Bool {
        switch kind {
        case .document, .blockQuote, .item: child != .item
        case .list: child == .item
        default: false
        }
    }

    func append(_ child: BlockNode) {
        child.parent = self
        children.append(child)
    }

    func remove() {
        parent?.children.removeAll { $0 === self }
        parent = nil
    }

    func insertAfter(_ sibling: BlockNode) {
        guard let parent,
              let index = parent.children.firstIndex(where: { $0 === self })
        else { return }
        sibling.parent = parent
        parent.children.insert(sibling, at: index + 1)
    }
}

/// Deeper block quotes and list items are not opened (their markers stay
/// text), bounding recursion when converting and rendering the tree.
private let maxBlockNesting = 50

struct BlockParser {
    private enum ContinueResult { case matched, notMatched, done }
    private enum StartResult { case none, container, leaf }

    let options: MarkdownParser.Options
    private(set) var references: [String: LinkReference] = [:]

    private let document = BlockNode(.document, startLine: 0)
    private var tip: BlockNode
    private var oldTip: BlockNode
    private var lastMatchedContainer: BlockNode

    private var line: Scalars = []
    private var lineNumber = 0
    private var offset = 0
    private var column = 0
    private var nextNonspace = 0
    private var nextNonspaceColumn = 0
    private var indent = 0
    private var indented = false
    private var blank = false
    private var partiallyConsumedTab = false
    private var allClosed = true

    init(options: MarkdownParser.Options) {
        self.options = options
        tip = document
        oldTip = document
        lastMatchedContainer = document
    }

    /// Parses the whole document and returns the root of the block tree.
    mutating func parse(_ text: String) -> BlockNode {
        var lines: [Scalars] = []
        var current: Scalars = []
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n":
                if !previousWasCR { lines.append(current) }
                current = []
                previousWasCR = false
            case "\r":
                lines.append(current)
                current = []
                previousWasCR = true
            case "\0":
                current.append("\u{FFFD}")
                previousWasCR = false
            default:
                current.append(scalar)
                previousWasCR = false
            }
        }
        if !current.isEmpty { lines.append(current) }
        for line in lines { incorporate(line) }
        while true {
            let node = tip
            finalize(node)
            if node === document { break }
        }
        return document
    }

    // MARK: - Line processing

    private func peek(_ index: Int) -> Unicode.Scalar? {
        index < line.count ? line[index] : nil
    }

    private mutating func findNextNonspace() {
        var index = offset
        var columns = column
        while index < line.count {
            if line[index] == " " {
                index += 1
                columns += 1
            } else if line[index] == "\t" {
                index += 1
                columns += 4 - columns % 4
            } else {
                break
            }
        }
        blank = index == line.count
        nextNonspace = index
        nextNonspaceColumn = columns
        indent = nextNonspaceColumn - column
        indented = indent >= 4
    }

    private mutating func advanceNextNonspace() {
        offset = nextNonspace
        column = nextNonspaceColumn
        partiallyConsumedTab = false
    }

    private mutating func advanceOffset(_ count: Int, columns: Bool) {
        var count = count
        while count > 0, offset < line.count {
            if line[offset] == "\t" {
                let charsToTab = 4 - column % 4
                if columns {
                    partiallyConsumedTab = charsToTab > count
                    let advance = min(charsToTab, count)
                    column += advance
                    offset += partiallyConsumedTab ? 0 : 1
                    count -= advance
                } else {
                    partiallyConsumedTab = false
                    column += charsToTab
                    offset += 1
                    count -= 1
                }
            } else {
                partiallyConsumedTab = false
                offset += 1
                column += 1
                count -= 1
            }
        }
    }

    private mutating func addLine() {
        if partiallyConsumedTab {
            offset += 1
            let charsToTab = 4 - column % 4
            tip.content.append(
                contentsOf: repeatElement(" ", count: charsToTab)
            )
        }
        if offset < line.count {
            tip.content.append(contentsOf: line[offset...])
        }
        tip.content.append("\n")
    }

    @discardableResult
    private mutating func addChild(_ kind: BlockNode.Kind, offset: Int)
        -> BlockNode
    {
        while !tip.canContain(kind) { finalize(tip) }
        let node = BlockNode(kind, startLine: lineNumber)
        tip.append(node)
        tip = node
        return node
    }

    private mutating func closeUnmatchedBlocks() {
        guard !allClosed else { return }
        while oldTip !== lastMatchedContainer {
            guard let parent = oldTip.parent else { break }
            finalize(oldTip)
            oldTip = parent
        }
        allClosed = true
    }

    private mutating func incorporate(_ newLine: Scalars) {
        line = newLine
        lineNumber += 1
        offset = 0
        column = 0
        blank = false
        partiallyConsumedTab = false
        oldTip = tip

        var container = document
        matching: while let last = container.children.last, last.isOpen {
            container = last
            findNextNonspace()
            switch continueBlock(container) {
            case .matched:
                continue
            case .notMatched:
                container = container.parent ?? document
                break matching
            case .done:
                return
            }
        }

        allClosed = container === oldTip
        lastMatchedContainer = container

        var matchedLeaf = container.kind != .paragraph
            && container.acceptsLines
        while !matchedLeaf {
            findNextNonspace()
            if !indented, !mayStartBlock(peek(nextNonspace)) {
                advanceNextNonspace()
                break
            }
            let result = startBlock(container)
            if result == .none {
                advanceNextNonspace()
                break
            }
            container = tip
            if result == .leaf { matchedLeaf = true }
        }

        // Track blank lines for tight / loose list detection (as cmark).
        if blank, let lastChild = container.children.last {
            lastChild.lastLineBlank = true
        }
        let kind = container.kind
        let lastLineBlank = blank
            && kind != .blockQuote && kind != .heading
            && kind != .thematicBreak
            && !(kind == .codeBlock && container.isFenced)
            && !(kind == .item && container.children.isEmpty
                && container.startLine == lineNumber)
        container.lastLineBlank = lastLineBlank
        var ancestor = container.parent
        while let node = ancestor {
            node.lastLineBlank = false
            ancestor = node.parent
        }

        if !allClosed, !blank, tip.kind == .paragraph {
            addLine() // lazy paragraph continuation
            return
        }
        closeUnmatchedBlocks()
        if container.acceptsLines {
            if container.kind == .table, offset >= line.count {
                return // the delimiter row itself
            }
            addLine()
            if container.kind == .htmlBlock, (1...5).contains(
                container.htmlKind
            ), HTMLSyntax.blockEnds(
                kind: container.htmlKind,
                line: Array(line[min(offset, line.count)...])
            ) {
                finalize(container)
            }
        } else if offset < line.count, !blank {
            addChild(.paragraph, offset: offset)
            advanceNextNonspace()
            addLine()
        }
    }

    private func mayStartBlock(_ c: Unicode.Scalar?) -> Bool {
        guard let c else { return false }
        if "#`~*+_=<>-|:".unicodeScalars.contains(c) { return true }
        return c.isASCIIDigit
    }

    // MARK: - Continuation

    private mutating func continueBlock(_ container: BlockNode)
        -> ContinueResult
    {
        switch container.kind {
        case .document:
            return .matched
        case .blockQuote:
            guard !indented, peek(nextNonspace) == ">" else {
                return .notMatched
            }
            advanceNextNonspace()
            advanceOffset(1, columns: false)
            if peek(offset)?.isSpaceOrTab == true {
                advanceOffset(1, columns: true)
            }
            return .matched
        case .item:
            if blank {
                if container.children.isEmpty { return .notMatched }
                advanceNextNonspace()
            } else if indent >= container.listData.markerOffset
                + container.listData.padding {
                advanceOffset(
                    container.listData.markerOffset
                        + container.listData.padding,
                    columns: true
                )
            } else {
                return .notMatched
            }
            return .matched
        case .list:
            return .matched
        case .heading, .thematicBreak:
            return .notMatched
        case .codeBlock:
            if container.isFenced {
                if !indented, peek(nextNonspace) == container.fenceChar {
                    var end = nextNonspace
                    while end < line.count, line[end] == container.fenceChar {
                        end += 1
                    }
                    let length = end - nextNonspace
                    if length >= container.fenceLength,
                       line[end...].allSatisfy(\.isSpaceOrTab) {
                        finalize(container)
                        return .done
                    }
                }
                var skip = container.fenceOffset
                while skip > 0, peek(offset)?.isSpaceOrTab == true {
                    advanceOffset(1, columns: true)
                    skip -= 1
                }
            } else if indent >= 4 {
                advanceOffset(4, columns: true)
            } else if blank {
                advanceNextNonspace()
            } else {
                return .notMatched
            }
            return .matched
        case .htmlBlock:
            if blank, container.htmlKind == 6 || container.htmlKind == 7 {
                return .notMatched
            }
            return .matched
        case .paragraph:
            return blank ? .notMatched : .matched
        case .table:
            if blank || (!indented && startsOtherBlock()) {
                return .notMatched
            }
            return .matched
        }
    }

    /// Whether the current line would start a block that ends a table.
    private func startsOtherBlock() -> Bool {
        let rest = Array(line[nextNonspace...])
        guard let first = rest.first else { return false }
        if first == ">" { return true }
        if atxHeadingLevel(rest) != nil { return true }
        if fenceLength(rest) != nil { return true }
        if isThematicBreak(rest) { return true }
        if first == "<",
           HTMLSyntax.blockStartKind(rest, canInterruptParagraph: false)
            != nil {
            return true
        }
        return listMarker(rest, interruptsParagraph: false) != nil
    }

    // MARK: - Block starts

    private mutating func startBlock(_ container: BlockNode) -> StartResult {
        let rest = Array(line[nextNonspace...])
        var depth = 0
        var ancestor = container.parent
        while let node = ancestor {
            depth += 1
            ancestor = node.parent
        }
        let canNest = depth < maxBlockNesting

        // Block quote
        if canNest, !indented, rest.first == ">" {
            advanceNextNonspace()
            advanceOffset(1, columns: false)
            if peek(offset)?.isSpaceOrTab == true {
                advanceOffset(1, columns: true)
            }
            closeUnmatchedBlocks()
            addChild(.blockQuote, offset: nextNonspace)
            return .container
        }

        // ATX heading
        if !indented, let level = atxHeadingLevel(rest) {
            advanceNextNonspace()
            advanceOffset(level, columns: false)
            closeUnmatchedBlocks()
            let heading = addChild(.heading, offset: nextNonspace)
            heading.level = level
            heading.content = atxHeadingContent(
                Array(line[min(offset, line.count)...])
            )
            advanceOffset(line.count - offset, columns: false)
            return .leaf
        }

        // Fenced code block
        if !indented, let length = fenceLength(rest) {
            closeUnmatchedBlocks()
            let code = addChild(.codeBlock, offset: nextNonspace)
            code.isFenced = true
            code.fenceLength = length
            code.fenceChar = rest[0]
            code.fenceOffset = indent
            advanceNextNonspace()
            advanceOffset(length, columns: false)
            return .leaf
        }

        // HTML block
        if !indented, rest.first == "<" {
            let lazyPossible = !allClosed && !blank
                && tip.kind == .paragraph
            if let kind = HTMLSyntax.blockStartKind(
                rest,
                canInterruptParagraph: container.kind != .paragraph
                    && !lazyPossible
            ) {
                closeUnmatchedBlocks()
                let html = addChild(.htmlBlock, offset: offset)
                html.htmlKind = kind
                return .leaf
            }
        }

        // Setext heading underline
        if !indented, container.kind == .paragraph,
           let level = setextLevel(rest) {
            closeUnmatchedBlocks()
            extractReferences(container)
            if !container.content.isEmpty {
                let heading = BlockNode(
                    .heading, startLine: container.startLine
                )
                heading.level = level
                heading.content = container.content
                container.insertAfter(heading)
                container.remove()
                tip = heading
                advanceOffset(line.count - offset, columns: false)
                return .leaf
            }
        }

        // Thematic break
        if !indented, isThematicBreak(rest) {
            closeUnmatchedBlocks()
            addChild(.thematicBreak, offset: nextNonspace)
            advanceOffset(line.count - offset, columns: false)
            return .leaf
        }

        // List item
        if canNest, !indented || container.kind == .list,
           let data = parseListMarker(container) {
            closeUnmatchedBlocks()
            if tip.kind != .list || !listsMatch(tip.listData, data) {
                let list = addChild(.list, offset: nextNonspace)
                list.listData = data
            }
            let item = addChild(.item, offset: nextNonspace)
            item.listData = data
            return .container
        }

        // Indented code block
        if indented, tip.kind != .paragraph, !blank {
            advanceOffset(4, columns: true)
            closeUnmatchedBlocks()
            addChild(.codeBlock, offset: offset)
            return .leaf
        }

        // GFM table: a delimiter row under a one-line header.
        if options.contains(.tables), !indented,
           container.kind == .paragraph, startTable(container, rest) {
            return .leaf
        }

        return .none
    }

    private func atxHeadingLevel(_ rest: Scalars) -> Int? {
        var level = 0
        while level < rest.count, rest[level] == "#" { level += 1 }
        guard (1...6).contains(level) else { return nil }
        if level < rest.count, !rest[level].isSpaceOrTab { return nil }
        return level
    }

    /// Heading text with the optional closing `#` sequence removed.
    private func atxHeadingContent(_ text: Scalars) -> Scalars {
        var text = text
        while let last = text.last, last.isSpaceOrTab { text.removeLast() }
        var end = text.count
        while end > 0, text[end - 1] == "#" { end -= 1 }
        if end == 0 {
            return []
        }
        if end < text.count, text[end - 1].isSpaceOrTab {
            text.removeSubrange(end...)
        }
        while let first = text.first, first.isSpaceOrTab {
            text.removeFirst()
        }
        while let last = text.last, last.isSpaceOrTab { text.removeLast() }
        return text
    }

    private func fenceLength(_ rest: Scalars) -> Int? {
        guard let first = rest.first, first == "`" || first == "~"
        else { return nil }
        var length = 0
        while length < rest.count, rest[length] == first { length += 1 }
        guard length >= 3 else { return nil }
        if first == "`", rest[length...].contains("`") { return nil }
        return length
    }

    private func setextLevel(_ rest: Scalars) -> Int? {
        guard let first = rest.first, first == "=" || first == "-"
        else { return nil }
        var index = 0
        while index < rest.count, rest[index] == first { index += 1 }
        guard rest[index...].allSatisfy(\.isSpaceOrTab) else { return nil }
        return first == "=" ? 1 : 2
    }

    private func isThematicBreak(_ rest: Scalars) -> Bool {
        guard let first = rest.first, first == "*" || first == "-"
            || first == "_" else { return false }
        var count = 0
        for scalar in rest {
            if scalar == first {
                count += 1
            } else if !scalar.isSpaceOrTab {
                return false
            }
        }
        return count >= 3
    }

    /// Recognizes a list marker in `rest` without consuming anything.
    private func listMarker(_ rest: Scalars, interruptsParagraph: Bool)
        -> (data: BlockNode.ListData, length: Int)?
    {
        guard let first = rest.first else { return nil }
        var data = BlockNode.ListData()
        var length: Int
        if first == "*" || first == "+" || first == "-" {
            data.bulletChar = first
            length = 1
        } else {
            var digits = 0
            while digits < rest.count, digits < 10,
                  rest[digits].isASCIIDigit {
                digits += 1
            }
            guard (1...9).contains(digits), digits < rest.count,
                  rest[digits] == "." || rest[digits] == ")"
            else { return nil }
            let start = Int(String(scalars: rest[0..<digits])) ?? 0
            if interruptsParagraph, start != 1 { return nil }
            data.isOrdered = true
            data.start = start
            data.delimiter = rest[digits]
            length = digits + 1
        }
        if length < rest.count, !rest[length].isSpaceOrTab { return nil }
        if interruptsParagraph,
           rest[length...].allSatisfy(\.isSpaceOrTab) {
            return nil
        }
        return (data, length)
    }

    private mutating func parseListMarker(_ container: BlockNode)
        -> BlockNode.ListData?
    {
        guard indent < 4 else { return nil }
        let rest = Array(line[nextNonspace...])
        guard let marker = listMarker(
            rest, interruptsParagraph: container.kind == .paragraph
        ) else { return nil }
        var data = marker.data
        let length = marker.length
        data.markerOffset = indent
        advanceNextNonspace()
        advanceOffset(length, columns: true)
        let spacesStartColumn = column
        let spacesStartOffset = offset
        repeat {
            advanceOffset(1, columns: true)
        } while column - spacesStartColumn < 5
            && peek(offset)?.isSpaceOrTab == true
        let blankItem = peek(offset) == nil
        let spacesAfterMarker = column - spacesStartColumn
        if spacesAfterMarker >= 5 || spacesAfterMarker < 1 || blankItem {
            data.padding = length + 1
            column = spacesStartColumn
            offset = spacesStartOffset
            if peek(offset)?.isSpaceOrTab == true {
                advanceOffset(1, columns: true)
            }
        } else {
            data.padding = length + spacesAfterMarker
        }
        return data
    }

    private func listsMatch(
        _ list: BlockNode.ListData, _ item: BlockNode.ListData
    ) -> Bool {
        list.isOrdered == item.isOrdered
            && (list.isOrdered
                ? list.delimiter == item.delimiter
                : list.bulletChar == item.bulletChar)
    }

    // MARK: - Tables (GFM)

    private mutating func startTable(
        _ paragraph: BlockNode, _ rest: Scalars
    ) -> Bool {
        guard let alignments = TableSyntax.delimiterRow(rest) else {
            return false
        }
        closeUnmatchedBlocks()
        extractReferences(paragraph)
        var lines = paragraph.content.split(
            separator: "\n", omittingEmptySubsequences: false
        ).map(Array.init)
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard let headerLine = lines.last else { return false }
        let header = TableSyntax.cells(headerLine)
        guard header.count == alignments.count else { return false }

        let table = BlockNode(.table, startLine: lineNumber - 1)
        table.tableAlignments = alignments
        table.tableHeader = header
        if lines.count > 1 {
            paragraph.content = Array(
                lines.dropLast().joined(separator: ["\n"])
            ) + ["\n"]
            paragraph.insertAfter(table)
            paragraph.isOpen = false
        } else {
            paragraph.insertAfter(table)
            paragraph.remove()
        }
        tip = table
        advanceOffset(line.count - offset, columns: false)
        return true
    }

    // MARK: - Finalization

    /// Strips link reference definitions from the start of a paragraph.
    private mutating func extractReferences(_ paragraph: BlockNode) {
        var start = 0
        while start < paragraph.content.count,
              paragraph.content[start] == "[",
              let length = ReferenceDefinition.parse(
                  paragraph.content, from: start, into: &references
              ) {
            start += length
        }
        if start > 0 { paragraph.content.removeFirst(start) }
    }

    private mutating func finalize(_ block: BlockNode) {
        let parent = block.parent
        block.isOpen = false
        switch block.kind {
        case .paragraph:
            extractReferences(block)
            if block.content.allSatisfy({
                $0.isSpaceOrTab || $0 == "\n"
            }) {
                block.remove()
            }
        case .codeBlock:
            if block.isFenced {
                let newline = block.content.firstIndex(of: "\n")
                    ?? block.content.endIndex
                let infoLine = block.content[..<newline]
                block.info = MarkdownSyntax.unescape(
                    trimmed(Array(infoLine))
                )
                let bodyStart = min(newline + 1, block.content.count)
                block.literal = String(
                    scalars: block.content[bodyStart...]
                )
            } else {
                var lines = block.content.split(
                    separator: "\n", omittingEmptySubsequences: false
                )
                while let last = lines.last,
                      last.allSatisfy(\.isSpaceOrTab) {
                    lines.removeLast()
                }
                block.literal = lines.map { String(scalars: $0) }
                    .joined(separator: "\n") + "\n"
            }
            block.content = []
        case .htmlBlock:
            var content = block.content
            while let last = content.last, last == "\n" || last == " " {
                if last == " ",
                   !content.reversed().drop(while: { $0 == " " })
                    .starts(with: ["\n"]) {
                    break
                }
                content.removeLast()
            }
            block.literal = String(scalars: content)
        case .list:
            block.isTight = isTight(block)
        case .table:
            var rows: [[Scalars]] = []
            for line in block.content.split(separator: "\n") {
                var cells = TableSyntax.cells(Array(line))
                let count = block.tableHeader.count
                if cells.count > count {
                    cells.removeLast(cells.count - count)
                }
                while cells.count < count { cells.append([]) }
                rows.append(cells)
            }
            block.tableRows = rows
        default:
            break
        }
        tip = parent ?? document
    }

    private func trimmed(_ s: Scalars) -> Scalars {
        var s = s[...]
        while let first = s.first, first.isSpaceOrTab { s.removeFirst() }
        while let last = s.last, last.isSpaceOrTab { s.removeLast() }
        return Array(s)
    }

    private func endsWithBlankLine(_ node: BlockNode) -> Bool {
        var current: BlockNode? = node
        while let node = current {
            if node.lastLineBlank { return true }
            current = node.kind == .list || node.kind == .item
                ? node.children.last : nil
        }
        return false
    }

    private func isTight(_ list: BlockNode) -> Bool {
        for (index, item) in list.children.enumerated() {
            let isLastItem = index == list.children.count - 1
            if item.lastLineBlank, !isLastItem { return false }
            for (subIndex, child) in item.children.enumerated() {
                let isLastChild = subIndex == item.children.count - 1
                if (!isLastItem || !isLastChild), endsWithBlankLine(child) {
                    return false
                }
            }
        }
        return true
    }
}

/// Link reference definitions: `[label]: destination "title"`.
enum ReferenceDefinition {
    /// Parses one definition at the start of `s`, records it, and returns
    /// the number of scalars consumed.
    static func parse(
        _ s: Scalars, from start: Int,
        into references: inout [String: LinkReference]
    ) -> Int? {
        let labelLength = MarkdownSyntax.linkLabelLength(s, at: start)
        guard labelLength > 2 else { return nil }
        var pos = start + labelLength
        guard pos < s.count, s[pos] == ":" else { return nil }
        pos += 1
        MarkdownSyntax.skipSpacesAndNewline(s, &pos)
        guard let destination = MarkdownSyntax.linkDestination(s, &pos)
        else { return nil }
        let beforeTitle = pos
        MarkdownSyntax.skipSpacesAndNewline(s, &pos)
        var title: String?
        if pos != beforeTitle {
            title = MarkdownSyntax.linkTitle(s, &pos)
        }
        if title == nil { pos = beforeTitle }
        if !atLineEnd(s, &pos) {
            guard title != nil else { return nil }
            title = nil
            pos = beforeTitle
            guard atLineEnd(s, &pos) else { return nil }
        }
        let label = MarkdownSyntax.normalizeLabel(
            s[(start + 1)..<(start + labelLength - 1)]
        )
        guard !label.isEmpty else { return nil }
        if references[label] == nil {
            references[label] = LinkReference(
                destination: destination, title: title
            )
        }
        return pos - start
    }

    private static func atLineEnd(_ s: Scalars, _ pos: inout Int) -> Bool {
        var index = pos
        while index < s.count, s[index].isSpaceOrTab { index += 1 }
        if index == s.count {
            pos = index
            return true
        }
        if s[index] == "\n" {
            pos = index + 1
            return true
        }
        return false
    }
}

/// GFM table row helpers.
enum TableSyntax {
    /// Splits a row on unescaped pipes, trimming an optional leading and
    /// trailing pipe and the spaces around each cell. `\|` becomes `|`.
    static func cells(_ line: Scalars) -> [Scalars] {
        var s = line[...]
        while let first = s.first, first.isSpaceOrTab { s.removeFirst() }
        while let last = s.last, last.isSpaceOrTab { s.removeLast() }
        if s.first == "|" { s.removeFirst() }
        var cells: [Scalars] = []
        var current: Scalars = []
        var index = s.startIndex
        var endedWithPipe = false
        while index < s.endIndex {
            let c = s[index]
            if c == "\\", index + 1 < s.endIndex, s[index + 1] == "|" {
                current.append("|")
                index += 2
                endedWithPipe = false
            } else if c == "|" {
                cells.append(current)
                current = []
                index += 1
                endedWithPipe = true
            } else {
                current.append(c)
                index += 1
                endedWithPipe = false
            }
        }
        if !endedWithPipe || cells.isEmpty { cells.append(current) }
        return cells.map { cell in
            var cell = cell[...]
            while let first = cell.first, first.isSpaceOrTab {
                cell.removeFirst()
            }
            while let last = cell.last, last.isSpaceOrTab {
                cell.removeLast()
            }
            return Array(cell)
        }
    }

    /// Alignments if `line` is a delimiter row such as `| :-- | --: |`.
    static func delimiterRow(_ line: Scalars) -> [MarkdownTableAlignment]? {
        guard line.contains("-"),
              line.allSatisfy({ "|:- \t".unicodeScalars.contains($0) })
        else { return nil }
        var alignments: [MarkdownTableAlignment] = []
        for cell in cells(line) {
            guard !cell.isEmpty else { return nil }
            let left = cell.first == ":"
            let right = cell.last == ":"
            let dashes = cell.dropFirst(left ? 1 : 0)
                .dropLast(right && cell.count > 1 ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" })
            else { return nil }
            alignments.append(
                left && right ? .center
                    : left ? .left : right ? .right : .none
            )
        }
        return alignments
    }
}
