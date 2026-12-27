/// GFM "autolink" extension: bare `www.`, `http(s)://` and `ftp://`
/// links, and bare email addresses.
enum ExtendedAutolink {
    private static let schemes = ["http://", "https://", "ftp://"]
        .map { Array($0.unicodeScalars) }

    /// A link starting at `index`; returns its end and destination.
    static func match(_ s: Scalars, at index: Int) -> (Int, String)? {
        let c = s[index]
        guard c == "w" || c == "h" || c == "f" else { return nil }
        if index > 0 {
            let before = s[index - 1]
            guard before.isMarkdownWhitespace
                || "*_~(".unicodeScalars.contains(before) else { return nil }
        }
        var domainStart: Int?
        var prefix = ""
        if hasPrefix(s, index, Array("www.".unicodeScalars)) {
            domainStart = index
            prefix = "http://"
        } else {
            for scheme in schemes where hasPrefix(s, index, scheme) {
                domainStart = index + scheme.count
            }
        }
        guard let domainStart,
              let domainEnd = validDomainEnd(s, from: domainStart)
        else { return nil }
        var end = domainEnd
        while end < s.count, !s[end].isMarkdownWhitespace, s[end] != "<" {
            end += 1
        }
        end = trimTrailing(s, start: index, end: end)
        guard end > domainStart,
              validDomainEnd(s, from: domainStart, limit: end) != nil
        else { return nil }
        let text = String(scalars: s[index..<end])
        return (end, MarkdownSyntax.normalizeURI(prefix + text))
    }

    private static func hasPrefix(
        _ s: Scalars, _ index: Int, _ prefix: Scalars
    ) -> Bool {
        index + prefix.count <= s.count
            && Array(s[index..<(index + prefix.count)]) == prefix
    }

    private static func isDomainCharacter(_ c: Unicode.Scalar) -> Bool {
        c == "-" || c == "_" || c.properties.isAlphabetic
            || c.properties.numericType != nil
    }

    /// Segments of alphanumerics, `_` and `-` separated by periods, at
    /// least one period, and no `_` in the last two segments.
    private static func validDomainEnd(
        _ s: Scalars, from start: Int, limit: Int? = nil
    ) -> Int? {
        let limit = limit ?? s.count
        var index = start
        var segments: [Scalars] = [[]]
        while index < limit {
            let c = s[index]
            if c == "." {
                if index + 1 < limit, isDomainCharacter(s[index + 1]) {
                    segments.append([])
                } else {
                    break
                }
            } else if isDomainCharacter(c) {
                segments[segments.count - 1].append(c)
            } else {
                break
            }
            index += 1
        }
        guard segments.count >= 2, !segments[0].isEmpty,
              !segments.suffix(2).contains(where: { $0.contains("_") })
        else { return nil }
        return index
    }

    /// Removes trailing punctuation, unbalanced `)` and entity-like
    /// `&name;` endings.
    private static func trimTrailing(
        _ s: Scalars, start: Int, end: Int
    ) -> Int {
        var end = end
        while end > start {
            let last = s[end - 1]
            if "?!.,:*_~'\"".unicodeScalars.contains(last) {
                end -= 1
            } else if last == ")" {
                let slice = s[start..<end]
                let opens = slice.filter { $0 == "(" }.count
                let closes = slice.filter { $0 == ")" }.count
                guard closes > opens else { break }
                end -= 1
            } else if last == ";" {
                var index = end - 2
                while index >= start, s[index].isASCIIAlphanumeric {
                    index -= 1
                }
                guard index >= start, index < end - 2, s[index] == "&"
                else { break }
                end = index
            } else {
                break
            }
        }
        return end
    }

    // MARK: - Email

    /// Splits text nodes (outside links) at bare email addresses.
    static func linkifyEmails(_ inlines: [MarkdownInline])
        -> [MarkdownInline]
    {
        inlines.flatMap { inline -> [MarkdownInline] in
            switch inline {
            case let .text(text):
                return linkifyEmails(in: text)
            case let .emphasis(children):
                return [.emphasis(linkifyEmails(children))]
            case let .strong(children):
                return [.strong(linkifyEmails(children))]
            case let .strikethrough(children):
                return [.strikethrough(linkifyEmails(children))]
            default:
                return [inline]
            }
        }
    }

    private static func isLocalCharacter(_ c: Unicode.Scalar) -> Bool {
        c.isASCIIAlphanumeric || ".-_+".unicodeScalars.contains(c)
    }

    private static func linkifyEmails(in text: String) -> [MarkdownInline] {
        let s = Array(text.unicodeScalars)
        guard s.contains("@") else { return [.text(text)] }
        var result: [MarkdownInline] = []
        var textStart = 0
        var index = 0
        while index < s.count {
            guard s[index] == "@" else {
                index += 1
                continue
            }
            var localStart = index
            while localStart > textStart, isLocalCharacter(s[localStart - 1]) {
                localStart -= 1
            }
            var end = index + 1
            while end < s.count,
                  s[end].isASCIIAlphanumeric
                    || ".-_".unicodeScalars.contains(s[end]) {
                end += 1
            }
            while end > index + 1, s[end - 1] == "." { end -= 1 }
            let domain = s[(index + 1)..<end]
            let valid = localStart < index && !domain.isEmpty
                && domain.contains(".")
                && domain.last != "-" && domain.last != "_"
                && !domain.split(separator: ".",
                                 omittingEmptySubsequences: false)
                    .contains(where: \.isEmpty)
            guard valid else {
                index += 1
                continue
            }
            if localStart > textStart {
                let text = String(scalars: s[textStart..<localStart])
                result.append(.text(text))
            }
            let email = String(scalars: s[localStart..<end])
            result.append(.link(
                destination: MarkdownSyntax.normalizeURI("mailto:" + email),
                title: nil, [.text(email)]
            ))
            textStart = end
            index = end
        }
        if textStart < s.count {
            result.append(.text(String(scalars: s[textStart...])))
        }
        return result
    }
}
