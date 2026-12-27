import AppKit
import MarkdownCore
import SwiftUI

extension EnvironmentValues {
    /// Directory used to resolve relative links and image paths.
    @Entry var markdownBaseURL: URL?
    /// Nesting depth of bullet lists (selects the bullet glyph).
    @Entry var markdownListDepth = 0
}

/// Renders parsed Markdown blocks as SwiftUI. Kept separate from parsing so
/// the parser stays pure and testable without SwiftUI.
struct MarkdownPreview: View {
    let blocks: [MarkdownBlock]
    /// The document's directory, for relative image paths and links.
    let baseURL: URL?

    var body: some View {
        if blocks.isEmpty {
            ContentUnavailableView(
                Localization.text("No Preview"),
                systemImage: "doc.text",
                description: Text(Localization.text(
                    "Enter Markdown in the editor on the left."
                ))
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            BlockStack(blocks: blocks, spacing: 16)
                .environment(\.markdownBaseURL, baseURL)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.openURL, OpenURLAction { url in
                    switch PreviewPolicy.action(for: url) {
                    case .open: return .systemAction
                    case .reveal:
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                        return .handled
                    case .block: return .discarded
                    }
                })
                .textSelection(.enabled)
        }
    }
}

/// A vertical stack of blocks.
private struct BlockStack: View {
    let blocks: [MarkdownBlock]
    let spacing: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
    }
}

private struct BlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case let .paragraph(inlines):
            InlineContentView(inlines: inlines, font: .body)

        case let .heading(level, inlines):
            VStack(alignment: .leading, spacing: 6) {
                InlineContentView(inlines: inlines, font: headingFont(level))
                if level <= 2 { Divider() }
            }
            .padding(.top, level == 1 ? 0 : 8)

        case .thematicBreak:
            Divider()

        case let .codeBlock(info, code):
            CodeBlockView(info: info, code: code)

        case let .htmlBlock(html):
            InlineContentView(
                inlines: HTMLText.inlines(fromBlock: html), font: .body
            )

        case let .blockQuote(children):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(.tint)
                    .frame(width: 3)
                BlockStack(blocks: children, spacing: 8)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 4)

        case let .list(list):
            ListBlockView(list: list)

        case let .table(table):
            TableBlockView(table: table)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .largeTitle.bold()
        case 2: .title.bold()
        case 3: .title2.bold()
        case 4: .title3.bold()
        case 5: .headline
        default: .subheadline.bold()
        }
    }
}

private struct CodeBlockView: View {
    let info: String?
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let language = info?.split(separator: " ").first {
                Text(language)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code.hasSuffix("\n") ? String(code.dropLast()) : code)
                    .font(.system(.body, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Lists

private struct ListBlockView: View {
    let list: MarkdownList
    @Environment(\.markdownListDepth) private var depth

    var body: some View {
        let spacing: CGFloat = list.isTight ? 4 : 10
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(list.items.enumerated()), id: \.offset) {
                index, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    marker(index: index, item: item)
                        .frame(minWidth: 18, alignment: .trailing)
                    BlockStack(blocks: item.blocks, spacing: spacing)
                }
            }
        }
        .environment(\.markdownListDepth, depth + 1)
    }

    @ViewBuilder
    private func marker(index: Int, item: MarkdownListItem) -> some View {
        if let checked = item.isChecked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? Color.accentColor : .secondary)
        } else {
            switch list.kind {
            case let .ordered(start):
                Text("\(start + index).")
                    .monospacedDigit()
            case .bullet:
                Text(["•", "◦", "▪"][depth % 3])
            }
        }
    }
}

// MARK: - Tables

private struct TableBlockView: View {
    let table: MarkdownTable

    // Grid fills short rows implicitly. Bound its rectangular layout.
    private var columnCount: Int { min(table.header.count, 10_000) }
    private var rowCount: Int {
        min(table.rows.count, 10_000 / max(1, columnCount) - 1)
    }

    var body: some View {
        if columnCount < table.header.count || rowCount < table.rows.count {
            Text(Localization.text("Table preview truncated"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(
                alignment: .leading, horizontalSpacing: 16,
                verticalSpacing: 6
            ) {
                GridRow {
                    ForEach(0..<columnCount, id: \.self) { index in
                        InlineContentView(
                            inlines: table.header[index], font: .body.bold()
                        )
                            .gridColumnAlignment(alignment(index))
                    }
                }
                ForEach(0..<rowCount, id: \.self) { index in
                    let row = table.rows[index]
                    Divider()
                        .gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) {
                            _, cell in
                            InlineContentView(inlines: cell, font: .body)
                        }
                    }
                }
            }
            .padding(10)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.secondary.opacity(0.3))
        )
    }

    private func alignment(_ column: Int) -> HorizontalAlignment {
        switch table.alignments[column] {
        case .none, .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }
}

// MARK: - Inline content

/// Inline content as styled text, with images laid out between text runs.
private struct InlineContentView: View {
    let inlines: [MarkdownInline]
    let font: Font
    @Environment(\.markdownBaseURL) private var baseURL

    var body: some View {
        let segments = InlineRenderer(baseFont: font, baseURL: baseURL)
            .segments(for: inlines)
        if segments.count == 1, case let .text(text) = segments[0] {
            Text(text)
        } else if !segments.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(groups(segments).enumerated()), id: \.offset) {
                    _, group in
                    switch group {
                    case let .text(text):
                        Text(text)
                    case let .images(images):
                        FlowLayout(spacing: 4) {
                            ForEach(Array(images.enumerated()), id: \.offset) {
                                _, image in
                                MarkdownImageView(image: image)
                            }
                        }
                    }
                }
            }
        }
    }

    private enum Group {
        case text(AttributedString)
        case images([InlineImage])
    }

    /// Merges consecutive images (ignoring whitespace between them) so
    /// badges and the like flow on one line.
    private func groups(_ segments: [InlineSegment]) -> [Group] {
        var result: [Group] = []
        var pending: [InlineImage] = []
        for segment in segments {
            switch segment {
            case var .text(text):
                // Text split around images loses its edge whitespace.
                while text.characters.first?.isWhitespace == true {
                    let start = text.startIndex
                    text.removeSubrange(
                        start..<text.index(afterCharacter: start)
                    )
                }
                while text.characters.last?.isWhitespace == true {
                    let end = text.index(beforeCharacter: text.endIndex)
                    text.removeSubrange(end..<text.endIndex)
                }
                if text.characters.isEmpty { continue }
                if !pending.isEmpty {
                    result.append(.images(pending))
                    pending = []
                }
                result.append(.text(text))
            case let .image(image):
                pending.append(image)
            }
        }
        if !pending.isEmpty { result.append(.images(pending)) }
        return result
    }
}

struct InlineImage {
    let url: URL?
    let alt: String
    let title: String?
    let link: URL?
}

enum InlineSegment {
    case text(AttributedString)
    case image(InlineImage)
}

/// Flattens inlines into attributed text, interpreting common inline HTML
/// tags (`<b>`, `<br>`, `<a href>`, `<img>`, `<kbd>` …) as styles.
private struct InlineRenderer {
    let baseFont: Font
    let baseURL: URL?

    private struct Style {
        var bold = false
        var italic = false
        var strikethrough = false
        var underline = false
        var code = false
        var highlight = false
        var baselineOffset: CGFloat = 0
        var link: URL?
        var isLink = false
    }

    private final class State {
        var segments: [InlineSegment] = []
        var htmlStack: [(name: String, style: Style)] = []
    }

    func segments(for inlines: [MarkdownInline]) -> [InlineSegment] {
        let state = State()
        render(inlines, style: Style(), state: state)
        // Trim whitespace left by HTML block tags at the edges.
        if case var .text(first)? = state.segments.first {
            while first.characters.first?.isNewline == true {
                let start = first.startIndex
                let next = first.index(afterCharacter: start)
                first.removeSubrange(start..<next)
            }
            state.segments[0] = .text(first)
        }
        if case var .text(last)? = state.segments.last {
            while last.characters.last?.isWhitespace == true {
                let end = last.index(beforeCharacter: last.endIndex)
                last.removeSubrange(end..<last.endIndex)
            }
            state.segments[state.segments.count - 1] = .text(last)
        }
        return state.segments.filter {
            if case let .text(text) = $0 { return !text.characters.isEmpty }
            return true
        }
    }

    func resolve(_ destination: String) -> URL? {
        guard !destination.hasPrefix("#") else { return nil }
        if let url = URL(string: destination), url.scheme != nil {
            return url
        }
        if let baseURL {
            return URL(string: destination, relativeTo: baseURL)?
                .absoluteURL
        }
        return nil
    }

    private func append(_ string: String, _ style: Style, _ state: State) {
        var segment = AttributedString(string)
        var font = style.code ? baseFont.monospaced() : baseFont
        if style.bold { font = font.bold() }
        if style.italic { font = font.italic() }
        segment.font = font
        if style.strikethrough { segment.strikethroughStyle = .single }
        if style.underline || style.isLink {
            segment.underlineStyle = .single
        }
        if style.code {
            segment.backgroundColor = Color.secondary.opacity(0.15)
        }
        if style.highlight {
            segment.backgroundColor = Color.yellow.opacity(0.35)
        }
        if style.baselineOffset != 0 {
            segment.baselineOffset = style.baselineOffset
        }
        if style.isLink {
            segment.link = style.link
            segment.foregroundColor = Color(nsColor: .linkColor)
        }
        if case var .text(previous)? = state.segments.last {
            previous.append(segment)
            state.segments[state.segments.count - 1] = .text(previous)
        } else {
            state.segments.append(.text(segment))
        }
    }

    /// Ensures the text so far ends with a line break (for block tags).
    private func breakLine(_ style: Style, _ state: State) {
        guard case let .text(text)? = state.segments.last,
              let last = text.characters.last, !last.isNewline
        else { return }
        append("\n", style, state)
    }

    private func render(
        _ inlines: [MarkdownInline], style: Style, state: State
    ) {
        for inline in inlines {
            let current = state.htmlStack.last?.style ?? style
            switch inline {
            case let .text(text):
                append(text, current, state)
            case .softBreak:
                append(" ", current, state)
            case .hardBreak:
                append("\n", current, state)
            case let .code(code):
                var codeStyle = current
                codeStyle.code = true
                append(code, codeStyle, state)
            case let .emphasis(children):
                var inner = current
                inner.italic = true
                renderNested(children, inner, state)
            case let .strong(children):
                var inner = current
                inner.bold = true
                renderNested(children, inner, state)
            case let .strikethrough(children):
                var inner = current
                inner.strikethrough = true
                renderNested(children, inner, state)
            case let .link(destination, _, children):
                var inner = current
                inner.isLink = true
                inner.link = resolve(destination)
                renderNested(children, inner, state)
            case let .image(source, title, alt):
                state.segments.append(.image(InlineImage(
                    url: resolve(source), alt: alt.plainText, title: title,
                    link: current.isLink ? current.link : nil
                )))
            case let .html(raw):
                if let tag = HTMLTag(raw) {
                    applyTag(tag, current, state)
                }
            }
        }
    }

    /// Renders children with `style`, isolating any HTML tags they open.
    private func renderNested(
        _ children: [MarkdownInline], _ style: Style, _ state: State
    ) {
        let saved = state.htmlStack
        state.htmlStack = []
        render(children, style: style, state: state)
        state.htmlStack = saved
    }

    private static let blockTags: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol",
        "table", "tr", "blockquote", "section", "article", "header",
        "footer", "details", "summary", "figure", "figcaption", "dl",
        "dt", "dd", "center", "pre",
    ]

    private func applyTag(_ tag: HTMLTag, _ current: Style, _ state: State) {
        if tag.isClosing {
            if let index = state.htmlStack.lastIndex(where: {
                $0.name == tag.name
            }) {
                state.htmlStack.removeSubrange(index...)
            }
            if Self.blockTags.contains(tag.name) || tag.name == "li" {
                breakLine(current, state)
            }
            return
        }
        switch tag.name {
        case "br":
            append("\n", current, state)
            return
        case "hr":
            breakLine(current, state)
            append("———\n", current, state)
            return
        case "img":
            state.segments.append(.image(InlineImage(
                url: tag.attributes["src"].flatMap(resolve),
                alt: tag.attributes["alt"] ?? "",
                title: tag.attributes["title"],
                link: current.isLink ? current.link : nil
            )))
            return
        case "td", "th":
            append("\t", current, state)
        case "li":
            breakLine(current, state)
            append("• ", current, state)
        default:
            if Self.blockTags.contains(tag.name) {
                breakLine(current, state)
            }
        }
        guard !tag.isSelfClosing else { return }
        var style = current
        switch tag.name {
        case "b", "strong", "h1", "h2", "h3", "h4", "h5", "h6", "th",
             "summary", "dt":
            style.bold = true
        case "i", "em", "cite", "var", "dfn":
            style.italic = true
        case "s", "del", "strike":
            style.strikethrough = true
        case "u", "ins":
            style.underline = true
        case "code", "kbd", "samp", "tt", "pre":
            style.code = true
        case "mark":
            style.highlight = true
        case "sup":
            style.baselineOffset = 5
        case "sub":
            style.baselineOffset = -3
        case "a":
            if let href = tag.attributes["href"] {
                style.isLink = true
                style.link = resolve(href)
            }
        default:
            break
        }
        state.htmlStack.append((tag.name, style))
    }
}

// MARK: - Images

/// Loads and caches images by URL for the preview.
private final class ImageCache {
    static let shared = ImageCache()
    private final class Entry {
        let image: NSImage
        let modified: Date?

        init(_ image: NSImage, modified: Date?) {
            self.image = image
            self.modified = modified
        }
    }

    private let images = NSCache<NSURL, Entry>()
    private let budget = 64 * 1024 * 1024

    private init() {
        images.countLimit = 128
        images.totalCostLimit = budget
    }

    @concurrent
    private static func modificationDate(_ url: URL) async -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.resolvingSymlinksInPath().path
        )
        return attributes?[.modificationDate] as? Date
    }

    func load(_ url: URL) async -> NSImage? {
        let key = url as NSURL
        let modified = url.isFileURL ? await Self.modificationDate(url) : nil
        guard !Task.isCancelled else { return nil }
        if let entry = images.object(forKey: key) {
            let unchanged = modified != nil && modified == entry.modified
            if !url.isFileURL || unchanged {
                return entry.image
            }
            images.removeObject(forKey: key)
        }
        guard let (bitmap, size) = try? await PreviewImageLoader.load(url),
              !Task.isCancelled else { return nil }
        let image = NSImage(cgImage: bitmap, size: size)
        let cost = bitmap.bytesPerRow * bitmap.height
        if cost <= budget {
            let entry = Entry(image, modified: modified)
            images.setObject(entry, forKey: key, cost: cost)
        }
        return image
    }
}

private struct MarkdownImageView: View {
    let image: InlineImage
    @Environment(\.openURL) private var openURL
    @AppStorage("loadRemoteImages") private var loadRemote = false

    private var source: URL? {
        guard let url = image.url,
              PreviewPolicy.permitsImage(url, remote: loadRemote)
        else { return nil }
        return url
    }
    @State private var loaded: NSImage?
    @State private var failed = false

    var body: some View {
        content
            .help(image.title ?? image.alt)
            .task(id: source) {
                guard !Task.isCancelled else { return }
                loaded = nil
                failed = false
                guard let url = source else { return }
                let result = await ImageCache.shared.load(url)
                guard !Task.isCancelled else { return }
                loaded = result
                failed = result == nil
            }
    }

    @ViewBuilder
    private var content: some View {
        if let link = image.link {
            picture
                .contentShape(Rectangle())
                .onTapGesture { openURL(link) }
                .pointerStyle(.link)
        } else {
            picture
        }
    }

    @ViewBuilder
    private var picture: some View {
        if let loaded, source != nil {
            Image(nsImage: loaded)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(
                    maxWidth: loaded.size.width,
                    maxHeight: loaded.size.height
                )
                .accessibilityLabel(image.alt)
        } else if failed || source == nil {
            Label(
                image.alt.isEmpty ? Localization.text("Image") : image.alt,
                systemImage: "photo"
            )
            .foregroundStyle(.secondary)
            .padding(6)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.secondary.opacity(0.4))
            )
        } else {
            ProgressView()
                .controlSize(.small)
        }
    }
}

/// Lays out subviews left to right, wrapping onto new rows as needed.
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        arrange(subviews, width: proposal.width).size
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout ()
    ) {
        let arrangement = arrange(subviews, width: bounds.width)
        for (index, frame) in arrangement.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(
                    x: bounds.minX + frame.minX, y: bounds.minY + frame.minY
                ),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat?)
        -> (frames: [CGRect], size: CGSize)
    {
        let maxWidth = width ?? .infinity
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(
                    width: maxWidth.isFinite ? maxWidth : nil, height: nil
                )
            )
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            usedWidth = max(usedWidth, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return (frames, CGSize(width: usedWidth, height: y + rowHeight))
    }
}
