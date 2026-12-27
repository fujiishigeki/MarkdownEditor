import AppKit
import MarkdownCore
import Observation
import SwiftUI

/// Per-window document and panel state.
///
/// Each `ContentView` (one per window) owns its session and publishes it
/// as a focused scene value, so the menu commands act on the frontmost
/// window's document.
@Observable
final class EditorSession {
    /// An action that would discard unsaved changes, waiting for the user
    /// to choose Save / Don't Save / Cancel.
    enum PendingAction {
        case open
        case close, review
    }

    var document: MarkdownDocument
    var showPreview = true
    var isImporting = false
    var isExporting = false
    var hasSaveConflict = false
    private(set) var multipleLinks = false
    @ObservationIgnored private var allowOverwrite = false
    @ObservationIgnored private var reviewResult: ((Bool) -> Void)?
    var exportDocument = MarkdownFileDocument()
    var pendingAction: PendingAction?
    var isShowingHelp = false
    /// The editor's text (`TextEditor(text:selection:)` with an
    /// `AttributedString`); its characters are `document.text`. Edit it
    /// only through `editorTextDidChange(_:)`.
    private(set) var editorText = AttributedString()
    /// The editor's selection, as indices into `editorText`.
    var editorSelection = AttributedTextSelection()
    /// The editor's find / replace bar (`findNavigator`).
    var isShowingFind = false
    var errorMessage: String?

    /// The window showing this session, set by `ContentView`.
    @ObservationIgnored weak var window: NSWindow? {
        didSet {
            highlighter.window = window
            highlighter.invalidate(newDocument: true)
        }
    }
    /// Paints syntax highlighting into the editor.
    @ObservationIgnored let highlighter = EditorHighlighter()
    /// Runs after a save panel finishes saving (Save, then Open / Close).
    @ObservationIgnored private var afterExport: (() -> Void)?
    @ObservationIgnored private var afterConflict: (() -> Void)?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?

    /// The window / file name; "Untitled.md" is localized.
    var displayTitle: String {
        document.fileURL == nil
            ? Localization.text("Untitled.md") : document.title
    }

    var metrics: TextMetrics?
    private(set) var revision = 0

    /// "Line 3, Column 5", plus the selected character count, for the
    /// status bar.
    var caretStatus: String {
        guard let metrics else { return "" }
        let text = editorText
        let range: Range<AttributedString.Index>
        switch editorSelection.indices(in: text) {
        case let .insertionPoint(index):
            range = index..<index
        case let .ranges(set):
            range = set.ranges.first ?? text.startIndex..<text.startIndex
        }
        let offsets = NSRange(range, in: text)
        let (position, count) = metrics.selection(
            offsets.location..<NSMaxRange(offsets)
        )
        var status = Localization.format(
            "Line %lld, Column %lld", position.line, position.column
        )
        if !range.isEmpty {
            status += " · " + Localization.format(
                "%lld characters selected", count
            )
        }
        return status
    }

    /// Takes an edit from the editor. The value is stored exactly as
    /// the editor sent it: changing it here would make SwiftUI replace
    /// the editor's text (see `EditorHighlighter`).
    func editorTextDidChange(_ newValue: AttributedString) {
        editorText = newValue
        let source = String(newValue.characters)
        if !source.utf8.elementsEqual(document.text.utf8) {
            revision &+= 1
            // Keep the last counts visible until the new index is ready.
            document.text = source
        }
        highlighter.scheduleUpdate()
    }

    /// Replaces the editor's text after the document was replaced
    /// (a new window or an opened file).
    private func reloadEditorText() {
        editorText = AttributedString(document.text)
        editorSelection = AttributedTextSelection(
            insertionPoint: editorText.startIndex
        )
        highlighter.invalidate(newDocument: true)
    }

    // MARK: Registry (for Quit)

    private static var hasShownSample = false
    private static var registry: [WeakSession] = []

    private struct WeakSession {
        weak var session: EditorSession?
    }

    /// The first window shows the sample document; later ones start
    /// empty.
    init() {
        let text = Self.hasShownSample ? "" : SampleMarkdown.text
        Self.hasShownSample = true
        document = MarkdownDocument(text: text)
        reloadEditorText()
        highlighter.expectedText = { [weak self] in
            self?.document.text ?? ""
        }
    }

    func register() {
        unregister()
        guard let window else { return }
        Self.registry.append(WeakSession(session: self))
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.unregister() }
        }
    }

    private func unregister() {
        finishReview(false)
        Self.registry.removeAll { $0.session == nil || $0.session === self }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }

    isolated deinit {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
    }

    /// Sessions of the open editor windows.
    static var openSessions: [EditorSession] {
        registry.compactMap(\.session).filter { $0.window != nil }
    }

    /// Sessions in open windows that have unsaved changes.
    static var dirtySessions: [EditorSession] {
        openSessions.filter { $0.document.isDirty }
    }

    // MARK: Actions

    func open() {
        guard !DocumentReview.active else { return }
        if document.isDirty {
            pendingAction = .open
        } else {
            isImporting = true
        }
    }

    /// Closes the window, asking first if there are unsaved changes.
    /// Used by File > Close, the window's close button and Close All.
    func requestClose(discardApproved: Bool = false) {
        guard !DocumentReview.active else { return }
        guard let window else { return }
        if document.isDirty && !discardApproved {
            window.makeKeyAndOrderFront(nil)
            pendingAction = .close
        } else {
            window.close()
        }
    }

    func reviewChanges(_ completion: @escaping (Bool) -> Void) {
        guard let window else {
            completion(false)
            return
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if let sheet = window.attachedSheet {
            sheet.makeKeyAndOrderFront(nil)
            completion(false)
            return
        }
        guard pendingAction == nil, !isExporting, !isImporting,
              !hasSaveConflict, reviewResult == nil else {
            completion(false)
            return
        }
        reviewResult = completion
        pendingAction = .review
    }

    private func finishReview(_ approved: Bool) {
        let completion = reviewResult
        reviewResult = nil
        completion?(approved)
    }

    func save() {
        guard !DocumentReview.active else { return }
        save(then: nil)
    }

    func startExport() {
        guard !DocumentReview.active else { return }
        startExport(then: nil)
    }

    func togglePreview() {
        showPreview.toggle()
    }

    /// "Save" in the unsaved-changes dialog.
    func saveAndContinue() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        save { [weak self] in self?.perform(action, afterSave: true) }
    }

    /// "Don't Save" in the unsaved-changes dialog.
    func discardAndContinue() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        perform(action)
    }

    func cancelPendingAction() {
        if pendingAction == .review { finishReview(false) }
        pendingAction = nil
    }

    private func perform(_ action: PendingAction, afterSave: Bool = false) {
        // Let the dialog finish dismissing before presenting a panel or
        // closing the window.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if afterSave && document.isDirty {
                pendingAction = action
                return
            }
            switch action {
            case .open: isImporting = true
            case .close: window?.close()
            case .review: finishReview(true)
            }
        }
    }

    private func save(
        then continuation: (() -> Void)?, overwrite: Bool = false,
        preserveLinks: Bool = false
    ) {
        do {
            if try document.save(
                overwrite: overwrite, preserveLinks: preserveLinks
            ) {
                continuation?()
            } else {
                startExport(then: continuation)
            }
        } catch let issue as MarkdownDocument.SaveError {
            multipleLinks = issue == .multipleLinks
            allowOverwrite = overwrite
            afterConflict = continuation
            hasSaveConflict = true
        } catch {
            finishReview(false)
            errorMessage = error.localizedDescription
        }
    }

    enum ConflictChoice {
        case overwrite, saveAs, cancel
    }

    func resolveConflict(_ choice: ConflictChoice) {
        let continuation = afterConflict
        afterConflict = nil
        hasSaveConflict = false
        switch choice {
        case .overwrite:
            save(
                then: continuation,
                overwrite: !multipleLinks || allowOverwrite,
                preserveLinks: multipleLinks
            )
        case .saveAs: startExport(then: continuation)
        case .cancel: finishReview(false)
        }
    }

    private func startExport(then continuation: (() -> Void)?) {
        exportDocument = MarkdownFileDocument(contents: document.contents)
        afterExport = continuation
        isExporting = true
    }

    // MARK: Panel results

    func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            if let existing = Self.openSessions.first(where: {
                $0 !== self && $0.document.represents(url)
            }), let window = existing.window {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
                return
            }
            do {
                try document.open(from: url)
                revision &+= 1
                metrics = nil
                reloadEditorText()
            } catch {
                errorMessage = error.localizedDescription
            }
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
    }

    func handleExport(_ result: Result<URL, Error>) {
        let continuation = afterExport
        afterExport = nil
        switch result {
        case let .success(url):
            // The exporter already wrote the file; only record it.
            document.didSave(exportDocument.contents.text, to: url)
            continuation?()
        case let .failure(error):
            finishReview(false)
            if (error as? CocoaError)?.code != .userCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }
}
