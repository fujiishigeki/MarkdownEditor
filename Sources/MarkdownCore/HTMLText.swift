/// A single HTML tag, as found in `MarkdownInline.html`, broken into its
/// name and attributes so the preview can interpret common tags.
public struct HTMLTag: Equatable, Sendable {
    /// Lowercased tag name.
    public let name: String
    public let isClosing: Bool
    /// `<br/>`-style tags, and void elements such as `img` and `hr`.
    public let isSelfClosing: Bool
    /// Lowercased attribute names; values with entities decoded.
    public let attributes: [String: String]

    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "source", "track", "wbr",
    ]

    /// Parses `raw` if it is exactly one open or closing tag; returns
    /// `nil` for comments, declarations and anything else.
    public init?(_ raw: String) {
        let s = Array(raw.unicodeScalars)
        if let close = HTMLSyntax.scanCloseTag(s, 0), close.end == s.count {
            name = close.name.lowercased()
            isClosing = true
            isSelfClosing = false
            attributes = [:]
            return
        }
        guard let open = HTMLSyntax.scanOpenTag(s, 0), open.end == s.count
        else { return nil }
        name = open.name.lowercased()
        isClosing = false
        isSelfClosing = Self.voidElements.contains(name)
            || (s.count >= 2 && s[s.count - 2] == "/")
        attributes = Self.parseAttributes(
            Array(s[(1 + open.name.unicodeScalars.count)..<(s.count - 1)])
        )
    }

    private static func parseAttributes(_ s: Scalars) -> [String: String] {
        var result: [String: String] = [:]
        var index = 0
        func isSpace(_ c: Unicode.Scalar) -> Bool {
            c == " " || c == "\t" || c == "\n" || c == "\r"
        }
        while index < s.count {
            while index < s.count, isSpace(s[index]) || s[index] == "/" {
                index += 1
            }
            let nameStart = index
            while index < s.count, !isSpace(s[index]), s[index] != "=",
                  s[index] != "/" {
                index += 1
            }
            guard index > nameStart else { break }
            let name = String(scalars: s[nameStart..<index]).lowercased()
            while index < s.count, isSpace(s[index]) { index += 1 }
            var value = ""
            if index < s.count, s[index] == "=" {
                index += 1
                while index < s.count, isSpace(s[index]) { index += 1 }
                if index < s.count, s[index] == "\"" || s[index] == "'" {
                    let quote = s[index]
                    let valueStart = index + 1
                    index = valueStart
                    while index < s.count, s[index] != quote { index += 1 }
                    value = String(scalars: s[valueStart..<index])
                    index += 1
                } else {
                    let valueStart = index
                    while index < s.count, !isSpace(s[index]) { index += 1 }
                    value = String(scalars: s[valueStart..<index])
                }
            }
            result[name] = HTMLText.decodeEntities(value)
        }
        return result
    }
}

/// Turns the raw HTML of an HTML block into text and tag inlines that the
/// preview can style like any other inline content.
public enum HTMLText {
    private static let hiddenContentTags: Set<String> = [
        "script", "style", "head", "title", "template",
    ]

    /// Text runs have entities decoded and whitespace collapsed (except
    /// inside `<pre>`); tags become `.html`; comments, declarations and
    /// the content of `<script>` / `<style>` are dropped.
    public static func inlines(fromBlock html: String) -> [MarkdownInline] {
        let s = Array(html.unicodeScalars)
        var result: [MarkdownInline] = []
        var index = 0
        var textStart = 0
        var preDepth = 0
        var hiddenTag: String?
        var cache = HTMLSyntax.ScanCache()

        func flushText(upTo end: Int) {
            guard textStart < end, hiddenTag == nil else { return }
            var text = decodeEntities(String(scalars: s[textStart..<end]))
            if preDepth == 0 { text = collapseWhitespace(text) }
            if case let .text(previous)? = result.last {
                if preDepth == 0, previous.hasSuffix(" "),
                   text.hasPrefix(" ") {
                    text.removeFirst()
                }
                result[result.count - 1] = .text(previous + text)
            } else if !text.isEmpty {
                result.append(.text(text))
            }
        }

        while index < s.count {
            guard s[index] == "<",
                  let end = HTMLSyntax.scanInlineHTML(
                      s, index, cache: &cache
                  ) else {
                index += 1
                continue
            }
            flushText(upTo: index)
            let raw = String(scalars: s[index..<end])
            if let tag = HTMLTag(raw) {
                if let hidden = hiddenTag {
                    if tag.isClosing, tag.name == hidden { hiddenTag = nil }
                } else if hiddenContentTags.contains(tag.name) {
                    if !tag.isClosing, !tag.isSelfClosing {
                        hiddenTag = tag.name
                    }
                } else {
                    if tag.name == "pre" {
                        preDepth = max(0, preDepth + (tag.isClosing ? -1 : 1))
                    }
                    result.append(.html(raw))
                }
            } else if raw.hasPrefix("<![CDATA["), hiddenTag == nil {
                let content = s[(index + 9)..<max(index + 9, end - 3)]
                result.append(.text(String(scalars: content)))
            }
            index = end
            textStart = end
        }
        flushText(upTo: s.count)
        return result
    }

    /// Decodes HTML entity and numeric character references.
    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let s = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < s.count {
            if s[index] == "&",
               let (decoded, length) = MarkdownSyntax.entity(s, at: index) {
                result.append(contentsOf: decoded.unicodeScalars)
                index += length
            } else {
                result.append(s[index])
                index += 1
            }
        }
        return String(result)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        var result = ""
        var lastWasSpace = false
        for character in text {
            if character.isWhitespace {
                if !lastWasSpace { result.append(" ") }
                lastWasSpace = true
            } else {
                result.append(character)
                lastWasSpace = false
            }
        }
        return result
    }
}
