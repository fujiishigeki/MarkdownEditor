import Foundation

/// The parser works on Unicode scalars (code points), as the CommonMark
/// spec is defined in terms of code points.
typealias Scalars = [Unicode.Scalar]

extension String {
    init(scalars: some Sequence<Unicode.Scalar>) {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self = String(view)
    }
}

extension Unicode.Scalar {
    var isSpaceOrTab: Bool { self == " " || self == "\t" }

    var isASCIIDigit: Bool { ("0"..."9").contains(self) }

    var isASCIILetter: Bool {
        ("a"..."z").contains(self) || ("A"..."Z").contains(self)
    }

    var isASCIIAlphanumeric: Bool { isASCIILetter || isASCIIDigit }

    var isASCIIHexDigit: Bool {
        isASCIIDigit || ("a"..."f").contains(self)
            || ("A"..."F").contains(self)
    }

    var isASCIIPunctuation: Bool {
        switch value {
        case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E: true
        default: false
        }
    }

    /// CommonMark "Unicode whitespace character": Zs, tab, LF, FF, CR.
    var isMarkdownWhitespace: Bool {
        switch value {
        case 0x09, 0x0A, 0x0C, 0x0D: true
        default: properties.generalCategory == .spaceSeparator
        }
    }

    /// CommonMark "Unicode punctuation character": P or S categories.
    var isMarkdownPunctuation: Bool {
        if isASCIIPunctuation { return true }
        switch properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation,
             .closePunctuation, .initialPunctuation, .finalPunctuation,
             .otherPunctuation, .mathSymbol, .currencySymbol,
             .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }
}

struct LinkReference: Sendable {
    let destination: String
    let title: String?
}

/// Scanners shared by the block parser (link reference definitions) and
/// the inline parser (links and images).
enum MarkdownSyntax {
    /// Skips spaces and tabs, at most one line ending, then spaces and
    /// tabs again.
    static func skipSpacesAndNewline(_ s: Scalars, _ pos: inout Int) {
        while pos < s.count, s[pos].isSpaceOrTab { pos += 1 }
        if pos < s.count, s[pos] == "\n" {
            pos += 1
            while pos < s.count, s[pos].isSpaceOrTab { pos += 1 }
        }
    }

    /// Length of the link label (brackets included) at `pos`, or 0.
    static func linkLabelLength(_ s: Scalars, at pos: Int) -> Int {
        guard pos < s.count, s[pos] == "[" else { return 0 }
        var index = pos + 1
        while index < s.count {
            switch s[index] {
            case "\\":
                guard index + 1 < s.count else { return 0 }
                index += 2
            case "[":
                return 0
            case "]":
                return index - pos - 1 <= 999 ? index - pos + 1 : 0
            default:
                index += 1
            }
        }
        return 0
    }

    /// Normalizes a label (without brackets) for reference matching:
    /// trim, collapse whitespace, Unicode case fold.
    static func normalizeLabel(_ label: some Sequence<Unicode.Scalar>)
        -> String
    {
        var result = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in label {
            if scalar == " " || scalar == "\t" || scalar == "\n"
                || scalar == "\r" {
                pendingSpace = !result.isEmpty
            } else {
                if pendingSpace { result.append(" ") }
                pendingSpace = false
                result.append(scalar)
            }
        }
        return String(result).lowercased().uppercased()
    }

    /// Parses a link destination at `pos`; returns it unescaped and
    /// URL-normalized, or `nil` (leaving `pos` unchanged).
    static func linkDestination(_ s: Scalars, _ pos: inout Int) -> String? {
        if pos < s.count, s[pos] == "<" {
            var index = pos + 1
            while index < s.count {
                let c = s[index]
                if c == ">" {
                    let raw = s[(pos + 1)..<index]
                    pos = index + 1
                    return normalizeURI(unescape(raw))
                }
                if c == "<" || c == "\n" { return nil }
                if c == "\\" {
                    guard index + 1 < s.count, s[index + 1] != "\n"
                    else { return nil }
                    index += 2
                } else {
                    index += 1
                }
            }
            return nil
        }
        let start = pos
        var index = pos
        var openParens = 0
        while index < s.count {
            let c = s[index]
            if c == "\\", index + 1 < s.count,
               s[index + 1].isASCIIPunctuation {
                index += 2
            } else if c == "(" {
                // The spec allows a nesting limit; this keeps runs of
                // unclosed "(" from making link parsing quadratic.
                openParens += 1
                if openParens > 32 { return nil }
                index += 1
            } else if c == ")" {
                if openParens < 1 { break }
                openParens -= 1
                index += 1
            } else if c.value <= 0x20 || c.value == 0x7F {
                break
            } else {
                index += 1
            }
        }
        if index == start, !(index < s.count && s[index] == ")") {
            return nil
        }
        guard openParens == 0 else { return nil }
        pos = index
        return normalizeURI(unescape(s[start..<index]))
    }

    /// Parses a link title (`"…"`, `'…'` or `(…)`) at `pos`.
    static func linkTitle(_ s: Scalars, _ pos: inout Int) -> String? {
        guard pos < s.count else { return nil }
        let closing: Unicode.Scalar
        switch s[pos] {
        case "\"": closing = "\""
        case "'": closing = "'"
        case "(": closing = ")"
        default: return nil
        }
        var index = pos + 1
        while index < s.count {
            let c = s[index]
            if c == "\\", index + 1 < s.count {
                index += 2
            } else if c == closing {
                let title = unescape(s[(pos + 1)..<index])
                pos = index + 1
                return title
            } else if closing == ")" && c == "(" {
                return nil
            } else {
                index += 1
            }
        }
        return nil
    }

    /// Resolves backslash escapes and entity references.
    static func unescape(_ s: some Collection<Unicode.Scalar>) -> String {
        let s = Array(s)
        guard s.contains("\\") || s.contains("&") else {
            return String(scalars: s)
        }
        var result = String.UnicodeScalarView()
        var index = 0
        while index < s.count {
            let c = s[index]
            if c == "\\", index + 1 < s.count,
               s[index + 1].isASCIIPunctuation {
                result.append(s[index + 1])
                index += 2
            } else if c == "&",
                      let (decoded, length) = entity(s, at: index) {
                result.append(contentsOf: decoded.unicodeScalars)
                index += length
            } else {
                result.append(c)
                index += 1
            }
        }
        return String(result)
    }

    /// Decodes an entity or numeric character reference at `pos`
    /// (which must be `&`). Returns the text and the length consumed.
    static func entity(_ s: Scalars, at pos: Int) -> (String, Int)? {
        var index = pos + 1
        guard index < s.count else { return nil }
        if s[index] == "#" {
            index += 1
            let isHex = index < s.count && (s[index] == "x" || s[index] == "X")
            if isHex { index += 1 }
            let digitsStart = index
            while index < s.count,
                  isHex ? s[index].isASCIIHexDigit : s[index].isASCIIDigit {
                index += 1
            }
            let count = index - digitsStart
            guard count >= 1, count <= (isHex ? 6 : 7),
                  index < s.count, s[index] == ";" else { return nil }
            let digits = String(scalars: s[digitsStart..<index])
            let value = UInt32(digits, radix: isHex ? 16 : 10) ?? 0
            let scalar = value == 0
                ? nil : Unicode.Scalar(value)
            return (String(scalar ?? "\u{FFFD}"), index + 1 - pos)
        }
        let nameStart = index
        guard s[index].isASCIILetter else { return nil }
        while index < s.count, s[index].isASCIIAlphanumeric,
              index - nameStart < 32 {
            index += 1
        }
        guard index - nameStart >= 2, index < s.count, s[index] == ";",
              let decoded = HTMLEntities.decode(
                  String(scalars: s[nameStart..<index])
              ) else { return nil }
        return (decoded, index + 1 - pos)
    }

    private static let uriSafe = Set(
        ";/?:@&=+$,-_.!~*'()#".unicodeScalars
    )

    /// Percent-encodes characters that are not allowed in a URL, leaving
    /// existing `%XX` escapes intact (like commonmark.js / mdurl).
    static func normalizeURI(_ uri: String) -> String {
        let scalars = Array(uri.unicodeScalars)
        var result = ""
        var index = 0
        while index < scalars.count {
            let c = scalars[index]
            if c.isASCIIAlphanumeric || uriSafe.contains(c) {
                result.unicodeScalars.append(c)
            } else if c == "%", index + 2 < scalars.count,
                      scalars[index + 1].isASCIIHexDigit,
                      scalars[index + 2].isASCIIHexDigit {
                result.unicodeScalars.append(c)
            } else {
                for byte in String(c).utf8 {
                    result += String(format: "%%%02X", byte)
                }
            }
            index += 1
        }
        return result
    }
}
