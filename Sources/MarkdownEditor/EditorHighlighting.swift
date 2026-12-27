import AppKit
import MarkdownCore
import SwiftUI

/// The editor's `AttributedString` keeps no formatting at all: text
/// typed or pasted with fonts, colors or links is reduced to plain
/// characters by `attributedTextFormattingDefinition`, so the document
/// stays plain Markdown.
struct EditorAttributes: AttributeScope {}

/// Syntax highlighting for one window's editor.
///
/// Colors are TextKit 2 rendering attributes on the `TextEditor`'s text
/// view: they change only how text is drawn, never the text, its
/// attributes, undo or the input method. (Writing styles into the
/// `AttributedString` makes SwiftUI replace the text — committing
/// Japanese input mid-composition and putting each restyle on the undo
/// stack — and styles in the text storage make every keystroke convert
/// them all back into the binding.) Rendering attributes cannot change
/// fonts or draw strikethrough, so styles are shown with color only.
///
/// Only the text around the visible lines is colored, again when
/// scrolling reveals more, so long documents stay fast.
final class EditorHighlighter {
    /// Larger documents are left uncolored.
    static let maximumLength = 1_000_000
    /// Colored text before and after the visible lines (UTF-16 units).
    static let margin = 8_000

    weak var window: NSWindow?
    /// The text the editor should be showing (the document's).
    var expectedText: () -> String = { "" }

    private weak var textView: NSTextView?
    private var scrollObserver: NSObjectProtocol?
    private var runs: [MarkdownHighlighter.Run] = []
    /// The UTF-16 range colored for the current `runs`, if any.
    private var coloredRange: Range<Int>?
    private var isScheduled = false
    private var isColoringScheduled = false
    private var retries = 0
    /// A new document was loaded: clear the editor's undo history once
    /// it shows it, so Undo cannot bring back the previous document.
    private var resetsUndo = false

    isolated deinit {
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
        }
    }

    /// Recolors after the current event (edits arrive in bursts).
    func scheduleUpdate() {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isScheduled = false
            update()
        }
    }

    /// Recolors once the editor shows `expectedText` (SwiftUI replaces
    /// the text a little later). `newDocument` also clears the editor's
    /// undo history then.
    func invalidate(newDocument: Bool = false) {
        resetsUndo = resetsUndo || newDocument
        retries = 0
        scheduleUpdate()
    }

    private func update() {
        // The editor's text view may not exist yet, or may not show the
        // new document yet: try again soon. (Lengths are compared:
        // bridging the text storage's string to compare it in full
        // would cost more than the highlighting.)
        let text = expectedText()
        guard let textView = editorTextView(),
              let storage = textView.textStorage,
              storage.length == text.utf16.count
        else {
            if retries < 50 {
                retries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    [weak self] in self?.update()
                }
            }
            return
        }
        retries = 0
        if resetsUndo {
            resetsUndo = false
            textView.undoManager?.removeAllActions()
        }
        runs = text.utf16.count <= Self.maximumLength
            ? MarkdownHighlighter.runs(in: text) : []
        coloredRange = nil
        colorVisibleText()
    }

    /// Colors what scrolling revealed, once TextKit has updated its
    /// viewport (it has not yet when the clip view reports the scroll).
    private func scheduleColoring() {
        guard !isColoringScheduled else { return }
        isColoringScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isColoringScheduled = false
            colorVisibleText()
        }
    }

    /// Colors the visible lines and a margin around them, unless that
    /// is already done for the current runs.
    private func colorVisibleText() {
        guard let layoutManager = textView?.textLayoutManager,
              let content = layoutManager.textContentManager
        else { return }
        let documentStart = content.documentRange.location
        let length = content.offset(
            from: documentStart, to: content.documentRange.endLocation
        )
        var visible = 0..<min(length, Self.margin)
        if let viewport = layoutManager.textViewportLayoutController
            .viewportRange {
            visible = content.offset(
                from: documentStart, to: viewport.location
            )..<content.offset(from: documentStart, to: viewport.endLocation)
        }
        if let coloredRange, coloredRange.lowerBound <= visible.lowerBound,
           visible.upperBound <= coloredRange.upperBound {
            return
        }
        let target = max(0, visible.lowerBound - Self.margin)
            ..< min(length, visible.upperBound + Self.margin)
        if coloredRange == nil {
            // New runs: clear the colors of the previous ones.
            layoutManager.removeRenderingAttribute(
                .foregroundColor, for: layoutManager.documentRange
            )
        }

        // The first run that ends after the target starts (runs are
        // sorted).
        var low = 0
        var high = runs.count
        while low < high {
            let middle = (low + high) / 2
            if runs[middle].utf16Range.upperBound <= target.lowerBound {
                low = middle + 1
            } else {
                high = middle
            }
        }
        var index = low
        while index < runs.count,
              runs[index].utf16Range.lowerBound < target.upperBound {
            let run = runs[index]
            index += 1
            guard let color = Self.color(for: run.style),
                  let from = content.location(
                      documentStart, offsetBy: run.utf16Range.lowerBound
                  ),
                  let to = content.location(
                      from, offsetBy: run.utf16Range.count
                  ),
                  let range = NSTextRange(location: from, end: to)
            else { continue }
            layoutManager.setRenderingAttributes(
                [.foregroundColor: color], for: range
            )
        }
        coloredRange = coloredRange.map {
            min($0.lowerBound, target.lowerBound)
                ..< max($0.upperBound, target.upperBound)
        } ?? target
    }

    /// The `TextEditor`'s text view: the window's editable, non-field
    /// editor `NSTextView` (the preview has none). Scrolling a new one
    /// colors the text it reveals.
    private func editorTextView() -> NSTextView? {
        if let textView, textView.window === window { return textView }
        textView = window?.contentView.flatMap(Self.findEditor)
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
            self.scrollObserver = nil
        }
        if let clipView = textView?.enclosingScrollView?.contentView {
            clipView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleColoring() }
            }
        }
        return textView
    }

    private static func findEditor(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView, textView.isEditable,
           !textView.isFieldEditor {
            return textView
        }
        for subview in view.subviews {
            if let found = findEditor(in: subview) { return found }
        }
        return nil
    }

    // MARK: Styles

    /// The most specific style wins: markup characters stay grey even
    /// inside a link or a heading. All colors adapt to Dark Mode.
    private static func color(
        for style: MarkdownHighlighter.Style
    ) -> NSColor? {
        if style.contains(.syntax) { return .tertiaryLabelColor }
        if style.contains(.code) { return .systemPink }
        if style.contains(.url) { return .secondaryLabelColor }
        if style.contains(.link) { return .linkColor }
        if style.contains(.html) { return .systemPurple }
        if style.contains(.heading) { return .controlAccentColor }
        if style.contains(.strong) { return .systemOrange }
        if style.contains(.emphasis) { return .systemTeal }
        if style.contains(.strikethrough) { return .tertiaryLabelColor }
        if style.contains(.quote) { return .secondaryLabelColor }
        return nil
    }
}
