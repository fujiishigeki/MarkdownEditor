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
    private var runs: [MarkdownHighlighter.Run]?
    /// The UTF-16 range colored for the current `runs`, if any.
    private var coloredRange: Range<Int>?
    private var isScheduled = false
    private var isColoringScheduled = false
    private var highlighting: Task<Void, Never>?
    private var retries = 0
    private var retry: Task<Void, Never>?
    /// A new document was loaded: clear the editor's undo history once
    /// it shows it, so Undo cannot bring back the previous document.
    private var resetsUndo = false

    isolated deinit {
        highlighting?.cancel()
        retry?.cancel()
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
        }
    }

    /// Recolors after the current event (edits arrive in bursts).
    func scheduleUpdate() {
        // Scroll callbacks must not apply offsets from the previous edit.
        runs = nil
        highlighting?.cancel()
        retry?.cancel()
        retry = nil
        retries = 0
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
        scheduleUpdate()
    }

    private func update() {
        // On document replacement, equal lengths do not guarantee
        // SwiftUI has installed the new text. Avoid bridging the whole
        // storage string on ordinary keystrokes.
        let text = expectedText()
        guard let textView = editorTextView(),
              let storage = textView.textStorage,
              storage.length == text.utf16.count,
              !resetsUndo || storage.string.utf16.elementsEqual(text.utf16)
        else {
            if retries < 50 {
                retries += 1
                retry = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled else { return }
                    self?.retry = nil
                    self?.update()
                }
            }
            return
        }
        retries = 0
        if resetsUndo {
            resetsUndo = false
            textView.undoManager?.removeAllActions()
        }
        let length = storage.length
        if length > 50_000 && length <= Self.maximumLength {
            highlighting = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                let result = await Self.highlight(text)
                guard !Task.isCancelled, let self,
                      self.textView?.textStorage?.length == length
                else { return }
                apply(result)
            }
        } else {
            apply(length <= Self.maximumLength
                ? MarkdownHighlighter.runs(in: text) : [])
        }
    }

    @concurrent
    private static func highlight(_ text: String) async
        -> [MarkdownHighlighter.Run]
    {
        MarkdownHighlighter.runs(in: text)
    }

    private func apply(_ result: [MarkdownHighlighter.Run]) {
        runs = result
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
        guard let runs,
              let layoutManager = textView?.textLayoutManager,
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
        // A scroll jump may leave an uncolored gap between viewports.
        coloredRange = target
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
