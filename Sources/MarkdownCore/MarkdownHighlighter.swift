/// Syntax highlighting for the editor: a fast, line-based approximation
/// of Markdown that marks headings, emphasis, code, links, HTML and the
/// syntax characters themselves.
///
/// It does not build the AST (the parser keeps no source positions) and
/// does not follow CommonMark exactly — e.g. emphasis never spans lines.
/// It only needs to look right while typing, and it runs in linear time
/// on every edit.
public enum MarkdownHighlighter {
    /// Style flags for a stretch of source text; they combine (a link
    /// inside a heading is both `.heading` and `.link`).
    public struct Style: OptionSet, Hashable, Sendable {
        public let rawValue: UInt16
        public init(rawValue: UInt16) { self.rawValue = rawValue }

        /// Markup characters: `#`, `*`, `>`, list markers, backticks…
        public static let syntax = Style(rawValue: 1 << 0)
        public static let heading = Style(rawValue: 1 << 1)
        public static let strong = Style(rawValue: 1 << 2)
        public static let emphasis = Style(rawValue: 1 << 3)
        public static let strikethrough = Style(rawValue: 1 << 4)
        /// Code spans and code blocks.
        public static let code = Style(rawValue: 1 << 5)
        /// Link and image text, autolinks and bare URLs.
        public static let link = Style(rawValue: 1 << 6)
        /// A link's destination and title, `(…)`.
        public static let url = Style(rawValue: 1 << 7)
        public static let html = Style(rawValue: 1 << 8)
        /// Block quote content.
        public static let quote = Style(rawValue: 1 << 9)
    }

    /// A maximal stretch of text with one non-empty style.
    public struct Run: Equatable, Sendable {
        /// UTF-8 offsets into the highlighted text.
        public var range: Range<Int>
        /// The same stretch in UTF-16 offsets (`NSRange` units).
        public var utf16Range: Range<Int>
        public var style: Style

        public init(
            range: Range<Int>, utf16Range: Range<Int>, style: Style
        ) {
            self.range = range
            self.utf16Range = utf16Range
            self.style = style
        }
    }

    /// The styled runs of `text`, in order and non-overlapping.
    public static func runs(in text: String) -> [Run] {
        var painter = Painter(bytes: Array(text.utf8))
        painter.paintDocument()
        return painter.runs()
    }
}

private typealias Style = MarkdownHighlighter.Style

private struct Painter {
    let bytes: [UInt8]
    var styles: [Style]

    /// Openers further down the emphasis stack than `searchLimit` are
    /// ignored, the stacks hold at most `stackLimit` entries (halved when
    /// full) and link destinations longer than `destinationLimit` are not
    /// looked for, so a line is always scanned in linear time.
    static let searchLimit = 32
    static let stackLimit = 64
    static let destinationLimit = 2048

    init(bytes: [UInt8]) {
        self.bytes = bytes
        styles = Array(repeating: [], count: bytes.count)
    }

    mutating func paint(_ range: Range<Int>, _ style: Style) {
        for i in range { styles[i].formUnion(style) }
    }

    func runs() -> [MarkdownHighlighter.Run] {
        var result: [MarkdownHighlighter.Run] = []
        var start = 0
        var utf16Start = 0
        while start < styles.count {
            var end = start
            var utf16End = utf16Start
            while end < styles.count, styles[end] == styles[start] {
                utf16End += utf16Length(of: bytes[end])
                end += 1
            }
            if !styles[start].isEmpty {
                result.append(.init(
                    range: start..<end, utf16Range: utf16Start..<utf16End,
                    style: styles[start]
                ))
            }
            start = end
            utf16Start = utf16End
        }
        return result
    }

    /// UTF-16 code units contributed by one UTF-8 byte: a lead byte
    /// counts for its whole scalar, continuation bytes for nothing.
    private func utf16Length(of byte: UInt8) -> Int {
        switch byte {
        case 0x80..<0xC0: 0
        case 0xF0...: 2
        default: 1
        }
    }

    // MARK: Blocks

    /// An open fenced code block: its character and length.
    private struct Fence {
        var character: UInt8
        var length: Int
        var quoteDepth = 0
    }

    mutating func paintDocument() {
        var fence: Fence?
        /// The previous line was paragraph text (for Setext headings).
        var previousParagraph: Range<Int>?
        var lineStart = 0
        while lineStart < bytes.count {
            var lineEnd = lineStart
            while lineEnd < bytes.count,
                  bytes[lineEnd] != 0x0A, bytes[lineEnd] != 0x0D {
                lineEnd += 1
            }
            let line = lineStart..<lineEnd
            previousParagraph = paintLine(
                line, fence: &fence, previousParagraph: previousParagraph
            )
            lineStart = lineEnd
            if lineStart < bytes.count, bytes[lineStart] == 0x0D {
                lineStart += 1
            }
            if lineStart < bytes.count, bytes[lineStart] == 0x0A {
                lineStart += 1
            }
        }
    }

    /// Paints one line; returns its content range if it is paragraph
    /// text that a following `===` / `---` line could turn into a
    /// heading.
    private mutating func paintLine(
        _ line: Range<Int>, fence: inout Fence?,
        previousParagraph: Range<Int>?
    ) -> Range<Int>? {
        var i = skipSpaces(from: line.lowerBound, in: line, max: 3)

        // Block quote and list markers, possibly nested ("> - [ ] x").
        let breaks = thematicBreakStarts(in: line)
        var quoteDepth = 0
        var markerSeen = false
        while i < line.upperBound {
            // Extra quote markers inside a fence are literal code.
            if let open = fence {
                if quoteDepth == open.quoteDepth { break }
                if bytes[i] != UInt8(ascii: ">") { fence = nil }
            }
            if bytes[i] == UInt8(ascii: ">") {
                paint(i..<i + 1, .syntax)
                quoteDepth += 1
                markerSeen = true
                i = skipSpaces(from: i + 1, in: line, max: 1)
                i = skipSpaces(from: i, in: line, max: 3)
            } else if !breaks.contains(i),
                      let end = listMarkerEnd(at: i, in: line) {
                paint(i..<end, .syntax)
                markerSeen = true
                i = skipSpaces(from: end, in: line, max: 4)
                if let box = taskBoxEnd(at: i, in: line) {
                    paint(i..<box, .syntax)
                    i = skipSpaces(from: box, in: line, max: 4)
                }
            } else {
                break
            }
        }
        let content = i..<line.upperBound
        // An empty or less deeply quoted line ends the container.
        if let open = fence, quoteDepth < open.quoteDepth { fence = nil }
        if quoteDepth > 0 { paint(content, .quote) }

        // Inside a fenced code block: either its closing fence or code.
        if let open = fence {
            if let close = fenceRun(at: i, in: line),
               close.character == open.character,
               close.length >= open.length,
               isBlank(i + close.length..<line.upperBound) {
                paint(content, .syntax)
                fence = nil
            } else {
                paint(line, .code)
            }
            return nil
        }
        if var open = fenceRun(at: i, in: line),
           open.character != UInt8(ascii: "`") || !contains(
               UInt8(ascii: "`"), in: i + open.length..<line.upperBound
           ) {
            paint(content, .syntax)
            open.quoteDepth = quoteDepth
            fence = open
            return nil
        }

        if isBlank(content) { return nil }

        // ATX heading.
        var hashes = i
        while hashes < line.upperBound, bytes[hashes] == UInt8(ascii: "#") {
            hashes += 1
        }
        if (1...6).contains(hashes - i),
           hashes == line.upperBound || isSpace(bytes[hashes]) {
            paint(content, .heading)
            paint(i..<hashes, .syntax)
            paintInlines(hashes..<line.upperBound)
            return nil
        }

        // Setext underline (only right after paragraph text).
        if let previous = previousParagraph, !markerSeen,
           isSetextUnderline(content) {
            paint(previous, .heading)
            paint(content, .syntax)
            return nil
        }
        if breaks.contains(i) {
            paint(content, .syntax)
            return nil
        }
        if isTableDelimiterRow(content) {
            paint(content, .syntax)
            return nil
        }
        if let end = referenceDefinitionLabelEnd(content) {
            paint(content.lowerBound..<end, .link)
            paint(end..<content.upperBound, .url)
            return nil
        }

        paintInlines(content)
        return markerSeen ? nil : content
    }

    // MARK: Inlines

    private struct Opener {
        var character: UInt8
        var position: Int
        var count: Int
    }

    /// Closers arrive in order. Merge overlapping spans before painting
    /// so even a long opener matched by many closers touches each byte
    /// only once per style. Each span is pushed and popped at most once.
    private struct Spans {
        var ranges: [Range<Int>] = []

        mutating func append(_ range: Range<Int>) {
            var start = range.lowerBound
            while let last = ranges.last, last.upperBound >= start {
                start = min(start, last.lowerBound)
                ranges.removeLast()
            }
            ranges.append(start..<range.upperBound)
        }
    }

    private struct Bracket {
        var position: Int
        var isImage: Bool
    }

    private mutating func paintInlines(_ range: Range<Int>) {
        let backtickClosers = matchingBacktickRuns(in: range)
        var openers: [Opener] = []
        var strong = Spans()
        var emphasis = Spans()
        var brackets: [Bracket] = []
        var i = range.lowerBound
        while i < range.upperBound {
            let byte = bytes[i]
            switch byte {
            case UInt8(ascii: "\\"):
                i += 2
            case UInt8(ascii: "`"):
                var end = i
                while end < range.upperBound,
                      bytes[end] == UInt8(ascii: "`") {
                    end += 1
                }
                if let close = backtickClosers[i] {
                    let closeEnd = close + (end - i)
                    paint(i..<closeEnd, .code)
                    paint(i..<end, .syntax)
                    paint(close..<closeEnd, .syntax)
                    i = closeEnd
                } else {
                    i = end
                }
            case UInt8(ascii: "<"):
                i = paintAngle(at: i, in: range)
            case UInt8(ascii: "!")
                where i + 1 < range.upperBound
                    && bytes[i + 1] == UInt8(ascii: "["):
                push(Bracket(position: i, isImage: true), onto: &brackets)
                i += 2
            case UInt8(ascii: "["):
                push(Bracket(position: i, isImage: false), onto: &brackets)
                i += 1
            case UInt8(ascii: "]"):
                i = closeBracket(at: i, in: range, brackets: &brackets)
            case UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~"):
                i = delimiterRun(
                    at: i, in: range, openers: &openers,
                    strong: &strong, emphasis: &emphasis
                )
            case UInt8(ascii: "h"), UInt8(ascii: "w"):
                i = paintBareURL(at: i, in: range)
            default:
                i += 1
            }
        }
        for span in strong.ranges { paint(span, .strong) }
        for span in emphasis.ranges { paint(span, .emphasis) }
    }

    /// For each backtick run that opens a code span, the start of the run
    /// that closes it (the next run of the same length), in linear time.
    private func matchingBacktickRuns(in range: Range<Int>) -> [Int: Int] {
        var runs: [(start: Int, length: Int)] = []
        var i = range.lowerBound
        while i < range.upperBound {
            if bytes[i] == UInt8(ascii: "\\") {
                i += 2
                continue
            }
            guard bytes[i] == UInt8(ascii: "`") else {
                i += 1
                continue
            }
            var end = i
            while end < range.upperBound, bytes[end] == UInt8(ascii: "`") {
                end += 1
            }
            runs.append((i, end - i))
            i = end
        }
        guard runs.count > 1 else { return [:] }
        var result: [Int: Int] = [:]
        var waiting: [Int: Int] = [:]  // length -> start of an opener
        for run in runs {
            if let open = waiting.removeValue(forKey: run.length) {
                result[open] = run.start
                // Runs between them are code, not openers.
                waiting = waiting.filter { $0.value < open }
            } else {
                waiting[run.length] = run.start
            }
        }
        return result
    }

    /// `<…>`: an autolink (link) or an HTML tag / comment (html).
    private mutating func paintAngle(
        at start: Int, in range: Range<Int>
    ) -> Int {
        guard start + 1 < range.upperBound else { return start + 1 }
        let next = bytes[start + 1]
        guard isLetter(next) || next == UInt8(ascii: "/")
            || next == UInt8(ascii: "!") || next == UInt8(ascii: "?")
        else { return start + 1 }
        var end = start + 1
        var sawColonOrAt = false
        var sawSpace = false
        while end < range.upperBound, bytes[end] != UInt8(ascii: ">") {
            if bytes[end] == UInt8(ascii: "<") { return start + 1 }
            if bytes[end] == UInt8(ascii: ":")
                || bytes[end] == UInt8(ascii: "@") {
                sawColonOrAt = true
            }
            if isSpace(bytes[end]) { sawSpace = true }
            end += 1
        }
        guard end < range.upperBound else { return start + 1 }
        if sawColonOrAt, !sawSpace, isLetter(next) {
            paint(start..<end + 1, .link)
            paint(start..<start + 1, .syntax)
            paint(end..<end + 1, .syntax)
        } else {
            paint(start..<end + 1, .html)
        }
        return end + 1
    }

    /// `]`: closes the nearest `[` / `![` as a link or image when followed
    /// by `(destination)` or `[label]`.
    private mutating func closeBracket(
        at close: Int, in range: Range<Int>, brackets: inout [Bracket]
    ) -> Int {
        guard let open = brackets.popLast() else { return close + 1 }
        let textStart = open.position + (open.isImage ? 2 : 1)
        let after = close + 1
        var end: Int?
        if after < range.upperBound, bytes[after] == UInt8(ascii: "(") {
            end = closingParenthesis(from: after + 1, in: range)
        } else if after < range.upperBound,
                  bytes[after] == UInt8(ascii: "[") {
            var j = after + 1
            while j < range.upperBound, j - after <= 1000,
                  bytes[j] != UInt8(ascii: "]") {
                j += 1
            }
            end = j < range.upperBound ? j + 1 : nil
        }
        guard let end else {
            // A shortcut reference: style the text but nothing more.
            return after
        }
        paint(textStart..<close, .link)
        paint(open.position..<textStart, .syntax)
        paint(close..<after, .syntax)
        paint(after..<end, .url)
        if !open.isImage {
            // Links do not nest.
            brackets.removeAll { !$0.isImage }
        }
        return end
    }

    private func closingParenthesis(
        from start: Int, in range: Range<Int>
    ) -> Int? {
        var depth = 0
        var i = start
        let limit = min(range.upperBound, start + Self.destinationLimit)
        while i < limit {
            switch bytes[i] {
            case UInt8(ascii: "\\"): i += 1
            // Brackets end the search: a destination never contains
            // them, and "](](](…" must not rescan the line each time.
            case UInt8(ascii: "["), UInt8(ascii: "]"): return nil
            case UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ")"):
                if depth == 0 { return i + 1 }
                depth -= 1
            default: break
            }
            i += 1
        }
        return nil
    }

    /// `*`, `_` and `~` runs: matched against earlier openers on the line
    /// to paint emphasis, strong emphasis and strikethrough.
    private mutating func delimiterRun(
        at start: Int, in range: Range<Int>, openers: inout [Opener],
        strong: inout Spans, emphasis: inout Spans
    ) -> Int {
        let character = bytes[start]
        var end = start
        while end < range.upperBound, bytes[end] == character { end += 1 }
        let before: UInt8 = start > range.lowerBound ? bytes[start - 1] : 0x20
        let after: UInt8 = end < range.upperBound ? bytes[end] : 0x20
        var canOpen = !isSpace(after)
        var canClose = !isSpace(before)
        if character == UInt8(ascii: "_") {
            // No intraword underscores.
            canOpen = canOpen && !isAlphanumeric(before)
            canClose = canClose && !isAlphanumeric(after)
        }
        var remaining = end - start
        var closerStart = start

        if character == UInt8(ascii: "~") {
            guard remaining <= 2 else { return end }
            if canClose,
               let index = openers.lastIndex(where: {
                   $0.character == character && $0.count == remaining
               }),
               openers.count - index <= Self.searchLimit {
                let opener = openers[index]
                paint(opener.position..<end, .strikethrough)
                paint(opener.position..<opener.position + remaining, .syntax)
                paint(start..<end, .syntax)
                openers.removeSubrange(index...)
                return end
            }
            if canOpen {
                push(
                    Opener(
                        character: character, position: start,
                        count: remaining
                    ),
                    onto: &openers
                )
            }
            return end
        }

        while canClose, remaining > 0 {
            guard let index = openers.lastIndex(where: {
                $0.character == character
            }), openers.count - index <= Self.searchLimit else { break }
            var opener = openers[index]
            let matched = min(remaining, opener.count)
            let used = matched == 1 ? 1 : matched - matched % 2
            let openEnd = opener.position + opener.count
            let span = openEnd - used..<closerStart + used
            if used == 1 {
                emphasis.append(span)
            } else {
                strong.append(span)
            }
            paint(openEnd - used..<openEnd, .syntax)
            paint(closerStart..<closerStart + used, .syntax)
            opener.count -= used
            remaining -= used
            closerStart += used
            openers.removeSubrange((index + 1)...)
            if opener.count == 0 {
                openers.removeLast()
            } else {
                openers[index] = opener
            }
        }
        if canOpen, remaining > 0 {
            push(
                Opener(
                    character: character, position: closerStart,
                    count: remaining
                ),
                onto: &openers
            )
        }
        return end
    }

    /// Pushes onto a stack capped at `stackLimit` (dropping the oldest),
    /// so searching it stays cheap.
    private func push<Element>(
        _ element: Element, onto stack: inout [Element]
    ) {
        if stack.count >= Self.stackLimit {
            stack.removeFirst(stack.count / 2)
        }
        stack.append(element)
    }

    /// `http://…`, `https://…` and `www.…` at a word start.
    private mutating func paintBareURL(
        at start: Int, in range: Range<Int>
    ) -> Int {
        if start > range.lowerBound, isAlphanumeric(bytes[start - 1]) {
            return start + 1
        }
        let prefixes = ["https://", "http://", "www."].map { Array($0.utf8) }
        guard prefixes.contains(where: { hasPrefix($0, at: start, in: range) })
        else { return start + 1 }
        var end = start
        while end < range.upperBound, !isSpace(bytes[end]),
              bytes[end] != UInt8(ascii: "<") {
            end += 1
        }
        // Trailing punctuation is not part of the link.
        while end > start, ".,:;!?\"')*_~".utf8.contains(bytes[end - 1]) {
            end -= 1
        }
        paint(start..<end, .link)
        return max(end, start + 1)
    }

    // MARK: Line predicates

    private func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private func isLetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private func isAlphanumeric(_ byte: UInt8) -> Bool {
        isLetter(byte) || (0x30...0x39).contains(byte) || byte >= 0x80
    }

    private func hasPrefix(
        _ prefix: [UInt8], at start: Int, in range: Range<Int>
    ) -> Bool {
        guard start + prefix.count <= range.upperBound else { return false }
        for (offset, byte) in prefix.enumerated()
        where bytes[start + offset] != byte {
            return false
        }
        return true
    }

    private func contains(_ byte: UInt8, in range: Range<Int>) -> Bool {
        range.contains { bytes[$0] == byte }
    }

    private func isBlank(_ range: Range<Int>) -> Bool {
        range.allSatisfy { isSpace(bytes[$0]) }
    }

    private func skipSpaces(
        from start: Int, in line: Range<Int>, max: Int
    ) -> Int {
        var i = start
        while i < line.upperBound, i - start < max,
              bytes[i] == 0x20 || bytes[i] == 0x09 {
            i += 1
        }
        return i
    }

    /// The end of a list marker (`-`, `*`, `+`, `1.`, `1)`) at `start`,
    /// which must be followed by a space or the end of the line.
    private func listMarkerEnd(at start: Int, in line: Range<Int>) -> Int? {
        var end = start
        let byte = bytes[start]
        if byte == UInt8(ascii: "-") || byte == UInt8(ascii: "*")
            || byte == UInt8(ascii: "+") {
            end += 1
        } else {
            while end < line.upperBound, end - start < 9,
                  (0x30...0x39).contains(bytes[end]) {
                end += 1
            }
            guard end > start, end < line.upperBound,
                  bytes[end] == UInt8(ascii: ".")
                    || bytes[end] == UInt8(ascii: ")")
            else { return nil }
            end += 1
        }
        guard end == line.upperBound || isSpace(bytes[end]) else {
            return nil
        }
        return end
    }

    /// The end of a task list box (`[ ]`, `[x]`) followed by a space.
    private func taskBoxEnd(at start: Int, in line: Range<Int>) -> Int? {
        guard start + 3 < line.upperBound,
              bytes[start] == UInt8(ascii: "["),
              " xX".utf8.contains(bytes[start + 1]),
              bytes[start + 2] == UInt8(ascii: "]"),
              isSpace(bytes[start + 3])
        else { return nil }
        return start + 3
    }

    private func fenceRun(
        at start: Int, in line: Range<Int>
    ) -> Fence? {
        guard start < line.upperBound,
              bytes[start] == UInt8(ascii: "`")
                || bytes[start] == UInt8(ascii: "~")
        else { return nil }
        var end = start
        while end < line.upperBound, bytes[end] == bytes[start] {
            end += 1
        }
        guard end - start >= 3 else { return nil }
        return Fence(character: bytes[start], length: end - start)
    }

    /// A break can start anywhere in the final run of identical
    /// markers (ignoring spaces) up to the third marker from the end.
    /// Scan once, even for deeply nested list prefixes.
    private func thematicBreakStarts(in line: Range<Int>) -> Range<Int> {
        var marker: UInt8?
        var count = 0
        var start = line.upperBound
        var end = line.upperBound
        for i in line.reversed() {
            let byte = bytes[i]
            if isSpace(byte) { continue }
            guard "-*_".utf8.contains(byte),
                  marker == nil || marker == byte else { break }
            marker = byte
            start = i
            count += 1
            if count == 3 { end = i + 1 }
        }
        return count >= 3 ? start..<end : 0..<0
    }

    private func isSetextUnderline(_ range: Range<Int>) -> Bool {
        var i = range.lowerBound
        guard i < range.upperBound,
              bytes[i] == UInt8(ascii: "=") || bytes[i] == UInt8(ascii: "-")
        else { return false }
        let character = bytes[i]
        while i < range.upperBound, bytes[i] == character { i += 1 }
        return isBlank(i..<range.upperBound)
    }

    private func isTableDelimiterRow(_ range: Range<Int>) -> Bool {
        var hasPipe = false
        var hasDash = false
        for i in range {
            switch bytes[i] {
            case UInt8(ascii: "|"): hasPipe = true
            case UInt8(ascii: "-"): hasDash = true
            case UInt8(ascii: ":"), 0x20, 0x09: break
            default: return false
            }
        }
        return hasPipe && hasDash
    }

    /// `[label]:` at the start of a line: the end of the colon.
    private func referenceDefinitionLabelEnd(_ range: Range<Int>) -> Int? {
        guard range.lowerBound < range.upperBound,
              bytes[range.lowerBound] == UInt8(ascii: "[")
        else { return nil }
        var i = range.lowerBound + 1
        while i < range.upperBound, i - range.lowerBound <= 1000 {
            switch bytes[i] {
            case UInt8(ascii: "\\"): i += 1
            case UInt8(ascii: "["): return nil
            case UInt8(ascii: "]"):
                guard i + 1 < range.upperBound,
                      bytes[i + 1] == UInt8(ascii: ":")
                else { return nil }
                return i + 2
            default: break
            }
            i += 1
        }
        return nil
    }
}
