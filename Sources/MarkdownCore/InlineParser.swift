/// Mutable inline tree node used while resolving delimiters and brackets.
private final class InlineNode {
    enum Kind {
        case root, text, softBreak, hardBreak, code, html
        case emphasis, strong, strikethrough, link, image
    }

    let kind: Kind
    var literal: String
    var destination = ""
    var title: String?
    /// Nesting depth of container nodes (0 for leaves).
    var depth = 0
    weak var parent: InlineNode?
    var firstChild: InlineNode?
    weak var lastChild: InlineNode?
    var next: InlineNode?
    weak var previous: InlineNode?

    init(_ kind: Kind, _ literal: String = "") {
        self.kind = kind
        self.literal = literal
    }

    func append(_ child: InlineNode) {
        child.unlink()
        child.parent = self
        if let last = lastChild {
            last.next = child
            child.previous = last
        } else {
            firstChild = child
        }
        lastChild = child
    }

    func insertAfter(_ sibling: InlineNode) {
        sibling.unlink()
        sibling.parent = parent
        sibling.next = next
        sibling.previous = self
        if let next { next.previous = sibling } else {
            parent?.lastChild = sibling
        }
        next = sibling
    }

    func unlink() {
        if let previous {
            previous.next = next
        } else if let parent, parent.firstChild === self {
            parent.firstChild = next
        }
        if let next {
            next.previous = previous
        } else if let parent, parent.lastChild === self {
            parent.lastChild = previous
        }
        parent = nil
        next = nil
        previous = nil
    }

    var children: [InlineNode] {
        var result: [InlineNode] = []
        var child = firstChild
        while let node = child {
            result.append(node)
            child = node.next
        }
        return result
    }
}

private final class Delimiter {
    let character: Unicode.Scalar
    var count: Int
    let originalCount: Int
    let node: InlineNode
    let canOpen: Bool
    let canClose: Bool
    // The stack top is held by `InlineState.delimiters`; each entry owns
    // the one below it.
    var previous: Delimiter?
    weak var next: Delimiter?

    init(
        character: Unicode.Scalar, count: Int, node: InlineNode,
        canOpen: Bool, canClose: Bool
    ) {
        self.character = character
        self.count = count
        originalCount = count
        self.node = node
        self.canOpen = canOpen
        self.canClose = canClose
    }
}

private final class Bracket {
    let node: InlineNode
    let previous: Bracket?
    let previousDelimiter: Delimiter?
    /// Index just after `[`.
    let labelStart: Int
    let isImage: Bool
    /// Push order, used to deactivate earlier link openers in O(1).
    let sequence: Int
    var bracketAfter = false

    init(
        node: InlineNode, previous: Bracket?,
        previousDelimiter: Delimiter?, labelStart: Int, isImage: Bool,
        sequence: Int
    ) {
        self.sequence = sequence
        self.node = node
        self.previous = previous
        self.previousDelimiter = previousDelimiter
        self.labelStart = labelStart
        self.isImage = isImage
    }
}

/// Deeper emphasis / link nesting is left as literal text, keeping the
/// recursive conversion and rendering of pathological input bounded.
private let maxInlineNesting = 64

/// Phase 2 of CommonMark parsing: turns the raw text of a paragraph or
/// heading into inline elements.
struct InlineParser {
    let references: [String: LinkReference]
    let options: MarkdownParser.Options

    func parse(_ content: Scalars) -> [MarkdownInline] {
        var start = content.startIndex
        var end = content.endIndex
        while start < end, isTrimmable(content[start]) { start += 1 }
        while end > start, isTrimmable(content[end - 1]) { end -= 1 }
        var state = InlineState(
            subject: Array(content[start..<end]),
            references: references,
            options: options
        )
        let inlines = state.run()
        return options.contains(.autolinks)
            ? ExtendedAutolink.linkifyEmails(inlines) : inlines
    }

    private func isTrimmable(_ c: Unicode.Scalar) -> Bool {
        c == " " || c == "\t" || c == "\n"
    }
}

private struct InlineState {
    let s: Scalars
    let references: [String: LinkReference]
    let options: MarkdownParser.Options
    var pos = 0
    let root = InlineNode(.root)
    var delimiters: Delimiter?
    var brackets: Bracket?
    /// Start index of the last backtick run of each length seen by a
    /// failed code span scan, which covers the rest of the subject.
    var backtickRuns: [Int: Int] = [:]
    var backtickRunsScanned = false
    var htmlScanCache = HTMLSyntax.ScanCache()
    var bracketCount = 0
    /// Link openers pushed before this sequence number are inactive
    /// ("no links in links").
    var linkOpenersActiveFrom = 0

    init(
        subject: Scalars, references: [String: LinkReference],
        options: MarkdownParser.Options
    ) {
        s = subject
        self.references = references
        self.options = options
    }

    mutating func run() -> [MarkdownInline] {
        while pos < s.count { parseInline() }
        processEmphasis(stackBottom: nil)
        let result = Self.convert(root.children)
        release()
        return result
    }

    /// Tears the node tree and bracket stack down iteratively: releasing
    /// a long sibling chain recursively could overflow the stack.
    private mutating func release() {
        var stack = [root]
        while let node = stack.popLast() {
            var child = node.firstChild
            node.firstChild = nil
            while let current = child {
                child = current.next
                current.next = nil
                stack.append(current)
            }
        }
        while let bracket = brackets { brackets = bracket.previous }
        while let delimiter = delimiters { delimiters = delimiter.previous }
    }

    /// The nodes after `start` (up to `end`, exclusive) and their
    /// maximum nesting depth.
    private static func nodes(after start: InlineNode, upTo end: InlineNode?)
        -> (nodes: [InlineNode], depth: Int)
    {
        var nodes: [InlineNode] = []
        var depth = 0
        var node = start.next
        while let current = node, current !== end {
            nodes.append(current)
            depth = max(depth, current.depth)
            node = current.next
        }
        return (nodes, depth)
    }

    private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        pos + offset < s.count ? s[pos + offset] : nil
    }

    private func appendText(_ text: String) {
        root.append(InlineNode(.text, text))
    }

    private mutating func parseInline() {
        let c = s[pos]
        switch c {
        case "\n":
            parseNewline()
        case "\\":
            parseBackslash()
        case "`":
            parseBackticks()
        case "*", "_":
            handleDelimiter(c)
        case "~" where options.contains(.strikethrough):
            handleDelimiter(c)
        case "[":
            pos += 1
            let node = InlineNode(.text, "[")
            root.append(node)
            addBracket(node, labelStart: pos, isImage: false)
        case "!":
            if peek(1) == "[" {
                pos += 2
                let node = InlineNode(.text, "![")
                root.append(node)
                addBracket(node, labelStart: pos, isImage: true)
            } else {
                pos += 1
                appendText("!")
            }
        case "]":
            parseCloseBracket()
        case "<":
            if !parseAutolink(), !parseRawHTML() {
                pos += 1
                appendText("<")
            }
        case "&":
            if let (text, length) = MarkdownSyntax.entity(s, at: pos) {
                pos += length
                appendText(text)
            } else {
                pos += 1
                appendText("&")
            }
        default:
            if !parseExtendedAutolink() { parseString() }
        }
    }

    private func isSpecial(_ c: Unicode.Scalar) -> Bool {
        switch c {
        case "\n", "\\", "`", "*", "_", "[", "]", "!", "<", "&": true
        case "~": options.contains(.strikethrough)
        default: false
        }
    }

    private mutating func parseString() {
        let start = pos
        pos += 1
        while pos < s.count, !isSpecial(s[pos]) {
            if options.contains(.autolinks),
               ExtendedAutolink.match(s, at: pos) != nil {
                break
            }
            pos += 1
        }
        appendText(String(scalars: s[start..<pos]))
    }

    private mutating func parseExtendedAutolink() -> Bool {
        guard options.contains(.autolinks),
              let (end, destination) = ExtendedAutolink.match(s, at: pos)
        else { return false }
        let link = InlineNode(.link)
        link.destination = destination
        link.append(InlineNode(.text, String(scalars: s[pos..<end])))
        root.append(link)
        pos = end
        return true
    }

    private mutating func parseNewline() {
        pos += 1
        if let last = root.lastChild, last.kind == .text,
           last.literal.hasSuffix(" ") {
            let isHard = last.literal.hasSuffix("  ")
            while last.literal.hasSuffix(" ") { last.literal.removeLast() }
            root.append(InlineNode(isHard ? .hardBreak : .softBreak))
        } else {
            root.append(InlineNode(.softBreak))
        }
        while pos < s.count, s[pos] == " " { pos += 1 }
    }

    private mutating func parseBackslash() {
        pos += 1
        if peek() == "\n" {
            pos += 1
            root.append(InlineNode(.hardBreak))
            while pos < s.count, s[pos] == " " { pos += 1 }
        } else if let c = peek(), c.isASCIIPunctuation {
            pos += 1
            appendText(String(c))
        } else {
            appendText("\\")
        }
    }

    private mutating func parseBackticks() {
        let start = pos
        while pos < s.count, s[pos] == "`" { pos += 1 }
        let length = pos - start
        let afterOpening = pos
        if backtickRunsScanned,
           (backtickRuns[length] ?? -1) < afterOpening {
            appendText(String(repeating: "`", count: length))
            return
        }
        var index = pos
        while index < s.count {
            if s[index] == "`" {
                let runStart = index
                while index < s.count, s[index] == "`" { index += 1 }
                backtickRuns[index - runStart] = runStart
                if index - runStart == length {
                    var content = s[afterOpening..<runStart].map {
                        $0 == "\n" ? " " : $0
                    }
                    if content.count >= 2, content.first == " ",
                       content.last == " ",
                       content.contains(where: { $0 != " " }) {
                        content.removeFirst()
                        content.removeLast()
                    }
                    root.append(
                        InlineNode(.code, String(scalars: content))
                    )
                    pos = index
                    return
                }
            } else {
                index += 1
            }
        }
        backtickRunsScanned = true
        appendText(String(repeating: "`", count: length))
    }

    // MARK: - Emphasis

    private mutating func handleDelimiter(_ c: Unicode.Scalar) {
        let start = pos
        while pos < s.count, s[pos] == c { pos += 1 }
        let count = pos - start
        let before: Unicode.Scalar = start > 0 ? s[start - 1] : "\n"
        let after: Unicode.Scalar = pos < s.count ? s[pos] : "\n"
        let afterSpace = after.isMarkdownWhitespace
        let afterPunct = after.isMarkdownPunctuation
        let beforeSpace = before.isMarkdownWhitespace
        let beforePunct = before.isMarkdownPunctuation
        let leftFlanking = !afterSpace
            && (!afterPunct || beforeSpace || beforePunct)
        let rightFlanking = !beforeSpace
            && (!beforePunct || afterSpace || afterPunct)
        var canOpen = leftFlanking
        var canClose = rightFlanking
        if c == "_" {
            canOpen = leftFlanking && (!rightFlanking || beforePunct)
            canClose = rightFlanking && (!leftFlanking || afterPunct)
        }
        if c == "~", count > 2 {
            canOpen = false
            canClose = false
        }
        let node = InlineNode(.text, String(scalars: s[start..<pos]))
        root.append(node)
        guard canOpen || canClose else { return }
        let delimiter = Delimiter(
            character: c, count: count, node: node,
            canOpen: canOpen, canClose: canClose
        )
        delimiter.previous = delimiters
        delimiters?.next = delimiter
        delimiters = delimiter
    }

    private mutating func removeDelimiter(_ delimiter: Delimiter) {
        delimiter.previous?.next = delimiter.next
        if let next = delimiter.next {
            next.previous = delimiter.previous
        } else {
            delimiters = delimiter.previous
        }
    }

    private func openersBottomKey(_ closer: Delimiter) -> Int {
        switch closer.character {
        case "_": 0 + (closer.canOpen ? 3 : 0) + closer.originalCount % 3
        case "*": 6 + (closer.canOpen ? 3 : 0) + closer.originalCount % 3
        default: 12 + closer.originalCount
        }
    }

    private mutating func processEmphasis(stackBottom: Delimiter?) {
        var openersBottom: [Int: Delimiter?] = [:]
        // The lowest delimiter above the stack bottom.
        var closer: Delimiter?
        var candidate = delimiters
        while let current = candidate, current !== stackBottom {
            closer = current
            candidate = current.previous
        }
        while let current = closer {
            guard current.canClose else {
                closer = current.next
                continue
            }
            let key = openersBottomKey(current)
            let bottom = openersBottom[key] ?? stackBottom
            var opener = current.previous
            var found = false
            while let candidate = opener, candidate !== stackBottom,
                  candidate !== bottom {
                if candidate.character == current.character,
                   candidate.canOpen {
                    if current.character == "~" {
                        if candidate.originalCount == current.originalCount {
                            found = true
                            break
                        }
                    } else {
                        let oddMatch = (current.canOpen || candidate.canClose)
                            && current.originalCount % 3 != 0
                            && (candidate.originalCount
                                + current.originalCount) % 3 == 0
                        if !oddMatch {
                            found = true
                            break
                        }
                    }
                }
                opener = candidate.previous
            }
            var inner: [InlineNode] = []
            if found, let opener {
                let between = Self.nodes(
                    after: opener.node, upTo: current.node
                )
                inner = between.nodes
                found = between.depth < maxInlineNesting
            }

            if found, let opener {
                let used = current.character == "~"
                    ? current.count
                    : (current.count >= 2 && opener.count >= 2 ? 2 : 1)
                opener.count -= used
                current.count -= used
                opener.node.literal.removeLast(used)
                current.node.literal.removeLast(used)
                let kind: InlineNode.Kind = current.character == "~"
                    ? .strikethrough : used == 1 ? .emphasis : .strong
                let wrapper = InlineNode(kind)
                for node in inner { wrapper.append(node) }
                wrapper.depth = (inner.map(\.depth).max() ?? 0) + 1
                opener.node.insertAfter(wrapper)
                // Remove delimiters between opener and closer.
                opener.next = current
                current.previous = opener
                if opener.count == 0 {
                    opener.node.unlink()
                    removeDelimiter(opener)
                }
                if current.count == 0 {
                    current.node.unlink()
                    let next = current.next
                    removeDelimiter(current)
                    closer = next
                }
            } else {
                openersBottom[key] = current.previous
                let next = current.next
                if !current.canOpen { removeDelimiter(current) }
                closer = next
            }
        }
        while let top = delimiters, top !== stackBottom {
            removeDelimiter(top)
        }
    }

    // MARK: - Links and images

    private mutating func addBracket(
        _ node: InlineNode, labelStart: Int, isImage: Bool
    ) {
        brackets?.bracketAfter = true
        brackets = Bracket(
            node: node, previous: brackets, previousDelimiter: delimiters,
            labelStart: labelStart, isImage: isImage, sequence: bracketCount
        )
        bracketCount += 1
    }

    private mutating func parseCloseBracket() {
        let closeIndex = pos
        pos += 1
        let afterClose = pos
        guard let opener = brackets else {
            appendText("]")
            return
        }
        guard opener.isImage
            || opener.sequence >= linkOpenersActiveFrom else {
            appendText("]")
            brackets = opener.previous
            return
        }

        var destination: String?
        var title: String?
        var matched = false

        if peek() == "(" {
            pos += 1
            MarkdownSyntax.skipSpacesAndNewline(s, &pos)
            if let parsed = MarkdownSyntax.linkDestination(s, &pos) {
                let beforeTitle = pos
                MarkdownSyntax.skipSpacesAndNewline(s, &pos)
                if pos > beforeTitle,
                   let parsedTitle = MarkdownSyntax.linkTitle(s, &pos) {
                    title = parsedTitle
                } else {
                    pos = max(beforeTitle, pos)
                }
                MarkdownSyntax.skipSpacesAndNewline(s, &pos)
                if peek() == ")" {
                    pos += 1
                    destination = parsed
                    matched = true
                }
            }
            if !matched {
                pos = afterClose
                title = nil
            }
        }

        if !matched {
            let labelLength = MarkdownSyntax.linkLabelLength(s, at: pos)
            var label: ArraySlice<Unicode.Scalar>?
            if labelLength > 2 {
                label = s[(pos + 1)..<(pos + labelLength - 1)]
            } else if !opener.bracketAfter {
                label = s[opener.labelStart..<closeIndex]
            }
            if labelLength == 0 {
                pos = afterClose
            } else {
                pos += labelLength
            }
            if let label,
               label.count <= 999,
               let reference = references[
                   MarkdownSyntax.normalizeLabel(label)
               ] {
                destination = reference.destination
                title = reference.title
                matched = true
            } else if labelLength > 0 {
                pos = afterClose
            }
        }

        let content = matched
            ? Self.nodes(after: opener.node, upTo: nil) : (nodes: [], depth: 0)
        guard matched, let destination,
              content.depth < maxInlineNesting else {
            brackets = opener.previous
            pos = afterClose
            appendText("]")
            return
        }

        let node = InlineNode(opener.isImage ? .image : .link)
        node.destination = destination
        node.title = title
        for inner in content.nodes { node.append(inner) }
        node.depth = content.depth + 1
        root.append(node)
        processEmphasis(stackBottom: opener.previousDelimiter)
        brackets = opener.previous
        opener.node.unlink()
        if !opener.isImage {
            linkOpenersActiveFrom = bracketCount
        }
    }

    // MARK: - Autolinks and raw HTML

    private mutating func parseAutolink() -> Bool {
        var index = pos + 1
        // URI autolink: scheme ":" non-space, non-<> characters.
        let schemeStart = index
        while index < s.count,
              s[index].isASCIIAlphanumeric
                || "+.-".unicodeScalars.contains(s[index]) {
            index += 1
        }
        let schemeLength = index - schemeStart
        if schemeLength >= 2, schemeLength <= 32,
           s[schemeStart].isASCIILetter, index < s.count, s[index] == ":" {
            index += 1
            while index < s.count, s[index] != ">", s[index] != "<",
                  s[index].value > 0x20 {
                index += 1
            }
            if index < s.count, s[index] == ">" {
                let uri = String(scalars: s[(pos + 1)..<index])
                appendLink(
                    MarkdownSyntax.normalizeURI(uri), text: uri,
                    end: index + 1
                )
                return true
            }
        }
        if let end = emailAutolinkEnd() {
            let email = String(scalars: s[(pos + 1)..<(end - 1)])
            appendLink(
                MarkdownSyntax.normalizeURI("mailto:" + email),
                text: email, end: end
            )
            return true
        }
        return false
    }

    private func emailAutolinkEnd() -> Int? {
        var index = pos + 1
        let localStart = index
        let localChars = ".!#$%&'*+/=?^_`{|}~-".unicodeScalars
        while index < s.count,
              s[index].isASCIIAlphanumeric || localChars.contains(s[index]) {
            index += 1
        }
        guard index > localStart, index < s.count, s[index] == "@"
        else { return nil }
        index += 1
        while true {
            let labelStart = index
            while index < s.count,
                  s[index].isASCIIAlphanumeric || s[index] == "-" {
                index += 1
            }
            let length = index - labelStart
            guard length >= 1, length <= 63,
                  s[labelStart].isASCIIAlphanumeric,
                  s[index - 1].isASCIIAlphanumeric else { return nil }
            guard index < s.count else { return nil }
            if s[index] == ">" { return index + 1 }
            guard s[index] == "." else { return nil }
            index += 1
        }
    }

    private mutating func appendLink(
        _ destination: String, text: String, end: Int
    ) {
        let link = InlineNode(.link)
        link.destination = destination
        link.append(InlineNode(.text, text))
        root.append(link)
        pos = end
    }

    private mutating func parseRawHTML() -> Bool {
        guard let end = HTMLSyntax.scanInlineHTML(
            s, pos, cache: &htmlScanCache
        ) else {
            return false
        }
        root.append(InlineNode(.html, String(scalars: s[pos..<end])))
        pos = end
        return true
    }

    // MARK: - Conversion

    private static func convert(_ nodes: [InlineNode]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        var pendingText = ""
        for node in nodes {
            let inline: MarkdownInline
            if node.kind == .text || node.kind == .root {
                pendingText += node.literal
                continue
            }
            if !pendingText.isEmpty {
                result.append(.text(pendingText))
                pendingText = ""
            }
            switch node.kind {
            case .root, .text:
                continue
            case .softBreak: inline = .softBreak
            case .hardBreak: inline = .hardBreak
            case .code: inline = .code(node.literal)
            case .html: inline = .html(node.literal)
            case .emphasis: inline = .emphasis(convert(node.children))
            case .strong: inline = .strong(convert(node.children))
            case .strikethrough:
                inline = .strikethrough(convert(node.children))
            case .link:
                inline = .link(
                    destination: node.destination, title: node.title,
                    convert(node.children)
                )
            case .image:
                inline = .image(
                    source: node.destination, title: node.title,
                    alt: convert(node.children)
                )
            }
            result.append(inline)
        }
        if !pendingText.isEmpty { result.append(.text(pendingText)) }
        return result
    }
}
