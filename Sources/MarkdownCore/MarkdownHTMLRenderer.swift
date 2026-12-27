/// Renders parsed Markdown as HTML in the exact format of the CommonMark
/// reference implementations, so the parser can be checked against the
/// spec examples.
public enum MarkdownHTMLRenderer {
    public static func render(_ blocks: [MarkdownBlock]) -> String {
        var output = HTMLOutput()
        for block in blocks {
            render(block, tight: false, into: &output)
        }
        return output.text
    }

    private struct HTMLOutput {
        var text = ""

        /// Starts a new line unless already at the start of one.
        mutating func newline() {
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        }

        mutating func append(_ string: String) {
            text += string
        }
    }

    static func escape(_ string: String) -> String {
        var result = ""
        result.reserveCapacity(string.utf8.count)
        for character in string {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.append(character)
            }
        }
        return result
    }

    private static func render(
        _ block: MarkdownBlock, tight: Bool, into output: inout HTMLOutput
    ) {
        switch block {
        case let .paragraph(inlines):
            if tight {
                output.append(render(inlines))
            } else {
                output.newline()
                output.append("<p>" + render(inlines) + "</p>")
                output.newline()
            }
        case let .heading(level, inlines):
            output.newline()
            output.append("<h\(level)>" + render(inlines) + "</h\(level)>")
            output.newline()
        case .thematicBreak:
            output.newline()
            output.append("<hr />")
            output.newline()
        case let .codeBlock(info, code):
            output.newline()
            let language = info?.split(whereSeparator: {
                $0 == " " || $0 == "\t"
            }).first
            if let language {
                let name = escape(String(language))
                output.append("<pre><code class=\"language-\(name)\">")
            } else {
                output.append("<pre><code>")
            }
            output.append(escape(code) + "</code></pre>")
            output.newline()
        case let .htmlBlock(html):
            output.newline()
            output.append(html)
            output.newline()
        case let .blockQuote(children):
            output.newline()
            output.append("<blockquote>")
            output.newline()
            for child in children {
                render(child, tight: false, into: &output)
            }
            output.newline()
            output.append("</blockquote>")
            output.newline()
        case let .list(list):
            renderList(list, into: &output)
        case let .table(table):
            renderTable(table, into: &output)
        }
    }

    private static func renderList(
        _ list: MarkdownList, into output: inout HTMLOutput
    ) {
        let tag: String
        output.newline()
        switch list.kind {
        case .bullet:
            tag = "ul"
            output.append("<ul>")
        case let .ordered(start):
            tag = "ol"
            output.append(start == 1 ? "<ol>" : "<ol start=\"\(start)\">")
        }
        output.newline()
        for item in list.items {
            output.append("<li>")
            if let checked = item.isChecked {
                let state = checked ? "checked=\"\" " : ""
                output.append(
                    "<input \(state)disabled=\"\" type=\"checkbox\"> "
                )
            }
            for child in item.blocks {
                render(child, tight: list.isTight, into: &output)
            }
            output.append("</li>")
            output.newline()
        }
        output.newline()
        output.append("</\(tag)>")
        output.newline()
    }

    private static func renderTable(
        _ table: MarkdownTable, into output: inout HTMLOutput
    ) {
        func cell(_ tag: String, _ index: Int, _ inlines: [MarkdownInline])
            -> String
        {
            let align: String
            switch table.alignments[index] {
            case .none: align = ""
            case .left: align = " align=\"left\""
            case .center: align = " align=\"center\""
            case .right: align = " align=\"right\""
            }
            return "<\(tag)\(align)>\(render(inlines))</\(tag)>\n"
        }
        output.newline()
        output.append("<table>\n<thead>\n<tr>\n")
        for (index, inlines) in table.header.enumerated() {
            output.append(cell("th", index, inlines))
        }
        output.append("</tr>\n</thead>\n")
        if !table.rows.isEmpty {
            output.append("<tbody>\n")
            for row in table.rows {
                output.append("<tr>\n")
                for index in table.header.indices {
                    let content = index < row.count ? row[index] : []
                    output.append(cell("td", index, content))
                }
                output.append("</tr>\n")
            }
            output.append("</tbody>\n")
        }
        output.append("</table>\n")
    }

    static func render(_ inlines: [MarkdownInline]) -> String {
        inlines.map(render).joined()
    }

    private static func render(_ inline: MarkdownInline) -> String {
        switch inline {
        case let .text(text):
            return escape(text)
        case .softBreak:
            return "\n"
        case .hardBreak:
            return "<br />\n"
        case let .code(code):
            return "<code>" + escape(code) + "</code>"
        case let .html(html):
            return html
        case let .emphasis(children):
            return "<em>" + render(children) + "</em>"
        case let .strong(children):
            return "<strong>" + render(children) + "</strong>"
        case let .strikethrough(children):
            return "<del>" + render(children) + "</del>"
        case let .link(destination, title, children):
            var html = "<a href=\"" + escape(destination) + "\""
            if let title, !title.isEmpty {
                html += " title=\"" + escape(title) + "\""
            }
            return html + ">" + render(children) + "</a>"
        case let .image(source, title, alt):
            var html = "<img src=\"" + escape(source) + "\" alt=\""
                + escape(alt.plainText) + "\""
            if let title, !title.isEmpty {
                html += " title=\"" + escape(title) + "\""
            }
            return html + " />"
        }
    }
}
