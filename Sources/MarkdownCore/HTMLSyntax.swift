/// Recognizers for raw HTML as defined by the CommonMark spec: inline
/// raw HTML and the start / end conditions of the seven HTML block kinds.
enum HTMLSyntax {
    /// Remembers, per terminator, a position after which it does not
    /// occur, so repeated unclosed constructs scan the input only once.
    struct ScanCache {
        fileprivate var absentFrom: [String: Int] = [:]
    }
    private static func isTagWhitespace(_ c: Unicode.Scalar) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}"
    }

    private static func skipWhitespace(_ s: Scalars, _ index: Int) -> Int {
        var index = index
        while index < s.count, isTagWhitespace(s[index]) { index += 1 }
        return index
    }

    /// Tag name: ASCII letter followed by letters, digits or `-`.
    private static func scanTagName(_ s: Scalars, _ index: Int) -> Int? {
        guard index < s.count, s[index].isASCIILetter else { return nil }
        var index = index + 1
        while index < s.count,
              s[index].isASCIIAlphanumeric || s[index] == "-" {
            index += 1
        }
        return index
    }

    private static func scanAttributeName(_ s: Scalars, _ index: Int)
        -> Int?
    {
        guard index < s.count,
              s[index].isASCIILetter || s[index] == "_" || s[index] == ":"
        else { return nil }
        var index = index + 1
        while index < s.count,
              s[index].isASCIIAlphanumeric
                || "_.:-".unicodeScalars.contains(s[index]) {
            index += 1
        }
        return index
    }

    private static func scanAttributeValue(
        _ s: Scalars, _ index: Int, _ cache: inout ScanCache
    ) -> Int? {
        guard index < s.count else { return nil }
        let first = s[index]
        if first == "'" || first == "\"" {
            return find(s, String(first), from: index + 1, &cache)
        }
        var end = index
        while end < s.count {
            let c = s[end]
            if c.value <= 0x20 || "\"'=<>`".unicodeScalars.contains(c) {
                break
            }
            end += 1
        }
        return end > index ? end : nil
    }

    /// `<name attr="v" …>` or `<name … />`; returns the end index and the
    /// tag name.
    static func scanOpenTag(_ s: Scalars, _ start: Int)
        -> (end: Int, name: String)?
    {
        var cache = ScanCache()
        return scanOpenTag(s, start, &cache)
    }

    static func scanOpenTag(
        _ s: Scalars, _ start: Int, _ cache: inout ScanCache
    ) -> (end: Int, name: String)? {
        guard start < s.count, s[start] == "<",
              let nameEnd = scanTagName(s, start + 1) else { return nil }
        let name = String(scalars: s[(start + 1)..<nameEnd])
        var index = nameEnd
        while true {
            let afterSpace = skipWhitespace(s, index)
            guard afterSpace > index,
                  let attributeEnd = scanAttributeName(s, afterSpace)
            else { break }
            index = attributeEnd
            let beforeEquals = skipWhitespace(s, index)
            if beforeEquals < s.count, s[beforeEquals] == "=" {
                let valueStart = skipWhitespace(s, beforeEquals + 1)
                guard let valueEnd = scanAttributeValue(
                    s, valueStart, &cache
                )
                else { return nil }
                index = valueEnd
            }
        }
        index = skipWhitespace(s, index)
        if index < s.count, s[index] == "/" { index += 1 }
        guard index < s.count, s[index] == ">" else { return nil }
        return (index + 1, name)
    }

    /// `</name >`; returns the end index and the tag name.
    static func scanCloseTag(_ s: Scalars, _ start: Int)
        -> (end: Int, name: String)?
    {
        guard start + 1 < s.count, s[start] == "<", s[start + 1] == "/",
              let nameEnd = scanTagName(s, start + 2) else { return nil }
        let index = skipWhitespace(s, nameEnd)
        guard index < s.count, s[index] == ">" else { return nil }
        return (index + 1, String(scalars: s[(start + 2)..<nameEnd]))
    }

    private static func hasPrefix(
        _ s: Scalars, _ index: Int, _ prefix: String
    ) -> Bool {
        var index = index
        for scalar in prefix.unicodeScalars {
            guard index < s.count, s[index] == scalar else { return false }
            index += 1
        }
        return true
    }

    /// The index just past the first `needle` at or after `start`.
    private static func find(
        _ s: Scalars, _ needle: String, from start: Int
    ) -> Int? {
        let needle = Array(needle.unicodeScalars)
        var index = start
        search: while index + needle.count <= s.count {
            for offset in needle.indices
            where s[index + offset] != needle[offset] {
                index += 1
                continue search
            }
            return index + needle.count
        }
        return nil
    }

    private static func find(
        _ s: Scalars, _ needle: String, from start: Int,
        _ cache: inout ScanCache
    ) -> Int? {
        if let absent = cache.absentFrom[needle], start >= absent {
            return nil
        }
        let result = find(s, needle, from: start)
        if result == nil {
            cache.absentFrom[needle] = min(
                start, cache.absentFrom[needle] ?? .max
            )
        }
        return result
    }

    /// Any inline raw HTML at `start` (which must be `<`); returns the
    /// end index.
    static func scanInlineHTML(_ s: Scalars, _ start: Int) -> Int? {
        var cache = ScanCache()
        return scanInlineHTML(s, start, cache: &cache)
    }

    static func scanInlineHTML(
        _ s: Scalars, _ start: Int, cache: inout ScanCache
    ) -> Int? {
        if let tag = scanOpenTag(s, start, &cache) { return tag.end }
        if let tag = scanCloseTag(s, start) { return tag.end }
        if hasPrefix(s, start, "<!--") {
            if hasPrefix(s, start + 4, ">") { return start + 5 }
            if hasPrefix(s, start + 4, "->") { return start + 6 }
            return find(s, "-->", from: start + 4, &cache)
        }
        if hasPrefix(s, start, "<?") {
            return find(s, "?>", from: start + 2, &cache)
        }
        if hasPrefix(s, start, "<![CDATA[") {
            return find(s, "]]>", from: start + 9, &cache)
        }
        if hasPrefix(s, start, "<!"), start + 2 < s.count,
           s[start + 2].isASCIILetter {
            return find(s, ">", from: start + 3, &cache)
        }
        return nil
    }

    private static let rawTextTags: Set<String> = [
        "script", "pre", "textarea", "style",
    ]

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote",
        "body", "caption", "center", "col", "colgroup", "dd", "details",
        "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption",
        "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3",
        "h4", "h5", "h6", "head", "header", "hr", "html", "iframe",
        "legend", "li", "link", "main", "menu", "menuitem", "nav",
        "noframes", "ol", "optgroup", "option", "p", "param", "search",
        "section", "summary", "table", "tbody", "td", "tfoot", "th",
        "thead", "title", "tr", "track", "ul",
    ]

    /// The HTML block kind (1–7) that `line` (starting at `<`) opens, or
    /// `nil`. Kind 7 cannot interrupt a paragraph.
    static func blockStartKind(
        _ line: Scalars, canInterruptParagraph: Bool
    ) -> Int? {
        guard line.first == "<" else { return nil }
        // Kind 1: <script, <pre, <textarea, <style
        var nameEnd = 1
        while nameEnd < line.count, line[nameEnd].isASCIILetter {
            nameEnd += 1
        }
        let name = String(scalars: line[1..<nameEnd]).lowercased()
        if rawTextTags.contains(name) {
            if nameEnd == line.count || line[nameEnd] == ">"
                || isTagWhitespace(line[nameEnd]) {
                return 1
            }
        }
        if hasPrefix(line, 0, "<!--") { return 2 }
        if hasPrefix(line, 0, "<?") { return 3 }
        if hasPrefix(line, 0, "<![CDATA[") { return 5 }
        if hasPrefix(line, 0, "<!"), line.count > 2,
           line[2].isASCIILetter {
            return 4
        }
        // Kind 6: known block-level tag names.
        let nameStart = hasPrefix(line, 0, "</") ? 2 : 1
        var blockNameEnd = nameStart
        while blockNameEnd < line.count,
              line[blockNameEnd].isASCIIAlphanumeric {
            blockNameEnd += 1
        }
        let blockName = String(scalars: line[nameStart..<blockNameEnd])
            .lowercased()
        if blockTags.contains(blockName) {
            if blockNameEnd == line.count
                || isTagWhitespace(line[blockNameEnd])
                || line[blockNameEnd] == ">"
                || hasPrefix(line, blockNameEnd, "/>") {
                return 6
            }
        }
        // Kind 7: a complete open or closing tag alone on the line.
        guard canInterruptParagraph else { return nil }
        let tag = scanOpenTag(line, 0) ?? scanCloseTag(line, 0)
        guard let tag, !rawTextTags.contains(tag.name.lowercased())
        else { return nil }
        let rest = line[tag.end...]
        return rest.allSatisfy { $0.isSpaceOrTab } ? 7 : nil
    }

    /// Whether `line` satisfies the end condition of HTML block kinds 1–5.
    static func blockEnds(kind: Int, line: Scalars) -> Bool {
        switch kind {
        case 1:
            let lower = Array(
                String(scalars: line).lowercased().unicodeScalars
            )
            return rawTextTags.contains { find(lower, "</\($0)>", from: 0)
                != nil }
        case 2: return find(line, "-->", from: 0) != nil
        case 3: return find(line, "?>", from: 0) != nil
        case 4: return line.contains(">")
        case 5: return find(line, "]]>", from: 0) != nil
        default: return false
        }
    }
}
